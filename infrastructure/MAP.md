# infrastructure

The infrastructure the public mirror publishes.

## cairn-swift/

Cairn: the version control and code review server this repository lives
on, its command line and workspace daemon, in Swift 6.

| Folder | What it is |
| --- | --- |
| `cairn-swift/` | Cairn in Swift (SwiftPM, Swift 6): `CairnMerge` (three-way and moved-content merges, shared by server and client), `CairnVCS` (store, trees, landing, Relic approvals), `CairnServer` + `cairn-server` (Hummingbird routes, mirrors to git, clustering), `CairnClient` + `cairn` + `cairnd` (the CLI and the workspace daemon: sync, push, background sync, links, the machine cache and `cairn cache`), `CairnFileSystem` (the macOS 27 FSKit module that shows workspaces; `bundle-fskit-extension.sh` installs it into Cairn.app). See `cairn/docs/SWIFT.md` and `cairn-swift/docs/MACHINE-CACHE-AND-FSKIT.md` (the blob store, its eviction policy, the Cairn file system and the migration to it); Cairn as an ACS-managed service (Alight sign-in, `alk_` keys, ACS IAM on repositories, secrets, hosting) is `alight-cloud-services/docs/CAIRN.md` |

## meshscale/

MeshScale: the WireGuard mesh overlay that is the backbone of ACS's
inter-network stack and consumer devices — a complete Swift replacement
for NetBird. Peers connect by Magic DNS names, not raw IPs; NAT traversal
runs through a lightweight signal channel with a relay fallback; meshes
can be gated by ACS project tokens and publish external routes through
ACS edge PoPs. `DESIGN.md` is the architecture doc.

| Folder | What it is |
| --- | --- |
| `Sources/MeshScaleCore/` | Shared models — peers, mesh names, network maps, WireGuard key material, the management/signal/relay wire types and the DNS codec. Foundation + swift-crypto only, so it links on iPhone, Apple TV, Windows and Tessera |
| `Sources/MeshScaleWireGuard/` | The userspace WireGuard engine: Noise_IKpsk2 handshake, transport crypto (hand-rolled BLAKE2s/HChaCha20 where swift-crypto falls short), replay window, rekeying, NIO UDP transport. Platform engines (NetworkExtension, wireguard-nt) slot behind `WireGuardEngine` |
| `Sources/MeshScaleDNS/` | Magic DNS: answers `name.mesh` straight from the network map, forwards everything else upstream |
| `Sources/MeshScaleSignal/` | The NAT-traversal rendezvous channel — sealed envelopes over a length-prefixed TCP stream (server + client in one target) |
| `Sources/MeshScaleRelay/` | The fallback relay for WireGuard datagrams when no direct path exists |
| `Sources/MeshScaleManagement/` | The control plane: enrollment, setup keys, peer registry and address pool, network-map distribution with long-poll, and the ACS bridge (`GET /v1/iam/whoami` token validation, external routes through ACS edge) |
| `Sources/MeshScaleKit/` + `Sources/MeshScaleAgent/` | The client library (management REST + daemon IPC) and the device agent (`meshscaled`) that ties enrollment, signal, engine and Magic DNS together |
| `Sources/meshscale*/` | Executables: `meshscale` (CLI), `meshscaled` (agent), `meshscale-management`, `meshscale-signal`, `meshscale-relay` |
