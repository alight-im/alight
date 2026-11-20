import Foundation
import KwiftLog
import MeshScaleCore
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The TCS half of MeshScale: when a mesh is gated on Tessera Cloud
/// Services, enrollment can present a TCS API token instead of a setup
/// key, and the bridge validates it against tcsd's
/// `GET /v1/iam/whoami`. A valid token enrolls the device into the mesh
/// the token's project governs — which is also how a TCS-hosted edge or
/// VM becomes a gateway peer publishing ``ExternalRoute``s.
///
/// The second half of the integration — asking tcsd for a publicly
/// reachable tunnel that lands on a mesh peer — is
/// ``TCSExternalTunnelClient`` below: it models the external-route
/// request the `tcs` operator CLI will carry once tcsd grows the
/// `v1/mesh` resource family.
public struct TCSBridge: Sendable {
  /// tcsd's base URL, e.g. `http://tcs.internal:8090`.
  public var address: URL
  /// Optional project constraint — when set, only principals in this
  /// project may enroll through the bridge.
  public var requiredProject: String?
  /// The control plane's own TCS credential — a service-account token
  /// with `iam:SimulatePrincipalPolicy`, used to evaluate federation
  /// requests against principals.
  public var serviceToken: String?

  public init(address: URL, requiredProject: String? = nil, serviceToken: String? = nil) {
    self.address = address
    self.requiredProject = requiredProject
    self.serviceToken = serviceToken
  }

  /// Validates a TCS API token with tcsd. Returns the caller's principal
  /// so enrollment can stamp who the device enrolled as.
  public func authenticate(token: String) async throws -> TCSWhoAmI {
    var request = URLRequest(url: address.appending(path: "v1/iam/whoami"))
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw MeshScaleError.malformed("non-HTTP reply from tcsd")
    }
    guard http.statusCode == 200 else {
      throw MeshScaleError.unauthorized("tcsd rejected the token (\(http.statusCode))")
    }
    let whoami = try JSONDecoder().decode(TCSWhoAmI.self, from: data)
    if let requiredProject, whoami.project != requiredProject {
      throw MeshScaleError.unauthorized(
        "token's project is \(whoami.project ?? "unknown"), need \(requiredProject)")
    }
    return whoami
  }

  /// Whether `requesterToken` may federate with `mesh`. TCS is the
  /// permission source: the token resolves to its principal through
  /// `whoami`, then tcsd's `iam/simulate` evaluates `meshscale:Federate`
  /// on this mesh's ARN. Only an explicit `allow` grants.
  public func federationPermitted(requesterToken: String, mesh: MeshDescriptor) async throws -> Bool {
    let requester = try await authenticate(token: requesterToken)
    guard let arn = requester.arn else {
      throw MeshScaleError.unauthorized("tcs token resolved to no principal arn")
    }
    guard let serviceToken else {
      throw MeshScaleError.unauthorized(
        "federation needs the control plane's TCS service token (TCS_TOKEN)")
    }
    let project = requiredProject ?? "*"
    let resource = "arn:tcs:meshscale::\(project):mesh/\(mesh.id.rawValue)"
    var request = URLRequest(url: address.appending(path: "v1/iam/simulate"))
    request.httpMethod = "POST"
    request.setValue("Bearer \(serviceToken)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
      "principal": arn,
      "action": "meshscale:Federate",
      "resource": resource,
    ])
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
      throw MeshScaleError.malformed("tcsd simulate failed")
    }
    guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
      let decision = object["decision"] as? String
    else {
      throw MeshScaleError.malformed("tcsd simulate reply had no decision")
    }
    if decision != "allow" {
      #log(.notice, "tcs denied federation", in: "meshscale.mgmt") {
        "principal" => arn
        "resource" => resource
        "decision" => decision
      }
    }
    return decision == "allow"
  }
}

/// The model for "reach a mesh device from outside" through TCS: an edge
/// PoP (or a TCS VM enrolled as a peer) forwards a public port at a mesh
/// name. The external route lands as an ``ExternalRoute`` in every
/// network map, so a Mac behind CGNAT becomes reachable at
/// `my-mac.mesh` from anywhere the TCS edge covers.
public struct ExternalTunnel: Sendable, Codable {
  /// The mesh name being exposed, e.g. `priams-macbook.mesh`.
  public var target: MeshName
  /// The externally reachable address:port TCS allocates, e.g. a
  /// `*.tcs-edge.example` listener.
  public var publicEndpoint: Endpoint
  /// The peer carrying the traffic — the TCS edge or VM enrolled as a
  /// mesh gateway.
  public var gatewayPeer: PeerID

  public init(target: MeshName, publicEndpoint: Endpoint, gatewayPeer: PeerID) {
    self.target = target
    self.publicEndpoint = publicEndpoint
    self.gatewayPeer = gatewayPeer
  }
}
