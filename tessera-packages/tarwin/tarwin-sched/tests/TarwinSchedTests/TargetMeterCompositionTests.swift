import TarwinSched
import XCTest

/// Aligned raw backing for boot-composition tests. The byte buffer remains
/// pinned for exactly as long as the meter handles the test vends.
private final class TargetCompositionBacking {
  let raw: UnsafeMutableRawBufferPointer
  let words: UnsafeMutableBufferPointer<UInt64>

  init?(cpuCount: Int, extraWords: Int = 0, offsetWords: Int = 0, shortByOne: Bool = false) {
    guard let needed = SchedulerTargetMeterComposition.storageWords(cpuCount: cpuCount)
    else { return nil }
    let count = needed + extraWords + offsetWords - (shortByOne ? 1 : 0)
    guard count > 0 else { return nil }
    raw = UnsafeMutableRawBufferPointer.allocate(
      byteCount: count * MemoryLayout<UInt64>.stride,
      alignment: SchedulerTargetMeterComposition.cacheLineBytes)
    raw.initializeMemory(as: UInt8.self, repeating: 0xa5)
    let aligned = raw.baseAddress!.bindMemory(to: UInt64.self, capacity: count)
    let shifted = aligned.advanced(by: offsetWords)
    words = UnsafeMutableBufferPointer(start: shifted, count: count - offsetWords)
  }

  deinit { raw.deallocate() }
}

/// Boot composition of section 12.11's fixed measurement storage. The same
/// layout serves embedded kernels, where boot pins memory, and the hosted
/// composition, which allocates that memory.
final class TargetMeterCompositionTests: XCTestCase {
  func testCompositionInitializesIndependentCPUMetersAndAggregateOnce() throws {
    let backing = try XCTUnwrap(TargetCompositionBacking(cpuCount: 2))
    let composition = try XCTUnwrap(unsafe SchedulerTargetMeterComposition(
      cpuCount: 2, storage: backing.words))

    XCTAssertEqual(composition.cpuCount, 2)
    let first = try XCTUnwrap(composition.meter(on: 0))
    let second = try XCTUnwrap(composition.meter(on: 1))
    XCTAssertNil(composition.meter(on: -1))
    XCTAssertNil(composition.meter(on: 2))

    // Garbage in pinned boot memory was initialized exactly once, while a
    // repeated access borrows the same meter rather than resetting it.
    XCTAssertEqual(first.interactiveWake.count, 0)
    first.recordWake(qos: SchedClass.interactive, nanoseconds: 23)
    let again = try XCTUnwrap(composition.meter(on: 0))
    XCTAssertEqual(again.interactiveWake.count, 1)
    XCTAssertEqual(again.interactiveWake.sum, 23)
    XCTAssertEqual(second.interactiveWake.count, 0)
    XCTAssertEqual(composition.aggregate.interactiveWake.count, 0)

    composition.aggregate.add(first)
    composition.aggregate.add(second)
    XCTAssertEqual(composition.aggregate.interactiveWake.count, 1)
    XCTAssertEqual(composition.aggregate.interactiveWake.sum, 23)
  }

  func testCompositionStorageGeometryIsExactAndOverflowChecked() throws {
    let one = try XCTUnwrap(SchedulerTargetMeterComposition.storageWords(cpuCount: 1))
    let two = try XCTUnwrap(SchedulerTargetMeterComposition.storageWords(cpuCount: 2))
    XCTAssertEqual(one, 2 * SchedulerTargetMeter.storageWords)
    XCTAssertEqual(two, 3 * SchedulerTargetMeter.storageWords)
    XCTAssertEqual(
      (SchedulerTargetMeter.storageWords * MemoryLayout<UInt64>.stride)
        % SchedulerTargetMeterComposition.cacheLineBytes,
      0)

    XCTAssertNil(SchedulerTargetMeterComposition.storageWords(cpuCount: 0))
    XCTAssertNil(SchedulerTargetMeterComposition.storageWords(cpuCount: -1))
    XCTAssertNil(SchedulerTargetMeterComposition.storageWords(
      cpuCount: SchedulerPlacementBoard.maximumCPUs + 1))
  }

  func testUndersizedOrMisalignedBootStorageIsRefusedBeforeUse() throws {
    let short = try XCTUnwrap(TargetCompositionBacking(cpuCount: 1, shortByOne: true))
    XCTAssertNil(unsafe SchedulerTargetMeterComposition(cpuCount: 1, storage: short.words))

    let misaligned = try XCTUnwrap(TargetCompositionBacking(
      cpuCount: 1, extraWords: 1, offsetWords: 1))
    XCTAssertNil(unsafe SchedulerTargetMeterComposition(cpuCount: 1, storage: misaligned.words))

    let invalid = try XCTUnwrap(TargetCompositionBacking(cpuCount: 1))
    XCTAssertNil(unsafe SchedulerTargetMeterComposition(cpuCount: 0, storage: invalid.words))
    XCTAssertNil(unsafe SchedulerTargetMeterComposition(cpuCount: -1, storage: invalid.words))
  }

  func testLargerPinnedStorageUsesItsAlignedPrefixAndLeavesPaddingOut() throws {
    let backing = try XCTUnwrap(TargetCompositionBacking(cpuCount: 1, extraWords: 17))
    let composition = try XCTUnwrap(unsafe SchedulerTargetMeterComposition(
      cpuCount: 1, storage: backing.words))
    let meter = try XCTUnwrap(composition.meter(on: 0))
    meter.recordSwitch(withinProcess: true, nanoseconds: 9)
    XCTAssertEqual(meter.switchWithinProcess.count, 1)
    XCTAssertEqual(composition.aggregate.switchWithinProcess.count, 0)
  }
}
