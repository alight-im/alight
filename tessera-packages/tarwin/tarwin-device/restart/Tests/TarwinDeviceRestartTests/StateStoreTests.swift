import TarwinDeviceRestart
import XCTest

final class StateStoreTests: XCTestCase {
  func testXXHash64MatchesTheReferenceEmptyInputVector() {
    XCTAssertEqual(restartStateXXHash64([], seed: 0), 0xEF46_DB37_51D8_E999)
  }

  private func store(byteCount: Int = 4096) -> (RestartStateStore<RestartStateTestBacking>, RestartStateTestBacking) {
    let backing = RestartStateTestBacking(byteCount: byteCount)
    return (RestartStateStore(backing: backing)!, backing)
  }

  func testInitializeCommitAndLoadNewestState() throws {
    var (store, backing) = store()
    if case .unformatted = store.load() {} else { XCTFail("zeroed memory was not unformatted") }
    XCTAssertTrue(store.initialize())
    if case .empty = store.load() {} else { XCTFail("formatted memory was not empty") }

    let first = Array("firmware-loaded:1".utf8)
    let second = Array("negotiated:x1;firmware-loaded:1".utf8)
    XCTAssertEqual(try store.commit(payload: first, driverFormat: 7).get(), 1)
    XCTAssertEqual(try store.commit(payload: second, driverFormat: 7).get(), 2)
    XCTAssertEqual(backing.flushCount, 2)

    guard case .snapshot(let snapshot) = store.load() else {
      return XCTFail("the committed state did not load")
    }
    XCTAssertEqual(snapshot.sequence, 2)
    XCTAssertEqual(snapshot.driverFormat, 7)
    XCTAssertEqual(snapshot.bytes, second)
  }

  func testATornCommitLeavesThePreviousValidatedState() throws {
    var (store, _) = store()
    XCTAssertTrue(store.initialize())
    XCTAssertEqual(try store.commit(payload: Array("one".utf8), driverFormat: 1).get(), 1)
    XCTAssertEqual(try store.commit(payload: Array("two".utf8), driverFormat: 1).get(), 2)

    backingCorruption: do {
      // The third commit writes slot 0. Its paired sequence commit is cut in
      // half: low is new, high remains the older/zero sequence, so the slot is
      // not committed even though its payload and metadata are present.
      let backing = store.backing
      backing.truncateNextCommit = true
      _ = try store.commit(payload: Array("three".utf8), driverFormat: 1).get()
      break backingCorruption
    }

    guard case .snapshot(let snapshot) = store.load() else {
      return XCTFail("a torn commit destroyed the previous state")
    }
    XCTAssertEqual(snapshot.sequence, 2)
    XCTAssertEqual(snapshot.bytes, Array("two".utf8))
  }

  func testACommitLostBeforeItsSequenceWordsCannotReappearUnderTheOlderSequence() throws {
    var (store, backing) = store()
    XCTAssertTrue(store.initialize())
    _ = try store.commit(payload: Array("one".utf8), driverFormat: 1).get()
    _ = try store.commit(payload: Array("two".utf8), driverFormat: 1).get()

    // The third commit overwrites slot zero, whose sequence-one commit words
    // are still intact. A crash before the commit-word write must leave that
    // slot invalid rather than presenting payload three as sequence one.
    backing.dropNextCommit = true
    _ = try store.commit(payload: Array("three".utf8), driverFormat: 1).get()
    backing.corruptByte(at: store.layout.slot1Offset + RestartStateLimits.slotHeaderBytes)
    XCTAssertEqual(store.load(), .empty)
  }

  func testCorruptingTheNewestPayloadFallsBackToTheOlderSlot() throws {
    var (store, backing) = store()
    XCTAssertTrue(store.initialize())
    _ = try store.commit(payload: Array("first".utf8), driverFormat: 1).get()
    _ = try store.commit(payload: Array("second".utf8), driverFormat: 1).get()
    // Sequence one is in slot zero and sequence two in slot one. Corrupt the
    // first byte of slot one's payload.
    backing.corruptByte(at: store.layout.slot1Offset + RestartStateLimits.slotHeaderBytes)
    guard case .snapshot(let snapshot) = store.load() else {
      return XCTFail("the older valid state was not used")
    }
    XCTAssertEqual(snapshot.sequence, 1)
    XCTAssertEqual(snapshot.bytes, Array("first".utf8))
  }

  func testPayloadCapacityIsHalfTheRegionMinusTheFixedHeadersAndOverflowIsRefused() throws {
    var (store, _) = store(byteCount: 4096)
    XCTAssertTrue(store.initialize())
    let payload = Array(repeating: UInt8(0x5A), count: store.layout.payloadCapacity)
    XCTAssertNoThrow(try store.commit(payload: payload, driverFormat: 1).get())
    let tooLarge = Array(repeating: UInt8(0x5B), count: store.layout.payloadCapacity + 1)
    switch store.commit(payload: tooLarge, driverFormat: 1) {
    case .failure(.payloadTooLarge(let capacity, let payloadBytes)):
      XCTAssertEqual(capacity, store.layout.payloadCapacity)
      XCTAssertEqual(payloadBytes, tooLarge.count)
    default:
      XCTFail("an oversized payload was not refused")
    }
    XCTAssertLessThanOrEqual(store.layout.regionBytes, RestartStateLimits.maximumBytes)
  }

  func testCorruptRegionHeaderIsNotInterpretedAndCommitFailsClosed() throws {
    var (store, backing) = store()
    XCTAssertTrue(store.initialize())
    _ = try store.commit(payload: Array("state".utf8), driverFormat: 1).get()
    backing.corruptByte(at: 20)
    XCTAssertEqual(store.load(), .corrupt)
    switch store.commit(payload: Array("new".utf8), driverFormat: 1) {
    case .failure(.corruptRegion): break
    default: XCTFail("a commit wrote through a corrupt region header")
    }
    XCTAssertTrue(store.erase())
    if case .empty = store.load() {} else { XCTFail("erase did not return to empty state") }
  }

  func testBackingWriteFailureDoesNotLoseThePreviousCommit() throws {
    var (store, backing) = store()
    XCTAssertTrue(store.initialize())
    _ = try store.commit(payload: Array("safe".utf8), driverFormat: 1).get()
    backing.failWrites = true
    switch store.commit(payload: Array("unsafe".utf8), driverFormat: 1) {
    case .failure(.backingWriteFailed): break
    default: XCTFail("a failed backing write was reported as a commit")
    }
    backing.failWrites = false
    guard case .snapshot(let snapshot) = store.load() else {
      return XCTFail("the previous commit was lost")
    }
    XCTAssertEqual(snapshot.bytes, Array("safe".utf8))
  }

  func testMappedBackingAdaptsRawMemory() throws {
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 64)
    defer { storage.deallocate() }
    storage.initializeMemory(as: UInt8.self, repeating: 0)
    guard let backing = MappedRestartStateBacking(bytes: storage),
      var store = RestartStateStore(backing: backing)
    else { return XCTFail("mapped backing was refused") }
    XCTAssertTrue(store.initialize())
    let payload = Array("mapped-state".utf8)
    XCTAssertEqual(try store.commit(payload: payload, driverFormat: 3).get(), 1)
    guard case .snapshot(let snapshot) = store.load() else {
      return XCTFail("mapped state did not load")
    }
    XCTAssertEqual(snapshot.bytes, payload)
    XCTAssertNil(MappedRestartStateBacking(bytes: UnsafeMutableRawBufferPointer(start: nil, count: 0)))
  }
}
