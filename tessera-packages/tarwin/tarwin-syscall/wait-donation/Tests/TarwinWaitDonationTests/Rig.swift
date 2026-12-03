import Foundation
import TarwinSched
import TarwinSync
import TarwinWaitDonation
import XCTest

struct QuietMachine: SchedulerMachine {
  mutating func save(thread: UInt64) {}
  mutating func restore(thread: UInt64) {}
  mutating func saveUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func restoreUserFPForKernel(thread: UInt64, depth: Int) {}
  mutating func enterIdle() {}
  mutating func endCPUAccounting(executing: UInt64, charging: UInt64) {}
  mutating func beginCPUAccounting(executing: UInt64, charging: UInt64) {}
}

/// One CPU's run queue as the scheduler composition would present it: a
/// thread's own class, and the class its waiters lend it applied to the
/// queue it is on.
final class OneCPU: DonationScheduler {
  var heart = SchedulerHeart(now: 0, identity: 1, machine: QuietMachine())
  var classes: [UInt64: UInt8] = [:]
  var lent: [UInt64: UInt8] = [:]
  var lendCalls = 0

  func add(_ thread: UInt64, _ qos: UInt8, runnable: Bool = true) {
    XCTAssertTrue(heart.create(id: thread, qos: qos))
    classes[thread] = qos
    if runnable { _ = heart.wake(thread, now: 0) }
  }
  func exit(_ thread: UInt64) {
    _ = heart.remove(thread, now: 0)
    classes[thread] = nil
    lent[thread] = nil
  }
  func block(_ thread: UInt64) { _ = heart.block(thread, now: 0) }
  func wake(_ thread: UInt64) { _ = heart.wake(thread, now: 0) }
  var running: UInt64 { heart.running }

  func baseClass(of thread: UInt64) -> UInt8? { classes[thread] }
  func lend(_ thread: UInt64, class inherited: UInt8?) {
    lendCalls += 1
    lent[thread] = inherited
    XCTAssertTrue(heart.propagateQoS(thread, to: inherited, now: 0))
  }
}

/// A scheduler of many threads that only records what each is lent.
final class Ledger: DonationScheduler {
  var classes: [UInt8]
  var lent: [UInt8]
  init(threads: Int, qos: UInt8) {
    classes = Array(repeating: qos, count: threads + 1)
    lent = Array(repeating: 0, count: threads + 1)
  }
  func baseClass(of thread: UInt64) -> UInt8? {
    let qos = classes[Int(thread)]
    return qos == 0 ? nil : qos
  }
  func lend(_ thread: UInt64, class inherited: UInt8?) { lent[Int(thread)] = inherited ?? 0 }
}

/// A wait table and the donation graph beside it, as a kernel holds them.
final class Rig {
  let queue: AddressQueue
  let donation: WaitDonation
  private let frees: [() -> Void]

  init(threads: Int, buckets: Int = 64) {
    var frees: [() -> Void] = []
    func buffer<T: ~Copyable>(_ count: Int, _ make: () -> T) -> UnsafeMutableBufferPointer<T> {
      let memory = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
      for i in 0..<count { (memory.baseAddress! + i).initialize(to: make()) }
      frees.append { memory.deallocate() }
      return memory
    }
    var index = 1
    while index < threads { index <<= 1 }
    queue = AddressQueue(
      buckets: buffer(buckets) { AddressBucket() }, sleepers: buffer(threads) { AddressSleeper() },
      pageBytes: 4096)!
    let state = UnsafeMutablePointer<WaitDonationState>.allocate(capacity: 1)
    frees.append { state.deallocate() }
    donation = WaitDonation(
      state: state, edges: buffer(threads) { WaitPropagationSlot() },
      waiterIndex: buffer(index) { -1 }, ownerIndex: buffer(index) { -1 },
      threads: buffer(threads) { UInt64(0) })!
    self.frees = frees
  }
  deinit { for free in frees { free() } }

  static func word(_ number: UInt64) -> WaitAddress { WaitAddress(frame: number, offset: 0) }

  /// `thread`, in wait slot `slot`, waits on a 32-bit word that names
  /// `owner` (zero: a word with no owner).
  @discardableResult
  func wait<S: DonationScheduler>(
    _ thread: UInt64, slot: Int, on key: WaitAddress, owner: UInt64, _ scheduler: S,
    file: StaticString = #filePath, line: UInt = #line
  ) -> SleepTicket? {
    let result = queue.arm(
      slot: slot, key: key, width: 4, expected: owner, deadline: .max, owner: owner,
      load: { owner }, now: { 0 },
      change: { self.donation.apply($0, thread: thread, scheduler: scheduler) })
    guard case .blocked(let ticket) = result else {
      XCTFail("the wait was not queued: \(result)", file: file, line: line)
      return nil
    }
    return ticket
  }

  func wake<S: DonationScheduler>(_ key: WaitAddress, _ count: UInt32, by thread: UInt64, _ scheduler: S)
    -> UInt32?
  {
    queue.wake(key, count: count) { self.donation.apply($0, thread: thread, scheduler: scheduler) }
  }
}
