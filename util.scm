;;; Small pure helpers shared by the rest of the plugin.
;;;
;;; Nothing in here touches the Helix API, so this module can be loaded by a
;;; bare `steel` interpreter — see `tests/run-tests.sh`.

(provide str-truncate
         str-pad-right
         str-lines
         str-first-line
         str-blank?
         halve
         list-take-up-to
         list-drop-up-to
         path-parent
         path-join)

;; Shorten `s` to at most `width` columns, marking the cut with an ellipsis.
(define (str-truncate s width)
  (if (or (<= width 0) (<= (string-length s) width))
      s
      (string-append (substring s 0 (max 1 (- width 1))) "…")))

;; Extend `s` with spaces so it occupies at least `width` columns.
(define (str-pad-right s width)
  (let ([len (string-length s)])
    (if (>= len width) s (string-append s (make-string (- width len) #\space)))))

;; Split `s` on newlines, dropping empty lines (git output is newline
;; terminated, so the last split is almost always empty).
(define (str-lines s)
  (filter (lambda (line) (> (string-length line) 0)) (split-many s "\n")))

(define (str-first-line s)
  (let ([lines (str-lines s)])
    (if (null? lines) "" (car lines))))

(define (str-blank? s)
  (= (string-length (trim s)) 0))

(define (halve n)
  (if (< n 2) 0 (quotient n 2)))

;; `take`/`drop` that clamp instead of erroring when the list is too short.
(define (list-take-up-to lst n)
  (if (<= n 0) '() (take lst n)))

(define (list-drop-up-to lst n)
  (cond [(or (null? lst) (<= n 0)) lst]
        [else (list-drop-up-to (cdr lst) (- n 1))]))

(define (path-parent path)
  (let loop ([i (- (string-length path) 1)])
    (cond [(< i 0) path]
          [(equal? (string-ref path i) #\/) (if (= i 0) "/" (substring path 0 i))]
          [else (loop (- i 1))])))

(define (path-join dir name)
  (string-append dir "/" name))
