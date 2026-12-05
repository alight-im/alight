import Synchronization
import TarwinPower
import XCTest

final class PowerPageTests: XCTestCase {
  func sample(_ time: UInt64) -> PowerSample {
    PowerSample(
      percent: 72, state: 2, external: 1, thermal: .serious, lowPower: true, timeToEmpty: 0,
      timeToFull: 1_234_567, drawMilliwatts: 3456, cpuThrottle: 25, gpuThrottle: 7, updated: time)!
  }
  func testPublicationMatchesLibTesseraOffsetsAndPublishesBeforeSignal() throws {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    var writer = PowerPageWriter(initializing: page)!
    XCTAssertNil(readPowerPage(UnsafeRawBufferPointer(page)))
    let value = sample(101)
    var notifications = 0
    XCTAssertTrue(
      writer.publish(value) {
        notifications += 1
        XCTAssertEqual(readPowerPage(UnsafeRawBufferPointer(page)), value)
      })
    // Decode independent little-endian fields as a read-only client would.
    func word(_ at: Int, _ width: Int) -> UInt64 {
      (0..<width).reduce(0) { $0 | UInt64(page[at + $1]) << ($1 * 8) }
    }
    XCTAssertEqual(
      [
        word(0, 4), word(4, 4), word(8, 4), word(12, 4), word(16, 8), word(24, 8), word(32, 8),
        word(40, 4), word(44, 4), word(48, 4), word(52, 4), word(56, 8), word(64, 8),
      ],
      [72, 2, 1, 2, 1, 0, 1_234_567, 3456, 25, 7, 0, 101, 2])
    XCTAssertTrue(page[72...].allSatisfy { $0 == 0 })
    XCTAssertFalse(writer.publish(sample(100)) { notifications += 1 })
    XCTAssertEqual(notifications, 1)
    XCTAssertEqual(readPowerPage(UnsafeRawBufferPointer(page)), value)
  }
  func testInterruptedWriterAndCorruptRecordsAreNeverReturned() {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    var writer = PowerPageWriter(initializing: page)!
    XCTAssertTrue(writer.publish(sample(42)) {})
    let w = page.baseAddress!.assumingMemoryBound(to: Atomic<UInt64>.self)
    w[8].store(3, ordering: .sequentiallyConsistent)
    XCTAssertNil(readPowerPage(UnsafeRawBufferPointer(page)))
    w[2].store(256, ordering: .sequentiallyConsistent)
    w[8].store(4, ordering: .sequentiallyConsistent)
    XCTAssertNil(readPowerPage(UnsafeRawBufferPointer(page)))

    // Every range-checked LibTessera field is validated by the client reader,
    // not merely by the writer's constructor. Restore each word before moving
    // to the next corruption so exactly one bound is broken at a time.
    func corrupt(_ index: Int, _ value: UInt64, _ check: () -> Void) {
      let original = w[index].load(ordering: .sequentiallyConsistent)
      w[index].store(value, ordering: .sequentiallyConsistent)
      check()
      w[index].store(original, ordering: .sequentiallyConsistent)
    }
    w[2].store(1, ordering: .sequentiallyConsistent)
    w[8].store(2, ordering: .sequentiallyConsistent)
    corrupt(0, UInt64(101) | UInt64(2) << 32) {
      XCTAssertNil(readPowerPage(UnsafeRawBufferPointer(page)))
    }
    corrupt(0, UInt64(72) | UInt64(5) << 32) {
      XCTAssertNil(readPowerPage(UnsafeRawBufferPointer(page)))
    }
    corrupt(1, UInt64(5) | UInt64(2) << 32) {
      XCTAssertNil(readPowerPage(UnsafeRawBufferPointer(page)))
    }
    corrupt(5, UInt64(3456) | UInt64(101) << 32) {
      XCTAssertNil(readPowerPage(UnsafeRawBufferPointer(page)))
    }
    corrupt(6, 101) {
      XCTAssertNil(readPowerPage(UnsafeRawBufferPointer(page)))
    }
    XCTAssertEqual(readPowerPage(UnsafeRawBufferPointer(page)), sample(42))

    w[8].store(UInt64.max - 1, ordering: .sequentiallyConsistent)
    XCTAssertFalse(writer.publish(sample(43)) { XCTFail() })
    XCTAssertNil(readPowerPage(UnsafeRawBufferPointer(rebasing: page[1...])))
  }

