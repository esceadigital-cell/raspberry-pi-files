#!/bin/bash
# escea-wifi-connect-if-needed.sh
#
# Only actually launches the WiFi Connect hotspot if there's genuinely no
# working network connection yet. wifi-connect itself does NOT check this
# on its own - confirmed on real hardware: it unconditionally seizes the
# WiFi radio and starts its own access point the instant it's invoked, even
# when a previously-known network (e.g. a dealer's own WiFi, or - in
# testing - a phone hotspot) would otherwise have reconnected on its own a
# few seconds later. Without this check, wifi-connect.service racing ahead
# of NetworkManager's own reconnect at every boot was actively preventing
# that reconnect from ever completing, making the unit "forget" a
# perfectly good known network on every reboot.
#
# wifi-connect.service itself now waits on network-online.target before
# even starting this script, which gives NetworkManager a genuine chance
# to bring up Ethernet or reconnect a known WiFi profile first. This script
# is the second half of the fix: an explicit, current-moment check right
# before deciding whether to actually take over the radio.
set -uo pipefail

# -x: report current state immediately without waiting further (the
# waiting already happened via network-online.target's own dependency
# chain) - -q: quiet, just use the exit code.
if nm-online -q -x; then
  logger -t escea-wifi-connect "Already connected - not starting hotspot"
  exit 0
fi

logger -t escea-wifi-connect "No connection yet - starting hotspot"
exec /usr/local/sbin/wifi-connect --portal-ssid "Escea Kiosk"
