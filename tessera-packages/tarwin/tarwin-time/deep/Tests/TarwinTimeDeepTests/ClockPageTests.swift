import TarwinTime
import TarwinTimeDeep
import XCTest

final class DeepClockPageTests: XCTestCase {
  private func start(counter: UInt64 = 0) -> DeepClockStart? {
    DeepClockStart(
      calibration: CalibratedCounter(frequency: 1_000_000_000, evidence: .reported),
      reference: nil, originCounter: counter)
  }

  private func makeClock(
    bytes: UnsafeMutableRawBufferPointer, start: DeepClockStart
  ) -> DeepTimePageClock? {
    DeepTimePageClock(
      freshPage: bytes, start: start, clockResource: 7, powerResource: 9,
      verificationCounter: { 0 })
  }

  func testInitialPublicationIsReadableWithoutALock() throws {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { bytes.deallocate() }
    let clockStart = try XCTUnwrap(start())
    guard let clock = makeClock(bytes: bytes, start: clockStart) else {
      XCTFail("clock refused")
      return
    }
    let time = try XCTUnwrap(clock.read(counter: { 100 }))
    XCTAssertEqual(time.monotonic, 100)
    XCTAssertEqual(time.boot, 100)
    XCTAssertNil(time.utc)
    XCTAssertEqual(clock.resolution, 1)
    XCTAssertEqual(clock.page.count, bytes.count)
  }

  func testSuspendAndResumeStopMonotonicButCarrySleepInBoot() throws {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { bytes.deallocate() }
    guard var clock = makeClock(bytes: bytes, start: try XCTUnwrap(start())) else {
      XCTFail("clock refused")
      return
    }

    XCTAssertFalse(clock.suspend(counter: 100, authorizedBy: 7))
    XCTAssertTrue(clock.suspend(counter: 100, authorizedBy: 9))
    XCTAssertNil(clock.read(counter: { 100 }))
    XCTAssertTrue(clock.resume(counter: 200, sleptNS: 1_000, authorizedBy: 9))

    let time = try XCTUnwrap(clock.read(counter: { 200 }))
    XCTAssertEqual(time.monotonic, 100)
    XCTAssertEqual(time.boot, 1_100)
  }

  func testUTCChangesRequireTheClockResourceAndPublishBeforeReplanning() throws {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { bytes.deallocate() }
    guard var clock = makeClock(bytes: bytes, start: try XCTUnwrap(start())) else {
      XCTFail("clock refused")
      return
    }
    XCTAssertFalse(clock.stepUTC(to: 10_000, counter: 0, authorizedBy: 9))

    var observedUTC: UInt64? = nil
    XCTAssertTrue(clock.stepUTC(to: 10_000, counter: 0, authorizedBy: 7) { clocks, counter in
      observedUTC = clocks.read(counter: counter)?.utc
    })
    XCTAssertEqual(observedUTC, 10_000)
    let time = try XCTUnwrap(clock.read(counter: { 100 }))
    XCTAssertEqual(time.utc, 10_100)

    XCTAssertTrue(clock.slewUTC(by: 1_000, counter: 100, authorizedBy: 7))
    let initial = try XCTUnwrap(clock.read(counter: { 100 })?.utc)
    let later = try XCTUnwrap(clock.read(counter: { 1_000_100 })?.utc)
    XCTAssertGreaterThanOrEqual(later, initial)
    XCTAssertLessThanOrEqual(later - initial, 1_001_000)
  }

  func testResolutionIsTheCeilingEvenAboveTheNanosecondScale() throws {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { bytes.deallocate() }
    let start = try XCTUnwrap(DeepClockStart(
      calibration: CalibratedCounter(frequency: .max, evidence: .reported),
      reference: nil, originCounter: 0))
    guard let clock = makeClock(bytes: bytes, start: start) else {
      XCTFail("clock refused")
      return
    }
    XCTAssertEqual(clock.resolution, 1)
  }

  /// A process-visible clock read is the hot path of every LibTessera time
  /// call. It is a bounded sequence-check read of ten words, never a lock or
  /// a scan, however often the kernel updates the writer-side snapshot.
  func testTimePageReadBenchmark() throws {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { bytes.deallocate() }
    guard var clock = makeClock(bytes: bytes, start: try XCTUnwrap(start())) else {
      XCTFail("clock refused")
      return
    }
    var observed = UInt64(0)
    withUnsafeMutablePointer(to: &clock) { clockPointer in
      measure {
        for _ in 0..<1_024 {
          observed &+= clockPointer.pointee.read(counter: { 100 })?.monotonic ?? 0
        }
      }
    }
    XCTAssertNotEqual(observed, 0)
  }

  func testKernelSnapshotIsAvailableForTimerPlanning() throws {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 16_384, alignment: 16_384)
    defer { bytes.deallocate() }
    guard let clock = makeClock(bytes: bytes, start: try XCTUnwrap(start())) else {
      XCTFail("clock refused")
      return
    }
    let monotonic = clock.withKernelClocks(counter: 40) { clocks, counter in
      clocks.read(counter: counter)?.monotonic ?? .max
    }
    XCTAssertEqual(monotonic, 40)
  }
}
