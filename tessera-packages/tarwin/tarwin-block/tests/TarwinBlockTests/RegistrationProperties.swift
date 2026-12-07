import TarwinBlockWire
import XCTest

final class BlockRegistrationPropertyTests: XCTestCase {
  private func makeLimits(
    physical: UInt32 = 4096, optimal: UInt64 = 16,
    cache: BlockWriteCache = .writeBack, zoneBlocks: UInt64 = 0,
    zoneModel: BlockZoneModel = .none,
    encryption: BlockInlineEncryption = .none, keySlots: UInt32 = 0
  ) -> BlockLimits? {
    BlockLimits(
      capacity: 1024, blockBytes: 4096, maxVectors: 8, flush: true, fua: true,
      discard: true, zero: true, readOnly: false, zoneBlocks: zoneBlocks,
      physicalBlockBytes: physical, optimalTransferBlocks: optimal, writeCache: cache,
      zoneModel: zoneModel, inlineEncryption: encryption, inlineKeySlots: keySlots)
  }

  func testLegacyZonedShapeMeansHostManagedModel() {
    XCTAssertEqual(makeLimits(zoneBlocks: 8)?.zoneModel, .hostManaged)
  }

  func testPhysicalBlockSizeMustBeAnIntegralNumberOfLogicalBlocks() {
    XCTAssertNil(makeLimits(physical: 6144))
  }

  func testOptimalTransferMustFitTheDevice() {
    XCTAssertNil(makeLimits(optimal: 1025))
  }

  func testInlineEncryptionFormAndKeyslotsAreOneDeclaration() {
    XCTAssertNil(makeLimits(encryption: .aes256XtsWrappedKeys, keySlots: 0))
  }

  func testZoneModelCannotAppearWithoutZoneGeometry() {
    XCTAssertNil(makeLimits(zoneBlocks: 0, zoneModel: .hostAware))
  }

  func testHostAwareZoneModelIsDistinctRegistrationEvidence() {
    let hostAware = makeLimits(zoneBlocks: 8, zoneModel: .hostAware)!
    let hostManaged = makeLimits(zoneBlocks: 8, zoneModel: .hostManaged)!
    XCTAssertEqual(hostAware.zoneModel, .hostAware)
    XCTAssertNotEqual(hostAware, hostManaged)
    let registration = BlockDeviceRegistration(limits: hostAware, queueCount: 2, queueDepth: 4)!
    XCTAssertEqual(BlockDeviceRegistration(record: registration.record()), registration)
  }

  func testHealthReportRoundTripsExactEvidence() {
    let health = BlockDeviceHealth(
      generation: 7, wearMilliPercent: 42_500, temperatureMilliKelvin: 318_150,
      mediaErrors: 3, selfTest: .passed)!
    XCTAssertEqual(BlockDeviceHealth(record: health.record()), health)
  }

  func testHealthReportRejectsReservedWords() {
    var record = BlockDeviceHealth(
      generation: 7, wearMilliPercent: 0, temperatureMilliKelvin: 0,
      mediaErrors: 0, selfTest: .unknown)!.record()
    record.words[8] = 1
    XCTAssertNil(BlockDeviceHealth(record: record))
  }

  func testHealthReportRejectsZeroGeneration() {
    XCTAssertNil(BlockDeviceHealth(
      generation: 0, wearMilliPercent: 0, temperatureMilliKelvin: 0,
      mediaErrors: 0, selfTest: .unknown))
  }

  func testControlDecodeSeparatesRegistrationHealthAndDataOperations() {
    let limits = makeLimits()!
    let registration = BlockDeviceRegistration(limits: limits, queueCount: 2, queueDepth: 4)!
    let health = BlockDeviceHealth(
      generation: 1, wearMilliPercent: 0, temperatureMilliKelvin: 0,
      mediaErrors: 0, selfTest: .running)!
    let request = BlockRequest(
      id: 1, epoch: 1, lba: 0, blocks: 0, queue: 0, op: .flush, qos: .standard,
      payload: BlockPayload())!
    XCTAssertTrue(
      BlockControlRecord(record: registration.record()) == .registration(registration)
        && BlockControlRecord(record: health.record()) == .health(health)
        && BlockControlRecord(record: request.record()) == nil)
  }
}
