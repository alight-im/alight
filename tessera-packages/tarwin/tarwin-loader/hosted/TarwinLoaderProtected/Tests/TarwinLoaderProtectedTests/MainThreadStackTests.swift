import Foundation
import TarwinLoaderMemory
import TarwinLoaderProtected
import TarwinMM
import XCTest

/// Section 11.2 step 1: the main thread of a process exists with a
/// committed descending stack before the first return to user mode.
final class MainThreadStackTests: XCTestCase {
  private let page = UInt64(ImageMemoryWorld.page)
  private let stackBase: UInt64 = 1 << 41

  private func makeWorld() throws -> (
    world: ImageMemoryWorld, space: UnsafePointer<UserAddressSpace>,
    stack: UnsafeMutablePointer<ProcessThreadStack>
  ) {
    let world = try ImageMemoryWorld(storage: [], processes: 1, objectSlots: 8, frames: 16)
    let space = try world.process(base: 1 << 32, pages: 2)
    let stack = UnsafeMutablePointer<ProcessThreadStack>.allocate(capacity: 1)
    stack.initialize(to: ProcessThreadStack())
    return (world, space, stack)
  }

  private func make(
    _ pair: (world: ImageMemoryWorld, space: UnsafePointer<UserAddressSpace>,
    stack: UnsafeMutablePointer<ProcessThreadStack>),
    requested: UInt64 = 0, defaultBytes: UInt64 = 65536, base: UInt64? = nil
  ) -> ProcessThreadStackResult {
    ProcessMainThreadStack.make(
    requestedBytes: requested, defaultBytes: defaultBytes, space: pair.space,
    base: base ?? stackBase, objects: UnsafePointer(pair.world.objects), stack: pair.stack)
  }

  func testTheInitialStackHasItsExactAccessibleAndGuardExtents() throws {
    let pair = try makeWorld()
    defer { pair.stack.deallocate() }
    XCTAssertEqual(make(pair), .made)
    let record = pair.stack.pointee
    XCTAssertTrue(record.isMade)
    XCTAssertEqual(record.range, stackBase..<(stackBase + 65536))
    XCTAssertEqual(record.guardRange, (stackBase - 65536)..<stackBase)

    let mapping = pair.space.pointee.lookup(stackBase, write: true, execute: false)
    XCTAssertNotNil(mapping)
    XCTAssertNil(pair.space.pointee.lookup(stackBase, write: false, execute: true))
    XCTAssertNil(pair.space.pointee.queryMapping(stackBase - page))
    XCTAssertNil(pair.space.pointee.queryMapping(stackBase - 65536))
    let guardHit = pair.space.pointee.guardRegion(containing: stackBase - page)
    XCTAssertEqual(guardHit?.mappingBase, stackBase)
    XCTAssertEqual(guardHit?.below, true)
    XCTAssertNil(pair.space.pointee.queryMapping(record.range.upperBound))
    XCTAssertEqual(make(pair), .alreadyMade)

    var machine = LoggedImageMachine(
      log: pair.world.log, objects: UnsafePointer(pair.world.objects))
    XCTAssertTrue(
      ProcessMainThreadStack.discard(space: pair.space, stack: pair.stack, machine: &machine))
    XCTAssertFalse(pair.stack.pointee.isMade)
    XCTAssertNil(pair.space.pointee.queryMapping(stackBase))
  }

  func testZeroSelectsTheDefaultAndRequestedSizesRoundUpToWholePages() throws {
    let page = UInt64(ImageMemoryWorld.page)
    let substituted = ProcessMainThreadStack.geometry(
      requestedBytes: 0, defaultBytes: page + 1, pageSize: page)
    XCTAssertEqual(substituted?.stackBytes, 2 * page)
    XCTAssertEqual(substituted?.guardBytes, 65536)
    let explicit = ProcessMainThreadStack.geometry(
      requestedBytes: page + 1, defaultBytes: page, pageSize: page)
    XCTAssertEqual(explicit?.stackBytes, 2 * page)
    XCTAssertEqual(explicit?.guardBytes, 65536)
    XCTAssertNil(
      ProcessMainThreadStack.geometry(
        requestedBytes: UInt64.max - page + 2, defaultBytes: page, pageSize: page))
  }

