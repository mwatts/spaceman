#!/usr/bin/env bash
# Targeted mutation test runner for virtual displays, per-display layouts, custom display names,
# and app-to-monitor routing.
#
# Applies one single-line source mutation at a time, runs the owning Blood test suite, records
# KILLED (test failed) vs SURVIVED (test passed), and always restores the original file via trap.
#
# Usage:
#   scripts/mutate-virtual-displays.sh [mutant-id-prefix...]
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
# shellcheck source=scripts/lib.sh
. "$root/scripts/lib.sh"
spaceman_bootstrap_blood "$root" "mutate-virtual-displays.sh"
blood="$SPACEMAN_BLOOD_BIN"

active_file=""
backup_file=""

restore_active() {
    if [ -n "$active_file" ] && [ -n "$backup_file" ] && [ -f "$backup_file" ]; then
        cp "$backup_file" "$active_file"
    fi
    if [ -n "$backup_file" ] && [ -f "$backup_file" ]; then
        rm -f "$backup_file"
    fi
    active_file=""
    backup_file=""
}

trap restore_active EXIT
trap 'restore_active; exit 129' HUP
trap 'restore_active; exit 130' INT
trap 'restore_active; exit 143' TERM

filter_args=("$@")

matches_filter() {
    local id="$1"
    if [ "${#filter_args[@]}" -eq 0 ]; then
        return 0
    fi
    local pat
    for pat in "${filter_args[@]}"; do
        case "$id" in
            "$pat"*) return 0 ;;
        esac
    done
    return 1
}

killed=0
survived=0
errors=0
survived_ids=()

# Applies an exact first-occurrence literal substring replacement on one file using awk.
apply_literal_mutation() {
    local file="$1"
    local find_str="$2"
    local repl_str="$3"
    local tmp_out
    tmp_out="$(mktemp)"
    if ! FIND="$find_str" REPL="$repl_str" awk '
        BEGIN { replaced = 0; f = ENVIRON["FIND"]; r = ENVIRON["REPL"] }
        {
            if (!replaced) {
                pos = index($0, f)
                if (pos > 0) {
                    $0 = substr($0, 1, pos - 1) r substr($0, pos + length(f))
                    replaced = 1
                }
            }
            print
        }
        END { if (!replaced) exit 3 }
    ' "$file" >"$tmp_out"; then
        rm -f "$tmp_out"
        return 1
    fi
    mv "$tmp_out" "$file"
}

run_mutant() {
    local id="$1"
    local desc="$2"
    local rel_file="$3"
    local find_str="$4"
    local repl_str="$5"
    shift 5
    local test_targets=("$@")

    if ! matches_filter "$id"; then
        return 0
    fi

    local abs_file="$root/$rel_file"
    backup_file="$(mktemp)"
    cp "$abs_file" "$backup_file"
    active_file="$abs_file"

    if ! apply_literal_mutation "$abs_file" "$find_str" "$repl_str"; then
        echo "ERROR    $id: pattern not found in $rel_file ($desc)" >&2
        restore_active
        errors=$((errors + 1))
        return 0
    fi

    local rc=0
    "$blood" test "${test_targets[@]}" --engine native >/dev/null 2>&1 || rc=$?
    restore_active

    if [ "$rc" -ne 0 ]; then
        printf 'KILLED   %-4s %s\n' "$id" "$desc"
        killed=$((killed + 1))
    else
        printf 'SURVIVED %-4s %s\n' "$id" "$desc"
        survived=$((survived + 1))
        survived_ids+=("$id: $desc")
    fi
}

echo "Running virtual-display mutation suite..."

# --- pkg/spaceman/display_split.blood ---
run_mutant M01 "DisplaySplit.new min count < -> <=" \
    "pkg/spaceman/display_split.blood" \
    "weights.len() < DISPLAY_SPLIT_MIN_COUNT" \
    "weights.len() <= DISPLAY_SPLIT_MIN_COUNT" \
    "pkg/spaceman/display_split_tests.blood"

run_mutant M02 "DisplaySplit.new max count > -> >=" \
    "pkg/spaceman/display_split.blood" \
    "weights.len() > DISPLAY_SPLIT_MAX_COUNT" \
    "weights.len() >= DISPLAY_SPLIT_MAX_COUNT" \
    "pkg/spaceman/display_split_tests.blood"

