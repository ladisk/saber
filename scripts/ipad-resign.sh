#!/usr/bin/env bash
# Re-sign the latest Saber fork IPA and install it on the iPad over USB.
# Usage: ipad-resign.sh [--force]
set -euo pipefail

UDID="00008103-001A04200A87001E"
APP_ID="com.adilhanney.saber.F3CX636K2V"
PLUMESIGN="$HOME/.local/opt/plumesign/plumesign-linux-x86_64"
REPO="ladisk/saber"
THRESHOLD_DAYS=4
REMIND_AFTER_DAYS=6
APPLE_ID="zaletelj.klemen@gmail.com"
INSTALL_TRIES=5
INSTALL_PAUSE=20

export PATH="$HOME/.local/bin:$HOME/.local/share/mise/shims:$PATH"
STATE_DIR="$HOME/.local/state/saber-ipad"
WORK_DIR="$HOME/.cache/saber-ipad"
FORCE=0
[[ "${1:-}" == "--force" ]] && FORCE=1

mkdir -p "$STATE_DIR" "$WORK_DIR"
exec 9>"$STATE_DIR/lock"
flock -n 9 || { echo "another run is active"; exit 0; }

log() { echo "$(date '+%F %T') $*"; }

fail() { # step, hint
    log "FAILED: $1: $2"
    notify-send -u critical "Saber iPad" "Failed at step: $1. $2" || true
    exit 1
}

now=$(date +%s)
last_ts=0
last_tag=""
[[ -f "$STATE_DIR/last_install" ]] && read -r last_ts last_tag < "$STATE_DIR/last_install" || true
age_days=$(( (now - last_ts) / 86400 ))

if ! idevice_id -l 2>/dev/null | grep -q "$UDID"; then
    if (( age_days >= REMIND_AFTER_DAYS )); then
        today=$(date +%F)
        if [[ "$(cat "$STATE_DIR/last_reminder" 2>/dev/null || true)" != "$today" ]]; then
            notify-send -u critical "Saber iPad" "Plug in the iPad, Saber expires in <1 day"
            echo "$today" > "$STATE_DIR/last_reminder"
            log "iPad not connected, reminder sent"
        fi
    fi
    exit 0
fi

if ! tag=$(gh api "repos/$REPO/releases/latest" --jq .tag_name); then
    if (( FORCE == 0 )) && (( age_days < THRESHOLD_DAYS )); then
        log "release lookup failed, not due yet"
        exit 0
    fi
    fail "release lookup" "Check network and gh login."
fi

if (( FORCE == 0 )) && (( age_days < THRESHOLD_DAYS )) && [[ "$tag" == "$last_tag" ]]; then
    log "not due (installed $last_tag, ${age_days} d ago)"
    exit 0
fi

log "installing $tag"
rm -f "$WORK_DIR"/*.ipa
gh release download "$tag" -R "$REPO" -p '*.ipa' -D "$WORK_DIR" --clobber \
    || fail "download" "Check network and gh login."
shopt -s nullglob
ipas=("$WORK_DIR"/*.ipa)
(( ${#ipas[@]} == 1 )) || fail "download" "Expected one IPA in $WORK_DIR."
unsigned="${ipas[0]}"
signed="$WORK_DIR/Saber_signed.ipa"
rm -f "$signed"

RUST_LOG=info "$PLUMESIGN" sign --apple-id -p "$unsigned" \
    --custom-identifier "$APP_ID" -o "$signed" \
    || fail "sign" "Session may have expired: run $PLUMESIGN account login -u $APPLE_ID"
[[ -s "$signed" ]] || fail "sign" "No signed IPA produced. Run $PLUMESIGN account login -u $APPLE_ID"

ok=0
for ((i = 1; i <= INSTALL_TRIES; i++)); do
    if pymobiledevice3 apps install "$signed"; then ok=1; break; fi
    log "install attempt $i/$INSTALL_TRIES failed"
    sleep "$INSTALL_PAUSE"
done
(( ok )) || fail "install" "Unlock the iPad and retry."

apps=$(pymobiledevice3 apps list -t User 2>/dev/null) || apps=""
grep -q "\"$APP_ID\"" <<< "$apps" \
    || fail "verify" "App $APP_ID not listed on the iPad."

rm -f "$unsigned"
echo "$now $tag" > "$STATE_DIR/last_install"
log "done: $tag"
notify-send "Saber iPad" "Re-signed and installed $tag" || true
