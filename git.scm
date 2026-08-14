;;; Git plugin for Helix — a magit inspired interactive git client.
;;;
;;; This file is the entry point: require it from `init.scm` and every function
;;; it provides becomes a `:command`. The implementation lives next door:
;;;
;;;   util.scm    pure string and list helpers
;;;   parse.scm   parsing of git's porcelain output
;;;   exec.scm    running git, on and off the main thread
;;;   ui.scm      prompts, menus, pagers and shared drawing
;;;   model.scm   repository state and the rows the status view draws
;;;   actions.scm git operations, menus and read only views
;;;   status.scm  the status view and its keymap

(require "helix/misc.scm")
(require "helix/editor.scm")
(require (prefix-in static. "helix/static.scm"))
(require "helix-git-plugin/exec.scm")
(require "helix-git-plugin/model.scm")
(require "helix-git-plugin/actions.scm")
(require "helix-git-plugin/status.scm")

(provide git
         git-status
         git-stage
         git-unstage
         git-discard
         git-commit
         git-blame
         git-diff
         git-log
         git-branch
         git-stash
         git-push
         git-pull
         git-fetch
         git-status-open!
         git-status-close!
         git-status-toggle!
         git-plugin-set-diff-context!
         git-plugin-show-help!)

;; ===== Commands =====

;;@doc
;; Open the interactive git status view
(define (git) (status-open!))

;;@doc
;; Open the interactive git status view
(define (git-status) (status-open!))

;;@doc
;; Stage the file in the current buffer
(define (git-stage)
  (with-current-file git-stage-path!))

;;@doc
;; Unstage the file in the current buffer
(define (git-unstage)
  (with-current-file git-unstage-path!))

;;@doc
;; Discard changes to the file in the current buffer
(define (git-discard)
  (with-current-file (lambda (path) (git-discard-path! 'unstaged-item path))))

;;@doc
;; Commit the staged changes, prompting for a message
(define (git-commit) (git-commit-prompt!))

;;@doc
;; Show who last changed the line under the cursor
(define (git-blame)
  (with-current-file
   (lambda (path)
     ;; `get-current-line-number` counts from zero, git blame from one.
     (git-blame-line! path (+ 1 (static.get-current-line-number))))))

;;@doc
;; Show the unstaged changes of the whole repository
(define (git-diff) (git-show-diff!))

;;@doc
;; Show the commit log
(define (git-log) (git-show-log!))

;;@doc
;; Open the branch menu: switch, create or delete
(define (git-branch) (git-show-branch-menu!))

;;@doc
;; Open the stash menu: stash, pop, apply or drop
(define (git-stash) (git-show-stash-menu!))

;;@doc
;; Push to the upstream branch
(define (git-push) (git-run! '("push") "Pushed"))

;;@doc
;; Pull from the upstream branch
(define (git-pull) (git-run! '("pull") "Pulled"))

;;@doc
;; Fetch all remotes
(define (git-fetch) (git-run! '("fetch") "Fetched"))

;;@doc
;; Show the keybindings of the status view
(define (git-plugin-show-help!) (status-show-help!))

;; ===== Scripting API =====

(define (git-status-open!) (status-open!))
(define (git-status-close!) (status-close!))
(define (git-status-toggle!) (status-toggle!))

;; Set how many context lines the inline diffs (`TAB`) show.
(define (git-plugin-set-diff-context! lines) (git-set-diff-context! lines))

;; ===== Helpers =====

;; Run `proc` with the path of the current buffer's file, relative to the
;; repository root.
(define (with-current-file proc)
  (let ([path (editor-document->path (editor->doc-id (editor-focus)))])
    (if (string? path)
        (proc (repo-relative path))
        (set-error! "No file associated with the current buffer"))))

(define (repo-relative path)
  (let ([prefix (string-append (git-root) "/")])
    (if (starts-with? path prefix)
        (substring path (string-length prefix) (string-length path))
        path)))
