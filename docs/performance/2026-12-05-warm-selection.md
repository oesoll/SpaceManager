# Warm workspace and tab selection

The sidebar button and Quick Switcher Return both call `selectWorkspace`.
It publishes the workspace and project before `TabSurfaceView` resolves the
displayed layout. `WorkspaceStorage` used to encode every window's restore
state and atomically replace `window-states.json` before the handler returned.
Selection now updates the in-memory restore record immediately, coalesces a
burst, and hands the latest snapshot to one serial writer. Structural saves
and normal quit still synchronously flush the latest state.

Tab chips and the Quick Switcher call `selectLayoutTab`; the focused window's
⌘1…9 and ⌥⌘←/→ menu actions reach the same selector via `selectTab` / `stepTab`.
`TabSurfaceView` displays the optimistic selection while previously visited
tabs stay mounted. Pane focus can also change the active tab, so both commands
are ordered per window/layout key, without waiting in the input handler.
An older watch update cannot release the optimistic selection before the
latest command's version arrives. `LayoutTabView` and the native host request
keyboard focus, but the queued responder handoff now checks the live
workspace, tab and pane rather than trusting the outgoing view's snapshot.

## Native evidence

Apple M5, debug, isolated home, 12 alternating clicks per run. Real workspace
rows, `TabSurfaceView`, AppKit window and two warmed two-pane Ghostty layouts;
the persisted fixture has 3 windows × 24 workspaces × 4 additional projects.
No SSH or cold attach is timed. Handler time is the call to `selectWorkspace`;
visible latency is input to the first changed sidebar paint sampled from the
WindowServer. It is not terminal-content paint or animation settle time.

| Run | Median handler | Median first changed frame |
| --- | ---: | ---: |
| Entry baseline, with previous-task changes intact | 1.63 ms | 15.7 ms |
| Matched control, synchronous save only | 2.29 ms | 21.3 ms |
| Final, deferred save | 0.59 ms | 24.1 ms |

The matched pair differs only in whether `selectWorkspace` requests the
deferred save. The handler recovered 1.70 ms in that pair; the frame samples
do not show a repeatable visible latency win. Other patched runs had median
sidebar paints between 12.5 and 22.8 ms.

The native regression holds an old pane-focus subprocess while the keyboard
selector changes tabs. It observes the older layout version before allowing
the final write, asserts that the warm terminal remains first responder and
that the hidden terminal never requests it, then checks the final on-disk
active tab. The restore regression checks the saved workspace after idle and
after normal quit immediately following a burst. The synchronous control
failed the restore regression's no-write-in-handler check, as intended.
The tab regression uses the real layout reader and native responders, but
substitutes an isolated subprocess for the session host; it does not measure
SSH or exercise actual remote writes.

```sh
SM_CAPTURE=1 scripts/test-isolated.sh --disable-automatic-resolution --skip-update --filter WarmSelectionTests
```
