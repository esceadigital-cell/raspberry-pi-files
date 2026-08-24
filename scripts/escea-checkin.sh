#!/bin/bash
# escea-checkin.sh
#
# Sends this unit's hardware serial number to Escea's backend and asks
# "what URL should I show?". Runs shortly after every boot, and again
# every night at 3am on a fixed schedule (see escea-checkin.timer) -
# independent of the nightly reboot, so a dealer/URL reassignment on the
# backend reaches the unit without anyone touching it.
#
# REAL BACKEND CONTRACT (escea-kiosk-backend, app.js - deployed test
# instance at https://kiosk-backend-7fc0.onrender.com):
#   GET ${BACKEND_BASE_URL}/api/config/<serial>
#   Always returns HTTP 200 with { "url": "..." } - there is no error case
#   for an unregistered serial. If the serial isn't in devices.json yet (or
#   its status isn't "active"), the backend deliberately hands back
#   ${BASE_URL}/register?serial=<serial> instead - a touch-friendly
#   "pick a retailer" page. That's intentional: showing that page IS the
#   correct behaviour for a not-yet-registered unit, so this script always
#   adopts whatever url comes back rather than trying to distinguish
#   "real" vs "registration" URLs itself. This endpoint itself stays
#   unauthenticated (it's what every unit calls constantly) - only
#   /register and /api/devices are now behind the backend's admin login,
#   which doesn't affect this script at all.
#
# Only falls back to the cached URL when the request itself fails
# (network down, backend unreachable, timeout) - a reachable backend's
# answer is always trusted, since it always returns a valid url field.
#
# Exit code matters here: a genuine request failure (curl couldn't reach
# the backend at all) exits 1 so systemd's Restart=on-failure on
# escea-checkin.service retries a few times a short interval apart - this
# is what actually handles "network-online.target fired but real
# connectivity/DNS wasn't quite ready yet" without needing a guessed boot
# delay. A reachable-but-odd response (valid HTTP, unexpected body) exits
# 0 - retrying immediately wouldn't fix a data-shape problem on the
# backend, so it just waits for the next scheduled run instead.
#
# TWO LAYERS OF FALLBACK TO THE LAST KNOWN *WORKING* URL:
#   1. Backend unreachable at all -> handled above, cache untouched.
#   2. Backend IS reachable and returns a url, but that url itself doesn't
#      actually load (retailer's site down, a typo in retailers.json,
#      expired cert, etc.) - this is the one worth guarding against
#      separately, since a bad-but-syntactically-valid url would otherwise
#      get written straight into the cache and break the kiosk. Before
#      ever overwriting the cache with a *new* url, this script verifies
#      it's actually reachable first. If it's not, the cache is left
#      exactly as-is - the kiosk keeps showing whatever it last confirmed
#      worked, and this gets logged so it shows up in `journalctl -u
#      escea-checkin.service` for anyone checking locally/over SSH.

set -uo pipefail

LOG_TAG="escea-checkin"
BACKEND_BASE_URL="${ESCEA_BACKEND_BASE_URL:-https://kiosk-backend-7fc0.onrender.com}"
CACHE_DIR="/etc/escea-kiosk"
URL_CACHE_FILE="${CACHE_DIR}/current-url"
DEFAULT_URL="${BACKEND_BASE_URL}/register"
MARKER_FILE="/etc/escea-serial-marker"
TIMEOUT_SECONDS=10

log() {
  logger -t "$LOG_TAG" "$1"
  echo "[$LOG_TAG] $1"
}

# Relaunches the kiosk browser into the already-running desktop session.
# Needed because launch-kiosk.sh only ever reads the URL cache once, right
# at boot - if there was no network yet at that exact moment (a fresh unit
# with no known WiFi, waiting on WiFi Connect), Chromium shows its own
# "no connection" error page and just sits there forever; nothing would
# otherwise tell it to try again once this script later confirms real
# connectivity. Also doubles as picking up a live backend URL reassignment
# immediately instead of waiting for the next reboot/nightly cycle.
# Confirmed working on real hardware run manually as root via SSH before
# wiring it in here.
relaunch_kiosk() {
  local escea_uid
  escea_uid="$(id -u escea 2>/dev/null || true)"
  if [ -z "$escea_uid" ]; then
    log "WARNING: could not determine escea UID, skipping kiosk relaunch"
    return
  fi
  pkill -u escea chromium 2>/dev/null || true
  # Confirmed on real hardware: this Raspberry Pi OS Chromium build
  # actually auto-selects the X11/XWayland Ozone platform, not native
  # Wayland, even though labwc (the compositor) is Wayland-based - it needs
  # $DISPLAY, not $WAYLAND_DISPLAY. When Chromium launches normally at boot
  # via labwc's own autostart -> lxsession-xdg-autostart -> kiosk.desktop,
  # it inherits DISPLAY from that session automatically. This relaunch is
  # triggered from a root-owned systemd service instead, which has no such
  # session to inherit from, so DISPLAY has to be set explicitly - without
  # it, Chromium was failing INSTANTLY every single time this ran
  # ("Missing X server or $DISPLAY" / "The platform failed to initialize.
  # Exiting."), completely silently, because its output used to be thrown
  # away below. :0 is the standard single-display value for this kind of
  # single-seat kiosk setup (confirmed correct on real hardware).
  #
  # -n: never prompt for a password - this runs unattended as root via
  # systemd, so a hung password prompt would just block forever instead of
  # failing fast (root doesn't need one here, but this guards against ever
  # silently hanging if that assumption changes).
  #
  # Output now goes to a real log file instead of /dev/null - the DISPLAY
  # bug above went unnoticed specifically because relaunch failures were
  # invisible; capturing this means `cat /var/log/escea-kiosk-relaunch.log`
  # will show the real error immediately next time something's wrong,
  # instead of just a silent "triggered" log line that may not mean it
  # actually worked.
  # shellcheck disable=SC2024 # intentional: this script runs as root, so
  # the redirect below is opened by root (this line) BEFORE sudo drops
  # privileges for the command itself - the escea-owned child process just
  # inherits that already-open fd. That's exactly what we want (a single
  # root-owned log file), not the "sudo doesn't affect redirects" mistake
  # this warning is normally about.
  sudo -n -u escea \
    XDG_RUNTIME_DIR="/run/user/${escea_uid}" \
    WAYLAND_DISPLAY="wayland-0" \
    DISPLAY=":0" \
    bash /home/escea/launch-kiosk.sh >>/var/log/escea-kiosk-relaunch.log 2>&1 &
  log "Kiosk relaunch triggered for new URL"
}

