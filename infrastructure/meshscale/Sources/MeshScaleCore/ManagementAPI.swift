import Foundation

/// The REST contract between devices and `meshscale-management`, plus the
/// TCS bridge's view of tcsd. All bodies are JSON.
public enum ManagementAPI {
  /// `POST /v1/enroll` — trade a setup key or TCS bearer token for peer
  /// credentials. Exactly one of `setupKey` / `tcsToken` is required.
  public struct EnrollRequest: Sendable, Codable {
    public var setupKey: String?
    /// A TCS API token; the control plane validates it against tcsd's
    /// `GET /v1/iam/whoami` when the mesh is TCS-gated.
    public var tcsToken: String?
    /// The device's display name — becomes its Magic DNS label.
    public var name: String
    public var publicKey: WireGuardPublicKey
    /// UDP endpoint candidates the device already knows, if any.
    public var endpoints: [Endpoint]
    public var metadata: PeerMetadata
    /// A full Magic DNS name to enroll under instead of `name.zone`
    /// (``MeshName/validatedFQDN(_:)`` rules); unique within the mesh.
    public var dnsName: String?
    /// The enrolling device's id in the ACS key authority. Present when
    /// the device holds one: transport pair keys rotate hourly through
    /// the authority from then on.
    public var acsDevice: String?

    public init(
      setupKey: String? = nil, tcsToken: String? = nil, name: String,
      publicKey: WireGuardPublicKey, endpoints: [Endpoint] = [], metadata: PeerMetadata,
      dnsName: String? = nil, acsDevice: String? = nil
    ) {
      self.setupKey = setupKey
      self.tcsToken = tcsToken
      self.name = name
      self.publicKey = publicKey
      self.endpoints = endpoints
      self.metadata = metadata
      self.dnsName = dnsName
      self.acsDevice = acsDevice
    }
  }

  public struct EnrollResponse: Sendable, Codable {
    public var peer: Peer
    /// Bearer credential the peer uses for subsequent control-plane calls.
    public var peerToken: String
    public var config: MeshConfig
    /// The one-time ACS bootstrap minted for this device, when the mesh is
    /// key-authority integrated: the agent trades it for the device key
    /// locally, and transport keys rotate hourly from then on. `nil` on a
    /// mesh without the authority — the transport stays classical.
    public var acsBootstrap: String?
    /// Where the device completes its ACS enrollment.
    public var acsAuthority: String?

    public init(
      peer: Peer, peerToken: String, config: MeshConfig,
      acsBootstrap: String? = nil, acsAuthority: String? = nil
    ) {
      self.peer = peer
      self.peerToken = peerToken
      self.config = config
      self.acsBootstrap = acsBootstrap
      self.acsAuthority = acsAuthority
    }
  }

  /// Where the agent finds the rest of the control plane.
  public struct MeshConfig: Sendable, Codable {
    public var signalURL: String
    public var relayURL: String?
    public var dns: DNSConfig
    /// The mesh pool, so the agent can install the route.
    public var pool: IPPrefix

    public init(signalURL: String, relayURL: String? = nil, dns: DNSConfig, pool: IPPrefix) {
      self.signalURL = signalURL
      self.relayURL = relayURL
      self.dns = dns
      self.pool = pool
    }
  }

  /// `GET /v1/network-map?serial=` — the caller's last seen serial; the
  /// server responds immediately when the map is newer. Long-poll
  /// semantics: `wait=seconds` asks the server to hold the request until
  /// the serial advances.
  public struct NetworkMapResponse: Sendable, Codable {
    public var serial: UInt64
    public var map: NetworkMap
    /// The caller's own record as the registry sees it.
    public var `self`: Peer

    public init(serial: UInt64, map: NetworkMap, selfPeer: Peer) {
      self.serial = serial
      self.map = map
      self.`self` = selfPeer
    }
  }

  /// `POST /v1/setup-keys` (admin token).
  public struct CreateSetupKeyRequest: Sendable, Codable {
    public var label: String
    public var expiresInSeconds: Int?
    public var uses: Int?

    public init(label: String, expiresInSeconds: Int? = nil, uses: Int? = nil) {
      self.label = label
      self.expiresInSeconds = expiresInSeconds
      self.uses = uses
    }
  }

  public struct SetupKeyResponse: Sendable, Codable {
    public var id: PeerID
    public var key: String

    public init(id: PeerID, key: String) {
      self.id = id
      self.key = key
    }
  }

