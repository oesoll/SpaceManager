# SpaceManager

Run coding agents side by side on your Mac. Split a tab with the mouse or the `sm` command, then press **⌘J** to jump to the next agent waiting for you.

![The right pane splits in two. Claude Code opens below Codex while the pane on the left stays in place.](media/split.gif)

*An earlier build of SpaceManager. The right pane splits while the left stays in place.*

## Install through seol

**Apple Silicon · macOS 14 or later.** SpaceManager requires [seol](https://github.com/oesoll/seol#install), which installs the app, the `sm` CLI and the session layer together. Sign in to Claude Code or Codex, then paste this into the agent:

```text
Set up seol for me: read https://raw.githubusercontent.com/oesoll/seol/main/SETUP.md and follow it.
```

For a manual install, follow [seol's installation steps](https://github.com/oesoll/seol#install). Keep `~/.local/bin` on your `PATH`. You can use SpaceManager without opening Fine, which requires macOS 26.

## Open a workspace

In SpaceManager, press **⇧⌘N** and choose a project folder. A new workspace starts with one shell. Click **+** in the tab strip to add a pane to the current tab, or drag **+** to the pane edge where it should go. Press **⌘T** for a new tab.

In **Settings (⌘,) → 창 배치**, choose **정결** (default) for tabs above the panes or **기존** for tabs in a notch at the bottom left. Both layouts keep the window controls in the upper-left corner. The choice applies to all workspaces and persists across launches. Switching layouts keeps the current tab and its terminal sessions open.

Or run this from a trusted project directory to put a shell on the left and Codex on the right. Choose unused names for `demo` and `review`.

**Launch permissions:** `--ask` keeps the usual prompts for this new session. By default, `sm spawn`, `sm split --spawn` and `sm tab new --spawn` skip Claude Code and Codex approvals and bypass the Codex sandbox. A later resume can use those defaults even if the first launch used `--ask`.

```sh
sm ws new demo --cwd .
sm spawn review --kind codex --ask --create-only
sm split main.0 --ws demo --right --attach review
sm show review
```

`main.0` is the first pane in the `main` tab. `sm spawn` starts a session without a pane. `--attach` gives it a view, and `sm show` brings that view forward. For Claude Code, substitute `--kind claude`.

## Close a pane or stop an agent?

- **Close an agent pane** with `sm close review --ws demo`. The agent keeps running. Use `sm show review` to see it again. Closing a pane's own plain shell ends that shell.
- **Stop the agent** with `sm stop review`. `sm resume review` reopens the saved conversation when available.
- **Quit SpaceManager** to detach the views. After a machine reboot, seol can restart interrupted sessions from saved history, not recover live processes or shell jobs.

## Guide

<details>
<summary>Shortcuts, tabs and split panes</summary>

| Shortcut | Action |
| --- | --- |
| ⌘N / ⇧⌘N | Open a workspace window (the last one if none are open) / add a workspace |
| ⌘W | Close the focused pane, or its tab if it isn't split. Named sessions keep running; closing an unnamed shell asks first |
| ⇧⌘W / ⇧⌘T | Close a window / reopen the last closed one |
| ⌘T | Open a tab |
| ⌘1–9 or ⌥⌘← / ⌥⌘→ | Select a tab by number or move between tabs |
| ⌘D / ⇧⌘D | Split right / down |
| ⌘[ / ⌘] | Focus the previous / next pane |
| ⇧⌘Return | Zoom a pane or return to the split layout |
| ⌘J | Jump to the next pane that needs attention |

Right-click the top-right corner of a pane and choose **스플릿 뷰** (Split View) to split that particular pane. Drag the gap between panes to resize them. Drag tabs to reorder them or double-click to rename.

Drag a pane by its name or top edge, or hold ⌥⌘ and drag inside it. Drop at an edge to dock, in the center to swap, on another tab to move it there or on **+** to give it a new tab. Press Esc to cancel. A normal drag in the terminal still selects text.

Use the sidebar button to switch between workspace names and a compact rail of folder icons. The context menu changes a workspace's color. Light and dark appearance apply to the terminal palette too.

**Team presets** require a separate `orch` command. Hold **+** to open the preset picker for a new tab. The choices come from `orch team kinds`. Edit the layout and models, save the combination or confirm to launch. Ordinary panes don't need `orch`.

</details>

<details>
<summary>Questions, activity and agents without panes</summary>

A pink exclamation mark means an agent needs you. An amber triangle marks an error and a spinner means work is in progress. Tabs and workspaces show the most urgent state inside them. **⌘J** takes you to blocked or failed agents.

**내 차례** (My turn) appears at the bottom of the sidebar with a count when something is pending. Click it for the queue, a question to answer it, or a notice to open the relevant pane.

The bottom-right list shows running agents without a pane in this workspace. Hover to see who started them. Click an agent to preview it or open it in a pane or tab. From the CLI, use `sm ls --ws demo --background`.

[peer](https://github.com/oesoll/peer) reports agent states. Workspace activity also uses transcript events from Claude, Codex and Gemini. Local file watchers track changes and periodically reconcile missed events. The scanners pause when all windows are covered or minimized.

</details>

<details>
<summary>Arrange sessions from the command line</summary>

`sm ws` lists workspaces. Pass `--ws NAME` to target one explicitly. Otherwise the session layer uses `SM_WORKSPACE` or the workspace containing the current directory. A pane can be a session name, a pane ID or a tab and index such as `main.0`.

The following examples assume `demo` is open and `review` is attached:

```sh
sm layout demo
sm split review --ws demo --down --shell
sm arrange main grid --ws demo
sm tab new --ws demo --name workers
sm tab select workers --ws demo
sm show review
```

You can also attach another session with `sm tab new --ws demo --name tests --attach tests` or start one in place with `sm split review --ws demo --right --spawn lead --kind claude`. The latter uses the unattended launch settings above.

`sm arrange` supports `columns`, `rows`, `grid`, `main-left` and `main-top`. Splitting, rearranging and adding tabs normally leave the current selection alone. Use `--focus` where supported, `sm focus`, `sm tab select` or `sm show` to change it. In the printed layout, `*` marks the selected tab and focused pane.

The session layer also handles `sm ls`, `sm where`, `sm tail`, `sm attach`, `sm resume`, `sm stop` and `sm restore`. See `sm --help` for arguments.

</details>

<details>
<summary>Remote workspaces over SSH</summary>

Install seol on the other machine and configure an SSH alias in `~/.ssh/config`. Each workspace has its own destination. Use the computer icon on a selected or hovered sidebar row, or choose **실행 위치** (Run on) from its context menu. Choose **이 Mac** (This Mac), **아치 · arch** for a host configured as `arch`, or **다른 SSH 호스트…** for another alias. You can also choose a host when adding a workspace.

```sh
sm app ws remote demo server   # use the SSH alias server
sm app ws remote demo none     # switch back to this Mac
```

Changing the destination selects the layout of the same name on the other machine. It doesn't copy project files. Remote-only folders can be entered as `~/src/project`; switching back requires a local folder. Paths inside your home directory map to the remote `$HOME`. Other paths stay unchanged.

The layout and sessions live on the selected host. The session layer attaches over SSH. `ProxyCommand` and `ControlMaster` work through your SSH config. If the connection drops, the pane keeps the last frame while it retries, and sends what you typed meanwhile once it is back. A stopped session can display a dimmed frame; pressing a key there can resume it.

**Optional activity mirror:** [remote-activity-mirror.sh](scripts/remote-activity-mirror.sh) sends [a Python script](scripts/remote-activity-summary.py) over SSH to collect summaries rather than full transcripts. Summaries include the working directory, last event time and **last user message**. They are stored in `~/.space-manager/remote/<host>/activity.json` on the Mac. The remote machine doesn't need access back to your Mac.

Use `scripts/install-remote-mirror.sh <host>` to set up the launchd job or `scripts/install-remote-mirror.sh <host> --uninstall` to remove it.

</details>

<details>
<summary>Mac window, sidebar and notification commands</summary>

`sm ws` and `sm tab` work with session layouts. `sm app ws` and `sm app state` address the Mac app's own sidebar and window state.

```text
sm windows
sm window new
sm window reopen
sm window focus|close <win>
sm window appearance <win> light|dark|system
sm show|hide|toggle

sm app ws [list]
sm app ws add <path> [--name N]
sm app ws select|delete <ws>
sm app ws rename <ws> <name>
sm app ws layout-name <ws> <name>
sm app ws remote <ws> <host|none>
sm app ws move <ws> <index>
sm ws move <ws> -w <win>
sm project add|remove <ws> <path>

sm show NAME[@HOST]
sm reveal NAME[@HOST]
sm to-fine NAME[@HOST]
sm notify MESSAGE [--title TITLE] [--reply NAME@HOST]
sm notch list
sm activity
sm app state
sm ping
```

`sm app ws delete` removes the sidebar entry, leaving sessions and layout in place. `layout-name` links an entry to an existing layout. Use a workspace name, layout name, path or ID prefix. For windows use an index, ID prefix or `front`. App commands accept `--json`, `-w/--window` and `--no-focus` where applicable.

`sm reveal` is another spelling of `sm show NAME`. `sm to-fine` moves a running session to [Fine](https://github.com/oesoll/Fine); `fine move TAB sm` brings it back. **Closing a Fine tab stops the session.**

The CLI sends one newline-terminated JSON request per connection to `~/.space-manager/control.sock`, launching the app when needed. For example, `{"command":"ws.select","args":{"ws":"demo"}}` returns an object with `ok` and either `result` or `error`. See the [control router](Sources/SpaceManager/Control/).

</details>

<details>
<summary>Build from source, capture a window and measure rendering</summary>

Use full Xcode. Building the app alone doesn't install seol's session layer.

```sh
git clone https://github.com/oesoll/SpaceManager.git
cd SpaceManager
./scripts/test-isolated.sh
./scripts/package-app.sh release
```

The outputs are `.build/SpaceManager.app` and `.build/release/sm`. The seol installer normally uses a prebuilt release. When building from source, it copies the app to `/Applications` and the CLI to `~/.local/bin`.

[Package.swift](Package.swift) prefers a sibling `../GhosttyTerminal` checkout and otherwise uses the published package. The package includes a prebuilt engine. Rebuilding the engine itself requires Zig 0.17 and Xcode's Metal tools.

```text
sm capture [-w WIN] FILE.png [--rect x,y,w,h]
sm capture [-w WIN] --rect x,y,w,h --burst N [--every MS] [DIR]
sm perf keys NAME [-n COUNT]
sm perf [-w WIN] [SECONDS] [--do tab:N|tab:next|focus:next|ws:NAME] [--rect x,y,w,h]
```

`sm capture` records the app's own window without screen-recording permission. A burst reports timing and average colors. `sm perf` measures missed frames and can track when a region changes. `--do` changes the selected tab, focus or workspace, so use an unused window. `sm perf keys` types into a visible test pane to measure key-to-frame latency; its name must start with `sm-bench-`.

For an isolated tab-switch measurement:

```sh
SM_CAPTURE=1 SM_CAPTURE_SCENE=tabswitch scripts/test-isolated.sh --filter PaneCaptureTests
```

Results go to `.build/window-capture/tabswitch.json`.

</details>

<details>
<summary>How SpaceManager draws a workspace</summary>

The session layer stores tabs and their split trees in `~/.smux/state/sm/workspaces/<ws>.json` on the workspace host. The app observes changes locally with FSEvents or remotely with `sm-session watch`. It previews a drag immediately and writes the change through the session CLI on release. [TerminalAttachment](Sources/SpaceManager/Models/TerminalAttachment.swift) connects a pane to the session that `peer-hold` keeps open.

The app uses SwiftUI and AppKit. [GhosttyTerminal](https://github.com/oesoll/GhosttyTerminal), also used by Fine, renders each terminal in-process with Metal. Menlo uses system font fallback for Hangul. Both apps map ANSI colors by role and apply minimum contrast to truecolor output. SpaceManager supplies its own palette without reading the user's Ghostty settings.

The sidebar and panes use opaque backgrounds. The window reserves translucency for small floating elements. During a sidebar transition the terminal receives its final size once, rather than redrawing at each intermediate size. Previously shown tabs can stay mounted without taking input while hidden. Reduce Motion replaces layout springs with fades.

The agent picker reads Claude model IDs from the installed executable and Codex models and reasoning levels from `~/.codex/models_cache.json`, with fallback choices if discovery fails.

</details>

## Credits

- Terminal rendering uses [libghostty](https://github.com/ghostty-org/ghostty) (MIT). The surface view and input-method handling are adapted from Ghostty's macOS app.
- The tab strip and spacing between panes take cues from herdr.
- Early versions ran agents in [tmux](https://github.com/tmux/tmux) and used the [smux](https://github.com/ShawnPana/smux) skill by [ShawnPana](https://github.com/ShawnPana) for messaging. Adopted tmux agents stay there until the session layer migrates them.

[MIT License](LICENSE)

[More tools by SEOL](https://github.com/oesoll)
