import XCTest
@testable import TarwinDeviceKit

final class DeviceKitStableIdentityTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
  }

  private let salt = DeviceSalt(Array(repeating: 0x5a, count: 32))!

  private func child(
    parent: StableNodeID = StableNodeID(high: 0x1111_2222_3333_4444, low: 0x5555_6666_7777_8888),
    address: [UInt8] = [0x03], serial: [UInt8] = [0x53, 0x4e]
  ) -> StableNodeID {
    switch deriveChildStableNodeID(parent: parent, busLocalAddress: address, serial: serial, salt: salt) {
    case .success(let identity): return identity
    case .failure(let rejection): XCTFail("unexpected rejection \(rejection)"); return StableNodeID(high: 0, low: 0)
    }
  }

  func testSaltValidation() {
    XCTAssertNil(DeviceSalt(Array(repeating: 1, count: 31)))
    XCTAssertNil(DeviceSalt(Array(repeating: 1, count: 33)))
    XCTAssertNil(DeviceSalt(Array(repeating: 0, count: 32)))
    XCTAssertNotNil(DeviceSalt([0] + Array(repeating: 1, count: 31)))
  }

  func testDerivationIsDeterministicAndKeyed() {
    let first = child()
    XCTAssertEqual(first, child())
    XCTAssertFalse(first.isZero)
    // Canonical-format vector: changing any field order, length encoding,
    // context or digest truncation must change this exact identity.
    XCTAssertEqual(first, StableNodeID(high: 0x5ef9_4e3b_8549_d6cc, low: 0x877b_2c75_fbcf_37e5))
    let otherSalt = DeviceSalt(Array(repeating: 0xa5, count: 32))!
    switch deriveChildStableNodeID(
      parent: StableNodeID(high: 0x1111_2222_3333_4444, low: 0x5555_6666_7777_8888),
      busLocalAddress: [0x03], serial: [0x53, 0x4e], salt: otherSalt) {
    case .success(let salted): XCTAssertNotEqual(salted, first)
    case .failure(let rejection): XCTFail("unexpected rejection \(rejection)")
    }
  }

  func testEveryEvidenceFieldChangesIdentity() {
    let base = child()
    XCTAssertNotEqual(child(parent: StableNodeID(high: 1, low: 0)), base)
    XCTAssertNotEqual(child(address: [0x04]), base)
    XCTAssertNotEqual(child(serial: [0x53, 0x4f]), base)
    XCTAssertNotEqual(child(serial: []), base)
  }

  func testLengthPrefixingPreventsConcatenationAmbiguity() {
    XCTAssertNotEqual(
      child(address: [1, 23], serial: [45]),
      child(address: [1], serial: [23, 45]))
  }

  func testHardwareAndChildDerivationsAreDomainSeparated() {
    let root = deriveHardwareStableNodeID(busPath: [1, 2, 3], serial: [4], salt: salt)
    guard case .success(let rootID) = root else { return XCTFail("hardware derivation rejected") }
    XCTAssertFalse(rootID.isZero)
    XCTAssertEqual(rootID, StableNodeID(high: 0xa51b_3f2a_4abd_4b80, low: 0x261f_35d1_056b_261d))
    let childID = child(parent: rootID, address: [1, 2, 3], serial: [4])
    XCTAssertNotEqual(childID, rootID)
    XCTAssertEqual(root, deriveHardwareStableNodeID(busPath: [1, 2, 3], serial: [4], salt: salt))
    let otherSalt = DeviceSalt(Array(repeating: 0xa5, count: 32))!
    XCTAssertNotEqual(
      root, deriveHardwareStableNodeID(busPath: [1, 2, 3], serial: [4], salt: otherSalt))
  }

  func testInputBoundsAndReservedValues() {
    XCTAssertEqual(
      deriveHardwareStableNodeID(busPath: [], salt: salt), .failure(.emptyBusPath))
    XCTAssertEqual(
      deriveHardwareStableNodeID(
        busPath: Array(repeating: 1, count: StableNodeIdentityLimits.busPathBytes + 1), salt: salt),
      .failure(.oversizedBusPath))
    XCTAssertEqual(
      deriveChildStableNodeID(
        parent: StableNodeID(high: 0, low: 0), busLocalAddress: [1], salt: salt), .failure(.zeroParentStableID))
    XCTAssertEqual(
      deriveChildStableNodeID(
        parent: StableNodeID(high: 1, low: 0), busLocalAddress: [], salt: salt),
      .failure(.emptyBusLocalAddress))
    XCTAssertEqual(
      deriveChildStableNodeID(
        parent: StableNodeID(high: 1, low: 0),
        busLocalAddress: Array(repeating: 1, count: StableNodeIdentityLimits.busLocalAddressBytes + 1),
        salt: salt),
      .failure(.oversizedBusLocalAddress))
    XCTAssertEqual(
      deriveChildStableNodeID(
        parent: StableNodeID(high: 1, low: 0), busLocalAddress: [1],
        serial: Array(repeating: 1, count: StableNodeIdentityLimits.serialBytes + 1), salt: salt),
      .failure(.oversizedSerial))
    // Exact boundary inputs remain valid.
    switch deriveHardwareStableNodeID(
      busPath: Array(repeating: 1, count: StableNodeIdentityLimits.busPathBytes),
      serial: Array(repeating: 2, count: StableNodeIdentityLimits.serialBytes), salt: salt) {
    case .success(let identity): XCTAssertFalse(identity.isZero)
    case .failure(let rejection): XCTFail("boundary input rejected: \(rejection)")
    }
  }

  func testPublishedBLAKE3DeriveKeyVectors() {
    // BLAKE3-team/BLAKE3 test_vectors.json, derive_key first 32 output bytes.
    let vectors: [Int: String] = [
      0: "2cc39783c223154fea8dfb7c1b1660f2ac2dcbd1c1de8277b0b0dd39b7e50d7d",
      1: "b3e2e340a117a499c6cf2398a19ee0d29cca2bb7404c73063382693bf66cb06c",
      2: "1f166565a7df0098ee65922d7fea425fb18b9943f19d6161e2d17939356168e6",
      3: "440aba35cb006b61fc17c0529255de438efc06a8c9ebf3f2ddac3b5a86705797",
      4: "f46085c8190d69022369ce1a18880e9b369c135eb93f3c63550d3e7630e91060",
      63: "b6451e30b953c206e34644c6803724e9d2725e0893039cfc49584f991f451af3",
      64: "a5c4a7053fa86b64746d4bb688d06ad1f02a18fce9afd3e818fefaa7126bf73e",
      65: "51fd05c3c1cfbc8ed67d139ad76f5cf8236cd2acd26627a30c104dfd9d3ff8a8",
      1023: "74a16c1c3d44368a86e1ca6df64be6a2f64cce8f09220787450722d85725dea5",
      1024: "7356cd7720d5b66b6d0697eb3177d9f8d73a4a5c5e968896eb6a689684302706",
    ]
    func bytes(_ hex: String) -> [UInt8] {
      stride(from: 0, to: hex.count, by: 2).map {
        UInt8(hex.dropFirst($0).prefix(2), radix: 16)!
      }
    }
    let context = Array("BLAKE3 2019-12-27 16:29:52 test vectors context".utf8)
    for (length, hex) in vectors.sorted(by: { $0.key < $1.key }) {
      let input = (0..<length).map { UInt8($0 % 251) }
      guard let digest = stableIdentityDeriveBlake3Key(context: context, material: input)
      else { return XCTFail("vector length \(length) rejected") }
      let words = [
        digest.w0, digest.w1, digest.w2, digest.w3,
        digest.w4, digest.w5, digest.w6, digest.w7,
      ]
      var output: [UInt8] = []
      for word in words {
        output.append(UInt8(truncatingIfNeeded: word))
        output.append(UInt8(truncatingIfNeeded: word >> 8))
        output.append(UInt8(truncatingIfNeeded: word >> 16))
        output.append(UInt8(truncatingIfNeeded: word >> 24))
      }
      XCTAssertEqual(output, bytes(hex), "vector length \(length)")
    }
  }

  /// Manager-startup scale shape: deriving the maximum hardware-scale set of
  /// worst-case identities is bounded constant work per node, never dependent
  /// on registry history. The one-second debug-test budget is deliberately
  /// generous for shared machines while still catching accidental quadratic
  /// allocation or hashing behavior.
  func testStableIdentityDerivationBenchmarkAtRegistryScale() {
    let parent = StableNodeID(high: 0x1111_2222_3333_4444, low: 0x5555_6666_7777_8888)
    let address = Array(repeating: UInt8(0x55), count: StableNodeIdentityLimits.busLocalAddressBytes)
    let serial = Array(repeating: UInt8(0xaa), count: StableNodeIdentityLimits.serialBytes)
    let iterations = 4_096
    var observed: UInt64 = 0
    let start = Self.nanoseconds()
    for _ in 0..<iterations {
      switch deriveChildStableNodeID(
        parent: parent, busLocalAddress: address, serial: serial, salt: salt) {
      case .success(let identity): observed &+= identity.high ^ identity.low
      case .failure(let rejection): XCTFail("unexpected rejection \(rejection)")
      }
    }
    let elapsed = Self.nanoseconds() - start
    print(
      "stable-ID derivation benchmark: \(elapsed) ns for \(iterations) worst-case derivations")
    XCTAssertNotEqual(observed, 0)
    XCTAssertLessThan(elapsed, 1_000_000_000)
  }

  func testPublishedDerivationUsesDescriptionEvidence() {
    let parent = StableNodeID(high: 9, low: 8)
    let description = NodeDescriptionInput(
      name: "child", busLocalAddress: [7], serial: [8, 9], properties: [:])
    let direct = deriveChildStableNodeID(parent: parent, busLocalAddress: [7], serial: [8, 9], salt: salt)
    XCTAssertEqual(derivePublishedStableNodeID(parent: parent, description: description, salt: salt), direct)
  }
}
