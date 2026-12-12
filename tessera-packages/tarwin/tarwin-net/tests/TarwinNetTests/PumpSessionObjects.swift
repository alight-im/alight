import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// Fixed multipath-session object behavior (decision NET-164). The oracle
/// is the dictionary-of-reference-boxes ownership this table replaces:
/// exact ids must keep their pipe, binding and counter state across
/// insertion, mutation, removal, slot reuse, attachment and move without a
/// per-session object box.
final class PumpSessionObjectTableTests: XCTestCase {
  private func sessionObject(key: UInt64) -> PumpSessionObject {
    let session = MpSession(
      role: .initiator, localKey: key, peerKey: key &+ 1, entropy: key &+ 2)
    guard let layout = MpPipeLayout(
      receiveBytes: 1024, sendBytes: 1024, subflows: 2, chunks: 4, events: 4,
      echoes: 2, receiveRuns: 2)
    else {
      fatalError("small pipe layout rejected")
    }
    let owner = MpPipeMemoryOwner(layout: layout)
    guard let pipe = MpPipe(
      session: session, receiveBufferLimit: 1024, layout: layout,
      words: owner.words, bytes: owner.bytes, paths: owner.paths)
    else {
      fatalError("small pipe rejected its measured memory")
    }
    return PumpSessionObject(pipe: pipe, memoryOwner: owner)
  }

