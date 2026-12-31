# Virtual Displays and Per-Display Layouts

## 1. Problem and Interface Boundary
Users with ultrawide or super-ultrawide monitors often want several independent tiling regions on one physical screen.
Each region needs its own visible workspace, split tree, Monocle state, gaps, and layout mode (`dwindle` or `columns`).
Hardware Picture-by-Picture needs extra cables and fixes the split ratio.
OS-level mirrored virtual displays add compositor overhead and break pointer continuity.

This design synthesizes virtual displays inside Spaceman at the `DisplayOutputs` boundary.
The physical macOS `NSScreen` list stays untouched in `pkg/spaceman/macos/mac/displays.m`.
A pure function in `spaceman.runtime` expands configured physical displays into non-overlapping virtual `DisplayOutput` slices before `AppLoop`, `WorkspaceRuntime`, Settings, and CLI probes read them.
When no splits are configured, the transform is an identity function and preserves exact behavior for all existing configs and oracle parity tests.

## 2. Configuration Schema
Virtual display splits and per-display layout modes extend the existing `[settings.displays.<selector>]` table in `config.toml`.

### 2.1 Keys Under `[settings.displays.<selector>]`
| Key | Type | Default | Valid Range | Applies To |
| --- | --- | --- | --- | --- |
| `layout` | string | global `settings.layout` | `"dwindle"` or `"columns"` | Physical or virtual display selector |
| `splits` | array of int | unset (no split) | 2 to 4 integers, each in `1..=100` | Physical display selector only |
| `split_axis` | string | `"horizontal"` | `"horizontal"` or `"vertical"` | Physical display with `splits` |
| `split_main` | int | `1` | `1..=splits.len()` | Physical display with `splits` |
| `gaps` | table | global `settings.gaps` | existing `Spacing.Gaps` bounds | Physical or virtual display selector |

### 2.2 Example `config.toml`
```toml
[settings]
per_display_workspaces = true
layout = "dwindle"

# Split one physical 5120x1440 ultrawide into 3 virtual monitors (1:2:1).
# Slice 2 (center) becomes the main display.
[settings.displays."37D8832A-2D66-02CA-B9F7-8F30A301B230"]
splits = [1, 2, 1]
split_axis = "horizontal"
split_main = 2

# Override layout per virtual monitor using `<physical-uuid>#<1-based-index>`.
[settings.displays."37D8832A-2D66-02CA-B9F7-8F30A301B230#1"]
layout = "columns"

[settings.displays."37D8832A-2D66-02CA-B9F7-8F30A301B230#3"]
layout = "columns"
```

### 2.3 Validation Rules
- `Config.parse` rejects any `splits` array with fewer than 2 entries or more than 4 entries.
- `Config.parse` rejects any split weight below `1` or above `100`.
- `Config.parse` rejects `split_axis` values other than `"horizontal"` or `"vertical"`.
- `Config.parse` rejects `split_main` when `splits` is absent, or when `split_main < 1` or `split_main > splits.len()`.
- `Config.parse` rejects `split_axis` when `splits` is absent.
- `Config.parse` rejects `splits` on a selector containing `#` (recursive splitting is forbidden).
- `Config.parse` rejects `layout` values other than `"dwindle"` or `"columns"`.
- `apps/spaceman-cli/document.blood` preserves `layout`, `splits`, `split_axis`, `split_main`, and `gaps` across all CLI config edits.

## 3. Virtual Display Synthesis Algorithm
Synthesis runs in `DisplayOutputs.apply_virtual_splits(raw, config)` inside `pkg/spaceman/runtime/types.blood`.

