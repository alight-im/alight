#!/bin/bash
# Builds meshscale and meshscaled and installs them on this Mac: both
# binaries into the `local/bin` folder of the login PATH, and meshscaled as
# a launchd daemon (it opens the utun tunnel, so it runs as root) whose
# socket the admin group may use, so `meshscale` and Harmony's MeshScale
# App work as the signed-in user. Needs sudo.
#
#   MESHSCALE_MANAGEMENT   control plane URL, e.g. http://[ipv6]:9771 (required)
#   MESHSCALE_SOCKET_GROUP group allowed to use the daemon (default admin)
#
# Enroll afterwards: `MESH_SETUP_KEY=ms_key_… meshscale enroll`.
set -euo pipefail
cd "$(dirname "$0")/.."

management="${MESHSCALE_MANAGEMENT:?set MESHSCALE_MANAGEMENT}"
group="${MESHSCALE_SOCKET_GROUP:-admin}"
label="com.tessera.meshscaled"

bin_dir="$(zsh -lc 'print -l $path' | grep -m1 '/local/bin$')"
[[ -n "$bin_dir" ]] || { echo "no …/local/bin folder on the login PATH" >&2; exit 1; }

swift build -c release --product meshscaled
swift build -c release --product meshscale
built="$(swift build -c release --show-bin-path)"
sudo install -d -m 0755 "$bin_dir"
sudo install -m 0755 "$built/meshscale" "$built/meshscaled" "$bin_dir/"

# launchd's daemon folder and the system log folder are fixed by macOS.
plist="/Library/LaunchDaemons/$label.plist"
log_dir=/var/log
sudo tee "$plist" > /dev/null <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key><array><string>$bin_dir/meshscaled</string></array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>MESH_MANAGEMENT</key><string>$management</string>
    <key>MESH_SOCKET_GROUP</key><string>$group</string>
  </dict>
  <key>RunAtLoad</key><true/>
  <key>KeepAlive</key><true/>
  <key>StandardOutPath</key><string>$log_dir/meshscaled.log</string>
  <key>StandardErrorPath</key><string>$log_dir/meshscaled.log</string>
</dict>
</plist>
PLIST
sudo chmod 0644 "$plist"
sudo launchctl bootout "system/$label" 2>/dev/null || true
sudo launchctl bootstrap system "$plist"
sleep 2
sudo launchctl print "system/$label" | grep -E '^\s*(state|pid|last exit code) ='
