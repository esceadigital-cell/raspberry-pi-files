#!/usr/bin/env python3
"""
assemble.py

Builds the final cloud-init `user-data` file by embedding the standalone
scripts/units in this directory as write_files entries with correct YAML
block-scalar indentation. Kept as a separate assembly step (rather than
hand-typing the embedded content) so the authoritative scripts are easy to
read/edit/shellcheck on their own, and so indentation mistakes in the YAML
can't silently creep in from manual copy-paste.

Run: python3 assemble.py   (writes ./user-data)
"""
import base64
import os

BASE = os.path.dirname(os.path.abspath(__file__))

def read(relpath):
    with open(os.path.join(BASE, relpath), "r") as f:
        return f.read()

def read_binary(relpath):
    with open(os.path.join(BASE, relpath), "rb") as f:
        return f.read()

def indent_block(text, spaces):
    prefix = " " * spaces
    lines = text.splitlines()
    # Ensure no trailing newline weirdness; re-add a single trailing newline
    # in the block scalar itself via YAML's default `|` (clip) behaviour.
    return "\n".join(prefix + line if line.strip() != "" else prefix.rstrip() for line in lines)

def write_files_entry(path, relsource, permissions="0644", owner=None):
    content = read(relsource)
    entry = f"  - path: {path}\n"
    entry += f"    permissions: '{permissions}'\n"
    if owner:
        entry += f"    owner: {owner}\n"
    entry += "    content: |\n"
    entry += indent_block(content, 6)
    entry += "\n"
    return entry

def write_files_entry_b64(path, relsource, permissions="0644", owner=None):
    # For binary assets (e.g. the pause-screen image) - cloud-init's
    # write_files module accepts base64 content via `encoding: b64` and
    # decodes it ignoring embedded newlines, so wrapping the base64 string
    # across multiple indented lines (like any other block scalar here) is
    # safe and keeps this consistent with every other entry in this file,
    # rather than needing one enormous unwrapped line.
    raw = read_binary(relsource)
    b64 = base64.b64encode(raw).decode("ascii")
    wrapped = "\n".join(b64[i:i+76] for i in range(0, len(b64), 76))
    entry = f"  - path: {path}\n"
    entry += f"    permissions: '{permissions}'\n"
    if owner:
        entry += f"    owner: {owner}\n"
    entry += "    encoding: b64\n"
    entry += "    content: |\n"
    entry += indent_block(wrapped, 6)
    entry += "\n"
    return entry

# NOTE: replace this with a real password hash generated for each build,
# e.g. `openssl passwd -6` or `mkpasswd -m yescrypt` - never ship this
# literal placeholder.
PASSWD_HASH_PLACEHOLDER = "$y$j9T$P1gZldqwsB6ce/UOnCJtR1$DntWkL7BL2J3oT9qSGWOUZ2vsCL6pTTsrbEbr3Uyut8"