### 3.1 Identity and Naming
For physical display `P` with `id = U`, `name = N`, `frame = F`, and full `bounds = B`, a valid split with `k` weights produces `k` virtual `DisplayOutput` entries for `i` in `1..=k`:
- `id`: `"$U#$i"` (stable across reboots; `#` never occurs in `CFUUID` strings or numeric display IDs).
- `physical_id`: `.Some(U)`.
- `physical_name`: `.Some(N)`.
- `name`: `"$N ($i)"` (unique per slice so `DisplaySelector.Preferred` never collides with the parent name; `DisplayOutputs.label` strips ` (i)` and renders `"$N (left)"`, `"$N (right)"`, or `"$N (2 from left)"`).
- `frame`: slice `i - 1` of `Rect.partition_weights(F, axis, weights)`.
- `bounds`: slice `i - 1` of `Rect.partition_weights(B, axis, weights)`.
- `is_main`: `true` only when `P.is_main` is `true` and `i == split_main`; `false` otherwise.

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
When `config.toml` changes a display's `layout` or `splits`, `WorkspaceRuntime.replace_config` triggers a retile and `DisplayWatch` re-parks hidden windows, clears stale `minimum_sizes`, and rehomes any removed virtual pool back to `main` via `sync_display_pools`.

## 5. Native macOS Overlays and Parking
### 5.1 Parking Geometry
`Rect.parked_frame_clear_of` already checks `swept.shows_on(screens)` against all `screens`.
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
| Desk Switcher (`switcher.m`) | Resolves parent `NSScreen` via `sm_screen_for_uuid` and centers on the physical screen (enough room for the full switcher card strip). |

## 6. Settings UI Design
Users can inspect connected physical monitors, define virtual monitor splits, and set per-display tiling layouts in **Settings > Workspaces** without editing `config.toml`.

### 6.1 Visual Layout in Settings > Workspaces
Add a **Display splits** card directly below the **Separate workspaces per display** switch in Settings > Workspaces (`pkg/spaceman/macos/mac/settings/panes.m`).
This card shows each connected physical display in left-to-right order:
1. **Interactive miniature monitor stage:** Reuses `sm_draw_mini_display` scaled to the physical aspect ratio (supporting 16:9, 21:9, and 32:9 ultrawides).
   - Draws hairline dashed split dividers between virtual zones.
   - Labels each zone with its index (`1`, `2`, `3`, `4`), point size (for example `1280 x 1440`), layout badge (`Dwindle` or `Columns`), and a `Main` indicator on the main zone.
   - Clicking a zone highlights it to edit its weight, layout mode, or main-zone flag.
2. **Split preset row:** Segmented control per physical monitor: `Off` | `Halves` (`[1, 1]`) | `Thirds` (`[1, 1, 1]`) | `1:2:1` (`[1, 2, 1]`) | `Quarters` (`[1, 1, 1, 1]`).
   - Selecting `Off` removes `splits`, `split_axis`, and `split_main` from `[settings.displays.<physical-id>]`.
   - When a custom weight list (such as `[2, 3]`) is present in `config.toml`, the preset control stays unselected and shows the active ratio summary without discarding it until the user picks a preset or edits weights.
3. **Expanded zone controls (disclosed while split is active):**
   - **Orientation** segmented control: `Columns` (`horizontal`) | `Rows` (`vertical`).
   - **Per-zone rows** (one row per slice `1..=k`):
     - Zone label and exact pixel size (`Zone 1`, `1280 x 1440`).
     - Weight stepper buttons (`-` / `+`, range `1..=10`, or exact weight readout) to tune ratios visually.
     - Per-zone **Layout** segmented control: `Default` | `Dwindle` | `Columns`.
     - **Main** button (shown only on the macOS main physical display) to set `split_main = i`.
4. **Un-split displays:** Still get a compact **Layout** picker (`Default` | `Dwindle` | `Columns`) when more than one display exists, so every monitor (physical or virtual) has first-class layout control.
5. **Existing workspace cards below:** Automatically render the effective virtual displays with their names, dimensions, and layout labels.

