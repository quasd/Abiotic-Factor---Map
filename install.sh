#!/usr/bin/env bash
# Install / uninstall UE4SS + the AbioticMap mod for Abiotic Factor (Steam, Proton).
#
#   ./install.sh --dry-run          show exactly what would be done, change nothing
#   ./install.sh                    install UE4SS v3.0.1-553-gc68f4f7 + AbioticMap (also replaces another UE4SS version it installed)
#   ./install.sh --mod-only         update only Mods/AbioticMap (UE4SS already installed)
#   ./install.sh --uninstall        remove everything this script installed
#
# Options: --game-dir DIR   (default: found in your Steam libraries, native or Flatpak)
#          --ue4ss-zip FILE (use a local copy instead of downloading)
#          --force          install even if dwmapi.dll / ue4ss/ already exist (not owned by us)
#
# The script never edits Steam's launch options. Set them yourself (see README).
set -euo pipefail

# v4.0.0 hangs the game on LoadAsset from a game-thread callback (upstream #1504, fixed
# after v4.0.0 by #1505), so 3.0.1 stays until a release has that fix.
UE4SS_VERSION="v3.0.1-553-gc68f4f7"
UE4SS_ZIP_NAME="UE4SS_${UE4SS_VERSION}.zip"
UE4SS_URL="https://github.com/UE4SS-RE/RE-UE4SS/releases/download/experimental/${UE4SS_ZIP_NAME}"
UE4SS_SHA256="2475bd3537f61115607ec2f105da5018f2f783f5b09ab75357c38201974b495f"
MOD_NAME="AbioticMap"
MANIFEST_NAME="abiotic-map-install-manifest.txt"
BACKUP_SUFFIX=".abiotic-map-backup"

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GAME_DIR=""
GAME_SUBDIR="steamapps/common/AbioticFactor/AbioticFactor/Binaries/Win64"
CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/abiotic-factor-map"
MODE="install"; DRY=0; FORCE=0; LOCAL_ZIP=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --dry-run) DRY=1 ;;
        --mod-only) MODE="mod-only" ;;
        --uninstall) MODE="uninstall" ;;
        --force) FORCE=1 ;;
        --game-dir) GAME_DIR="$2"; shift ;;
        --ue4ss-zip) LOCAL_ZIP="$2"; shift ;;
        -h|--help) sed -n '2,15p' "$0"; exit 0 ;;
        *) echo "unknown option: $1" >&2; exit 2 ;;
    esac
    shift
done

say() { printf '%s\n' "$*"; }
run() {  # print the command; execute unless --dry-run
    printf '  $'; printf ' %q' "$@"; printf '\n'
    [[ $DRY -eq 1 ]] || "$@"
}
die() { say "ERROR: $*" >&2; exit 1; }


# Find the game in the Steam libraries (native and Flatpak Steam, extra library folders).
find_game_dir() {
    local root lib
    for root in "$HOME/.local/share/Steam" "$HOME/.steam/steam" \
                "$HOME/.var/app/com.valvesoftware.Steam/.local/share/Steam"; do
        [[ -d "$root" ]] || continue
        # one library per line, so paths with spaces (e.g. /run/media/you/Games Drive) work
        while IFS= read -r lib; do
            [[ -f "$lib/$GAME_SUBDIR/AbioticFactor-Win64-Shipping.exe" ]] && { printf '%s' "$lib/$GAME_SUBDIR"; return 0; }
        done < <(printf '%s\n' "$root"
                 sed -n 's/^[[:space:]]*"path"[[:space:]]*"\(.*\)"/\1/p' "$root/steamapps/libraryfolders.vdf" 2>/dev/null)
    done
    printf '%s' "$HOME/.local/share/Steam/$GAME_SUBDIR"
}
[[ -n "$GAME_DIR" ]] || GAME_DIR="$(find_game_dir)"
[[ -f "$GAME_DIR/AbioticFactor-Win64-Shipping.exe" ]] || die "game not found in $GAME_DIR (use --game-dir DIR, the folder holding AbioticFactor-Win64-Shipping.exe)"
UE4SS_DIR="$GAME_DIR/ue4ss"
MOD_DST="$UE4SS_DIR/Mods/$MOD_NAME"
MANIFEST="$UE4SS_DIR/$MANIFEST_NAME"
# Under Proton the game's argv[0] is its Windows path, e.g. S:\...\Win64\AbioticFactor-Win64-Shipping.exe.
# Only argv[0] is checked, so shells, python or pgrep whose arguments merely mention the
# exe (or the game folder) are not mistaken for the game.
game_running() {
    local f a0
    for f in /proc/[0-9]*/cmdline; do
        a0=""
        IFS= read -r -d '' a0 < "$f" 2>/dev/null || [[ -n "$a0" ]] || continue
        a0="${a0##*[\\/]}"
        [[ "${a0,,}" == "abioticfactor-win64-shipping.exe" ]] && return 0
    done
    return 1
}
if [[ -z "${ABIOTIC_MAP_SKIP_RUNNING_CHECK:-}" ]] && game_running; then
    [[ $DRY -eq 1 ]] && say "WARNING: the game is running; a real run would stop here." \
        || die "Abiotic Factor is running; quit it first."