header = """#cloud-config
# Escea Kiosk - master image cloud-init user-data
#
# This file is meant to be flashed ONCE onto a card that is never booted,
# then cloned to every physical unit with Win32DiskImager (see README.md).
# Every unit's actual identity (hostname, machine-id, SSH host keys) is
# derived at real first boot by escea-personalize.sh, NOT by anything in
# this file - that's what makes it safe to clone this exact image
# unmodified onto every unit.
manage_resolv_conf: false

hostname: escea-kiosk-unassigned
manage_etc_hosts: true

packages:
  - avahi-daemon
  - unclutter
  - jq
  # Paints a plain solid-black background for the Wayland/labwc session
  # the instant it starts, before Chromium has had a chance to launch -
  # ensures that brief gap (now that the desktop wallpaper/taskbar,
  # pcmanfm-pi/wf-panel-pi, have been removed from autostart) is a clean
  # black screen rather than whatever labwc's own undefined default
  # background happens to be. Chosen specifically because it does exactly
  # one thing (paint a solid color) with no file-manager/desktop-icon
  # baggage, unlike pcmanfm-pi.
  - swaybg
  # Deliberately NOT installing chromium/chromium-browser here. Raspberry
  # Pi OS's desktop image ships it pre-installed out of the box (that's
  # also how the original, human-written setup guide handled it - it never
  # apt-installs a browser at all, it just assumes one is already there).
  # The package's exact apt name has changed across OS releases
  # (chromium vs chromium-browser); since apt-get install treats this
  # whole list as one atomic transaction, a single unresolvable name in it
  # fails ALL of these packages together, not just the browser - which is
  # exactly what broke this build. launch-kiosk.sh already auto-detects
  # between chromium-browser/chromium at launch time, so there's no need
  # to force an install here at all.

apt:
  preserve_sources_list: true
  conf: |
    Acquire {
      Check-Date "false";
    };

timezone: Pacific/Auckland
keyboard:
  model: pc105
  layout: "nz"

users:
  - name: escea
    groups: users,adm,dialout,audio,netdev,video,plugdev,cdrom,games,input,gpio,spi,i2c,render,sudo,autologin,nopasswdlogin
    shell: /bin/bash
    lock_passwd: false
    # Generate per build with e.g. `mkpasswd -m yescrypt` - do not ship
    # the literal placeholder below.
    passwd: "REPLACE_ME_PASSWORD_HASH"

enable_ssh: true
ssh_pwauth: true
ssh_deletekeys: true

rpi:
  interfaces:
    serial: true

write_files:
"""

write_files_section = ""
write_files_section += write_files_entry(
    "/usr/local/sbin/escea-personalize.sh", "scripts/escea-personalize.sh", "0755")
write_files_section += write_files_entry(
    "/usr/local/sbin/escea-checkin.sh", "scripts/escea-checkin.sh", "0755")
write_files_section += write_files_entry(
    "/home/escea/launch-kiosk.sh", "scripts/launch-kiosk.sh", "0755", owner="escea:escea")
write_files_section += write_files_entry(
    "/home/escea/.config/autostart/kiosk.desktop", "scripts/kiosk.desktop", "0644", owner="escea:escea")
write_files_section += write_files_entry(
    "/etc/xdg/lxsession/LXDE-pi/autostart", "scripts/lxde-autostart", "0644")
write_files_section += write_files_entry(
    "/etc/xdg/labwc/autostart", "scripts/labwc-autostart", "0755")
write_files_section += write_files_entry(
    "/etc/lightdm/lightdm.conf.d/50-escea-kiosk.conf", "scripts/lightdm-escea-kiosk.conf", "0644")
write_files_section += write_files_entry(
    "/etc/systemd/system/escea-personalize.service", "systemd/escea-personalize.service", "0644")
write_files_section += write_files_entry(
    "/etc/systemd/system/escea-checkin.service", "systemd/escea-checkin.service", "0644")
write_files_section += write_files_entry(
    "/etc/systemd/system/escea-checkin.timer", "systemd/escea-checkin.timer", "0644")
write_files_section += write_files_entry(
    "/etc/systemd/system/wifi-connect.service", "systemd/wifi-connect.service", "0644")
write_files_section += write_files_entry(
    "/usr/local/sbin/escea-wifi-connect-if-needed.sh", "scripts/escea-wifi-connect-if-needed.sh", "0755")
write_files_section += write_files_entry(
    "/etc/cron.d/escea-nightly-reboot", "cron/escea-nightly-reboot", "0644")

