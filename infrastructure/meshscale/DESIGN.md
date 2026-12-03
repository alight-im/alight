# MeshScale

MeshScale is the WireGuard mesh overlay that forms the backbone of TCS's
inter-network stack and the consumer-device fabric — a complete Swift
replacement for NetBird. A Mac, an iPhone, an Apple TV, a Windows box, a
Linux host and (eventually) Tessera itself all join the same mesh and
reach each other **by name, not by IP**, over real WireGuard cryptography.

## Components

Like NetBird, MeshScale is four services plus a per-device agent:

| Piece | Binary | Job |
| --- | --- | --- |
| Management | `meshscale-management` | Control plane: enrollment, peer registry, address allocation, network-map distribution, setup keys, the TCS bridge |
| Signal | `meshscale-signal` | Rendezvous channel for NAT traversal — forwards sealed envelopes peer→peer, can't read them |
| Relay | `meshscale-relay` | Fallback transport for WireGuard datagrams when no direct path exists |
| Agent | `meshscaled` | Runs on every device: enrolls, holds the signal stream, drives the WireGuard engine, serves Magic DNS |
| CLI | `meshscale` | `up`, `down`, `status`, `peers`, `enroll`, `ping` — talks to `meshscaled` over a unix socket |

Libraries: `MeshScaleCore` (models + wire types), `MeshScaleWireGuard`
(engine), `MeshScaleDNS` (Magic DNS), `MeshScaleSignal`, `MeshScaleRelay`,
`MeshScaleManagement`, `MeshScaleKit` (client SDK), `MeshScaleAgent`,
`MeshScaleCLI`.

## The mesh address space

The mesh is **IPv6 only**, overlay and underlay alike: no IPv4 address is
needed anywhere, so a fleet runs without paying for public IPv4. Peers get
stable overlay addresses from `fd6d:6573:6800::/48`, a unique local
(RFC 4193) prefix whose global ID spells "mesh", so it never collides with
Tailscale's `fd7a:115c:a1e0::/48` or routable space. Every peer's address
is a /128 host route in the engine's AllowedIPs table. WireGuard runs over
the devices' own IPv6 addresses (`[2600:…]:51820`); Magic DNS answers AAAA
(an A query for a mesh name is NODATA) and `ip6.arpa` PTRs, and listens on
`[::1]:5354`. The management server's `PeerRegistry` owns
the `AddressAllocator`; re-enrollment with the same public key returns the
same address. `NetworkMap` distributes peers, ACLs, DNS config and
external routes under a monotonically increasing serial; agents long-poll
`GET /v1/network-map?serial=&wait=30` for updates. The server holds a poll
at most 90 seconds (`ManagementService.longestNetworkMapHold`), whatever
`wait` asks: management is published through a Cloudflare Tunnel, whose
edge answers 524 to an origin silent for 100 seconds, so every poll ends
in the server's own answer.

## Magic DNS

Peers are addressed by name: `priams-macbook-pro.mesh`. `MeshName`
sanitizes display names into DNS labels (lowercase, `[a-z0-9-]`, quotes
dropped not dashed). A peer can instead enroll under an explicit full
name (`EnrollRequest.dnsName`, `MESH_DNS_NAME`), which infrastructure
uses so every machine's name is known before it boots: TCS machines are
`tcs.<region>.<role>.<id>` (`tcs.us-east-1.control-plane.ab3k9`), with a
five-character ID holding at least one digit, so no name can end in a
real top-level domain. `MeshName.validatedFQDN` checks it; the registry
refuses a name another device's key holds (409). `MeshScaleDNS`'s `MagicDNSServer` answers A queries
for the mesh zone straight out of the network map — no authoritative
server, no zone transfer — and forwards everything else to upstream
resolvers through `UpstreamForwarder`. `ResolverIntegration` is the seam
where each OS routes mesh names to it after every map. Explicit names
share no suffix, so on Linux `SystemdResolvedIntegration` gives Magic DNS
the whole namespace (`Domains=~.`, links keep their own servers), and on
macOS `DarwinResolverIntegration` writes one `/etc/resolver/<last label>`
file per distinct suffix.

## WireGuard

`MeshScaleWireGuard` implements the real protocol, not a toy:

- **Handshake** — Noise_IKpsk2 with exact wire formats: initiation (148B),
  response (92B), cookie reply (64B), transport (header + ciphertext).
  X25519 DH via swift-crypto with a low-order-point check, BLAKE2s
  hash/MAC/KDF, zero-nonce ChaCha20-Poly1305 AEAD fields, mac1/mac2 cookie
  DoS mitigation with XChaCha20-Poly1305 cookie encryption.
