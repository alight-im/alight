import XCTest

@testable import TarwinSecurity
import TarwinSecurityService

final class KernelEntropyPoolTests: XCTestCase {
  private func makeSeededPool() -> KernelEntropyPool {
    var pool = KernelEntropyPool()
    [UInt8](0..<32).withUnsafeBytes { pool.absorb($0) }
    return pool
  }

  /// Output matches the HMAC-DRBG SHA-256 construction derived
  /// independently: key zero, chaining value 0x01 bytes, seeded with the
  /// identity bytes 0x00 through 0x1f, then consecutive draws of 64 bytes
  /// each and one 48-byte draw after absorbing 48 bytes of 0xa5.
  func testDrawsMatchIndependentDerivation() {
    var pool = makeSeededPool()
    var first = [UInt8](repeating: 0, count: 64)
    var second = [UInt8](repeating: 0, count: 64)
    XCTAssertTrue(first.withUnsafeMutableBytes { pool.draw(into: $0) })
    XCTAssertTrue(second.withUnsafeMutableBytes { pool.draw(into: $0) })
    XCTAssertEqual(
      first.map { String(format: "%02x", $0) }.joined(),
      "3226437dd9f98b17591aad731383303213439f64d029a5764e84e36256ddeb79"
        + "e2d0f9bbbac0520ef7319ac9509d6e04759f5c7bb2324f9c0c61e4869cd2f2a8")
    XCTAssertEqual(
      second.map { String(format: "%02x", $0) }.joined(),
      "8bec53ca34d241938d1dc9ae54c03b1fa39c05ed269fe1cfc3f16409513a308d"
        + "10d879bfd965c8de240cf528abe7ccd75f946f6c3902eb83df2569e57c3e25d4")
    [UInt8](repeating: 0xa5, count: 48).withUnsafeBytes { pool.absorb($0) }
    var third = [UInt8](repeating: 0, count: 48)
    XCTAssertTrue(third.withUnsafeMutableBytes { pool.draw(into: $0) })
    XCTAssertEqual(
      third.map { String(format: "%02x", $0) }.joined(),
      "e425583ab7cac581109165435d43c37e928d81d1ebeaa8b4e77a65744b4a7cdf"
        + "d43f20ce17eee1e6ec165e979f097e68")
  }

  /// Before the seed threshold every draw is refused and writes nothing,
  /// however much has been absorbed short of the threshold.
  func testUnseededDrawRefusesAndWritesNothing() {
    var pool = KernelEntropyPool()
    XCTAssertFalse(pool.seeded)
    [UInt8](repeating: 0x11, count: 31).withUnsafeBytes { pool.absorb($0) }
    XCTAssertFalse(pool.seeded)
    var output = [UInt8](repeating: 0xee, count: 32)
    let drawn = output.withUnsafeMutableBytes { pool.draw(into: $0) }
    XCTAssertFalse(drawn)
    XCTAssertEqual(output, [UInt8](repeating: 0xee, count: 32))
  }

  /// The byte that crosses the threshold unblocks output.
  func testSeedThresholdIsExact() {
    var pool = KernelEntropyPool()
    [UInt8](repeating: 0x11, count: 31).withUnsafeBytes { pool.absorb($0) }
    [UInt8](repeating: 0x22, count: 1).withUnsafeBytes { pool.absorb($0) }
    XCTAssertTrue(pool.seeded)
    var output = [UInt8](repeating: 0, count: 16)
    XCTAssertTrue(output.withUnsafeMutableBytes { pool.draw(into: $0) })
  }

  /// Empty absorbs count nothing toward the threshold.
  func testEmptyAbsorbCountsNothing() {
    var pool = KernelEntropyPool()
    for _ in 0..<64 {
      pool.absorb(UnsafeRawBufferPointer(start: nil, count: 0))
    }
    XCTAssertFalse(pool.seeded)
  }

