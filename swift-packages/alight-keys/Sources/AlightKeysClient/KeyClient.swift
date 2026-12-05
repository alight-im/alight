import AlightKeys
import Crypto
import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif

/// Error surface for key-client calls.
public struct KeyClientError: Error, Sendable, CustomStringConvertible {
  public var status: Int
  public var code: String
  public var message: String

  public var description: String { "\(status) \(code): \(message)" }

  public init(status: Int, code: String, message: String) {
    self.status = status
    self.code = code
    self.message = message
  }
}

/// A URLSession-shaped seam so tests can stub the transport.
public protocol KeyClientSession: Sendable {
  func data(for request: URLRequest) async throws -> (Data, URLResponse)
}

/// The system transport: URLSession behind the seam. An explicit wrapper
/// rather than a retroactive conformance — corelibs-foundation's
/// URLSession does not match the protocol's witness shape on Linux, so
/// the conformance is written out and portable everywhere.
public struct URLSessionKeyTransport: KeyClientSession {
  public init() {}

  public func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    try await URLSession.shared.data(for: request)
  }
}

/// What enrollment produces: the device's identity and its key. The caller
/// persists this — keychain, secure enclave, a config file with tight
/// permissions, whatever the platform's secret store is — and never sends
/// it anywhere again. Every key the device uses after enrollment is
/// derived locally from `key`; nothing key-shaped crosses the wire twice.
public struct KeyDeviceEnrollment: Codable, Sendable {
  public var device: String
  public var user: String
  public var organization: String
  /// The raw device key, 32 bytes. This is the crown jewel of the device:
  /// anyone holding it derives every channel key the device ever uses.
  public var key: Data

  public init(device: String, user: String, organization: String, key: Data) {
    self.device = device
    self.user = user
    self.organization = organization
    self.key = key
  }
}

/// The device side of the ACS key authority.
///
/// The authority's half derives everything from the hierarchy root; the
/// device's half derives everything from its one device key. Rotation is
/// free because both sides compute the same hourly keys independently —
/// the only exchanges that ever happen are the one-time enrollment and
/// pair-key brokering, and both seal their key material under keys that
/// never crossed any wire.
public struct ACSKeyClient: Sendable {
  public var baseURL: URL
  /// Injected for tests; defaults to `URLSession.shared`.
  public var session: any KeyClientSession

  public init(baseURL: URL, session: any KeyClientSession = URLSessionKeyTransport()) {
    self.baseURL = baseURL
    self.session = session
  }

  /// The one-time bootstrap exchange: trade the secret an operator minted
  /// for the device key. The answer travels sealed under a key derived
  /// from the bootstrap itself, so a harvester recording this exchange —
  /// inside TLS or out — holds ciphertext under a key that never crossed
  /// any wire. The bootstrap dies here; it enrolls no one twice.
  public func enroll(bootstrap: String) async throws -> KeyDeviceEnrollment {
    struct EnrollBody: Encodable { var bootstrap: String }
    struct EnrollResponse: Decodable {
      var device: String
      var user: String
      var organization: String
      var sealedKey: String
    }
    let body = try JSONEncoder().encode(EnrollBody(bootstrap: bootstrap))
    let (data, _) = try await send(request("POST", "v1/keys/devices/enroll", body: body))
    let response = try JSONDecoder().decode(EnrollResponse.self, from: data)
    guard let sealed = Data(base64Encoded: response.sealedKey) else {
      throw KeyClientError(status: 0, code: "decode", message: "the enrollment answer's sealed key is not base64")
    }
    let sealingKey = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: Data(bootstrap.utf8)),
      salt: Data(), info: Data("alight-keys enrollment".utf8), outputByteCount: 32)
    let key = try KeySeal.open(
      sealed, with: sealingKey, context: "device-key \(response.device)")
    guard key.count == 32 else {
      throw KeyClientError(status: 0, code: "decode", message: "the enrolled device key is not 256 bits")
    }
    return KeyDeviceEnrollment(
      device: response.device, user: response.user,
      organization: response.organization, key: key)
  }

  /// The client of one enrolled device. Cheap to make — derivations are
  /// microseconds and nothing is cached but the enrollment itself.
  public func device(_ enrollment: KeyDeviceEnrollment) -> ACSKeyDevice {
    ACSKeyDevice(client: self, enrollment: enrollment)
  }

  // MARK: - Transport

  func request(_ method: String, _ path: String, body: Data?, headers: [String: String] = [:]) throws -> URLRequest {
    guard let url = URL(string: path, relativeTo: baseURL) else {
      throw KeyClientError(status: 0, code: "url", message: "invalid path \(path)")
    }
    var request = URLRequest(url: url)
    request.httpMethod = method
    for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "content-type")
    }
    return request
  }

  func send(_ request: URLRequest) async throws -> (Data, Int) {
    let (data, response) = try await session.data(for: request)
    let status = (response as? HTTPURLResponse)?.statusCode ?? 0
    guard (200 ..< 300).contains(status) else {
      struct ErrorBody: Decodable { struct Inner: Decodable { var code: String; var message: String }; var error: Inner }
      var parsed: ErrorBody?
      do {
        parsed = try JSONDecoder().decode(ErrorBody.self, from: data)
      } catch {
        // A non-JSON failure body is still the authority's failure text, not a
        // decoding problem to hide behind the transport error.
        parsed = nil
      }
      if let parsed {
        throw KeyClientError(status: status, code: parsed.error.code, message: parsed.error.message)
      }
      throw KeyClientError(status: status, code: "http", message: String(data: data, encoding: .utf8) ?? "request failed")
    }
    return (data, status)
  }
}

