import Foundation
import Hummingbird
import HummingbirdCore
import HummingbirdTLS
import KwiftLog
import MeshScaleCore
import NIOCore
import NIOSSL

/// The control plane: enrollment, network-map distribution (with
/// long-poll semantics), setup-key administration, and the endpoints
/// peers call to refresh their reachability and publish external routes.
///
/// Auth model: `POST /v1/enroll` needs a setup key or a TCS token;
/// everything else takes the peer's bearer token. `POST /v1/setup-keys`
/// takes the admin token.
public struct ManagementService: Sendable {
  public struct Configuration: Sendable {
    public var host: String
    public var port: Int
    /// Root operator credential for admin endpoints.
    public var adminToken: String
    /// Where enrolled peers find the signal and relay servers.
    public var mesh: ManagementAPI.MeshConfig
    /// TCS gating — when set, `tcsToken` enrollments are validated and
    /// federation offers are evaluated through tcsd's `iam/simulate`.
    public var tcsBridge: TCSBridge?
    /// This control plane's federation identity — what it hands partners.
    /// `nil` disables federation entirely.
    public var identity: MeshDescriptor?
    /// Fallback grant credential for meshes not gated by TCS: an offer
    /// whose `federationSecret` matches is accepted. Ignored when a TCS
    /// bridge is configured — TCS decides.
    public var federationSecret: String?
    /// PEM certificate chain and key paths; with both, the API is served
    /// over TLS. Enrollment carries setup keys and TCS tokens, so any
    /// control plane reachable beyond loopback needs them.
    public var tlsCertificate: String?
    public var tlsPrivateKey: String?

    public init(
      host: String = "::", port: Int = 8081, adminToken: String,
      mesh: ManagementAPI.MeshConfig, tcsBridge: TCSBridge? = nil,
      identity: MeshDescriptor? = nil, federationSecret: String? = nil,
      tlsCertificate: String? = nil, tlsPrivateKey: String? = nil
    ) {
      self.tlsCertificate = tlsCertificate
      self.tlsPrivateKey = tlsPrivateKey
      self.host = host
      self.port = port
      self.adminToken = adminToken
      self.mesh = mesh
      self.tcsBridge = tcsBridge
      self.identity = identity
      self.federationSecret = federationSecret
    }
  }

  private let registry: PeerRegistry
  private let federation: FederationRegistry?
  private let federationClient = FederationClient()
  private let configuration: Configuration

  public init(registry: PeerRegistry, configuration: Configuration) {
    self.registry = registry
    self.configuration = configuration
    if let identity = configuration.identity {
      federation = FederationRegistry(local: identity)
    } else {
      federation = nil
    }
  }

