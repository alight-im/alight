import Foundation
import TarwinIPCChannels
import TarwinObject
import XCTest

/// One direction of a channel whose queued bytes are charged to accounts.
private final class ChargedQueue: @unchecked Sendable {
  let lengths: UnsafeMutableBufferPointer<ChannelSize>
  let payload: UnsafeMutableRawBufferPointer
  let grants: UnsafeMutableBufferPointer<ObjectGrant>
  let owners: UnsafeMutableBufferPointer<UInt64>
  let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 2)
  var table: HandleTable
  var queue: ChannelQueue

  init(_ accounts: ChannelBufferAccounts, messages: Int = 4, bytes: Int = 64) {
    lengths = .allocate(capacity: messages)
    lengths.initialize(repeating: ChannelSize())
    payload = .allocate(byteCount: bytes, alignment: 8)
    grants = .allocate(capacity: messages * 64)
    owners = .allocate(capacity: messages)
    table = HandleTable(storage: cells, salt: 2)!
    queue = ChannelQueue(
      lengths: lengths, bytes: payload, grants: grants, owners: owners, accounts: accounts)!
  }

  deinit {
    queue.closeReceiver { _ in }
    table.drain { _ in }
    cells.deinitialize()
    cells.deallocate()
    owners.deallocate()
    grants.deallocate()
    lengths.deinitialize()
    lengths.deallocate()
    payload.deallocate()
  }

  func write(_ count: Int, as writer: UInt64) -> ChannelStatus {
    queue.writer = writer
    return [UInt8](repeating: 1, count: count).withUnsafeBytes { bytes in
      queue.write(
        bytes, names: UnsafeBufferPointer(start: nil, count: 0), from: &table,
        invalidate: { _ in }, retire: { _ in })
    }
  }

  @discardableResult
  func read() -> ChannelStatus {
    var data = [UInt8](repeating: 0, count: 64)
    var size = ChannelSize()
    return data.withUnsafeMutableBytes { bytes in
      queue.read(
        into: bytes, names: UnsafeMutableBufferPointer(start: nil, count: 0), to: &table,
        size: &size)
    }
  }
}

private func makeAccounts(_ count: Int) -> ChannelBufferAccounts {
  // Kept for the life of the test process, as kernel storage is.
  ChannelBufferAccounts(storage: .allocate(capacity: count))!
}

/// Tarwin §13.13: IPC buffers are kernel memory charged to a process.
final class ChannelBufferAccountTests: XCTestCase {
  func testEachMessageIsGivenBackToTheAccountItWasChargedTo() {
    let accounts = makeAccounts(4)
    let one = accounts.open(0)!
    let two = accounts.open(1)!
    let queue = ChargedQueue(accounts)
    XCTAssertEqual(queue.write(10, as: one), .ok)
    XCTAssertEqual(queue.write(20, as: two), .ok)
    XCTAssertEqual(queue.write(5, as: one), .ok)
    XCTAssertEqual(accounts.bytes(one), 15)
    XCTAssertEqual(accounts.bytes(two), 20)
    queue.read()
    XCTAssertEqual(accounts.bytes(one), 5)
    XCTAssertEqual(accounts.bytes(two), 20)
    queue.read()
    XCTAssertEqual(accounts.bytes(two), 0)
    queue.read()
    XCTAssertEqual(accounts.bytes(one), 0)
  }

  func testTheKernelsOwnWritesAndRefusedWritesChargeNobody() {
    let accounts = makeAccounts(2)
    let one = accounts.open(0)!
    let queue = ChargedQueue(accounts, messages: 2)
    XCTAssertEqual(queue.write(8, as: 0), .ok)
    XCTAssertEqual(queue.write(8, as: one), .ok)
    XCTAssertEqual(queue.write(8, as: one), .shouldWait)
    XCTAssertEqual(accounts.bytes(one), 8)
    queue.read()
    XCTAssertEqual(accounts.bytes(one), 8)
    queue.read()
    XCTAssertEqual(accounts.bytes(one), 0)
  }

  func testClosingTheReceiverGivesEverythingBack() {
    let accounts = makeAccounts(2)
    let one = accounts.open(0)!
    let two = accounts.open(1)!
    let queue = ChargedQueue(accounts)
    XCTAssertEqual(queue.write(7, as: one), .ok)
    XCTAssertEqual(queue.write(9, as: two), .ok)
    queue.queue.closeReceiver { _ in }
    XCTAssertEqual(accounts.bytes(one), 0)
    XCTAssertEqual(accounts.bytes(two), 0)
  }

