import TarwinNetIPv6
import XCTest

@testable import TarwinNet

/// Fixed listener-object behavior (decision NET-144). The oracle is the
/// dictionary-of-class-boxes ownership this table replaces: exact ids must
/// keep their listener value across insertion, mutation, removal, slot reuse,
/// attachment and move without per-listener object boxes.
final class TcpListenerObjectTableTests: XCTestCase {
  private func listener(port: UInt16) -> TcpListener {
    TcpListener(
      serverEntitled: true, local: [192, 0, 2, 2], port: port, interface: 1, epoch: 1,
      backlog: 1, receiveBytes: 4096)!
  }

  private func withTable<R>(
    capacity: Int, _ body: (TcpListenerObjectTable, UnsafeMutableBufferPointer<UInt64>, UnsafeMutableRawBufferPointer) -> R
  ) -> R {
    let objectBytes = TcpListenerObjectTable.objectBytes(capacity: capacity)!
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<TcpListener>.alignment)
    var words = [UInt64](
      repeating: 0xdead_beef, count: TcpListenerObjectTable.storageWords(capacity: capacity)!)
    return words.withUnsafeMutableBufferPointer { storage in
      guard let table = TcpListenerObjectTable(
        formatting: objects, words: storage, capacity: capacity)
      else {
        objects.deallocate()
        fatalError("valid listener object storage rejected")
      }
      let result = body(table, storage, objects)
      table.removeAll()
      objects.deallocate()
      return result
    }
  }

  func testInsertMutateRemoveAndSlotReuse() {
    withTable(capacity: 2) { table, _, _ in
      let first = UInt64(1) << 63 | 1
      XCTAssertTrue(table.insert(first, listener(port: 80)))
      XCTAssertEqual(table.count, 1)
      XCTAssertEqual(table.withListener(first) { $0.localPort }, 80)
      table.withListener(first) { $0.delayedAcknowledgementDelay = 40_000_000 }
      XCTAssertEqual(table.withListener(first) { $0.delayedAcknowledgementDelay }, 40_000_000)

      guard let removed = table.remove(first) ?? nil else {
        return XCTFail("live listener did not move out")
      }
      XCTAssertEqual(removed.localPort, 80)
      _ = consume removed
      XCTAssertFalse(table.contains(first))
      XCTAssertEqual(table.count, 0)

      let second = UInt64(1) << 63 | 2
      XCTAssertTrue(table.insert(second, listener(port: 443)), "removal freed its object slot")
      XCTAssertEqual(table.withListener(second) { $0.localPort }, 443)
    }
  }

  func testDuplicateAndCapacityRefusalChangeNothing() {
    withTable(capacity: 1) { table, _, _ in
      let first = UInt64(1) << 63 | 1
      XCTAssertTrue(table.insert(first, listener(port: 80)))
      XCTAssertFalse(table.insert(first, listener(port: 81)), "a live id cannot be replaced silently")
      XCTAssertFalse(
        table.insert(UInt64(1) << 63 | 2, listener(port: 82)),
        "fixed object memory is full")
      XCTAssertEqual(table.count, 1)
      XCTAssertEqual(table.withListener(first) { $0.localPort }, 80)
      XCTAssertFalse(table.contains(UInt64(1) << 63 | 2))
    }
  }

  func testAttachmentObservesLiveObjectsThroughOwnerMemory() {
    withTable(capacity: 3) { table, storage, objects in
      let first = UInt64(1) << 63 | 1
      let second = UInt64(1) << 63 | 2
      XCTAssertTrue(table.insert(first, listener(port: 80)))
      XCTAssertTrue(table.insert(second, listener(port: 443)))
      if let removed = table.remove(first) ?? nil {
        _ = consume removed
      } else {
        XCTFail("live listener did not move out")
      }
      let attached = TcpListenerObjectTable(attaching: objects, words: storage)
      XCTAssertNotNil(attached)
      XCTAssertEqual(attached?.count, 1)
      XCTAssertEqual(attached?.withListener(second) { $0.localPort }, 443)
      XCTAssertFalse(attached?.contains(first) ?? true)
    }
  }

  func testChurnAgreesWithDictionaryOfBoxesOracle() {
    withTable(capacity: 24) { table, _, _ in
      var oracle: [UInt64: UInt16] = [:]
      var state: UInt64 = 0x9e37_79b9_7f4a_7c15
      func random() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return state >> 33
      }
      for round in 0..<6_000 {
        let id = UInt64(1) << 63 | UInt64(random() % 40)
        if oracle[id] == nil && (oracle.isEmpty || random() % 3 != 0) {
          let port = UInt16(truncatingIfNeeded: 1_000 + round)
          if oracle.count < 24 {
            XCTAssertTrue(table.insert(id, listener(port: port)))
            oracle[id] = port
          } else {
            XCTAssertFalse(table.insert(id, listener(port: port)))
          }
        } else if oracle[id] != nil {
          guard let removed = table.remove(id) ?? nil else {
            XCTFail("live listener missing")
            return
          }
          XCTAssertEqual(removed.localPort, oracle[id])
          _ = consume removed
          oracle[id] = nil
        } else {
          XCTAssertFalse(table.contains(id))
        }
        XCTAssertEqual(table.count, oracle.count)
      }
      for (id, port) in oracle {
        XCTAssertEqual(table.withListener(id) { $0.localPort }, port)
      }
    }
  }

  func testMovePreservesEveryLiveObjectAndId() {
    withTable(capacity: 2) { table, _, _ in
      let first = UInt64(1) << 63 | 1
      let second = UInt64(1) << 63 | 2
      XCTAssertTrue(table.insert(first, listener(port: 80)))
      XCTAssertTrue(table.insert(second, listener(port: 443)))

      let objectBytes = TcpListenerObjectTable.objectBytes(capacity: 3)!
      let objects = UnsafeMutableRawBufferPointer.allocate(
        byteCount: objectBytes, alignment: MemoryLayout<TcpListener>.alignment)
      var words = [UInt64](
        repeating: 0, count: TcpListenerObjectTable.storageWords(capacity: 3)!)
      words.withUnsafeMutableBufferPointer { storage in
        guard let larger = TcpListenerObjectTable(
          formatting: objects, words: storage, capacity: 3)
        else {
          objects.deallocate()
          return XCTFail("larger owner storage did not format")
        }
        XCTAssertTrue(table.move(into: larger))
        XCTAssertEqual(table.count, 0)
        XCTAssertEqual(larger.count, 2)
        XCTAssertEqual(larger.withListener(first) { $0.localPort }, 80)
        XCTAssertEqual(larger.withListener(second) { $0.localPort }, 443)
        larger.removeAll()
        objects.deallocate()
      }
    }
  }

  func testPumpListenerRegistrationUsesFixedObjectStorage() {
    let pump = NetPump(capacity: 2, listenerCapacity: 1)
    let id = pump.addListener(listener(port: 999))
    XCTAssertTrue(pump.isBackground(id) == false)
    pump.setBackground(id, true)
    XCTAssertTrue(pump.isBackground(id))
    pump.removeListener(id)
    XCTAssertFalse(pump.pumpListener(id, at: 0) { _ in true })
  }
}