  /// `POST /v1/routes` — a peer token announces it will forward for these
  /// external prefixes. Used by the TCS edge integration and by devices
  /// sharing a LAN.
  public struct PublishRoutesRequest: Sendable, Codable {
    public var prefixes: [IPPrefix]
    /// `tcs-edge`, `lan`, … recorded on the route for display.
    public var via: String

    public init(prefixes: [IPPrefix], via: String) {
      self.prefixes = prefixes
      self.via = via
    }
  }

  /// `POST /v1/endpoints` — refresh the endpoints the control plane gives
  /// out for this peer.
  public struct UpdateEndpointsRequest: Sendable, Codable {
    public var endpoints: [Endpoint]

    public init(endpoints: [Endpoint]) {
      self.endpoints = endpoints
    }
  }

  /// `POST /v1/federation/offers` — control-plane → control-plane. The
  /// requesting mesh describes itself and proves the request is
  /// permitted: a TCS token the receiver evaluates through tcsd's
  /// `POST /v1/iam/simulate` (`meshscale:Federate` on the receiver's mesh
  /// ARN), or a pre-shared federation secret on meshes not gated by TCS.
  public struct FederationOffer: Sendable, Codable {
    public var mesh: MeshDescriptor
    public var tcsToken: String?
    public var federationSecret: String?

    public init(mesh: MeshDescriptor, tcsToken: String? = nil, federationSecret: String? = nil) {
      self.mesh = mesh
      self.tcsToken = tcsToken
      self.federationSecret = federationSecret
    }
  }

  /// The answer to an accepted offer: the receiving mesh's descriptor and
  /// the bearer credential `GET /v1/federation/map` pulls use.
  public struct FederationGrant: Sendable, Codable {
    public var mesh: MeshDescriptor
    public var federationToken: String

    public init(mesh: MeshDescriptor, federationToken: String) {
      self.mesh = mesh
      self.federationToken = federationToken
    }
  }

  /// `POST /v1/federation/request` (admin token) — ask this control plane
  /// to send an offer to another management server. `tcsToken` is the
  /// caller's TCS credential presented to the remote.
  public struct FederationRequest: Sendable, Codable {
    /// The remote management base URL, e.g. `https://mgmt.example:8081`.
    public var endpoint: String
    public var tcsToken: String?
    public var federationSecret: String?

    public init(endpoint: String, tcsToken: String? = nil, federationSecret: String? = nil) {
      self.endpoint = endpoint
      self.tcsToken = tcsToken
      self.federationSecret = federationSecret
    }
  }

  /// One row of `GET /v1/federation` (admin token): an established link
  /// and how stale our copy of the remote's map is.
  public struct FederationStatus: Sendable, Codable {
    public var mesh: MeshDescriptor
    public var remoteSerial: UInt64
    public var remotePeerCount: Int
    public var lastSyncAt: Date?

    public init(mesh: MeshDescriptor, remoteSerial: UInt64, remotePeerCount: Int, lastSyncAt: Date?) {
      self.mesh = mesh
      self.remoteSerial = remoteSerial
      self.remotePeerCount = remotePeerCount
      self.lastSyncAt = lastSyncAt
    }
  }

  /// `GET /v1/federation/map` — what one federated control plane serves
  /// another. Exports local peers only: re-exporting peers learned from
  /// other meshes would loop maps and poison identity.
  public struct FederationMapResponse: Sendable, Codable {
    public var serial: UInt64
    public var peers: [Peer]
    public var routes: [ExternalRoute]

    public init(serial: UInt64, peers: [Peer], routes: [ExternalRoute]) {
      self.serial = serial
      self.peers = peers
      self.routes = routes
    }
  }

  public struct ErrorBody: Sendable, Codable {
    public var message: String

    public init(message: String) {
      self.message = message
    }
  }
}

/// The shape tcsd's `GET /v1/iam/whoami` returns — decoded tolerantly so
/// the bridge keeps working as tcsd grows fields.
/// What `GET /v1/health` answers.
extension ManagementAPI {
  public struct Health: Sendable, Codable, Equatable {
    public var ok: Bool
    /// The Alight Account service that mints ACS sessions this control
    /// plane accepts on its admin routes; absent when it takes only the
    /// admin token.
    public var alightAccount: String?

    public init(ok: Bool, alightAccount: String? = nil) {
      self.ok = ok
      self.alightAccount = alightAccount
    }
  }
}

public struct TCSWhoAmI: Sendable, Codable {
  /// The caller principal's ARN, e.g. `arn:tcs:iam::acme:user/priam`.
  public var arn: String?
  public var project: String?
  public var subject: String?

  public init(arn: String? = nil, project: String? = nil, subject: String? = nil) {
    self.arn = arn
    self.project = project
    self.subject = subject
  }
}
