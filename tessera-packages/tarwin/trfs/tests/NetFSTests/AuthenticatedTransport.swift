@testable import TarwinNetFS
import XCTest

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// A scriptable exact-byte stream used to test record protection without
/// stubbing the cryptographic or framing layer.
private final class MemoryByteTransport: NinePByteTransport {
  var incoming: [UInt8] = []
  var outgoing: [UInt8] = []
  var failWrites = false

  func writeAll(_ bytes: [UInt8]) -> Bool {
    guard !failWrites else { return false }
    outgoing += bytes
    return true
  }

  func readAll(_ count: Int) -> [UInt8]? {
    guard incoming.count >= count else { return nil }
    let result = Array(incoming.prefix(count))
    incoming.removeFirst(count)
    return result
  }
}

/// A synchronous loopback pair. Each write appends to the other endpoint's
/// input; this models an ordered reliable stream without hiding corruption
/// because tests can mutate the bytes in flight between the endpoints.
private final class LoopbackByteTransport: NinePByteTransport {
  var peer: LoopbackByteTransport?
  var input: [UInt8] = []

  func writeAll(_ bytes: [UInt8]) -> Bool {
    guard let peer else { return false }
    peer.input += bytes
    return true
  }

  func readAll(_ count: Int) -> [UInt8]? {
    guard input.count >= count else { return nil }
    let result = Array(input.prefix(count))
    input.removeFirst(count)
    return result
  }
}

/// The server half of the secure loopback. Requests arrive encrypted on the
/// wire endpoint, are opened by the server transport, are fed as plaintext
/// wire frames to the independent fake server, and its plaintext replies are
/// sealed back toward the client. This is deliberately test machinery: the
/// production server composition owns endpoint acceptance and key agreement.
private final class SecureFakeNinePServerTransport: NinePByteTransport {
  private let wireToServer: LoopbackByteTransport
  private let wireFromServer: LoopbackByteTransport
  private let serverSecure: NinePAuthenticatedTransport
  private let plaintextServer: FakeNinePServerTransport

  init?(
    wireToServer: LoopbackByteTransport, wireFromServer: LoopbackByteTransport,
    secrets: NinePSecureChannelSecrets, plaintextServer: FakeNinePServerTransport
  ) {
    self.wireToServer = wireToServer
    self.wireFromServer = wireFromServer
    self.plaintextServer = plaintextServer
    guard let secure = NinePAuthenticatedTransport(
      wrapping: ServerWireEndpoint(toClient: wireFromServer, fromClient: wireToServer),
      role: .server, secrets: secrets)
    else { return nil }
    serverSecure = secure
  }

  /// Pull every complete encrypted request record currently in flight. The
  /// fake server is synchronous, so one decrypted plaintext request frame is
  /// enough to produce its complete plaintext reply frame.
  private func pump() {
    while wireToServer.input.count >= 4 {
      let length = Int(UInt32(wireToServer.input[0]) | UInt32(wireToServer.input[1]) << 8
        | UInt32(wireToServer.input[2]) << 16 | UInt32(wireToServer.input[3]) << 24)
      guard wireToServer.input.count >= 4 + length + 16 else { return }
      guard let record = serverSecure.readAll(length),
        plaintextServer.writeAll(record)
      else { return }
      // FakeNinePServerTransport queues an entire frame for each request.
      // Read its four-byte length then the rest and seal that exact plaintext.
      var plaintextReply: [UInt8] = []
      var missing = 4
      while missing != 0 {
        // The plaintext server is internal to the test and always has its
        // whole synchronous reply available after writeAll.
        guard let piece = plaintextServer.readAll(missing) else { return }
        plaintextReply += piece
        if plaintextReply.count == 4 {
          missing = Int(NinePWire.readU32(plaintextReply, 0)) - 4
        } else {
          missing = 0
        }
      }
      _ = serverSecure.writeAll(plaintextReply)
    }
  }

  func writeAll(_ bytes: [UInt8]) -> Bool {
    // `bytes` are already ciphertext because the client secure transport owns
    // the other endpoint of this wire. Put them in the server input and pump
    // every complete request/response pair now.
    wireToServer.input += bytes
    pump()
    return true
  }