/// One enrolled device's operations. Everything a device does after
/// enrollment is either local derivation (free, offline, instant) or a
/// signed request proving key possession — never a bearer token, so a
/// recording of the device's traffic opens nothing.
public struct ACSKeyDevice: Sendable {
  public var client: ACSKeyClient
  public var enrollment: KeyDeviceEnrollment

  public init(client: ACSKeyClient, enrollment: KeyDeviceEnrollment) {
    self.client = client
    self.enrollment = enrollment
  }

  public var deviceKey: SymmetricKey { SymmetricKey(data: enrollment.key) }

  /// The channel key this device authenticates and receives with at
  /// `hour` — the same derivation the authority computes, recomputed
  /// locally for nothing.
  public func channelKey(hour: UInt64) throws -> SymmetricKey {
    try KeyHierarchy.hourly(key: deviceKey, purpose: "acs-channel", hour: hour)
  }

  /// An hourly key for any purpose. Mesh transport, sync authentication —
  /// every consumer of the hierarchy derives its own purpose locally;
  /// compromise of one purpose's keys never reaches another's.
  public func hourlyKey(purpose: String, hour: UInt64) throws -> SymmetricKey {
    try KeyHierarchy.hourly(key: deviceKey, purpose: purpose, hour: hour)
  }

  /// The signature headers a device-authenticated request carries,
  /// mirroring the authority's verification exactly: method, path, hour,
  /// nonce and the body hash, NUL-separated, HMACed under this hour's
  /// channel key.
  public func sign(method: String, path: String, body: Data, hour: UInt64, nonce: String) throws -> [String: String] {
    var message = Data()
    for field in [method, path, String(hour), nonce] {
      message.append(contentsOf: field.utf8)
      message.append(0)
    }
    message.append(contentsOf: SHA256.hash(data: body))
    let key = try channelKey(hour: hour)
    let mac = Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
    return [
      "x-acs-device": enrollment.device,
      "x-acs-hour": String(hour),
      "x-acs-nonce": nonce,
      "x-acs-mac": mac.map { String(format: "%02x", $0) }.joined(),
    ]
  }

  /// Ask the authority for the key this device shares with another, for
  /// one purpose. `hour` is the key's hour: the current one, or the next —
  /// rotation pre-distributes the next hour's key so the boundary never
  /// waits on a round trip. The answer is sealed under this device's
  /// channel key — the other end pulls its own envelope — so the pair key
  /// itself never travels open even inside the control plane. The answer is
  /// accepted only for the device, purpose and explicitly requested hour it
  /// names; key material must be 256 bits before it enters the hierarchy.
  public func pairKey(with other: String, purpose: String, hour targetHour: UInt64? = nil) async throws -> PairKey {
    struct PairBody: Encodable { var device: String; var purpose: String; var hour: String? }
    struct PairResponse: Decodable {
      var sealedKey: String
      var hour: String
      var device: String
      var purpose: String
    }
    let hour = KeyHierarchy.epochHour()
    let body = try JSONEncoder().encode(
      PairBody(device: other, purpose: purpose, hour: targetHour.map(String.init)))
    let path = "v1/keys/pairs"
    let nonce = UUID().uuidString
    let headers = try sign(method: "POST", path: path, body: body, hour: hour, nonce: nonce)
    let (data, _) = try await client.send(client.request("POST", path, body: body, headers: headers))
    let response = try JSONDecoder().decode(PairResponse.self, from: data)
    guard let sealed = Data(base64Encoded: response.sealedKey),
          let answerHour = UInt64(response.hour)
    else {
      throw KeyClientError(status: 0, code: "decode", message: "the pair answer is malformed")
    }
    guard response.device == other, response.purpose == purpose else {
      throw KeyClientError(status: 0, code: "mismatch", message: "the pair answer names another device or purpose")
    }
    if let targetHour, answerHour != targetHour {
      throw KeyClientError(status: 0, code: "mismatch", message: "the pair answer names another hour than requested")
    }
    let ordered = [enrollment.device, other].sorted()
    let key = try KeySeal.open(
      sealed, with: channelKey(hour: answerHour),
      context: "pair-key \(enrollment.device) \(ordered[0]) \(ordered[1]) \(answerHour) \(purpose)")
    guard key.count == 32 else {
      throw KeyClientError(status: 0, code: "decode", message: "the pair key is not 256 bits")
    }
    return PairKey(
      device: enrollment.device, device: other,
      key: SymmetricKey(data: key), hour: answerHour)
  }
}
