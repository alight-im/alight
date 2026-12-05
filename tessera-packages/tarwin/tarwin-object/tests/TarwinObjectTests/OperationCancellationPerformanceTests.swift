import XCTest
@testable import TarwinObject

final class OperationCancellationPerformanceTests: XCTestCase {
  /// Registering or terminally completing one operation must not scan the
  /// object's in-flight population. The benchmark keeps 8,191 unrelated live
  /// operations installed while repeatedly using the single free slot. A list
  /// scan or generation search would make every iteration visibly O(population).
  func testBeginAndCompleteBenchmarkAtScale() {
    let capacity = 8192
    let operations = UnsafeMutableBufferPointer<ObjectOperation>.allocate(capacity: capacity)
    let state = UnsafeMutablePointer<ObjectOperationState>.allocate(capacity: 1)
    state.initialize(to: ObjectOperationState())
    let buckets = UnsafeMutableBufferPointer<ObjectOperationHandleBucket>.allocate(capacity: 256)
    let portStorage = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    portStorage.initialize(to: 0x70E7)
    let set = ObjectOperationCancellationSet(operations: operations, state: state, handleBuckets: buckets)!
    let port = UnsafeRawPointer(portStorage)
    defer {
      set.drain { _ in }
      portStorage.deinitialize(count: 1)
      portStorage.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      operations.deinitialize()
      operations.deallocate()
      buckets.deinitialize()
      buckets.deallocate()
    }

    for i in 0..<(capacity - 1) {
      guard case .armed = set.begin(operation: UInt64(i), handleOwner: 77, handle: 7, key: UInt64(i), argument: 0, port: port)
      else { return XCTFail("benchmark setup filled early") }
    }
    XCTAssertEqual(set.armedCount(), capacity - 1)

    var completions: UInt64 = 0
    measureKernelOperations {
      for iteration in 0..<2048 {
        guard case .armed(let ticket) = set.begin(operation: UInt64(iteration), handleOwner: 77, handle: 7, key: UInt64(iteration), argument: 1, port: port)
        else { return XCTFail("benchmark registration failed") }
        XCTAssertTrue(set.complete(ticket) { completion in
          XCTAssertFalse(completion.cancelled)
          completions &+= 1
        })
      }
    }
    XCTAssertGreaterThanOrEqual(completions, 2048)
    XCTAssertEqual(completions % 2048, 0)
    XCTAssertEqual(set.armedCount(), capacity - 1)
  }

  /// Exact-handle close cancellation must use the handle index, not scan the
  /// object's whole in-flight population. Keep 8,191 unrelated operations live
  /// while repeatedly adding and cancelling one operation admitted through a
  /// fresh handle. The 256 caller-supplied buckets model a composition that
  /// scales bucket storage with its operation quota.
  func testExactHandleCancellationBenchmarkAtScale() {
    let capacity = 8192
    let operations = UnsafeMutableBufferPointer<ObjectOperation>.allocate(capacity: capacity)
    let state = UnsafeMutablePointer<ObjectOperationState>.allocate(capacity: 1)
    state.initialize(to: ObjectOperationState())
    let buckets = UnsafeMutableBufferPointer<ObjectOperationHandleBucket>.allocate(capacity: 256)
    let portStorage = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    portStorage.initialize(to: 0x70E7)
    let set = ObjectOperationCancellationSet(operations: operations, state: state, handleBuckets: buckets)!
    let port = UnsafeRawPointer(portStorage)
    defer {
      set.drain { _ in }
      portStorage.deinitialize(count: 1)
      portStorage.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      operations.deinitialize()
      operations.deallocate()
      buckets.deinitialize()
      buckets.deallocate()
    }

    for i in 0..<(capacity - 1) {
      let handle = UInt64(i) &* 0x9E37_79B9_7F4A_7C15 | 1
      guard case .armed = set.begin(
        operation: UInt64(i), handleOwner: 77, handle: handle, key: UInt64(i), argument: 0, port: port)
      else { return XCTFail("benchmark setup filled early") }
    }
    XCTAssertEqual(set.armedCount(), capacity - 1)

    var cancelled: UInt64 = 0
    measureKernelOperations {
      for iteration in 0..<1024 {
        let handle = (UInt64(1) << 63) + UInt64(iteration)
        guard case .armed = set.begin(
          operation: UInt64(iteration), handleOwner: 77, handle: handle, key: 0, argument: 0, port: port)
        else { return XCTFail("benchmark registration failed") }
        set.cancelHandle(owner: 77, handle: handle) { completion in
          XCTAssertTrue(completion.cancelled)
          cancelled &+= 1
        }
      }
    }
    XCTAssertGreaterThanOrEqual(cancelled, 1024)
    XCTAssertEqual(cancelled % 1024, 0)
    XCTAssertEqual(set.armedCount(), capacity - 1)
  }

  /// Destruction cancellation is necessarily linear in the number of live
  /// operations — each one must receive exactly one completion — but it must
  /// be live-population linear, not capacity-times-population quadratic.
  func testDestructionDrainBenchmarkAtScale() {
    let capacity = 8192
    let operations = UnsafeMutableBufferPointer<ObjectOperation>.allocate(capacity: capacity)
    let state = UnsafeMutablePointer<ObjectOperationState>.allocate(capacity: 1)
    state.initialize(to: ObjectOperationState())
    let buckets = UnsafeMutableBufferPointer<ObjectOperationHandleBucket>.allocate(capacity: 256)
    let portStorage = UnsafeMutablePointer<UInt64>.allocate(capacity: 1)
    portStorage.initialize(to: 0x70E7)
    let set = ObjectOperationCancellationSet(operations: operations, state: state, handleBuckets: buckets)!
    let port = UnsafeRawPointer(portStorage)
    defer {
      set.drain { _ in }
      portStorage.deinitialize(count: 1)
      portStorage.deallocate()
      state.deinitialize(count: 1)
      state.deallocate()
      operations.deinitialize()
      operations.deallocate()
      buckets.deinitialize()
      buckets.deallocate()
    }

    var drained: UInt64 = 0
    measureKernelOperations {
      for i in 0..<capacity {
        guard case .armed = set.begin(operation: UInt64(i), handleOwner: 77, handle: 7, key: UInt64(i), argument: 0, port: port)
        else { return XCTFail("benchmark refill failed") }
      }
      set.drain { completion in
        XCTAssertTrue(completion.cancelled)
        drained &+= 1
      }
      XCTAssertEqual(set.armedCount(), 0)
    }
    XCTAssertGreaterThanOrEqual(drained, UInt64(capacity))
    XCTAssertEqual(drained % UInt64(capacity), 0)
  }
}
