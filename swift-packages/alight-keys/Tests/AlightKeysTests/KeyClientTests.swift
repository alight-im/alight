import AlightKeys
import AlightKeysClient
import Crypto
import Foundation
#if canImport(FoundationNetworking)
  import FoundationNetworking
#endif
import Testing

private enum RecordingTransportError: Error {
  case malformedRequest
}

/// A URLSession-shaped transport that records each request and answers from
/// the test's scripted authority response.
private actor RecordingKeyTransport: KeyClientSession {
  private let responder: @Sendable (URLRequest) throws -> (Data, Int)
  private(set) var requests: [URLRequest] = []

  init(responder: @escaping @Sendable (URLRequest) throws -> (Data, Int)) {
    self.responder = responder
  }

  func data(for request: URLRequest) async throws -> (Data, URLResponse) {
    requests.append(request)
    let (data, status) = try responder(request)
    guard let url = request.url,
          let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)
    else { throw RecordingTransportError.malformedRequest }
    return (data, response)
  }
}

private let enrollmentKeyBytes = Data((0 ..< 32).map { UInt8($0) })
private let pairKeyBytes = Data((32 ..< 64).map { UInt8($0) })

private func pairAnswer(
  recipient: String,
  first: String,
  second: String,
  hour: UInt64,
  purpose: String,
  responseDevice: String,
  responsePurpose: String,
  plaintext: Data = pairKeyBytes
) throws -> Data {
  struct Answer: Encodable {
    var sealedKey: String
    var hour: String
    var device: String
    var purpose: String
  }
  let channelKey = try KeyHierarchy.hourly(
    key: SymmetricKey(data: enrollmentKeyBytes), purpose: "acs-channel", hour: hour)
  let sealed = try KeySeal.seal(
    plaintext,
    with: channelKey,
    context: "pair-key \(recipient) \(first) \(second) \(hour) \(purpose)")
  return try JSONEncoder().encode(Answer(
    sealedKey: sealed.base64EncodedString(),
    hour: String(hour),
    device: responseDevice,
    purpose: responsePurpose))
}

private func enrolledDevice(transport: RecordingKeyTransport) throws -> ACSKeyDevice {
  let client = ACSKeyClient(
    baseURL: try #require(URL(string: "https://keys.example.test")),
    session: transport)
  return client.device(KeyDeviceEnrollment(
    device: "d-a", user: "u-1", organization: "o-1", key: enrollmentKeyBytes))
}

