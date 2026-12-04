import TarwinTime
import XCTest

@testable import TarwinSched

private final class AccountingClockFixture {
  let laneStorage: UnsafeMutableBufferPointer<CPUTimeLane>
  let processClock: UnsafeMutablePointer<ProcessCPUTime>
  private let threadClocks: UnsafeMutablePointer<ThreadCPUTime>
  private let threadCapacity: Int
  private var initializedThreads = 0

  init(process: UInt64, lanes: Int, threads: Int) {
    laneStorage = UnsafeMutableBufferPointer<CPUTimeLane>.allocate(capacity: lanes)
    laneStorage.initialize(repeating: CPUTimeLane())
    processClock = UnsafeMutablePointer<ProcessCPUTime>.allocate(capacity: 1)
    processClock.initialize(to: ProcessCPUTime(
      id: process, frequency: 1_000_000_000, lanes: laneStorage)!)
    threadClocks = UnsafeMutablePointer<ThreadCPUTime>.allocate(capacity: threads)
    threadCapacity = threads
  }

  deinit {
    processClock.deinitialize(count: 1)
    for index in 0..<initializedThreads {
      threadClocks.advanced(by: index).deinitialize(count: 1)
    }
    threadClocks.deallocate()
    processClock.deallocate()
    laneStorage.deallocate()
  }

  func thread(_ id: UInt64, process: UInt64) -> UnsafeMutablePointer<ThreadCPUTime>? {
    guard initializedThreads < threadCapacity,
      let clock = ThreadCPUTime(id: id, process: process)
    else { return nil }
    let pointer = threadClocks.advanced(by: initializedThreads)
    pointer.initialize(to: clock)
    initializedThreads += 1
    return pointer
  }
}

private func accountingIndexCapacity(_ capacity: Int) -> Int {
  var result = 1
  while result < capacity { result <<= 1 }
  return result
}

private func withAccountingBinding<Result>(
  capacity: Int,
  _ body: (inout FixedCPUAccountingBinding) throws -> Result
) rethrows -> Result {
  var slots = [CPUAccountingBindingSlot](repeating: CPUAccountingBindingSlot(), count: capacity)
  var index = [Int](repeating: -1, count: accountingIndexCapacity(capacity))
  return try slots.withUnsafeMutableBufferPointer { storage in
    try index.withUnsafeMutableBufferPointer { buckets in
      var binding = FixedCPUAccountingBinding(storage: storage, index: buckets)
      return try body(&binding)
    }
  }
}

final class CPUAccountingDirectoryTests: XCTestCase {
  func testRunOpensClosesAndCannotBeReplayed() throws {
    let fixture = AccountingClockFixture(process: 77, lanes: 2, threads: 1)
    let thread = try XCTUnwrap(fixture.thread(10, process: 77))
    try withAccountingBinding(capacity: 4) { binding in
      XCTAssertTrue(
        binding.bind(
          thread: 10, process: 77, threadClock: thread, processClock: fixture.processClock))
      XCTAssertTrue(binding.isBound(10))

      let run = try XCTUnwrap(binding.begin(thread: 10, cpu: 0, counter: 100))
      XCTAssertEqual(run.thread, 10)
      XCTAssertEqual(run.process, 77)
      XCTAssertEqual(run.cpu, 0)
      XCTAssertNil(binding.begin(thread: 10, cpu: 0, counter: 110))
      XCTAssertTrue(binding.end(run, counter: 160))
      XCTAssertFalse(binding.end(run, counter: 170))
      XCTAssertEqual(fixture.processClock.pointee.threadNanoseconds(thread.pointee) { _ in 0 }, 60)
      XCTAssertEqual(fixture.processClock.pointee.processNanoseconds { _ in 0 }, 60)
    }
  }

  func testParallelLanesAndUnbindLifecycle() throws {
    let fixture = AccountingClockFixture(process: 77, lanes: 2, threads: 2)
    let first = try XCTUnwrap(fixture.thread(10, process: 77))
    let second = try XCTUnwrap(fixture.thread(20, process: 77))
    try withAccountingBinding(capacity: 4) { binding in
      XCTAssertTrue(
        binding.bind(
          thread: 10, process: 77, threadClock: first, processClock: fixture.processClock))
      XCTAssertTrue(
        binding.bind(
          thread: 20, process: 77, threadClock: second, processClock: fixture.processClock))
      let firstRun = try XCTUnwrap(binding.begin(thread: 10, cpu: 0, counter: 100))
      let secondRun = try XCTUnwrap(binding.begin(thread: 20, cpu: 1, counter: 110))
      XCTAssertFalse(binding.unbind(thread: 10))
      XCTAssertTrue(binding.end(firstRun, counter: 160))
      XCTAssertTrue(binding.end(secondRun, counter: 180))
      XCTAssertEqual(fixture.processClock.pointee.processNanoseconds { _ in 0 }, 130)
      XCTAssertTrue(binding.unbind(thread: 10))
      XCTAssertFalse(binding.isBound(10))
      XCTAssertNil(binding.begin(thread: 10, cpu: 0, counter: 200))
      XCTAssertTrue(binding.unbind(thread: 20))
      XCTAssertEqual(binding.liveCount, 0)
    }
  }

  func testWrongIdentitiesDuplicateAndMalformedIndexFailClosed() throws {
    let fixture = AccountingClockFixture(process: 77, lanes: 1, threads: 2)
    let thread = try XCTUnwrap(fixture.thread(10, process: 77))
    let other = try XCTUnwrap(fixture.thread(11, process: 77))
    try withAccountingBinding(capacity: 2) { binding in
      XCTAssertFalse(
        binding.bind(
          thread: 12, process: 77, threadClock: thread, processClock: fixture.processClock))
      XCTAssertFalse(
        binding.bind(
          thread: 10, process: 78, threadClock: thread, processClock: fixture.processClock))
      XCTAssertTrue(
        binding.bind(
          thread: 10, process: 77, threadClock: thread, processClock: fixture.processClock))
      XCTAssertFalse(
        binding.bind(
          thread: 10, process: 77, threadClock: other, processClock: fixture.processClock))
      XCTAssertEqual(binding.liveCount, 1)
    }

    var slots = [CPUAccountingBindingSlot](repeating: CPUAccountingBindingSlot(), count: 2)
    var undersized = [Int](repeating: -1, count: 1)
    try slots.withUnsafeMutableBufferPointer { storage in
      try undersized.withUnsafeMutableBufferPointer { buckets in
        var binding = FixedCPUAccountingBinding(storage: storage, index: buckets)
        XCTAssertFalse(
          binding.bind(
            thread: 10, process: 77, threadClock: thread, processClock: fixture.processClock))
      }
    }
  }
}