  /// Serves until cancelled.
  public func run() async throws {
    let router = Router()

    router.get("v1/health") { _, _ in
      try Self.json(["ok": true])
    }
    router.post("v1/enroll") { request, _ in
      try await self.enroll(request)
    }
    router.get("v1/network-map") { request, _ in
      try await self.networkMap(request)
    }
    router.post("v1/setup-keys") { request, _ in
      try await self.createSetupKey(request)
    }
    router.post("v1/routes") { request, _ in
      try await self.publishRoutes(request)
    }
    router.post("v1/endpoints") { request, _ in
      try await self.updateEndpoints(request)
    }
    router.get("v1/peers") { request, _ in
      try await self.listPeers(request)
    }
    router.post("v1/federation/offers") { request, _ in
      try await self.receiveOffer(request)
    }
    router.get("v1/federation/map") { request, _ in
      try await self.serveFederationMap(request)
    }
    router.post("v1/federation/request") { request, _ in
      try await self.requestFederation(request)
    }
    router.get("v1/federation") { request, _ in
      try await self.listFederations(request)
    }

    let server: HTTPServerBuilder
    if let certificate = configuration.tlsCertificate, let key = configuration.tlsPrivateKey {
      let tls = try TLSConfiguration.makeServerConfiguration(
        certificateChain: NIOSSLCertificate.fromPEMFile(certificate).map { .certificate($0) },
        privateKey: .privateKey(NIOSSLPrivateKey(file: key, format: .pem)))
      server = try .tls(.http1(), tlsConfiguration: tls)
    } else {
      server = .http1()
    }
    let app = Application(
      router: router, server: server,
      configuration: .init(address: .hostname(configuration.host, port: configuration.port)))
    #log(.info, "meshscale management listening", in: "meshscale.mgmt") {
      "address" => "\(configuration.host):\(configuration.port)"
      "tls" => "\(configuration.tlsCertificate != nil)"
    }
    let sync = Task { await self.federationSyncLoop() }
    defer { sync.cancel() }
    try await app.runService()
  }

  // MARK: - Handlers

  private func enroll(_ request: Request) async throws -> Response {
    let body: ManagementAPI.EnrollRequest = try await decode(request)
    var trusted = false
    if let tcsToken = body.tcsToken {
      guard let bridge = configuration.tcsBridge else {
        return try Self.error(.forbidden, "this mesh does not accept TCS tokens")
      }
      do {
        _ = try await bridge.authenticate(token: tcsToken)
      } catch {
        #log(.notice, "tcs enrollment rejected", in: "meshscale.mgmt") {
          "error" => "\(error)"
        }
        return try Self.error(.unauthorized, "tcs token rejected")
      }
      trusted = true
    }
    do {
      let (peer, token) = try await registry.enroll(
        setupKey: body.setupKey, trusted: trusted,
        name: body.name, publicKey: body.publicKey,
        endpoints: body.endpoints, metadata: body.metadata, dnsName: body.dnsName)
      return try Self.json(
        ManagementAPI.EnrollResponse(
          peer: peer, peerToken: token, config: configuration.mesh))
    } catch let error as MeshScaleError {
      if case .unauthorized(let why) = error {
        return try Self.error(.unauthorized, why)
      }
      if case .addressPoolExhausted = error {
        return try Self.error(.init(code: 507), "mesh address pool exhausted")
      }
      if case .conflict(let why) = error {
        return try Self.error(.conflict, why)
      }
      return try Self.error(.badRequest, "\(error)")
    }
  }

  private func networkMap(_ request: Request) async throws -> Response {
    guard let peer = try await authenticatedPeer(request) else {
      return try Self.error(.unauthorized, "bad peer token")
    }
    let known = UInt64(
      request.uri.queryParameters["serial"].map(String.init) ?? "0") ?? 0
    let wait = TimeInterval(
      Int(request.uri.queryParameters["wait"].map(String.init) ?? "0") ?? 0)
    let serial = await registry.waitForSerial(
      beyond: known, timeout: min(wait, 120))
    let result = try await registry.networkMap(for: peer.id)
    return try Self.json(
      ManagementAPI.NetworkMapResponse(
        serial: serial, map: result.map, selfPeer: result.selfPeer))
  }

  private func createSetupKey(_ request: Request) async throws -> Response {
    guard bearerToken(in: request) == configuration.adminToken else {
      return try Self.error(.unauthorized, "admin token required")
    }
    let body: ManagementAPI.CreateSetupKeyRequest = try await decode(request)
    let (key, secret) = await registry.createSetupKey(
      label: body.label, expiresInSeconds: body.expiresInSeconds,
      uses: body.uses)
    return try Self.json(ManagementAPI.SetupKeyResponse(id: key.id, key: secret))
  }

  private func publishRoutes(_ request: Request) async throws -> Response {
    guard let peer = try await authenticatedPeer(request) else {
      return try Self.error(.unauthorized, "bad peer token")
    }
    let body: ManagementAPI.PublishRoutesRequest = try await decode(request)
    await registry.publishRoutes(peer.id, prefixes: body.prefixes)
    return Response(status: .noContent)
  }

  private func updateEndpoints(_ request: Request) async throws -> Response {
    guard let peer = try await authenticatedPeer(request) else {
      return try Self.error(.unauthorized, "bad peer token")
    }
    let body: ManagementAPI.UpdateEndpointsRequest = try await decode(request)
    await registry.updateEndpoints(peer.id, endpoints: body.endpoints)
    return Response(status: .noContent)
  }

  private func listPeers(_ request: Request) async throws -> Response {
    guard bearerToken(in: request) == configuration.adminToken else {
      return try Self.error(.unauthorized, "admin token required")
    }
    return try Self.json(await registry.allPeers())
  }

  // MARK: - Federation

  /// Inbound offer from another control plane. TCS decides when a bridge
  /// is configured; otherwise the shared federation secret gates it.
  private func receiveOffer(_ request: Request) async throws -> Response {
    guard let federation else {
      return try Self.error(.forbidden, "this control plane does not federate")
    }
    let offer: ManagementAPI.FederationOffer = try await decode(request)
    if let bridge = configuration.tcsBridge {
      guard let token = offer.tcsToken else {
        return try Self.error(.unauthorized, "federation needs a TCS token")
      }
      do {
        guard try await bridge.federationPermitted(
          requesterToken: token, mesh: federation.local)
        else {
          return try Self.error(.forbidden, "tcs denied meshscale:Federate")
        }
      } catch let error as MeshScaleError {
        if case .unauthorized(let why) = error {
          return try Self.error(.unauthorized, why)
        }
        return try Self.error(.badRequest, "\(error)")
      }
    } else {
      guard let secret = configuration.federationSecret,
        offer.federationSecret == secret
      else {
        return try Self.error(.unauthorized, "federation secret required")
      }
    }
    do {
      let grant = try await federation.grant(offer.mesh)
      return try Self.json(grant)
    } catch let error as MeshScaleError {
      if case .malformed(let why) = error {
        return try Self.error(.badRequest, why)
      }
      return try Self.error(.badRequest, "\(error)")
    }
  }

  /// A federated partner pulls our enrolled peers — token auth, locals
  /// only.
  private func serveFederationMap(_ request: Request) async throws -> Response {
    guard let federation, let token = bearerToken(in: request),
      await federation.mesh(forToken: token) != nil
    else {
      return try Self.error(.unauthorized, "federation token required")
    }
    return try Self.json(await registry.federationSnapshot())
  }

  /// Admin-triggered outbound federation: send our offer to the remote
  /// and record the grant it returns.
  private func requestFederation(_ request: Request) async throws -> Response {
    guard bearerToken(in: request) == configuration.adminToken else {
      return try Self.error(.unauthorized, "admin token required")
    }
    guard let federation else {
      return try Self.error(.forbidden, "this control plane does not federate")
    }
    let body: ManagementAPI.FederationRequest = try await decode(request)
    do {
      let grant = try await federationClient.sendOffer(
        to: body.endpoint,
        offer: ManagementAPI.FederationOffer(
          mesh: federation.local,
          tcsToken: body.tcsToken,
          federationSecret: body.federationSecret))
      try await federation.validate(grant.mesh)
      await federation.applyGrant(grant)
      return try Self.json(grant.mesh)
    } catch let error as MeshScaleError {
      if case .unauthorized(let why) = error {
        return try Self.error(.unauthorized, why)
      }
      if case .malformed(let why) = error {
        return try Self.error(.badRequest, why)
      }
      return try Self.error(.badRequest, "\(error)")
    }
  }

  private func listFederations(_ request: Request) async throws -> Response {
    guard bearerToken(in: request) == configuration.adminToken else {
      return try Self.error(.unauthorized, "admin token required")
    }
    guard let federation else { return try Self.json([ManagementAPI.FederationStatus]()) }
    let statuses = await federation.allLinks().map {
      ManagementAPI.FederationStatus(
        mesh: $0.mesh, remoteSerial: $0.remoteSerial,
        remotePeerCount: 0, lastSyncAt: $0.lastSyncAt)
    }
    return try Self.json(statuses)
  }

  /// Pulls every linked partner's map on a timer and merges the peers
  /// into the local registry — that's what turns separate control planes
  /// into one massive mesh for enrolled clients.
  private func federationSyncLoop() async {
    guard let federation else { return }
    while !Task.isCancelled {
      for link in await federation.allLinks() {
        do {
          let pulled = try await federationClient.pullMap(
            from: link.mesh.endpoint, token: link.token)
          await registry.applyFederatedPeers(
            meshID: link.mesh.id, peers: pulled.peers)
          await federation.noteSync(link.mesh.id, remoteSerial: pulled.serial)
        } catch is CancellationError {
          return
        } catch {
          #log(.notice, "federation map pull failed", in: "meshscale.mgmt") {
            "mesh" => link.mesh.name
            "error" => "\(error)"
          }
        }
      }
      do {
        try await Task.sleep(for: .seconds(15))
      } catch is CancellationError {
        return
      } catch {
        return
      }
    }
  }

  // MARK: - Helpers

  /// The `Authorization: Bearer` value, if present.
  private func bearerToken(in request: Request) -> String? {
    guard let header = request.headers[.authorization],
      header.hasPrefix("Bearer ")
    else { return nil }
    return String(header.dropFirst("Bearer ".count))
  }

  private func authenticatedPeer(_ request: Request) async throws -> Peer? {
    guard let token = bearerToken(in: request) else { return nil }
    return await registry.peer(forToken: token)
  }

  private func decode<T: Decodable>(_ request: Request, as _: T.Type = T.self) async throws -> T {
    var buffer = try await request.body.collect(upTo: 1 << 20)
    let bytes = buffer.readBytes(length: buffer.readableBytes) ?? []
    do {
      return try JSONDecoder().decode(T.self, from: Data(bytes))
    } catch {
      throw MeshScaleError.malformed("request body: \(error)")
    }
  }

  private static func json(_ value: some Encodable, status: HTTPResponse.Status = .ok) throws -> Response {
    let data = try JSONEncoder().encode(value)
    return Response(
      status: status,
      headers: [.contentType: "application/json"],
      body: .init(byteBuffer: ByteBuffer(bytes: data)))
  }

  private static func error(_ status: HTTPResponse.Status, _ message: String) throws -> Response {
    try json(ManagementAPI.ErrorBody(message: message), status: status)
  }
}