  func testThermalPublicationPreservesTheRestOfThePowerSample() throws {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    var writer = PowerPageWriter(initializing: page)!
    var notifications = 0

    // The thermal producer never invents the power-service baseline.
    XCTAssertFalse(
      writer.publishThermalState(.critical, cpuThrottle: 80, updated: 1) { notifications += 1 })
    XCTAssertEqual(notifications, 0)
    XCTAssertNil(readPowerPage(UnsafeRawBufferPointer(page)))

    let baseline = sample(100)
    XCTAssertTrue(writer.publish(baseline) {})
    XCTAssertTrue(
      writer.publishThermalState(.fair, cpuThrottle: 12, updated: 140) {
        notifications += 1
        XCTAssertEqual(
          readPowerPage(UnsafeRawBufferPointer(page)),
          PowerSample(
            percent: baseline.percent, state: baseline.state, external: baseline.external,
            thermal: .fair, lowPower: baseline.lowPower,
            timeToEmpty: baseline.timeToEmpty, timeToFull: baseline.timeToFull,
            drawMilliwatts: baseline.drawMilliwatts, cpuThrottle: 12,
            gpuThrottle: baseline.gpuThrottle, updated: 140))
      })
    XCTAssertEqual(notifications, 1)

    // A bad throttle or an older evaluation cannot erase the good page.
    XCTAssertFalse(
      writer.publishThermalState(.critical, cpuThrottle: 101, updated: 141) { notifications += 1 })
    XCTAssertFalse(
      writer.publishThermalState(.critical, cpuThrottle: 80, updated: 139) { notifications += 1 })
    XCTAssertEqual(notifications, 1)
    let published = try XCTUnwrap(readPowerPage(UnsafeRawBufferPointer(page)))
    XCTAssertEqual(published.thermal, .fair)
    XCTAssertEqual(published.cpuThrottle, 12)
    XCTAssertEqual(published.gpuThrottle, baseline.gpuThrottle)
    XCTAssertEqual(published.percent, baseline.percent)
    XCTAssertEqual(published.updated, 140)
  }

  func testServicePublicationPreservesTheKernelThermalFields() throws {
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 4096)
    defer { page.deallocate() }
    var writer = PowerPageWriter(initializing: page)!
    var notifications = 0

    // The first baseline takes the thermal band it is stamped with and no
    // CPU throttle; the service never states either.
    XCTAssertTrue(
      writer.publishServiceState(
        percent: 88, state: 2, external: 1, lowPower: false, timeToEmpty: 3_000,
        timeToFull: 0, drawMilliwatts: 4_000, gpuThrottle: 9, thermal: .critical,
        updated: 100) { notifications += 1 })
    XCTAssertEqual(notifications, 1)
    var published = try XCTUnwrap(readPowerPage(UnsafeRawBufferPointer(page)))
    XCTAssertEqual(published.percent, 88)
    XCTAssertEqual(published.thermal, .critical)
    XCTAssertEqual(published.cpuThrottle, 0)
    XCTAssertEqual(published.gpuThrottle, 9)

    // The thermal revision's band and throttle survive the next service
    // publication, whose own facts replace the earlier ones.
    XCTAssertTrue(writer.publishThermalState(.fair, cpuThrottle: 30, updated: 200) {})
    XCTAssertTrue(
      writer.publishServiceState(
        percent: 60, state: 1, external: 0, lowPower: true, timeToEmpty: 1_000,
        timeToFull: 500, drawMilliwatts: 2_000, gpuThrottle: 3, thermal: .nominal,
        updated: 300) { notifications += 1 })
    published = try XCTUnwrap(readPowerPage(UnsafeRawBufferPointer(page)))
    XCTAssertEqual(published.thermal, .fair)
    XCTAssertEqual(published.cpuThrottle, 30)
    XCTAssertEqual(published.percent, 60)
    XCTAssertEqual(published.lowPower, true)
    XCTAssertEqual(published.updated, 300)
    XCTAssertEqual(notifications, 2)

    // Out-of-range fields and a regressing clock change nothing.
    for bad in [(percent: UInt32(101), gpu: UInt32(9)), (percent: UInt32(88), gpu: UInt32(101))] {
      XCTAssertFalse(
        writer.publishServiceState(
          percent: bad.percent, state: 2, external: 1, lowPower: false, timeToEmpty: 0,
          timeToFull: 0, drawMilliwatts: 0, gpuThrottle: bad.gpu, thermal: .nominal,
          updated: 400) { notifications += 1 })
    }
    XCTAssertFalse(
      writer.publishServiceState(
        percent: 88, state: 5, external: 1, lowPower: false, timeToEmpty: 0,
        timeToFull: 0, drawMilliwatts: 0, gpuThrottle: 0, thermal: .nominal,
        updated: 400) { notifications += 1 })
    XCTAssertFalse(
      writer.publishServiceState(
        percent: 88, state: 2, external: 5, lowPower: false, timeToEmpty: 0,
        timeToFull: 0, drawMilliwatts: 0, gpuThrottle: 0, thermal: .nominal,
        updated: 400) { notifications += 1 })
    XCTAssertFalse(
      writer.publishServiceState(
        percent: 88, state: 2, external: 1, lowPower: false, timeToEmpty: 0,
        timeToFull: 0, drawMilliwatts: 0, gpuThrottle: 0, thermal: .nominal,
        updated: 299) { notifications += 1 })
    XCTAssertEqual(notifications, 2)
    published = try XCTUnwrap(readPowerPage(UnsafeRawBufferPointer(page)))
    XCTAssertEqual(published.percent, 60)
    XCTAssertEqual(published.updated, 300)

    // The unknown battery percentage is representable.
    XCTAssertTrue(
      writer.publishServiceState(
        percent: .max, state: 2, external: 1, lowPower: false, timeToEmpty: 0,
        timeToFull: 0, drawMilliwatts: 0, gpuThrottle: 0, thermal: .nominal,
        updated: 400) { notifications += 1 })
    XCTAssertEqual(readPowerPage(UnsafeRawBufferPointer(page))?.percent, .max)
  }
}
