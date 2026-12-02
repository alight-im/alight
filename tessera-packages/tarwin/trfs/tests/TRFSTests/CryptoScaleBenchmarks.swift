import XCTest

@testable import TRFS

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// The cryptographic primitives below every TRFS sector must have cost
/// proportional only to the fixed data unit, never to the volume's history or
/// the number of sectors previously authenticated or encrypted.
final class CryptoScaleBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_MONOTONIC, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }

  private func checkScale(
    _ batchTimes: [UInt64], batch: Int, iterations: Int, _ name: String,
    file: StaticString = #filePath, line: UInt = #line
  ) {
    XCTAssertEqual(batchTimes.count, iterations / batch, file: file, line: line)
    let window = max(1, batchTimes.count / 4)
    guard let first = batchTimes.prefix(window).min(), let last = batchTimes.suffix(window).min(),
      let finalBatch = batchTimes.last
    else { return }
    let perOperation = Double(finalBatch) / Double(batch)
    print("\(name): \(perOperation) ns per operation in the final batch")
    print("\(name) batch times (ns per \(batch)): \(batchTimes)")
    // Compare each side's least-interrupted batch. One machine-sharing spike
    // must not fail the gate, while a scheduler that scans accumulated history
    // still diverges even at its best.
    XCTAssertLessThanOrEqual(
      last, first * 3,
      "\(name) cost grew from \(first) to \(last) ns per batch over \(iterations) operations",
      file: file, line: line)
  }

  func testSHA256SectorAuthenticationCostDoesNotGrowWithHistory() {
    let input = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    let digestBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 32, alignment: 8)
    defer {
      input.deallocate()
      digestBytes.deallocate()
    }
    input.initializeMemory(as: UInt8.self, repeating: 0x5a)
    let iterations = 4_000
    let batch = 400
    var batchTimes: [UInt64] = []
    var checksum: UInt64 = 0
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      let digest = TrfsSHA256.hash(.init(input))
      if !digest.encode(into: digestBytes) { failures &+= 1 }
      checksum &+= UInt64(digestBytes[iteration % 32])
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    XCTAssertGreaterThan(checksum, 0)
    checkScale(batchTimes, batch: batch, iterations: iterations, "TRFS SHA-256 sector")
  }

  func testXtsSectorEncryptionCostDoesNotGrowWithHistory() throws {
    let cacheBuffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    let stageBuffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    defer {
      cacheBuffer.deallocate()
      stageBuffer.deallocate()
    }
    cacheBuffer.initializeMemory(as: UInt8.self, repeating: 0xa5)
    let cache = try XCTUnwrap(SectorPin(physical: 0x100000, bytes: cacheBuffer))
    let stage = try XCTUnwrap(SectorPin(physical: 0x200000, bytes: stageBuffer))
    var dataKey = [UInt8](repeating: 0x11, count: 32)
    var tweakKey = [UInt8](repeating: 0x22, count: 32)
    var cipher = try dataKey.withUnsafeBytes { data in
      try tweakKey.withUnsafeBytes { tweak in
        try XCTUnwrap(TrfsAes256XtsCipher(keyObject: 77, tweakKey: tweak, dataKey: data))
      }
    }
    let erase: (UnsafeMutableRawBufferPointer) -> Void = {
      $0.initializeMemory(as: UInt8.self, repeating: 0)
    }
    let iterations = 400
    let batch = 40
    var batchTimes: [UInt64] = []
    var checksum: UInt64 = 0
    var failures = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      guard
        var unit = XtsSector(
          unit: .init(block: UInt64(iteration % 128), tweak: UInt64(iteration % 128), keyObject: 77),
          cache: cache, staging: stage)
      else {
        failures &+= 1
        continue
      }
      if !unit.begin(read: false, cipher: &cipher, erase: erase, issue: { _, _, _, _ in true }) {
        failures &+= 1
      }
      if unit.finish(
        transferred: 4096, cipher: &cipher, drain: { true }, erase: erase) != .completed
      {
        failures &+= 1
      }
      checksum &+= UInt64(stage.bytes[iteration % 4096])
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertEqual(failures, 0)
    // finish erases the ciphertext staging pin, so the checksum may be zero;
    // the operation count and equality above are the correctness evidence.
    _ = dataKey.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
    _ = tweakKey.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
    cipher.eraseKeyframes()
    checkScale(batchTimes, batch: batch, iterations: iterations, "TRFS AES-256-XTS sector")
  }
  func testPortableCipherBlockCostDoesNotGrowWithKeyedUse() throws {
    var dataKey = [UInt8](repeating: 0x11, count: 32)
    var tweakKey = [UInt8](repeating: 0x22, count: 32)
    var cipher = try dataKey.withUnsafeBytes { data in
      try tweakKey.withUnsafeBytes { tweak in
        try XCTUnwrap(TrfsAes256XtsCipher(keyObject: 77, tweakKey: tweak, dataKey: data))
      }
    }
    var block = CipherBlock(low: 0x0123_4567_89ab_cdef, high: 0x1023_4567_89ab_cdef)
    let iterations = 20_000
    let batch = 2_000
    var batchTimes: [UInt64] = []
    var checksum: UInt64 = 0
    var start = Self.nanoseconds()
    for iteration in 0..<iterations {
      block = try XCTUnwrap(cipher.data(block, decrypt: false))
      checksum &+= block.low
      if (iteration + 1) % batch == 0 {
        let end = Self.nanoseconds()
        batchTimes.append(end - start)
        start = end
      }
    }
    XCTAssertNotEqual(checksum, 0)
    checkScale(batchTimes, batch: batch, iterations: iterations, "TRFS AES-256 block")
    _ = dataKey.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
    _ = tweakKey.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
    cipher.eraseKeyframes()
  }

}
