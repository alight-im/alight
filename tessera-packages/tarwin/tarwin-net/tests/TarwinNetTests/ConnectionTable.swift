import TarwinNetIPv6
import XCTest

@testable import TarwinNet

final class ConnectionTableTests: XCTestCase {
  private func connection(port: UInt16) -> TcpConnection {
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 80, remotePort: port, mtu: 1500)!
    return TcpConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 1, control: .cubic)!
  }

  func testInsertFindRemove() {
    let table = ConnectionTable(capacity: 4)
    let id = table.insert(connection(port: 5000))
    XCTAssertNotNil(id)
    XCTAssertEqual(table.count, 1)
    let tuple = TcpTuple(
      local: NetAddress([192, 0, 2, 2])!, remote: NetAddress([192, 0, 2, 1])!,
      localPort: 80, remotePort: 5000)
    XCTAssertEqual(table.find(tuple), id)
    let flow = TcpFlow(
      local: NetAddress([192, 0, 2, 2])!, remote: NetAddress([192, 0, 2, 1])!,
      localPort: 80, remotePort: 5000)
    XCTAssertEqual(table.find(flow), id)
    // The reversed tuple is not this connection, in either spelling.
    XCTAssertNil(table.find(tuple.reversed))
    XCTAssertNil(table.find(flow.reversed))
    // Removal moves the connection out and frees the slot. XCT assertions
    // require Copyable, so proof is a consumed local binding.
    let removed = table.remove(id!)
    if var conn = removed ?? nil {
      XCTAssertEqual(conn.state, .idle)
      _ = consume conn
    } else {
      XCTFail("remove returned nil")
    }
    XCTAssertEqual(table.count, 0)
    XCTAssertNil(table.find(tuple))
  }

  func testDuplicateTupleRejected() {
    let table = ConnectionTable(capacity: 4)
    XCTAssertNotNil(table.insert(connection(port: 5000)))
    XCTAssertNil(table.insert(connection(port: 5000)))
    XCTAssertEqual(table.count, 1)
  }

  func testCapacityEnforced() {
    let table = ConnectionTable(capacity: 2)
    XCTAssertNotNil(table.insert(connection(port: 5000)))
    XCTAssertNotNil(table.insert(connection(port: 5001)))
    XCTAssertNil(table.insert(connection(port: 5002)))
  }

  func testStaleIdRejectedAfterSlotReuse() {
    let table = ConnectionTable(capacity: 2)
    let first = table.insert(connection(port: 5000))!
    _ = table.remove(first)
    let second = table.insert(connection(port: 5001))!
    // Same slot, new generation: the old id must be dead.
    XCTAssertNotEqual(first, second)
    if table.remove(first) != nil { XCTFail("stale id removed a connection") }
    XCTAssertNil(table.withConnection(first) { _ in 1 })
    // And the new id works.
    XCTAssertNotNil(table.withConnection(second) { c in c.state })
  }

  func testWithConnectionMutation() {
    let table = ConnectionTable(capacity: 2)
    let id = table.insert(connection(port: 5000))!
    let state = table.withConnection(id) { c -> TcpState in
      _ = c.connect(at: 0) { _ in true }
      return c.state
    }
    XCTAssertEqual(state, .synSent)
    // Mutation persisted.
    XCTAssertEqual(table.withConnection(id) { $0.state }, .synSent)
  }

  func testLiveIdsSnapshot() {
    let table = ConnectionTable(capacity: 4)
    let a = table.insert(connection(port: 5000))!
    let b = table.insert(connection(port: 5001))!
    _ = table.remove(a)
    XCTAssertEqual(table.liveIds(), [b])
  }

  func testObjectTableUsesOnlyCallerStorageAcrossAttach() {
    let capacity = 2
    let layout = TcpConnectionLayout(
      sendBudget: TcpConnection.outputByteCapacity, receiveBytes: 64,
      scratchBytes: TcpConnection.maximumSegmentScratchBytes)!
    let wordCount = TcpConnectionObjectTable.storageWords(capacity: capacity)!
    let byteCount = TcpConnectionObjectTable.objectBytes(capacity: capacity)!
    let slabWordCount = TcpConnectionObjectTable.slabWords(capacity: capacity, layout: layout)!
    let slabByteCount = TcpConnectionObjectTable.slabBytes(capacity: capacity, layout: layout)!
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: byteCount, alignment: MemoryLayout<TcpConnection>.alignment)
    let slabWords = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: slabWordCount)
    let slabBytes = UnsafeMutableRawBufferPointer.allocate(byteCount: slabByteCount, alignment: 8)
    guard
      let formatted = TcpConnectionObjectTable(
        formatting: objects, slabWords: slabWords, slabBytes: slabBytes,
        flowWords: words, capacity: capacity, layout: layout, key: (7, 9))
    else {
      slabBytes.deallocate()
      slabWords.deallocate()
      objects.deallocate()
      words.deallocate()
      return XCTFail("owner storage did not format")
    }
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 80, remotePort: 5000,
      mtu: 1500)!
    guard
      let made = formatted.makeConnection(
        path: path, initialSequence: 1000, receiveBytes: 64, retries: 1, control: .cubic)
    else {
      slabBytes.deallocate()
      slabWords.deallocate()
      objects.deallocate()
      words.deallocate()
      return XCTFail("uniform slot refused a fitting connection")
    }
    XCTAssertTrue(formatted.usesTableSlab(made))
    let first = formatted.insert(consume made)!
    XCTAssertEqual(
      TcpConnectionObjectTable(
        attaching: objects, slabWords: slabWords, slabBytes: slabBytes,
        flowWords: words, layout: layout)?.withConnection(first) {
        $0.state
      }, .idle)
    formatted.removeAll()
    XCTAssertEqual(formatted.count, 0)
    slabBytes.deallocate()
    slabWords.deallocate()
    objects.deallocate()
    words.deallocate()
  }

  func testUniformSlotRefusesOversizeCreationWithoutConsumingSlot() {
    let table = ConnectionTable(capacity: 1, receiveBytes: 64)
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 80, remotePort: 5000,
      mtu: 1500)!
    switch table.makeConnection(path: path, initialSequence: 1000, receiveBytes: 65, retries: 1) {
    case .none:
      break
    case .some(let oversized):
      _ = consume oversized
      XCTFail("uniform slot accepted an oversize connection")
    }
    let tightScratch = ConnectionTable(capacity: 1, receiveBytes: 64, scratchBytes: 1)
    switch tightScratch.makeConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 1) {
    case .none:
      break
    case .some(let oversized):
      _ = consume oversized
      XCTFail("uniform slot accepted oversize emission scratch")
    }
    XCTAssertEqual(tightScratch.count, 0)
    guard
      let fitting = table.makeConnection(
        path: path, initialSequence: 1000, receiveBytes: 64, retries: 1)
    else { return XCTFail("uniform slot refused a fitting connection") }
    XCTAssertTrue(table.usesTableSlab(fitting))
    let fittingId = table.insert(consume fitting)
    XCTAssertNotNil(fittingId)
    XCTAssertEqual(table.count, 1)
  }

  func testMovedOutTableSlabIsNotLentAgainUntilConnectionEnds() {
    let table = ConnectionTable(capacity: 1, receiveBytes: 64)
    let path = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 80, remotePort: 5000,
      mtu: 1500)!
    guard
      let first = table.makeConnection(path: path, initialSequence: 1000, receiveBytes: 64, retries: 1)
    else { return XCTFail("uniform slot refused a fitting connection") }
    let firstId = table.insert(consume first)!
    guard let removed = table.remove(firstId) ?? nil else {
      return XCTFail("remove returned nil")
    }
    switch table.makeConnection(path: path, initialSequence: 1001, receiveBytes: 64, retries: 1) {
    case .none:
      break
    case .some(let aliasing):
      _ = consume aliasing
      XCTFail("table lent slab memory a moved-out connection still uses")
    }
    _ = consume removed
    guard
      let replacement = table.makeConnection(
        path: path, initialSequence: 1001, receiveBytes: 64, retries: 1)
    else { return XCTFail("ended connection did not release its table slab") }
    let replacementId = table.insert(consume replacement)
    XCTAssertNotNil(replacementId)
  }

  func testMtuDifferenceDoesNotRekey() {
    // TcpTuple drops mtu/hops: same tuple, different path properties, is one identity.
    let pathA = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 80, remotePort: 5000, mtu: 1500)!
    let pathB = TcpPath(
      local: [192, 0, 2, 2], remote: [192, 0, 2, 1], localPort: 80, remotePort: 5000, mtu: 9000)!
    XCTAssertNotEqual(pathA, pathB)  // paths differ...
    XCTAssertEqual(TcpTuple(path: pathA), TcpTuple(path: pathB))  // ...tuples don't
  }
}
