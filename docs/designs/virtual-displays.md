# Virtual Displays, Custom Names, and Per-Display Routing

## 1. Problem and Interface Boundary
Users with ultrawide or super-ultrawide monitors often want several independent tiling regions on one physical screen.
Each virtual display needs its own visible workspace, split tree, Monocle state, gaps, layout mode (`dwindle` or `columns`), human-friendly name, and associated apps.
Hardware Picture-by-Picture needs extra cables and fixes the split ratio.
OS-level mirrored virtual displays add compositor overhead and break pointer continuity.

This design synthesizes virtual displays inside Spaceman at the `DisplayOutputs` boundary.
The physical macOS `NSScreen` list stays untouched in `pkg/spaceman/macos/mac/displays.m`.
A pure function in `spaceman.runtime` expands configured physical displays into non-overlapping virtual `DisplayOutput` slices before `AppLoop`, `WorkspaceRuntime`, Settings, and CLI probes read them.
When no splits, display names, or monitor rules are configured, the transform is an identity function and preserves exact behavior for all existing configs and oracle parity tests.

## 2. Configuration Schema
Virtual display splits, custom display names, and per-display layout modes extend `[settings.displays.<selector>]` in `config.toml`.
Direct app-to-display association extends `[[rules]]` with an optional `monitor` field.

### 2.1 Keys Under `[settings.displays.<selector>]`
| Key | Type | Default | Valid Range | Applies To |
| --- | --- | --- | --- | --- |
| `name` | string | unset (hardware name or `<hardware> (<k>)`) | 1 to 64 trimmed chars, no `#`, no control chars, not `main` or `secondary`, unique case-insensitively | Physical or virtual display selector |
| `layout` | string | global `settings.layout` | `"dwindle"` or `"columns"` | Physical or virtual display selector |
| `splits` | array of int | unset (no split) | 2 to 4 integers, each in `1..=100` | Physical display selector only |
| `split_axis` | string | `"horizontal"` | `"horizontal"` or `"vertical"` | Physical display with `splits` |
| `split_main` | int | `1` | `1..=splits.len()` | Physical display with `splits` |
| `gaps` | table | global `settings.gaps` | existing `Spacing.Gaps` bounds | Physical or virtual display selector |

### 2.2 Keys Under `[[rules]]`
| Key | Type | Default | Applies To |
| --- | --- | --- | --- |
| `monitor` | string | unset | `action = "route"` only; matches a display's custom `name`, hardware `name`, stable `id`, `<uuid>#<k>`, `main`, or `secondary` |

A `route` rule must specify `workspace`, `monitor`, or both.
When a `route` rule specifies `monitor` without `workspace`, Spaceman routes matching new windows onto the currently visible workspace of that display (or its first enabled workspace when none is visible).
When a `route` rule specifies both `workspace` and `monitor`, Spaceman resolves `workspace` in the display pool for `monitor` (in `per_display_workspaces` mode) or assigns the workspace lookup to that display.
When the target `monitor` is disconnected, Spaceman skips the monitor route and leaves the window on its current display.

### 2.3 Example `config.toml`
```toml
[settings]
per_display_workspaces = true
layout = "dwindle"

# Split one physical 5120x1440 ultrawide into 3 virtual displays (1:2:1).
# Slice 2 (center) becomes the main display.
[settings.displays."37D8832A-2D66-02CA-B9F7-8F30A301B230"]
splits = [1, 2, 1]
split_axis = "horizontal"
split_main = 2

# Name each virtual display and set its tiling layout.
[settings.displays."37D8832A-2D66-02CA-B9F7-8F30A301B230#1"]
name = "Chat"
layout = "columns"

[settings.displays."37D8832A-2D66-02CA-B9F7-8F30A301B230#2"]
name = "Code"

[settings.displays."37D8832A-2D66-02CA-B9F7-8F30A301B230#3"]
name = "Reference"
layout = "columns"

# Route apps directly to named virtual displays.
[[rules]]
bundle_id = "com.tinyspeck.slackmacgap"
action = "route"
monitor = "Chat"

[[rules]]
bundle_id = "com.apple.Safari"
action = "route"
monitor = "Reference"
```

