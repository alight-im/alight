import VirtioGuest
import XCTest

final class BlockQueueConfigurationTests: XCTestCase {
  /// One generation-stable virtio-blk configuration window. `capacity` is
  /// nonzero in byte 0; the multi-queue count occupies bytes 34 and 35.
  private func window(
    queues: UInt16, features: UInt64 = virtioBlockMqFeature, bytes: Int = 64
  ) -> BlockConfiguration? {
    var b = [UInt8](repeating: 0, count: bytes)
    b[0] = 100
    if bytes > 34 { b[34] = UInt8(truncatingIfNeeded: queues) }
    if bytes > 35 { b[35] = UInt8(truncatingIfNeeded: queues >> 8) }
    return BlockConfiguration.snapshot(
      features: features, configBytes: UInt64(bytes), generation: { 0 }, read: { b[$0] })
  }

  func testMultiQueueCountComesOnlyFromANegotiatedSnapshot() {
    XCTAssertEqual(window(queues: 4)?.queueCount, 4)
    XCTAssertEqual(window(queues: 1)?.queueCount, 1)
    XCTAssertEqual(window(queues: 65535)?.queueCount, 65535)
    // Without the feature the field is not part of the contract: bytes at
    // its position are never read, and the device has exactly one queue.
    XCTAssertEqual(window(queues: 8, features: 0)?.queueCount, 1)
    XCTAssertEqual(BlockConfiguration(capacity: 4, features: 0).queueCount, 1)
    XCTAssertEqual(
      BlockConfiguration(capacity: 4, features: virtioBlockMqFeature).queueCount, 1)
  }

  func testMalformedMultiQueueEvidenceIsRefused() {
    // A device offering multi-queue with no queue is malformed.
    XCTAssertNil(window(queues: 0))
    // The negotiated field must be inside the configuration window.
    XCTAssertNil(window(queues: 4, bytes: 35))
    // Too short to read it: the window is rejected before any byte is read.
    XCTAssertNil(
      BlockConfiguration.snapshot(
        features: virtioBlockMqFeature, configBytes: 35, generation: { 0 },
        read: { _ in
          XCTFail()
          return 0
        }))
  }

  func testMultiQueueFieldIsInsideTheConsistentGeneration() {
    var b = [UInt8](repeating: 0, count: 64)
    b[0] = 100
    b[34] = 4
    var generation: UInt32 = 0
    var reads = 0
    let unstable = BlockConfiguration.snapshot(
      features: virtioBlockMqFeature, configBytes: 64,
      generation: {
        defer { generation += 1 }
        return generation
      },
      read: {
        reads += 1
        return b[$0]
      })
    // A continually changing generation never becomes evidence.
    XCTAssertNil(unstable)

    // One change mid-read restarts the snapshot; the stable retry wins.
    var calls = 0
    let recovered = BlockConfiguration.snapshot(
      features: virtioBlockMqFeature, configBytes: 64,
      generation: {
        calls += 1
        return calls <= 2 ? UInt32(calls) : 9
      },
      read: { b[$0] })
    XCTAssertEqual(recovered?.queueCount, 4)
    XCTAssertGreaterThan(reads, 0)
  }

  func testQueueCountSurvivesRangeAndLimitFields() {
    // Discard and write-zeroes reach further into the window than
    // num_queues; one consistent snapshot carries all three.
    var b = [UInt8](repeating: 0, count: 64)
    b[0] = 100
    b[34] = 3
    b[36] = 8  // max_discard_sectors
    b[40] = 1  // max_discard_seg
    b[48] = 8  // max_write_zeroes_sectors
    b[52] = 1  // max_write_zeroes_seg
    let config = BlockConfiguration.snapshot(
      features: virtioBlockMqFeature | 0x2000 | 0x4000, configBytes: 64, generation: { 0 },
      read: { b[$0] })
    XCTAssertEqual(config?.queueCount, 3)
    XCTAssertNotNil(config?.discard)
    XCTAssertNotNil(config?.zero)
  }
}