- **Transport** — counter nonces, a 2048-bit replay ring, rekey every
  ~120s, keepalives.
- **swift-crypto gaps** — BLAKE2s and HChaCha20 are hand-implemented in
  `Blake2s.swift`/`ChaCha20.swift` and verified against RFC 7693 vectors
  and an in-process initiator↔responder handshake round-trip in tests.
- **Engine seam** — `UserspaceWireGuardEngine` owns a NIO UDP socket and a
  `TunnelDevice` (the packet in/out boundary). `KernelTunnelDevice` is
  the kernel's layer-3 tunnel — `/dev/net/tun` on Linux, `utun` on macOS
  (opened through the small `CMeshScaleTunnel` C target) — so the
  kernel's own TCP, UDP and ICMP run over the mesh; the agent pumps its
  packets into the engine and configures the address, MTU 1420 and
  routes from every map. iOS and tvOS will use NetworkExtension's packet
  flow; Windows wireguard-nt.
- **Sessions** — like WireGuard's keypairs, a peer keeps its newest
  session for sending and the last three for receiving, by index, so two
  handshakes crossing (both sides initiating at once) leave traffic
  flowing both ways. Only a session's initiator re-keys it on age (two
  minutes), while the old session keeps carrying traffic; nothing sends
  or accepts on a session older than three minutes. An empty plaintext is
  a keepalive and never reaches the kernel.
- **Handshake freshness** — the engine keeps each peer's newest TAI64N
  and drops initiations that aren't strictly newer, so a replay — or the
  same initiation reaching a peer over both its private and public
  endpoints — never replaces a live session. Session index and keys are
  in place before the response leaves, and queued packets go out only
  after it.
- **Endpoints** — the agent reports its local IPv4 addresses on the
  listen port plus configured public ones (`MESH_ENDPOINTS`, e.g. an
  Elastic IP) whenever they change; initiations go to every candidate
  and the session follows whichever answers. `WireGuardTransport` abstracts where datagrams go —
  UDP normally, `RelayTransport` when a peer is only reachable via relay.

## Signal and relay

The signal channel is a length-prefixed TCP stream of JSON
`SignalMessage`s (`hello`, `challenge`, `proof`, `envelope`, `forward`,
`error`) — deliberately simpler than WebSocket, sharing its framing with
the relay. Peers register their public key; envelopes (`SignalEnvelope`)
are ChaChaPoly-sealed to the recipient's key so the server routes without
reading. Envelopes carry candidate endpoints; the responder replies with
its own set, and both sides start punching UDP.

Registration proves possession. `hello` only claims; the server answers
`challenge` (a fresh ephemeral X25519 public key and nonce), the peer
replies `proof` — HMAC over the nonce keyed by the ephemeral–static
shared secret, computable only by the holder of the claimed key's private
half. Until the proof verifies the connection routes nothing, and a
closing channel gives up only what it itself holds, so an impostor's
dropped connection never evicts the real peer. This is stronger than the
management token the design note first sketched: a token is copyable
bearer state and couples the servers to management, while possession is
per-connection proof of the exact key material the rendezvous payloads
are sealed to — and the servers stay standalone.

The relay speaks `RelayFrame`s (`hello`, `challenge`, `proof`, `packet`,
`delivered`, `ping`, `pong`, `error`) on the same framing and the same
proof protocol, optionally TLS-wrapped (NIOSSL). A peer bound to a relay
advertises `relay:<host>:<port>` as an endpoint; `RelayTransport` slots
into the engine as just another `WireGuardTransport`.

### Reaching a mesh from anywhere (the ACS deployment)

Management is plain HTTP(S), so it can sit behind any HTTP proxy; signal
and relay are long-lived TCP streams, so they cannot. In ACS
(`infrastructure/alight-cloud-services`, `scripts/acs_deploy/boot.py`) the
home control plane runs all three:

- management at `https://mesh-<home><suffix>.alight.im` (and the entry
  `mesh<suffix>.alight.im`) through the region's Cloudflare Tunnel, to
  `https://localhost:9771` verified against the environment CA; every
  region's ACS `health` publishes it as `meshScale`, which is how the
  MeshScale Console finds it;
- signal and relay advertised (`MESH_SIGNAL_URL`, `MESH_RELAY_URL`) at the
  control plane's own public IPv6 address, `[address]:9772` and `:9773`,
  open to the Internet in its security group;
- WireGuard (51820/udp) open on every machine, so devices outside AWS get
  direct paths and use the relay only behind NATs that refuse to punch.

