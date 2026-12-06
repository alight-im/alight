import TarwinObject
import XCTest
@testable import TarwinObjectRevoke

private func withPerformanceRevocationSet<R>(
  capacity: Int, buckets: Int,
  _ body: (borrowing ObjectRightsRevocationSet) -> R
) -> R {
  let operations = UnsafeMutableBufferPointer<ObjectRightsOperation>.allocate(capacity: capacity)
  let state = UnsafeMutablePointer<ObjectRightsOperationState>.allocate(capacity: 1)
  state.initialize(to: ObjectRightsOperationState())
  let bucketStorage = UnsafeMutableBufferPointer<ObjectRightsOperationHandleBucket>.allocate(
    capacity: buckets)
  let set = ObjectRightsRevocationSet(
    operations: operations, state: state, handleBuckets: bucketStorage)!
  let result = body(set)
  set.drain { _ in }
  state.deinitialize(count: 1)
  state.deallocate()
  operations.deinitialize()
  operations.deallocate()
  bucketStorage.deinitialize()
  bucketStorage.deallocate()
  return result
}

final class RevocationPerformanceTests: XCTestCase {
  /// Admission and normal completion are constant-time operations. Keeping
  /// thousands of unrelated live operations installed makes a population scan
  /// visible in this benchmark; the single free slot is recycled underneath.
  func testAdmissionAndCompletionBenchmarkAtScale() {
    let capacity = 4096
    withPerformanceRevocationSet(capacity: capacity, buckets: 256) { set in
      for i in 0..<(capacity - 1) {
        guard case .armed = set.begin(
          operation: UInt64(i), handleOwner: 70, handle: UInt64(i & 0xff) + 1,
          key: UInt64(i), argument: 0, portToken: 99,
          requiredRights: TarwinRights.read,
          admissionValid: { true })
        else { return XCTFail("benchmark setup filled early") }
      }
      XCTAssertEqual(set.armedCount(), capacity - 1)

      var completions: UInt64 = 0
      measureKernelOperations {
        for iteration in 0..<1024 {
          guard case .armed(let ticket) = set.begin(
            operation: UInt64(iteration), handleOwner: 77, handle: 1000,
            key: UInt64(iteration), argument: 0, portToken: 99,
            requiredRights: TarwinRights.read,
            admissionValid: { true })
          else { return XCTFail("benchmark admission failed") }
          XCTAssertTrue(set.complete(ticket) { completion in
            XCTAssertFalse(completion.cancelled)
            completions &+= 1
          })
        }
      }
      XCTAssertEqual(completions % 1024, 0)
      XCTAssertEqual(set.armedCount(), capacity - 1)
    }
  }

  /// Exact-handle close revocation uses the exact-handle index. The unrelated
  /// population stays live while one fresh operation is admitted and revoked
  /// per iteration.
  func testExactHandleCloseBenchmarkAtScale() {
    let capacity = 4096
    withPerformanceRevocationSet(capacity: capacity, buckets: 256) { set in
      for i in 0..<(capacity - 1) {
        guard case .armed = set.begin(
          operation: UInt64(i), handleOwner: 70, handle: UInt64(i) + 1,
          key: 0, argument: 0, portToken: 99,
          requiredRights: TarwinRights.write,
          admissionValid: { true })
        else { return XCTFail("benchmark setup filled early") }
      }

      var revoked: UInt64 = 0
      measureKernelOperations {
        for iteration in 0..<512 {
          let handle = (UInt64(1) << 63) + UInt64(iteration)
          guard case .armed = set.begin(
            operation: UInt64(iteration), handleOwner: 77, handle: handle,
            key: 0, argument: 0, portToken: 99,
            requiredRights: TarwinRights.write,
            admissionValid: { true })
          else { return XCTFail("benchmark admission failed") }
          set.closeHandle(owner: 77, handle: handle) { completion in
            XCTAssertEqual(completion.end, .handleClosed)
            revoked &+= 1
          }
        }
      }
      XCTAssertEqual(revoked % 512, 0)
      XCTAssertEqual(set.armedCount(), capacity - 1)
    }
  }

  /// A downgrade inspects only the exact handle's collision bucket and only
  /// operations whose dependency intersects the withdrawn mask. It must not
  /// walk the whole object operation population.
  func testSelectiveDowngradeBenchmarkAtScale() {
    let capacity = 4096
    withPerformanceRevocationSet(capacity: capacity, buckets: 256) { set in
      for i in 0..<(capacity - 1) {
        guard case .armed = set.begin(
          operation: UInt64(i), handleOwner: 70, handle: UInt64(i) + 1,
          key: 0, argument: 0, portToken: 99,
          requiredRights: TarwinRights.write,
          admissionValid: { true })
        else { return XCTFail("benchmark setup filled early") }
      }

      var revoked: UInt64 = 0
      measureKernelOperations {
        for iteration in 0..<512 {
          let handle = (UInt64(1) << 62) + UInt64(iteration)
          guard case .armed = set.begin(
            operation: UInt64(iteration), handleOwner: 77, handle: handle,
            key: 0, argument: 0, portToken: 99,
            requiredRights: TarwinRights.write,
            admissionValid: { true })
          else { return XCTFail("benchmark admission failed") }
          set.downgradeHandle(
            owner: 77, handle: handle, revokedRights: TarwinRights.write
          ) { completion in
            XCTAssertEqual(completion.end, .rightsDowngraded)
            revoked &+= 1
          }
        }
      }
      XCTAssertEqual(revoked % 512, 0)
      XCTAssertEqual(set.armedCount(), capacity - 1)
    }
  }