  func testAnEndedAccountIsNeverChargedOrCreditedAgain() {
    let accounts = makeAccounts(2)
    let old = accounts.open(0)!
    let queue = ChargedQueue(accounts)
    XCTAssertEqual(queue.write(12, as: old), .ok)
    accounts.close(old)
    XCTAssertEqual(accounts.bytes(old), 0)
    // A write in the name of a process that has gone is not charged.
    XCTAssertEqual(queue.write(3, as: old), .ok)
    let next = accounts.open(0)!
    XCTAssertNotEqual(next, old)
    XCTAssertEqual(queue.write(4, as: next), .ok)
    XCTAssertEqual(accounts.bytes(next), 4)
    queue.read()
    queue.read()
    XCTAssertEqual(accounts.bytes(next), 4)
    XCTAssertEqual(accounts.bytes(old), 0)
    queue.read()
    XCTAssertEqual(accounts.bytes(next), 0)
    // Reopening a slot whose process never closed it starts from nothing.
    XCTAssertEqual(queue.write(6, as: next), .ok)
    let again = accounts.open(0)!
    XCTAssertEqual(accounts.bytes(again), 0)
    XCTAssertEqual(accounts.bytes(next), 0)
    queue.read()
    XCTAssertEqual(accounts.bytes(again), 0)
  }

  func testSlotsOutsideTheTableAreRefused() {
    let accounts = makeAccounts(2)
    XCTAssertNil(accounts.open(2))
    XCTAssertNil(accounts.open(-1))
    XCTAssertEqual(accounts.bytes(0), 0)
    XCTAssertEqual(accounts.bytes(UInt64.max), 0)
    accounts.close(UInt64.max)
    XCTAssertNil(ChannelBufferAccounts(storage: .init(start: nil, count: 0)))
  }

  func testAQueueTakesOwnersAndAccountsTogether() {
    let accounts = makeAccounts(1)
    let lengths = UnsafeMutableBufferPointer<ChannelSize>.allocate(capacity: 2)
    lengths.initialize(repeating: ChannelSize())
    let payload = UnsafeMutableRawBufferPointer.allocate(byteCount: 16, alignment: 8)
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: 128)
    let owners = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 2)
    defer {
      lengths.deallocate()
      payload.deallocate()
      grants.deallocate()
      owners.deallocate()
    }
    XCTAssertTrue(
      ChannelQueue(lengths: lengths, bytes: payload, grants: grants, owners: owners) == nil)
    XCTAssertTrue(
      ChannelQueue(lengths: lengths, bytes: payload, grants: grants, accounts: accounts) == nil)
    let short = UnsafeMutableBufferPointer(rebasing: owners[..<1])
    XCTAssertTrue(
      ChannelQueue(
        lengths: lengths, bytes: payload, grants: grants, owners: short, accounts: accounts) == nil)
  }

  /// Threads of one process write and read on their own channels while
  /// another slot's processes come and go: the account ends exact.
  func testAnAccountIsExactUnderConcurrentUse() {
    let accounts = makeAccounts(4)
    let shared = accounts.open(0)!
    let queues = (0..<4).map { _ in ChargedQueue(accounts) }
    let stop = ManagedAtomicFlag()
    let churn = Thread {
      while !stop.isSet {
        if let stamp = accounts.open(1) { accounts.close(stamp) }
      }
    }
    churn.start()
    DispatchQueue.concurrentPerform(iterations: queues.count) { index in
      let queue = queues[index]
      for round in 0..<50_000 {
        XCTAssertEqual(queue.write(1 + (round & 7), as: shared), .ok)
        if round & 1 == 1 {
          queue.read()
          queue.read()
        }
      }
    }
    stop.set()
    XCTAssertEqual(accounts.bytes(shared), 0)
  }
}

private final class ManagedAtomicFlag: @unchecked Sendable {
  private let lock = NSLock()
  private var value = false
  var isSet: Bool { lock.withLock { value } }
  func set() { lock.withLock { value = true } }
}

/// A charge and its release touch one account, whatever the number of
/// processes with accounts.
final class ChannelBufferAccountBenchmarkTests: XCTestCase {
  private func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  private func measure(population: Int) -> Double {
    let accounts = makeAccounts(population + 1)
    let others = (0..<population).map { accounts.open($0)! }
    let queues = others.prefix(64).map { stamp -> ChargedQueue in
      let queue = ChargedQueue(accounts)
      XCTAssertEqual(queue.write(8, as: stamp), .ok)
      return queue
    }
    let mine = accounts.open(population)!
    let queue = ChargedQueue(accounts)
    let rounds = 20_000
    var best = UInt64.max
    for _ in 0..<20 {
      let start = nanoseconds()
      for _ in 0..<rounds {
        _ = queue.write(16, as: mine)
        queue.read()
      }
      best = min(best, nanoseconds() - start)
    }
    XCTAssertEqual(accounts.bytes(mine), 0)
    XCTAssertEqual(queues.count, min(population, 64))
    return Double(best) / Double(rounds)
  }

  func testAChargedWriteAndReadCostTheSameHoweverManyAccountsAreOpen() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 16_384)
    print("charged channel write+read: \(small) ns at 16 accounts, \(large) ns at 16384")
    XCTAssertLessThan(large, small * 4)
  }
}
