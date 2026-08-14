;;; The magit style status view: a full screen panel listing the repository
;;; state, plus the keymap that drives it.

(require "helix/components.scm")
(require "helix/misc.scm")
(require (prefix-in helix. "helix/commands.scm"))
(require "helix-git-plugin/util.scm")
(require "helix-git-plugin/exec.scm")
(require "helix-git-plugin/ui.scm")
(require "helix-git-plugin/model.scm")
(require "helix-git-plugin/actions.scm")

(provide status-open!
         status-close!
         status-toggle!
         status-show-help!)

;; ===== View state =====

;; The view keeps its state in this module rather than in the component, so the
;; background and foreground components can share it.
(struct StatusState ())

(define *active* #f)
(define *focused* #f)
(define *cursor* 0)
(define *window-start* 0)
(define *visible-height* 24)
;; Set by the first `g` of a `gg`.
(define *pending-g* #f)

(define footer-hint
  " [s]tage  [u]nstage  [S]tage all  [c]ommit  [b]ranch  [P]ush  [F]etch/pull  [z]stash  [TAB]diff  [?]help ")

;; Rows change under the cursor whenever git is re-read, so the index is
;; clamped on use rather than tracked on every update.
(define (cursor-index)
  (max 0 (min *cursor* (max 0 (- (length (git-rows)) 1)))))

(define (current-row)
  (let ([rows (git-rows)])
    (if (null? rows) #f (list-ref rows (cursor-index)))))

;; ===== Opening and closing =====

(define (status-open!)
  (if *active*
      (set! *focused* #t)
      (begin
        (set! *active* #t)
        (set! *focused* #t)
        (push-component!
         (new-component! "git-status-bg" (StatusState) status-render
                         (hash "handle_event" (lambda (state event) event-result/ignore))))
        (push-component!
         (new-component! "git-status-fg" (StatusState) (lambda (state rect frame) void)
                         (hash "handle_event" status-handle-event
                               "cursor" status-cursor)))))
  (git-refresh!))

;; Close the view from outside its own event handler.
(define (status-close!)
  (when *active*
    (forget-view!)
    (pop-last-component-by-name! "git-status-fg")
    (pop-last-component-by-name! "git-status-bg")))

(define (status-toggle!)
  (if *active* (status-close!) (status-open!)))

;; Close from inside the foreground component: returning `event-result/close`
;; pops that component, so only the background is removed here.
(define (close-from-handler!)
  (forget-view!)
  (pop-last-component-by-name! "git-status-bg")
  event-result/close)

(define (forget-view!)
  (set! *active* #f)
  (set! *focused* #f)
  (set! *pending-g* #f))

;; ===== Rendering =====

(define (status-render state rect frame)
  (let* ([width (area-width rect)]
         [height (area-height rect)]
         [panel (area 0 0 width height)]
         [background (theme-style "ui.background" "ui.text")]
         [chrome (theme-style "ui.statusline.normal" "ui.text")]
         [cursor (cursor-index)])
    (set! *visible-height* (max 1 (- height 3)))
    (scroll-into-view!)
    (buffer/clear-with frame panel background)
    (block/render frame panel
                  (make-block background (theme-style "ui.window" "ui.text") "all" "plain"))
    (frame-set-string! frame 1 0 (str-truncate (status-title) (max 1 (- width 2))) chrome)
    (let loop ([visible (list-take-up-to (list-drop-up-to (git-rows) *window-start*) *visible-height*)]
               [index *window-start*]
               [y 1])
      (unless (null? visible)
        (render-row! frame (car visible) (and *focused* (= index cursor)) width y)
        (loop (cdr visible) (+ index 1) (+ y 1))))
    (frame-set-string! frame 1 (- height 1) (str-truncate footer-hint (max 1 (- width 2))) chrome)))

(define (status-title)
  (let ([marker (if (git-busy?) " [working…]" "")])
    (string-append " Git — " (git-root) marker " ")))

(define (render-row! frame r selected? width y)
  (when selected?
    (frame-set-string! frame 1 y
                       (make-string (max 1 (- width 2)) #\space)
                       (theme-style "ui.selection" "ui.text")))
  (frame-set-string! frame 1 y (str-truncate (row-text r) (max 1 (- width 3))) (row-style r)))

(define (row-style r)
  (let ([kind (row-kind r)])
    (cond
      [(equal? kind 'diff-line) (diff-line-style (row-text r) (git-diff-indent))]
      [(equal? kind 'untracked-item) (theme-style "diff.delta" "warning")]
      [(equal? kind 'unstaged-item) (theme-style "diff.minus" "error")]
      [(equal? kind 'staged-item) (theme-style "diff.plus" "string")]
      [(equal? kind 'stash-item) (theme-style "diff.delta" "warning")]
      [(equal? kind 'commit-item) (theme-style "ui.text.focus" "ui.text")]
      [(equal? kind 'blank) (theme-style "ui.text" "ui.text")]
      [else (theme-style "ui.menu.selected" "ui.text")])))

;; Keep the selected row inside the window, and the window inside the rows.
(define (scroll-into-view!)
  (let ([cursor (cursor-index)]
        [last-start (max 0 (- (length (git-rows)) *visible-height*))])
    (set! *window-start* (max 0 (min *window-start* last-start)))
    (when (< cursor *window-start*)
      (set! *window-start* cursor))
    (when (> cursor (+ *window-start* (- *visible-height* 1)))
      (set! *window-start* (- cursor (- *visible-height* 1))))))

(define (status-cursor state rect)
  (position (+ 1 (- (cursor-index) *window-start*)) 1))

;; ===== Movement =====

(define (move-cursor! delta)
  (set! *cursor* (max 0 (min (+ (cursor-index) delta)
                             (max 0 (- (length (git-rows)) 1))))))

(define (goto-top!) (set! *cursor* 0))
(define (goto-bottom!) (set! *cursor* (max 0 (- (length (git-rows)) 1))))
(define (half-page delta) (* delta (max 1 (halve *visible-height*))))

;; ===== Row actions =====

(define (on-file-row proc)
  (let ([r (current-row)])
    (when (and r (row-file? r))
      (proc (row-kind r) (row-path r))))
  event-result/consume)

(define (stage!)
  (let ([r (current-row)])
    (when r
      (let ([kind (row-kind r)])
        (cond
          [(or (equal? kind 'untracked-item) (equal? kind 'unstaged-item))
           (git-stage-path! (row-path r))]
          [(or (equal? kind 'untracked-header) (equal? kind 'unstaged-header))
           (stage-all!)]))))
  event-result/consume)

(define (unstage!)
  (let ([r (current-row)])
    (when r
      (let ([kind (row-kind r)])
        (cond
          [(equal? kind 'staged-item) (git-unstage-path! (row-path r))]
          [(equal? kind 'staged-header) (unstage-all!)]))))
  event-result/consume)

(define (stage-all!) (git-run! '("add" "-A") "Staged all changes"))
(define (unstage-all!) (git-run! '("reset") "Unstaged everything"))

(define (toggle-diff!)
  (on-file-row (lambda (kind path) (git-toggle-diff! kind path))))

(define (discard!)
  (on-file-row (lambda (kind path) (git-discard-path! kind path))))

(define (open-file!)
  (let ([r (current-row)])
    (if (and r (row-path r))
        (let ([full (path-join (git-root) (row-path r))])
          (close-from-handler!)
          (enqueue-thread-local-callback (lambda () (helix.open full)))
          event-result/close)
        event-result/consume)))

(define (refresh-or-top!)
  (if *pending-g*
      (begin (set! *pending-g* #f) (goto-top!))
      (begin (set! *pending-g* #t) (git-refresh!)))
  event-result/consume)

;; ===== Keymap =====

;; Each binding is (keys label description action); `keys` are matched in
;; order, so earlier entries win when two bindings share a key.
(define *keymap*
  (list
   (list (list #\j 'down) "j / ↓" "move down" (lambda () (move-cursor! 1) event-result/consume))
   (list (list #\k 'up) "k / ↑" "move up" (lambda () (move-cursor! -1) event-result/consume))
   (list (list 'ctrl-d) "ctrl-d" "half page down" (lambda () (move-cursor! (half-page 1)) event-result/consume))
   (list (list 'ctrl-u) "ctrl-u" "half page up" (lambda () (move-cursor! (half-page -1)) event-result/consume))
   (list (list #\g) "gg" "refresh, then top" refresh-or-top!)
   (list (list #\G) "G" "go to bottom" (lambda () (goto-bottom!) event-result/consume))
   (list (list #\r) "r" "refresh" (lambda () (git-refresh!) event-result/consume))
   (list (list 'tab) "tab" "toggle inline diff" toggle-diff!)
   (list (list #\s) "s" "stage file or section" stage!)
   (list (list #\u) "u" "unstage file or section" unstage!)
   (list (list #\S #\a) "S / a" "stage everything" (lambda () (stage-all!) event-result/consume))
   (list (list #\U) "U" "unstage everything" (lambda () (unstage-all!) event-result/consume))
   (list (list #\x #\d) "x / d" "discard changes" discard!)
   (list (list #\c) "c" "commit menu" (lambda () (git-show-commit-menu!) event-result/consume))
   (list (list #\b) "b" "branch menu" (lambda () (git-show-branch-menu!) event-result/consume))
   (list (list #\P #\p) "P / p" "push menu" (lambda () (git-show-push-menu!) event-result/consume))
   (list (list #\F #\f) "F / f" "pull and fetch menu" (lambda () (git-show-pull-menu!) event-result/consume))
   (list (list #\z #\Z) "z / Z" "stash menu" (lambda () (git-show-stash-menu!) event-result/consume))
   (list (list #\l) "l" "git log" (lambda () (git-show-log!) event-result/consume))
   (list (list #\o 'enter) "o / ↵" "open file" open-file!)
   (list (list #\?) "?" "this help" (lambda () (status-show-help!) event-result/consume))
   (list (list #\q 'escape) "q / esc" "close" (lambda () (close-from-handler!)))))

(define (binding-keys b) (list-ref b 0))
(define (binding-label b) (list-ref b 1))
(define (binding-description b) (list-ref b 2))
(define (binding-action b) (list-ref b 3))

(define (key-matches? key event ch ctrl?)
  (cond
    [(char? key) (and (char? ch) (not ctrl?) (equal? ch key))]
    [(equal? key 'enter) (key-event-enter? event)]
    [(equal? key 'tab) (key-event-tab? event)]
    [(equal? key 'escape) (key-event-escape? event)]
    [(equal? key 'up) (key-event-up? event)]
    [(equal? key 'down) (key-event-down? event)]
    [(equal? key 'ctrl-d) (and ctrl? (char? ch) (equal? ch #\d))]
    [(equal? key 'ctrl-u) (and ctrl? (char? ch) (equal? ch #\u))]
    [else #f]))

(define (find-binding event ch ctrl?)
  (let loop ([bindings *keymap*])
    (cond
      [(null? bindings) #f]
      [(any? (lambda (key) (key-matches? key event ch ctrl?)) (binding-keys (car bindings)))
       (car bindings)]
      [else (loop (cdr bindings))])))

(define (any? predicate lst)
  (cond [(null? lst) #f]
        [(predicate (car lst)) #t]
        [else (any? predicate (cdr lst))]))

(define (status-handle-event state event)
  (if (key-event? event)
      (let* ([ch (key-event-char event)]
             [ctrl? (equal? (key-event-modifier event) key-modifier-ctrl)]
             [binding (find-binding event ch ctrl?)])
        (unless (and (char? ch) (equal? ch #\g))
          (set! *pending-g* #f))
        (if binding ((binding-action binding)) event-result/consume))
      event-result/ignore))

;; ===== Help =====

(define (status-show-help!)
  (show-table! "Git status keys"
               (map (lambda (b) (list (binding-label b) (binding-description b))) *keymap*)))
