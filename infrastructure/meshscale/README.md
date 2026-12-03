# MeshScale

A WireGuard mesh overlay in Swift — the backbone of TCS's inter-network
stack and consumer devices. Peers connect by Magic DNS name
(`priams-macbook-pro.mesh`), not by raw IP. Think NetBird, rebuilt natively
for the Tessera workspace. Architecture lives in [DESIGN.md](DESIGN.md).

## Build and test

```sh
swift build
swift test
```

## Running a mesh

Four daemons plus the agent. All of them take `--host`/`--port` flags
with env-var fallbacks; sensible defaults apply for a local mesh.

```sh
# 1. Control plane (default :9771)
meshscale-management

# 2. Signal server (default :9772)
meshscale-signal

# 3. Relay (default :9773)
meshscale-relay

# 4. A device — enroll with a setup key or a TCS token
meshscaled --management http://localhost:9771 \
           --signal localhost:9772 \
           --relay localhost:9773 \
           --setup-key ms_setup_...        # or: --tcs-token $TCS_TOKEN
```

`meshscaled` opens the kernel tunnel (root or `CAP_NET_ADMIN`), so any
TCP or UDP program reaches peers by name. More of its environment:
`MESH_DNS_NAME` (an explicit Magic DNS name such as
`tcs.us-east-1.control-plane.ab3k9`), `MESH_ENDPOINTS` (public
`ip:port` candidates), `MESH_TUNNEL=none` (control plane only, no
packets), `MESH_RESOLVER=none` (leave the system resolver alone).
`MESH_LOG_LEVEL` sets the log threshold (debug and trace lines exist only
in builds made with `-Xswiftc -DKWIFTLOG_ENABLE_LOW_LEVELS`).
`meshscale-management` serves TLS with `MESH_TLS_CERT`/`MESH_TLS_KEY`.
Everything is IPv6 only: overlay addresses come from
`fd6d:6573:6800::/48`, endpoints are `[ipv6]:port`, and every daemon
listens on `::`.

Then drive it:

```sh
meshscale status          # peers, sessions, endpoints
meshscale peers           # the network map's peer list
meshscale ping other-mac.mesh
meshscale down            # tear the tunnel down
```

## Reaching it from outside a cloud

Management can sit behind an HTTP proxy or tunnel (ACS publishes it
through Cloudflare as `mesh-<region>.alight.im`); its network-map
long-poll is held at most 90 seconds so a proxy's response timeout never
cuts it. Signal and relay are raw TCP and must be reachable directly:
advertise addresses devices can dial (`MESH_SIGNAL_URL=[2600:…]:9772`).
See DESIGN.md, "Reaching a mesh from anywhere".

## TCS integration

Point the management server at `tcsd` (`--tcs-url https://tcs…` /
`TCS_URL`) and peers can enroll with TCS bearer tokens — validated
against `GET /v1/iam/whoami` — with no setup keys at all. A peer that
also acts as a TCS edge PoP publishes external prefixes:

```sh
meshscale route add 203.0.113.0/24
```

and every other peer routes that traffic through it.

## Federation: many control planes, one mesh

Each device enrolls in exactly one control plane, but control planes can
link — then every client sees every federated peer in one merged map.
Give each management server an identity and endpoint:

```sh
MESH_ID=msh_abc… MESH_NAME=us-east MESH_ENDPOINT=https://mgmt-us:8081 \
  TCS_ADDRESS=https://tcs… TCS_TOKEN=<service-token> \
  meshscale-management
```

Then, from either side:

```sh
meshscale federation request --management https://mgmt-us:8081 \
  --admin-token $MESH_ADMIN_TOKEN --endpoint https://mgmt-eu:8081 \
  --tcs-token $MY_TCS_TOKEN
meshscale federation list --management https://mgmt-us:8081 --admin-token $MESH_ADMIN_TOKEN
```

The receiver asks tcsd whether the requester may `meshscale:Federate`
(its `iam/simulate`), so federation needs the same TCS permission as any
other resource. Non-TCS meshes can link with a shared `MESH_FED_SECRET`.
Pools must not overlap and DNS zones must differ.

## The CLI and the environment

Every `meshscale` option and credential also reads an environment
variable, so agents and services can keep secrets out of the process
list: `MESH_SOCKET`, `MESH_SETUP_KEY`, `MESH_TCS_TOKEN`, `MESH_NAME`,
`MESH_ADMIN_TOKEN`, `MESH_MANAGEMENT`, `MESH_FED_SECRET`. Flags win over
the environment when both are set.

```sh
MESH_ADMIN_TOKEN=… MESH_MANAGEMENT=https://mgmt:8081 meshscale setup-key laptop
MESH_SETUP_KEY=ms_… meshscale enroll
```

## The Harmony App

`MeshScale.hsr` exposes the same operations to Harmony Work agents as
typed `HSRMeshScale.*` script functions — `status`, `peers`, `up`,
`down`, `enroll`, `setupKey`, `federate`, `federations` — each runnable
on any machine in the account through `on:`. It builds with the other
Harmony Apps (`apps/harmony-swift`, `Plugins/Kit/scripts/
build-harmony-apps.sh <version> meshscale`); the plugin runs `meshscale`
as a host process with credentials in its environment.

## Packages

| Target | Purpose |
| --- | --- |
| `MeshScaleCore` | Models, keys, wire types, DNS codec — links everywhere |
| `MeshScaleWireGuard` | Noise_IKpsk2 handshake + transport + userspace engine |
| `MeshScaleDNS` | Magic DNS resolver |
| `MeshScaleSignal` / `MeshScaleRelay` | NAT-traversal rendezvous + fallback relay |
| `MeshScaleManagement` | Control plane + TCS bridge |
| `MeshScaleKit` / `MeshScaleAgent` | Client SDK + `meshscaled` agent |
| `MeshScaleCLI` | The `meshscale` command line |