run_mutant M03 "DisplaySplit.new min weight < -> <=" \
    "pkg/spaceman/display_split.blood" \
    "weight < DISPLAY_SPLIT_MIN_WEIGHT" \
    "weight <= DISPLAY_SPLIT_MIN_WEIGHT" \
    "pkg/spaceman/display_split_tests.blood"

run_mutant M04 "DisplaySplit.new max weight > -> >=" \
    "pkg/spaceman/display_split.blood" \
    "weight > DISPLAY_SPLIT_MAX_WEIGHT" \
    "weight >= DISPLAY_SPLIT_MAX_WEIGHT" \
    "pkg/spaceman/display_split_tests.blood"

run_mutant M05 "DisplaySplit.new main_slice > count -> >=" \
    "pkg/spaceman/display_split.blood" \
    "main_slice > count" \
    "main_slice >= count" \
    "pkg/spaceman/display_split_tests.blood"

run_mutant M06 "DisplaySplit.fits min width < -> <= (320px boundary)" \
    "pkg/spaceman/display_split.blood" \
    "slice.width < DISPLAY_SPLIT_MIN_SLICE_WIDTH" \
    "slice.width <= DISPLAY_SPLIT_MIN_SLICE_WIDTH" \
    "pkg/spaceman/display_split_tests.blood"

run_mutant M07 "DisplaySplit.fits min height < -> <= (240px boundary)" \
    "pkg/spaceman/display_split.blood" \
    "slice.height < DISPLAY_SPLIT_MIN_SLICE_HEIGHT" \
    "slice.height <= DISPLAY_SPLIT_MIN_SLICE_HEIGHT" \
    "pkg/spaceman/display_split_tests.blood"

run_mutant M08 "DisplaySplit.is_virtual_id always false" \
    "pkg/spaceman/display_split.blood" \
    "std.text.contains(id, DISPLAY_SPLIT_SEPARATOR)" \
    "false" \
    "pkg/spaceman/display_split_tests.blood"

# --- pkg/spaceman/config/config.blood ---
run_mutant M09 "validate_display_name max length > 64 -> > 65" \
    "pkg/spaceman/config/config.blood" \
    "std.text.char_count(trimmed) > 64" \
    "std.text.char_count(trimmed) > 65" \
    "pkg/spaceman/config/config_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

run_mutant M10 "validate_display_name skips '#' rejection" \
    "pkg/spaceman/config/config.blood" \
    "if byte == '#' {" \
    "if false {" \
    "pkg/spaceman/config/config_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

run_mutant M11 "validate_display_name skips reserved 'secondary' rejection" \
    "pkg/spaceman/config/config.blood" \
    'if folded == "main" || folded == "secondary" {' \
    'if folded == "main" {' \
    "pkg/spaceman/config/config_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

run_mutant M12 "validate_display_overrides skips duplicate display name rejection" \
    "pkg/spaceman/config/config.blood" \
    "if !seen_names.insert(move folded) {" \
    "if false {" \
    "pkg/spaceman/config/config_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

run_mutant M13 "validate_rule_action allows monitor on float rule" \
    "pkg/spaceman/config/config.blood" \
    'if monitor.is_some() { fail Error { kind: .Invalid, message: "float rule cannot specify monitor" } }' \
    'if false { fail Error { kind: .Invalid, message: "float rule cannot specify monitor" } }' \
    "pkg/spaceman/config/config_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

run_mutant M14 "validate_rule_action allows empty monitor on route rule" \
    "pkg/spaceman/config/config.blood" \
    'if spaceman.trimmed_unicode(raw).is_empty() {' \
    'if false {' \
    "pkg/spaceman/config/config_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

# --- pkg/spaceman/config/edit.blood ---
run_mutant M15 "Edit.rename_monitor_references skips [[rules]] cascade" \
    "pkg/spaceman/config/edit.blood" \
    'if root.get("rules") is .Some(.Array(items)) {' \
    'if false && root.get("rules") is .Some(.Array(items)) {' \
    "pkg/spaceman/config/edit_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

run_mutant M16 "Edit.rename_monitor_references skips [[workspaces]] cascade" \
    "pkg/spaceman/config/edit.blood" \
    'if updated_root.get("workspaces") is .Some(.Array(items)) {' \
    'if false && updated_root.get("workspaces") is .Some(.Array(items)) {' \
    "pkg/spaceman/config/edit_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