  /// Replacement migration follows the exact old-handle collision chain and
  /// relinks only surviving operations. Thousands of unrelated live operations
  /// stay installed while one replacement-generation survivor migrates and is
  /// then closed per iteration.
  func testReplacementMigrationBenchmarkAtScale() {
    let capacity = 4096
    withPerformanceRevocationSet(capacity: capacity, buckets: 256) { set in
      for i in 0..<(capacity - 1) {
        guard case .armed = set.begin(
          operation: UInt64(i), handleOwner: 70, handle: UInt64(i) + 1,
          key: 0, argument: 0, portToken: 99,
          requiredRights: TarwinRights.write,
          admissionValid: { true })
        else { return XCTFail("benchmark setup filled early") }
      }

      var closed: UInt64 = 0
      measureKernelOperations {
        for iteration in 0..<512 {
          let handle = (UInt64(1) << 60) + UInt64(iteration)
          let replacement = (UInt64(1) << 59) + UInt64(iteration)
          guard case .armed = set.begin(
            operation: UInt64(iteration), handleOwner: 77, handle: handle,
            key: 0, argument: 0, portToken: 99,
            requiredRights: TarwinRights.read,
            admissionValid: { true })
          else { return XCTFail("benchmark admission failed") }
          XCTAssertEqual(set.migrateHandle(owner: 77, handle: handle, replacement: replacement), 1)
          set.closeHandle(owner: 77, handle: replacement) { completion in
            XCTAssertEqual(completion.end, .handleClosed)
            closed &+= 1
          }
        }
      }
      XCTAssertEqual(closed % 512, 0)
      XCTAssertEqual(set.armedCount(), capacity - 1)
    }
  }

  /// Destruction is exactly live-population linear because every live
  /// operation needs one terminal completion; it is never capacity quadratic.
  func testDestructionDrainBenchmarkAtScale() {
    let capacity = 4096
    withPerformanceRevocationSet(capacity: capacity, buckets: 256) { set in
      var drained: UInt64 = 0
      measureKernelOperations {
        for i in 0..<capacity {
          guard case .armed = set.begin(
            operation: UInt64(i), handleOwner: 77, handle: 100,
            key: UInt64(i), argument: 0, portToken: 99,
            requiredRights: TarwinRights.read,
            admissionValid: { true })
          else { return XCTFail("benchmark refill failed") }
        }
        set.drain { completion in
          XCTAssertEqual(completion.end, .objectDestroyed)
          drained &+= 1
        }
        XCTAssertEqual(set.armedCount(), 0)
      }
      XCTAssertEqual(drained % UInt64(capacity), 0)
    }
  }
  /// Edge routing uses the exact handle's collision chain. Thousands of live
  /// routes for unrelated handles stay installed while one route is admitted
  /// and closed per iteration; the edge never scans objects or route storage.
  func testExactHandleRouteBenchmarkAtScale() {
    let capacity = 4096
    let routes = UnsafeMutableBufferPointer<ObjectRevocationRoute>.allocate(capacity: capacity)
    let buckets = UnsafeMutableBufferPointer<ObjectRevocationRouteBucket>.allocate(capacity: 256)
    let state = UnsafeMutablePointer<ObjectRevocationRouterState>.allocate(capacity: 1)
    state.initialize(to: ObjectRevocationRouterState())
    let router = ObjectRevocationRouter(routes: routes, buckets: buckets, state: state)!
    for i in 0..<(capacity - 1) {
      guard case .admitted = router.begin(
        owner: 70, handle: UInt64(i) + 1, objectKoid: 500)
      else { return XCTFail("route benchmark setup filled early") }
    }
    XCTAssertEqual(router.activeRouteCount, capacity - 1)

    var closed: UInt64 = 0
    measureKernelOperations {
      for iteration in 0..<512 {
        let handle = (UInt64(1) << 61) + UInt64(iteration)
        guard case .admitted = router.begin(owner: 77, handle: handle, objectKoid: 900)
        else { return XCTFail("route benchmark admission failed") }
        guard case .withdrawn = router.close(owner: 77, handle: handle)
        else { return XCTFail("route benchmark close failed") }
        closed &+= 1
      }
    }
    XCTAssertEqual(closed % 512, 0)
    XCTAssertEqual(router.activeRouteCount, capacity - 1)

    state.deinitialize(count: 1)
    state.deallocate()
    routes.deinitialize()
    routes.deallocate()
    buckets.deinitialize()
    buckets.deallocate()
  }

}
