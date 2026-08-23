#!/bin/bash
# launch-kiosk.sh
#
# Launched by the escea user's desktop autostart. Deliberately does NOT
# call the backend itself - it only reads the URL cache file that
# escea-checkin.service maintains (refreshed shortly after boot and again
# every night at 3am). escea-checkin.sh only ever writes a URL into that
# file after confirming it actually loads, so this is always the last
# known *working* URL, never just "whatever the backend most recently
# said" - a retailer's site being briefly down, or a bad URL somewhere in
# the backend's data, can't break what's currently on screen. This also
# keeps Chromium launching immediately at boot without blocking on a
# network call.

URL_CACHE_FILE="/etc/escea-kiosk/current-url"
# Only used in the extremely rare case where the cache file doesn't exist
# at all yet (e.g. very first boot, before escea-checkin has ever run
# successfully) - deliberately a generic Escea page rather than the
# backend's own /register, since if we're falling back to this hardcoded
# default there's a decent chance the backend itself isn't reachable
# either.
DEFAULT_URL="https://kiosk.escea.com"

# Give the desktop session a moment to settle. Deliberately short - this is
# NOT what handles "network isn't up yet" (that's escea-checkin.sh's job,
# via its own relaunch_kiosk() once real connectivity/a real URL is
# confirmed); this is purely a small buffer for the Wayland/labwc session
# itself to finish coming up before Chromium tries to draw into it.
# Confirmed live on real hardware that 2s is plenty for that; the original
# 10s just added a needless delay to every single boot.
sleep 2

URL="$DEFAULT_URL"
if [ -f "$URL_CACHE_FILE" ]; then
  CACHED="$(cat "$URL_CACHE_FILE" 2>/dev/null || true)"
  if [ -n "$CACHED" ]; then
    URL="$CACHED"
  fi
fi

echo "Launching kiosk: $URL"

# Package name has varied across Raspberry Pi OS releases
# (chromium-browser on older Buster/Bullseye-based images, chromium on
# newer Bookworm/Trixie-based ones) - detect rather than hardcode.
CHROMIUM_BIN=""
for candidate in chromium-browser chromium; do
  if command -v "$candidate" >/dev/null 2>&1; then
    CHROMIUM_BIN="$candidate"
    break
  fi
done

if [ -z "$CHROMIUM_BIN" ]; then
  echo "ERROR: no chromium binary found (checked chromium-browser, chromium)" >&2
  exit 1
fi

# Clear stale single-instance lock files before launching. Chromium writes
# these into its profile dir to stop two instances corrupting the same
# profile, and only removes them on a clean exit - but kiosk units get
# power-cycled ungracefully all the time (a dealer unplugging it, a forced
# reboot during setup), which leaves them behind. Without this, Chromium
# refuses to start at all on the next boot, assuming another instance
# (often reported as running on some earlier hostname, from before this
# unit was personalized) still has the profile open, even though nothing
# is actually running. Safe to always clear these before launch, since
# this script only ever runs one Chromium instance at a time anyway.
CHROMIUM_PROFILE_DIR="$HOME/.config/chromium"
rm -f "$CHROMIUM_PROFILE_DIR/SingletonLock" \
      "$CHROMIUM_PROFILE_DIR/SingletonCookie" \
      "$CHROMIUM_PROFILE_DIR/SingletonSocket" 2>/dev/null || true

exec "$CHROMIUM_BIN" --kiosk \
  --noerrdialogs \
  --disable-infobars \
  --no-first-run \
  --touch-events=enabled \
  --disable-restore-session-state \
  --overscroll-history-navigation=0 \
  "$URL"