  func readAll(_ count: Int) -> [UInt8]? {
    guard wireFromServer.input.count >= count else { return nil }
    let result = Array(wireFromServer.input.prefix(count))
    wireFromServer.input.removeFirst(count)
    return result
  }

  private final class ServerWireEndpoint: NinePByteTransport {
    let toClient: LoopbackByteTransport
    let fromClient: LoopbackByteTransport
    init(toClient: LoopbackByteTransport, fromClient: LoopbackByteTransport) {
      self.toClient = toClient
      self.fromClient = fromClient
    }
    func writeAll(_ bytes: [UInt8]) -> Bool {
      toClient.input += bytes
      return true
    }
    func readAll(_ count: Int) -> [UInt8]? {
      guard fromClient.input.count >= count else { return nil }
      let result = Array(fromClient.input.prefix(count))
      fromClient.input.removeFirst(count)
      return result
    }
  }
}

final class NinePChaCha20Poly1305Tests: XCTestCase {
  /// RFC 8439 section 2.8.2 is the interoperability contract for the AEAD
  /// primitive: one independent worked example covering encryption, the
  /// Poly1305 one-time key derivation, associated-data padding and the tag.
  func testRFC8439AEADWorkedExample() throws {
    let key = (0x80...0x9f).map { UInt8($0) }
    let nonce: [UInt8] = [0x07, 0x00, 0x00, 0x00, 0x40, 0x41, 0x42, 0x43, 0x44, 0x45, 0x46, 0x47]
    let aad: [UInt8] = [0x50, 0x51, 0x52, 0x53, 0xc0, 0xc1, 0xc2, 0xc3, 0xc4, 0xc5, 0xc6, 0xc7]
    let plaintext = Array(
      "Ladies and Gentlemen of the class of '99: If I could offer you only one tip for the future, sunscreen would be it."
        .utf8)
    let expectedCiphertext: [UInt8] = [
      0xd3, 0x1a, 0x8d, 0x34, 0x64, 0x8e, 0x60, 0xdb, 0x7b, 0x86, 0xaf, 0xbc, 0x53, 0xef, 0x7e, 0xc2,
      0xa4, 0xad, 0xed, 0x51, 0x29, 0x6e, 0x08, 0xfe, 0xa9, 0xe2, 0xb5, 0xa7, 0x36, 0xee, 0x62, 0xd6,
      0x3d, 0xbe, 0xa4, 0x5e, 0x8c, 0xa9, 0x67, 0x12, 0x82, 0xfa, 0xfb, 0x69, 0xda, 0x92, 0x72, 0x8b,
      0x1a, 0x71, 0xde, 0x0a, 0x9e, 0x06, 0x0b, 0x29, 0x05, 0xd6, 0xa5, 0xb6, 0x7e, 0xcd, 0x3b, 0x36,
      0x92, 0xdd, 0xbd, 0x7f, 0x2d, 0x77, 0x8b, 0x8c, 0x98, 0x03, 0xae, 0xe3, 0x28, 0x09, 0x1b, 0x58,
      0xfa, 0xb3, 0x24, 0xe4, 0xfa, 0xd6, 0x75, 0x94, 0x55, 0x85, 0x80, 0x8b, 0x48, 0x31, 0xd7, 0xbc,
      0x3f, 0xf4, 0xde, 0xf0, 0x8e, 0x4b, 0x7a, 0x9d, 0xe5, 0x76, 0xd2, 0x65, 0x86, 0xce, 0xc6, 0x4b,
      0x61, 0x16,
    ]
    let expectedTag: [UInt8] = [
      0x1a, 0xe1, 0x0b, 0x59, 0x4f, 0x09, 0xe2, 0x6a, 0x7e, 0x90, 0x2e, 0xcb, 0xd0, 0x60, 0x06, 0x91,
    ]

    let sealed = try XCTUnwrap(NinePChaCha20Poly1305.seal(
      key: key, nonce: nonce, aad: aad, plaintext: plaintext))
    XCTAssertEqual(sealed.ciphertext, expectedCiphertext)
    XCTAssertEqual(sealed.tag, expectedTag)
    XCTAssertEqual(
      NinePChaCha20Poly1305.open(
        key: key, nonce: nonce, aad: aad, ciphertext: sealed.ciphertext, tag: sealed.tag),
      plaintext)
  }

