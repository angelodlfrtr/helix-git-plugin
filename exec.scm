;;; Running git commands, on and off the main thread.

(require "helix/misc.scm")
(require "helix/ext.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require (prefix-in static. "helix/static.scm"))
(require-builtin steel/process)
(require "helix-git-plugin/util.scm")

(provide git-root
         git-exec
         git-ok?
         git-output
         git-exec-async
         git-exec-batch-async
         git-busy?)

;; ===== Locating the repository =====

;; Walk up from Helix's working directory until a `.git` shows up (a directory
;; for a normal clone, a file for a worktree or submodule). Falls back to the
;; working directory itself, which lets git produce its own error message.
(define (git-root)
  (let ([cwd (or (static.get-helix-cwd) (helix-find-workspace))])
    (let loop ([dir cwd])
      (cond
        [(or (is-dir? (path-join dir ".git")) (is-file? (path-join dir ".git"))) dir]
        [else
         (let ([parent (path-parent dir)])
           (if (or (equal? parent dir) (equal? parent "/")) cwd (loop parent)))]))))

;; ===== Invoking git =====

;; Separates the command output from its exit status in the captured stdout.
(define unit-separator (string (integer->char 31)))

;; Steel's process API can only pipe stdout, and `wait->stdout` consumes the
;; child so its exit status can no longer be read. Going through `sh` gets us
;; both, and folds stderr into the captured output instead of letting it leak
;; onto Helix's terminal. Arguments are passed as positional parameters rather
;; than interpolated into the script, so paths and commit messages need no
;; quoting.
(define sh-script
  (string-append "git \"$@\" 2>&1; printf '" unit-separator "%s' \"$?\""))

(define *sh* (with-handler (lambda (err) #f) (which "sh")))

;; Result of a git invocation.
(define (git-result ok? output) (list ok? output))
(define (git-ok? result) (list-ref result 0))
(define (git-output result) (list-ref result 1))

;; Run `git <args>` in `root`, blocking until it exits.
(define (git-exec-in root args)
  (with-handler
   (lambda (err) (git-result #f (to-string err)))
   (let* ([argv (append (list "-C" root) args)]
          [cmd (if *sh*
                   (command *sh* (append (list "-c" sh-script "sh") argv))
                   (command "git" argv))]
          [_ (set-piped-stdout! cmd)]
          [proc (Ok->value (spawn-process cmd))]
          [out (Ok->value (wait->stdout proc))]
          [text (if (string? out) out "")])
     (if *sh* (split-result text) (git-result #t (trim-end-matches text "\n"))))))

;; Run `git <args>` in the current repository, blocking until it exits.
(define (git-exec args)
  (git-exec-in (git-root) args))

(define (split-result text)
  (let* ([parts (split-many text unit-separator)]
         [body (if (null? parts) "" (car parts))]
         [code (if (> (length parts) 1) (list-ref parts 1) "0")])
    (git-result (equal? code "0") (trim-end-matches body "\n"))))

;; ===== Off the main thread =====

;; How many git invocations are in flight; the status view shows a marker while
;; this is non-zero.
(define *in-flight* 0)

(define (git-busy?) (> *in-flight* 0))

;; Run a list of argument lists in one background thread and hand every result
;; to `on-done` back on the main thread. Batching keeps a multi-command refresh
;; to a single thread and a single redraw.
(define (git-exec-batch-async batch on-done)
  ;; Resolved here, on the main thread: `git-root` reads Helix state.
  (let ([root (git-root)])
    (set! *in-flight* (+ *in-flight* 1))
    (spawn-native-thread
     (lambda ()
       (let ([results (map (lambda (args) (git-exec-in root args)) batch)])
         (hx.with-context
          (lambda ()
            (set! *in-flight* (max 0 (- *in-flight* 1)))
            (on-done results)
            (helix.redraw))))))))

;; Run one git command off the main thread. `on-ok` receives its output; the
;; optional `on-err` receives git's own error message and defaults to showing
;; it in the status line.
(define (git-exec-async args on-ok . rest)
  (let ([on-err (if (null? rest) report-error! (car rest))])
    (git-exec-batch-async
     (list args)
     (lambda (results)
       (let ([result (car results)])
         (if (git-ok? result)
             (on-ok (git-output result))
             (on-err (git-output result))))))))

(define (report-error! message)
  (let ([detail (if (str-blank? message) "command failed" (str-first-line message))])
    (set-error! (string-append "git: " detail))))
