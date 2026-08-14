;;; Shared rendering helpers and the overlays every git action reuses:
;;; a text prompt, a yes/no confirmation, a transient key menu and a scrollable
;;; text pager.

(require "helix/components.scm")
(require "helix/misc.scm")
(require "helix-git-plugin/util.scm")

(provide theme-style
         diff-line-style
         centered-area
         render-panel!
         show-input!
         show-confirm!
         menu-item
         show-menu!
         show-lines!
         show-table!)

;; ===== Styles =====

;; Look up `scope`, falling back to `fallback` and finally to plain text, so a
;; theme that omits e.g. `diff.plus` still renders.
(define (theme-style scope fallback)
  (or (scope-ref scope) (scope-ref fallback) (scope-ref "ui.text")))

(define (scope-ref scope)
  (with-handler (lambda (err) #f) (theme-scope-ref scope)))

;; Colour a unified diff line by the marker `indent` columns into it.
(define (diff-line-style line indent)
  (let ([marker (if (> (string-length line) indent) (string-ref line indent) #\space)])
    (cond [(equal? marker #\+) (theme-style "diff.plus" "string")]
          [(equal? marker #\-) (theme-style "diff.minus" "error")]
          [(equal? marker #\@) (theme-style "diff.delta" "warning")]
          [else (theme-style "ui.text.focus" "ui.text")])))

;; ===== Panels =====

;; Centre a `width` x `height` panel inside `rect`, clamped to fit.
(define (centered-area rect width height)
  (let* ([w (min width (max 1 (- (area-width rect) 4)))]
         [h (min height (max 1 (- (area-height rect) 2)))])
    (area (halve (- (area-width rect) w)) (halve (- (area-height rect) h)) w h)))

;; Clear `panel`, draw its border and title, and return the width available for
;; content inside the border.
(define (render-panel! frame panel title)
  (let ([bg (theme-style "ui.background" "ui.text")]
        [inner (max 1 (- (area-width panel) 4))])
    (buffer/clear-with frame panel bg)
    (block/render frame panel (make-block bg (theme-style "ui.window" "ui.text") "all" "rounded"))
    (frame-set-string! frame
                       (+ (area-x panel) 2)
                       (area-y panel)
                       (str-truncate (string-append " " title " ") inner)
                       (theme-style "ui.statusline.normal" "ui.text"))
    inner))

;; ===== Text prompt =====

(define *input-prompt* "")
(define *input-buffer* "")
(define *input-callback* #f)

(struct InputState ())

;; Ask for a line of text. `callback` receives it when the user hits enter, and
;; is dropped when they escape.
(define (show-input! prompt initial callback)
  (set! *input-prompt* prompt)
  (set! *input-buffer* initial)
  (set! *input-callback* callback)
  (push-component!
   (new-component! "git-input" (InputState) input-render
                   (hash "handle_event" input-handle-event
                         "cursor" input-cursor))))

(define (input-area rect) (centered-area rect 60 5))

(define (input-render state rect frame)
  (let* ([panel (input-area rect)]
         [inner (render-panel! frame panel *input-prompt*)])
    (frame-set-string! frame
                       (+ (area-x panel) 2)
                       (+ (area-y panel) 2)
                       (str-truncate *input-buffer* inner)
                       (theme-style "ui.text" "ui.text"))))

(define (input-cursor state rect)
  (let ([panel (input-area rect)])
    (position (+ (area-y panel) 2)
              (+ (area-x panel) 2 (string-length *input-buffer*)))))

(define (input-handle-event state event)
  (cond
    [(key-event-enter? event)
     (let ([value *input-buffer*]
           [callback *input-callback*])
       (set! *input-callback* #f)
       (when callback (enqueue-thread-local-callback (lambda () (callback value))))
       event-result/close)]
    [(key-event-escape? event)
     (set! *input-callback* #f)
     event-result/close]
    [(key-event-backspace? event)
     (let ([len (string-length *input-buffer*)])
       (when (> len 0)
         (set! *input-buffer* (substring *input-buffer* 0 (- len 1)))))
     event-result/consume]
    [(key-event? event)
     (let ([ch (key-event-char event)])
       (when (char? ch)
         (set! *input-buffer* (string-append *input-buffer* (string ch)))))
     event-result/consume]
    [else event-result/consume]))

;; ===== Confirmation =====

(define *confirm-prompt* "")
(define *confirm-callback* #f)

(struct ConfirmState ())

;; Ask a yes/no question on the status line. `callback` receives #t only when
;; the user answers with `y`.
(define (show-confirm! prompt callback)
  (set! *confirm-prompt* prompt)
  (set! *confirm-callback* callback)
  (push-component!
   (new-component! "git-confirm" (ConfirmState) confirm-render
                   (hash "handle_event" confirm-handle-event))))

(define (confirm-render state rect frame)
  (let ([width (area-width rect)]
        [y (- (area-height rect) 1)]
        [style (theme-style "ui.statusline.normal" "ui.text")])
    (frame-set-string! frame 0 y (make-string width #\space) style)
    (frame-set-string! frame 0 y (str-truncate *confirm-prompt* (- width 1)) style)))

(define (confirm-handle-event state event)
  (if (key-event? event)
      (let ([ch (key-event-char event)]
            [callback *confirm-callback*])
        (set! *confirm-callback* #f)
        (when callback
          (enqueue-thread-local-callback
           (lambda () (callback (and (char? ch) (equal? ch #\y))))))
        event-result/close)
      event-result/ignore))

;; ===== Transient key menu =====

;; One entry of a menu: the key that triggers it, what it does, and the thunk
;; run when it is pressed.
(define (menu-item key label action) (list key label action))
(define (menu-item-key item) (list-ref item 0))
(define (menu-item-label item) (list-ref item 1))
(define (menu-item-action item) (list-ref item 2))

(define *menu-title* "")
(define *menu-items* '())

(struct MenuState ())

;; Show a magit style transient: a titled list of single key actions.
(define (show-menu! title items)
  (set! *menu-title* title)
  (set! *menu-items* items)
  (push-component!
   (new-component! "git-menu" (MenuState) menu-render
                   (hash "handle_event" menu-handle-event))))

(define (menu-render state rect frame)
  (let* ([panel (centered-area rect 50 (+ (length *menu-items*) 3))]
         [inner (render-panel! frame panel *menu-title*)]
         [key-style (theme-style "ui.menu.selected" "ui.text")]
         [text-style (theme-style "ui.text" "ui.text")]
         [last-row (- (+ (area-y panel) (area-height panel)) 1)])
    (let loop ([items *menu-items*] [row (+ (area-y panel) 1)])
      (unless (or (null? items) (>= row last-row))
        (frame-set-string! frame (+ (area-x panel) 2) row
                           (string-append "[" (string (menu-item-key (car items))) "] ")
                           key-style)
        (frame-set-string! frame (+ (area-x panel) 6) row
                           (str-truncate (menu-item-label (car items)) (- inner 4))
                           text-style)
        (loop (cdr items) (+ row 1))))))

(define (menu-handle-event state event)
  (if (key-event? event)
      (let ([ch (key-event-char event)])
        (cond
          [(key-event-escape? event) event-result/close]
          [(and (char? ch) (equal? ch #\q)) event-result/close]
          [(char? ch)
           (let ([hit (filter (lambda (item) (equal? (menu-item-key item) ch)) *menu-items*)])
             (if (null? hit)
                 event-result/consume
                 (begin
                   (enqueue-thread-local-callback (menu-item-action (car hit)))
                   event-result/close)))]
          [else event-result/consume]))
      event-result/ignore))

;; ===== Scrollable pager =====

(define *lines-title* "")
(define *lines* '())
(define *lines-offset* 0)
(define *lines-height* 10)

(struct LinesState ())

;; Show `lines` in a scrollable panel — used for logs and diffs, which are too
;; long to squeeze into the status line.
(define (show-lines! title lines)
  (set! *lines-title* title)
  (set! *lines* (if (null? lines) (list "(no output)") lines))
  (set! *lines-offset* 0)
  (push-component!
   (new-component! "git-lines" (LinesState) lines-render
                   (hash "handle_event" lines-handle-event))))

(define (lines-area rect)
  (centered-area rect (- (area-width rect) 8) (- (area-height rect) 4)))

(define (lines-render state rect frame)
  (let* ([panel (lines-area rect)]
         [inner (render-panel! frame panel *lines-title*)]
         [height (max 1 (- (area-height panel) 2))])
    (set! *lines-height* height)
    (let loop ([visible (list-take-up-to (list-drop-up-to *lines* *lines-offset*) height)]
               [row (+ (area-y panel) 1)])
      (unless (null? visible)
        (frame-set-string! frame (+ (area-x panel) 2) row
                           (str-truncate (car visible) inner)
                           (diff-line-style (car visible) 0))
        (loop (cdr visible) (+ row 1))))))

(define (lines-handle-event state event)
  (if (key-event? event)
      (let ([ch (key-event-char event)])
        (cond
          [(key-event-escape? event) event-result/close]
          [(key-event-enter? event) event-result/close]
          [(or (key-event-down? event) (equal? ch #\j)) (lines-scroll! 1) event-result/consume]
          [(or (key-event-up? event) (equal? ch #\k)) (lines-scroll! -1) event-result/consume]
          [(key-event-page-down? event) (lines-scroll! *lines-height*) event-result/consume]
          [(key-event-page-up? event) (lines-scroll! (- *lines-height*)) event-result/consume]
          [(equal? ch #\G) (lines-scroll! (length *lines*)) event-result/consume]
          [(equal? ch #\g) (set! *lines-offset* 0) event-result/consume]
          [(equal? ch #\q) event-result/close]
          [else event-result/consume]))
      event-result/ignore))

(define (lines-scroll! delta)
  (let ([last (max 0 (- (length *lines*) *lines-height*))])
    (set! *lines-offset* (min last (max 0 (+ *lines-offset* delta))))))

;; ===== Two column table =====

(define *table-title* "")
(define *table-rows* '())

(struct TableState ())

;; Show a static two column reference table, e.g. the keybinding help.
;; `rows` is a list of (left right) pairs.
(define (show-table! title rows)
  (set! *table-title* title)
  (set! *table-rows* rows)
  (push-component!
   (new-component! "git-table" (TableState) table-render
                   (hash "handle_event" table-handle-event))))

(define (table-render state rect frame)
  (let* ([panel (centered-area rect 54 (+ (length *table-rows*) 3))]
         [inner (render-panel! frame panel *table-title*)]
         [left-style (theme-style "ui.menu.selected" "ui.text")]
         [right-style (theme-style "ui.text" "ui.text")]
         [last-row (- (+ (area-y panel) (area-height panel)) 1)])
    (let loop ([rows *table-rows*] [row (+ (area-y panel) 1)])
      (unless (or (null? rows) (>= row last-row))
        (frame-set-string! frame (+ (area-x panel) 2) row
                           (str-pad-right (list-ref (car rows) 0) 12)
                           left-style)
        (frame-set-string! frame (+ (area-x panel) 15) row
                           (str-truncate (list-ref (car rows) 1) (max 1 (- inner 13)))
                           right-style)
        (loop (cdr rows) (+ row 1))))))

(define (table-handle-event state event)
  (if (key-event? event) event-result/close event-result/ignore))
