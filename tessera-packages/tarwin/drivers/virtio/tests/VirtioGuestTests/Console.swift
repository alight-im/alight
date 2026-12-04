import XCTest

@testable import VirtioGuest

final class ConsoleTests: XCTestCase {
  func testNegotiationMaskNeverAcknowledgesMultiportOrReservedBits() {
    let mask = virtioConsoleDeviceBits()
    XCTAssertEqual(mask & virtioConsoleMultiportFeature, 0)
    XCTAssertNotEqual(mask & virtioConsoleSizeFeature, 0)
    XCTAssertNotEqual(mask & virtioConsoleEmergencyWriteFeature, 0)
    // No bits outside the console's own device feature space: bits 0...2 are
    // all of them, and only SIZE and EMERG_WR are inside the mask.
    XCTAssertEqual(mask & ~7, 0)
    XCTAssertEqual(mask, virtioConsoleSizeFeature | virtioConsoleEmergencyWriteFeature)
  }

  func testSnapshotReadsExactLittleEndianSizeInsideOneGeneration() {
    var bytes = [UInt8](repeating: 0, count: 12)
    bytes[0] = 0x50
    bytes[1] = 0x00  // 80 columns
    bytes[2] = 0x19
    bytes[3] = 0x00  // 25 rows
    var reads: [Int] = []
    let snapshot = ConsoleConfiguration.snapshot(
      features: virtioConsoleSizeFeature | virtioConsoleEmergencyWriteFeature,
      configBytes: 12, generation: { 7 }, read: {
        reads.append($0)
        return bytes[$0]
      })
    XCTAssertEqual(snapshot?.size, ConsoleSize(columns: 80, rows: 25))
    XCTAssertEqual(snapshot?.emergencyWrite, true)
    // Exactly the four contracted bytes, at their exact offsets, read once.
    XCTAssertEqual(reads, [0, 1, 2, 3])
  }

  func testSnapshotWithoutSizeFeatureNeverReadsConfigurationBytes() {
    let snapshot = ConsoleConfiguration.snapshot(
      features: virtioConsoleEmergencyWriteFeature, configBytes: 12, generation: { 3 },
      read: { _ in
        XCTFail("no configuration byte is meaningful without SIZE")
        return 0
      })
    XCTAssertNil(snapshot?.size)
    XCTAssertEqual(snapshot?.emergencyWrite, true)
    let plain = ConsoleConfiguration.snapshot(
      features: 0, configBytes: 12, generation: { 3 },
      read: { _ in
        XCTFail()
        return 0
      })
    XCTAssertNil(plain?.size)
    XCTAssertEqual(plain?.emergencyWrite, false)
  }

  func testSizedSnapshotRefusesAShortWindow() {
    for length: UInt64 in [0, 1, 2, 3] {
      XCTAssertNil(
        ConsoleConfiguration.snapshot(
          features: virtioConsoleSizeFeature, configBytes: length, generation: { 1 },
          read: { _ in 0 }))
    }
    XCTAssertNotNil(
      ConsoleConfiguration.snapshot(
        features: virtioConsoleSizeFeature, configBytes: 4, generation: { 1 }, read: { _ in 0 }))
  }

  func testSnapshotRetriesAChangingGenerationAndEventuallyRefuses() {
    // First attempt reads generations 0 then 1 (mismatch), the retry reads 2
    // then 2 (stable): the answer comes from the consistent pair.
    var script: [UInt32] = [0, 1, 2, 2]
    let snapshot = ConsoleConfiguration.snapshot(
      features: virtioConsoleSizeFeature, configBytes: 4,
      generation: { script.isEmpty ? 99 : script.removeFirst() },
      read: { _ in 0 })
    XCTAssertNotNil(snapshot)
    // A generation that never stabilizes refuses rather than inventing
    // dimensions: eight attempts and out.
    var generations = 0
    let unstable = ConsoleConfiguration.snapshot(
      features: virtioConsoleSizeFeature, configBytes: 4,
      generation: {
        generations += 1
        return UInt32(generations)
      },
      read: { _ in 0 })
    XCTAssertNil(unstable)
    XCTAssertEqual(generations, 16)
  }

  func testEmergencyWriterNeedsTheNegotiatedFeature() {
    XCTAssertNil(ConsoleEmergencyWriter(features: 0))
    XCTAssertNil(ConsoleEmergencyWriter(features: virtioConsoleSizeFeature))
    XCTAssertNotNil(ConsoleEmergencyWriter(features: virtioConsoleEmergencyWriteFeature))
    XCTAssertNotNil(
      ConsoleEmergencyWriter(
        features: virtioConsoleEmergencyWriteFeature | virtioConsoleSizeFeature))
  }

  func testEmergencyWriterEmitsOneExactStorePerByteInOrder() {
    var writer = ConsoleEmergencyWriter(features: virtioConsoleEmergencyWriteFeature)!
    var stores: [(offset: Int, value: UInt32)] = []
    let count = writer.write([UInt8]("OK\r\n".utf8)) { offset, value in
      stores.append((offset, value))
      return true
    }
    XCTAssertEqual(count, 4)
    XCTAssertEqual(writer.count, 4)
    XCTAssertEqual(stores.map(\.offset), [8, 8, 8, 8])
    XCTAssertEqual(stores.map(\.value), [0x4f, 0x4b, 0x0d, 0x0a])
  }

  func testEmergencyWriterStopsAtARefusedStoreAndNeverRepeatsAByte() {
    var writer = ConsoleEmergencyWriter(features: virtioConsoleEmergencyWriteFeature)!
    var values: [UInt32] = []
    // The second store refuses; the byte sequence stops there with the first
    // byte written exactly once and the refused byte never emitted.
    let count = writer.write([0x41, 0x42, 0x43]) { _, value in
      if values.count == 1 { return false }
      values.append(value)
      return true
    }
    XCTAssertEqual(count, 1)
    XCTAssertEqual(values, [0x41])
    XCTAssertEqual(writer.count, 1)
    // Retrying writes the refused byte next, not the emitted one again.
    XCTAssertTrue(writer.writeByte(0x42) { _, value in
      values.append(value)
      return true
    })
    XCTAssertEqual(values, [0x41, 0x42])
    XCTAssertEqual(writer.count, 2)
    // A refused single-byte write reports false and advances nothing.
    XCTAssertFalse(writer.writeByte(0x43) { _, _ in false })
    XCTAssertEqual(writer.count, 2)
  }

  func testConsoleQueueAssignmentIsTheArchitectedPortZeroPair() {
    XCTAssertEqual(ConsoleQueues.receive, 0)
    XCTAssertEqual(ConsoleQueues.transmit, 1)
    // The byte-stream channel indices agree with the architected pair.
    XCTAssertEqual(ByteChannel.consoleReceive.index, ConsoleQueues.receive)
    XCTAssertEqual(ByteChannel.consoleTransmit.index, ConsoleQueues.transmit)
  }
}
