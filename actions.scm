;;; The git operations themselves: file level actions, the magit style
;;; transient menus, and the log/diff pagers. Shared by the status view and the
;;; standalone `:git-*` commands.

(require "helix/misc.scm")
(require "helix-git-plugin/util.scm")
(require "helix-git-plugin/exec.scm")
(require "helix-git-plugin/ui.scm")
(require "helix-git-plugin/model.scm")

(provide git-stage-path!
         git-unstage-path!
         git-discard-path!
         git-commit-prompt!
         git-show-commit-menu!
         git-show-branch-menu!
         git-show-push-menu!
         git-show-pull-menu!
         git-show-stash-menu!
         git-show-log!
         git-show-diff!
         git-blame-line!)

;; ===== File level actions =====

(define (git-stage-path! path)
  (git-run! (list "add" "--" path) (string-append "Staged " path)))

(define (git-unstage-path! path)
  (git-run! (list "restore" "--staged" "--" path) (string-append "Unstaged " path)))

;; Throw away changes to `path`, after confirming. Untracked files are deleted;
;; a staged file is reset to HEAD, an unstaged one to the index.
(define (git-discard-path! kind path)
  (show-confirm!
   (string-append "Discard changes in " path "? (y/n)")
   (lambda (confirmed?)
     (when confirmed?
       (cond
         [(equal? kind 'untracked-item) (delete-path! path)]
         [(equal? kind 'staged-item)
          (git-run! (list "restore" "--staged" "--worktree" "--" path)
                    (string-append "Discarded " path))]
         [else (git-run! (list "restore" "--" path) (string-append "Discarded " path))])))))

(define (delete-path! path)
  (let ([full (path-join (git-root) path)])
    (with-handler
     (lambda (err) (set-error! (string-append "Could not delete " path)))
     (begin
       (if (is-dir? full) (delete-directory! full) (delete-file! full))
       (set-status! (string-append "Deleted " path))
       (git-refresh!)))))

;; ===== Menus =====

(define (git-commit-prompt!)
  (prompt-run! "Commit message:" ""
               (lambda (message) (list "commit" "-m" message))
               (lambda (message) (string-append "Committed: " message))))

(define (git-show-commit-menu!)
  (show-menu!
   "Commit"
   (list
    (menu-item #\c "Commit with message" git-commit-prompt!)
    (menu-item #\a "Amend last commit (edit message)"
               (lambda ()
                 (prompt-run! "Amend commit message:" ""
                              (lambda (message) (list "commit" "--amend" "-m" message))
                              (lambda (message) (string-append "Amended: " message)))))
    (menu-item #\e "Extend last commit (keep message)"
               (lambda () (git-run! '("commit" "--amend" "--no-edit") "Extended last commit"))))))

(define (git-show-branch-menu!)
  (show-menu!
   "Branch"
   (list
    (menu-item #\b "Switch branch"
               (lambda ()
                 (prompt-run! "Checkout branch:" ""
                              (lambda (name) (list "checkout" name))
                              (lambda (name) (string-append "Switched to " name)))))
    (menu-item #\c "Create and checkout branch"
               (lambda ()
                 (prompt-run! "New branch name:" ""
                              (lambda (name) (list "checkout" "-b" name))
                              (lambda (name) (string-append "Created branch " name)))))
    (menu-item #\d "Delete branch"
               (lambda ()
                 (prompt-run! "Delete branch:" ""
                              (lambda (name) (list "branch" "-d" name))
                              (lambda (name) (string-append "Deleted branch " name))))))))

(define (git-show-push-menu!)
  (show-menu!
   "Push"
   (list
    (menu-item #\p "Push to upstream"
               (lambda () (git-run! '("push") "Pushed")))
    (menu-item #\f "Force push (--force-with-lease)"
               (lambda () (git-run! '("push" "--force-with-lease") "Force pushed")))
    (menu-item #\r "Push to remote…"
               (lambda ()
                 (prompt-run! "Push arguments (e.g. origin main):" "origin "
                              (lambda (args) (cons "push" (split-args args)))
                              (lambda (args) (string-append "Pushed " args))))))))

(define (git-show-pull-menu!)
  (show-menu!
   "Pull / fetch"
   (list
    (menu-item #\p "Pull" (lambda () (git-run! '("pull") "Pulled")))
    (menu-item #\f "Fetch" (lambda () (git-run! '("fetch") "Fetched")))
    (menu-item #\r "Pull with rebase"
               (lambda () (git-run! '("pull" "--rebase") "Pulled with rebase"))))))

(define (git-show-stash-menu!)
  (show-menu!
   "Stash"
   (list
    (menu-item #\z "Stash worktree changes"
               (lambda ()
                 (show-input! "Stash message (optional):" ""
                              (lambda (message)
                                (let ([args (if (str-blank? message)
                                                '("stash" "push")
                                                (list "stash" "push" "-m" message))])
                                  (git-run! args "Stashed changes"))))))
    (menu-item #\p "Pop stash" (lambda () (git-run! '("stash" "pop") "Popped stash")))
    (menu-item #\a "Apply stash" (lambda () (git-run! '("stash" "apply") "Applied stash")))
    (menu-item #\d "Drop stash" (lambda () (git-run! '("stash" "drop") "Dropped stash"))))))

;; ===== Read only views =====

(define (git-show-log!)
  (git-exec-async '("log" "--graph" "--oneline" "--decorate" "-n" "100")
                  (lambda (out) (show-lines! "Git log (last 100)" (str-lines out)))))

(define (git-show-diff!)
  (git-exec-async '("diff")
                  (lambda (out) (show-lines! "Unstaged changes" (str-lines out)))))

;; Blame for one line of a file, shown in the status line.
(define (git-blame-line! path line)
  (git-exec-async
   (list "blame" "-L" (string-append (to-string line) ",+1") "--" path)
   (lambda (out) (set-status! (string-append "Blame: " (trim (str-first-line out)))))))

;; ===== Helpers =====

;; Ask for a value, then run the command built from it. Blank input cancels.
(define (prompt-run! prompt initial build-args describe)
  (show-input! prompt initial
               (lambda (value)
                 (unless (str-blank? value)
                   (git-run! (build-args value) (describe value))))))

(define (split-args text)
  (filter (lambda (part) (> (string-length part) 0)) (split-many text " ")))
