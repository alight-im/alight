import TarwinBlockWire
import TarwinIPC
import XCTest

@testable import TarwinBlock

final class BlockRegistrationTests: XCTestCase {
  private func limits() -> BlockLimits {
    BlockLimits(
      capacity: 4096, blockBytes: 4096, maxVectors: 33, flush: true, fua: true,
      discard: true, zero: true, readOnly: false, atomicUnit: 2, zoneBlocks: 128,
      physicalBlockBytes: 8192, optimalTransferBlocks: 32, writeCache: .writeBack,
      zoneModel: .hostManaged, inlineEncryption: .aes256XtsWrappedKeys, inlineKeySlots: 4)!
  }

  func testRegistrationRecordRoundTripsTheEntireDeviceShape() {
    let registration = BlockDeviceRegistration(limits: limits(), queueCount: 7, queueDepth: 23)!
    XCTAssertEqual(BlockDeviceRegistration(record: registration.record()), registration)
  }

  func testRegistrationRecordSurvivesThe64ByteControlRingRecordBoundary() {
    let registration = BlockDeviceRegistration(limits: limits(), queueCount: 7, queueDepth: 23)!
    let encoded = registration.record()
    var transported = RingRecord()
    // A 64-byte ring record carries exactly sixteen u32 words. The control
    // plane must not silently lose inline-encryption or cache truth at that
    // transport boundary.
    for index in 0..<16 { transported.words[index] = encoded.words[index] }
    XCTAssertEqual(BlockDeviceRegistration(record: transported), registration)
  }

  func testRegistrationRecordRejectsMalformedReservedAndImpossibleShape() {
    var row = BlockDeviceRegistration(limits: limits(), queueCount: 7, queueDepth: 23)!.record()
    let valid = BlockDeviceRegistration(record: row) != nil
    row.words[18] = 1
    let reserved = BlockDeviceRegistration(record: row) == nil
    row.words[18] = 0
    row.words[9] = 0
    let depth = BlockDeviceRegistration(record: row) == nil
    row.words[9] = 23
    row.words[1] |= 1 << 10
    let feature = BlockDeviceRegistration(record: row) == nil
    row.words[1] &= ~(1 << 10)
    row.words[0] = 1 | 1 << 16
    let dataRingRequestKind = BlockDeviceRegistration(record: row) == nil
    XCTAssertTrue(valid && reserved && depth && feature && dataRingRequestKind)
  }

  func testRegisteredShapeConstructsASchedulerWithoutGeometryDrift() {
    let registration = BlockDeviceRegistration(limits: limits(), queueCount: 2, queueDepth: 3)!
    let slab = BlockTestSlotSlab(count: 8)
    guard var queue = registration.makeQueue(pendingLimit: 8, slots: slab.slots) else {
      XCTFail("registered shape did not construct over a sufficient slab")
      return
    }
    let accepted = queue.enqueue(
      BlockCommand(op: .atomic, lba: 256, blocks: 2, qos: .interactive, queue: 1))
    XCTAssertEqual(accepted, 1)
  }

  func testRegisteredShapeRefusesASlabTooNarrowForItsQueueCount() {
    let registration = BlockDeviceRegistration(limits: limits(), queueCount: 9, queueDepth: 3)!
    let slab = BlockTestSlotSlab(count: 8)
    let created = registration.makeQueue(pendingLimit: 8, slots: slab.slots) != nil
    XCTAssertFalse(created)
  }
}
