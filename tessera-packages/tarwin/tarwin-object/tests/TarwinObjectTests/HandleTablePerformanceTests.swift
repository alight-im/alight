import XCTest
@testable import TarwinObject

final class HandleTablePerformanceTests: XCTestCase {
  /// The default process handle-table limit from Tarwin §9.3. Lookups are the
  /// system-call hot path and must remain direct-index operations with a full
  /// table, including after generations have advanced through reuse.
  func testHandleLookupBenchmarkAtDefaultLimit() {
    let capacity = Int(HandleLayout.defaultSlots)
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity)
    var table = HandleTable(storage: storage, salt: 0x71)!
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.port,
        maximumRights: TarwinRights.defaultCreated)!)
    defer {
      table.drain { _ in }
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }

    var names: [UInt64] = []
    names.reserveCapacity(capacity)
    for i in 0..<capacity {
      switch table.install(object, rights: TarwinRights.wait | TarwinRights.inspect) {
      case .installed(let name): names.append(name)
      case .accessDenied, .invalidHandle, .limit:
        XCTFail("default-capacity table filled early at \(i)")
        return
      }
    }
    XCTAssertEqual(table.freeCount, 0)

    // Exercise reuse generations as well as first-install slots. Replacement
    // reuses each slot, so the table remains full and every lookup below is
    // against the maximum-size generation-encoded namespace.
    for i in stride(from: 0, to: capacity, by: 256) {
      guard case .installed(let replacement) = table.derive(
        names[i], rights: TarwinRights.wait, duplicate: false)
      else { return XCTFail("replacement failed") }
      names[i] = replacement
    }

    let lookupCount = 8192
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    var accepted: UInt64 = 0
    measureKernelOperations {
      for _ in 0..<lookupCount {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        let name = names[Int(state % UInt64(capacity))]
        switch table.reader.pinWithinEpoch(
          name, kind: TarwinKind.port, need: TarwinRights.wait)
        {
        case .found(let grant):
          accepted &+= 1
          grant.drop { _ in }
        case .invalidHandle:
          XCTFail("full-table lookup rejected a live handle")
        case .wrongType:
          XCTFail("full-table lookup rejected a live handle")
        case .accessDenied:
          XCTFail("full-table lookup rejected a live handle")
        }
      }
    }
    XCTAssertGreaterThanOrEqual(accepted, UInt64(lookupCount))
    XCTAssertEqual(accepted % UInt64(lookupCount), 0)
  }

  /// Handle.info is the metadata half of the same hot lookup path. It copies
  /// immutable facts without taking an object reference and must remain a
  /// direct-index epoch read with a full default-limit table.
  func testHandleInfoLookupBenchmarkAtDefaultLimit() {
    let capacity = Int(HandleLayout.defaultSlots)
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity)
    var table = HandleTable(storage: storage, salt: 0x74)!
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.port,
        maximumRights: TarwinRights.defaultCreated)!)
    defer {
      table.drain { _ in }
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }

    var names: [UInt64] = []
    names.reserveCapacity(capacity)
    for i in 0..<capacity {
      guard case .installed(let name) = table.install(
        UnsafePointer(object), rights: TarwinRights.wait | TarwinRights.inspect)
      else { return XCTFail("default-capacity table filled early at \(i)") }
      names.append(name)
    }

    let lookupCount = 8192
    var state: UInt64 = 0x243f_6a88_85a3_08d3
    var accepted: UInt64 = 0
    var rejected: UInt64 = 0
    measureKernelOperations {
      for _ in 0..<lookupCount {
        state ^= state << 13
        state ^= state >> 7
        state ^= state << 17
        let name = names[Int(state % UInt64(capacity))]
        switch table.reader.infoWithinEpoch(name) {
        case .found(let info):
          if info.kind == TarwinKind.port, info.objectID == object.pointee.koid,
            info.rights == TarwinRights.wait | TarwinRights.inspect
          {
            accepted &+= 1
          } else {
            rejected &+= 1
          }
        case .invalidHandle:
          rejected &+= 1
        }
      }
    }
    XCTAssertEqual(rejected, 0)
    XCTAssertGreaterThan(accepted, 0)
    XCTAssertEqual(accepted % UInt64(lookupCount), 0)
  }

  /// Replacement publication evidence adds only fixed copies of masks already
  /// held by the mutation edge. A full table cycles every slot through fresh
  /// generations while unrelated handles remain live; a population scan or a
  /// stale-generation lookup in evidence production would dominate the loop.
  func testReplacementPublicationBenchmarkAtScale() {
    let capacity = 4096
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity)
    var table = HandleTable(storage: storage, salt: 0x75)!
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.port,
        maximumRights: TarwinRights.defaultCreated)!)
    defer {
      table.drain { _ in }
      XCTAssertEqual(object.pointee.handleReferenceCount, 0)
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }

    var names: [UInt64] = []
    names.reserveCapacity(capacity)
    for i in 0..<capacity {
      guard case .installed(let name) = table.install(
        UnsafePointer(object), rights: TarwinRights.defaultCreated)
      else { return XCTFail("replacement benchmark table filled early at \(i)") }
      names.append(name)
    }
    XCTAssertEqual(table.freeCount, 0)

    var publications: UInt64 = 0
    measureKernelOperations {
      for iteration in 0..<2048 {
        let index = iteration % capacity
        let old = names[index]
        let replacementRights = TarwinRights.inspect
        var publication: HandleReplacementPublication?
        guard case .installed(let replacement) = table.derive(
          old, rights: replacementRights, duplicate: false,
          replacementPublished: { publication = $0 })
        else { return XCTFail("replacement benchmark mutation failed") }
        XCTAssertEqual(publication?.oldName, old)
        XCTAssertEqual(publication?.replacementName, replacement)
        names[index] = replacement
        publications &+= 1
      }
    }
    XCTAssertEqual(publications % 2048, 0)
  }

  /// Mutation is the path that carries exact closeable-handle accounting. At
  /// a nearly full table it must remain direct-index work: close and recreate
  /// one slot without scanning the unrelated live population.
  func testCloseAndMintBenchmarkAtScale() {
    let capacity = 4096
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity)
    var table = HandleTable(storage: storage, salt: 0x72)!
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.port,
        maximumRights: TarwinRights.defaultCreated)!)
    defer {
      table.drain { _ in }
      XCTAssertEqual(object.pointee.handleReferenceCount, 0)
      XCTAssertTrue(object.pointee.release() == .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }

    var names: [UInt64] = []
    names.reserveCapacity(capacity)
    for i in 0..<capacity {
      guard case .installed(let name) = table.install(
        UnsafePointer(object), rights: TarwinRights.defaultCreated)
      else { return XCTFail("benchmark table filled early at \(i)") }
      names.append(name)
    }
    XCTAssertEqual(table.freeCount, 0)
    // Keep one reusable name outside the table. The benchmark measures close
    // plus mint in a table with 4,095 unrelated live handles present.
    var moving = names.removeLast()
    XCTAssertTrue(table.close(moving) { _ in })
    guard case .installed(let initial) = table.install(
      UnsafePointer(object), rights: TarwinRights.defaultCreated)
    else { return XCTFail("benchmark setup mint failed") }
    moving = initial

    measureKernelOperations {
      for _ in 0..<2048 {
        let outcome = table.closeDetailed(moving) { _ in }
        XCTAssertTrue(outcome.closed)
        guard case .installed(let next) = table.install(
          UnsafePointer(object), rights: TarwinRights.defaultCreated)
        else { return XCTFail("benchmark mint failed") }
        moving = next
      }
    }
  }

  /// Process termination drains exactly the live handles, never the reserved
  /// capacity. Repeating install+drain in one default-limit table measures the
  /// mutation chain as it is reused; a capacity scan would dominate this loop.
  func testSparseDrainBenchmarkAtDefaultLimit() {
    let capacity = Int(HandleLayout.defaultSlots)
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity)
    var table = HandleTable(storage: storage, salt: 0x73)!
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.port,
        maximumRights: TarwinRights.defaultCreated)!)
    defer {
      table.drain { _ in }
      XCTAssertEqual(object.pointee.handleReferenceCount, 0)
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }

    measureKernelOperations {
      for _ in 0..<256 {
        for _ in 0..<3 {
          guard case .installed = table.install(
            UnsafePointer(object), rights: TarwinRights.defaultCreated)
          else { return XCTFail("sparse benchmark install failed") }
        }
        var invalidated = 0
        table.drainDetailed(
          invalidate: { _ in invalidated += 1 },
          retire: { _ in },
          lastHandle: { _, _ in })
        XCTAssertEqual(invalidated, 3)
        XCTAssertEqual(table.count, 0)
      }
    }
  }

  /// `Handle.closeMany` is iteration of exact slot closes, never a scan of
  /// reserved capacity or unrelated live entries. A nearly full table keeps
  /// thousands of unrelated handles installed while one fixed batch is closed
  /// and repopulated; the assertions inside the loop keep the measurement
  /// behavioural rather than a timing-only loop.
  func testCloseManyBenchmarkAtScale() {
    let capacity = 4096
    let batchCount = 64
    let storage = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: capacity)
    var table = HandleTable(storage: storage, salt: 0x76)!
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(
      to: ObjectHeader(
        source: KoidSource(), ownerJob: 1, kind: TarwinKind.port,
        maximumRights: TarwinRights.defaultCreated)!)
    defer {
      table.drain { _ in }
      XCTAssertEqual(object.pointee.handleReferenceCount, 0)
      XCTAssertEqual(object.pointee.release(), .destroy)
      object.deinitialize(count: 1)
      object.deallocate()
      storage.deinitialize()
      storage.deallocate()
    }

    var names: [UInt64] = []
    names.reserveCapacity(capacity)
    for index in 0..<capacity {
      guard case .installed(let name) = table.install(
        UnsafePointer(object), rights: TarwinRights.defaultCreated)
      else { return XCTFail("closeMany benchmark table filled early at \(index)") }
      names.append(name)
    }
    XCTAssertEqual(table.freeCount, 0)

    var batch = Array(names.prefix(batchCount))
    var invalidated = 0
    var unexpectedLastHandles = 0
    measureKernelOperations {
      for _ in 0..<128 {
        let invalidationsBefore = invalidated
        let result = batch.withUnsafeBufferPointer { closing in
          ObjectGenericCalls.closeMany(
            in: &table, names: closing,
            invalidate: { _ in invalidated += 1 },
            retire: { _ in XCTFail("a live population still owns the object") },
            lastHandle: { _, _ in unexpectedLastHandles += 1 })
        }
        XCTAssertEqual(result, .closedAll)
        XCTAssertEqual(invalidated - invalidationsBefore, batchCount)
        XCTAssertEqual(table.freeCount, batchCount)
        for index in 0..<batchCount {
          guard case .installed(let name) = table.install(
            UnsafePointer(object), rights: TarwinRights.defaultCreated)
          else { return XCTFail("closeMany benchmark repopulation failed") }
          names[index] = name
          batch[index] = name
        }
        XCTAssertEqual(table.freeCount, 0)
      }
    }
    XCTAssertEqual(unexpectedLastHandles, 0)
  }

}