  private func withTable<R>(
    capacity: Int,
    _ body: (PumpSessionObjectTable, UnsafeMutableBufferPointer<UInt64>, UnsafeMutableRawBufferPointer) -> R
  ) -> R {
    let objectBytes = PumpSessionObjectTable.objectBytes(capacity: capacity)!
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<PumpSessionObject>.alignment)
    var words = [UInt64](
      repeating: 0xdead_beef, count: PumpSessionObjectTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      guard let table = PumpSessionObjectTable(
        formatting: objects, words: storage, capacity: capacity)
      else {
        objects.deallocate()
        fatalError("valid session object storage rejected")
      }
      let result = body(table, storage, objects)
      table.removeAll()
      objects.deallocate()
      return result
    }
  }

  func testInsertMutateRemoveAndSlotReuse() {
    withTable(capacity: 2) { table, _, _ in
      XCTAssertTrue(table.insert(1, sessionObject(key: 101)))
      XCTAssertEqual(table.count, 1)
      XCTAssertEqual(table.withSession(1) { $0.pipe.session.localKey }, 101)
      table.withSession(1) {
        XCTAssertTrue($0.subflows.insert(subflow: 7, connection: 70))
        $0.bytesSent = 900
      }
      XCTAssertEqual(table.withSession(1) { $0.subflows.connection(forSubflow: 7) }, 70)
      XCTAssertEqual(table.withSession(1) { $0.bytesSent }, 900)

      guard let removed = table.remove(1) else {
        return XCTFail("live session did not move out")
      }
      XCTAssertEqual(removed.pipe.session.localKey, 101)
      XCTAssertEqual(removed.bytesSent, 900)
      XCTAssertFalse(table.contains(1))
      XCTAssertEqual(table.count, 0)

      XCTAssertTrue(table.insert(2, sessionObject(key: 102)), "removal freed its object slot")
      XCTAssertEqual(table.withSession(2) { $0.pipe.session.localKey }, 102)
    }
  }

  func testDuplicateZeroAndCapacityRefusalChangeNothing() {
    withTable(capacity: 1) { table, _, _ in
      XCTAssertTrue(table.insert(1, sessionObject(key: 201)))
      XCTAssertFalse(table.insert(1, sessionObject(key: 202)), "a live id cannot be replaced silently")
      XCTAssertFalse(table.insert(0, sessionObject(key: 203)), "zero is the empty reverse-owner fact")
      XCTAssertFalse(table.insert(2, sessionObject(key: 204)), "fixed object memory is full")
      XCTAssertEqual(table.count, 1)
      XCTAssertEqual(table.withSession(1) { $0.pipe.session.localKey }, 201)
      XCTAssertFalse(table.contains(2))
    }
  }

  func testAttachmentObservesLiveObjectsThroughOwnerMemory() {
    withTable(capacity: 3) { table, storage, objects in
      XCTAssertTrue(table.insert(1, sessionObject(key: 301)))
      XCTAssertTrue(table.insert(2, sessionObject(key: 302)))
      if let removed = table.remove(1) {
        XCTAssertEqual(removed.pipe.session.localKey, 301)
      } else {
        XCTFail("live session did not move out")
      }
      let attached = PumpSessionObjectTable(attaching: objects, words: storage)
      XCTAssertNotNil(attached)
      XCTAssertEqual(attached?.count, 1)
      XCTAssertEqual(attached?.withSession(2) { $0.pipe.session.localKey }, 302)
      XCTAssertFalse(attached?.contains(1) ?? true)
    }
  }

  func testForEachVisitsExactlyTheLiveIds() {
    withTable(capacity: 4) { table, _, _ in
      XCTAssertTrue(table.insert(1, sessionObject(key: 401)))
      XCTAssertTrue(table.insert(2, sessionObject(key: 402)))
      XCTAssertTrue(table.insert(3, sessionObject(key: 403)))
      XCTAssertTrue(table.remove(2) != nil)
      var ids: [UInt64] = []
      table.forEach { ids.append($0) }
      XCTAssertEqual(Set(ids), [1, 3])
    }
  }

  func testChurnAgreesWithDictionaryOfBoxesOracle() {
    withTable(capacity: 8) { table, _, _ in
      var oracle: [UInt64: UInt64] = [:]
      var state: UInt64 = 0x9e37_79b9_7f4a_7c15
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
      }
      for round in 0..<240 {
        let id = random() % 16 + 1
        if oracle[id] == nil && (oracle.isEmpty || random() % 3 != 0) {
          let key = 1_000 + UInt64(round)
          if oracle.count < 8 {
            XCTAssertTrue(table.insert(id, sessionObject(key: key)))
            oracle[id] = key
          } else {
            XCTAssertFalse(table.insert(id, sessionObject(key: key)))
          }
        } else if oracle[id] != nil {
          guard let removed = table.remove(id) else {
            XCTFail("live session missing")
            return
          }
          XCTAssertEqual(removed.pipe.session.localKey, oracle[id] ?? 0)
          oracle[id] = nil
        } else {
          XCTAssertFalse(table.contains(id))
        }
        XCTAssertEqual(table.count, oracle.count)
      }
      for (id, key) in oracle {
        XCTAssertEqual(table.withSession(id) { $0.pipe.session.localKey }, key)
      }
    }
  }

  func testMovePreservesEveryLiveObjectAndId() {
    withTable(capacity: 2) { table, _, _ in
      XCTAssertTrue(table.insert(1, sessionObject(key: 501)))
      XCTAssertTrue(table.insert(2, sessionObject(key: 502)))

      let objectBytes = PumpSessionObjectTable.objectBytes(capacity: 3)!
      let objects = UnsafeMutableRawBufferPointer.allocate(
        byteCount: objectBytes, alignment: MemoryLayout<PumpSessionObject>.alignment)
      var words = [UInt64](
        repeating: 0, count: PumpSessionObjectTable.storageWords(capacity: 3)!)
      words.withUnsafeMutableBufferPointer { storage in
        guard let larger = PumpSessionObjectTable(
          formatting: objects, words: storage, capacity: 3)
        else {
          objects.deallocate()
          return XCTFail("larger owner storage did not format")
        }
        XCTAssertTrue(table.move(into: larger))
        XCTAssertEqual(table.count, 0)
        XCTAssertEqual(larger.count, 2)
        XCTAssertEqual(larger.withSession(1) { $0.pipe.session.localKey }, 501)
        XCTAssertEqual(larger.withSession(2) { $0.pipe.session.localKey }, 502)
        larger.removeAll()
        objects.deallocate()
      }
    }
  }

  func testPumpSessionRegistrationUsesFixedObjectStorage() {
    let pump = NetPump(capacity: 2, sessionCapacity: 1)
    let first = pump.tryAddSession(
      MpSession(role: .initiator, localKey: 601, peerKey: 602, entropy: 603))
    XCTAssertNotNil(first)
    XCTAssertNil(
      pump.tryAddSession(
        MpSession(role: .initiator, localKey: 701, peerKey: 702, entropy: 703)),
      "the fixed session object geometry is full")
    if let first {
      pump.removeSession(first)
    }
    XCTAssertNotNil(
      pump.tryAddSession(
        MpSession(role: .initiator, localKey: 801, peerKey: 802, entropy: 803)),
      "removal frees the object slot")
  }
}
