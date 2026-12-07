import NetworkInterface
import XCTest

final class ReceiveScalingTests: XCTestCase {
  private let keyBytes = (0..<40).map { UInt8($0) }

  func testKeyCopiesExactlyFortyBytes() throws {
    XCTAssertNil(NetworkReceiveScalingKey(bytes: Array(keyBytes.dropLast())))
    let key = try XCTUnwrap(NetworkReceiveScalingKey(bytes: keyBytes))
    XCTAssertEqual(key.bytes, keyBytes)
    XCTAssertEqual(key[0], 0)
    XCTAssertEqual(key[39], 39)
  }

  func testPowerOfTwoQueuesUseTheHashLowBitsDirectly() throws {
    let scaling = try XCTUnwrap(NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 4))
    for hash: UInt32 in [0, 1, 2, 3, 4, 5, 0xffff_fffe, 0xffff_ffff] {
      XCTAssertEqual(scaling.queue(forHash: hash), Int(hash & 3))
    }
  }

  func testNonPowerOfTwoQueuesUseTheProgrammedIndirectionTable() throws {
    let table = [0, 1, 2, 1, 0, 2, 1, 2]
    let scaling = try XCTUnwrap(
      NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 3, indirection: table))
    for hash: UInt32 in [0, 1, 2, 3, 4, 5, 0xffff_fffe, 0xffff_ffff] {
      XCTAssertEqual(scaling.queue(forHash: hash), table[Int(hash) & 7])
    }
  }

  func testMalformedScalingEvidenceIsRefused() {
    XCTAssertNil(NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 0))
    XCTAssertNil(NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 3))
    XCTAssertNil(NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 3, indirection: []))
    XCTAssertNil(NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 3, indirection: [0, 1, 2]))
    XCTAssertNil(NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 3, indirection: [0, 3]))
    XCTAssertNil(NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 3, indirection: [0, -1]))
  }

  func testFlowTupleAdmitsOnlyWholeSameFamilyAddresses() {
    XCTAssertNil(
      NetworkReceiveFlow(source: [192, 0, 2], destination: [192, 0, 2, 2], sourcePort: 1, destinationPort: 2))
    XCTAssertNil(
      NetworkReceiveFlow(
        source: [192, 0, 2, 1], destination: Array(repeating: 0, count: 16), sourcePort: 1,
        destinationPort: 2))
    XCTAssertNotNil(
      NetworkReceiveFlow(source: [192, 0, 2, 1], destination: [192, 0, 2, 2], sourcePort: 1, destinationPort: 2))
    XCTAssertNotNil(
      NetworkReceiveFlow(
        source: Array(repeating: 0x20, count: 16), destination: Array(repeating: 0x20, count: 16),
        sourcePort: 1, destinationPort: 2))
  }

  func testToeplitzHashMatchesIndependentBitwiseReference() throws {
    let key = try XCTUnwrap(NetworkReceiveScalingKey(bytes: keyBytes))
    for seed: UInt16 in [0, 1, 17, 256, 4096, 65535] {
      let source: [UInt8] = [192, 0, UInt8(seed >> 8), UInt8(seed & 0xff)]
      let destination: [UInt8] = [198, 51, UInt8((seed &+ 3) >> 8), UInt8((seed &+ 3) & 0xff)]
      let flow = try XCTUnwrap(
        NetworkReceiveFlow(
          source: source, destination: destination, sourcePort: seed, destinationPort: 80 &+ seed))
      XCTAssertEqual(
        key.hash(flow: flow),
        referenceToeplitzHash(
          keyBytes: keyBytes, input: source + destination + bytes16(seed) + bytes16(80 &+ seed)),
        "seed \(seed)")
    }
  }

  func testToeplitzHashMatchesPublishedIPv4AndIPv6Vectors() throws {
    let key = try XCTUnwrap(NetworkReceiveScalingKey(bytes: keyBytes))
    let v4 = try XCTUnwrap(
      NetworkReceiveFlow(
        source: [192, 0, 2, 1], destination: [192, 0, 2, 2], sourcePort: 1024,
        destinationPort: 80))
    XCTAssertEqual(key.hash(flow: v4), 0x0256_fd83)
    let source6: [UInt8] = [0xfd] + Array(repeating: 0, count: 14) + [1]
    let destination6: [UInt8] = [0xfd] + Array(repeating: 0, count: 14) + [2]
    let v6 = try XCTUnwrap(
      NetworkReceiveFlow(
        source: source6, destination: destination6, sourcePort: 1024, destinationPort: 80))
    XCTAssertEqual(key.hash(flow: v6), 0xe0b6_1d63)
  }

  func testHashIsDirectionalAndFeedsRegisteredQueueSelection() throws {
    let table = [0, 1, 2, 1, 0, 2, 1, 2]
    let scaling = try XCTUnwrap(
      NetworkReceiveScaling(keyBytes: keyBytes, queueCount: 3, indirection: table))
    let forward = try XCTUnwrap(
      NetworkReceiveFlow(
        source: [192, 0, 2, 1], destination: [192, 0, 2, 2], sourcePort: 1024,
        destinationPort: 80))
    let reverse = try XCTUnwrap(
      NetworkReceiveFlow(
        source: [192, 0, 2, 2], destination: [192, 0, 2, 1], sourcePort: 80,
        destinationPort: 1024))
    XCTAssertEqual(scaling.key.hash(flow: reverse), 0x532f_0452)
    XCTAssertNotEqual(scaling.queue(for: forward), scaling.queue(for: reverse))
    XCTAssertEqual(scaling.queue(for: forward), table[Int(0x0256_fd83 & 7)])
    XCTAssertEqual(scaling.queue(for: reverse), table[Int(0x532f_0452 & 7)])
  }

  private func bytes16(_ value: UInt16) -> [UInt8] {
    [UInt8(value >> 8), UInt8(value & 0xff)]
  }

  /// Bit-loop reference written directly from the Toeplitz definition:
  /// for each set input bit, XOR the thirty-two key bits beginning at that
  /// bit index into the answer. This intentionally shares no sliding-window
  /// implementation with the production hash.
  private func referenceToeplitzHash(keyBytes: [UInt8], input: [UInt8]) -> UInt32 {
    func bit(_ bytes: [UInt8], _ index: Int) -> UInt32 {
      UInt32((bytes[index / 8] & (0x80 >> UInt8(index % 8))) != 0 ? 1 : 0)
    }
    var result: UInt32 = 0
    for inputBit in 0..<(input.count * 8) where bit(input, inputBit) == 1 {
      for outputBit in 0..<32 where bit(keyBytes, inputBit + outputBit) == 1 {
        result ^= 1 << UInt32(31 - outputBit)
      }
    }
    return result
  }
}