fi
[[ $DRY -eq 1 ]] && say "*** DRY RUN: nothing will be changed ***"

install_mod_files() {
    say "Copy mod -> $MOD_DST (your waypoints, visited areas, bed, opened keypads, dropped bags and NPCs met are kept)"
    run mkdir -p "$MOD_DST/Scripts"
    run cp "$REPO_DIR/mod/$MOD_NAME/enabled.txt" "$MOD_DST/enabled.txt"
    for f in "$REPO_DIR/mod/$MOD_NAME/Scripts/"*.lua; do
        run cp "$f" "$MOD_DST/Scripts/$(basename "$f")"
    done
    # Facility map layers (visited.lua, the player's explored levels, is kept).
    if [[ -d "$REPO_DIR/mod/$MOD_NAME/worldmap" ]]; then
        run mkdir -p "$MOD_DST/worldmap"
        for f in "$REPO_DIR/mod/$MOD_NAME/worldmap/"*.png; do
            run cp "$f" "$MOD_DST/worldmap/$(basename "$f")"
        done
    fi
}

patch_settings() {
    # UE4SS's LoadMap hook crashes Abiotic Factor (ACCESS_VIOLATION in FURL copy inside
    # RC::Unreal::HookedLoadMap on the first tick after the main menu). AbioticMap does
    # not need it, so turn it off.
    local ini="$UE4SS_DIR/UE4SS-settings.ini"
    say "Set HookLoadMap = 0 in $ini (UE4SS LoadMap hook crashes this game)"
    [[ $DRY -eq 1 ]] && return 0
    [[ -f "$ini" ]] || die "missing $ini"
    sed -i 's/^\(HookLoadMap[[:space:]]*=[[:space:]]*\)1/\10/' "$ini"
    grep -q '^HookLoadMap[[:space:]]*=[[:space:]]*0' "$ini" || die "could not disable HookLoadMap in $ini"
}

write_mods_lists() {
    # Enable only the UE4SS keybind tools (object/usmap dumps) and this mod.
    local txt="$UE4SS_DIR/Mods/mods.txt" json="$UE4SS_DIR/Mods/mods.json"
    say "Write $txt and $json (all sample mods off; Keybinds + $MOD_NAME on)"
    [[ $DRY -eq 1 ]] && return 0
    cat >"$txt" <<EOF
CheatManagerEnablerMod : 0
ConsoleCommandsMod : 0
ConsoleEnablerMod : 0
SplitScreenMod : 0
LineTraceMod : 0
BPML_GenericFunctions : 0
BPModLoaderMod : 0
$MOD_NAME : 1

; Built-in keybinds, do not move up!
Keybinds : 1
EOF
    cat >"$json" <<EOF
[
    {"mod_name": "CheatManagerEnablerMod", "mod_enabled": false},
    {"mod_name": "ConsoleCommandsMod", "mod_enabled": false},
    {"mod_name": "ConsoleEnablerMod", "mod_enabled": false},
    {"mod_name": "SplitScreenMod", "mod_enabled": false},
    {"mod_name": "LineTraceMod", "mod_enabled": false},
    {"mod_name": "BPML_GenericFunctions", "mod_enabled": false},
    {"mod_name": "BPModLoaderMod", "mod_enabled": false},
    {"mod_name": "$MOD_NAME", "mod_enabled": true},
    {"mod_name": "Keybinds", "mod_enabled": true}
]
EOF
}

