# Visible session-pane starts

The default stage path is not a loop that waits for one SSH connection before
starting the next. `LayoutTabView` mounts the selected tab (and keeps visited
tabs mounted); `SessionTerminalWrapper` presents a stage. The director hears
state from the shared `state - --watch --host HOST` process. A sleeping pane may
first need `screen NAME@HOST`. Then the director installs a sized Ghostty PTY
running `sm-session attach NAME@HOST --no-screen`. The CLI selects the holder or
SSH route. Allocating the Swift view does **not** mean that process has started,
nor does receiving `ready` mean the PTY has produced a frame.

Admission now covers cold snapshot/attach work through reveal, not just building
views. The limits are four per host and eight per app. Hiding an unfinished
pane abandons its request; hiding an established one keeps its surface under
the existing parking policy. A fresh ready pane has no prior frame to protect:
it shows the first nonempty output rather than waiting an extra quiet interval.
Parked/waking and reconnecting panes retain their separate presentation rules.
Shell panes and the opt-out non-stage path are not benchmarked or capped here.

## Measurements

Apple M5, debug, cached GhosttyTerminal v0.2.3, one mock host. Real director,
shared state subprocess, Ghostty views, sized PTYs and launch commands; only
the session backend is replaced. Every attach logs a start, sleeps 350 ms,
logs completion, prints its frame and remains connected. Thus peak is overlapping
**backend starts**, not total living PTYs or an inferred CPU/RSS number.

Medians of three alternating baseline/current runs, fresh isolated home and
test process in a new OS session with no controlling terminal. Four panes are
measured first; eight fresh panes then share the warmed process. First/all are
elapsed from `begin` to the first/all uncovered live surfaces.

| Panes | First frame before → after | All frames before → after | Peak before → after |
|---|---:|---:|---:|
| 4 | 725 → 474 ms | 725 → 485 ms | 4 → 4 |
| 8 | 662 → 412 ms | 710 → 825 ms | 8 → 4 |

Eight connections on this uniform backend finish **later** in two waves;
the trade is faster first output and half the peak. The test does not measure
real network latency, renderer FPS, or production resource consumption.
The baseline is `a1d18e7`, plus the benchmark and substitution of
`stage.live?.isShown`/`stage.scene?.isShown` for two `stage.isShown` references
that do not compile against the pinned framework. No changes to the dependency.

There was a separate CLI-launch stall: with a controlling terminal the baseline
spent 3.007 s in main-thread submission, with the background interactive zsh
observed stopped (`T`, pgrp different from the foreground tty group). Disabling
job control for that PATH probe retained `.zshrc` PATH entries; resolving it off
main reduced submission to <1 ms. The 3 s saving does **not** apply to a
Finder-like launch (baseline median 9 ms for submission).

The switch regression holds four old-tab backends silent with another four
pending, then selects a new pane on the same host. It revealed in 457 ms in
the recorded run, without releasing the old backends manually. The queued and
never-shown panes did not launch, and the selected pane kept focus and reused
its surface on a warm return.

```sh
SM_CAPTURE=1 scripts/test-isolated.sh --disable-automatic-resolution --filter VisiblePaneLaunchTests
```

The test prints submit/first/all times and peak; only behavioral invariants
(overlap, cap, deduplication, visibility, usable text and focus) are assertions.
