#!/usr/bin/env bash
set -Eeuo pipefail
IFS=$'\n\t'

PRODUCT_NAME="Discord Voice Overlay"
INSTALLER_VERSION="1.4.2"
OVERLAY_VERSION="${DVO_OVERLAY_VERSION:-1.4.2}"
VENCORD_REPO="${DVO_VENCORD_REPO:-https://github.com/Vendicated/Vencord.git}"
VENCORD_REV="${DVO_VENCORD_REV:-3374b8a9d8f6b051c64204917360293aad7f5d75}"
RELEASE_REPO="Roddygithub/discord-voice-overlay"
SCRIPT_ENTRY="${BASH_SOURCE[0]:-.}"
SCRIPT_DIR=$(cd -- "$(dirname -- "$SCRIPT_ENTRY")" && pwd -P)
SOURCE_ROOT="$SCRIPT_DIR"
if [[ "${DVO_TEST_MODE:-0}" == 1 && -n "${DVO_TEST_SOURCE_ROOT:-}" ]]; then
    SOURCE_ROOT=$(realpath -m -- "$DVO_TEST_SOURCE_ROOT")
fi

: "${HOME:?HOME must be set}"

CONFIG_HOME="${XDG_CONFIG_HOME:-$HOME/.config}"
DATA_HOME="${XDG_DATA_HOME:-$HOME/.local/share}"
STATE_HOME="${XDG_STATE_HOME:-$HOME/.local/state}"
SYSTEM_ROOT="${DVO_SYSTEM_ROOT:-}"
MANAGED_ROOT="${DVO_MANAGED_ROOT:-$DATA_HOME/discord-voice-overlay}"
STATE_DIR="${STATE_HOME}/discord-voice-overlay"
STATE_FILE="${STATE_DIR}/state.env"
SERVICE_PATH="${CONFIG_HOME}/systemd/user/vesktop-voice-overlay.service"
BACKUP_ROOT="${MANAGED_ROOT}/backups"
VENCORD_ROOT="${MANAGED_ROOT}/vencord"
VENCORD_DIST="${VENCORD_ROOT}/dist"
CURRENT_OVERLAY="${MANAGED_ROOT}/current/vesktop-voice-overlay"
VENCORD_SETTINGS_PATH="${CONFIG_HOME}/Vencord/settings/settings.json"
VENCORD_SETTINGS_BACKUP="${BACKUP_ROOT}/vencord-settings.json"
OMARCHY_VOICE_SETTINGS_PATH="${CONFIG_HOME}/vesktop/settings/settings.json"
OMARCHY_VOICE_SETTINGS_BACKUP="${BACKUP_ROOT}/vesktop-voice-settings.json"
OMARCHY_INTEGRATION_ROOT="${MANAGED_ROOT}/omarchy-discord"
OMARCHY_PLUGIN_DIR="${CONFIG_HOME}/omarchy/plugins/io.github.thisisgm.discord"
OMARCHY_UPDATE_SERVICE_PATH="${CONFIG_HOME}/systemd/user/discord-voice-overlay-omarchy-update.service"
OMARCHY_UPDATE_TIMER_PATH="${CONFIG_HOME}/systemd/user/discord-voice-overlay-omarchy-update.timer"

DRY_RUN=0
ASSUME_YES=0
REQUESTED_CLIENT=""
REQUESTED_OMARCHY_VOICE_CONTROLS=""
OMARCHY_VOICE_CONTROLS_ENABLED=0
SELECTED_CLIENT=""
OVERLAY_EXECUTABLE=""
OVERLAY_METHOD=""
OVERLAY_CHANGED=0
DISCORD_TARGET=""
DISCORD_ORIGINAL_HASH=""
VESKTOP_STATE_PATH="${CONFIG_HOME}/vesktop/state.json"
VESKTOP_STATE_HAD_FILE=0
TEMP_PATHS=()
VENCORD_SETTINGS_CHANGED=0
VENCORD_SETTINGS_HAD_FILE=0
VENCORD_SETTINGS_ORIGINAL_HASH=""
VENCORD_SETTINGS_MANAGED_HASH=""
VENCORD_SETTINGS_ROLLBACK_PATH=""
VENCORD_SETTINGS_MODIFIED_THIS_RUN=0
VESKTOP_STATE_MODIFIED_THIS_RUN=0
VESKTOP_STATE_ROLLBACK_PATH=""
DISCORD_INJECTION_THIS_RUN=0
PREVIOUS_CLIENT_DEACTIVATED_THIS_RUN=0
PREVIOUS_CLIENT=""
PREVIOUS_DISCORD_TARGET=""
PREVIOUS_SETTINGS_PATH=""
PREVIOUS_SETTINGS_ROLLBACK_PATH=""
PREVIOUS_SETTINGS_BACKUP_ROLLBACK_PATH=""
PREVIOUS_SETTINGS_BACKUP_HAD_FILE=0
PREVIOUS_SETTINGS_BACKUP_SNAPSHOTTED=0
OMARCHY_VOICE_SETTINGS_CHANGED=0
OMARCHY_VOICE_SETTINGS_HAD_FILE=0
OMARCHY_VOICE_SETTINGS_ORIGINAL_HASH=""
OMARCHY_VOICE_SETTINGS_MANAGED_HASH=""
OMARCHY_VOICE_SETTINGS_ROLLBACK_PATH=""
OMARCHY_VOICE_SETTINGS_MODIFIED_THIS_RUN=0
OMARCHY_UPDATE_SERVICE_CREATED_THIS_RUN=0
OMARCHY_UPDATE_TIMER_CREATED_THIS_RUN=0
OMARCHY_UPDATE_TIMER_STOP_FAILED=0
OMARCHY_VOICE_ASSETS_MODIFIED_THIS_RUN=0
OMARCHY_VOICE_ASSETS_HAD_ROOT=0
OMARCHY_VOICE_ASSETS_ROLLBACK_PATH=""
OMARCHY_UPDATE_UNITS_MODIFIED_THIS_RUN=0
OMARCHY_UPDATE_SERVICE_ROLLBACK_PATH=""
OMARCHY_UPDATE_TIMER_ROLLBACK_PATH=""
OMARCHY_UPDATE_TIMER_WAS_ENABLED=0
INSTALL_COMPLETED=0
SERVICE_CREATED_THIS_RUN=0
VENCORD_REPLACED_THIS_RUN=0
VENCORD_OLD_ROOT_MOVED_THIS_RUN=0

CLIENT_VESKTOP_NATIVE=0
CLIENT_DISCORD_NATIVE=0
CLIENT_VESKTOP_FLATPAK=0
CLIENT_DISCORD_FLATPAK=0

info() { printf '%s\n' "$*"; }
warn() { printf 'Warning: %s\n' "$*" >&2; }
die() { printf 'Error: %s\n' "$*" >&2; trap - ERR; exit 1; }

[[ "$OVERLAY_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || die "invalid overlay version: $OVERLAY_VERSION"
[[ "$VENCORD_REV" =~ ^[[:xdigit:]]{40}$ ]] || die "invalid Vencord revision: $VENCORD_REV"

usage() {
    cat <<'EOF'
Discord Voice Overlay installer/manager

Usage:
  ./install.sh [install|update|repair|status|doctor|uninstall]

Options:
  --client vesktop|discord  Select the client to manage
  --omarchy-voice-controls Enable the optional Vesktop voice bridge for omarchy-discord
  --no-omarchy-voice-controls Disable that optional integration on update/repair
  --yes                     Confirm client configuration and replacement
  --dry-run                 Show changes without modifying the system
  --version                Show installer version
  --help                   Show this help

With no command, install is used. AUR and package-manager hooks are not
required; the manager installs only user-owned components.
EOF
}

version() { printf '%s installer %s\n' "$PRODUCT_NAME" "$INSTALLER_VERSION"; }

cleanup() {
    local path exit_status=$?
    if (( !INSTALL_COMPLETED )); then
        if (( SERVICE_CREATED_THIS_RUN )); then
            if systemctl --user disable --now vesktop-voice-overlay.service >/dev/null 2>&1; then
                rm -f -- "$SERVICE_PATH"
                systemctl --user daemon-reload >/dev/null 2>&1 || true
            else
                warn "could not stop newly-created service; preserving $SERVICE_PATH"
            fi
        fi
        if (( OMARCHY_UPDATE_SERVICE_CREATED_THIS_RUN )) &&
            systemctl --user is-active discord-voice-overlay-omarchy-update.service >/dev/null 2>&1; then
            if ! systemctl --user stop discord-voice-overlay-omarchy-update.service >/dev/null 2>&1; then
                warn "could not stop newly-created Omarchy updater; preserving its units"
                OMARCHY_UPDATE_TIMER_STOP_FAILED=1
            fi
        fi
        if (( OMARCHY_UPDATE_TIMER_CREATED_THIS_RUN )); then
            if (( !OMARCHY_UPDATE_TIMER_STOP_FAILED )) &&
                systemctl --user disable --now discord-voice-overlay-omarchy-update.timer >/dev/null 2>&1; then
                rm -f -- "$OMARCHY_UPDATE_TIMER_PATH"
            elif (( !OMARCHY_UPDATE_TIMER_STOP_FAILED )); then
                warn "could not stop newly-created Omarchy update timer; preserving $OMARCHY_UPDATE_TIMER_PATH"
                OMARCHY_UPDATE_TIMER_STOP_FAILED=1
            fi
        fi
        if (( OMARCHY_UPDATE_SERVICE_CREATED_THIS_RUN && !OMARCHY_UPDATE_TIMER_STOP_FAILED )); then
            rm -f -- "$OMARCHY_UPDATE_SERVICE_PATH"
        fi
        if (( OMARCHY_UPDATE_SERVICE_CREATED_THIS_RUN || OMARCHY_UPDATE_TIMER_CREATED_THIS_RUN )); then
            systemctl --user daemon-reload >/dev/null 2>&1 || true
        fi
        if (( DISCORD_INJECTION_THIS_RUN )); then
            if [[ -n "$DISCORD_TARGET" && -f "$DISCORD_TARGET/_app.asar" &&
                "$(sha256_file "$DISCORD_TARGET/_app.asar")" == "$DISCORD_ORIGINAL_HASH" ]]; then
                (cd "$VENCORD_ROOT" && VENCORD_USER_DATA_DIR="$MANAGED_ROOT/vencord-data" VENCORD_DEV_INSTALL=1 DISCORD_USER_DATA_DIR="$CONFIG_HOME/discord" node scripts/runInstaller.mjs -- --uninstall -location "${DISCORD_TARGET%/resources}") ||
                    warn 'could not roll back Discord injection after an installation failure'
            fi
        fi
        if (( VESKTOP_STATE_MODIFIED_THIS_RUN )); then
            current=$(read_vesktop_vencord_dir || true)
            if [[ "$current" == "$VENCORD_DIST" ]]; then
                if [[ -n "$VESKTOP_STATE_ROLLBACK_PATH" && -f "$VESKTOP_STATE_ROLLBACK_PATH" ]]; then
                    restore_vesktop_vencord_dir "$VESKTOP_STATE_PATH" "$VESKTOP_STATE_ROLLBACK_PATH" ||
                        warn 'could not restore Vesktop state after an installation failure'
                else
                    remove_vesktop_vencord_dir "$VESKTOP_STATE_PATH" ||
                        warn 'could not remove Vesktop Vencord selection after an installation failure'
                fi
            else
                warn 'Vesktop state changed during installation; preserving it'
            fi
        fi
        if (( VENCORD_REPLACED_THIS_RUN || VENCORD_OLD_ROOT_MOVED_THIS_RUN )); then
            if [[ -e "$VENCORD_ROOT" || -L "$VENCORD_ROOT" ]]; then
                remove_owned_tree "$VENCORD_ROOT" >/dev/null 2>&1 || true
            fi
            if (( VENCORD_OLD_ROOT_MOVED_THIS_RUN )) && [[ -e "$MANAGED_ROOT/vencord.previous" ]]; then
                mv -- "$MANAGED_ROOT/vencord.previous" "$VENCORD_ROOT" >/dev/null 2>&1 || true
            fi
        fi
        if (( OMARCHY_VOICE_ASSETS_MODIFIED_THIS_RUN && !OMARCHY_UPDATE_TIMER_STOP_FAILED )); then
            if [[ -e "$OMARCHY_INTEGRATION_ROOT" ]]; then
                remove_owned_tree "$OMARCHY_INTEGRATION_ROOT" >/dev/null 2>&1 || true
            fi
            if (( OMARCHY_VOICE_ASSETS_HAD_ROOT )) &&
                [[ -n "$OMARCHY_VOICE_ASSETS_ROLLBACK_PATH" && -d "$OMARCHY_VOICE_ASSETS_ROLLBACK_PATH" ]]; then
                mkdir -p -- "$OMARCHY_INTEGRATION_ROOT"
                cp -a -- "$OMARCHY_VOICE_ASSETS_ROLLBACK_PATH/." "$OMARCHY_INTEGRATION_ROOT/" ||
                warn 'could not restore Omarchy bridge assets after an installation failure'
            fi
        fi
        if (( OMARCHY_UPDATE_UNITS_MODIFIED_THIS_RUN )); then
            mkdir -p -- "$(dirname -- "$OMARCHY_UPDATE_SERVICE_PATH")"
            if [[ -n "$OMARCHY_UPDATE_SERVICE_ROLLBACK_PATH" &&
                -f "$OMARCHY_UPDATE_SERVICE_ROLLBACK_PATH" ]]; then
                cp -p -- "$OMARCHY_UPDATE_SERVICE_ROLLBACK_PATH" "$OMARCHY_UPDATE_SERVICE_PATH"
            fi
            if [[ -n "$OMARCHY_UPDATE_TIMER_ROLLBACK_PATH" &&
                -f "$OMARCHY_UPDATE_TIMER_ROLLBACK_PATH" ]]; then
                cp -p -- "$OMARCHY_UPDATE_TIMER_ROLLBACK_PATH" "$OMARCHY_UPDATE_TIMER_PATH"
            fi
            systemctl --user daemon-reload >/dev/null 2>&1 || true
            if (( OMARCHY_UPDATE_TIMER_WAS_ENABLED )); then
                systemctl --user enable --now discord-voice-overlay-omarchy-update.timer >/dev/null 2>&1 || true
            else
                systemctl --user disable --now discord-voice-overlay-omarchy-update.timer >/dev/null 2>&1 || true
            fi
        fi
        if [[ -n "$PREVIOUS_SETTINGS_PATH" && -n "$PREVIOUS_SETTINGS_ROLLBACK_PATH" &&
            -f "$PREVIOUS_SETTINGS_ROLLBACK_PATH" ]]; then
            cp -p -- "$PREVIOUS_SETTINGS_ROLLBACK_PATH" "$PREVIOUS_SETTINGS_PATH" ||
                warn 'could not restore the previous client Vencord setting after an installation failure'
        fi
        if (( PREVIOUS_SETTINGS_BACKUP_SNAPSHOTTED )); then
            if (( PREVIOUS_SETTINGS_BACKUP_HAD_FILE )) &&
                [[ -n "$PREVIOUS_SETTINGS_BACKUP_ROLLBACK_PATH" && -f "$PREVIOUS_SETTINGS_BACKUP_ROLLBACK_PATH" ]]; then
                cp -p -- "$PREVIOUS_SETTINGS_BACKUP_ROLLBACK_PATH" "$VENCORD_SETTINGS_BACKUP" ||
                    warn 'could not restore the previous Vencord settings backup after an installation failure'
            elif (( !PREVIOUS_SETTINGS_BACKUP_HAD_FILE )); then
                rm -f -- "$VENCORD_SETTINGS_BACKUP"
            fi
        fi
        if (( PREVIOUS_CLIENT_DEACTIVATED_THIS_RUN )); then
            case "$PREVIOUS_CLIENT" in
                vesktop)
                    if [[ "$(read_vesktop_vencord_dir || true)" != "$VENCORD_DIST" ]]; then
                        set_vesktop_vencord_dir "$VESKTOP_STATE_PATH" "$VENCORD_DIST" ||
                            warn 'could not restore the previous Vesktop integration after an installation failure'
                    fi
                    ;;
                discord)
                    if [[ -n "$PREVIOUS_DISCORD_TARGET" &&
                        -f "$PREVIOUS_DISCORD_TARGET/app.asar" &&
                        ! -e "$PREVIOUS_DISCORD_TARGET/_app.asar" ]]; then
                        (cd "$VENCORD_ROOT" && VENCORD_USER_DATA_DIR="$MANAGED_ROOT/vencord-data" VENCORD_DEV_INSTALL=1 DISCORD_USER_DATA_DIR="$CONFIG_HOME/discord" node scripts/runInstaller.mjs -- --install -location "${PREVIOUS_DISCORD_TARGET%/resources}") ||
                            warn 'could not restore the previous Discord integration after an installation failure'
                    fi
                    ;;
            esac
        fi
    fi
    if (( OMARCHY_VOICE_SETTINGS_MODIFIED_THIS_RUN && !INSTALL_COMPLETED )); then
        if [[ -n "$OMARCHY_VOICE_SETTINGS_ROLLBACK_PATH" && -f "$OMARCHY_VOICE_SETTINGS_ROLLBACK_PATH" ]]; then
            mkdir -p -- "$(dirname -- "$OMARCHY_VOICE_SETTINGS_PATH")"
            cp -p -- "$OMARCHY_VOICE_SETTINGS_ROLLBACK_PATH" "$OMARCHY_VOICE_SETTINGS_PATH"
        elif (( ! OMARCHY_VOICE_SETTINGS_HAD_FILE )); then
            rm -f -- "$OMARCHY_VOICE_SETTINGS_PATH"
        fi
    fi
    if (( VENCORD_SETTINGS_MODIFIED_THIS_RUN && !INSTALL_COMPLETED )); then
        if [[ -n "$VENCORD_SETTINGS_ROLLBACK_PATH" && -f "$VENCORD_SETTINGS_ROLLBACK_PATH" ]]; then
            mkdir -p -- "$(dirname -- "$VENCORD_SETTINGS_PATH")"
            cp -p -- "$VENCORD_SETTINGS_ROLLBACK_PATH" "$VENCORD_SETTINGS_PATH"
        elif (( ! VENCORD_SETTINGS_HAD_FILE )); then
            rm -f -- "$VENCORD_SETTINGS_PATH"
        fi
    fi
    for path in "${TEMP_PATHS[@]}"; do
        if [[ "$path" == "$MANAGED_ROOT/.staging."* ||
            "$path" == "$MANAGED_ROOT/.omarchy-assets-rollback."* ||
            "$path" == "$MANAGED_ROOT/.vesktop-state-rollback."* ||
            "$path" == "$MANAGED_ROOT/.settings-rollback."* ||
            "$path" == "$MANAGED_ROOT/.vesktop-settings-rollback."* ||
            "$path" == "$MANAGED_ROOT/.settings-client-rollback."* ||
            "$path" == "$MANAGED_ROOT/.settings-backup-client-rollback."* ||
            "$path" == "$MANAGED_ROOT/.omarchy-service-rollback."* ||
            "$path" == "$MANAGED_ROOT/.omarchy-timer-rollback."* ||
            "$path" == "${TMPDIR:-/tmp}/discord-voice-overlay."* ]]; then
            rm -rf -- "$path"
        fi
    done
    return "$exit_status"
}
trap cleanup EXIT