  /// RFC 8439 section 2.5.2 independently pins Poly1305 over a message whose
  /// length is not a multiple of sixteen, exercising the partial-block bit.
  func testRFC8439Poly1305WorkedExample() throws {
    let key: [UInt8] = [
      0x85, 0xd6, 0xbe, 0x78, 0x57, 0x55, 0x6d, 0x33, 0x7f, 0x44, 0x52, 0xfe, 0x42, 0xd5, 0x06, 0xa8,
      0x01, 0x03, 0x80, 0x8a, 0xfb, 0x0d, 0xb2, 0xfd, 0x4a, 0xbf, 0xf6, 0xaf, 0x41, 0x49, 0xf5, 0x1b,
    ]
    let tag = try XCTUnwrap(NinePChaCha20Poly1305.poly1305(
      key: key, message: Array("Cryptographic Forum Research Group".utf8)))
    XCTAssertEqual(tag, [
      0xa8, 0x06, 0x1d, 0xc1, 0x30, 0x51, 0x36, 0xc6, 0xc2, 0x2b, 0x8b, 0xaf, 0x0c, 0x01, 0x27, 0xa9,
    ])
  }
}

final class NinePAuthenticatedTransportBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  /// Record protection must cost the plaintext bytes it moves, never the
  /// number of records already carried by the session. Sequence arithmetic,
  /// buffering and authentication all have fixed cost per record.
  func testProtectedRoundTripCostDoesNotGrowWithSessionHistory() throws {
    let clientWire = LoopbackByteTransport()
    let serverWire = LoopbackByteTransport()
    clientWire.peer = serverWire
    serverWire.peer = clientWire
    let secrets = NinePSecureChannelSecrets(
      clientToServerKey: (0..<32).map { UInt8($0) },
      serverToClientKey: (0..<32).map { UInt8(0x80 + $0) },
      channelBinding: (0..<32).map { UInt8(0x40 + $0) })!
    let client = try XCTUnwrap(NinePAuthenticatedTransport(
      wrapping: clientWire, role: .client, secrets: secrets, maximumRecordBytes: 256))
    let server = try XCTUnwrap(NinePAuthenticatedTransport(
      wrapping: serverWire, role: .server, secrets: secrets, maximumRecordBytes: 256))
    let payload = (0..<511).map { UInt8(truncatingIfNeeded: $0 * 5 + 1) }
    let iterations = 2_000
    let batch = 200
    var batchTimes: [UInt64] = []
    var checksum = UInt64(0)
    var failed = false
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      if !client.writeAll(payload) { failed = true }
      guard let answer = server.readAll(payload.count) else {
        failed = true
        break
      }
      checksum &+= UInt64(answer[iteration % answer.count])
      if answer != payload { failed = true }
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertFalse(failed)
    XCTAssertNotEqual(checksum, 0)
    XCTAssertEqual(batchTimes.count, iterations / batch)
    let window = max(1, batchTimes.count / 4)
    let first = try XCTUnwrap(batchTimes.prefix(window).min())
    let last = try XCTUnwrap(batchTimes.suffix(window).min())
    if let finalBatch = batchTimes.last {
      print("9P authenticated round trip: \(Double(finalBatch) / Double(batch)) ns per operation in the final batch")
    }
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "protected round-trip cost grew from \(first) to \(last) ns per batch over \(iterations) operations")
  }
}

final class NinePAuthenticatedTransportTests: XCTestCase {
  private func secrets() -> NinePSecureChannelSecrets {
    let clientToServer = (0..<32).map { UInt8($0) }
    let serverToClient = (0..<32).map { UInt8(0x80 + $0) }
    let binding = (0..<32).map { UInt8(0x40 + $0) }
    return NinePSecureChannelSecrets(
      clientToServerKey: clientToServer, serverToClientKey: serverToClient,
      channelBinding: binding)!
  }

