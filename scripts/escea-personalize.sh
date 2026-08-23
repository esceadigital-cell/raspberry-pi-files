#!/bin/bash
# escea-personalize.sh
#
# Runs on every boot via escea-personalize.service, ordered before the kiosk
# session starts. It is idempotent:
# the actual personalization work only happens once per *physical* unit,
# gated on a marker file that records which hardware serial it was last
# run for. This makes it safe to run on every boot forever, and safe even
# if a card is ever re-cloned after having already booted once (belt and
# suspenders on top of the "always clone an unbooted master" policy).
#
# What it does on a genuine first boot for a given serial:
#   1. Reads the Pi's hardware serial number (stable per-board, independent
#      of the SD card).
#   2. Sets the hostname to escea-kiosk-<serial> and updates /etc/hosts.
#   3. Force-regenerates /etc/machine-id and the SSH host keys, even though
#      cloud-init/the base image *should* already do this - cheap insurance
#      against a golden image shipping fixed keys (verify with the two-card
#      pilot clone test described in the README; this script makes that
#      test irrelevant to safety either way).
#   4. Restarts avahi-daemon so mDNS advertises the new hostname.
#   5. Writes the marker file recording this serial as "personalized".
#   6. Kicks off an immediate check-in (escea-checkin.service) so the bench
#      registration step (Phase G) gets a URL back right away instead of
#      waiting for the timer's first tick.
#
# Deliberately does NOT reboot the unit - hostname, SSH host keys, and
# machine-id changes all take effect for new connections/sessions without
# a reboot, and skipping it keeps first boot fast on the bench.

set -euo pipefail

MARKER_FILE="/etc/escea-serial-marker"
LOG_TAG="escea-personalize"

log() {
  logger -t "$LOG_TAG" "$1"
  echo "[$LOG_TAG] $1"
}

get_serial() {
  local serial=""
  if [ -r /sys/firmware/devicetree/base/serial-number ]; then
    serial=$(tr -d '\0' < /sys/firmware/devicetree/base/serial-number)
  fi
  if [ -z "$serial" ] && [ -r /proc/cpuinfo ]; then
    serial=$(awk '/^Serial/ {print $3}' /proc/cpuinfo)
  fi
  if [ -z "$serial" ]; then
    log "ERROR: could not read hardware serial number from devicetree or cpuinfo"
    return 1
  fi
  # Normalise: lowercase, strip any leading zeros padding weirdness is fine to keep -
  # the raw serial is already a stable hex string, just lowercase it for consistency.
  echo "$serial" | tr '[:upper:]' '[:lower:]'
}

SERIAL="$(get_serial)"
if [ -z "$SERIAL" ]; then
  log "FATAL: no serial number available, aborting personalization"
  exit 1
fi

CURRENT_MARKER=""
if [ -f "$MARKER_FILE" ]; then
  CURRENT_MARKER="$(cat "$MARKER_FILE" 2>/dev/null || true)"
fi

if [ "$CURRENT_MARKER" = "$SERIAL" ]; then
  log "Already personalized for serial $SERIAL - nothing to do"
  exit 0
fi

log "Personalizing for serial $SERIAL (previous marker: '${CURRENT_MARKER:-none}')"

NEW_HOSTNAME="escea-kiosk-${SERIAL}"

# --- Hostname -----------------------------------------------------------
log "Setting hostname to $NEW_HOSTNAME"
hostnamectl set-hostname "$NEW_HOSTNAME"

# Update /etc/hosts 127.0.1.1 line (cloud-init's manage_etc_hosts normally
# keeps this in sync, but we set it explicitly here since we're changing
# the hostname long after cloud-init's own hostname module already ran).
if grep -q '^127\.0\.1\.1' /etc/hosts; then
  sed -i "s/^127\.0\.1\.1.*/127.0.1.1\t${NEW_HOSTNAME}/" /etc/hosts
else
  printf '127.0.1.1\t%s\n' "$NEW_HOSTNAME" >> /etc/hosts
fi

# --- machine-id -----------------------------------------------------------
log "Regenerating /etc/machine-id"
rm -f /etc/machine-id
systemd-machine-id-setup
# /var/lib/dbus/machine-id is normally a symlink to /etc/machine-id on
# Debian; if it's ever a real file instead, keep it in sync too.
if [ -e /var/lib/dbus/machine-id ] && [ ! -L /var/lib/dbus/machine-id ]; then
  cp /etc/machine-id /var/lib/dbus/machine-id
fi

# --- SSH host keys -----------------------------------------------------
log "Regenerating SSH host keys"
rm -f /etc/ssh/ssh_host_*
ssh-keygen -A >/dev/null
systemctl restart ssh || systemctl restart sshd || true

# --- mDNS -----------------------------------------------------------------
log "Restarting avahi-daemon to advertise new hostname"
systemctl restart avahi-daemon || true

# --- Marker -----------------------------------------------------------
echo "$SERIAL" > "$MARKER_FILE"
log "Personalization complete for serial $SERIAL"

# --- Kick an immediate check-in so Phase G registration is instant -----
# --no-block is required, not optional: escea-checkin.service has
# After=escea-personalize.service, so systemd won't actually start it
# until THIS service is marked active - which only happens once this
# script exits. A plain blocking `systemctl start` here waits for that
# job to finish before returning, which waits for this script to exit,
# which waits for that call to return - a genuine deadlock, confirmed on
# real hardware on a genuine first-time personalization run (every
# previous test this session hit the "already personalized" early-exit
# above instead, so this line had gone essentially untested). --no-block
# just queues the job instead of waiting on it; the After= ordering still
# guarantees checkin runs once personalization is actually done.
systemctl start --no-block escea-checkin.service || true

exit 0