  func testMisalignedOrGuardlessPlacementIsRefusedBeforeAnythingIsMade() throws {
    let pair = try makeWorld()
    defer { pair.stack.deallocate() }
    XCTAssertEqual(make(pair, base: stackBase + 1), .layoutRefused)
    XCTAssertEqual(make(pair, base: 65536 - page), .layoutRefused)
    XCTAssertFalse(pair.stack.pointee.isMade)
    XCTAssertNil(pair.space.pointee.queryMapping(stackBase))
  }

  func testACollidingPlacementLeavesNoObjectOrMapping() throws {
    let pair = try makeWorld()
    defer { pair.stack.deallocate() }
    XCTAssertEqual(make(pair), .made)
    let other = UnsafeMutablePointer<ProcessThreadStack>.allocate(capacity: 1)
    other.initialize(to: ProcessThreadStack())
    defer { other.deallocate() }
    XCTAssertEqual(
      ProcessMainThreadStack.make(
        requestedBytes: page, defaultBytes: 65536, space: pair.space,
        base: stackBase + page, objects: UnsafePointer(pair.world.objects), stack: other),
      .mapFailed)
    XCTAssertFalse(other.pointee.isMade)
    XCTAssertNotNil(pair.space.pointee.queryMapping(stackBase + page))
    var machine = LoggedImageMachine(
      log: pair.world.log, objects: UnsafePointer(pair.world.objects))
    XCTAssertTrue(
      ProcessMainThreadStack.discard(space: pair.space, stack: pair.stack, machine: &machine))
  }
}

/// Initial-stack creation is linear in its own pages and does not scan the
/// process's other mappings. This benchmark varies stack pages on the same
/// memory world and compares per-operation cost, using the best repetition
/// so an unrelated host time slice does not become a failure.
final class MainThreadStackBenchmarks: XCTestCase {
  private func cost(pages: Int, operations: Int) throws -> UInt64 {
    let world = try ImageMemoryWorld(
    storage: [], processes: 1, objectSlots: 8, frames: 32, pagesPerObject: max(pages, 1))
    let space = try world.process(base: 1 << 32, pages: 1)
    let stack = UnsafeMutablePointer<ProcessThreadStack>.allocate(capacity: 1)
    stack.initialize(to: ProcessThreadStack())
    defer { stack.deallocate() }
    let base: UInt64 = 1 << 41
    var best = UInt64.max
    for _ in 0..<5 {
    let start = DispatchTime.now().uptimeNanoseconds
    var done = 0
    for _ in 0..<operations {
        let result = ProcessMainThreadStack.make(
          requestedBytes: UInt64(pages * ImageMemoryWorld.page), defaultBytes: 65536,
          space: space, base: base, objects: UnsafePointer(world.objects), stack: stack)
        if result == .made {
          var machine = LoggedImageMachine(log: world.log, objects: UnsafePointer(world.objects))
          if ProcessMainThreadStack.discard(space: space, stack: stack, machine: &machine) {
            done += 1
          }
        }
    }
    best = min(best, DispatchTime.now().uptimeNanoseconds - start)
    XCTAssertEqual(done, operations)
    }
    return best
  }

  func testInitialStackCostScalesWithItsOwnPagesNotQuadratically() throws {
    let operations = 100
    let small = try cost(pages: 1, operations: operations)
    let large = try cost(pages: 8, operations: operations)
    print(
    "initial-stack make+discard: \(small / UInt64(operations)) ns at one page, "
        + "\(large / UInt64(operations)) ns at eight")
    XCTAssertLessThan(large, small * 24, "eight pages cost much more than eight times one page")
  }
}
