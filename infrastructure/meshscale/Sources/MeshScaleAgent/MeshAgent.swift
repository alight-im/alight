import AlightKeysClient
import Foundation
import KwiftLog
import MeshScaleCore
import MeshScaleDNS
import MeshScaleKit
import MeshScaleRelay
import MeshScaleSignal
import MeshScaleWireGuard
import NIOPosix

/// Everything `meshscaled` needs to boot a device onto a mesh.
public struct AgentConfiguration: Sendable {
  /// Where identity and enrollment persist.
  public var stateDir: URL
  public var managementURL: URL
  /// When present, the agent enrolls itself on first run.
  public var setupKey: String?
  /// Alternative to a setup key: enroll through the TCS bridge.
  public var tcsToken: String?
  /// The device name — becomes the Magic DNS label.
  public var deviceName: String
  /// WireGuard UDP listen port; `0` lets the kernel choose.
  public var listenPort: Int
  /// Magic DNS bind — the resolver integration points the zone here.
  public var dnsListen: Endpoint
  /// Daemon IPC socket path.
  public var socketPath: String
  /// A group whose members may use the socket (mode `0660`), so a root
  /// daemon serves the `meshscale` CLI of an unprivileged user. Nil keeps
  /// it `0600`: owner only.
  public var socketGroup: String?
  /// A full Magic DNS name to enroll under instead of `deviceName.zone`:
  /// `tcs.us-east-1.control-plane.ab3k9`.
  public var dnsName: String?
  /// Endpoints peers elsewhere reach this device's WireGuard port at — a
  /// public address the device can't see on its own interfaces, such as
  /// an EC2 Elastic IP. Local interface addresses are added automatically.
  public var publicEndpoints: [Endpoint]
  /// Resolvers Magic DNS may forward to beyond the enrollment's own
  /// upstreams — the nameservers the host had before the resolver
  /// integration pointed everything at Magic DNS. They are the upstreams
  /// of last resort: an enrollment whose upstreams are empty or wrong must
  /// never cost the host ordinary resolution, because the mesh itself
  /// depends on that resolution for rendezvous.
  public var fallbackUpstreams: [Endpoint] = []
  /// The ACS key authority this device's credentials come from. Present
  /// when the device holds an ACS enrollment (in the state directory):
  /// transport pair keys rotate hourly through the authority, and the
  /// enrollment tells the mesh which ACS device it is so every peer's
  /// broker can pull the pair.
  public var acsAuthorityURL: URL?

  public init(
    stateDir: URL, managementURL: URL, setupKey: String? = nil,
    tcsToken: String? = nil, deviceName: String, listenPort: Int = 0,
    dnsListen: Endpoint = Endpoint(host: "::1", port: 5354),
    socketPath: String = DaemonProtocol.defaultSocketPath,
    socketGroup: String? = nil,
    dnsName: String? = nil, publicEndpoints: [Endpoint] = [],
    acsAuthorityURL: URL? = nil
  ) {
    self.socketGroup = socketGroup
    self.dnsName = dnsName
    self.publicEndpoints = publicEndpoints
    self.stateDir = stateDir
    self.managementURL = managementURL
    self.setupKey = setupKey
    self.tcsToken = tcsToken
    self.deviceName = deviceName
    self.listenPort = listenPort
    self.dnsListen = dnsListen
    self.socketPath = socketPath
    self.acsAuthorityURL = acsAuthorityURL
  }
}

/// The device identity — generated once and reused across enrollments.
struct Identity: Codable {
  var privateKeyBase64: String
  var deviceName: String
}

extension Data {
  /// Hex decoding for small stored secrets — pairing the base64 keys use
  /// on the wire with a file format operators can inspect.
  init?(hexString: String) {
    guard hexString.count % 2 == 0, !hexString.isEmpty else { return nil }
    var bytes = Data()
    bytes.reserveCapacity(hexString.count / 2)
    var index = hexString.startIndex
    while index < hexString.endIndex {
      let next = hexString.index(index, offsetBy: 2)
      guard let byte = UInt8(hexString[index ..< next], radix: 16) else { return nil }
      bytes.append(byte)
      index = next
    }
    self = bytes
  }
}

/// The device's ACS key-authority enrollment, persisted at bootstrap.
/// The device key never leaves the device: pair keys are pulled, everything
/// else derives locally.
struct ACSDeviceState: Codable {
  var device: String
  var user: String
  var organization: String
  var deviceKeyHex: String

