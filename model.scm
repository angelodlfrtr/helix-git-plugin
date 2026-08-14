;;; The repository state behind the status view: what git reports, and the flat
;;; list of rows the view draws from it.

(require "helix/misc.scm")
(require "helix-git-plugin/util.scm")
(require "helix-git-plugin/parse.scm")
(require "helix-git-plugin/exec.scm")

(provide git-refresh!
         git-run!
         git-rows
         row-kind
         row-text
         row-path
         row-file?
         git-toggle-diff!
         git-diff-indent
         git-diff-context
         git-set-diff-context!)

;; ===== State =====

(define *head-line* "")
(define *upstream* "")
(define *untracked* '())
(define *unstaged* '())
(define *staged* '())
(define *stashes* '())
(define *commits* '())

;; Rows currently drawn by the status view.
(define *rows* '())

;; Diffs the user expanded, keyed by row kind and path so that the worktree and
;; index versions of one file can be expanded independently.
(define *expanded* (hash))

;; Context lines shown around each hunk of an expanded diff.
(define *diff-context* 3)

(define (git-diff-context) *diff-context*)
(define (git-set-diff-context! lines) (set! *diff-context* (max 1 lines)))

;; ===== Refreshing =====

;; Re-read the repository and rebuild the rows. Every command runs in one
;; background batch; the ones that legitimately fail (no commits yet, detached
;; HEAD, no upstream) simply fall back to their placeholder.
(define (git-refresh!)
  (git-exec-batch-async
   (list '("symbolic-ref" "--short" "HEAD")
         '("log" "-1" "--pretty=format:%h %s")
         '("status" "-sb")
         '("status" "--porcelain=v1" "-z")
         '("stash" "list")
         '("log" "-n" "5" "--oneline"))
   apply-refresh!))

(define (apply-refresh! results)
  (let ([branch (result-text results 0 "HEAD (detached)")]
        [last-commit (result-text results 1 "(no commits yet)")]
        [status (parse-status (result-text results 3 ""))])
    (set! *head-line* (string-append branch " " last-commit))
    (set! *upstream* (parse-branch-header (result-text results 2 "")))
    (set! *untracked* (hash-try-get status 'untracked))
    (set! *unstaged* (hash-try-get status 'unstaged))
    (set! *staged* (hash-try-get status 'staged))
    (set! *stashes* (str-lines (result-text results 4 "")))
    (set! *commits* (str-lines (result-text results 5 "")))
    (rebuild-rows!)))

(define (result-text results index fallback)
  (let ([result (list-ref results index)])
    (if (and (git-ok? result) (not (str-blank? (git-output result))))
        (git-output result)
        fallback)))

;; Run a git command that changes the repository, then refresh. Failures are
;; reported by `git-exec-async`; we refresh either way, since a command can
;; fail after having done part of its work.
(define (git-run! args success-message)
  (git-exec-async args
                  (lambda (out)
                    (when success-message (set-status! success-message))
                    (git-refresh!))
                  (lambda (message)
                    (set-error! (string-append "git: " (str-first-line message)))
                    (git-refresh!))))

;; ===== Rows =====

;; A row is what the view draws: its kind (which decides styling and which
;; actions apply), the text to draw, and the file it refers to, if any.
(define (row kind text path) (list kind text path))
(define (row-kind r) (list-ref r 0))
(define (row-text r) (list-ref r 1))
(define (row-path r) (list-ref r 2))

;; Rows that stand for a file, i.e. the ones stage/unstage/discard act on.
(define (row-file? r)
  (or (equal? (row-kind r) 'untracked-item)
      (equal? (row-kind r) 'unstaged-item)
      (equal? (row-kind r) 'staged-item)))

(define (git-rows) *rows*)

(define (rebuild-rows!)
  (set! *rows*
        (append
         (list (row 'head (string-append "Head:     " *head-line*) #f))
         (if (str-blank? *upstream*)
             '()
             (list (row 'head (string-append "Merge:    " *upstream*) #f)))
         (list (row 'blank "" #f))
         (file-section 'untracked-header 'untracked-item "Untracked files" *untracked* #f)
         (file-section 'unstaged-header 'unstaged-item "Unstaged changes" *unstaged* #t)
         (file-section 'staged-header 'staged-item "Staged changes" *staged* #t)
         (text-section 'stash-header 'stash-item "Stashes" *stashes*)
         (text-section 'commit-header 'commit-item "Recent commits" *commits*))))

;; A section of file entries: a header carrying the count, then one row per
;; file, each followed by its diff when expanded. `show-action?` prefixes the
;; path with what happened to it ("modified", "deleted", …).
(define (file-section header-kind item-kind title entries show-action?)
  (append
   (list (row header-kind
              (string-append title " (" (to-string (length entries)) ")")
              #f))
   (flat-map (lambda (e)
               (let ([path (entry-path e)])
                 (cons (row item-kind (entry-text e show-action?) path)
                       (diff-rows item-kind path))))
             entries)
   (list (row 'blank "" #f))))

(define (entry-text e show-action?)
  (if show-action?
      (string-append "  " (str-pad-right (entry-action e) 11) " " (entry-path e))
      (string-append "  " (entry-path e))))

;; A section of plain lines (stashes, recent commits), omitted when empty.
(define (text-section header-kind item-kind title lines)
  (if (null? lines)
      '()
      (append (list (row header-kind
                         (string-append title " (" (to-string (length lines)) ")")
                         #f))
              (map (lambda (line) (row item-kind (string-append "  " line) #f)) lines)
              (list (row 'blank "" #f)))))

;; ===== Inline diffs =====

(define diff-indent "    ")

;; Columns each diff line is indented by inside the status view.
(define (git-diff-indent) (string-length diff-indent))

(define (diff-key kind path) (string-append (to-string kind) ":" path))

(define (diff-rows kind path)
  (let ([lines (hash-try-get *expanded* (diff-key kind path))])
    (if lines
        (map (lambda (line) (row 'diff-line (string-append diff-indent line) path)) lines)
        '())))

;; Expand the diff for a file row, or collapse it if it is already expanded.
(define (git-toggle-diff! kind path)
  (let ([key (diff-key kind path)])
    (if (hash-contains? *expanded* key)
        (begin
          (set! *expanded* (hash-remove *expanded* key))
          (rebuild-rows!))
        ;; `--no-index` reports a difference with a non-zero exit status, so
        ;; both outcomes carry the text we want to show.
        (let ([expand (lambda (out) (expand-diff! key out))])
          (git-exec-async (diff-args kind path) expand expand)))))

(define (expand-diff! key output)
  (let* ([lines (str-lines output)]
         [shown (if (null? lines) (list "(no changes)") lines)])
    (set! *expanded* (hash-insert *expanded* key shown))
    (rebuild-rows!)))

(define (diff-args kind path)
  (let ([context (string-append "--unified=" (to-string *diff-context*))])
    (cond
      [(equal? kind 'staged-item) (list "diff" "--cached" context "--" path)]
      ;; git reports a wholly untracked directory as a single entry; show what
      ;; is inside it rather than a diff.
      [(and (equal? kind 'untracked-item) (ends-with? path "/"))
       (list "ls-files" "--others" "--exclude-standard" "--" path)]
      ;; An untracked file has nothing in the repository to diff against.
      ;; `--no-index` takes plain paths, not pathspecs, so no `--` here.
      [(equal? kind 'untracked-item) (list "diff" "--no-index" context "/dev/null" path)]
      [else (list "diff" context "--" path)])))

(define (flat-map f lst)
  (if (null? lst) '() (append (f (car lst)) (flat-map f (cdr lst)))))