### 6.2 Wire Protocol and Config Edits
- Extend `SM_WIRE_SETTINGS` (kind 14) with a `physical_displays` array carrying each connected physical monitor's `id`, `name`, `width`, `height`, `is_main`, `is_builtin`, active `split` (`axis`, `weights`, `main_index`), and per-zone effective/override `layout`.
- Add `SM_SETTINGS_CMD_SET_DISPLAY_SPLIT` and `SM_SETTINGS_CMD_SET_DISPLAY_LAYOUT` event commands (`SM_EVENT_SETTINGS_ACTION`, kind 8).
- Add comment-preserving `Edit.SetDisplaySplit` and `Edit.SetDisplayLayout` in `pkg/spaceman/config/edit.blood`.
- Every UI action writes `config.toml` atomically, updates `MainHostState`, sends an immediate `HostProbe`, and triggers live virtual display synthesis and retiling.

## 7. Functional Requirements
1. **FR-1:** `Config.parse` parses `layout`, `splits`, `split_axis`, and `split_main` under `[settings.displays.<selector>]` and rejects invalid inputs with clear `Error.Kind.Invalid` messages.
2. **FR-2:** `DisplayOutputs.apply_virtual_splits` partitions matching physical displays using `Rect.partition_weights` and produces deterministic `<UUID>#<k>` IDs, `physical_id`, and `physical_name`.
3. **FR-3:** Each virtual monitor owns an independent workspace lane, split tree, `DeckMode`, gap override, and `LayoutMode`.
4. **FR-4:** When `settings.per_display_workspaces = true`, each virtual monitor claims its own independent `1..=10` workspace pool (up to 8 total displays).
5. **FR-5:** Off-screen parking for any virtual monitor (including interior slices) places windows clear of all physical and virtual display bounds.
6. **FR-6:** Workspace HUD, Focus Border, Dim Inactive Displays, Ghost Slots, Window Overlay, and Drag Outline render within their respective virtual display bounds without colliding or dropping panels on sibling slices.
7. **FR-7:** `spaceman displays` lists effective displays and prints the physical parent UUID for virtual displays.
8. **FR-8:** Settings > Workspaces renders a miniature split preview of each connected physical monitor and lets the user enable, tune, and remove virtual splits and per-display layouts live.

## 8. Non-Functional Requirements
- **Zero regression without splits:** When no `splits` or per-display `layout` keys are present, `DisplayOutputs`, `Config`, CLI outputs, and replay outputs stay byte-identical to `blood` HEAD.
- **Latency:** Applying a split or layout edit from Settings updates `config.toml` and dispatches a retile within one main-loop tick (`25 ms`).
- **Caps and safety:** Total displays stay capped at `8`. Slices narrower than `320 pt` or shorter than `240 pt` are refused at synthesis time.
- **Privacy:** No window title or `AXDocument` enters any display, HUD, focus-cue, or Settings payload.
- **Hygiene:** Zero `blood lint` findings, zero `spaceman-dev canon` errors, zero `std.Unsafe` outside `pkg/spaceman/macos/`.

## 9. Acceptance Criteria
- [x] `Config.parse` and `apply_edit` pass unit and round-trip tests for `splits`, `split_axis`, `split_main`, and per-display `layout`, including comment preservation and error cases.
- [x] `DisplayOutputs.apply_virtual_splits` passes unit tests for horizontal/vertical splits, `split_main`, specificity cascade, minimum-size refusal, and 8-display cap.
- [x] `WorkspaceRuntime` tests verify independent workspaces, per-display pools, distinct `Dwindle` vs `Columns` layouts per virtual slice, Monocle per slice, cross-slice directional focus, interior-slice parking, and live split config reload.
- [x] `spaceman.macos` wire and native tests verify `sm_display_id_for_uuid` suffix stripping, HUD per-slice `screen` encoding, Focus Dim per-slice `UiDimmedDisplay` encoding, Ghost Slots sibling-slice retention, and Settings `physical_displays` encoding/decoding.
- [x] Settings > Workspaces preview PNG renders cleanly in both light and dark appearance with virtual display controls.
- [x] `scripts/check.sh check`, `canon`, `lint`, `test`, and `build` pass with 0 findings and 0 failures.
- [x] `scripts/build-macos.sh --dev --test --previews` succeeds cleanly on macOS arm64.
