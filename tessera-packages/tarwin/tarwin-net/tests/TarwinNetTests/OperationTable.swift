import XCTest

@testable import TarwinNet

final class OperationTableTests: XCTestCase {
  private func makeTable(
    capacity: Int = 3
  ) -> (OperationTable, UnsafeMutableRawBufferPointer, UnsafeMutableBufferPointer<UInt64>) {
    let objectBytes = OperationTable.objectBytes(capacity: capacity)!
    let wordCount = OperationTable.storageWords(capacity: capacity)!
    let objects = UnsafeMutableRawBufferPointer.allocate(
      byteCount: objectBytes, alignment: MemoryLayout<WorkerOperation>.alignment)
    let words = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: wordCount)
    return (OperationTable(formatting: objects, words: words, capacity: capacity)!, objects, words)
  }

  private func release(
    _ table: OperationTable, _ objects: UnsafeMutableRawBufferPointer,
    _ words: UnsafeMutableBufferPointer<UInt64>
  ) {
    table.removeAll()
    words.deallocate()
    objects.deallocate()
  }

  func testAppendCapacityAndServiceOrder() {
    let (table, objects, words) = makeTable()
    defer { release(table, objects, words) }

    var polls: [UInt64] = []
    var dirty: [UInt64] = []
    XCTAssertTrue(table.append(WorkerOperation(endpoint: 1, poll: { now in
      polls.append(1)
      return now >= 2
    })))
    XCTAssertTrue(table.append(WorkerOperation(endpoint: 2, poll: { _ in
      polls.append(2)
      return false
    })))
    XCTAssertTrue(table.append(WorkerOperation(endpoint: 3, poll: { _ in
      polls.append(3)
      return true
    })))
    XCTAssertFalse(table.append(WorkerOperation(poll: { _ in true })))
    XCTAssertEqual(table.count, 3)

    table.service(at: 1) { dirty.append($0) }
    XCTAssertEqual(polls, [1, 2, 3])
    XCTAssertEqual(dirty, [1, 2, 3])
    XCTAssertEqual(table.count, 2)

    table.service(at: 2) { dirty.append($0) }
    XCTAssertEqual(polls, [1, 2, 3, 1, 2])
    XCTAssertEqual(dirty, [1, 2, 3, 1, 2])
    XCTAssertEqual(table.count, 1)

    table.service(at: 3) { dirty.append($0) }
    XCTAssertEqual(polls, [1, 2, 3, 1, 2, 2])
    XCTAssertEqual(dirty, [1, 2, 3, 1, 2, 2])
    XCTAssertEqual(table.count, 1)
  }

  func testCancelPreservesSurvivorOrderAndCancelsOnce() {
    let (table, objects, words) = makeTable(capacity: 4)
    defer { release(table, objects, words) }

    var cancelled: [UInt64] = []
    for index: UInt64 in 0..<4 {
      XCTAssertTrue(table.append(WorkerOperation(
        endpoint: index, port: 9, key: index.isMultiple(of: 2) ? 7 : 8,
        cancel: { cancelled.append(index) }, poll: { _ in false })))
    }
    XCTAssertEqual(table.cancel { $0.port == 9 && $0.key == 7 }, 2)
    XCTAssertEqual(cancelled, [0, 2])
    XCTAssertEqual(table.count, 2)
    XCTAssertEqual(table.cancel { $0.port == 9 && $0.key == 7 }, 0)
    XCTAssertEqual(cancelled, [0, 2])

    var survivors: [UInt64] = []
    table.service(at: 1) { survivors.append($0) }
    XCTAssertEqual(survivors, [1, 3])
  }

  func testMoveContentsPreservesSubmissionOrder() {
    let (source, sourceObjects, sourceWords) = makeTable(capacity: 2)
    let (target, targetObjects, targetWords) = makeTable(capacity: 4)
    defer {
      release(source, sourceObjects, sourceWords)
      release(target, targetObjects, targetWords)
    }

    var completed: [UInt64] = []
    XCTAssertTrue(source.append(WorkerOperation(endpoint: 1, poll: { _ in
      completed.append(1)
      return true
    })))
    XCTAssertTrue(source.append(WorkerOperation(endpoint: 2, poll: { _ in
      completed.append(2)
      return true
    })))
    XCTAssertTrue(source.moveContents(into: target))
    XCTAssertEqual(source.count, 0)
    XCTAssertEqual(target.count, 2)
    target.service(at: 1) { _ in }
    XCTAssertEqual(completed, [1, 2])
    XCTAssertTrue(target.isEmpty)
  }

  func testHostedStoreDoublesAtSubmissionBoundary() {
    let store = OperationTableStore(capacity: 1)!
    var completed = 0
    for index in 0..<20 {
      store.submit(WorkerOperation(endpoint: UInt64(index), poll: { _ in
        completed += 1
        return true
      }))
    }
    XCTAssertGreaterThanOrEqual(store.table.capacity, 20)
    XCTAssertEqual(store.table.count, 20)
    store.table.service(at: 1) { _ in }
    XCTAssertEqual(completed, 20)
    XCTAssertTrue(store.table.isEmpty)
  }

  func testWorkerSubmissionGrowthKeepsFifoPolling() {
    let worker = NetWorker(capacity: 4, interface: 1, epoch: 1, entropy: { (9, nil) })
    var polls: [Int] = []
    for index in 0..<40 {
      worker.submit(NetWorker.Operation(poll: { _ in
        polls.append(index)
        return true
      }))
    }
    worker.runPass(at: 1)
    XCTAssertEqual(polls, Array(0..<40))
  }
}