@Suite("key client")
struct KeyClientTests {
  @Test func enrollmentOpensTheSealedDeviceKey() async throws {
    let bootstrap = "bootstrap-secret"
    let sealingKey = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: Data(bootstrap.utf8)),
      salt: Data(), info: Data("alight-keys enrollment".utf8), outputByteCount: 32)
    let sealed = try KeySeal.seal(enrollmentKeyBytes, with: sealingKey, context: "device-key d-a")
    struct Answer: Encodable {
      var device: String
      var user: String
      var organization: String
      var sealedKey: String
    }
    let payload = try JSONEncoder().encode(Answer(
      device: "d-a", user: "u-1", organization: "o-1", sealedKey: sealed.base64EncodedString()))
    let transport = RecordingKeyTransport { _ in (payload, 200) }
    let client = ACSKeyClient(
      baseURL: try #require(URL(string: "https://keys.example.test")),
      session: transport)

    let enrollment = try await client.enroll(bootstrap: bootstrap)

    #expect(enrollment.key == enrollmentKeyBytes)
  }

  @Test func enrollmentRefusesKeyMaterialThatIsNot256Bits() async throws {
    let bootstrap = "bootstrap-secret"
    let sealingKey = HKDF<SHA256>.deriveKey(
      inputKeyMaterial: SymmetricKey(data: Data(bootstrap.utf8)),
      salt: Data(), info: Data("alight-keys enrollment".utf8), outputByteCount: 32)
    let shortKey = Data((0 ..< 16).map { UInt8($0) })
    let sealed = try KeySeal.seal(shortKey, with: sealingKey, context: "device-key d-a")
    struct Answer: Encodable {
      var device: String
      var user: String
      var organization: String
      var sealedKey: String
    }
    let payload = try JSONEncoder().encode(Answer(
      device: "d-a", user: "u-1", organization: "o-1", sealedKey: sealed.base64EncodedString()))
    let transport = RecordingKeyTransport { _ in (payload, 200) }
    let client = ACSKeyClient(
      baseURL: try #require(URL(string: "https://keys.example.test")),
      session: transport)

    await #expect(throws: KeyClientError.self) {
      _ = try await client.enroll(bootstrap: bootstrap)
    }
  }

  @Test func pairKeyOpensTheAnswerForTheRequestedPair() async throws {
    let purpose = "meshscale-transport"
    let hour = KeyHierarchy.epochHour() + 1
    let payload = try pairAnswer(
      recipient: "d-a", first: "d-a", second: "d-b", hour: hour, purpose: purpose,
      responseDevice: "d-b", responsePurpose: purpose)
    let transport = RecordingKeyTransport { _ in (payload, 200) }
    let device = try enrolledDevice(transport: transport)

    let pair = try await device.pairKey(with: "d-b", purpose: purpose, hour: hour)

    #expect(pair == PairKey(
      device: "d-a", device: "d-b", key: SymmetricKey(data: pairKeyBytes), hour: hour))
  }

  @Test func pairKeyRequestIsSignedWithTheHourlyChannelKey() async throws {
    let purpose = "meshscale-transport"
    let hour = KeyHierarchy.epochHour() + 1
    let payload = try pairAnswer(
      recipient: "d-a", first: "d-a", second: "d-b", hour: hour, purpose: purpose,
      responseDevice: "d-b", responsePurpose: purpose)
    let transport = RecordingKeyTransport { _ in (payload, 200) }
    let device = try enrolledDevice(transport: transport)
    _ = try await device.pairKey(with: "d-b", purpose: purpose, hour: hour)

    let request = try #require(await transport.requests.first)
    let body = try #require(request.httpBody)
    let signingHour = try #require(request.value(forHTTPHeaderField: "x-acs-hour"))
    let nonce = try #require(request.value(forHTTPHeaderField: "x-acs-nonce"))
    let signingHourNumber = try #require(UInt64(signingHour))
    var message = Data()
    for field in ["POST", "v1/keys/pairs", signingHour, nonce] {
      message.append(contentsOf: field.utf8)
      message.append(0)
    }
    message.append(contentsOf: SHA256.hash(data: body))
    let key = try KeyHierarchy.hourly(
      key: SymmetricKey(data: enrollmentKeyBytes), purpose: "acs-channel", hour: signingHourNumber)
    let mac = Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
      .map { String(format: "%02x", $0) }.joined()

    #expect(request.value(forHTTPHeaderField: "x-acs-mac") == mac)
  }

  @Test func pairKeyRefusesAnAnswerForAnotherDevice() async throws {
    let purpose = "meshscale-transport"
    let hour = KeyHierarchy.epochHour() + 1
    let payload = try pairAnswer(
      recipient: "d-a", first: "d-a", second: "d-b", hour: hour, purpose: purpose,
      responseDevice: "d-c", responsePurpose: purpose)
    let transport = RecordingKeyTransport { _ in (payload, 200) }
    let device = try enrolledDevice(transport: transport)

    await #expect(throws: KeyClientError.self) {
      _ = try await device.pairKey(with: "d-b", purpose: purpose, hour: hour)
    }
  }

  @Test func pairKeyRefusesAnAnswerForAnotherPurpose() async throws {
    let purpose = "meshscale-transport"
    let hour = KeyHierarchy.epochHour() + 1
    let payload = try pairAnswer(
      recipient: "d-a", first: "d-a", second: "d-b", hour: hour, purpose: purpose,
      responseDevice: "d-b", responsePurpose: "another-purpose")
    let transport = RecordingKeyTransport { _ in (payload, 200) }
    let device = try enrolledDevice(transport: transport)

    await #expect(throws: KeyClientError.self) {
      _ = try await device.pairKey(with: "d-b", purpose: purpose, hour: hour)
    }
  }

  @Test func pairKeyRefusesAnAnswerForAnotherHourThanRequested() async throws {
    let purpose = "meshscale-transport"
    let hour = KeyHierarchy.epochHour() + 1
    let payload = try pairAnswer(
      recipient: "d-a", first: "d-a", second: "d-b", hour: hour + 1, purpose: purpose,
      responseDevice: "d-b", responsePurpose: purpose)
    let transport = RecordingKeyTransport { _ in (payload, 200) }
    let device = try enrolledDevice(transport: transport)

    await #expect(throws: KeyClientError.self) {
      _ = try await device.pairKey(with: "d-b", purpose: purpose, hour: hour)
    }
  }

  @Test func pairKeyRefusesKeyMaterialThatIsNot256Bits() async throws {
    let purpose = "meshscale-transport"
    let hour = KeyHierarchy.epochHour() + 1
    let payload = try pairAnswer(
      recipient: "d-a", first: "d-a", second: "d-b", hour: hour, purpose: purpose,
      responseDevice: "d-b", responsePurpose: purpose, plaintext: Data((0 ..< 16).map { UInt8($0) }))
    let transport = RecordingKeyTransport { _ in (payload, 200) }
    let device = try enrolledDevice(transport: transport)

    await #expect(throws: KeyClientError.self) {
      _ = try await device.pairKey(with: "d-b", purpose: purpose, hour: hour)
    }
  }
}
