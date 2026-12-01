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
    measure {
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
}
