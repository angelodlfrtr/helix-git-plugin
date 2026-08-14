;;; Parsing of git's plumbing output.
;;;
;;; Like `util.scm` this module is free of Helix dependencies so it can be
;;; exercised by a bare `steel` interpreter.

(require "helix-git-plugin/util.scm")

(provide entry
         entry-action
         entry-path
         status-separator
         parse-status
         parse-branch-header)

;; A change reported by `git status`: a human readable action ("modified",
;; "deleted", …) and the path it applies to.
(define (entry action path) (list action path))
(define (entry-action e) (list-ref e 0))
(define (entry-path e) (list-ref e 1))

;; `--porcelain -z` separates records with NUL instead of newline, which means
;; paths are never quoted or backslash escaped — the one format that survives
;; spaces, quotes and non-ASCII names untouched.
(define (status-separator) (string (integer->char 0)))

;; Parse `git status --porcelain=v1 -z` into a hash of
;; 'untracked / 'unstaged / 'staged entry lists.
(define (parse-status text)
  (collect-status (split-many text (status-separator)) '() '() '()))

;; Each record is "XY <path>", where X is the index status and Y the worktree
;; status. A path can appear in both the index and the worktree list (staged
;; edits with further edits on top), which is why every record updates all
;; three accumulators.
;;
;; The accumulators are bound before the recursive call rather than passed as
;; `if` expressions: Steel miscompiles conditional arguments in this position.
(define (collect-status fields untracked unstaged staged)
  (cond
    [(null? fields)
     (hash 'untracked (reverse untracked)
           'unstaged (reverse unstaged)
           'staged (reverse staged))]
    ;; a record shorter than "XY p" is the trailing empty field
    [(< (string-length (car fields)) 4)
     (collect-status (cdr fields) untracked unstaged staged)]
    [else
     (let* ([field (car fields)]
            [x (string-ref field 0)]
            [y (string-ref field 1)]
            [path (substring field 3 (string-length field))]
            ;; renames and copies are followed by a record holding the original
            ;; path, which we skip
            [rest (if (rename? x) (rest-of (cdr fields)) (cdr fields))]
            [untracked-next (cond
                              [(untracked? x y) (cons (entry "untracked" path) untracked)]
                              [else untracked])]
            [unstaged-next (cond
                             [(untracked? x y) unstaged]
                             [(ignored? x y) unstaged]
                             [(unmerged? x y) (cons (entry "unmerged" path) unstaged)]
                             [(equal? y #\space) unstaged]
                             [else (cons (entry (worktree-action y) path) unstaged)])]
            [staged-next (cond
                           [(untracked? x y) staged]
                           [(ignored? x y) staged]
                           ;; a conflict is listed once, as unstaged
                           [(unmerged? x y) staged]
                           [(equal? x #\space) staged]
                           [else (cons (entry (index-action x) path) staged)])])
       (collect-status rest untracked-next unstaged-next staged-next))]))

;; The branch line of `git status -sb`, e.g. "## main...origin/main [ahead 1]".
;; Returns the text after the marker, or "" when there is none.
(define (parse-branch-header text)
  (let ([line (str-first-line text)])
    (if (starts-with? line "## ")
        (substring line 3 (string-length line))
        "")))

(define (rest-of lst) (if (null? lst) '() (cdr lst)))

(define (untracked? x y) (and (equal? x #\?) (equal? y #\?)))
(define (ignored? x y) (and (equal? x #\!) (equal? y #\!)))
(define (rename? x) (or (equal? x #\R) (equal? x #\C)))

;; Both sides modified, both added, … — a conflicted path.
(define (unmerged? x y)
  (or (equal? x #\U)
      (equal? y #\U)
      (and (equal? x #\A) (equal? y #\A))
      (and (equal? x #\D) (equal? y #\D))))

(define (index-action x)
  (cond [(equal? x #\M) "modified"]
        [(equal? x #\A) "new file"]
        [(equal? x #\D) "deleted"]
        [(equal? x #\R) "renamed"]
        [(equal? x #\C) "copied"]
        [(equal? x #\T) "typechange"]
        [else "staged"]))

(define (worktree-action y)
  (cond [(equal? y #\D) "deleted"]
        [(equal? y #\T) "typechange"]
        [else "modified"]))
