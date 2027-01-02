# Wide displays in Blood Spaceman
Review of `feat/virtual-displays` at `c96f77e` with `upstream/blood` through `5ddd284`. The merge is `13e2d49`. The fullscreen correction and integration tests are in `5ca9ba8`.

**Make every visible slice a reliable destination.** Start with the first split. Then let people reach a window on either side and read it in the center without rearranging the desk.

The [virtual display design](virtual-displays.md) already covers weights, names, layouts and app rules. The gaps appear between those controls. The recommendations below are proposals.

## What happens on the first split
On one 5,120-point main display, choose `1:2:1` in Settings > Workspaces. Name the slices Chat, Code and Reference. Start with the default shared workspaces.

| Left · Chat | Center · Code | Right · Reference |
| --- | --- | --- |
| 1,280 pt | 2,560 pt | 1,280 pt |
| First non-main display | Main display | Third display |
| Workspaces 6 to 10 | Workspaces 1 to 5 | No workspace |
| Can receive a routed app | Can receive a routed app | A monitor-only rule has no destination |

The [native preset](../../pkg/spaceman/macos/mac/settings/panes.m) changes only the split. [Default assignments](../../pkg/spaceman/workspace/selector.blood) cover two outputs. The [runtime](../../pkg/spaceman/runtime/runtime.blood) omits a display with no active workspace from `visible_workspaces`.

**Available today.** Enable **Separate workspaces per display** for independent sets of 1 to 10. This changes the numbering model for all displays. To keep shared numbers, assign a workspace such as 9 to Reference. Check its current owner first. The [existing route test](../../pkg/spaceman/runtime/virtual_displays_tests.blood) starts with independent workspaces.

## Findings in priority order
The observations below come from isolated Blood tests with synthetic displays and windows. The tests use the same fixtures as the branch. No live desktop took part.

### 1. Settings can promise a route that cannot work
With shared numbers, open a new app on Code with a rule for Reference. The window stays on Code. Assign workspace 9 to Reference and repeat. The window now lands on Reference. Independent mode also succeeds.
- In shared mode, a rule with both `monitor = "Reference"` and `workspace = 1` still sends the window to Code. Workspace 1 belongs to Code.
- With independent workspaces, `monitor = "reference"` appears under Reference in Settings. The runtime requires an exact match. The window stays on Code.

[Settings](../../apps/spaceman-agent/settings/displays.blood) folds case in `settings_routed_apps_for`. [DisplayOutputs.resolve_exact](../../pkg/spaceman/runtime/types/displays.blood) compares literal names. In [per_display.blood](../../pkg/spaceman/runtime/core/per_display.blood), compare `resolve_monitor_route_workspace` with the explicit ownership check in `resolve_workspace_on_display`.

**Change.** Show the active workspace and assignment on each slice. For an unassigned slice, offer **Assign workspace** and **Separate workspaces per display**. Show the affected assignments before a change. Keep the user's choice explicit. Resolve each rule against the same outputs in Settings and the runtime. Show a conflict or a disconnected target beside the rule. Offer the exact name when only case differs.

### 2. The Apps menu can discard an existing rule
Start with an app-wide rule for workspace 3. Select that app under Reference. The edit removes `workspace = 3`. Deselect the app. The rule disappears. This differs from a rule that already contains both fields, where deselection preserves the workspace.

The [menu](../../pkg/spaceman/macos/mac/settings/panes.m) shows a checkmark. [apply_toggle_display_app](../../pkg/spaceman/config/edit/rules.blood) rewrites the matching app-wide rule. The same path can replace a pin or ignore action.

**Change.** Separate **Move this window** from **Open future windows here**. Only the second action writes a rule. Show the old action, destination and first-window or all-windows scope. Offer Undo for the edit. Check the file revision before undo so a later external edit survives.

### 3. A side Dock moves the hit target away from the visible divider
Use a 5,120-point screen with an 80-point left Dock and the same split. The first usable slice ends at x = 1,340. Its full bounds end at x = 1,280. At (1,310, 700), the tile belongs to Chat and `display_at` returns Code.

[apply_virtual_splits](../../pkg/spaceman/runtime/displays.blood) partitions the usable frame and full bounds independently. [shown_at](../../pkg/spaceman/runtime/commands/drag.blood) uses the full bounds for drag targets.

**Change.** Compute internal dividers once from the usable frame. Extend only the outside edges to cover the menu bar and Dock. Use those boundaries for pointer targets and dimming. Preserve complete coverage for parking checks. Test one point on each side of every divider with rows, columns, odd widths and negative origins.

