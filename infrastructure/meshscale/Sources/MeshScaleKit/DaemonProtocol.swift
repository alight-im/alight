import Foundation
import KwiftLog
import MeshScaleCore

/// The IPC protocol between `meshscale` (and console apps) and a running
/// `meshscaled`: newline-delimited JSON on a unix-domain socket. The CLI
/// sends ``DaemonRequest``, the daemon replies ``DaemonResponse``.
public enum DaemonProtocol {
  /// The default socket path — `/var/run` wants root; per-user installs
  /// pick a path under the state directory.
  public static let defaultSocketPath = "/var/run/meshscaled.sock"

  public enum Method: String, Sendable, Codable {
    /// `status` — agent snapshot for the CLI's table.
    case status
    /// `up`/`down` — bring the mesh interface up or down.
    case up, down
    /// `enroll` — begin or redo enrollment. Params: `setupKey`,
    /// `tcsToken`, `name`.
    case enroll
    /// `peers` — live peer session snapshots.
    case peers
  }

  public struct DaemonRequest: Sendable, Codable {
    public var method: Method
    public var params: [String: String]

    public init(_ method: Method, params: [String: String] = [:]) {
      self.method = method
      self.params = params
    }
  }

  public struct DaemonResponse: Sendable, Codable {
    public var ok: Bool
    /// Status payload (JSON-encoded ``AgentStatus``) or an error message.
    public var body: String

    public init(ok: Bool, body: String) {
      self.ok = ok
      self.body = body
    }

    public static func success<T: Encodable>(_ value: T) -> DaemonResponse {
      do {
        let data = try JSONEncoder().encode(value)
        return DaemonResponse(ok: true, body: String(decoding: data, as: UTF8.self))
      } catch {
        return DaemonResponse(ok: false, body: "encode failed: \(error)")
      }
    }

    public static func failure(_ message: String) -> DaemonResponse {
      DaemonResponse(ok: false, body: message)
    }

    /// Decodes a success body's payload — `nil` on a failure body or a
    /// payload that isn't the asked-for shape.
    public func payload<T: Decodable>(as _: T.Type) -> T? {
      guard ok else { return nil }
      do {
        return try JSONDecoder().decode(T.self, from: Data(body.utf8))
      } catch {
        #log(.debug, "daemon payload decode failed", in: "meshscale.kit") {
          "error" => "\(error)"
        }
        return nil
      }
    }
  }
}

/// What `meshscale status` renders: enrollment state plus per-peer
/// session snapshots.
public struct AgentStatus: Sendable, Codable {
  public var up: Bool
  public var peer: Peer?
  /// The mesh FQDN once enrolled, e.g. `priams-macbook.mesh`.
  public var meshName: String?
  public var managementURL: String
  public var dnsZone: String
  public var peers: [PeerStatus]

  public init(
    up: Bool, peer: Peer?, meshName: String?, managementURL: String,
    dnsZone: String, peers: [PeerStatus]
  ) {
    self.up = up
    self.peer = peer
    self.meshName = meshName
    self.managementURL = managementURL
    self.dnsZone = dnsZone
    self.peers = peers
  }
}

/// One peer's live session view.
public struct PeerStatus: Sendable, Codable {
  public var name: String
  public var meshName: String
  public var address: MeshAddress
  public var endpoint: String?
  public var viaRelay: Bool
  public var lastHandshakeAt: Date?
  public var bytesSent: UInt64
  public var bytesReceived: UInt64

  public init(
    name: String, meshName: String, address: MeshAddress,
    endpoint: String?, viaRelay: Bool, lastHandshakeAt: Date?,
    bytesSent: UInt64, bytesReceived: UInt64
  ) {
    self.name = name
    self.meshName = meshName
    self.address = address
    self.endpoint = endpoint
    self.viaRelay = viaRelay
    self.lastHandshakeAt = lastHandshakeAt
    self.bytesSent = bytesSent
    self.bytesReceived = bytesReceived
  }
}