fetch_zip() {
    local zip="$LOCAL_ZIP"
    if [[ -z "$zip" ]]; then
        zip="$CACHE_DIR/$UE4SS_ZIP_NAME"
        if [[ ! -f "$zip" ]]; then
            say "Download UE4SS $UE4SS_VERSION -> $zip" >&2
            run mkdir -p "$CACHE_DIR" >&2
            run curl -fL --retry 3 -o "$zip.part" "$UE4SS_URL" >&2
            run mv "$zip.part" "$zip" >&2
        fi
    fi
    if [[ $DRY -eq 0 ]]; then
        echo "$UE4SS_SHA256  $zip" | sha256sum -c --quiet - >&2 || die "sha256 mismatch for $zip"
    else
        say "  (verify sha256 $UE4SS_SHA256)" >&2
    fi
    printf '%s' "$zip"
}

# Version change: remove the files of the UE4SS version this script installed before that the
# new version does not have (the mod and its saved data under Mods/AbioticMap stay).
# Only when this script installed all of UE4SS (owner=full).
remove_old_ue4ss() {
    local new="$1" old rel listing=""
    [[ -f "$MANIFEST" ]] || return 0
    [[ "$(sed -n 's/^owner=//p' "$MANIFEST")" == "full" ]] || return 0
    old="$(sed -n 's/^ue4ss=//p' "$MANIFEST")"
    [[ "$old" != "$UE4SS_VERSION" ]] || return 0
    say "Replace UE4SS $old -> $UE4SS_VERSION: remove old files the new version does not ship"
    [[ $DRY -eq 1 ]] && listing="$(unzip -Z1 "$LOCAL_ZIP_USED")"   # a dry run extracts nothing
    while IFS= read -r rel; do
        [[ "$rel" == ue4ss/* && "$rel" != "ue4ss/Mods/$MOD_NAME/"* && "$rel" != *..* ]] || continue
        [[ "$rel" != ue4ss/Mods/mods.txt && "$rel" != ue4ss/Mods/mods.json ]] || continue   # rewritten below
        if [[ $DRY -eq 1 ]]; then
            grep -qxF "$rel" <<<"$listing" && continue
        else
            [[ -e "$new/$rel" ]] && continue
        fi
        [[ -f "$GAME_DIR/$rel" ]] && run rm -f "$GAME_DIR/$rel"
    done < <(sed -n 's/^file=//p' "$MANIFEST")
    return 0
}

do_install() {
    local owner="full"
    if [[ -e "$GAME_DIR/dwmapi.dll" || -e "$UE4SS_DIR" ]] && [[ ! -f "$MANIFEST" ]]; then
        [[ $FORCE -eq 1 ]] || die "dwmapi.dll or ue4ss/ already exists and was not installed by this script. Use --force to install over it (uninstall will then only remove our files)."
        owner="partial"
    fi
    [[ -f "$MANIFEST" ]] && owner="$(sed -n 's/^owner=//p' "$MANIFEST")"

    local zip; zip="$(fetch_zip)"
    LOCAL_ZIP_USED="$zip"
    TMP_EXTRACT="$(mktemp -d)"
    trap 'rm -rf "$TMP_EXTRACT"' EXIT
    local tmp="$TMP_EXTRACT"
    say "Extract UE4SS into $GAME_DIR"
    run unzip -q -o "$zip" -d "$tmp/ue4ss_zip"
    if [[ "$owner" == "partial" ]]; then
        # Keep a copy of every pre-existing file we are about to overwrite; uninstall restores them.
        say "Back up files that would be overwritten (*$BACKUP_SUFFIX)"
        local rel
        while read -r rel; do
            [[ -f "$GAME_DIR/$rel" && ! -f "$GAME_DIR/$rel$BACKUP_SUFFIX" ]] && run cp -p "$GAME_DIR/$rel" "$GAME_DIR/$rel$BACKUP_SUFFIX"
        done < <( [[ $DRY -eq 1 ]] && unzip -Z1 "$zip" | grep -v '/$' || (cd "$tmp/ue4ss_zip" && find . -type f | sed 's#^\./##'); \
                  printf '%s\n' ue4ss/Mods/mods.txt ue4ss/Mods/mods.json )
    fi
    remove_old_ue4ss "$tmp/ue4ss_zip"
    run cp "$tmp/ue4ss_zip/dwmapi.dll" "$GAME_DIR/dwmapi.dll"
    run mkdir -p "$UE4SS_DIR"
    run cp -r "$tmp/ue4ss_zip/ue4ss/." "$UE4SS_DIR/"
    patch_settings
    write_mods_lists
    install_mod_files

    say "Write manifest $MANIFEST"
    if [[ $DRY -eq 0 ]]; then
        {
            echo "owner=$owner"
            echo "ue4ss=$UE4SS_VERSION"
            echo "installed=$(date -Iseconds)"
            echo "file=dwmapi.dll"
            (cd "$tmp/ue4ss_zip" && find ue4ss -type f | sed 's/^/file=/')
            (cd "$REPO_DIR/mod" && find "$MOD_NAME" -type f | sed 's#^#file=ue4ss/Mods/#')
        } >"$MANIFEST"
    fi
    print_launch_help
}

do_uninstall() {
    [[ -f "$MANIFEST" ]] || die "no $MANIFEST_NAME in $UE4SS_DIR; nothing installed by this script."
    local owner; owner="$(sed -n 's/^owner=//p' "$MANIFEST")"
    local own keep
    for own in calibration_user waypoints visited bed keypads deathbags npcs; do
        if [[ -f "$MOD_DST/$own.lua" ]]; then
            keep="$REPO_DIR/calibration/$own.$(date +%Y%m%d-%H%M%S).lua"
            say "Save your $own.lua -> $keep"
            run mkdir -p "$REPO_DIR/calibration"
            run cp "$MOD_DST/$own.lua" "$keep"
        fi
    done
    if [[ "$owner" == "full" ]]; then
        run rm -f "$GAME_DIR/dwmapi.dll"
        run rm -rf "$UE4SS_DIR"
    else
        say "UE4SS was there before us: removing the $MOD_NAME mod and restoring backed-up files."
        run rm -rf "$MOD_DST"
        local b
        while IFS= read -r -d '' b; do
            run mv -f "$b" "${b%$BACKUP_SUFFIX}"
        done < <(find "$GAME_DIR/dwmapi.dll$BACKUP_SUFFIX" "$UE4SS_DIR" -name "*$BACKUP_SUFFIX" -print0 2>/dev/null)
        run rm -f "$MANIFEST"
    fi
    say "Done. Remove WINEDLLOVERRIDES=\"dwmapi=n,b\" from the Steam launch options if you no longer use UE4SS."
}

print_launch_help() {
    cat <<'EOF'

Next step (manual, in Steam): Abiotic Factor > Properties > Launch Options.
Set this so Proton loads UE4SS's dwmapi.dll (keep anything you already had
before %command%):

  WINEDLLOVERRIDES="dwmapi=n,b" %command%

In game: M toggles the map. Log: <Win64>/ue4ss/UE4SS.log
EOF
}

case "$MODE" in
    install) do_install ;;
    mod-only)
        [[ -d "$UE4SS_DIR/Mods" ]] || die "UE4SS is not installed in $GAME_DIR; run without --mod-only."
        patch_settings
        install_mod_files
        if [[ -f "$MANIFEST" && $DRY -eq 0 ]] && ! grep -q "^file=ue4ss/Mods/$MOD_NAME/" "$MANIFEST"; then
            (cd "$REPO_DIR/mod" && find "$MOD_NAME" -type f | sed 's#^#file=ue4ss/Mods/#') >>"$MANIFEST"
        fi
        grep -q "^$MOD_NAME" "$UE4SS_DIR/Mods/mods.txt" 2>/dev/null || say "NOTE: add '$MOD_NAME : 1' to $UE4SS_DIR/Mods/mods.txt (enabled.txt also enables it)."
        ;;
    uninstall) do_uninstall ;;
esac
