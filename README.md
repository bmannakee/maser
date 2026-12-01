# maser

A native macOS app for reviewing GitHub pull requests.

maser talks to GitHub through the [`gh` CLI](https://cli.github.com), so it uses whatever account `gh` is logged in to and never stores credentials itself.

## Requirements

- macOS 26 or later; Xcode 26 or its command-line tools (Swift 6.2 or later)
- `gh`, logged in (`gh auth login`)

## Running

```sh
swift run Maser                                   # review queue
swift run Maser https://github.com/owner/repo/pull/123   # open a PR directly
```

To use it as a regular app (Dock icon, Spotlight, Login Items), build `Maser.app`:

```sh
scripts/bundle                    # builds .build/Maser.app, signed for this Mac
cp -R .build/Maser.app /Applications/
```

The bundle is signed ad hoc, with no developer account. Built on the Mac that runs it, it isn't quarantined, so Gatekeeper doesn't ask about it.

To install a signed, notarized release without building anything (macOS 26 or later, no admin rights).:

```sh
curl -fsSL https://raw.githubusercontent.com/bmannakee/maser/main/scripts/install.sh | sh
```

[docs/install.md](docs/install.md) says what it checks and how to update or remove maser, and is written so a coding
agent can follow it. [docs/releasing.md](docs/releasing.md) is how a release is made.

The queue lists open PRs in sections: **Review requested**, **Yours** and **Involving you** (you commented, were
mentioned or are assigned), plus any searches you add to `config.toml`. A PR shows only in the first section that finds
it, and empty sections are hidden. Type `/` (or ⌘F) to filter by title, repository, author or `#number`; Esc clears the
filter. Move with `j`/`k` and jump between sections with `]`/`[`.

The queue starts on the next review to do: at launch, after each refresh, and after you submit a review, it selects the
first PR in Review requested and shows it beside the queue. A PR you've just reviewed is skipped while GitHub still lists
it. It leaves you alone while you're working in a review, and never moves away from one with text you haven't posted.

When Review requested finds nothing and no review is open, the right pane says so ("No reviews requested. Nice
work!") under the mark, with nothing else. It says so only after that search succeeds: a failed search shows its error
in the queue instead. When every search finds nothing, the queue lists the searches with a count of 0.

The queue sits in the main window's sidebar, with the selected PR's review beside it. Clicking a PR, or pressing Return
on it, shows it and moves the keys to the review. The queue takes the keys back only when you press ⌘0 (or `g p`),
which also brings the main window forward from anywhere, or `e`, which shows and hides it; Esc in the queue goes back to
the review. `/` filters the queue only while it has the keys; ⌘F works from anywhere. While the queue has the keys, the ones it doesn't use
still reach the open review, and the ones that only mean something in a review (`g o`, `g f`, `g a`, `c`, `S`) first open
the highlighted PR and give it the keys, so there's no need to press Return first: `g f` lands in the diff, `g a` in the
message box, and `c` and `S` act on the PR you're looking at. Reviews you've opened stay loaded, so switching between PRs is
instant. When a refresh drops the open PR from the queue (merged or closed, say), its review closes, unless it has text
you haven't posted; then it stays, with a note. ⌥Return, or Open in New Window in the context menu, opens a PR in a window of its own, to compare two side by
side. ⌘O opens any PR by URL. Each review has tabs:

- **Overview** — title, description, comments and reviews (rendered by GitHub), plus mergeability, review status, CI checks and labels.
  The header says how long ago these were loaded ("Loaded 3 minutes ago"); `r` loads them again.
  Write a comment in the box at the bottom (`c` to jump there, ⌘↩ to post, Esc to leave it); **Quote reply** on any comment quotes it into your draft.
- **Files** — changed files, diff, and inline review comments. The path of the file shown is above its diff, with the
  lines it adds and removes. Selecting a comment thread scrolls the diff to its line. `/` filters the file tree by path
  (every word must match, so `tests tree` finds `Tests/FileTreeTests.swift`), which helps with a PR of a hundred files;
  the box says how many files it leaves, `]`/`[` move among those, Return keeps the filter and Esc clears it.
  Move the line cursor with `j`/`k` (or click the line numbers), select a range with `V` (or shift-click), and press `c` to comment;
  `R` replies to the selected thread. Line comments collect in a pending review, visible only to you, until you
  **Finish Review** (`S`, toolbar) as Comment, Approve or Request changes. Replies join the pending review if you have one;
  otherwise they post immediately (GitHub's rule). If someone pushes after the diff loaded, maser won't post a line
  comment or submit the review until you refresh (`r`), so nothing lands on a line or commit you haven't seen. A line
  comment then needs `c` on its line again; the text is kept. Every post button names the account `gh` will post as
  ("Comment as @you"), and Finish Review names the PR too. If `gh` switches accounts while maser is open, the next post
  is refused and the new account shown, so you never post as an account you weren't shown.
  Text you haven't posted (a comment, line comment, reply or review summary) is saved as you type and comes back when
  you open the PR again, even after a crash or quit. It's cleared once posted or discarded; the files are in
  `~/Library/Application Support/dev.maser.Maser/Unsent`.
  `z a` shows the whole file instead of just the changed hunks (`z R` for every file, `z M` to go back); hunk
  navigation still jumps between the changes. GitHub only takes comments on lines in the diff, so the extra lines are
  for reading.
- **Agent** — a conversation about the PR with an agent: your own `claude`, run by maser. It reads the PR (description,
  commits, threads, the whole diff) and a read-only checkout of the PR's head commit, and nothing else: no shell, no web,
  no writes. It's off until you allow the PR's owner in `[agent] allow` (below). `g a` opens the tab with the message
  box ready to type in; `c` jumps back to it, ⌘↩ sends. Every file it reads and every tool it calls is listed, with what was refused. The header shows what it can
  read, the model and effort (changeable for this PR), and what the conversation has cost. If someone pushes, the
  conversation is marked as about the older commit until your next message moves the agent on. Conversations survive
  quitting. Ask for a diagram, such as the state machine a PR changes, and it appears on the canvas beside the
  conversation, labeled as the agent's at its commit. Each element lists the lines it comes from; maser checks them
  against the checkout and the diff, outlines anything that doesn't match, and tells the agent. Diagrams are Mermaid,
  or, if you ask for a Blueprint diagram, drawn natively: pan and zoom with the trackpad, click an element to select
  it in the list, and double-click or ⌘-click it to open its lines. On this tab `]`/`[`
  move between diagrams, `j`/`k` between elements, Return opens the selected element's lines (in the Files tab when
  they're in the diff), and `i` hides the canvas. The agent can add line comments to your pending review: they end
  with a line saying an agent drafted them (and which model), carry an **Agent** badge in the comments pane, and Finish
  Review asks before submitting any you haven't opened (`n` in the Files tab opens them).

## Keyboard

Every action is a command you can trigger two ways:

- **Menu shortcuts** (always available), e.g. ⌘1 / ⌘2 / ⌘3 for the Overview / Files / Agent tabs.
- **Vim-style keys**, active whenever you're not typing in a text field.

| Action | Menu | Vim-style |
| --- | --- | --- |
| Open pull request | ⌘O | |
| Refresh | ⌘R | `r` |
| Filter the queue | ⌘F | `/` |
| Filter the Files tab's tree by path (while the review has the keys) | | `/` |
| Show the queue and give it the keys (from anywhere) | ⌘0 | `g p` |
| Show/hide the queue | | `e` |
| Open the selected PR (queue) / in a new window | | `enter` / `opt+enter` |
| Open on GitHub | ⇧⌘O | `o` |
| Comment (Overview: on the PR; Files: on the cursor line or selection) | ⌥⌘C | `c` |
| Reply to the selected thread | | `R` |
| Finish review | ⌥⌘R | `S` |
| Overview / Files / Agent tab | ⌘1 / ⌘2 / ⌘3 | `g o` / `g f` / `g a` |
| Show/hide comments | ⌥⌘0 | `i` |
| Next / previous line (Files), or PR (queue) | | `j` / `k` |
| Select lines / cancel selection | | `V` / `esc` |
| Next / previous hunk | | `}` / `{` |
| Show full file / only changes (this file) | ⌥⌘E | `z a` |
| Show all files in full / only changes | | `z R` / `z M` |
| Next / previous file, or queue section | ⌥⌘↓ / ⌥⌘↑ | `]` / `[` |
| Next / previous comment thread | ⌃⌘↓ / ⌃⌘↑ | `n` / `N` |
| Scroll diff down / up a page | | `ctrl+f` or `space` / `ctrl+b` or `shift+space` |
| Scroll diff down / up half a page | | `ctrl+d` / `ctrl+u` |
| Scroll diff down / up a line | | `ctrl+e` / `ctrl+y` |
| Top / bottom of diff, or first / last PR (queue) | | `g g` / `G` |
| Open config file | ⌘, | |
| Keyboard shortcuts | ⌘/ | `?` |

Help → Keyboard Shortcuts (or `?`) lists the bindings currently in effect.

## Configuration

maser reads `~/.config/maser/config.toml` (or `$XDG_CONFIG_HOME/maser/config.toml`), so it can live in your dotfiles; symlinks are fine. ⌘, opens it, creating a fully commented template listing every command on first use. Changes apply as soon as you save; mistakes show up in a banner in each window, and a file that doesn't parse leaves the previous bindings in place.

```toml
[keys]                          # menu shortcuts: need cmd, ctrl or opt
next-file = "cmd+ctrl+j"
refresh = "none"                # remove a shortcut

[keys.normal]                   # vim-style keys
next-file = ["j", "down"]       # several bindings
show-overview = "g g"           # sequences: space-separated keystrokes
previous-thread = "ctrl+p"

[diff]
view = "full"                   # open files in full; the default is "hunks"

[github]
gh = "~/.local/bin/gh"          # only if Maser can't find gh
timeout = 60                    # seconds to wait for gh before giving up; a diff gets twice as long
hosts = ["github.example.com"]  # hosts the queue searches; default: every host gh is logged in to

[queue]
sections = ["review-requested", "yours"]   # built-in sections to show; default adds "involving"
searches = [                               # more sections, in GitHub's search syntax
  { name = "maser", query = "repo:bmannakee/maser", host = "github.com" },   # only on this host
  { name = "Team", query = "org:my-org team-review-requested:my-org/backend" },
]
```

Queue searches show open PRs unless the query picks a state (`is:closed`, `is:merged`). Quote phrases as on GitHub,
with TOML escapes: `query = "label:\"needs review\""`. Hover a section's heading to see its query.

The queue searches every host `gh` is logged in to (`gh auth status`), each as the account `gh` has active there
(`gh auth switch` changes it), unless `[github] hosts` lists the hosts to search. Each section runs on every host, unless
its search names a `host`. The top of the queue names each host and account it searched, and with more than one host each
section's heading names its host. A host that fails (not logged in, VPN down) shows why in its own sections; the others
still load.

maser looks for `gh` in Homebrew, MacPorts, Nix, `~/.local/bin` and mise or asdf shims, then asks your login shell. Set `[github] gh` if it's somewhere else.

The review agent is configured in `[agent]`. It runs your own `claude` (Claude Code, signed in) and is off for every PR
until `allow` names the PR's owner (`"my-name"`, on github.com), a host (`"github.example.com"`) or a host
and owner (`"github.example.com/my-org"`). Allow only code whose owner lets you send it to the model provider. The other
settings are `claude` (its path), `model`, `effort` (`low` to `max`), `max_budget_usd` (per turn; default 2) and
`repositories` (folders holding your clones: the agent's checkout is fetched from your clone when one is found, which
only reads it, and otherwise from GitHub through `gh`; and a PR whose diff GitHub won't serve, over 20,000 lines, is read from your clone, or with none, fetched from GitHub
without file contents, which is slower the first time). See [docs/design/review-agent.md](docs/design/review-agent.md).

Keys are characters (`j`, `J` for shift+j, `?`), named keys (`up`, `down`, `left`, `right`, `enter`, `tab`, `space`, `esc`, `backspace`, `delete`, `pageup`, `pagedown`, `home`, `end`), optionally with `ctrl+`, `opt+`, `shift+`, `cmd+` (menu shortcuts only). Binding keys to a command takes them away from whatever had them by default. Esc cancels a half-typed sequence.

To debug bindings: `/usr/bin/log stream --predicate 'subsystem == "dev.maser"' --level debug`.

## Tests

```sh
swift test
MASER_LIVE_TESTS=1 swift test   # also hits GitHub via gh
MASER_LIVE_WRITE_TESTS=1 swift test   # creates and deletes a pending review on bmannakee/maser#1
```