  /// The live device client — derivation is local, so this costs nothing.
  func keyDevice(authorityURL: URL) -> ACSKeyDevice? {
    guard let key = Data(hexString: deviceKeyHex) else { return nil }
    return ACSKeyDevice(
      client: ACSKeyClient(baseURL: authorityURL),
      enrollment: KeyDeviceEnrollment(
        device: device, user: user, organization: organization, key: key))
  }
}

/// A completed enrollment, persisted so restarts don't re-enroll.
struct Enrollment: Codable {
  var peerID: PeerID
  var peerToken: String
  var config: ManagementAPI.MeshConfig
}

/// The MeshScale agent: enrolls the device, holds the signal stream,
/// follows the network map, drives the WireGuard engine and runs Magic
/// DNS. One instance per device; the CLI talks to it over the IPC socket.
public actor MeshAgent {
  private let configuration: AgentConfiguration
  private let group: MultiThreadedEventLoopGroup
  private let tunnel: any TunnelDevice
  private let resolver: (any ResolverIntegration)?

  private var identity: Identity?
  private var enrollment: Enrollment?
  /// Our record as the control plane sees it — updated with every map.
  private var selfPeer: Peer?
  /// The peers from the last applied map, for status rendering.
  private var lastPeerList: [Peer] = []
  private var engine: UserspaceWireGuardEngine?
  /// The rotating pair-key broker, when the device holds ACS credentials.
  private var broker: PairKeyBroker?
  private var dnsServer: MagicDNSServer?
  private var nameRegistry: NameRegistry?
  /// The names the system resolver was last checked for.
  private var checkedNames: [String] = []
  private var checkedResolution = false
  private var resolutionHealthy = false
  private var signal: SignalClient?
  private var relay: RelayClient?
  private var mapSerial: UInt64 = 0
  private var up = false
  /// Hello nonces already answered — bounds rendezvous chatter.
  private var seenSignalNonces: [Data] = []
  private var loopTasks: [Task<Void, Never>] = []
  /// The tunnel's packet stream can be iterated once, so one pump runs for
  /// the agent's lifetime and feeds whichever engine is up.
  private var tunnelPump: Task<Void, Never>?
  /// The address and routes the tunnel was last configured with.
  private var tunnelConfiguration: (address: MeshAddress, routes: [IPPrefix])?
  /// The endpoints last reported to the control plane.
  private var reportedEndpoints: [Endpoint] = []
  /// The control socket while ``run()`` serves it.
  private var ipcServer: IPCServer?

  public init(
    configuration: AgentConfiguration, tunnel: any TunnelDevice,
    resolver: (any ResolverIntegration)? = nil
  ) {
    self.configuration = configuration
    self.tunnel = tunnel
    self.resolver = resolver
    group = MultiThreadedEventLoopGroup(numberOfThreads: 2)
  }

  /// Daemon entry point: loads state, enrolls if a credential is
  /// configured, brings the mesh up, then serves IPC until the socket
  /// closes or the process ends.
  public func run() async throws {
    try loadState()
    // Devices boot alongside their control plane, so a first enrollment
    // that can't reach it yet keeps trying instead of giving up.
    var backoff = 1.0
    while enrollment == nil, configuration.setupKey != nil || configuration.tcsToken != nil {
      do {
        try await enroll(
          setupKey: configuration.setupKey, tcsToken: configuration.tcsToken)
      } catch {
        #log(.error, "enrollment failed; retrying", in: "meshscale.agent") {
          "error" => "\(error)"
          "retryInSeconds" => "\(Int(backoff))"
        }
        try await Task.sleep(for: .seconds(backoff))
        backoff = min(backoff * 2, 30)
      }
    }
    // Migration: an enrollment written before the key authority carries
    // no ACS state — neither a completed acs-device.json nor a bootstrap
    // in flight. One forced re-enrollment mints the device in the
    // authority; the public key is stable, so the mesh keeps its identity
    // and the control plane reuses the peer record. The attempt is marked
    // so a control plane too old to mint costs one reshuffle, never a
    // loop — and the mark expires in a day, so a device whose control
    // plane gained the authority since tries again on a later boot.
    if enrollment != nil, configuration.setupKey != nil || configuration.tcsToken != nil {
      let manager = FileManager.default
      let deviceJSON = configuration.stateDir.appending(path: "acs-device.json").path()
      let bootstrapInFlight = configuration.stateDir.appending(path: "acs-bootstrap").path()
      let mark = configuration.stateDir.appending(path: "acs-migration-attempted").path()
      if !manager.fileExists(atPath: deviceJSON), !manager.fileExists(atPath: bootstrapInFlight) {
        var attemptedRecently = false
        do {
          let attributes = try manager.attributesOfItem(atPath: mark)
          if let modified = attributes[.modificationDate] as? Date {
            attemptedRecently = Date().timeIntervalSince(modified) < 24 * 3600
          }
        } catch {
          // No mark — or one that does not read — is the legitimate
          // never-attempted answer, not a failure worth a log line.
        }
        if !attemptedRecently {
          #log(.notice, "enrollment predates the key authority; re-enrolling once to mint the device", in: "meshscale.agent")
          _ = manager.createFile(atPath: mark, contents: Data())
          do {
            try await enroll(
              setupKey: configuration.setupKey, tcsToken: configuration.tcsToken, force: true)
          } catch {
            #log(.error, "migration re-enrollment failed; the mesh stays classical", in: "meshscale.agent") {
              "error" => "\(error)"
            }
          }
        }
      }
    }
    if enrollment != nil {
      // Bring-up is retried with backoff instead of failing once: a daemon
      // that boots before its mesh control plane is reachable must still
      // come up on its own — there is no operator to ask over IPC, and the
      // rendezvous being down at boot time is the normal case during fleet
      // recovery, not an exceptional one.
      Task { [weak self] in
        guard let self else { return }
        var delay: UInt64 = 5
        while !Task.isCancelled {
          do {
            try await self.bringUp()
            return
          } catch {
            #log(.error, "bring-up failed; retrying", in: "meshscale.agent") {
              "error" => "\(error)"
              "retryInSeconds" => "\(delay)"
            }
            // A failed bring-up may leave the engine bound and magic DNS
            // listening; tear the partial state down before retrying so the
            // next attempt starts clean.
            await self.bringDown()
            try? await Task.sleep(nanoseconds: delay * 1_000_000_000)
            delay = min(delay * 2, 300)
          }
        }
      }
    }
    let ipc = IPCServer(path: configuration.socketPath, group: configuration.socketGroup) { [weak self] request in
      guard let self else { return .failure("agent stopped") }
      return await self.handle(request)
    }
    ipcServer = ipc
    defer { ipcServer = nil }
    try await ipc.run(on: group)
  }

  /// Graceful stop — the daemon calls this on SIGTERM: the mesh comes down
  /// (the system resolver goes back to the host's own), then the control
  /// socket closes and its file is removed, so ``run()`` returns and the
  /// next start binds cleanly.
  public func stop() async {
    await bringDown()
    await ipcServer?.close()
  }

  // MARK: - Lifecycle

  /// Connects everything: engine, signal, Magic DNS, the map loop.
  private func bringUp() async throws {
    guard !up else { return }
    guard let enrollment, let identity else {
      throw MeshScaleError.notEnrolled
    }
    let privateKey = try WireGuardPrivateKey(base64: identity.privateKeyBase64)
    let engine = UserspaceWireGuardEngine(
      privateKey: privateKey, tunnel: tunnel,
      eventLoopGroup: group, listenPort: configuration.listenPort)
    self.engine = engine

    // The pair-key broker: when the device carries an ACS enrollment,
    // transport keys rotate hourly through the authority. The broker
    // starts now and learns its peers with the first map.
    if FileManager.default.fileExists(
      atPath: configuration.stateDir.appending(path: "acs-bootstrap").path()) {
      startACSCompletionLoop()
    }
    if let authority = acsAuthority(), let device = loadACSDevice() {
      await activatePairKeyBroker(device, authority: authority)
    }

    let registry = NameRegistry()
    var upstreams = enrollment.config.dns.upstreams.map {
      Endpoint(host: $0, port: 53)
    }
    for fallback in configuration.fallbackUpstreams where !upstreams.contains(fallback) {
      upstreams.append(fallback)
    }
    let dns = MagicDNSServer(registry: registry, upstreams: upstreams)
    try await dns.bind(
      on: group, host: configuration.dnsListen.host,
      port: configuration.dnsListen.port)
    dnsServer = dns
    nameRegistry = registry

    let signal = SignalClient(
      endpoint: try Self.parseEndpoint(enrollment.config.signalURL, what: "signal url"))
    try await signal.connect(
      on: group, peerID: enrollment.peerID, privateKey: privateKey)
    self.signal = signal

    if let relayURL = enrollment.config.relayURL {
      let relay = RelayClient(
        endpoint: try Self.parseEndpoint(relayURL, what: "relay url"))
      try await relay.connect(
        on: group, peerID: enrollment.peerID, privateKey: privateKey)
      self.relay = relay
    }

    up = true
    if tunnelPump == nil {
      let tunnel = self.tunnel
      tunnelPump = Task {
        for await packet in tunnel.packets {
          await self.forwardOutbound(packet)
        }
      }
    }
    loopTasks = [
      Task { await self.superviseEngine(engine) },
      Task { await self.mapLoop() },
      Task { await self.envelopeLoop(signal: signal, privateKey: privateKey) },
      Task { await self.relayLoop() },
      Task { await self.endpointLoop() },
    ]
  }

  /// One outbound packet from the tunnel into the mesh, while it is up.
  private func forwardOutbound(_ packet: Data) async {
    guard up, let engine else { return }
    do {
      try await engine.handleOutbound(packet)
    } catch {
      #log(.debug, "outbound packet dropped", in: "meshscale.agent") { "error" => "\(error)" }
    }
  }

  /// Stops the data plane — `meshscale down`.
  private func bringDown() async {
    for task in loopTasks { task.cancel() }
    loopTasks = []
    let activeBroker = broker
    broker = nil
    let activeEngine = engine
    engine = nil
    await activeBroker?.stop()
    if let signal {
      do { try await signal.close() } catch {
        #log(.notice, "signal close failed", in: "meshscale.agent") { "error" => "\(error)" }
      }
    }
    signal = nil
    if let relay {
      do { try await relay.close() } catch {
        #log(.notice, "relay close failed", in: "meshscale.agent") { "error" => "\(error)" }
      }
    }
    relay = nil
    await activeEngine?.close()
    if let dnsServer {
      do { try await dnsServer.close() } catch {
        #log(.notice, "dns close failed", in: "meshscale.agent") { "error" => "\(error)" }
      }
    }
    dnsServer = nil
    if let resolver { await resolver.release() }
    tunnelConfiguration = nil
    up = false
  }

  /// Engine lifetime — `run` returns when the engine is closed.
  private func superviseEngine(_ engine: UserspaceWireGuardEngine) async {
    do {
      try await engine.run()
    } catch {
      #log(.error, "wireguard engine stopped", in: "meshscale.agent") {
        "error" => "\(error)"
      }
    }
  }

  // MARK: - Loops

  /// Follows the network map forever — long-polls the control plane and
  /// applies each revision to the engine and the DNS registry.
  private func mapLoop() async {
    var backoff = 1.0
    while !Task.isCancelled {
      do {
        let client = try managementClient()
        let response = try await client.networkMap(serial: mapSerial, wait: 30)
        mapSerial = response.serial
        selfPeer = response.`self`
        try await apply(response.map)
        backoff = 1
      } catch is CancellationError {
        return
      } catch MeshScaleError.unauthorized(let reason) {
        if await reenroll(after: reason) {
          // The new peer id and token need a fresh signal and relay session:
          // bring the mesh up again, from a task of its own, as bringing
          // it down cancels this loop.
          Task { await self.restartAfterEnrollment() }
          return
        }
        do {
          try await Task.sleep(for: .seconds(backoff))
        } catch {
          return
        }
        backoff = min(backoff * 2, 60)
      } catch {
        #log(.notice, "map update failed; retrying", in: "meshscale.agent") {
          "error" => "\(error)"
        }
        do {
          try await Task.sleep(for: .seconds(backoff))
        } catch is CancellationError {
          return
        } catch {
          #log(.notice, "map loop sleep failed", in: "meshscale.agent") {
            "error" => "\(error)"
          }
          return
        }
        backoff = min(backoff * 2, 60)
      }
    }
  }

  /// Applies a network map: peers, ACLs, DNS names.
  private func apply(_ map: NetworkMap) async throws {
    defer { checkedResolution = true }
    guard let engine, let enrollment else { return }
    lastPeerList = map.peers
    let peers = map.remotePeers(for: enrollment.peerID).map { peer in
      PeerConfig(
        publicKey: peer.publicKey, address: peer.address,
        extraAllowedIPs: peer.advertisedRoutes, endpoints: peer.endpoints,
        persistentKeepalive: 25)
    }
    try await engine.updatePeers(peers)
    if let broker {
      await broker.updatePeers(map.remotePeers(for: enrollment.peerID))
    }
    await engine.updateACLs(map.acls)
    await nameRegistry?.apply(map)
    try await configureTunnel(map)
    if let resolver, let nameRegistry {
      do {
        try await resolver.route(
          zone: map.dns.zone, names: await nameRegistry.allNames, to: configuration.dnsListen)
      } catch {
        #log(.notice, "resolver routing failed; magic dns still answers directly", in: "meshscale.agent") {
          "error" => "\(error)"
        }
      }
    }
    // Whether the machine's programs reach mesh names: checked whenever
    // the names change, the first time with the resolver configuration.
    if let nameRegistry {
      let names = await nameRegistry.allNames
      // A failed check runs again with the next map until every name resolves.
      if names != checkedNames || !resolutionHealthy {
        checkedNames = names
        if !checkedResolution { SystemResolverCheck.logConfiguration() }
        resolutionHealthy = await SystemResolverCheck.check(names)
      }
    }
  }

  /// Gives the tunnel our mesh address and routes the pool plus every
  /// other peer's advertised prefixes into it, when either changed.
  private func configureTunnel(_ map: NetworkMap) async throws {
    guard let enrollment, let selfPeer else { return }
    var routes = [enrollment.config.pool]
    for peer in map.remotePeers(for: enrollment.peerID) {
      routes.append(contentsOf: peer.advertisedRoutes)
    }
    if let current = tunnelConfiguration, current.address == selfPeer.address, current.routes == routes {
      return
    }
    try await tunnel.configure(address: selfPeer.address, routes: routes)
    tunnelConfiguration = (selfPeer.address, routes)
  }

  /// Reports our endpoint candidates to the control plane whenever they
  /// change: interfaces come and go, and the listen port is only known
  /// once the engine has bound.
  private func endpointLoop() async {
    while !Task.isCancelled {
      let endpoints = await currentEndpoints()
      if !endpoints.isEmpty, endpoints != reportedEndpoints {
        do {
          try await managementClient().updateEndpoints(endpoints)
          reportedEndpoints = endpoints
          #log(.info, "reported endpoints", in: "meshscale.agent") {
            "endpoints" => endpoints.map(\.description).joined(separator: ",")
          }
        } catch {
          #log(.notice, "endpoint report failed; retrying", in: "meshscale.agent") { "error" => "\(error)" }
        }
      }
      do {
        try await Task.sleep(for: .seconds(endpoints == reportedEndpoints ? 30 : 2))
      } catch {
        return
      }
    }
  }

  /// Configured public endpoints, then every local IPv6 address, all on
  /// the WireGuard listen port.
  private func currentEndpoints() async -> [Endpoint] {
    var port = configuration.listenPort
    if port == 0, let engine { port = await engine.localPort }
    guard port != 0 else { return configuration.publicEndpoints }
    let local = LocalAddresses.ipv6(pool: enrollment?.config.pool)
      .map { Endpoint(host: $0, port: port) }
    var endpoints = configuration.publicEndpoints
    for endpoint in local where !endpoints.contains(endpoint) { endpoints.append(endpoint) }
    return endpoints
  }

  /// Sealed rendezvous envelopes → endpoint updates + a hello back.
  private func envelopeLoop(signal: SignalClient, privateKey: WireGuardPrivateKey) async {
    for await envelope in signal.envelopes {
      guard !Task.isCancelled, let enrollment else { return }
      do {
        let payload = try SignalEnvelope.open(envelope, recipient: privateKey)
        try await engine?.updateEndpoints(envelope.from, endpoints: payload.endpoints)
        guard !seenSignalNonces.contains(payload.nonce) else { continue }
        seenSignalNonces.append(payload.nonce)
        if seenSignalNonces.count > 512 { seenSignalNonces.removeFirst(256) }
        let reply = SignalPayload(
          peerID: enrollment.peerID, endpoints: ownEndpoints(),
          nonce: payload.nonce)
        let sealed = try SignalEnvelope.seal(reply, from: privateKey, to: envelope.from)
        try await signal.send(sealed)
      } catch {
        #log(.notice, "signal envelope dropped", in: "meshscale.agent") {
          "error" => "\(error)"
        }
      }
    }
  }

  /// Relayed WireGuard datagrams — the fallback path — feed the engine
  /// with the relay's address as the learned endpoint.
  private func relayLoop() async {
    guard let relay else { return }
    let relayEndpoint = relay.endpointValue
    for await delivery in relay.delivered {
      guard !Task.isCancelled else { return }
      await engine?.receiveDatagram(delivery.data, from: relayEndpoint)
    }
  }

  /// Our endpoint candidates, as last reported to the control plane.
  private func ownEndpoints() -> [Endpoint] {
    reportedEndpoints.isEmpty ? (selfPeer?.endpoints ?? []) : reportedEndpoints
  }

  // MARK: - IPC

  /// The CLI's request surface.
  func handle(_ request: DaemonProtocol.DaemonRequest) async -> DaemonProtocol.DaemonResponse {
    switch request.method {
    case .status:
      return .success(await status())
    case .peers:
      return .success(await peerStatuses())
    case .enroll:
      do {
        try await enroll(
          setupKey: request.params["setupKey"], tcsToken: request.params["tcsToken"],
          name: request.params["name"], force: request.params["force"] == "true")
        try await bringUp()
        return .success(await status())
      } catch {
        return .failure("enroll failed: \(error)")
      }
    case .up:
      do {
        try await bringUp()
        return .success(await status())
      } catch {
        return .failure("up failed: \(error)")
      }
    case .down:
      await bringDown()
      return .success(await status())
    }
  }

  // MARK: - Enrollment

  /// Trades a setup key or TCS token for peer credentials and persists
  /// them. A device belongs to exactly one control plane at a time —
  /// re-enrollment needs `force`, which abandons the previous mesh.
  public func enroll(
    setupKey: String? = nil, tcsToken: String? = nil, name: String? = nil,
    force: Bool = false
  ) async throws {
    guard let identity else { throw MeshScaleError.notEnrolled }
    if enrollment != nil, !force {
      throw MeshScaleError.alreadyEnrolled
    }
    let client = ManagementClient(baseURL: configuration.managementURL)
    let privateKey = try WireGuardPrivateKey(base64: identity.privateKeyBase64)
    let metadata = PeerMetadata(
      platform: Self.platform,
      osVersion: ProcessInfo.processInfo.operatingSystemVersionString,
      hostname: ProcessInfo.processInfo.hostName)
    let response = try await client.enroll(
      setupKey: setupKey, tcsToken: tcsToken,
      name: name ?? identity.deviceName, publicKey: privateKey.publicKey,
      endpoints: configuration.publicEndpoints, metadata: metadata,
      dnsName: configuration.dnsName, acsDevice: loadACSDevice()?.device)
    enrollment = Enrollment(
      peerID: response.peer.id, peerToken: response.peerToken,
      config: response.config)
    selfPeer = response.peer
    try persistState()
    // The key authority's half of enrollment. The bootstrap rides the
    // answer home exactly once — so it is persisted before anything is
    // attempted, and only its successful trade deletes it. A crash or a
    // failed network anywhere in between is retried at the next bring-up,
    // never lost.
    if let bootstrap = response.acsBootstrap, let authority = response.acsAuthority {
      do {
        try bootstrap.write(
          to: configuration.stateDir.appending(path: "acs-bootstrap"),
          atomically: true, encoding: .utf8)
        try authority.write(
          to: configuration.stateDir.appending(path: "acs-authority"),
          atomically: true, encoding: .utf8)
      } catch {
        #log(.error, "acs bootstrap could not persist; rotating keys are off this enrollment", in: "meshscale.agent") {
          "error" => "\(error)"
        }
      }
      startACSCompletionLoop()
    }
    #log(.info, "enrolled", in: "meshscale.agent") {
      "name" => response.peer.meshName(zone: response.config.dns.zone).fqdn
      "address" => response.peer.address.description
    }
  }

  /// The control plane no longer knows this peer's token: its registry
  /// was lost or the peer was removed. Retrying the same token can never
  /// succeed, so the agent enrolls again with the credential it was
  /// configured with, when it has one; the next map brings the mesh back.
  private func reenroll(after reason: String) async -> Bool {
    guard configuration.setupKey != nil || configuration.tcsToken != nil else {
      #log(.error, "the control plane refuses this peer and no enrollment credential is configured", in: "meshscale.agent") {
        "reason" => reason
        "peer" => enrollment?.peerID.description
      }
      return false
    }
    #log(.warning, "the control plane refuses this peer's token; enrolling again", in: "meshscale.agent") {
      "reason" => reason
      "peer" => enrollment?.peerID.description
    }
    do {
      try await enroll(setupKey: configuration.setupKey, tcsToken: configuration.tcsToken, force: true)
      mapSerial = 0
      reportedEndpoints = []
      return true
    } catch {
      #log(.error, "enrolling again failed; retrying", in: "meshscale.agent") { "error" => "\(error)" }
      return false
    }
  }

  /// Brings the mesh down and up again under a new enrollment.
  private func restartAfterEnrollment() async {
    await bringDown()
    do {
      try await bringUp()
      #log(.info, "the mesh is up again under the new enrollment", in: "meshscale.agent") {
        "peer" => enrollment?.peerID.description
      }
    } catch {
      #log(.error, "bringing the mesh up after enrolling again failed", in: "meshscale.agent") { "error" => "\(error)" }
    }
  }

  private func managementClient() throws -> ManagementClient {
    guard let enrollment else { throw MeshScaleError.notEnrolled }
    return ManagementClient(
      baseURL: configuration.managementURL, peerToken: enrollment.peerToken)
  }

  // MARK: - Status

  private func status() async -> AgentStatus {
    AgentStatus(
      up: up, peer: selfPeer,
      meshName: enrolledMeshName(),
      managementURL: configuration.managementURL.absoluteString,
      dnsZone: enrollment?.config.dns.zone ?? "mesh",
      peers: await peerStatuses())
  }

  private func peerStatuses() async -> [PeerStatus] {
    guard let engine, let enrollment else { return [] }
    var statuses: [PeerStatus] = []
    for peer in lastPeerList where peer.id != enrollment.peerID {
      let snapshot = await engine.peerSnapshot(peer.publicKey)
      statuses.append(
        PeerStatus(
          name: peer.name,
          meshName: peer.meshName(zone: enrollment.config.dns.zone).fqdn,
          address: peer.address,
          endpoint: snapshot?.endpoint?.description,
          viaRelay: snapshot?.viaRelay ?? false,
          lastHandshakeAt: snapshot?.lastHandshakeAt,
          bytesSent: snapshot?.bytesSent ?? 0,
          bytesReceived: snapshot?.bytesReceived ?? 0))
    }
    return statuses
  }

  private func enrolledMeshName() -> String? {
    guard let selfPeer, let enrollment else { return nil }
    return selfPeer.meshName(zone: enrollment.config.dns.zone).fqdn
  }

  /// Completion retries until the bootstrap lands or dies trying: the
  /// authority expires bootstraps after an hour, so a device whose first
  /// attempt met an unreachable authority still rotates within the hour —
  /// never silently classical forever.
  private var acsCompletionTask: Task<Void, Never>?

  private func startACSCompletionLoop() {
    // Both enrollment and bring-up can reach here. Cancelling an exchange
    // already on the wire can lose the response to a consumed bootstrap.
    guard acsCompletionTask == nil else { return }
    acsCompletionTask = Task { [weak self] in
      await self?.runACSCompletionLoop()
    }
  }

  private func runACSCompletionLoop() async {
    defer { acsCompletionTask = nil }
    var backoff = 5.0
    let deadline = Date().addingTimeInterval(3300)
    let bootstrap = configuration.stateDir.appending(path: "acs-bootstrap")
    while !Task.isCancelled, Date() < deadline {
      await completeACSEnrollment()
      guard FileManager.default.fileExists(atPath: bootstrap.path()) else { return }
      do {
        try await Task.sleep(for: .seconds(backoff))
      } catch {
        return
      }
      backoff = min(backoff * 2, 300)
    }
  }

  /// Trades a persisted ACS bootstrap for the device key. Runs at
  /// enrollment and at every bring-up while a bootstrap waits: the trade
  /// is one network call, and until it lands the transport stays classical
  /// — never broken, never silently unrotated.
  private func completeACSEnrollment() async {
    let bootstrapPath = configuration.stateDir.appending(path: "acs-bootstrap")
    let authorityPath = configuration.stateDir.appending(path: "acs-authority")
    do {
      let bootstrap = try String(contentsOf: bootstrapPath, encoding: .utf8)
      let authority = try String(contentsOf: authorityPath, encoding: .utf8)
      guard let answered = URL(string: authority) else {
        throw MeshScaleError.malformed("acs authority url is invalid")
      }
      // A configured authority (a fleet machine's own region's control
      // plane, over its private network) wins over the enrollment's answer,
      // which is the public name meant for devices outside the fleet.
      let authorityURL = configuration.acsAuthorityURL ?? answered
      let acsEnrollment = try await ACSKeyClient(baseURL: authorityURL).enroll(bootstrap: bootstrap)
      guard try String(contentsOf: bootstrapPath, encoding: .utf8) == bootstrap else { return }
      let state = ACSDeviceState(
        device: acsEnrollment.device, user: acsEnrollment.user,
        organization: acsEnrollment.organization,
        deviceKeyHex: acsEnrollment.key.map { String(format: "%02x", $0) }.joined())
      try JSONEncoder().encode(state).write(
        to: configuration.stateDir.appending(path: "acs-device.json"), options: .atomic)
      try FileManager.default.removeItem(at: bootstrapPath)
      await activatePairKeyBroker(state, authority: acsAuthority() ?? authorityURL)
      #log(.info, "acs enrollment complete; transport keys rotate hourly", in: "meshscale.agent") {
        "device" => acsEnrollment.device
      }
    } catch {
      #log(.notice, "acs enrollment not yet complete; will retry at the next bring-up", in: "meshscale.agent") {
        "error" => "\(error)"
      }
    }
  }

  /// An enrollment can finish after the engine has already begun following
  /// the map. Give the running engine the pair keys for those known peers.
  private func activatePairKeyBroker(_ state: ACSDeviceState, authority: URL) async {
    guard broker == nil, let engine, let enrollment,
          let device = state.keyDevice(authorityURL: authority) else { return }
    let broker = PairKeyBroker(device: device, engine: engine)
    self.broker = broker
    await broker.start()
    await broker.updatePeers(lastPeerList.filter { $0.id != enrollment.peerID })
  }

  // MARK: - State

  private var identityPath: URL {
    configuration.stateDir.appending(path: "identity.json")
  }
  private var enrollmentPath: URL {
    configuration.stateDir.appending(path: "enrollment.json")
  }

  /// The authority this device's credentials came from: configuration
  /// wins, the enrollment's own answer is the fallback — an agent enrolled
  /// through an ACS-integrated mesh already knows where it belongs.
  private func acsAuthority() -> URL? {
    if let configured = configuration.acsAuthorityURL { return configured }
    let path = configuration.stateDir.appending(path: "acs-authority")
    guard FileManager.default.fileExists(atPath: path.path()) else { return nil }
    do {
      return URL(string: try String(contentsOf: path, encoding: .utf8))
    } catch {
      #log(.error, "acs authority file unreadable; rotating keys are off until it is fixed", in: "meshscale.agent") {
        "error" => "\(error)"
      }
      return nil
    }
  }

  /// The device's ACS enrollment, if it was bootstrapped — `acs-device.json`
  /// in the state directory, written by the enrollment tooling.
  private func loadACSDevice() -> ACSDeviceState? {
    let path = configuration.stateDir.appending(path: "acs-device.json")
    guard FileManager.default.fileExists(atPath: path.path()) else { return nil }
    do {
      return try JSONDecoder().decode(ACSDeviceState.self, from: Data(contentsOf: path))
    } catch {
      #log(.error, "acs device state unreadable; rotating keys are off until it is fixed", in: "meshscale.agent") {
        "error" => "\(error)"
      }
      return nil
    }
  }

  private func loadState() throws {
    try FileManager.default.createDirectory(
      at: configuration.stateDir.resolvingSymlinksInPath(), withIntermediateDirectories: true)
    let fm = FileManager.default
    if fm.fileExists(atPath: identityPath.path()) {
      identity = try JSONDecoder().decode(
        Identity.self, from: Data(contentsOf: identityPath))
    } else {
      let fresh = Identity(
        privateKeyBase64: WireGuardPrivateKey().base64,
        deviceName: configuration.deviceName)
      identity = fresh
      try JSONEncoder().encode(fresh).write(to: identityPath)
    }
    if fm.fileExists(atPath: enrollmentPath.path()) {
      enrollment = try JSONDecoder().decode(
        Enrollment.self, from: Data(contentsOf: enrollmentPath))
    }
  }

  private func persistState() throws {
    guard let enrollment else { return }
    try JSONEncoder().encode(enrollment).write(to: enrollmentPath)
  }

  /// Parses `host:port` or `[ipv6]:port`.
  private static func parseEndpoint(_ text: String, what: String) throws -> Endpoint {
    guard let endpoint = Endpoint(parsing: text) else {
      throw MeshScaleError.malformed("\(what) needs host:port or [ipv6]:port, got \(text)")
    }
    return endpoint
  }

  static let platform: String = {
    #if os(macOS)
    return "macos"
    #elseif os(iOS)
    return "ios"
    #elseif os(tvOS)
    return "tvos"
    #elseif os(Windows)
    return "windows"
    #elseif os(Linux)
    return "linux"
    #else
    return "unknown"
    #endif
  }()
}