### 2.4 Validation Rules
- `Config.parse` rejects any `splits` array with fewer than 2 entries or more than 4 entries.
- `Config.parse` rejects any split weight below `1` or above `100`.
- `Config.parse` rejects `split_axis` values other than `"horizontal"` or `"vertical"`.
- `Config.parse` rejects `split_main` when `splits` is absent, or when `split_main < 1` or `split_main > splits.len()`.
- `Config.parse` rejects `split_axis` when `splits` is absent.
- `Config.parse` rejects `splits` on a selector containing `#` (recursive splitting is forbidden).
- `Config.parse` rejects `layout` values other than `"dwindle"` or `"columns"`.
- `Config.parse` rejects `name` when empty after trimming, longer than 64 characters, containing `#` or control characters, equal to `"main"` or `"secondary"` (case-insensitive), or duplicated across `[settings.displays.*]` (case-insensitive).
- `Config.parse` rejects `monitor` on any `[[rules]]` entry whose `action` is not `"route"`, rejects empty `monitor` strings, and rejects `action = "route"` entries that specify neither `workspace` nor `monitor`.
- `Edit.SetDisplayName` atomically updates any `[[rules]]` and `[[workspaces]]` `monitor` entries that referenced the display's old custom name or virtual ID so app and workspace associations survive renames.
- `apps/spaceman-cli/document.blood` preserves `name`, `layout`, `splits`, `split_axis`, `split_main`, `gaps`, and rule `monitor` across all CLI config edits.

## 3. Virtual Display Synthesis Algorithm
Synthesis runs in `DisplayOutputs.apply_virtual_splits(raw, config)` inside `pkg/spaceman/runtime/displays.blood`.

### 3.1 Identity and Naming
For physical display `P` with `id = U`, `name = N`, `frame = F`, and full `bounds = B`, a valid split with `k` weights produces `k` virtual `DisplayOutput` entries for `i` in `1..=k`:
- `id`: `"$U#$i"` (stable across reboots; `#` never occurs in `CFUUID` strings or numeric display IDs).
- `physical_id`: `.Some(U)`.
- `physical_name`: `.Some(N)`.
- `name`: configured custom `name` for `"$U#$i"` when present; otherwise `"$N ($i)"`.
- `frame`: slice `i - 1` of `Rect.partition_weights(F, axis, weights)`.
- `bounds`: slice `i - 1` of `Rect.partition_weights(B, axis, weights)`.
- `is_main`: `true` only when `P.is_main` is `true` and `i == split_main`; `false` otherwise.

For an unsplit physical display `P`, when `[settings.displays.<id>]` sets a custom `name`, `DisplayOutputs.apply_virtual_splits` replaces `DisplayOutput.name` with that custom name and preserves the hardware name in `physical_name` while keeping `physical_id = .None`.
Because `DisplayOutputs.resolve_exact(.Preferred(sel))` matches `display.id == sel || display.name == sel`, custom names resolve automatically across `[[workspaces]]`, `[[rules]]`, HUD, menu bar, `spaceman displays`, and `ctl state`.

### 3.2 Physical Selector Matching
Split rules resolve against the raw physical `DisplayOutputs` in specificity order:
1. Physical role (`main`, or `secondary` for the first non-main physical display).
2. Exact physical `name`.
3. Exact physical `id` (UUID).
The most specific matching split rule wins.

### 3.3 Safety Guards
- **Minimum slice size:** If any slice `frame` has `width < 320` or `height < 240` points, skip splitting that physical display and keep `P` whole.
- **Total display ceiling:** Total outputs stay at or below `HUD_MAX_DISPLAYS` (`8`). If expanding `P` would push total outputs above `8`, skip splitting `P` and keep `P` whole.
- **Main guarantee:** Exactly one output has `is_main = true`, preserving the `DisplayOutputs.new` invariant.
- **Physical topology unchanged:** `DisplayTopology` (`pause_on_builtin_display`) still reads physical CoreGraphics displays via `spaceman_mac_display_topology`, so splitting a built-in display does not look like an external monitor.

## 4. Per-Display Layout and Gap Inheritance
Every effective `DisplayOutput` resolves `LayoutMode` and `Spacing` in one five-step specificity cascade (least to most specific):
1. Global `settings.layout` and `settings.gaps`.
2. Parent physical display exact `physical_name`, then exact `physical_id` (only for virtual displays).
3. Effective display role (`main` or `secondary`).
4. Effective display exact `name`.
5. Effective display exact `id` (`<UUID>` or `<UUID>#<k>`).

Every runtime site that previously read `runtime.config.layout()` resolves `layout_for_output(runtime, output)` instead.
When `config.toml` changes a display's `name`, `layout`, or `splits`, `WorkspaceRuntime.replace_config` triggers a retile and `DisplayWatch` re-parks hidden windows, clears stale `minimum_sizes`, and rehomes any removed virtual pool back to `main` via `sync_display_pools`.

## 5. Native macOS Overlays and Parking
### 5.1 Parking Geometry
`Rect.parked_frame_clear_of` checks `swept.shows_on(screens)` against all `screens`.
When a middle virtual monitor parks a window, interior shared edges overlap neighboring virtual slices and are skipped automatically.
The window parks beyond the nearest outer edge of the physical display.

