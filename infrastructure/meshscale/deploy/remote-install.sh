#!/bin/bash
# Runs on the server, as root, from the directory deploy.sh staged.
# Installs the binaries, writes each service's environment once (never
# overwriting it: it holds the admin token and the mesh identity), and
# (re)starts the services. Ports: management 9771, signal 9772, relay 9773.
set -euo pipefail

bin_dir="$(systemd-path search-binaries-default | tr ':' '\n' | grep -m1 '/local/bin$')"
conf_dir="$(systemd-path system-configuration)/meshscale"
unit_dir="$(systemd-path system-configuration)/systemd/system"
services=(meshscale-management meshscale-signal meshscale-relay)

install -d -m 0750 "$conf_dir"
write_env() { # name, then the content on stdin; kept when present
  local file="$conf_dir/$1.env"
  if [[ -e "$file" ]]; then cat > /dev/null; return; fi
  install -m 0600 /dev/stdin "$file"
}

if [[ ! -e "$conf_dir/management.env" ]]; then
  public="${MESHSCALE_PUBLIC_HOST:?first install needs MESHSCALE_PUBLIC_HOST}"
  [[ "$public" == *:* ]] && public="[$public]"
  write_env management <<ENV
MESH_MGMT_PORT=9771
MESH_ADMIN_TOKEN=ms_admin_$(openssl rand -hex 32)
MESH_ID=msh_$(openssl rand -hex 12)
MESH_SIGNAL_URL=$public:9772
MESH_RELAY_URL=$public:9773
ENV
fi
write_env signal <<< "MESH_SIGNAL_PORT=9772"
write_env relay <<< "MESH_RELAY_PORT=9773"

for service in "${services[@]}"; do
  install -m 0755 "$service" "$bin_dir/$service"
  install -m 0644 "$service.service" "$unit_dir/$service.service"
done
systemctl daemon-reload
systemctl enable "${services[@]}"
systemctl restart "${services[@]}"
sleep 2
systemctl --no-pager --lines=0 status "${services[@]}"