  private func pair(maximumRecordBytes: Int = 32) throws -> (
    client: NinePAuthenticatedTransport,
    server: NinePAuthenticatedTransport,
    clientWire: LoopbackByteTransport,
    serverWire: LoopbackByteTransport
  ) {
    let clientWire = LoopbackByteTransport()
    let serverWire = LoopbackByteTransport()
    clientWire.peer = serverWire
    serverWire.peer = clientWire
    let secrets = secrets()
    let client = try XCTUnwrap(NinePAuthenticatedTransport(
      wrapping: clientWire, role: .client, secrets: secrets, maximumRecordBytes: maximumRecordBytes))
    let server = try XCTUnwrap(NinePAuthenticatedTransport(
      wrapping: serverWire, role: .server, secrets: secrets, maximumRecordBytes: maximumRecordBytes))
    return (client, server, clientWire, serverWire)
  }

  /// Byte-stream semantics survive record splitting in both directions:
  /// writes larger than the record bound and reads of arbitrary sizes observe
  /// the exact ordered bytes, not record-shaped messages.
  func testExactByteStreamAcrossSplitRecordsBothDirections() throws {
    let (client, server, _, _) = try pair(maximumRecordBytes: 17)
    let forward = (0..<151).map { UInt8(truncatingIfNeeded: $0 * 3 + 1) }
    let backward = (0..<113).map { UInt8(truncatingIfNeeded: 255 - $0) }
    XCTAssertTrue(client.writeAll(forward))
    XCTAssertTrue(server.writeAll(backward))

    XCTAssertEqual(server.readAll(5), Array(forward.prefix(5)))
    XCTAssertEqual(server.readAll(90), Array(forward[5..<95]))
    XCTAssertEqual(server.readAll(forward.count - 95), Array(forward[95..<forward.count]))
    XCTAssertEqual(client.readAll(backward.count), backward)
    XCTAssertEqual(client.readAll(0), [])
  }

  /// A one-bit ciphertext edit is damage to the whole stream. It produces no
  /// plaintext prefix and terminates later use rather than being treated as a
  /// short read or an application-level error.
  func testCiphertextTamperFailsClosedWithoutPlaintextPrefix() throws {
    let (client, server, _, serverWire) = try pair(maximumRecordBytes: 64)
    XCTAssertTrue(client.writeAll(Array("authenticated plaintext".utf8)))
    guard !serverWire.input.isEmpty else { return XCTFail("no record written") }
    serverWire.input[serverWire.input.count - 18] = serverWire.input[serverWire.input.count - 18] ^ 1
    XCTAssertNil(server.readAll(8))
    XCTAssertNil(server.readAll(1))
    XCTAssertFalse(server.writeAll([1]))
  }

  /// Reordering valid records is detected because sequence numbers are both
  /// nonce and authenticated data; copying a correct record cannot become a
  /// correct record at another stream position.
  func testReorderedAndReplayedRecordsFailClosed() throws {
    let (client, server, _, serverWire) = try pair(maximumRecordBytes: 8)
    XCTAssertTrue(client.writeAll(Array("first-second".utf8)))
    // Two valid records are in flight. Exchange their complete wire forms.
    func record(at start: Int) -> Int {
      Int(UInt32(serverWire.input[start]) | UInt32(serverWire.input[start + 1]) << 8
        | UInt32(serverWire.input[start + 2]) << 16 | UInt32(serverWire.input[start + 3]) << 24) + 20
    }
    let firstBytes = record(at: 0)
    let secondBytes = record(at: firstBytes)
    let first = Array(serverWire.input[0..<firstBytes])
    let second = Array(serverWire.input[firstBytes..<(firstBytes + secondBytes)])
    serverWire.input = second + first
    XCTAssertNil(server.readAll(6))
  }

