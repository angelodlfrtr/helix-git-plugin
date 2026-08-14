#!/usr/bin/env bash
#
# Runs the plugin's checks with a plain `steel` interpreter, outside Helix.
#
# Helix's API only exists inside the editor, so this builds a throwaway
# STEEL_HOME whose `helix` cog is a set of generated stubs, copies the plugin
# into it, creates a fixture repository, and runs tests/smoke.scm against it.
#
# Usage: tests/run-tests.sh
set -euo pipefail

PLUGIN=$(cd -- "$(dirname -- "$0")/.." && pwd)
COGS=${STEEL_HOME:-$HOME/.steel}/cogs
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

FAKE=$WORK/steel-home
REPO=$WORK/repo
mkdir -p "$FAKE/cogs/helix" "$FAKE/cogs/zzglobals" "$FAKE/cogs/helix-git-plugin"

cog_manifest() { # $1 = directory, $2 = package name
  cat > "$1/cog.scm" <<EOF
(define package-name '$2)
(define version "0.0.0")
(define dependencies '())
(define dylibs '())
EOF
}

# ----- stub the Helix API -------------------------------------------------
# Every name the real cog provides becomes a no-op, except the handful the
# tests need to behave for real (below).
HANDWRITTEN='^(event-result/.*|set-status!|set-error!|set-warning!|enqueue-thread-local-callback|cursor-position|get-helix-cwd|get-current-line-number|theme-scope-ref|area|area-x|area-y|area-width|area-height|key-event.|key-event-char|key-event-modifier|key-modifier-ctrl|key-event-escape.|key-event-backspace.|key-event-enter.|key-event-tab.|key-event-up.|key-event-down.|key-event-page-up.|key-event-page-down.)$'

for module in components misc editor static commands; do
  {
    echo ";; generated stub for helix/$module.scm"
    grep -oE '^\(provide[ ]+[^)]*' "$COGS/helix/$module.scm" \
      | sed 's/^(provide[ ]*//' | tr ' ' '\n' \
      | grep -vE '^$|^\(' | sort -u | grep -vE "$HANDWRITTEN" \
      | while read -r name; do
          echo "(provide $name)"
          echo "(define ($name . args) #f)"
        done
  } > "$FAKE/cogs/helix/$module.scm"
done

cat >> "$FAKE/cogs/helix/components.scm" <<'EOF'
(provide theme-scope-ref area area-x area-y area-width area-height
         key-event? key-event-char key-event-modifier key-modifier-ctrl
         key-event-escape? key-event-backspace? key-event-enter? key-event-tab?
         key-event-up? key-event-down? key-event-page-up? key-event-page-down?)
(define (theme-scope-ref scope) (list 'style scope))
(define (area x y w h) (list 'area x y w h))
(define (area-x a) (list-ref a 1))
(define (area-y a) (list-ref a 2))
(define (area-width a) (list-ref a 3))
(define (area-height a) (list-ref a 4))
;; a key event is (key <char or symbol> <modifier or #f>)
(define (key-event? e) (and (list? e) (not (null? e)) (equal? (car e) 'key)))
(define (key-event-char e) (list-ref e 1))
(define (key-event-modifier e) (list-ref e 2))
(define key-modifier-ctrl 'ctrl)
(define (named-key? e name) (and (key-event? e) (equal? (list-ref e 1) name)))
(define (key-event-escape? e) (named-key? e 'escape))
(define (key-event-backspace? e) (named-key? e 'backspace))
(define (key-event-enter? e) (named-key? e 'enter))
(define (key-event-tab? e) (named-key? e 'tab))
(define (key-event-up? e) (named-key? e 'up))
(define (key-event-down? e) (named-key? e 'down))
(define (key-event-page-up? e) (named-key? e 'page-up))
(define (key-event-page-down? e) (named-key? e 'page-down))
;; distinct values, so a test can tell "consumed" from "closed"
(provide event-result/consume event-result/close event-result/ignore
         event-result/consume-without-rerender event-result/ignore-and-close)
(define event-result/consume 'consume)
(define event-result/close 'close)
(define event-result/ignore 'ignore)
(define event-result/consume-without-rerender 'consume-without-rerender)
(define event-result/ignore-and-close 'ignore-and-close)
EOF

cat >> "$FAKE/cogs/helix/misc.scm" <<'EOF'
(provide set-status! set-error! set-warning! enqueue-thread-local-callback cursor-position)
(define (set-status! message) (displayln (list 'status message)))
(define (set-error! message) (displayln (list 'error message)))
(define (set-warning! message) (displayln (list 'warning message)))
(define (enqueue-thread-local-callback thunk) (thunk))
(define (cursor-position) 0)
EOF

cat >> "$FAKE/cogs/helix/static.scm" <<'EOF'
(provide get-helix-cwd get-current-line-number)
(define (get-helix-cwd) (env-var "GIT_PLUGIN_TEST_CWD"))
(define (get-current-line-number) 0)
EOF

cat > "$FAKE/cogs/helix/ext.scm" <<'EOF'
;; stub for helix/ext.scm
(require "steel/sync")
(provide hx.with-context hx.block-on-task running-on-main-thread?)
;; Helix runs these callbacks one at a time on the main thread; here they run
;; on the worker thread, so a lock stands in for that serialisation.
(define context-lock (mutex))
(define (hx.with-context thunk)
  (let ([guard (lock-acquire! context-lock)])
    (let ([result (thunk)])
      (lock-release! guard)
      result)))
(define (hx.block-on-task f) (f))
(define (running-on-main-thread?) #f)
EOF

cog_manifest "$FAKE/cogs/helix" helix

# names the Helix engine registers outside of any module
cat > "$FAKE/cogs/zzglobals/globals.scm" <<'EOF'
(provide helix-find-workspace)
(define (helix-find-workspace) (env-var "GIT_PLUGIN_TEST_CWD"))
EOF
cog_manifest "$FAKE/cogs/zzglobals" zzglobals

# ----- copy the plugin ----------------------------------------------------
for file in "$PLUGIN"/*.scm; do
  { echo '(require "zzglobals/globals.scm")'; cat "$file"; } \
    > "$FAKE/cogs/helix-git-plugin/$(basename "$file")"
done
# let the tests reach the view internals without widening the plugin's own API
cat >> "$FAKE/cogs/helix-git-plugin/status.scm" <<'EOF'
(provide status-render status-handle-event status-cursor cursor-index current-row)
EOF
cat >> "$FAKE/cogs/helix-git-plugin/ui.scm" <<'EOF'
(provide menu-render menu-handle-event lines-render lines-handle-event
         table-render input-render input-cursor input-handle-event confirm-render
         confirm-handle-event)
EOF

# ----- fixture repository: one of every status the parser handles ---------
mkdir -p "$REPO/sub"
git -C "$REPO" init -q -b main
git -C "$REPO" config user.email test@example.com
git -C "$REPO" config user.name "Test"
git -C "$REPO" config commit.gpgsign false
printf 'one\n' > "$REPO/committed.txt"
printf 'gone\n' > "$REPO/deleted.txt"
printf 'old\n' > "$REPO/old.txt"
git -C "$REPO" add -A
git -C "$REPO" commit -qm "initial commit"
printf 'one\ntwo\n' > "$REPO/committed.txt"      # unstaged modification
rm "$REPO/deleted.txt"                            # unstaged deletion
git -C "$REPO" mv old.txt new.txt                 # staged rename
printf 'fresh\n' > "$REPO/staged.txt"
git -C "$REPO" add staged.txt                     # staged new file
printf 'hello\n' > "$REPO/with space.txt"         # untracked, awkward name
printf 'nested\n' > "$REPO/sub/nested.txt"        # untracked, inside a directory

export STEEL_HOME=$FAKE
export GIT_PLUGIN_TEST_CWD=$REPO/sub              # exercises the root walk
export GIT_PLUGIN_TEST_REPO=$REPO

steel "$PLUGIN/tests/smoke.scm" 2>&1 | tee "$WORK/output.txt"
grep -q "all checks passed" "$WORK/output.txt"