### 4. Settings can show three slices when only one is active
On a 1,200-point display, the side slices would each be 300 points wide. The runtime keeps one output. The [Settings model](../../apps/spaceman-agent/settings/displays.blood) still reports three slices because it reads the requested split. The same code path handles the eight-output ceiling.

**Change.** Return the effective outputs and any refusal reason from one Blood calculation. In the diagram, distinguish the saved request from the active layout. For example, “Each side needs 320 pt. This split needs 1,280 pt. Try Halves.” Keep the saved split when a resolution change makes it temporarily unavailable.

## What to build after the first split
### Reach a destination in one action
Offer **Focus Reference**, **Send to Reference** and **Send and follow** for the visible workspace on that slice. Make the actions available to the shortcut recorder and window overlay. Keep them unbound by default. Resolve the name at invocation and show the destination before a move. A missing target leaves the window where it is.

[Directional focus](../../pkg/spaceman/runtime/focus/target.blood) can visit other tiles first. A direct destination skips that traversal. Reuse the existing focus and move operations. Use `focus recent --global` for the return trip when the previous window remains eligible. Put the switcher near the invoking slice when it fits. The [current switcher](../../pkg/spaceman/macos/mac/switcher.m) centers on the entire physical screen.

Make setup searchable. Add `virtual`, `split`, `ultrawide` and `1:2:1` to the [Settings search catalog](../../pkg/spaceman/macos/mac/settings/search.m) for the existing `virtual-displays` anchor. The command line already accepts `spaceman rules add --app com.apple.Safari --monitor Reference`. Document this beside the existing configuration example and preserve frozen help text.

### Read a side window in the center
A developer checks a long page on the right, then returns to the editor. Let one action bring the focused side window over the center slice. A second action or Escape restores it. Leave the editor, the other slice and the source slot in place.

Use the real window. Never copy its contents or put its title or document path in an overlay. Retain its logical slot, original frame and prior focus. Revalidate the binding before restoration. On disconnect, restore to a reachable frame. An incomplete observation cannot prove the window closed. Prototype with a single resizable tile first. Check focus, restoration and interruption before support for floats or stacks.

### Restore a working set
Let the user save a combination such as Code 2 and Reference 4 while Chat stays unchanged. Show which workspaces will change. Resolve all targets before the first switch. If a display is absent, keep the current arrangement and show the missing destination. Use stable display IDs and workspace numbers. A rename must preserve the set. On a laptop, offer an explicit remap. Never assume an identically named screen owns a previous layout.

## How the four upstream changes affect the design
| Blood change | Consequence |
| --- | --- |
| `9b88d91` global recent focus | Use the existing history for a two-window return trip. A new test crosses two independent copies of workspace 1 and preserves all three visible workspaces. |
| `5ddd284` Fullscreen Layout | With `[labs] fullscreen_ignores_caps = true`, an editor can fill its padded slice while neighbors stay visible. The [correction](../../pkg/spaceman/runtime/commands.blood) restores a 2,458 pt cap after expansion to 2,460 pt, inside the normal two-point tolerance. |
| `3840b29` Finder desktop handoff | Preserve the guarded handoff when the last visible window closes. An intentional jump to an empty slice is a separate operation. Never send input to a parked window. |
| `fbfd224` channel sync and configuration retry | Reuse the worker's retry behavior. Keep the last applied layout visible during a failed read. Show a change as active only after the worker accepts it. |

## How to decide whether it helps
Treat tenfold improvement as a hypothesis. Measure task time, commands, pointer travel, incorrect destinations and lost rules on the same starting layouts. Compare the current branch with each prototype on the same machine. Report the median and worst result. Count an incorrect destination as a failed task.
- [ ] From a fresh configuration, route a tiled window and a floating window to the last slice of a three-way and a four-way split. Test both workspace modes.
- [ ] Move one window to a named slice in one command with no pointer travel and no configuration change.
- [ ] Read a side window and return in two actions. Restore the slot, frame and focus. Repeat after a close, a display disconnect and a failed restore.
- [ ] Change two visible workspaces in one action while the third stays fixed. Compare ten repetitions against manual switching.
- [ ] Check 1,200, 1,280, 3,440 and 5,120 pt widths, plus a laptop beside an external display. Compare the diagram, hit targets, focus and actual frames.
- [ ] Run live window tests only on a disposable desktop. Use synthetic observations and offscreen previews elsewhere.

## Review coverage
Two independent source reviews covered the merged tree. A temporary Compass code graph indexed 73 files, 928 nodes and 609 edges. It omitted 233 nodes and 23 edges. It contained no Blood symbols. The primary searches reported no truncation and no next page. A second discovery query reported truncation without a cursor. Source inspection and in-memory probes supplied the evidence above.