run_mutant M17 "Edit.apply_display_split leaks split_axis when clearing split" \
    "pkg/spaceman/config/edit.blood" \
    'let s2 = Edit.set_display_key(s1, table, "split_axis", .None)?' \
    'let s2 = s1' \
    "pkg/spaceman/config/edit_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

run_mutant M18 "Edit.apply_display_split allows splitting a virtual display" \
    "pkg/spaceman/config/edit.blood" \
    "if split.is_some() && spaceman.DisplaySplit.is_virtual_id(raw_selector) {" \
    "if false {" \
    "pkg/spaceman/config/edit_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

# --- pkg/spaceman/config/edit/rules.blood ---
run_mutant M19 "RuleEdit.set_rule_action leaks monitor when changing to Route{workspace}" \
    "pkg/spaceman/config/edit/rules.blood" \
    'let without_monitor = remove_path(next, "rules[$index].monitor", TOML_SPEC)?' \
    'let without_monitor = next' \
    "pkg/spaceman/config/edit_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

run_mutant M20 "apply_toggle_display_app deletes workspace route instead of clearing monitor" \
    "pkg/spaceman/config/edit/rules.blood" \
    'if existing.action is .Route { .. } {' \
    'if false {' \
    "pkg/spaceman/config/edit_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

# --- pkg/spaceman/runtime/displays.blood ---
run_mutant M21 "apply_virtual_splits drops main_slice check (duplicate main)" \
    "pkg/spaceman/runtime/displays.blood" \
    "is_main: display.is_main && slice_num == split.main_slice()" \
    "is_main: display.is_main" \
    "pkg/spaceman/runtime/virtual_displays_model_tests.blood" "pkg/spaceman/runtime/backend_memory_tests.blood"

run_mutant M22 "apply_virtual_splits drops fits and HUD_MAX_DISPLAYS guard" \
    "pkg/spaceman/runtime/displays.blood" \
    "if split.fits(display.frame) && total + extra <= HUD_MAX_DISPLAYS {" \
    "if true {" \
    "pkg/spaceman/runtime/virtual_displays_model_tests.blood" "pkg/spaceman/runtime/backend_memory_tests.blood"

run_mutant M23 "spacing_for_display drops parent physical display gaps inheritance" \
    "pkg/spaceman/runtime/displays.blood" \
    "if config.display_gaps_for(.Preferred(phys_id.clone())) is .Some(gaps) {" \
    "if false && config.display_gaps_for(.Preferred(phys_id.clone())) is .Some(gaps) {" \
    "pkg/spaceman/runtime/virtual_displays_model_tests.blood" "pkg/spaceman/runtime/backend_memory_tests.blood"

# --- pkg/spaceman/runtime/core/per_display.blood ---
run_mutant M24 "resolve_monitor_route_workspace skips workspace_for_display pool scoping" \
    "pkg/spaceman/runtime/core/per_display.blood" \
    "return .Some(workspace_for_display(runtime, ws, display.id, outputs))" \
    "return .Some(ws)" \
    "pkg/spaceman/runtime/virtual_displays_model_tests.blood" "pkg/spaceman/runtime/backend_memory_tests.blood"

run_mutant M25 "layout_for_display drops parent physical display layout inheritance" \
    "pkg/spaceman/runtime/displays.blood" \
    "if config.display_layout_for(.Preferred(phys_id.clone())) is .Some(found) {" \
    "if false && config.display_layout_for(.Preferred(phys_id.clone())) is .Some(found) {" \
    "pkg/spaceman/runtime/virtual_displays_model_tests.blood" "pkg/spaceman/runtime/backend_memory_tests.blood"

run_mutant M26 "validate_display_split allows splitting a virtual display ID" \
    "pkg/spaceman/config/config.blood" \
    "if spaceman.DisplaySplit.is_virtual_id(selector) {" \
    "if false {" \
    "pkg/spaceman/config/config_tests.blood" "pkg/spaceman/config/config_fuzz_tests.blood"

total=$((killed + survived + errors))
echo "----------------------------------------"
echo "Mutation summary: $killed/$total killed, $survived survived, $errors errors"
if [ "$survived" -gt 0 ]; then
    echo "Surviving mutants:"
    for item in "${survived_ids[@]}"; do
        echo "  - $item"
    done
    exit 1
fi
if [ "$errors" -gt 0 ]; then
    exit 2
fi