runcmd_section = """
runcmd:
  # --- WiFi Connect (balena) install - dealer-facing hotspot fallback ---
  # Installed directly from the project's GitHub release assets, rather
  # than via its own raspbian-install.sh script or (an earlier, wrong
  # attempt at) an apt repo - packages.balena.io has no apt repo for this
  # package at all (that version failed silently: GPG fetch returned "no
  # valid OpenPGP data", apt then reported "Unable to locate package
  # wifi-connect", and the enabled service just crash-looped forever with
  # no hotspot ever appearing, unnoticed until tested by hand). Switching
  # to the official raspbian-install.sh script fixed that, but uncovered a
  # second bug: that script's own binary selection only pattern-matches
  # "*rpi.tar.gz" release assets with zero architecture awareness, which
  # is a 32-bit ARM (armhf) build - confirmed on real Raspberry Pi 5
  # hardware running the 64-bit aarch64 OS image, where that binary can't
  # execute at all ("cannot execute: required file not found", i.e. its
  # interpreter /lib/ld-linux-armhf.so.3 doesn't exist on a 64-bit-only
  # system). The release also publishes a correct linux-aarch64 build, so
  # fetch that one explicitly instead of trusting the installer's own
  # selection logic. NetworkManager is already this image's active network
  # stack (not dhcpcd), so none of the installer script's dhcpcd-swapping
  # logic is needed here either - skipping the whole script avoids relying
  # on any of its unverified behaviour beyond what we've actually tested.
  - [ mkdir, -p, /usr/local/share/wifi-connect ]
  - [ sh, -c, "curl -L -o /tmp/wifi-connect.tar.gz https://github.com/balena-os/wifi-connect/releases/download/v4.4.6/wifi-connect-v4.4.6-linux-aarch64.tar.gz" ]
  - [ mkdir, -p, /tmp/wfc-extract ]
  - [ sh, -c, "tar -xzf /tmp/wifi-connect.tar.gz -C /tmp/wfc-extract" ]
  - [ sh, -c, "cp /tmp/wfc-extract/wifi-connect /usr/local/sbin/wifi-connect && chmod +x /usr/local/sbin/wifi-connect" ]
  - [ sh, -c, "rm -rf /usr/local/share/wifi-connect/ui && cp -r /tmp/wfc-extract/ui /usr/local/share/wifi-connect/ui" ]
  - [ sh, -c, "rm -rf /tmp/wifi-connect.tar.gz /tmp/wfc-extract" ]
  # Fail loudly (in a place a build log will actually show it) rather than
  # silently, if the binary still isn't there after this runs - exactly
  # the failure mode that went unnoticed for months last time.
  - [ sh, -c, "test -x /usr/local/sbin/wifi-connect || echo 'ESCEA WARNING: wifi-connect binary missing after install - hotspot fallback will not work' >> /var/log/escea-build-warnings.log" ]

  # --- Ownership/permissions for files written above ---
  - [ mkdir, -p, /etc/escea-kiosk ]
  # Whole home directory, not just .config - anything that ends up under
  # /home/escea before this point (e.g. Chromium's own .cache, created on
  # first launch) needs to be escea-owned too, or Chromium's shader cache
  # (and anything else under .cache) silently fails with a permission
  # error.
  - [ sh, -c, "chown -R escea:escea /home/escea" ]

  # --- Disable GNOME Keyring entirely for the escea user ---
  # Not needed on a single-purpose kiosk, and its interactive "choose a
  # password" / "unlock keyring" prompts would otherwise silently block an
  # unattended boot - confirmed on real hardware after WiFi was configured
  # once via the desktop's own network applet (which stores the WiFi
  # password as a per-user secret, unlike nmcli/WiFi Connect which store it
  # system-wide). Three independent activation paths can each launch
  # gnome-keyring-daemon, so all three need closing:
  #   1) XDG autostart (.desktop entries in /etc/xdg/autostart/)
  #   2) systemd --user socket/service activation - gnome-keyring-daemon
  #      .socket is enabled by default, and this is what actually bypassed
  #      a plain autostart override during testing (autostart only stops
  #      the FIRST way it can be started, not socket activation)
  #   3) D-Bus service activation (org.freedesktop.secrets and friends)
  # Deliberately NOT `apt purge gnome-keyring` - a dry run on real hardware
  # showed that also removes rpd-common/rpd-wayland-core/rpd-x-core (the
  # Raspberry Pi Desktop metapackages), which would orphan the entire
  # desktop stack (labwc, the chromium session, plymouth, etc.) and put it
  # at risk from any future `apt autoremove`.
  - [ mkdir, -p, /home/escea/.config/autostart ]
  - [ sh, -c, "for f in gnome-keyring-pkcs11.desktop gnome-keyring-secrets.desktop gnome-keyring-ssh.desktop; do printf '%s\\n' '[Desktop Entry]' 'Type=Application' 'Hidden=true' > \\"/home/escea/.config/autostart/$f\\"; done" ]
  - [ mkdir, -p, /home/escea/.config/systemd/user ]
  - [ sh, -c, "ln -sf /dev/null /home/escea/.config/systemd/user/gnome-keyring-daemon.service" ]
  - [ sh, -c, "ln -sf /dev/null /home/escea/.config/systemd/user/gnome-keyring-daemon.socket" ]
  - [ sh, -c, "chown -R escea:escea /home/escea/.config/autostart /home/escea/.config/systemd" ]
  - [ sh, -c, "for f in org.freedesktop.impl.portal.Secret.service org.freedesktop.secrets.service org.gnome.keyring.PrivatePrompter.service org.gnome.keyring.SystemPrompter.service org.gnome.keyring.service; do [ -f \\"/usr/share/dbus-1/services/$f\\" ] && mv \\"/usr/share/dbus-1/services/$f\\" \\"/usr/share/dbus-1/services/$f.disabled\\"; done; true" ]

  # --- Quiet boot: hide the rainbow splash and kernel boot text ---
  # Deliberately the safe/standard version of this, not a custom branded
  # splash screen - a from-scratch Plymouth theme was considered too, but
  # that needs its own dedicated testing pass on this exact image (theme
  # loading behaves differently across Raspberry Pi OS versions, and
  # getting it wrong risks a unit stuck on a black screen at boot, a bad
  # failure mode to ship to dealers). This just leaves a plain black
  # screen during early boot instead of Pi branding/kernel text, then
  # Chromium takes over as soon as it's ready, same as before.
  #
  # Only ever APPENDS to the existing cmdline.txt/config.txt content,
  # never overwrites either file - cmdline.txt in particular is a single
  # line already containing this image's real root=/console=/rootwait
  # etc. values, and blowing that away would break boot entirely. Guarded
  # with grep -q so re-running this (e.g. a second cloud-init pass) never
  # duplicates the same options.
  # disable_splash=1: the officially documented config.txt option for
  # turning off the rainbow splash screen specifically.
  # quiet loglevel=3 logo.nologo vt.global_cursor_default=0: suppresses
  # the scrolling kernel boot text and blinking cursor on the HDMI
  # console. Deliberately not touching any existing console= entries
  # (e.g. a serial debug console), just adding to what's already there.
  - [ sh, -c, "BOOT_DIR=/boot/firmware; [ -d \\"$BOOT_DIR\\" ] || BOOT_DIR=/boot; if ! grep -q 'quiet' \\"$BOOT_DIR/cmdline.txt\\"; then sed -i 's/$/ quiet loglevel=3 logo.nologo vt.global_cursor_default=0/' \\"$BOOT_DIR/cmdline.txt\\"; fi" ]
  - [ sh, -c, "BOOT_DIR=/boot/firmware; [ -d \\"$BOOT_DIR\\" ] || BOOT_DIR=/boot; grep -q '^disable_splash=1' \\"$BOOT_DIR/config.txt\\" || echo 'disable_splash=1' >> \\"$BOOT_DIR/config.txt\\"" ]

  # --- Enable our own services (personalize runs before checkin; checkin's timer, not the bare service, is what we want ON) ---
  - [ systemctl, daemon-reload ]
  - [ systemctl, enable, escea-personalize.service ]
  - [ systemctl, enable, escea-checkin.timer ]
  - [ systemctl, enable, wifi-connect.service ]

  # --- Run personalization now too (don't wait for next boot) ---
  - [ systemctl, start, escea-personalize.service ]
"""

full = header + write_files_section + runcmd_section

# Swap in the two placeholders (kept as separate constants above so it's
# obvious in the source what must change per real build, without hunting
# through the assembled output).
full = full.replace("REPLACE_ME_PASSWORD_HASH", PASSWD_HASH_PLACEHOLDER)

out_path = os.path.join(BASE, "user-data")
with open(out_path, "w") as f:
    f.write(full)

print(f"Wrote {out_path} ({len(full)} bytes)")