### 5.2 Parent `NSScreen` Lookup
In `pkg/spaceman/macos/mac/displays.m`, `sm_display_id_for_uuid` strips any `#<suffix>` before UUID cache lookup.
All six overlay surfaces resolve the backing `NSScreen` (for `backingScaleFactor`, `CADisplayLink`, and disconnect checks) from `<UUID>#<k>` without extra wire strings.

### 5.3 Per-Slice Overlay Positioning
| Surface | Wire / Native Change |
| --- | --- |
| Workspace HUD (`hud.blood`, `present.blood`, `hud.m`) | Carry `screen: Rect` on `UiHudEvent.Display`, `Hud.WorkspaceSnapshot`, and `Hud.PanelUpdate`. Center the HUD pill inside `screen` (clamping max pill width to `screen.width - 24` pt) instead of `NSScreen.frame`. |
| Focus Border and Dim Inactive Displays (`ui.blood`, `cues.blood`, `present.blood`, `focus_overlay.m`) | Change `UiFocusCues.dimmed_displays` to carry `{ display_id, screen: Rect }` pairs (`UiDimmedDisplay`). Key and deduplicate dim slots by `displayId` bytes instead of `CGDirectDisplayID`, and size each dim panel to its virtual `screen` rect. |
| Ghost Slots (`ghost_overlay.m`) | Deduplicate displays by `displayIdBytes` (`NSData`) instead of `CGDirectDisplayID`. Individual slot rects already use global CG coordinates. |
| Window Overlay (`window_overlay.m`) | Already receives `display->screen` and keys slots by `displayId` bytes. Works once `sm_screen_for_uuid` resolves parent UUIDs. |
| Drag Outline (`drag_overlay.m`) | Already receives `outline->screen` and `outline->frame`. Works once `sm_display_id_for_uuid` resolves parent UUIDs. |
| Desk Switcher (`switcher.m`) | Resolves parent `NSScreen` via `sm_screen_for_uuid` and centers on the physical screen. |

## 6. Settings UI Design
Users inspect connected physical hardware, carve out virtual displays inside each physical monitor, give each virtual display a custom name, and associate apps with those named displays in **Settings > Workspaces**.

### 6.1 Semantic Separation: Physical Hardware vs. Virtual Displays
The UI separates real hardware from virtual displays using one card per connected physical monitor (`pkg/spaceman/macos/mac/settings/panes.m`):
1. **Physical hardware header:** Displays the hardware icon (`display` or `laptopcomputer`), physical model name (for example `Dell U4025QW`), a clear `Physical monitor · 5120 x 1415` subtitle, and a single trailing split preset control (`Single` | `Halves` | `Thirds` | `1:2:1` | `4-way`).
   - Selecting `Single` removes `splits`, `split_axis`, and `split_main` from `[settings.displays.<physical-id>]`.
   - When split is active, one quiet `Split direction` row (`Columns` | `Rows`) sits in the physical hardware section.
2. **Interactive physical monitor bezel:** Reuses `sm_draw_mini_display` scaled to the hardware aspect ratio to represent the real monitor bezel and stand.
   - Inside the bezel, each virtual display renders as an independent screen tile showing its custom name (for example `Chat`, `Code`, `Reference`), `Main` marker, active layout, and assigned app count.
   - Clicking any virtual display inside the bezel selects it for editing below (highlighted with an accent focus ring).
3. **Selected virtual display inspector:** Separated from the physical hardware controls by a distinct `Virtual displays` selector bar listing each virtual display by name (`Chat`, `Code`, `Reference`).
   - Each property gets one dedicated, spacious row with zero crammed controls:
     - **Display name:** Shows the custom name (or default fallback) with a `Rename...` button that opens a native modal sheet (`SmSettingsModalRename`, reusing `SmSettingsModalView`) with focused text input, duplicate validation, Return to save, Esc to cancel, and empty input to restore the default name.
     - **Size and main role:** Shows exact point dimensions (`2560 x 1415 pt`), weight stepper (`-` / `+`, range `1..=10`), and a `Set as main` button (or `Main` badge) on the physical main monitor.
     - **Tiling layout:** `Default` | `Dwindle` | `Columns` segmented control.
     - **Associated apps:** Shows icons and names of apps routed to this virtual display plus an `Add app...` / `Apps` menu button listing assigned apps, running apps, and configured apps with checkmark toggles and `Clear all`.
4. **Unsplit physical monitors:** Show the hardware header and split preset, plus compact rows for `Display name`, `Tiling layout`, and `Associated apps` when more than one display exists or when customized.
5. **Connected displays and Workspaces cards below:** List effective displays by their custom names and mark virtual displays with hardware provenance (`Virtual display · inside Dell U4025QW`).
6. **Settings > Rules:** Shows monitor-routed rules in a dedicated `Routed to displays` section so display-routed apps stay visible and editable alongside workspace-routed rules.