ERR_REPORTED=0
report_unexpected_error() {
    local status="$1" line="$2" command="$3"
    (( ERR_REPORTED )) && return 0
    ERR_REPORTED=1
    printf 'Error: unexpected failure (exit %s) at install.sh:%s: %s\n' "$status" "$line" "$command" >&2
}
trap 'report_unexpected_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

canonical() { realpath -m -- "$1"; }

require_absolute() {
    [[ "$1" == /* ]] || die "path must be absolute: $1"
}

safe_managed_path() {
    local path root
    path=$(canonical "$1")
    root=$(canonical "$MANAGED_ROOT")
    [[ "$path" == "$root" || "$path" == "$root/"* ]] || return 1
    [[ "$path" != "/" && "$path" != "$HOME" && "$path" != "$DATA_HOME" ]] || return 1
}

remove_owned_tree() {
    local path
    [[ ! -L "$1" ]] || die "refusing to remove symlink path: $1"
    path=$(canonical "$1")
    safe_managed_path "$path" || die "refusing to remove unowned path: $path"
    [[ "$path" == "$(canonical "$MANAGED_ROOT")" ||
        "$path" == "$(canonical "$MANAGED_ROOT")/"* ]] ||
        die "refusing to remove path outside managed tree: $path"
    [[ -e "$path" || -L "$path" ]] || return 0
    (( DRY_RUN )) && { info "[dry-run] remove $path"; return 0; }
    rm -rf -- "$1"
}

need_cmd() { command -v "$1" >/dev/null 2>&1 || die "required command not found: $1"; }

ensure_source_root() {
    [[ -f "$SOURCE_ROOT/plugin/src/index.ts" &&
        -f "$SOURCE_ROOT/overlay/Cargo.toml" ]] && return 0
    if [[ "${DVO_TEST_MODE:-0}" == 1 ]]; then
        [[ -f "$SOURCE_ROOT/plugin/src/index.ts" ]] ||
            die "test source root is incomplete: $SOURCE_ROOT"
        return 0
    fi
    need_cmd git
    local bootstrap_root
    bootstrap_root=$(mktemp -d "${TMPDIR:-/tmp}/discord-voice-overlay.XXXXXX")
    TEMP_PATHS+=("$bootstrap_root")
    git clone --quiet --depth 1 --branch "v$OVERLAY_VERSION" --single-branch \
        "https://github.com/$RELEASE_REPO.git" "$bootstrap_root/source" ||
        die "could not download Discord Voice Overlay v$OVERLAY_VERSION"
    SOURCE_ROOT="$bootstrap_root/source"
}

require_user() {
    local managed_root data_root
    [[ "$(id -u)" -ne 0 ]] || die "run this manager as your normal user, not as root"
    require_absolute "$CONFIG_HOME"
    require_absolute "$DATA_HOME"
    require_absolute "$STATE_HOME"
    require_absolute "$MANAGED_ROOT"
    [[ "$MANAGED_ROOT" == "$DATA_HOME/"* ]] ||
        die "managed data must remain under XDG_DATA_HOME: $MANAGED_ROOT"
    [[ ! -L "$MANAGED_ROOT" ]] || die "managed data path must not be a symlink: $MANAGED_ROOT"
    managed_root=$(canonical "$MANAGED_ROOT")
    data_root=$(canonical "$DATA_HOME")
    [[ "$managed_root" == "$data_root/"* ]] ||
        die "managed data must resolve under XDG_DATA_HOME: $MANAGED_ROOT"
}

system_path() {
    if [[ -n "$SYSTEM_ROOT" ]]; then
        printf '%s%s\n' "$SYSTEM_ROOT" "$1"
    else
        printf '%s\n' "$1"
    fi
}

state_get() {
    local wanted="$1" key value
    [[ -f "$STATE_FILE" ]] || return 1
    while IFS='=' read -r key value; do
        [[ "$key" == "$wanted" ]] || continue
        printf '%s\n' "$value"
        return 0
    done < "$STATE_FILE"
    return 1
}

state_is_valid() {
    local client overlay service vencord settings_path expected_settings_path settings_changed settings_had_file voice_controls voice_settings_path voice_settings_changed voice_settings_had_file
    [[ -f "$STATE_FILE" ]] || return 1
    [[ "$(state_get schema 2>/dev/null || true)" == "1" ]] || return 1
    [[ "$(state_get managed_root 2>/dev/null || true)" == "$MANAGED_ROOT" ]] || return 1
    client=$(state_get client 2>/dev/null || true)
    [[ "$client" == vesktop || "$client" == discord ]] || return 1
    voice_controls=$(state_get omarchy_voice_controls 2>/dev/null || printf '0')
    [[ "$voice_controls" == 0 || "$voice_controls" == 1 ]] || return 1
    [[ "$voice_controls" == 0 || "$client" == vesktop ]] || return 1
    overlay=$(state_get overlay_path 2>/dev/null || true)
    if [[ "$overlay" == "$MANAGED_ROOT/"* ]]; then
        safe_managed_path "$overlay" || return 1
    elif [[ "$overlay" != /usr/bin/vesktop-voice-overlay &&
        "$overlay" != "$HOME/.local/bin/vesktop-voice-overlay" ]]; then
        return 1
    fi
    service=$(state_get service_path 2>/dev/null || true)
    [[ "$service" == "$SERVICE_PATH" ]] || return 1
    vencord=$(state_get vencord_root 2>/dev/null || true)
    [[ "$vencord" == "$VENCORD_ROOT" ]] || return 1
    settings_path=$(state_get vencord_settings_path 2>/dev/null || true)
    expected_settings_path=$(settings_path_for_client "$client")
    [[ "$settings_path" == "$expected_settings_path" ||
        ( "$client" == vesktop && "$settings_path" == "$CONFIG_HOME/Vencord/settings/settings.json" ) ]] || return 1
    settings_changed=$(state_get vencord_settings_changed 2>/dev/null || true)
    settings_had_file=$(state_get vencord_settings_had_file 2>/dev/null || true)
    [[ "$settings_changed" == 0 || "$settings_changed" == 1 ]] || return 1
    [[ "$settings_had_file" == 0 || "$settings_had_file" == 1 ]] || return 1
    if [[ "$settings_changed" == 1 ]]; then
        [[ "$(state_get vencord_settings_managed_hash 2>/dev/null || true)" =~ ^[[:xdigit:]]{64}$ ]] || return 1
        if [[ "$settings_had_file" == 1 ]]; then
            [[ "$(state_get vencord_settings_original_hash 2>/dev/null || true)" =~ ^[[:xdigit:]]{64}$ ]] || return 1
            [[ -f "$VENCORD_SETTINGS_BACKUP" ]] || return 1
        fi
    fi
    voice_settings_changed=$(state_get omarchy_voice_settings_changed 2>/dev/null || printf '0')
    voice_settings_had_file=$(state_get omarchy_voice_settings_had_file 2>/dev/null || printf '0')
    [[ "$voice_settings_changed" == 0 || "$voice_settings_changed" == 1 ]] || return 1
    [[ "$voice_settings_had_file" == 0 || "$voice_settings_had_file" == 1 ]] || return 1
    if [[ "$voice_settings_changed" == 1 ]]; then
        voice_settings_path=$(state_get omarchy_voice_settings_path 2>/dev/null || true)
        [[ "$voice_settings_path" == "$OMARCHY_VOICE_SETTINGS_PATH" ]] || return 1
        [[ "$(state_get omarchy_voice_settings_managed_hash 2>/dev/null || true)" =~ ^[[:xdigit:]]{64}$ ]] || return 1
        if [[ "$voice_settings_had_file" == 1 ]]; then
            [[ "$(state_get omarchy_voice_settings_original_hash 2>/dev/null || true)" =~ ^[[:xdigit:]]{64}$ ]] || return 1
            [[ ! -L "$OMARCHY_VOICE_SETTINGS_BACKUP" && -f "$OMARCHY_VOICE_SETTINGS_BACKUP" ]] || return 1
        fi
    fi
    if [[ "$client" == discord ]]; then
        discord_target_is_safe "$(state_get discord_target 2>/dev/null || true)" || return 1
        [[ "$(state_get discord_original_hash 2>/dev/null || true)" =~ ^[[:xdigit:]]{64}$ ]] || return 1
    fi
}

settings_path_for_client() {
    if [[ "$1" == vesktop ]]; then
        printf '%s\n' "$CONFIG_HOME/vesktop/settings/settings.json"
    else
        printf '%s\n' "$CONFIG_HOME/Vencord/settings/settings.json"
    fi
}

select_vencord_settings_path() {
    local client="$1" target recorded setting_state rollback
    target=$(settings_path_for_client "$client")
    if [[ -f "$STATE_FILE" ]]; then
        recorded=$(state_get vencord_settings_path 2>/dev/null || true)
        if [[ "$recorded" != "$target" ]]; then
            if [[ "$recorded" == "$CONFIG_HOME/Vencord/settings/settings.json" ||
                "$recorded" == "$CONFIG_HOME/vesktop/settings/settings.json" ]]; then
                VENCORD_SETTINGS_PATH="$target"
                if ! setting_state=$(vencord_plugin_setting_state); then
                    VENCORD_SETTINGS_PATH="$recorded"
                    die "Vencord settings are malformed or unsafe; refusing migration: $target"
                fi
                VENCORD_SETTINGS_PATH="$recorded"
                load_vencord_settings_ownership
                if (( DRY_RUN )); then
                    info "[dry-run] migrate managed Vencord settings from $recorded to $target"
                    VENCORD_SETTINGS_PATH="$target"
                    return 0
                fi
                if [[ "$VENCORD_SETTINGS_CHANGED" == 1 && -f "$VENCORD_SETTINGS_PATH" &&
                    "$(sha256_file "$VENCORD_SETTINGS_PATH")" == "$VENCORD_SETTINGS_MANAGED_HASH" ]]; then
                    rollback=$(mktemp "$MANAGED_ROOT/.settings-client-rollback.XXXXXX")
                    TEMP_PATHS+=("$rollback")
                    cp -p -- "$VENCORD_SETTINGS_PATH" "$rollback"
                    PREVIOUS_SETTINGS_PATH="$VENCORD_SETTINGS_PATH"
                    PREVIOUS_SETTINGS_ROLLBACK_PATH="$rollback"
                fi
                if [[ -e "$VENCORD_SETTINGS_BACKUP" ]]; then
                    [[ ! -L "$VENCORD_SETTINGS_BACKUP" && -f "$VENCORD_SETTINGS_BACKUP" ]] ||
                        die 'previous Vencord settings backup is not a regular file'
                    rollback=$(mktemp "$MANAGED_ROOT/.settings-backup-client-rollback.XXXXXX")
                    TEMP_PATHS+=("$rollback")
                    cp -p -- "$VENCORD_SETTINGS_BACKUP" "$rollback"
                    PREVIOUS_SETTINGS_BACKUP_ROLLBACK_PATH="$rollback"
                    PREVIOUS_SETTINGS_BACKUP_HAD_FILE=1
                else
                    PREVIOUS_SETTINGS_BACKUP_HAD_FILE=0
                fi
                PREVIOUS_SETTINGS_BACKUP_SNAPSHOTTED=1
                restore_managed_vencord_plugin
                VENCORD_SETTINGS_CHANGED=0
                VENCORD_SETTINGS_HAD_FILE=0
                VENCORD_SETTINGS_ORIGINAL_HASH=""
                VENCORD_SETTINGS_MANAGED_HASH=""
            else
                die "stored Vencord settings path is not migratable: $recorded"
            fi
        fi
    fi
    VENCORD_SETTINGS_PATH="$target"
}

ensure_state_usable() {
    [[ ! -L "$STATE_FILE" ]] || die "installer state path is a symlink: $STATE_FILE"
    [[ ! -e "$STATE_FILE" || -f "$STATE_FILE" ]] || die "installer state is not a regular file: $STATE_FILE"
    [[ ! -f "$STATE_FILE" ]] || state_is_valid ||
        die "installer state is missing or corrupt; refusing to guess ownership: $STATE_FILE"
}

write_state() {
    local tmp
    (( DRY_RUN )) && { info "[dry-run] write installer state: $STATE_FILE"; return 0; }
    mkdir -p -- "$STATE_DIR"
    chmod 700 "$STATE_DIR"
    tmp=$(mktemp "$STATE_DIR/.state.XXXXXX")
    printf 'schema=1\ninstaller_version=%s\noverlay_version=%s\noverlay_path=%s\noverlay_method=%s\nclient=%s\nvencord_root=%s\nvencord_dist=%s\nvencord_revision=%s\nservice_path=%s\nvesktop_state_path=%s\nvesktop_state_had_file=%s\ndiscord_target=%s\ndiscord_original_hash=%s\nintegration_method=%s\nmanaged_root=%s\nvencord_settings_path=%s\nvencord_settings_changed=%s\nvencord_settings_had_file=%s\nvencord_settings_original_hash=%s\nvencord_settings_managed_hash=%s\nomarchy_voice_controls=%s\nomarchy_voice_settings_path=%s\nomarchy_voice_settings_changed=%s\nomarchy_voice_settings_had_file=%s\nomarchy_voice_settings_original_hash=%s\nomarchy_voice_settings_managed_hash=%s\n' \
        "$INSTALLER_VERSION" "$OVERLAY_VERSION" "$OVERLAY_EXECUTABLE" "$OVERLAY_METHOD" \
        "$SELECTED_CLIENT" "$VENCORD_ROOT" "$VENCORD_DIST" "$VENCORD_REV" \
        "$SERVICE_PATH" "$VESKTOP_STATE_PATH" "$VESKTOP_STATE_HAD_FILE" \
        "$DISCORD_TARGET" "$DISCORD_ORIGINAL_HASH" \
        "$( [[ "$SELECTED_CLIENT" == "discord" ]] && printf 'vencord-official-inject' || printf 'vesktop-state' )" \
        "$MANAGED_ROOT" "$VENCORD_SETTINGS_PATH" "$VENCORD_SETTINGS_CHANGED" \
        "$VENCORD_SETTINGS_HAD_FILE" "$VENCORD_SETTINGS_ORIGINAL_HASH" \
        "$VENCORD_SETTINGS_MANAGED_HASH" "$OMARCHY_VOICE_CONTROLS_ENABLED" \
        "$OMARCHY_VOICE_SETTINGS_PATH" "$OMARCHY_VOICE_SETTINGS_CHANGED" \
        "$OMARCHY_VOICE_SETTINGS_HAD_FILE" "$OMARCHY_VOICE_SETTINGS_ORIGINAL_HASH" \
        "$OMARCHY_VOICE_SETTINGS_MANAGED_HASH" > "$tmp"
    chmod 600 "$tmp"
    mv -f -- "$tmp" "$STATE_FILE"
}

confirm() {
    local prompt="$1" answer
    (( ASSUME_YES )) && return 0
    (( DRY_RUN )) && { info "[dry-run] $prompt"; return 0; }
    [[ -t 0 && -t 1 ]] || die "$prompt Re-run with --yes after reviewing the target."
    read -r -p "$prompt [y/N] " answer
    [[ "$answer" == "y" || "$answer" == "Y" ]]
}

detect_flatpaks() {
    local apps
    command -v flatpak >/dev/null 2>&1 || return 0
    apps=$(flatpak list --app --columns=application 2>/dev/null || true)
    if grep -Fxq 'dev.vencord.Vesktop' <<<"$apps"; then CLIENT_VESKTOP_FLATPAK=1; fi
    if grep -Fxq 'com.discordapp.Discord' <<<"$apps"; then CLIENT_DISCORD_FLATPAK=1; fi
}

detect_native_clients() {
    local vesktop_bin discord_bin
    vesktop_bin=$(system_path /usr/bin/vesktop)
    discord_bin=$(system_path /usr/bin/discord)
    if [[ -x "$vesktop_bin" ]] &&
        { [[ -d "$(system_path /usr/lib/vesktop)" ]] || [[ -d "$(system_path /opt/vesktop)" ]]; } &&
        { package_owns "$vesktop_bin" vesktop || package_owns "$vesktop_bin" vesktop-bin; }; then
        CLIENT_VESKTOP_NATIVE=1
    fi
    if [[ -x "$discord_bin" && -d "$(system_path /usr/share/discord)" ]] &&
        package_owns "$discord_bin" discord; then
        CLIENT_DISCORD_NATIVE=1
    fi
    detect_flatpaks
}

client_label() { [[ "$1" == "discord" ]] && printf 'Discord Desktop' || printf 'Vesktop'; }

package_owns() {
    local path="$1" package="$2" owner
    [[ -n "$SYSTEM_ROOT" ]] && return 0
    command -v pacman >/dev/null 2>&1 || return 0
    owner=$(LC_ALL=C pacman -Qo -- "$path" 2>/dev/null || true)
    [[ "$owner" == *" is owned by $package "* ]]
}

print_clients() {
    if (( CLIENT_DISCORD_NATIVE )); then info '  [native] Discord Desktop'; fi
    if (( CLIENT_VESKTOP_NATIVE )); then info '  [native] Vesktop'; fi
    if (( CLIENT_DISCORD_FLATPAK )); then info '  [unsupported] Discord Flatpak'; fi
    if (( CLIENT_VESKTOP_FLATPAK )); then info '  [unsupported] Vesktop Flatpak'; fi
    if (( ! CLIENT_DISCORD_NATIVE && ! CLIENT_VESKTOP_NATIVE &&
        ! CLIENT_DISCORD_FLATPAK && ! CLIENT_VESKTOP_FLATPAK )); then
        info '  none detected'
    fi
}

client_available() {
    [[ "$1" == "discord" && "$CLIENT_DISCORD_NATIVE" -eq 1 ]] ||
        [[ "$1" == "vesktop" && "$CLIENT_VESKTOP_NATIVE" -eq 1 ]]
}

select_client() {
    local choices=()
    client_available discord && choices+=(discord)
    client_available vesktop && choices+=(vesktop)

    if [[ -n "$REQUESTED_CLIENT" ]]; then
        client_available "$REQUESTED_CLIENT" || {
            if [[ "$REQUESTED_CLIENT" == "discord" && "$CLIENT_DISCORD_FLATPAK" -eq 1 ]]; then
                die 'Discord Flatpak is detected but unsupported; install the native Arch package'
            fi
            if [[ "$REQUESTED_CLIENT" == "vesktop" && "$CLIENT_VESKTOP_FLATPAK" -eq 1 ]]; then
                die 'Vesktop Flatpak is detected but unsupported; install the native Arch package'
            fi
            die "native $(client_label "$REQUESTED_CLIENT") installation not detected"
        }
        SELECTED_CLIENT="$REQUESTED_CLIENT"
        return 0
    fi

    case "${#choices[@]}" in
        0) die 'no supported native client detected; Flatpak, AppImage, and custom installations are unsupported' ;;
        1) SELECTED_CLIENT="${choices[0]}" ;;
        *)
            [[ -t 0 && -t 1 ]] || die 'both native clients are installed; select one with --client vesktop or --client discord'
            info 'Both supported clients are detected.'
            info '1) Discord Desktop'
            info '2) Vesktop'
            local choice
            read -r -p 'Choose client [1-2]: ' choice
            case "$choice" in
                1) SELECTED_CLIENT=discord ;;
                2) SELECTED_CLIENT=vesktop ;;
                *) die 'invalid client selection' ;;
            esac
            ;;
    esac
}

latest_discord_target() {
    local resources dir
    mapfile -t resources < <(printf '%s\n' "$CONFIG_HOME"/discord/app-*/resources | sort -V -r)
    for resources in "${resources[@]}"; do
        [[ -d "$resources" && -f "$resources/app.asar" ]] || continue
        dir=$(canonical "${resources%/resources}")
        [[ "$dir" == "$(canonical "$CONFIG_HOME/discord")/app-"* ]] || continue
        printf '%s\n' "$resources"
        return 0
    done
    return 1
}

discord_target_is_safe() {
    local target root
    target=$(canonical "$1")
    root=$(canonical "$CONFIG_HOME/discord")
    [[ ! -L "$1" && ! -L "$1/app.asar" && ! -L "$1/_app.asar" &&
        "$target" == "$root"/app-*/resources && -d "$target" ]]
}

sha256_file() { sha256sum -- "$1" | awk '{print $1}'; }

verify_checksum() {
    local file="$1" sums="$2" asset="$3" expected='' actual
    local hash name
    while IFS=' ' read -r hash name; do
        name="${name#\*}"
        [[ "$name" == "$asset" ]] || continue
        expected="$hash"
        break
    done < "$sums"
    [[ "$expected" =~ ^[[:xdigit:]]{64}$ ]] || die "checksum entry missing for $asset"
    actual=$(sha256_file "$file")
    [[ "$actual" == "$expected" ]] || die "checksum verification failed for $asset"
}

existing_overlay() {
    local candidate output
    for candidate in "$(system_path /usr/bin/vesktop-voice-overlay)" "$HOME/.local/bin/vesktop-voice-overlay"; do
        [[ -x "$candidate" ]] || continue
        output=$("$candidate" --version 2>/dev/null || true)
        [[ "$output" == *"$OVERLAY_VERSION"* ]] || continue
        printf '%s\n' "$candidate"
        return 0
    done
    return 1
}

install_managed_overlay() {
    local source="$1" version_dir tmp
    version_dir="$MANAGED_ROOT/versions/$OVERLAY_VERSION"
    [[ ! -L "$MANAGED_ROOT/versions" && ! -L "$version_dir" &&
        ! -L "$MANAGED_ROOT/current" ]] || die 'managed overlay paths must not be symlinks'
    if (( DRY_RUN )); then
        info "[dry-run] install overlay under $version_dir"
        OVERLAY_EXECUTABLE="$CURRENT_OVERLAY"
        OVERLAY_METHOD="managed-release"
        return 0
    fi
    mkdir -p -- "$version_dir" "$MANAGED_ROOT/current"
    tmp=$(mktemp "$version_dir/.overlay.XXXXXX")
    cp -- "$source" "$tmp"
    chmod 755 "$tmp"
    mv -f -- "$tmp" "$version_dir/vesktop-voice-overlay"
    ln -sfn -- "$version_dir/vesktop-voice-overlay" "$CURRENT_OVERLAY"
    OVERLAY_EXECUTABLE="$CURRENT_OVERLAY"
    OVERLAY_METHOD="managed-release"
    OVERLAY_CHANGED=1
}

download_overlay() {
    local tmpdir sums binary base
    need_cmd curl
    need_cmd sha256sum
    if (( DRY_RUN )); then
        info "[dry-run] download and verify overlay v$OVERLAY_VERSION from GitHub"
        install_managed_overlay /dev/null
        return 0
    fi
    tmpdir=$(mktemp -d "${TMPDIR:-/tmp}/discord-voice-overlay.XXXXXX")
    TEMP_PATHS+=("$tmpdir")
    base="https://github.com/$RELEASE_REPO/releases/download/v$OVERLAY_VERSION"
    sums="$tmpdir/SHA256SUMS"
    binary="$tmpdir/vesktop-voice-overlay"
    curl --fail --location --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 2 --output "$sums" "$base/SHA256SUMS"
    curl --fail --location --proto '=https' --proto-redir '=https' --tlsv1.2 --retry 2 --output "$binary" "$base/vesktop-voice-overlay"
    verify_checksum "$binary" "$sums" vesktop-voice-overlay
    install_managed_overlay "$binary"
}

ensure_overlay() {
    local existing
    if [[ -L "$CURRENT_OVERLAY" && -x "$CURRENT_OVERLAY" &&
        "$(canonical "$CURRENT_OVERLAY")" == "$MANAGED_ROOT/versions/"* ]]; then
        if "$CURRENT_OVERLAY" --version 2>/dev/null | grep -Fq "$OVERLAY_VERSION"; then
            OVERLAY_EXECUTABLE="$CURRENT_OVERLAY"
            OVERLAY_METHOD="managed-release"
            validate_overlay_executable
            info 'Overlay: existing managed release is current.'
            return 0
        fi
    fi
    if [[ -n "${DVO_OVERLAY_BINARY:-}" ]]; then
        [[ -x "$DVO_OVERLAY_BINARY" ]] || die "DVO_OVERLAY_BINARY is not executable"
        install_managed_overlay "$DVO_OVERLAY_BINARY"
        validate_overlay_executable
        info 'Overlay: installed supplied local binary.'
        return 0
    fi
    if existing=$(existing_overlay); then
        OVERLAY_EXECUTABLE="$existing"
        OVERLAY_METHOD="existing-unmanaged"
        validate_overlay_executable
        info "Overlay: using existing compatible binary $existing."
        return 0
    fi
    download_overlay
    validate_overlay_executable
    info 'Overlay: downloaded and checksum-verified release binary.'
}

validate_overlay_executable() {
    (( DRY_RUN )) && return 0
    [[ -x "$OVERLAY_EXECUTABLE" ]] || die "overlay executable is missing: $OVERLAY_EXECUTABLE"
    "$OVERLAY_EXECUTABLE" --version >/dev/null ||
        die "overlay executable cannot start: $OVERLAY_EXECUTABLE"
}

plugin_files=(
    index.ts
    native.ts
    protocol.ts
    resendCache.ts
    voiceState.ts
)

omarchy_voice_plugin_files=(index.ts native.ts)

plugin_hash() {
    local file
    for file in "${plugin_files[@]}"; do
        [[ -f "$SOURCE_ROOT/plugin/src/$file" ]] || die "missing plugin source: $file"
        sha256sum -- "$SOURCE_ROOT/plugin/src/$file"
    done | sha256sum | awk '{print $1}'
}

source_plugin_hash() {
    local file hash
    for file in "${plugin_files[@]}"; do
        [[ -f "$SOURCE_ROOT/plugin/src/$file" ]] || die "missing plugin source: $file"
        hash=$(sha256sum -- "$SOURCE_ROOT/plugin/src/$file" | awk '{print $1}')
        printf '%s  %s\n' "$hash" "$file"
    done | sha256sum | awk '{print $1}'
}

omarchy_voice_plugin_hash() {
    local file
    for file in "${omarchy_voice_plugin_files[@]}"; do
        [[ -f "$SOURCE_ROOT/integrations/omarchy-discord/userplugin/$file" ]] ||
            die "missing Vesktop voice-control plugin source: $file"
        sha256sum -- "$SOURCE_ROOT/integrations/omarchy-discord/userplugin/$file"
    done | sha256sum | awk '{print $1}'
}

source_omarchy_voice_plugin_hash() {
    local file hash
    for file in "${omarchy_voice_plugin_files[@]}"; do
        [[ -f "$SOURCE_ROOT/integrations/omarchy-discord/userplugin/$file" ]] ||
            die "missing Vesktop voice-control plugin source: $file"
        hash=$(sha256sum -- "$SOURCE_ROOT/integrations/omarchy-discord/userplugin/$file" | awk '{print $1}')
        printf '%s  %s\n' "$hash" "$file"
    done | sha256sum | awk '{print $1}'
}

omarchy_voice_plugin_matches() {
    local file
    for file in "${omarchy_voice_plugin_files[@]}"; do
        cmp -s -- "$SOURCE_ROOT/integrations/omarchy-discord/userplugin/$file" \
            "$VENCORD_ROOT/src/userplugins/vesktopVoiceControl/$file" || return 1
    done
}

managed_plugin_hash() {
    local file hash
    for file in "${plugin_files[@]}"; do
        [[ -f "$VENCORD_ROOT/src/userplugins/vesktopVoiceOverlay/$file" ]] || return 1
        hash=$(sha256sum -- "$VENCORD_ROOT/src/userplugins/vesktopVoiceOverlay/$file" | awk '{print $1}')
        printf '%s  %s\n' "$hash" "$file"
    done | sha256sum | awk '{print $1}'
}

managed_omarchy_voice_plugin_hash() {
    local file hash
    for file in "${omarchy_voice_plugin_files[@]}"; do
        [[ -f "$VENCORD_ROOT/src/userplugins/vesktopVoiceControl/$file" ]] || return 1
        hash=$(sha256sum -- "$VENCORD_ROOT/src/userplugins/vesktopVoiceControl/$file" | awk '{print $1}')
        printf '%s  %s\n' "$hash" "$file"
    done | sha256sum | awk '{print $1}'
}

legacy_managed_plugin_hash() {
    local file hash
    for file in "${plugin_files[@]}"; do
        [[ -f "$VENCORD_ROOT/src/userplugins/vesktopVoiceOverlay/$file" ]] || return 1
        hash=$(sha256sum -- "$VENCORD_ROOT/src/userplugins/vesktopVoiceOverlay/$file" | awk '{print $1}')
        printf '%s  %s\n' "$hash" "$SCRIPT_DIR/plugin/src/$file"
    done | sha256sum | awk '{print $1}'
}

legacy_managed_omarchy_voice_plugin_hash() {
    local file hash
    for file in "${omarchy_voice_plugin_files[@]}"; do
        [[ -f "$VENCORD_ROOT/src/userplugins/vesktopVoiceControl/$file" ]] || return 1
        hash=$(sha256sum -- "$VENCORD_ROOT/src/userplugins/vesktopVoiceControl/$file" | awk '{print $1}')
        printf '%s  %s\n' "$hash" "$SCRIPT_DIR/integrations/omarchy-discord/userplugin/$file"
    done | sha256sum | awk '{print $1}'
}

resolve_omarchy_voice_controls() {
    local stored="" plugin_enabled="missing"
    if [[ -n "$REQUESTED_OMARCHY_VOICE_CONTROLS" ]]; then
        OMARCHY_VOICE_CONTROLS_ENABLED="$REQUESTED_OMARCHY_VOICE_CONTROLS"
    elif [[ -f "$STATE_FILE" ]]; then
        stored=$(state_get omarchy_voice_controls 2>/dev/null || true)
        if [[ "$stored" == 0 || "$stored" == 1 ]]; then
            OMARCHY_VOICE_CONTROLS_ENABLED="$stored"
        elif [[ "$SELECTED_CLIENT" == vesktop ]] && omarchy_voice_plugin_matches; then
            plugin_enabled=$(omarchy_voice_plugin_setting_state 2>/dev/null || true)
            [[ "$plugin_enabled" == enabled ]] && OMARCHY_VOICE_CONTROLS_ENABLED=1
        fi
    fi
    if [[ "$SELECTED_CLIENT" != vesktop && "$OMARCHY_VOICE_CONTROLS_ENABLED" == 1 &&
        -z "$REQUESTED_OMARCHY_VOICE_CONTROLS" ]]; then
        OMARCHY_VOICE_CONTROLS_ENABLED=0
        REQUESTED_OMARCHY_VOICE_CONTROLS=0
    fi
    [[ "$SELECTED_CLIENT" == vesktop || "$OMARCHY_VOICE_CONTROLS_ENABLED" == 0 ]] ||
        die 'Vesktop voice controls require --client vesktop'
}

managed_vencord_valid() {
    local marker revision hash voice_enabled voice_hash
    marker="$VENCORD_ROOT/.discord-voice-overlay-build"
    [[ -f "$marker" && -d "$VENCORD_DIST" ]] || return 1
    revision=$(awk -F= '$1 == "revision" {print $2}' "$marker")
    hash=$(awk -F= '$1 == "plugin_hash" {print $2}' "$marker")
    [[ "$revision" == "$VENCORD_REV" &&
        ( "$hash" == "$(source_plugin_hash)" || "$hash" == "$(plugin_hash)" ) ]] || return 1
    voice_enabled=$(awk -F= '$1 == "omarchy_voice_controls" {print $2}' "$marker")
    voice_enabled=${voice_enabled:-0}
    [[ "$voice_enabled" == "$OMARCHY_VOICE_CONTROLS_ENABLED" ]] || return 1
    if [[ "$voice_enabled" == 1 ]]; then
        voice_hash=$(awk -F= '$1 == "omarchy_voice_plugin_hash" {print $2}' "$marker")
        [[ "$voice_hash" == "$(source_omarchy_voice_plugin_hash)" ||
            "$voice_hash" == "$(omarchy_voice_plugin_hash)" ]] || return 1
        omarchy_voice_plugin_matches || return 1
    fi
    [[ -f "$VENCORD_DIST/vencordDesktopMain.js" &&
        -f "$VENCORD_DIST/vencordDesktopRenderer.js" ]] || return 1
    if [[ "$voice_enabled" == 1 ]]; then
        grep -Fq 'VesktopVoiceControl' "$VENCORD_DIST/vencordDesktopMain.js" || return 1
        grep -Fq 'VesktopVoiceControl' "$VENCORD_DIST/vencordDesktopRenderer.js" || return 1
    elif [[ -e "$VENCORD_ROOT/src/userplugins/vesktopVoiceControl" ]]; then
        return 1
    fi
    local file
    for file in "${plugin_files[@]}"; do
        cmp -s -- "$SOURCE_ROOT/plugin/src/$file" "$VENCORD_ROOT/src/userplugins/vesktopVoiceOverlay/$file" || return 1
    done
    grep -Fq 'VesktopVoiceOverlay' "$VENCORD_DIST/vencordDesktopMain.js" &&
        grep -Fq 'VesktopVoiceOverlay' "$VENCORD_DIST/vencordDesktopRenderer.js"
}

managed_vencord_safe_to_replace() {
    local entry path marker_plugin_hash marker_voice_hash
    [[ ! -e "$VENCORD_ROOT" ]] && return 0
    [[ -f "$VENCORD_ROOT/.discord-voice-overlay-build" && -d "$VENCORD_ROOT/.git" ]] || return 1
    marker_plugin_hash=$(awk -F= '$1 == "plugin_hash" {print $2}' "$VENCORD_ROOT/.discord-voice-overlay-build")
    [[ "$marker_plugin_hash" == "$(managed_plugin_hash)" ||
        "$marker_plugin_hash" == "$(legacy_managed_plugin_hash)" ]] || return 1
    local installed_voice_controls
    installed_voice_controls=$(awk -F= '$1 == "omarchy_voice_controls" {print $2}' "$VENCORD_ROOT/.discord-voice-overlay-build")
    installed_voice_controls=${installed_voice_controls:-0}
    if [[ -d "$VENCORD_ROOT/src/userplugins" ]]; then
        for entry in "$VENCORD_ROOT/src/userplugins"/*; do
            [[ -e "$entry" ]] || continue
            case "$(basename -- "$entry")" in
                vesktopVoiceOverlay) ;;
                vesktopVoiceControl)
                    [[ "$installed_voice_controls" == 1 ]] || return 1
                    ;;
                *) return 1 ;;
            esac
        done
    fi
    while IFS=' ' read -r _ path; do
        [[ -n "$path" ]] || continue
        case "$path" in
            .discord-voice-overlay-build|\
            src/userplugins/vesktopVoiceOverlay/index.ts|\
            src/userplugins/vesktopVoiceOverlay/native.ts|\
            src/userplugins/vesktopVoiceOverlay/protocol.ts|\
            src/userplugins/vesktopVoiceOverlay/resendCache.ts|\
            src/userplugins/vesktopVoiceOverlay/voiceState.ts) ;;
            src/userplugins/vesktopVoiceControl/index.ts|\
            src/userplugins/vesktopVoiceControl/native.ts)
                [[ "$installed_voice_controls" == 1 ]] || return 1
                ;;
            *) return 1 ;;
        esac
    done < <(git -C "$VENCORD_ROOT" status --porcelain)
    if [[ "$installed_voice_controls" == 1 ]]; then
        marker_voice_hash=$(awk -F= '$1 == "omarchy_voice_plugin_hash" {print $2}' "$VENCORD_ROOT/.discord-voice-overlay-build")
        [[ "$marker_voice_hash" == "$(managed_omarchy_voice_plugin_hash)" ||
            "$marker_voice_hash" == "$(legacy_managed_omarchy_voice_plugin_hash)" ]] || return 1
    fi
}

build_managed_vencord() {
    local stage stage_v remote actual marker hash voice_hash
    need_cmd git
    need_cmd pnpm
    need_cmd sha256sum
    if [[ "${DVO_TEST_MODE:-0}" != 1 ]]; then
        [[ "$VENCORD_REPO" == "https://github.com/Vendicated/Vencord.git" ||
            "$VENCORD_REPO" == "https://github.com/Vendicated/Vencord" ]] ||
            die 'managed Vencord repository must be the official GitHub repository'
    fi
    if (( DRY_RUN )); then
        info "[dry-run] clone Vencord at $VENCORD_REV and build the managed plugin"
        return 0
    fi
    mkdir -p -- "$MANAGED_ROOT"
    [[ ! -L "$VENCORD_ROOT" ]] || die "managed Vencord path must not be a symlink: $VENCORD_ROOT"
    if [[ -e "$VENCORD_ROOT" && ! -f "$VENCORD_ROOT/.discord-voice-overlay-build" ]]; then
        die "managed Vencord path exists without installer ownership marker: $VENCORD_ROOT"
    fi
    managed_vencord_safe_to_replace ||
        die 'managed Vencord contains unrecognized user customizations; refusing replacement'
    stage=$(mktemp -d "$MANAGED_ROOT/.staging.XXXXXX")
    TEMP_PATHS+=("$stage")
    stage_v="$stage/vencord"
    git clone "$VENCORD_REPO" "$stage_v"
    git -C "$stage_v" checkout --detach "$VENCORD_REV"
    remote=$(git -C "$stage_v" remote get-url origin)
    if [[ "${DVO_TEST_MODE:-0}" == 1 ]]; then
        [[ "$remote" == "$VENCORD_REPO" ]] || die 'test managed checkout remote mismatch'
    else
        [[ "$remote" == "https://github.com/Vendicated/Vencord.git" ||
            "$remote" == "https://github.com/Vendicated/Vencord" ]] ||
            die "managed checkout remote is not official Vencord"
    fi
    actual=$(git -C "$stage_v" rev-parse HEAD)
    [[ "$actual" == "$VENCORD_REV" ]] || die "managed Vencord checkout revision mismatch"
    mkdir -p -- "$stage_v/src/userplugins/vesktopVoiceOverlay"
    local file
    for file in "${plugin_files[@]}"; do
        cp -- "$SOURCE_ROOT/plugin/src/$file" "$stage_v/src/userplugins/vesktopVoiceOverlay/$file"
    done
    if [[ "$OMARCHY_VOICE_CONTROLS_ENABLED" == 1 ]]; then
        mkdir -p -- "$stage_v/src/userplugins/vesktopVoiceControl"
        for file in "${omarchy_voice_plugin_files[@]}"; do
            cp -- "$SOURCE_ROOT/integrations/omarchy-discord/userplugin/$file" \
                "$stage_v/src/userplugins/vesktopVoiceControl/$file"
        done
    fi
    (cd "$stage_v" && VENCORD_USER_DATA_DIR="$MANAGED_ROOT/vencord-data" VENCORD_DEV_INSTALL=1 pnpm install --frozen-lockfile)
    (cd "$stage_v" && VENCORD_USER_DATA_DIR="$MANAGED_ROOT/vencord-data" VENCORD_DEV_INSTALL=1 pnpm build)
    printf '{}\n' > "$stage_v/dist/package.json"
    grep -Fq 'VesktopVoiceOverlay' "$stage_v/dist/vencordDesktopMain.js" || die 'plugin missing from Vencord main bundle'
    grep -Fq 'VesktopVoiceOverlay' "$stage_v/dist/vencordDesktopRenderer.js" || die 'plugin missing from Vencord renderer bundle'
    if [[ "$OMARCHY_VOICE_CONTROLS_ENABLED" == 1 ]]; then
        grep -Fq 'VesktopVoiceControl' "$stage_v/dist/vencordDesktopMain.js" || die 'VesktopVoiceControl missing from Vencord main bundle'
        grep -Fq 'VesktopVoiceControl' "$stage_v/dist/vencordDesktopRenderer.js" || die 'VesktopVoiceControl missing from Vencord renderer bundle'
        voice_hash=$(source_omarchy_voice_plugin_hash)
    else
        voice_hash=""
    fi
    hash=$(source_plugin_hash)
    marker="$stage_v/.discord-voice-overlay-build"
    printf 'revision=%s\nplugin_hash=%s\nomarchy_voice_controls=%s\nomarchy_voice_plugin_hash=%s\n' \
        "$VENCORD_REV" "$hash" "$OMARCHY_VOICE_CONTROLS_ENABLED" "$voice_hash" > "$marker"
    chmod 644 "$marker"
    if [[ -e "$VENCORD_ROOT" ]]; then
        remove_owned_tree "$MANAGED_ROOT/vencord.previous"
        mv -- "$VENCORD_ROOT" "$MANAGED_ROOT/vencord.previous"
        VENCORD_OLD_ROOT_MOVED_THIS_RUN=1
    fi
    mv -- "$stage_v" "$VENCORD_ROOT"
    VENCORD_REPLACED_THIS_RUN=1
    VENCORD_ROOT="$MANAGED_ROOT/vencord"
    VENCORD_DIST="$VENCORD_ROOT/dist"
}

ensure_managed_vencord() {
    if managed_vencord_valid; then
        info 'Vencord: existing managed build is current.'
        return 0
    fi
    build_managed_vencord
    info "Vencord: managed build ready at $VENCORD_DIST."
}

ensure_omarchy_voice_assets() {
    local file tmp
    (( OMARCHY_VOICE_CONTROLS_ENABLED )) || return 0
    need_cmd python3
    if (( DRY_RUN )); then
        info "[dry-run] install the optional omarchy-discord bridge under $OMARCHY_INTEGRATION_ROOT"
        return 0
    fi
    snapshot_omarchy_voice_assets
    [[ ! -L "$OMARCHY_INTEGRATION_ROOT" ]] || die 'omarchy-discord integration path must not be a symlink'
    mkdir -p -- "$OMARCHY_INTEGRATION_ROOT"
    for file in vbridge.py rpc-adapter.py update-omarchy-plugin.py; do
        [[ ! -L "$OMARCHY_INTEGRATION_ROOT/$file" ]] || die "refusing to overwrite symlink: $OMARCHY_INTEGRATION_ROOT/$file"
        tmp=$(mktemp "$OMARCHY_INTEGRATION_ROOT/.${file}.XXXXXX")
        cp -- "$SOURCE_ROOT/integrations/omarchy-discord/$file" "$tmp"
        chmod 755 "$tmp"
        mv -f -- "$tmp" "$OMARCHY_INTEGRATION_ROOT/$file"
    done
    python3 "$OMARCHY_INTEGRATION_ROOT/update-omarchy-plugin.py" --capture
}

omarchy_update_service_content() {
    local executable config_home
    executable=$(systemd_exec_path "$OMARCHY_INTEGRATION_ROOT/update-omarchy-plugin.py")
    config_home=${CONFIG_HOME//\\/\\\\}
    config_home=${config_home//\"/\\\"}
    config_home=${config_home//\$/\\\$}
    config_home=${config_home//%/%%}
    printf '[Unit]\nDescription=Safely update the Omarchy Discord Vesktop bridge\nAfter=default.target\n\n[Service]\nType=oneshot\nEnvironment="XDG_CONFIG_HOME=%s"\nExecStart=/usr/bin/python3 %s\n' "$config_home" "$executable"
}

omarchy_update_service_content_legacy() {
    local executable
    executable=$(systemd_exec_path "$OMARCHY_INTEGRATION_ROOT/update-omarchy-plugin.py")
    printf '[Unit]\nDescription=Safely update the Omarchy Discord Vesktop bridge\nAfter=default.target\n\n[Service]\nType=oneshot\nExecStart=/usr/bin/python3 %s\n' "$executable"
}

omarchy_update_timer_content() {
    printf '[Unit]\nDescription=Daily safe update check for omarchy-discord\n\n[Timer]\nOnCalendar=daily\nRandomizedDelaySec=30m\nPersistent=true\nUnit=discord-voice-overlay-omarchy-update.service\n\n[Install]\nWantedBy=timers.target\n'
}

ensure_omarchy_update_units() {
    local service_tmp timer_tmp timer_was_present=0 timer_enabled
    (( OMARCHY_VOICE_CONTROLS_ENABLED )) || return 0
    [[ -d "$OMARCHY_PLUGIN_DIR/.git" ]] || {
        info 'Omarchy Discord auto-update: not enabled (no git-managed panel checkout found).'
        remove_omarchy_update_units
        return 0
    }
    if (( DRY_RUN )); then
        info "[dry-run] install daily omarchy-discord update timer at $OMARCHY_UPDATE_TIMER_PATH"
        return 0
    fi
    mkdir -p -- "$(dirname -- "$OMARCHY_UPDATE_SERVICE_PATH")"
    [[ ! -L "$OMARCHY_UPDATE_SERVICE_PATH" && ! -L "$OMARCHY_UPDATE_TIMER_PATH" ]] ||
        die 'Omarchy update unit paths must not be symlinks'
    if [[ -e "$OMARCHY_UPDATE_SERVICE_PATH" ]]; then
        [[ -f "$OMARCHY_UPDATE_SERVICE_PATH" ]] ||
            die "existing update service differs; refusing to overwrite: $OMARCHY_UPDATE_SERVICE_PATH"
        if ! cmp -s <(omarchy_update_service_content) "$OMARCHY_UPDATE_SERVICE_PATH"; then
            if cmp -s <(omarchy_update_service_content_legacy) "$OMARCHY_UPDATE_SERVICE_PATH"; then
                service_tmp=$(mktemp "$(dirname -- "$OMARCHY_UPDATE_SERVICE_PATH")/.discord-voice-overlay-update.XXXXXX")
                omarchy_update_service_content > "$service_tmp"
                chmod 644 "$service_tmp"
                mv -f -- "$service_tmp" "$OMARCHY_UPDATE_SERVICE_PATH"
            else
                die "existing update service differs; refusing to overwrite: $OMARCHY_UPDATE_SERVICE_PATH"
            fi
        fi
    else
        service_tmp=$(mktemp "$(dirname -- "$OMARCHY_UPDATE_SERVICE_PATH")/.discord-voice-overlay-update.XXXXXX")
        omarchy_update_service_content > "$service_tmp"
        chmod 644 "$service_tmp"
        mv -f -- "$service_tmp" "$OMARCHY_UPDATE_SERVICE_PATH"
        OMARCHY_UPDATE_SERVICE_CREATED_THIS_RUN=1
    fi
    if [[ -e "$OMARCHY_UPDATE_TIMER_PATH" ]]; then
        if [[ ! -f "$OMARCHY_UPDATE_TIMER_PATH" ]] ||
            ! cmp -s <(omarchy_update_timer_content) "$OMARCHY_UPDATE_TIMER_PATH"; then
            die "existing update timer differs; refusing to overwrite: $OMARCHY_UPDATE_TIMER_PATH"
        fi
        timer_was_present=1
    else
        timer_tmp=$(mktemp "$(dirname -- "$OMARCHY_UPDATE_TIMER_PATH")/.discord-voice-overlay-update.XXXXXX")
        omarchy_update_timer_content > "$timer_tmp"
        chmod 644 "$timer_tmp"
        mv -f -- "$timer_tmp" "$OMARCHY_UPDATE_TIMER_PATH"
        OMARCHY_UPDATE_TIMER_CREATED_THIS_RUN=1
    fi
    need_cmd systemctl
    systemctl --user daemon-reload
    if (( timer_was_present )); then
        timer_enabled=$(systemctl --user is-enabled discord-voice-overlay-omarchy-update.timer 2>/dev/null || true)
        if [[ "$timer_enabled" != enabled ]]; then
            info 'Omarchy Discord auto-update remains disabled by the user.'
            return 0
        fi
    fi
    systemctl --user enable --now discord-voice-overlay-omarchy-update.timer
    info 'Omarchy Discord auto-update: daily check enabled with rollback on bridge conflicts.'
}

remove_omarchy_update_units() {
    local changed=0 managed_service=0
    if [[ -e "$OMARCHY_UPDATE_SERVICE_PATH" ]]; then
        if cmp -s <(omarchy_update_service_content) "$OMARCHY_UPDATE_SERVICE_PATH" ||
            cmp -s <(omarchy_update_service_content_legacy) "$OMARCHY_UPDATE_SERVICE_PATH"; then
            managed_service=1
        fi
    fi
    if (( managed_service )); then
        if (( ! DRY_RUN )) && systemctl --user is-active discord-voice-overlay-omarchy-update.service >/dev/null 2>&1; then
            systemctl --user stop discord-voice-overlay-omarchy-update.service >/dev/null 2>&1 || {
                warn "could not stop the active Omarchy updater; preserving bridge assets and units"
                return 1
            }
        fi
    fi
    if [[ -e "$OMARCHY_UPDATE_TIMER_PATH" ]]; then
        [[ ! -L "$OMARCHY_UPDATE_TIMER_PATH" && -f "$OMARCHY_UPDATE_TIMER_PATH" ]] ||
            die "refusing to remove non-regular update timer: $OMARCHY_UPDATE_TIMER_PATH"
        if cmp -s <(omarchy_update_timer_content) "$OMARCHY_UPDATE_TIMER_PATH"; then
            if (( ! DRY_RUN )); then
                systemctl --user disable --now discord-voice-overlay-omarchy-update.timer >/dev/null 2>&1 || {
                    warn "could not stop managed Omarchy update timer; preserving $OMARCHY_UPDATE_TIMER_PATH"
                    return 1
                }
                rm -f -- "$OMARCHY_UPDATE_TIMER_PATH"
            else
                info "[dry-run] remove update timer $OMARCHY_UPDATE_TIMER_PATH"
            fi
            changed=1
        else
            warn "leaving foreign update timer untouched: $OMARCHY_UPDATE_TIMER_PATH"
        fi
    fi
    if [[ -e "$OMARCHY_UPDATE_SERVICE_PATH" ]]; then
        [[ ! -L "$OMARCHY_UPDATE_SERVICE_PATH" && -f "$OMARCHY_UPDATE_SERVICE_PATH" ]] ||
            die "refusing to remove non-regular update service: $OMARCHY_UPDATE_SERVICE_PATH"
        if cmp -s <(omarchy_update_service_content) "$OMARCHY_UPDATE_SERVICE_PATH" ||
            cmp -s <(omarchy_update_service_content_legacy) "$OMARCHY_UPDATE_SERVICE_PATH"; then
            if (( ! DRY_RUN )); then
                rm -f -- "$OMARCHY_UPDATE_SERVICE_PATH"
            fi
            changed=1
        else
            warn "leaving foreign update service untouched: $OMARCHY_UPDATE_SERVICE_PATH"
        fi
    fi
    if (( changed && !DRY_RUN )); then systemctl --user daemon-reload || true; fi
}

remove_omarchy_voice_assets() {
    local file
    if (( DRY_RUN )); then
        info "[dry-run] remove the optional omarchy-discord bridge from $OMARCHY_INTEGRATION_ROOT"
        return 0
    fi
    if [[ -f "$OMARCHY_INTEGRATION_ROOT/panel-adaptation.patch" &&
        ! -d "$OMARCHY_PLUGIN_DIR/.git" ]]; then
        die 'managed Omarchy panel adaptation has no plugin checkout to restore'
    fi
    if [[ -f "$OMARCHY_INTEGRATION_ROOT/panel-adaptation.patch" ]]; then
        warn 'panel adaptation ownership is not provable; remove it manually before disabling the bridge'
        return 1
    fi
    remove_omarchy_update_units || return 1
    [[ ! -L "$OMARCHY_INTEGRATION_ROOT" ]] || die 'omarchy-discord integration path must not be a symlink'
    # panel-adaptation.patch is listed for symmetry even though the conservative
    # ownership check above returns early while a patch exists.
    for file in vbridge.py rpc-adapter.py update-omarchy-plugin.py panel-adaptation.patch; do
        [[ ! -L "$OMARCHY_INTEGRATION_ROOT/$file" ]] || die "refusing to remove symlink: $OMARCHY_INTEGRATION_ROOT/$file"
        rm -f -- "$OMARCHY_INTEGRATION_ROOT/$file"
    done
    rmdir -- "$OMARCHY_INTEGRATION_ROOT" 2>/dev/null || true
}

snapshot_omarchy_voice_assets() {
    (( DRY_RUN )) && return 0
    (( OMARCHY_VOICE_ASSETS_MODIFIED_THIS_RUN )) && return 0
    [[ -e "$OMARCHY_INTEGRATION_ROOT" ]] || {
        OMARCHY_VOICE_ASSETS_HAD_ROOT=0
        OMARCHY_VOICE_ASSETS_MODIFIED_THIS_RUN=1
        return 0
    }
    [[ ! -L "$OMARCHY_INTEGRATION_ROOT" ]] || die 'omarchy-discord integration path must not be a symlink'
    OMARCHY_VOICE_ASSETS_HAD_ROOT=1
    OMARCHY_VOICE_ASSETS_ROLLBACK_PATH=$(mktemp -d "$MANAGED_ROOT/.omarchy-assets-rollback.XXXXXX")
    TEMP_PATHS+=("$OMARCHY_VOICE_ASSETS_ROLLBACK_PATH")
    cp -a -- "$OMARCHY_INTEGRATION_ROOT/." "$OMARCHY_VOICE_ASSETS_ROLLBACK_PATH/"
    OMARCHY_VOICE_ASSETS_MODIFIED_THIS_RUN=1
}

snapshot_omarchy_update_units() {
    local rollback
    (( DRY_RUN )) && return 0
    (( OMARCHY_UPDATE_UNITS_MODIFIED_THIS_RUN )) && return 0
    if [[ -f "$OMARCHY_UPDATE_SERVICE_PATH" ]] &&
        (cmp -s <(omarchy_update_service_content) "$OMARCHY_UPDATE_SERVICE_PATH" ||
            cmp -s <(omarchy_update_service_content_legacy) "$OMARCHY_UPDATE_SERVICE_PATH"); then
        rollback=$(mktemp "$MANAGED_ROOT/.omarchy-service-rollback.XXXXXX")
        TEMP_PATHS+=("$rollback")
        cp -p -- "$OMARCHY_UPDATE_SERVICE_PATH" "$rollback"
        OMARCHY_UPDATE_SERVICE_ROLLBACK_PATH="$rollback"
        OMARCHY_UPDATE_UNITS_MODIFIED_THIS_RUN=1
    fi
    if [[ -f "$OMARCHY_UPDATE_TIMER_PATH" ]] &&
        cmp -s <(omarchy_update_timer_content) "$OMARCHY_UPDATE_TIMER_PATH"; then
        rollback=$(mktemp "$MANAGED_ROOT/.omarchy-timer-rollback.XXXXXX")
        TEMP_PATHS+=("$rollback")
        cp -p -- "$OMARCHY_UPDATE_TIMER_PATH" "$rollback"
        OMARCHY_UPDATE_TIMER_ROLLBACK_PATH="$rollback"
        [[ "$(systemctl --user is-enabled discord-voice-overlay-omarchy-update.timer 2>/dev/null || true)" == enabled ]] &&
            OMARCHY_UPDATE_TIMER_WAS_ENABLED=1
        OMARCHY_UPDATE_UNITS_MODIFIED_THIS_RUN=1
    fi
}

vencord_plugin_setting_state() {
    [[ -e "$VENCORD_SETTINGS_PATH" ]] || { printf 'missing\n'; return 0; }
    [[ ! -L "$VENCORD_SETTINGS_PATH" && -f "$VENCORD_SETTINGS_PATH" ]] || return 1
    node -e '
const fs = require("fs");
const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
if (!data || typeof data !== "object" || Array.isArray(data)) throw new Error("settings root is not an object");
if (data.plugins !== undefined && (!data.plugins || typeof data.plugins !== "object" || Array.isArray(data.plugins))) throw new Error("plugins is not an object");
const plugin = data.plugins?.VesktopVoiceOverlay;
if (plugin !== undefined && (!plugin || typeof plugin !== "object" || Array.isArray(plugin))) throw new Error("plugin settings are not an object");
if (plugin?.enabled !== undefined && typeof plugin.enabled !== "boolean") throw new Error("plugin enabled setting is not boolean");
process.stdout.write(plugin?.enabled === true ? "enabled\n" : plugin?.enabled === false ? "disabled\n" : "missing\n");
' "$VENCORD_SETTINGS_PATH"
}

load_vencord_settings_ownership() {
    if [[ -f "$STATE_FILE" ]]; then
        VENCORD_SETTINGS_CHANGED=$(state_get vencord_settings_changed 2>/dev/null || printf '0')
        VENCORD_SETTINGS_HAD_FILE=$(state_get vencord_settings_had_file 2>/dev/null || printf '0')
        VENCORD_SETTINGS_ORIGINAL_HASH=$(state_get vencord_settings_original_hash 2>/dev/null || true)
        VENCORD_SETTINGS_MANAGED_HASH=$(state_get vencord_settings_managed_hash 2>/dev/null || true)
    fi
}

enable_managed_vencord_plugin() {
    local setting_state rollback tmp mode
    if (( DRY_RUN )); then
        info "[dry-run] enable VesktopVoiceOverlay in $VENCORD_SETTINGS_PATH"
        return 0
    fi
    need_cmd node
    if ! setting_state=$(vencord_plugin_setting_state); then
        die "Vencord settings are malformed; refusing to overwrite: $VENCORD_SETTINGS_PATH"
    fi
    if [[ "$setting_state" == enabled ]]; then
        if [[ ! -f "$STATE_FILE" ]]; then
            if [[ -e "$VENCORD_SETTINGS_PATH" ]]; then
                [[ ! -L "$VENCORD_SETTINGS_PATH" && -f "$VENCORD_SETTINGS_PATH" ]] ||
                    die "Vencord settings path is not a regular file: $VENCORD_SETTINGS_PATH"
                VENCORD_SETTINGS_HAD_FILE=1
            fi
        fi
        return 0
    fi

    VENCORD_SETTINGS_HAD_FILE=0
    if [[ -e "$VENCORD_SETTINGS_PATH" ]]; then
        [[ ! -L "$VENCORD_SETTINGS_PATH" && -f "$VENCORD_SETTINGS_PATH" ]] ||
            die "Vencord settings path is not a regular file: $VENCORD_SETTINGS_PATH"
        VENCORD_SETTINGS_HAD_FILE=1
    fi

    mkdir -p -- "$BACKUP_ROOT"
    if (( VENCORD_SETTINGS_HAD_FILE )); then
        VENCORD_SETTINGS_ORIGINAL_HASH=$(sha256_file "$VENCORD_SETTINGS_PATH")
        rollback=$(mktemp "$MANAGED_ROOT/.settings-rollback.XXXXXX")
        TEMP_PATHS+=("$rollback")
        cp -p -- "$VENCORD_SETTINGS_PATH" "$rollback"
        cp -p -- "$VENCORD_SETTINGS_PATH" "$VENCORD_SETTINGS_BACKUP"
    else
        VENCORD_SETTINGS_ORIGINAL_HASH=""
        VENCORD_SETTINGS_ROLLBACK_PATH=""
        rm -f -- "$VENCORD_SETTINGS_BACKUP"
    fi
    VENCORD_SETTINGS_ROLLBACK_PATH="${rollback:-}"
    mkdir -p -- "$(dirname -- "$VENCORD_SETTINGS_PATH")"
    mode=600
    if (( VENCORD_SETTINGS_HAD_FILE )); then
        mode=$(stat -c '%a' "$VENCORD_SETTINGS_PATH")
    fi
    tmp=$(mktemp "$(dirname -- "$VENCORD_SETTINGS_PATH")/.settings.XXXXXX")
    node - "$VENCORD_SETTINGS_PATH" "$tmp" "$mode" <<'NODE'
const fs = require("fs");
const path = process.argv[2];
const tmp = process.argv[3];
const mode = Number.parseInt(process.argv[4], 8);
let data = {};
if (fs.existsSync(path)) {
    data = JSON.parse(fs.readFileSync(path, "utf8"));
    if (!data || typeof data !== "object" || Array.isArray(data)) throw new Error("settings root is not an object");
}
if (data.plugins !== undefined && (!data.plugins || typeof data.plugins !== "object" || Array.isArray(data.plugins))) throw new Error("plugins is not an object");
if (data.plugins?.VesktopVoiceOverlay !== undefined && (!data.plugins.VesktopVoiceOverlay || typeof data.plugins.VesktopVoiceOverlay !== "object" || Array.isArray(data.plugins.VesktopVoiceOverlay))) throw new Error("plugin settings are not an object");
data.plugins ??= {};
data.plugins.VesktopVoiceOverlay ??= {};
data.plugins.VesktopVoiceOverlay.enabled = true;
fs.writeFileSync(tmp, JSON.stringify(data, null, 4) + "\n", { mode });
fs.chmodSync(tmp, mode);
fs.renameSync(tmp, path);
NODE
    VENCORD_SETTINGS_CHANGED=1
    VENCORD_SETTINGS_MODIFIED_THIS_RUN=1
    VENCORD_SETTINGS_MANAGED_HASH=$(sha256_file "$VENCORD_SETTINGS_PATH")
    [[ "$(vencord_plugin_setting_state)" == enabled ]] || die 'failed to enable VesktopVoiceOverlay'
}

restore_managed_vencord_plugin() {
    local current_hash
    [[ "$VENCORD_SETTINGS_CHANGED" == 1 ]] || return 0
    if (( DRY_RUN )); then
        info "[dry-run] restore managed Vencord setting in $VENCORD_SETTINGS_PATH"
        return 0
    fi
    [[ ! -L "$VENCORD_SETTINGS_PATH" ]] || die "refusing to restore symlinked Vencord settings: $VENCORD_SETTINGS_PATH"
    [[ -f "$VENCORD_SETTINGS_PATH" ]] || { warn 'managed Vencord settings file is missing; leaving it untouched'; return 0; }
    current_hash=$(sha256_file "$VENCORD_SETTINGS_PATH")
    if [[ "$current_hash" != "$VENCORD_SETTINGS_MANAGED_HASH" ]]; then
        warn 'Vencord settings changed after installation; leaving them untouched.'
        return 0
    fi
    if [[ "$VENCORD_SETTINGS_HAD_FILE" == 1 ]]; then
        [[ -f "$VENCORD_SETTINGS_BACKUP" ]] || die 'managed Vencord settings backup is missing'
        cp -p -- "$VENCORD_SETTINGS_BACKUP" "$VENCORD_SETTINGS_PATH"
    else
        rm -f -- "$VENCORD_SETTINGS_PATH"
    fi
}

omarchy_voice_plugin_setting_state() {
    [[ -e "$OMARCHY_VOICE_SETTINGS_PATH" ]] || { printf 'missing\n'; return 0; }
    [[ ! -L "$OMARCHY_VOICE_SETTINGS_PATH" && -f "$OMARCHY_VOICE_SETTINGS_PATH" ]] || return 1
    node -e '
const fs = require("fs");
const data = JSON.parse(fs.readFileSync(process.argv[1], "utf8"));
if (!data || typeof data !== "object" || Array.isArray(data)) throw new Error("settings root is not an object");
if (data.plugins !== undefined && (!data.plugins || typeof data.plugins !== "object" || Array.isArray(data.plugins))) throw new Error("plugins is not an object");
const plugin = data.plugins?.VesktopVoiceControl;
if (plugin !== undefined && (!plugin || typeof plugin !== "object" || Array.isArray(plugin))) throw new Error("plugin settings are not an object");
if (plugin?.enabled !== undefined && typeof plugin.enabled !== "boolean") throw new Error("plugin enabled setting is not boolean");
process.stdout.write(plugin?.enabled === true ? "enabled\n" : plugin?.enabled === false ? "disabled\n" : "missing\n");
' "$OMARCHY_VOICE_SETTINGS_PATH"
}

load_omarchy_voice_settings_ownership() {
    if [[ -f "$STATE_FILE" ]]; then
        OMARCHY_VOICE_SETTINGS_CHANGED=$(state_get omarchy_voice_settings_changed 2>/dev/null || printf '0')
        OMARCHY_VOICE_SETTINGS_HAD_FILE=$(state_get omarchy_voice_settings_had_file 2>/dev/null || printf '0')
        OMARCHY_VOICE_SETTINGS_ORIGINAL_HASH=$(state_get omarchy_voice_settings_original_hash 2>/dev/null || true)
        OMARCHY_VOICE_SETTINGS_MANAGED_HASH=$(state_get omarchy_voice_settings_managed_hash 2>/dev/null || true)
    fi
}

set_omarchy_voice_plugin_setting() {
    local desired="$1" state current_hash rollback tmp mode
    [[ "$desired" == true || "$desired" == false ]] || die 'invalid VesktopVoiceControl setting'
    if (( DRY_RUN )); then
        info "[dry-run] set VesktopVoiceControl.enabled=$desired in $OMARCHY_VOICE_SETTINGS_PATH"
        return 0
    fi
    need_cmd node
    if ! state=$(omarchy_voice_plugin_setting_state); then
        die "Vesktop Vencord settings are malformed; refusing to overwrite: $OMARCHY_VOICE_SETTINGS_PATH"
    fi
    [[ "$state" == enabled && "$desired" == true || "$state" == disabled && "$desired" == false ]] && return 0

    OMARCHY_VOICE_SETTINGS_ROLLBACK_PATH=""
    if [[ -e "$OMARCHY_VOICE_SETTINGS_PATH" ]]; then
        [[ ! -L "$OMARCHY_VOICE_SETTINGS_PATH" && -f "$OMARCHY_VOICE_SETTINGS_PATH" ]] ||
            die "Vesktop Vencord settings path is not a regular file: $OMARCHY_VOICE_SETTINGS_PATH"
        [[ ! -L "$OMARCHY_VOICE_SETTINGS_BACKUP" ]] || die 'Vesktop settings backup path is a symlink'
        current_hash=$(sha256_file "$OMARCHY_VOICE_SETTINGS_PATH")
        if [[ "$OMARCHY_VOICE_SETTINGS_CHANGED" != 1 ||
            "$current_hash" != "$OMARCHY_VOICE_SETTINGS_MANAGED_HASH" ]]; then
            OMARCHY_VOICE_SETTINGS_HAD_FILE=1
            OMARCHY_VOICE_SETTINGS_ORIGINAL_HASH="$current_hash"
            mkdir -p -- "$BACKUP_ROOT"
            cp -p -- "$OMARCHY_VOICE_SETTINGS_PATH" "$OMARCHY_VOICE_SETTINGS_BACKUP"
        fi
        rollback=$(mktemp "$MANAGED_ROOT/.vesktop-settings-rollback.XXXXXX")
        TEMP_PATHS+=("$rollback")
        cp -p -- "$OMARCHY_VOICE_SETTINGS_PATH" "$rollback"
        OMARCHY_VOICE_SETTINGS_ROLLBACK_PATH="$rollback"
    else
        OMARCHY_VOICE_SETTINGS_HAD_FILE=0
        OMARCHY_VOICE_SETTINGS_ORIGINAL_HASH=""
        rm -f -- "$OMARCHY_VOICE_SETTINGS_BACKUP"
    fi

    mkdir -p -- "$(dirname -- "$OMARCHY_VOICE_SETTINGS_PATH")"
    mode=600
    if [[ -f "$OMARCHY_VOICE_SETTINGS_PATH" ]]; then
        mode=$(stat -c '%a' "$OMARCHY_VOICE_SETTINGS_PATH")
    fi
    tmp=$(mktemp "$(dirname -- "$OMARCHY_VOICE_SETTINGS_PATH")/.settings.XXXXXX")
    node - "$OMARCHY_VOICE_SETTINGS_PATH" "$tmp" "$mode" "$desired" <<'NODE'
const fs = require("fs");
const [path, tmp, modeText, desiredText] = process.argv.slice(2);
let data = {};
if (fs.existsSync(path)) {
    data = JSON.parse(fs.readFileSync(path, "utf8"));
    if (!data || typeof data !== "object" || Array.isArray(data)) throw new Error("settings root is not an object");
}
if (data.plugins !== undefined && (!data.plugins || typeof data.plugins !== "object" || Array.isArray(data.plugins))) throw new Error("plugins is not an object");
if (data.plugins?.VesktopVoiceControl !== undefined && (!data.plugins.VesktopVoiceControl || typeof data.plugins.VesktopVoiceControl !== "object" || Array.isArray(data.plugins.VesktopVoiceControl))) throw new Error("plugin settings are not an object");
data.plugins ??= {};
data.plugins.VesktopVoiceControl ??= {};
data.plugins.VesktopVoiceControl.enabled = desiredText === "true";
const mode = Number.parseInt(modeText, 8);
fs.writeFileSync(tmp, JSON.stringify(data, null, 4) + "\n", { mode });
fs.chmodSync(tmp, mode);
fs.renameSync(tmp, path);
NODE
    OMARCHY_VOICE_SETTINGS_CHANGED=1
    OMARCHY_VOICE_SETTINGS_MODIFIED_THIS_RUN=1
    OMARCHY_VOICE_SETTINGS_MANAGED_HASH=$(sha256_file "$OMARCHY_VOICE_SETTINGS_PATH")
    [[ "$(omarchy_voice_plugin_setting_state)" == "$([[ "$desired" == true ]] && printf enabled || printf disabled)" ]] ||
        die 'failed to update VesktopVoiceControl setting'
}

restore_omarchy_voice_plugin_setting() {
    local current_hash
    [[ "$OMARCHY_VOICE_SETTINGS_CHANGED" == 1 ]] || return 0
    if (( DRY_RUN )); then
        info "[dry-run] restore managed Vesktop voice setting in $OMARCHY_VOICE_SETTINGS_PATH"
        return 0
    fi
    [[ ! -L "$OMARCHY_VOICE_SETTINGS_PATH" ]] || die "refusing to restore symlinked Vesktop settings: $OMARCHY_VOICE_SETTINGS_PATH"
    [[ -f "$OMARCHY_VOICE_SETTINGS_PATH" ]] || { warn 'managed Vesktop settings file is missing; leaving it untouched'; return 0; }
    current_hash=$(sha256_file "$OMARCHY_VOICE_SETTINGS_PATH")
    if [[ "$current_hash" != "$OMARCHY_VOICE_SETTINGS_MANAGED_HASH" ]]; then
        warn 'Vesktop settings changed after installation; leaving them untouched.'
        return 0
    fi
    if [[ "$OMARCHY_VOICE_SETTINGS_HAD_FILE" == 1 ]]; then
        [[ -f "$OMARCHY_VOICE_SETTINGS_BACKUP" ]] || die 'managed Vesktop settings backup is missing'
        cp -p -- "$OMARCHY_VOICE_SETTINGS_BACKUP" "$OMARCHY_VOICE_SETTINGS_PATH"
    else
        rm -f -- "$OMARCHY_VOICE_SETTINGS_PATH"
    fi
}

read_vesktop_vencord_dir() {
    [[ -f "$VESKTOP_STATE_PATH" ]] || return 0
    need_cmd node
    node -e 'const fs=require("fs"); try { const d=JSON.parse(fs.readFileSync(process.argv[1],"utf8")); if (typeof d.vencordDir === "string") process.stdout.write(d.vencordDir); } catch {}' "$VESKTOP_STATE_PATH"
}

set_vesktop_vencord_dir() {
    local path="$1" dist="$2"
    need_cmd node
    mkdir -p -- "$(dirname -- "$path")"
    node - "$path" "$dist" <<'NODE'
const fs = require("fs");
const path = process.argv[2];
const dist = process.argv[3];
let data = {};
let mode = 0o600;
if (fs.existsSync(path)) {
    data = JSON.parse(fs.readFileSync(path, "utf8"));
    mode = fs.statSync(path).mode & 0o777;
}
if (!data || typeof data !== "object" || Array.isArray(data)) throw new Error("Vesktop state is not a JSON object");
data.vencordDir = dist;
const tmp = `${path}.discord-voice-overlay.${process.pid}.tmp`;
fs.writeFileSync(tmp, JSON.stringify(data, null, 4) + "\n", { mode: 0o600 });
fs.chmodSync(tmp, mode);
fs.renameSync(tmp, path);
NODE
}

remove_vesktop_vencord_dir() {
    local path="$1"
    [[ -f "$path" ]] || return 0
    need_cmd node
    node - "$path" <<'NODE'
const fs = require("fs");
const path = process.argv[2];
const data = JSON.parse(fs.readFileSync(path, "utf8"));
if (!data || typeof data !== "object" || Array.isArray(data)) throw new Error("Vesktop state is not a JSON object");
delete data.vencordDir;
const tmp = `${path}.discord-voice-overlay.${process.pid}.tmp`;
const mode = fs.statSync(path).mode & 0o777;
fs.writeFileSync(tmp, JSON.stringify(data, null, 4) + "\n", { mode: 0o600 });
fs.chmodSync(tmp, mode);
fs.renameSync(tmp, path);
NODE
}

restore_vesktop_vencord_dir() {
    local path="$1" backup="$2"
    [[ -f "$path" ]] || return 0
    need_cmd node
    node - "$path" "$backup" <<'NODE'
const fs = require("fs");
const path = process.argv[2];
const backup = process.argv[3];
const data = JSON.parse(fs.readFileSync(path, "utf8"));
const previous = fs.existsSync(backup) ? JSON.parse(fs.readFileSync(backup, "utf8")) : {};
if (!data || typeof data !== "object" || Array.isArray(data) || !previous || typeof previous !== "object" || Array.isArray(previous)) {
    throw new Error("Vesktop state is not a JSON object");
}
if (typeof previous.vencordDir === "string") data.vencordDir = previous.vencordDir;
else delete data.vencordDir;
const tmp = `${path}.discord-voice-overlay.${process.pid}.tmp`;
const mode = fs.statSync(path).mode & 0o777;
fs.writeFileSync(tmp, JSON.stringify(data, null, 4) + "\n", { mode: 0o600 });
fs.chmodSync(tmp, mode);
fs.renameSync(tmp, path);
NODE
}

backup_vesktop_state() {
    (( DRY_RUN )) && return 0
    if [[ -f "$VESKTOP_STATE_PATH" ]]; then
        VESKTOP_STATE_HAD_FILE=1
        mkdir -p -- "$BACKUP_ROOT"
        cp -p -- "$VESKTOP_STATE_PATH" "$BACKUP_ROOT/vesktop-state.json"
    else
        VESKTOP_STATE_HAD_FILE=0
    fi
}

preflight_vesktop() {
    local current
    [[ ! -L "$VESKTOP_STATE_PATH" ]] || die "Vesktop state path is a symlink; refusing to replace it: $VESKTOP_STATE_PATH"
    current=$(read_vesktop_vencord_dir || true)
    if [[ -n "$current" && "$current" != "$VENCORD_DIST" ]]; then
        confirm "Existing custom Vencord path detected at $current. Switch Vesktop to the managed build and keep a rollback copy?" ||
            die 'existing custom Vencord was not changed'
    fi
}

configure_vesktop() {
    local current rollback
    VESKTOP_STATE_HAD_FILE=0
    current=$(read_vesktop_vencord_dir || true)
    if [[ -n "$current" && "$current" != "$VENCORD_DIST" ]]; then
        backup_vesktop_state
    elif [[ -f "$VESKTOP_STATE_PATH" ]]; then
        VESKTOP_STATE_HAD_FILE=1
    fi
    if (( DRY_RUN )); then
        info "[dry-run] set $VESKTOP_STATE_PATH vencordDir=$VENCORD_DIST"
        return 0
    fi
    if [[ -f "$VESKTOP_STATE_PATH" ]]; then
        rollback=$(mktemp "$MANAGED_ROOT/.vesktop-state-rollback.XXXXXX")
        TEMP_PATHS+=("$rollback")
        cp -p -- "$VESKTOP_STATE_PATH" "$rollback"
        VESKTOP_STATE_ROLLBACK_PATH="$rollback"
    else
        VESKTOP_STATE_ROLLBACK_PATH=""
    fi
    set_vesktop_vencord_dir "$VESKTOP_STATE_PATH" "$VENCORD_DIST"
    VESKTOP_STATE_MODIFIED_THIS_RUN=1
    info 'Vesktop: managed Vencord path configured.'
}

preflight_discord() {
    local target
    target=$(latest_discord_target || true)
    [[ -n "$target" ]] || die "native Discord data was detected, but no app-* target exists under $CONFIG_HOME/discord"
    if [[ -f "$target/_app.asar" ]]; then
        if [[ "$(state_get client 2>/dev/null || true)" == discord &&
            "$(state_get discord_target 2>/dev/null || true)" == "$target" ]]; then
            return 0
        fi
        die "Discord target already has an existing Vencord injection; refusing to adopt it: $target"
    fi
    confirm "Discord Desktop application resources will be modified through Vencord's official injector at $target. Continue?" ||
        die 'Discord integration was not approved'
}

configure_discord() {
    local target location original
    target=$(latest_discord_target || true)
    [[ -n "$target" ]] || die 'Discord target disappeared before configuration'
    DISCORD_TARGET="$target"
    if [[ -f "$target/_app.asar" ]]; then
        [[ "$(state_get client 2>/dev/null || true)" == discord &&
            "$(state_get discord_target 2>/dev/null || true)" == "$target" ]] ||
            die "refusing to overwrite an existing Discord injection: $target"
        DISCORD_ORIGINAL_HASH="$(state_get discord_original_hash)"
        return 0
    fi
    original="$target/app.asar"
    location="${target%/resources}"
    DISCORD_ORIGINAL_HASH=$(sha256_file "$original")
    if (( DRY_RUN )); then
        info "[dry-run] run official Vencord injector for $target"
        return 0
    fi
    need_cmd node
    if ! (cd "$VENCORD_ROOT" && VENCORD_USER_DATA_DIR="$MANAGED_ROOT/vencord-data" VENCORD_DEV_INSTALL=1 DISCORD_USER_DATA_DIR="$CONFIG_HOME/discord" node scripts/runInstaller.mjs -- --install -location "$location"); then
        warn 'Vencord injection failed; attempting official uninject rollback'
        (cd "$VENCORD_ROOT" && VENCORD_USER_DATA_DIR="$MANAGED_ROOT/vencord-data" VENCORD_DEV_INSTALL=1 DISCORD_USER_DATA_DIR="$CONFIG_HOME/discord" node scripts/runInstaller.mjs -- --uninstall -location "$location") || true
        die 'Discord integration failed'
    fi
    [[ -f "$target/_app.asar" ]] || die 'injector completed without an original app.asar backup'
    [[ -f "$target/app.asar" ]] || die 'injector completed without app.asar'
    [[ "$(sha256_file "$target/_app.asar")" == "$DISCORD_ORIGINAL_HASH" ]] ||
        die 'injector backup does not match the original app.asar'
    DISCORD_INJECTION_THIS_RUN=1
    info 'Discord Desktop: official Vencord injection completed.'
}

systemd_exec_path() {
    local value="$1"
    require_absolute "$value"
    [[ "$value" != *$'\n'* && "$value" != *$'\r'* ]] ||
        die 'overlay path cannot contain newlines'
    value=${value//\\/\\\\}
    value=${value//"/\\"}
    value=${value//\$/\\\$}
    value=${value//%/%%}
    printf '"%s"\n' "$value"
}

service_content() {
    local escaped
    escaped=$(systemd_exec_path "$OVERLAY_EXECUTABLE")
    printf '[Unit]\nDescription=%s (Wayland layer-shell voice widget)\nPartOf=graphical-session.target\nAfter=graphical-session.target\n\n[Service]\nExecStart=%s\nEnvironment=RUST_BACKTRACE=1\nRestart=always\nRestartSec=2\n\n[Install]\nWantedBy=graphical-session.target\n' "$PRODUCT_NAME" "$escaped"
}

ensure_service() {
    local tmp
    if (( ! DRY_RUN )); then
        mkdir -p -- "$(dirname -- "$SERVICE_PATH")"
    fi
    if [[ -e "$SERVICE_PATH" ]]; then
        [[ ! -L "$SERVICE_PATH" ]] || die "existing service path is a symlink: $SERVICE_PATH"
        [[ -f "$SERVICE_PATH" ]] || die "existing service path is not a regular file: $SERVICE_PATH"
        cmp -s <(service_content) "$SERVICE_PATH" ||
            die "existing user service differs; refusing to overwrite: $SERVICE_PATH"
    elif (( ! DRY_RUN )); then
        tmp=$(mktemp "$(dirname -- "$SERVICE_PATH")/.vesktop-voice-overlay.XXXXXX")
        service_content > "$tmp"
        chmod 644 "$tmp"
        mv -f -- "$tmp" "$SERVICE_PATH"
        SERVICE_CREATED_THIS_RUN=1
    else
        info "[dry-run] install user service $SERVICE_PATH"
    fi
    if (( ! DRY_RUN )); then
        need_cmd systemctl
        if ! systemctl --user daemon-reload ||
            ! systemctl --user enable --now vesktop-voice-overlay.service; then
            die 'systemd user service could not be enabled or started'
        fi
        if (( OVERLAY_CHANGED )); then
            systemctl --user restart vesktop-voice-overlay.service ||
                die 'updated overlay could not be restarted'
        fi
        info 'Service: enabled and started.'
    fi
}

deactivate_previous_client() {
    local old target location original current
    old=$(state_get client 2>/dev/null || true)
    [[ -n "$old" && "$old" != "$SELECTED_CLIENT" ]] || return 0
    PREVIOUS_CLIENT="$old"
    info "Switching ownership from $(client_label "$old") to $(client_label "$SELECTED_CLIENT")."
    case "$old" in
        vesktop)
            current=$(read_vesktop_vencord_dir || true)
            [[ "$current" == "$VENCORD_DIST" ]] || die 'previous Vesktop integration is no longer attributable; refusing to remove it'
            if (( ! DRY_RUN )); then
                if [[ -f "$BACKUP_ROOT/vesktop-state.json" ]]; then
                    restore_vesktop_vencord_dir "$VESKTOP_STATE_PATH" "$BACKUP_ROOT/vesktop-state.json"
                else
                    remove_vesktop_vencord_dir "$VESKTOP_STATE_PATH"
                fi
            fi
            PREVIOUS_CLIENT_DEACTIVATED_THIS_RUN=1
            ;;
        discord)
            target=$(state_get discord_target 2>/dev/null || true)
            original=$(state_get discord_original_hash 2>/dev/null || true)
            location="${target%/resources}"
            discord_target_is_safe "$target" || die 'previous Discord target path is unsafe; refusing to guess'
            [[ -n "$target" && -f "$target/_app.asar" ]] || die 'previous Discord target is not still injected; refusing to guess'
            [[ "$(sha256_file "$target/_app.asar")" == "$original" ]] || die 'previous Discord backup changed; refusing to uninject'
            if (( ! DRY_RUN )); then
                need_cmd node
                (cd "$VENCORD_ROOT" && VENCORD_USER_DATA_DIR="$MANAGED_ROOT/vencord-data" VENCORD_DEV_INSTALL=1 DISCORD_USER_DATA_DIR="$CONFIG_HOME/discord" node scripts/runInstaller.mjs -- --uninstall -location "$location")
            fi
            PREVIOUS_DISCORD_TARGET="$target"
            PREVIOUS_CLIENT_DEACTIVATED_THIS_RUN=1
            ;;
        *) die "unknown previous client in installer state: $old" ;;
    esac
}

status_service() {
    if [[ ! -f "$SERVICE_PATH" ]]; then
        info 'Service: not installed by this manager.'
        return 0
    fi
    info "Service file: $SERVICE_PATH"
    if command -v systemctl >/dev/null 2>&1; then
        info "Service enabled: $(systemctl --user is-enabled vesktop-voice-overlay.service 2>/dev/null || printf 'no')"
        info "Service active: $(systemctl --user is-active vesktop-voice-overlay.service 2>/dev/null || printf 'no')"
    fi
}

status_cmd() {
    detect_native_clients
    info "$PRODUCT_NAME status"
    info 'Detected clients:'
    print_clients
    if [[ -f "$STATE_FILE" ]]; then
        if state_is_valid; then
            info "Selected client: $(client_label "$(state_get client)")"
            info "Overlay: $(state_get overlay_path) ($(state_get overlay_version))"
            info "Managed Vencord: $(state_get vencord_dist)"
            info "Vencord revision: $(state_get vencord_revision)"
            info "Integration: $(state_get integration_method)"
            if [[ "$(state_get omarchy_voice_controls 2>/dev/null || printf '0')" == 1 ]]; then
                info 'Omarchy Discord voice controls: enabled for Vesktop'
                if command -v systemctl >/dev/null 2>&1 &&
                    systemctl --user is-enabled discord-voice-overlay-omarchy-update.timer >/dev/null 2>&1; then
                    info 'Omarchy Discord plugin updates: daily auto-update enabled'
                else
                    info 'Omarchy Discord plugin updates: timer disabled or unavailable'
                fi
            else
                info 'Omarchy Discord voice controls: disabled'
            fi
        else
            info "Installer state: CORRUPT (preserved): $STATE_FILE"
        fi
    else
        info 'Selected client: none'
    fi
    info "Config: $CONFIG_HOME/vesktop-voice-overlay/config.toml (preserved by manager)"
    status_service
}

doctor_cmd() {
    local command
    info "$PRODUCT_NAME doctor"
    if [[ "$(uname -s)" == Linux ]]; then
        info 'OS: Linux'
    else
        warn 'OS is not Linux'
    fi
    for command in git pnpm node curl sha256sum realpath systemctl; do
        if command -v "$command" >/dev/null 2>&1; then info "  $command: $(command -v "$command")"; else warn "  missing command: $command"; fi
    done
    if [[ "${XDG_SESSION_TYPE:-}" == wayland ]]; then info 'Session: Wayland'; else warn 'Session is not reported as Wayland'; fi
    detect_native_clients
    info 'Detected clients:'
    print_clients
    if [[ "$CLIENT_DISCORD_FLATPAK" -eq 1 || "$CLIENT_VESKTOP_FLATPAK" -eq 1 ]]; then
        warn 'Flatpak clients are detected but unsupported by this candidate'
    fi
}

install_cmd() {
    require_user
    ensure_source_root
    detect_native_clients
    select_client
    resolve_omarchy_voice_controls
    ensure_state_usable
    load_vencord_settings_ownership
    load_omarchy_voice_settings_ownership
    if [[ "$SELECTED_CLIENT" == vesktop ]]; then preflight_vesktop; else preflight_discord; fi
    select_vencord_settings_path "$SELECTED_CLIENT"
    ensure_overlay
    if [[ "$OMARCHY_VOICE_CONTROLS_ENABLED" == 1 ]]; then ensure_omarchy_voice_assets; fi
    ensure_managed_vencord
    enable_managed_vencord_plugin
    if [[ "$OMARCHY_VOICE_CONTROLS_ENABLED" == 1 ]]; then
        set_omarchy_voice_plugin_setting true
        ensure_omarchy_update_units
    elif [[ "$REQUESTED_OMARCHY_VOICE_CONTROLS" == 0 ]]; then
        set_omarchy_voice_plugin_setting false
        snapshot_omarchy_voice_assets
        snapshot_omarchy_update_units
        remove_omarchy_voice_assets ||
            die 'bridge disable stopped because the Omarchy panel adaptation is not manager-owned'
    fi
    ensure_service
    if [[ "$SELECTED_CLIENT" == vesktop ]]; then configure_vesktop; else configure_discord; fi
    deactivate_previous_client
    write_state
    INSTALL_COMPLETED=1
    info "Ready: $(client_label "$SELECTED_CLIENT") is configured for $PRODUCT_NAME."
}

update_cmd() {
    ensure_state_usable
    if [[ -f "$STATE_FILE" ]]; then
        SELECTED_CLIENT=$(state_get client) || die 'installer state has no selected client'
        [[ "$SELECTED_CLIENT" == vesktop || "$SELECTED_CLIENT" == discord ]] || die 'installer state has invalid client'
        REQUESTED_CLIENT="$SELECTED_CLIENT"
    fi
    install_cmd
}

repair_cmd() {
    ensure_state_usable
    [[ -f "$STATE_FILE" ]] || die 'no installer state exists; run install first'
    SELECTED_CLIENT=$(state_get client) || die 'installer state has no selected client'
    REQUESTED_CLIENT="$SELECTED_CLIENT"
    install_cmd
}

remove_service() {
    [[ -e "$SERVICE_PATH" ]] || return 0
    [[ ! -L "$SERVICE_PATH" ]] || die "refusing to remove symlink service path: $SERVICE_PATH"
    [[ -f "$SERVICE_PATH" ]] || die "refusing to remove non-file service path: $SERVICE_PATH"
    cmp -s <(service_content) "$SERVICE_PATH" || {
        warn "leaving foreign or modified service untouched: $SERVICE_PATH"
        return 1
    }
    if (( ! DRY_RUN )); then
        systemctl --user disable --now vesktop-voice-overlay.service 2>/dev/null ||
            die "could not stop managed service; preserving $SERVICE_PATH"
        systemctl --user daemon-reload ||
            die "could not reload user units; preserving $SERVICE_PATH"
        rm -f -- "$SERVICE_PATH"
    else
        info "[dry-run] remove managed user service $SERVICE_PATH"
    fi
}

uninstall_cmd() {
    local client target location original current
    require_user
    ensure_state_usable
    [[ -f "$STATE_FILE" ]] || { info 'No installer state found; nothing owned to uninstall.'; return 0; }
    state_is_valid || die 'installer state is corrupt; refusing uninstall'
    client=$(state_get client)
    VENCORD_SETTINGS_PATH=$(state_get vencord_settings_path)
    load_vencord_settings_ownership
    load_omarchy_voice_settings_ownership
    OVERLAY_EXECUTABLE=$(state_get overlay_path)
    [[ "$OVERLAY_EXECUTABLE" == "$MANAGED_ROOT/"* || "$OVERLAY_EXECUTABLE" == /usr/bin/vesktop-voice-overlay || "$OVERLAY_EXECUTABLE" == "$HOME/.local/bin/vesktop-voice-overlay" ]] ||
        die 'state overlay path is outside approved ownership locations'
    if [[ "$(state_get omarchy_voice_controls 2>/dev/null || printf '0')" == 1 &&
        -f "$OMARCHY_INTEGRATION_ROOT/panel-adaptation.patch" ]]; then
        die 'uninstall requires manual removal of the unowned Omarchy panel adaptation first'
    fi
    remove_service || die 'uninstall stopped because the service was not manager-owned'
    if [[ "$client" == vesktop ]]; then
        current=$(read_vesktop_vencord_dir || true)
        if [[ "$current" == "$VENCORD_DIST" ]]; then
            if (( ! DRY_RUN )); then
                if [[ -f "$BACKUP_ROOT/vesktop-state.json" ]]; then
                    restore_vesktop_vencord_dir "$VESKTOP_STATE_PATH" "$BACKUP_ROOT/vesktop-state.json"
                else
                    remove_vesktop_vencord_dir "$VESKTOP_STATE_PATH"
                fi
            fi
        elif [[ -n "$current" ]]; then
            warn 'Vesktop state changed after installation; preserving it and leaving integration for manual review.'
        fi
    elif [[ "$client" == discord ]]; then
        target=$(state_get discord_target 2>/dev/null || true)
        original=$(state_get discord_original_hash 2>/dev/null || true)
        location="${target%/resources}"
        discord_target_is_safe "$target" || die 'stored Discord target path is unsafe; refusing uninject'
        if [[ -n "$target" && -f "$target/_app.asar" ]]; then
            [[ "$(sha256_file "$target/_app.asar")" == "$original" ]] ||
                die 'Discord original backup changed; refusing uninject'
            if (( ! DRY_RUN )); then
                need_cmd pnpm
                need_cmd node
                (cd "$VENCORD_ROOT" && VENCORD_USER_DATA_DIR="$MANAGED_ROOT/vencord-data" VENCORD_DEV_INSTALL=1 DISCORD_USER_DATA_DIR="$CONFIG_HOME/discord" node scripts/runInstaller.mjs -- --uninstall -location "$location")
            fi
        else
            warn 'Discord injection is no longer present; leaving application resources untouched.'
        fi
    else
        die "unknown client in installer state: $client"
    fi
    if [[ "$(state_get omarchy_voice_controls 2>/dev/null || printf '0')" == 1 ]]; then
        remove_omarchy_voice_assets ||
            die 'uninstall stopped because the Omarchy voice bridge could not be removed safely'
    fi
    restore_omarchy_voice_plugin_setting
    restore_managed_vencord_plugin
    remove_omarchy_update_units || die 'uninstall stopped because the Omarchy update units could not be removed safely'
    remove_owned_tree "$MANAGED_ROOT"
    if (( ! DRY_RUN )); then
        rm -f -- "$STATE_FILE"
        rmdir -- "$STATE_DIR" 2>/dev/null || true
    fi
    INSTALL_COMPLETED=1
    info 'Uninstall complete. The overlay config file was preserved.'
}

parse_args() {
    local command='install'
    while (($#)); do
        case "$1" in
            install|update|repair|status|doctor|uninstall) command="$1" ;;
            --client)
                (($# >= 2)) || die '--client requires vesktop or discord'
                REQUESTED_CLIENT="$2"
                [[ "$REQUESTED_CLIENT" == vesktop || "$REQUESTED_CLIENT" == discord ]] || die 'client must be vesktop or discord'
                shift
                ;;
            --omarchy-voice-controls) REQUESTED_OMARCHY_VOICE_CONTROLS=1 ;;
            --no-omarchy-voice-controls) REQUESTED_OMARCHY_VOICE_CONTROLS=0 ;;
            --yes) ASSUME_YES=1 ;;
            --dry-run) DRY_RUN=1 ;;
            --version) version; exit 0 ;;
            --help|-h) usage; exit 0 ;;
            --) shift; (($# == 0)) || die 'unexpected arguments'; break ;;
            -*) die "unknown option: $1" ;;
            *) die "unknown command or argument: $1" ;;
        esac
        shift
    done
    case "$command" in
        install) install_cmd ;;
        update) update_cmd ;;
        repair) repair_cmd ;;
        status) status_cmd ;;
        doctor) doctor_cmd ;;
        uninstall) uninstall_cmd ;;
    esac
}

if [[ "${BASH_SOURCE[0]:-}" == "$0" || -z "${BASH_SOURCE[0]:-}" ]]; then
    parse_args "$@"
fi