  /// A request longer than the per-request maximum is refused exactly and
  /// writes nothing; the maximum itself succeeds.
  func testOversizedRequestRefusedExactly() {
    var pool = makeSeededPool()
    var oversized = [UInt8](repeating: 0xee, count: kernelRandomnessMaximumRequestBytes + 1)
    let drawn = oversized.withUnsafeMutableBytes { pool.draw(into: $0) }
    XCTAssertFalse(drawn)
    XCTAssertEqual(oversized, [UInt8](repeating: 0xee, count: oversized.count))
    var maximal = [UInt8](repeating: 0, count: kernelRandomnessMaximumRequestBytes)
    XCTAssertTrue(maximal.withUnsafeMutableBytes { pool.draw(into: $0) })
    XCTAssertTrue(maximal.contains(where: { $0 != 0 }))
  }

  /// An empty draw succeeds even before seeding and consumes no state:
  /// the first real draw afterwards equals the first draw of a pool that
  /// never saw the empty one.
  func testEmptyDrawConsumesNothing() {
    var pool = makeSeededPool()
    var untouched = makeSeededPool()
    var empty = [UInt8]()
    XCTAssertTrue(empty.withUnsafeMutableBytes { pool.draw(into: $0) })
    var fromPool = [UInt8](repeating: 0, count: 32)
    var fromUntouched = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(fromPool.withUnsafeMutableBytes { pool.draw(into: $0) })
    XCTAssertTrue(fromUntouched.withUnsafeMutableBytes { untouched.draw(into: $0) })
    XCTAssertEqual(fromPool, fromUntouched)
  }

  /// Consecutive draws differ and the draw counter advances; a nonempty
  /// absorb restarts it.
  func testDrawsAdvanceAndReseedRestartsCounter() {
    var pool = makeSeededPool()
    var one = [UInt8](repeating: 0, count: 32)
    var two = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(one.withUnsafeMutableBytes { pool.draw(into: $0) })
    XCTAssertTrue(two.withUnsafeMutableBytes { pool.draw(into: $0) })
    XCTAssertNotEqual(one, two)
    XCTAssertEqual(pool.drawsSinceReseed, 2)
    [UInt8](repeating: 0x77, count: 8).withUnsafeBytes { pool.absorb($0) }
    XCTAssertEqual(pool.drawsSinceReseed, 0)
  }

  /// Absorbing after seeding changes the stream: entropy is mixed in, not
  /// ignored.
  func testAbsorbChangesStream() {
    var mixed = makeSeededPool()
    var unmixed = makeSeededPool()
    [UInt8](repeating: 0x99, count: 16).withUnsafeBytes { mixed.absorb($0) }
    var fromMixed = [UInt8](repeating: 0, count: 32)
    var fromUnmixed = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(fromMixed.withUnsafeMutableBytes { mixed.draw(into: $0) })
    XCTAssertTrue(fromUnmixed.withUnsafeMutableBytes { unmixed.draw(into: $0) })
    XCTAssertNotEqual(fromMixed, fromUnmixed)
  }

  /// Erasing returns the pool to the exact unseeded condition: draws are
  /// refused again.
  func testEraseReturnsToUnseeded() {
    var pool = makeSeededPool()
    pool.erase()
    XCTAssertFalse(pool.seeded)
    var output = [UInt8](repeating: 0xee, count: 16)
    XCTAssertFalse(output.withUnsafeMutableBytes { pool.draw(into: $0) })
  }

  /// Hosted entropy really seeds the pool through the portable fill path,
  /// and two fills differ.
  func testHostedEntropySeedsPool() {
    var pool = KernelEntropyPool()
    hostedEntropyAbsorb(into: &pool, count: kernelRandomnessSeedThresholdBytes)
    XCTAssertTrue(pool.seeded)
    var output = [UInt8](repeating: 0, count: 32)
    XCTAssertTrue(output.withUnsafeMutableBytes { pool.draw(into: $0) })
    var first = [UInt8](repeating: 0, count: 32)
    var second = [UInt8](repeating: 0, count: 32)
    first.withUnsafeMutableBytes { hostedEntropyFill($0) }
    second.withUnsafeMutableBytes { hostedEntropyFill($0) }
    XCTAssertNotEqual(first, second)
  }
}