### 6.2 Wire Protocol and Config Edits
- Extend `SM_WIRE_SETTINGS` (kind 14) `PhysicalDisplay` and `PhysicalSlice` records with `custom_name`, `display_name`, `route_target`, and `routed_apps` (`Vec<str>`), and extend `SettingsWindow.Rule` with optional `monitor` (`Option<str>`).
- Add `SM_SETTINGS_CMD_SET_DISPLAY_NAME` (`45`) and `SM_SETTINGS_CMD_TOGGLE_DISPLAY_APP` (`46`) to `SM_EVENT_SETTINGS_ACTION` (kind 8).
- Add comment-preserving `Edit.SetDisplayName` and `Edit.ToggleDisplayApp` in `pkg/spaceman/config/edit.blood`.
- Every UI action writes `config.toml` atomically, updates `MainHostState`, sends an immediate `HostProbe`, and triggers live virtual display synthesis and retiling.

## 7. Functional Requirements
1. **FR-1:** `Config.parse` parses `name`, `layout`, `splits`, `split_axis`, and `split_main` under `[settings.displays.<selector>]` and `monitor` under `[[rules]]`, rejecting invalid inputs with clear `Error.Kind.Invalid` messages.
2. **FR-2:** `DisplayOutputs.apply_virtual_splits` partitions matching physical displays using `Rect.partition_weights`, applies configured custom names, and produces deterministic `<UUID>#<k>` IDs, `physical_id`, and `physical_name`.
3. **FR-3:** Each virtual monitor owns an independent workspace lane, split tree, `DeckMode`, gap override, and `LayoutMode`.
4. **FR-4:** When `settings.per_display_workspaces = true`, each virtual monitor claims its own independent `1..=10` workspace pool (up to 8 total displays).
5. **FR-5:** `[[rules]]` entries with `action = "route"` and `monitor = "<name>"` route matching new tiled and floating windows to the named virtual or physical display in both shared and `per_display_workspaces` modes.
6. **FR-6:** Renaming a virtual display via `Edit.SetDisplayName` updates matching `[[rules]]` and `[[workspaces]]` `monitor` entries atomically so associations remain valid.
7. **FR-7:** Off-screen parking for any virtual monitor (including interior slices) places windows clear of all physical and virtual display bounds.
8. **FR-8:** Workspace HUD, Focus Border, Dim Inactive Displays, Ghost Slots, Window Overlay, and Drag Outline render within their respective virtual display bounds without colliding or dropping panels on sibling slices.
9. **FR-9:** `spaceman displays` lists effective displays with their custom names and physical parent UUID, and `spaceman rules` supports `--monitor` and displays monitor targets.
10. **FR-10:** Settings > Workspaces clearly separates physical hardware controls from virtual display controls, lets users select virtual displays from the monitor diagram, rename them via a modal sheet, and associate apps with them directly.

## 8. Non-Functional Requirements
- **Zero regression without splits:** When no `splits`, custom display `name`, `layout`, or `monitor` rules are present, `DisplayOutputs`, `Config`, CLI outputs, and replay outputs stay byte-identical to `blood` HEAD.
- **Latency:** Applying a split, rename, layout, or app-route edit from Settings updates `config.toml` and dispatches a retile within one main-loop tick (`25 ms`).
- **Caps and safety:** Total displays stay capped at `8`. Slices narrower than `320 pt` or shorter than `240 pt` are refused at synthesis time.
- **Privacy:** No window title or `AXDocument` enters any display, HUD, focus-cue, or Settings payload.
- **Hygiene:** Zero `blood lint` findings, zero `spaceman-dev canon` errors, zero `std.Unsafe` outside `pkg/spaceman/macos/`.

## 9. Acceptance Criteria
- [x] `Config.parse` and `apply_edit` pass unit and round-trip tests for `splits`, `split_axis`, `split_main`, and per-display `layout`.
- [x] `Config.parse` and `apply_edit` pass unit and round-trip tests for display `name`, rename-cascade into `[[rules]]` and `[[workspaces]]`, `[[rules]] monitor`, and `Edit.ToggleDisplayApp`.
- [x] `DisplayOutputs.apply_virtual_splits` and `WorkspaceRuntime` tests verify custom virtual display names and app routing to named virtual displays (shared and per-display modes, tiled and floating, disconnected fallback).
- [x] `spaceman.macos` wire and native tests verify `physical_displays` custom names and routed apps, `Rule.monitor`, `SetDisplayName`, and `ToggleDisplayApp`.
- [x] Settings > Workspaces dark and light preview PNGs visually confirm clear hardware-vs-virtual delineation, named virtual screens, rename flow, and associated apps with zero text clipping or overlap.
- [x] `scripts/check.sh check`, `canon`, `lint`, `test`, and `build` pass with 0 findings and 0 failures.
- [x] `scripts/build-macos.sh --dev --test --previews` succeeds cleanly on macOS arm64.