Registration is proof-gated as described above, but the channels are
still plaintext TCP: a machine-in-the-middle could relay the challenge
exchange. The residual exposures are metadata (who is online, who talks
to whom) and connection-level interference — never payloads, which stay
sealed end to end. Closing the remainder means encrypting the channels
themselves; the relay already supports TLS.

## Federation: many control planes, one massive mesh

A device enrolls in **exactly one** control plane — `meshscaled` rejects a
second enrollment unless forced — but control planes themselves can link.
When they do, every client sees every federated peer: many control
planes, one merged network.

The flow:

1. Each `meshscale-management` has a **mesh identity** (`MeshDescriptor`:
   `MeshID`, name, management endpoint, address pool, DNS zone), enabled
   by `MESH_ENDPOINT`/`MESH_ID`/`MESH_NAME`.
2. An admin calls `POST /v1/federation/request` with the remote endpoint
   and a permission proof. The local server POSTs a
   `FederationOffer` — its descriptor plus a TCS bearer token — to the
   remote's `POST /v1/federation/offers`.
3. **TCS decides.** The receiver resolves the token through
   `GET /v1/iam/whoami`, then evaluates `meshscale:Federate` on its own
   mesh ARN (`arn:tcs:meshscale::<project>:mesh/<id>`) through tcsd's
   `POST /v1/iam/simulate`. Only an explicit `allow` grants; SCPs,
   boundaries and deny statements work exactly like any other TCS
   resource. Meshes not gated by TCS fall back to a shared
   `MESH_FED_SECRET`.
4. The grant returns the receiver's descriptor plus an `ms_fed_…`
   credential. Both sides then pull `GET /v1/federation/map` on a timer
   and merge the remote's peers into their own maps — tagged
   `peer.origin = <remote mesh id>` so the merged mesh remembers who
   governs each peer.

Rules that keep the merge sound:

- **Pools must not overlap** — routes resolve by address, so colliding
  pools would strand peers. Zones must differ, or names collide.
  `FederationRegistry.validate` enforces both, including against already
  linked partners.
- **Locals only across the wire** — a control plane exports enrolled
  peers, never peers it learned from other links. Re-export would loop
  maps and poison identity.
- **Removals propagate** — a pull replaces the remote's whole peer set,
  so unenrolled devices disappear from the merged mesh.

## Enrollment and the TCS bridge

Two paths into a mesh:

1. **Setup keys** — an admin mints `POST /v1/setup-keys` (label, expiry,
   use count); `meshscaled` enrolls with it.
2. **TCS tokens** — a mesh gated on a TCS project skips setup keys:
   `meshscaled` presents the user's TCS bearer token and
   `TCSBridge` validates it against `GET /v1/iam/whoami` on `tcsd`.

Enrollment returns the peer's address, name and an `ms_peer_…` session
token used for all further management calls. Enrollment carries those
credentials, so a management server reachable beyond loopback serves
TLS (`MESH_TLS_CERT`/`MESH_TLS_KEY`). An agent that boots before its
control plane retries enrollment with backoff.

**External routes** are the TCS integration's second half: a peer (or a
TCS edge PoP, which runs `meshscaled` too) publishes prefixes like
`203.0.113.0/24` via `POST /v1/peers/{id}/routes`; every other peer's
network map carries the route and the engine's longest-prefix table
sends matching traffic through the gateway peer. That's how a device
reaches arbitrary external networks through TCS.

## Layout

```
Sources/
  MeshScaleCore/         models, keys, wire types, DNS codec
  MeshScaleWireGuard/    handshake, transport session, engine, UDP socket
  MeshScaleDNS/          Magic DNS resolver + upstream forwarder
  MeshScaleSignal/       signal codec, server, client
  MeshScaleRelay/        relay codec, server, client
  MeshScaleManagement/   peer registry, TCS bridge, Hummingbird service
  MeshScaleKit/          management REST client + daemon IPC protocol
  MeshScaleAgent/        MeshAgent, IPC server, null tunnel, route manager
  MeshScaleCLI/          the `meshscale` command tree
  meshscale*/            five executable mains
Tests/MeshScaleTests/    RFC vectors + handshake round-trip + wire codecs
```

## Conventions

- Swift 6 strict concurrency (`NonisolatedNonsendingByDefault`,
  `InferIsolatedConformances`, `ExistentialAny`, `MemberImportVisibility`)
  matching `tessera-cloud-services`.
- No `try?`, no empty `catch`; every caught error is logged through
  KwiftLog's `#log` macro with structured fields.
- `CancellationError` is always caught by name.
- All wire types are `Sendable & Codable`; the only hand-rolled
  serialization is the WireGuard header layout, which must match the
  kernel protocol byte for byte.
