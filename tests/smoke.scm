;; Smoke test for the plugin, run by tests/run-tests.sh.
;; Loads every module against stubbed Helix APIs and exercises the logic that
;; does not need a terminal.
(require-builtin steel/time)
(require "helix/components.scm")

(require "helix-git-plugin/util.scm")
(require "helix-git-plugin/ui.scm")
(require "helix-git-plugin/parse.scm")
(require "helix-git-plugin/exec.scm")
(require "helix-git-plugin/model.scm")
(require "helix-git-plugin/actions.scm")
(require "helix-git-plugin/status.scm")
(require "helix-git-plugin/git.scm")

(define *failed* 0)

(define (check name actual expected)
  (if (equal? actual expected)
      (displayln (string-append "ok   " name))
      (begin
        (set! *failed* (+ *failed* 1))
        (displayln (string-append "FAIL " name
                                  "\n       expected: " (to-string expected)
                                  "\n       actual:   " (to-string actual))))))

(define (check-true name actual)
  (check name (if actual #t #f) #t))

;; ===== util =====

(check "truncate" (str-truncate "hello" 3) "he…")
(check "truncate keeps short" (str-truncate "hi" 5) "hi")
(check "pad" (str-pad-right "a" 3) "a  ")
(check "lines" (str-lines "a\nb\n") (list "a" "b"))
(check "first line" (str-first-line "a\nb") "a")
(check "blank" (str-blank? "  ") #t)
(check "halve" (halve 7) 3)
(check "take beyond end" (list-take-up-to (list 1 2) 9) (list 1 2))
(check "drop beyond end" (list-drop-up-to (list 1 2) 9) '())
(check "parent" (path-parent "/a/b") "/a")
(check "parent of root child" (path-parent "/a") "/")

;; ===== parse =====

(define (nul-join parts) (string-join parts (status-separator)))

(define parsed
  (parse-status (nul-join (list "?? new file.txt"
                                " M tracked.txt"
                                "R  after.txt"
                                "before.txt"
                                "A  added.txt"
                                "MM both.txt"
                                "UU conflict.txt"
                                ""))))

(check "untracked" (hash-try-get parsed 'untracked) (list (entry "untracked" "new file.txt")))
(check "unstaged"
       (hash-try-get parsed 'unstaged)
       (list (entry "modified" "tracked.txt")
             (entry "modified" "both.txt")
             (entry "unmerged" "conflict.txt")))
(check "staged"
       (hash-try-get parsed 'staged)
       (list (entry "renamed" "after.txt")
             (entry "new file" "added.txt")
             (entry "modified" "both.txt")))
(check "branch header" (parse-branch-header "## main...origin/main [ahead 1]\n?? x")
       "main...origin/main [ahead 1]")
(check "branch header absent" (parse-branch-header "?? x") "")

;; ===== exec =====

(check "root walks up" (git-root) (env-var "GIT_PLUGIN_TEST_REPO"))
(check "branch" (git-output (git-exec '("rev-parse" "--abbrev-ref" "HEAD"))) "main")
(check "success" (git-ok? (git-exec '("rev-parse" "--abbrev-ref" "HEAD"))) #t)
(check "failure detected" (git-ok? (git-exec '("bogus-subcommand"))) #f)
(check-true "failure explains itself"
            (starts-with? (git-output (git-exec '("bogus-subcommand"))) "git: 'bogus-subcommand'"))

;; ===== model =====

(define (await value)
  ;; toggling a diff off does no git work and returns no thread
  (with-handler (lambda (e) value) (thread-join! value)))

;; Key presses start git commands without handing back a thread to join, so
;; wait for them to drain before checking what they did.
(define (settle!)
  (let loop ([tries 0])
    (when (and (git-busy?) (< tries 500))
      (time/sleep-ms 10)
      (loop (+ tries 1)))))

(await (git-refresh!))

(define (row-texts) (map row-text (git-rows)))
(define (has-row? text) (if (member text (row-texts)) #t #f))

(check-true "head row" (starts-with? (car (row-texts)) "Head:     main "))
(check-true "untracked header" (has-row? "Untracked files (2)"))
(check-true "unstaged header" (has-row? "Unstaged changes (2)"))
(check-true "staged header" (has-row? "Staged changes (2)"))
(check-true "untracked path with space" (has-row? "  with space.txt"))
(check-true "rename shows new path" (has-row? "  renamed     new.txt"))
(check-true "deletion" (has-row? "  deleted     deleted.txt"))
(check-true "staged new file" (has-row? "  new file    staged.txt"))
(check-true "recent commits" (has-row? "Recent commits (1)"))

;; inline diffs, one per section kind
(await (git-toggle-diff! 'unstaged-item "committed.txt"))
(check-true "worktree diff" (has-row? "    +two"))
(await (git-toggle-diff! 'staged-item "staged.txt"))
(check-true "index diff" (has-row? "    +fresh"))
(await (git-toggle-diff! 'untracked-item "with space.txt"))
(check-true "untracked diff" (has-row? "    +hello"))
(await (git-toggle-diff! 'unstaged-item "committed.txt"))
(check "collapsing removes the diff" (has-row? "    +two") #f)

(check "diff context is configurable"
       (begin (git-plugin-set-diff-context! 0) (git-diff-context))
       1)

;; ===== status view: rendering and keymap =====

(define (key ch) (list 'key ch #f))
(define (ctrl ch) (list 'key ch 'ctrl))

(define (no-error name thunk)
  (check name (with-handler (lambda (e) (list 'ERR (to-string e))) (begin (thunk) 'ok)) 'ok))

(await (status-open!))

(no-error "renders at 80x24" (lambda () (status-render #f (area 0 0 80 24) 'frame)))
(no-error "renders in a tiny window" (lambda () (status-render #f (area 0 0 12 4) 'frame)))

(define (press event) (status-handle-event #f event))
(define (press-many event times)
  (when (> times 0)
    (press event)
    (press-many event (- times 1))))

(press-many (key #\j) 4)
(check "j moves down" (cursor-index) 4)
(press (key #\k))
(check "k moves up" (cursor-index) 3)
(press (key #\G))
(check "G goes to the last row" (cursor-index) (- (length (git-rows)) 1))
(press (key #\g))
(press (key #\g))
(check "gg goes to the top" (cursor-index) 0)
(no-error "ctrl-d scrolls" (lambda () (press (ctrl #\d))))
(no-error "ctrl-u scrolls" (lambda () (press (ctrl #\u))))
(no-error "cursor position" (lambda () (status-cursor #f (area 0 0 80 24))))
(no-error "help opens" (lambda () (press (key #\?))))
(settle!)
(check "unknown keys are consumed" (press (key #\Q)) event-result/consume)
(check "mouse events fall through" (status-handle-event #f (quote mouse)) event-result/ignore)
(no-error "menus open"
          (lambda ()
            (press (key #\c))
            (press (key #\b))
            (press (key #\P))
            (press (key #\F))
            (press (key #\z))))
(no-error "renders after scrolling" (lambda () (status-render #f (area 0 0 80 24) 'frame)))

;; stage from the row under the cursor: walk to the first untracked file
(define (index-of-kind kind rows i)
  (cond [(null? rows) #f]
        [(equal? (row-kind (car rows)) kind) i]
        [else (index-of-kind kind (cdr rows) (+ i 1))]))

(press (key #\g))
(press (key #\g))
(press-many (key #\j) (index-of-kind 'untracked-item (git-rows) 0))
(check "cursor lands on an untracked file" (row-kind (current-row)) 'untracked-item)
(check "s is handled" (press (key #\s)) event-result/consume)
(settle!)
(no-error "tab expands the row under the cursor" (lambda () (press (key #\tab))))
(settle!)

;; ===== actions and commands load and run =====

(await (git-run! '("status") "status ran"))
(await (git-blame-line! "committed.txt" 1))

;; ===== overlays =====

(define screen (area 0 0 80 24))

(git-show-stash-menu!)
(no-error "menu renders" (lambda () (menu-render #f screen 'frame)))
(check "menu closes on q" (menu-handle-event #f (key #\q)) event-result/close)
(check "menu ignores mouse events" (menu-handle-event #f 'mouse) event-result/ignore)

(await (git-show-log!))
(no-error "log renders" (lambda () (lines-render #f screen 'frame)))
(no-error "log scrolls" (lambda () (lines-handle-event #f (key #\j)) (lines-handle-event #f (key #\G))))
(no-error "log renders when scrolled" (lambda () (lines-render #f screen 'frame)))
(check "log closes on q" (lines-handle-event #f (key #\q)) event-result/close)

(await (git-show-diff!))
(no-error "diff renders" (lambda () (lines-render #f screen 'frame)))

(status-show-help!)
(no-error "help renders" (lambda () (table-render #f screen 'frame)))

(define *typed* #f)
(show-input! "Say something:" "" (lambda (value) (set! *typed* value)))
(no-error "prompt renders" (lambda () (input-render #f screen 'frame)))
(no-error "prompt cursor" (lambda () (input-cursor #f screen)))
(input-handle-event #f (key #\h))
(input-handle-event #f (key #\i))
(input-handle-event #f (key #\x))
(input-handle-event #f (list 'key 'backspace #f))
(input-handle-event #f (list 'key 'enter #f))
(check "prompt collects what was typed" *typed* "hi")

(define *answered* 'unset)
(show-confirm! "Really? (y/n)" (lambda (yes?) (set! *answered* yes?)))
(no-error "confirm renders" (lambda () (confirm-render #f screen 'frame)))
(confirm-handle-event #f (key #\n))
(check "n declines" *answered* #f)
(show-confirm! "Really? (y/n)" (lambda (yes?) (set! *answered* yes?)))
(confirm-handle-event #f (key #\y))
(check "y confirms" *answered* #t)

(displayln "")
(displayln (if (= *failed* 0)
               "all checks passed"
               (string-append (to-string *failed*) " checks FAILED")))
