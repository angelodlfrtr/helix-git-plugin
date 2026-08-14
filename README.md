# Helix Git Plugin (`helix-git-plugin`)

A Magit-inspired, interactive Git interface for the [Helix Editor](https://helix-editor.com), built with [Steel](https://github.com/mattwparas/steel) (the Scheme scripting engine embedded in Helix).

## Key Features

- **Status view (`:git` / `:git-status`)** — a full-screen interactive panel showing:
  - Branch head and upstream tracking status (ahead/behind counts)
  - Untracked files
  - Unstaged changes (`modified`, `deleted`, `typechange`, `unmerged`)
  - Staged changes (`modified`, `new file`, `deleted`, `renamed`, `copied`)
  - Stashes
  - Recent commits
- **Staging and unstaging**
  - `s`: stage the file under the cursor (or the whole section, from its header)
  - `u`: unstage the file under the cursor (or the whole section, from its header)
  - `S` / `a`: stage everything (`git add -A`)
  - `U`: unstage everything (`git reset`)
- **Discard (`x` / `d`)** — with a `Discard changes? (y/n)` confirmation. Untracked
  files are deleted, staged files are restored from HEAD, unstaged ones from the index.
- **Inline diffs (`TAB`)** — expand a diff under any file row. Staged rows show the
  index diff (`--cached`), untracked files show their contents, untracked
  directories list what is inside them.
- **Transient menus**
  - `c` **commit**: `[c]` commit with a message, `[a]` amend with a new message, `[e]` extend (`--amend --no-edit`)
  - `b` **branch**: `[b]` switch, `[c]` create and checkout, `[d]` delete
  - `P` / `p` **push**: `[p]` push, `[f]` force push (`--force-with-lease`), `[r]` push to a named remote
  - `F` / `f` **pull/fetch**: `[p]` pull, `[f]` fetch, `[r]` pull with rebase
  - `z` / `Z` **stash**: `[z]` stash (optional message), `[p]` pop, `[a]` apply, `[d]` drop
- **Log and blame**
  - `l` / `:git-log`: scrollable log of the last 100 commits with a graph
  - `:git-diff`: scrollable diff of the unstaged changes
  - `:git-blame`: blame for the line under the cursor
- **Non-blocking** — git runs off the main thread, so Helix never freezes during
  `status`, `push` or `pull`. Failures are reported with git's own message
  instead of being silently treated as success.

---

## Installation

1. Clone or copy this repository into your Steel cogs directory (usually `~/.steel/cogs/helix-git-plugin/`):

   ```sh
   mkdir -p ~/.steel/cogs
   git clone https://github.com/your-username/helix-git-plugin ~/.steel/cogs/helix-git-plugin
   ```

2. Require the plugin in your Helix Steel `init.scm` file (typically `~/.config/helix/init.scm` or `~/.steel/init.scm`):

   ```scheme
   (require "helix-git-plugin/git.scm")
   ```

---

## Example Keymaps

Add these keymap definitions to your Helix Steel `init.scm` file (make sure `(require "helix/keymaps.scm")` is present):

### 1. Global `Space g` "Git Menu" (Recommended)

```scheme
(require "helix/keymaps.scm")
(require "helix-git-plugin/git.scm")

(keymap (global)
        (normal (space (g (g ":git-status")           ; Open the status view
                          (s ":git-status")
                          (c ":git-commit")           ; Commit prompt
                          (a ":git-stage")            ; Stage current buffer file
                          (u ":git-unstage")          ; Unstage current buffer file
                          (d ":git-discard")          ; Discard changes to current file
                          (b ":git-blame")            ; Blame current line
                          (l ":git-log")              ; Log
                          (B ":git-branch")           ; Branch menu
                          (z ":git-stash")            ; Stash menu
                          (P ":git-push")             ; Push to upstream
                          (F ":git-fetch")            ; Fetch remotes
                          (p ":git-pull")))))         ; Pull from upstream
```

### 2. Standalone Quick Chords

```scheme
(keymap (global)
        (normal (C-g ":git-status")))
```

---

## Status View Keybindings

| Key | Action |
| --- | --- |
| `j` / `↓` | Move down |
| `k` / `↑` | Move up |
| `Ctrl-d` / `Ctrl-u` | Half page down / up |
| `gg` | Refresh, then go to the top |
| `G` | Go to the bottom |
| `r` | Refresh |
| `TAB` | Toggle the inline diff of the file under the cursor |
| `s` | Stage the file or section under the cursor |
| `u` | Unstage the file or section under the cursor |
| `S` / `a` | Stage everything (`git add -A`) |
| `U` | Unstage everything (`git reset`) |
| `x` / `d` | Discard changes to the file under the cursor (with confirmation) |
| `c` | Commit menu (`commit`, `amend`, `extend`) |
| `b` | Branch menu (`switch`, `create`, `delete`) |
| `P` / `p` | Push menu (`push`, `force push`, `push to remote`) |
| `F` / `f` | Pull and fetch menu (`pull`, `fetch`, `rebase`) |
| `z` / `Z` | Stash menu (`stash`, `pop`, `apply`, `drop`) |
| `l` | Log |
| `o` / `Enter` | Open the file under the cursor |
| `?` | Keybinding help |
| `q` / `Esc` | Close the status view |

Inside the log and diff pagers: `j`/`k` scroll, `g`/`G` jump to the ends, `q` or `Esc` closes.

---

## Available Commands

| Command | Description |
| --- | --- |
| `:git` or `:git-status` | Open the interactive status view |
| `:git-stage` | Stage the file in the current buffer |
| `:git-unstage` | Unstage the file in the current buffer |
| `:git-discard` | Discard changes to the file in the current buffer |
| `:git-commit` | Commit the staged changes, prompting for a message |
| `:git-blame` | Show who last changed the line under the cursor |
| `:git-diff` | Show the unstaged changes of the repository |
| `:git-log` | Show the commit log |
| `:git-branch` | Branch menu |
| `:git-stash` | Stash menu |
| `:git-push` | Push to the upstream branch |
| `:git-pull` | Pull from the upstream branch |
| `:git-fetch` | Fetch all remotes |

---

## Scripting API

Call these from your `init.scm`:

```scheme
;; Context lines shown around each hunk of an inline diff (default: 3)
(git-plugin-set-diff-context! 5)

;; Open, close or toggle the status view
(git-status-open!)
(git-status-close!)
(git-status-toggle!)

;; Show the keybinding help overlay
(git-plugin-show-help!)
```

---

## Layout

| File | Contents |
| --- | --- |
| `git.scm` | Entry point: the `:git-*` commands and the scripting API |
| `status.scm` | The status view: rendering, keymap, row actions |
| `actions.scm` | Git operations, transient menus, log and diff pagers |
| `model.scm` | Repository state and the rows the status view draws |
| `ui.scm` | Prompts, menus, pagers and shared drawing helpers |
| `exec.scm` | Running git, on and off the main thread |
| `parse.scm` | Parsing of git's porcelain output (no Helix dependencies) |
| `util.scm` | Pure string and list helpers (no Helix dependencies) |

## Tests

Helix's API only exists inside the editor, so the tests stub it out and run
everything else — parsing, the repository model, the keymap and the render pass —
under a plain `steel` interpreter against a fixture repository:

```sh
tests/run-tests.sh
```

---

## License

MIT