mkdir -p "$CACHE_DIR"

# Prefer the serial recorded by escea-personalize.sh (already normalised);
# fall back to reading it directly if the marker isn't there yet for some
# reason (e.g. this ran before personalize on a very first boot race).
if [ -f "$MARKER_FILE" ]; then
  SERIAL="$(cat "$MARKER_FILE" 2>/dev/null || true)"
fi
if [ -z "${SERIAL:-}" ]; then
  if [ -r /sys/firmware/devicetree/base/serial-number ]; then
    SERIAL=$(tr -d '\0' < /sys/firmware/devicetree/base/serial-number | tr '[:upper:]' '[:lower:]')
  elif [ -r /proc/cpuinfo ]; then
    SERIAL=$(awk '/^Serial/ {print $3}' /proc/cpuinfo | tr '[:upper:]' '[:lower:]')
  fi
fi

if [ -z "${SERIAL:-}" ]; then
  log "ERROR: could not determine serial number, skipping check-in"
  exit 1
fi

RESPONSE=$(curl -sf --max-time "$TIMEOUT_SECONDS" \
  -H 'Accept: application/json' \
  "${BACKEND_BASE_URL}/api/config/${SERIAL}" 2>/dev/null)
CURL_STATUS=$?

if [ $CURL_STATUS -ne 0 ] || [ -z "$RESPONSE" ]; then
  log "Check-in request failed (curl exit $CURL_STATUS) - keeping cached URL, will retry"
  exit 1
fi

# Parse with jq if available, otherwise a minimal grep/sed fallback so this
# doesn't hard-depend on jq being installed in the image.
NEW_URL=""
if command -v jq >/dev/null 2>&1; then
  NEW_URL=$(echo "$RESPONSE" | jq -r '.url // empty' 2>/dev/null)
else
  NEW_URL=$(echo "$RESPONSE" | sed -n 's/.*"url"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p')
fi

if [ -z "$NEW_URL" ] || [ "$NEW_URL" = "null" ]; then
  # Shouldn't normally happen against this backend (it always returns a
  # url field, even for unregistered serials) - treat as "nothing new"
  # rather than blanking the kiosk if the response shape is ever off.
  log "Backend responded but no url present - keeping cached URL"
  exit 0
fi

CURRENT_CACHED=""
if [ -f "$URL_CACHE_FILE" ]; then
  CURRENT_CACHED="$(cat "$URL_CACHE_FILE" 2>/dev/null || true)"
fi

if [ "$NEW_URL" = "$CURRENT_CACHED" ]; then
  log "Check-in ok, URL unchanged ($NEW_URL)"
  exit 0
fi

# URL is changing - verify it actually loads before trusting it. A plain
# GET (not HEAD - some servers reject HEAD) with redirects followed and a
# short timeout; this only checks HTTP-level reachability, not full page
# rendering, but that's a cheap and reasonable proxy.
if curl -sfL --max-time "$TIMEOUT_SECONDS" -o /dev/null "$NEW_URL"; then
  echo "$NEW_URL" > "$URL_CACHE_FILE"
  log "URL updated and verified reachable: '${CURRENT_CACHED:-<none>}' -> '$NEW_URL'"
  relaunch_kiosk
else
  log "WARNING: backend assigned '$NEW_URL' but it did not load - keeping last known-working URL '${CURRENT_CACHED:-<none>}'"
fi

# Seed a default on very first check-in ever (no last-known-good exists
# yet), so the launch script always has *something* to read. Points at the
# backend's own /register (no serial - it'll redirect/param as needed)
# rather than a made-up placeholder, since that's the correct "not
# registered yet" state for this specific backend. Only used when there's
# truly nothing cached yet - a failed reachability check above never hits
# this, since CURRENT_CACHED/the file are left untouched either way.
if [ ! -f "$URL_CACHE_FILE" ]; then
  echo "$DEFAULT_URL" > "$URL_CACHE_FILE"
fi

exit 0