  /// Reflecting a client record back to the client cannot authenticate: the
  /// two directions use independently supplied traffic keys. This is why the
  /// secret bundle refuses one key for both directions.
  func testReflectedRecordFailsClosed() throws {
    let (client, _, clientWire, _) = try pair(maximumRecordBytes: 64)
    XCTAssertTrue(client.writeAll(Array("reflection".utf8)))
    // A reflection attacker cannot use the server's input; it puts the same
    // wire bytes back toward the client that produced them.
    clientWire.input = clientWire.peer!.input
    clientWire.peer!.input.removeAll()
    XCTAssertNil(client.readAll(4))
  }

  /// Editing the plaintext length desynchronizes record framing and is also
  /// authenticated directly. The receiver treats it as stream damage rather
  /// than guessing at a resynchronization boundary.
  func testLengthEditFailsClosed() throws {
    let (client, server, _, serverWire) = try pair(maximumRecordBytes: 64)
    XCTAssertTrue(client.writeAll(Array("length".utf8)))
    serverWire.input[0] ^= 1
    XCTAssertNil(server.readAll(1))
  }

  /// The channel binding is authenticated session evidence. Even with the
  /// same directional traffic keys, a record sealed for one authenticated
  /// session cannot be transplanted into another binding.
  func testDifferentChannelBindingRejectsTransplantedSessionRecord() throws {
    let base = secrets()
    var otherBinding = base.channelBinding
    otherBinding[0] ^= 1
    let transplanted = try XCTUnwrap(NinePSecureChannelSecrets(
      clientToServerKey: base.clientToServerKey,
      serverToClientKey: base.serverToClientKey,
      channelBinding: otherBinding))
    let senderMemory = MemoryByteTransport()
    let receiverMemory = MemoryByteTransport()
    let sender = try XCTUnwrap(NinePAuthenticatedTransport(
      wrapping: senderMemory, role: .client, secrets: base, maximumRecordBytes: 64))
    let receiver = try XCTUnwrap(NinePAuthenticatedTransport(
      wrapping: receiverMemory, role: .server, secrets: transplanted, maximumRecordBytes: 64))
    XCTAssertTrue(sender.writeAll(Array("binding".utf8)))
    receiverMemory.incoming = senderMemory.outgoing
    XCTAssertNil(receiver.readAll(7))
  }

  /// The whole 9P client and volume stack operates over the protected byte
  /// stream. This is not a stubbed cryptographic pass: plaintext wire frames
  /// exist only inside the server bridge while every byte crossing the two
  /// loopback endpoints is an authenticated record.
  func testNinePVolumeRunsOverAuthenticatedChannel() throws {
    let clientWire = LoopbackByteTransport()
    let serverWire = LoopbackByteTransport()
    clientWire.peer = serverWire
    serverWire.peer = clientWire
    let plaintextServer = FakeNinePServerTransport()
    plaintextServer.linux = true
    let secrets = secrets()
    let serverEndpoint = try XCTUnwrap(SecureFakeNinePServerTransport(
      wireToServer: serverWire, wireFromServer: clientWire,
      secrets: secrets, plaintextServer: plaintextServer))
    let secureClient = try XCTUnwrap(NinePAuthenticatedTransport(
      wrapping: serverEndpoint, role: .client, secrets: secrets, maximumRecordBytes: 16 * 1024))
    let volume = try NinePVolume(
      client: NinePClient(transport: secureClient), user: Array("tarwin".utf8))

    let directory = try volume.create(parent: volume.root, name: Array("secure".utf8), directory: true)
    let file = try volume.create(parent: directory, name: Array("file".utf8), directory: false)
    let payload = (0..<600).map { UInt8(truncatingIfNeeded: $0 * 7 + 3) }
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: payload), payload.count)
    XCTAssertEqual(try volume.read(file, offset: 128, count: 200), Array(payload[128..<328]))
    try volume.rename(
      parent: directory, name: Array("file".utf8), to: directory, newName: Array("renamed".utf8),
      mode: .replace)
    XCTAssertEqual(try volume.lookup(parent: directory, name: Array("renamed".utf8)), file)
    XCTAssertEqual(try volume.entry(parent: directory, index: 0)?.type, .file)
    XCTAssertNoThrow(try volume.sync())
  }
}
