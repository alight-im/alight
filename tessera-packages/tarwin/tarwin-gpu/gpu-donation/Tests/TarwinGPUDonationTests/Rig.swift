import Foundation
import TarwinGPUDonation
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

/// One CPU's run queue as the scheduler composition presents it: a thread's
/// own class, and what it is lent applied to the queue it is on.
final class OneCPU: DonationScheduler {
  var heart = SchedulerHeart(now: 0, identity: 1, machine: QuietMachine())
  var classes: [UInt64: UInt8] = [:]
  var lent: [UInt64: UInt8] = [:]

  func add(_ thread: UInt64, _ qos: UInt8, runnable: Bool = true) {
    XCTAssertTrue(heart.create(id: thread, qos: qos))
    classes[thread] = qos
    if runnable { _ = heart.wake(thread, now: 0) }
  }
  func block(_ thread: UInt64) { _ = heart.block(thread, now: 0) }
  func wake(_ thread: UInt64) { _ = heart.wake(thread, now: 0) }
  var running: UInt64 { heart.running }

  func baseClass(of thread: UInt64) -> UInt8? { classes[thread] }
  func lend(_ thread: UInt64, class inherited: UInt8?) {
    lent[thread] = inherited
    XCTAssertTrue(heart.propagateQoS(thread, to: inherited, now: 0))
  }
}

/// A scheduler of many threads that only records what each is lent.
final class Ledger: DonationScheduler {
  var classes: [UInt8]
  var lent: [UInt8]
  var lendCalls = 0
  init(threads: Int, qos: UInt8) {
    classes = Array(repeating: qos, count: threads + 1)
    lent = Array(repeating: 0, count: threads + 1)
  }
  func baseClass(of thread: UInt64) -> UInt8? {
    let qos = classes[Int(thread)]
    return qos == 0 ? nil : qos
  }
  func lend(_ thread: UInt64, class inherited: UInt8?) {
    lendCalls += 1
    lent[Int(thread)] = inherited ?? 0
  }
}

/// The wait-donation graph and the fence donation table beside it, as a
/// kernel holds them.
final class Rig {
  let graph: WaitDonation
  let fences: FenceDonation
  private let frees: [() -> Void]

  init(threads: Int, fences fenceCount: Int = 64, groups: Int = 16, workers: Int = 32) {
    var frees: [() -> Void] = []
    func buffer<T: ~Copyable>(_ count: Int, _ make: () -> T) -> UnsafeMutableBufferPointer<T> {
      let memory = UnsafeMutableBufferPointer<T>.allocate(capacity: count)
      for i in 0..<count { (memory.baseAddress! + i).initialize(to: make()) }
      frees.append { memory.deallocate() }
      return memory
    }
    func power(_ count: Int) -> Int {
      var index = 1
      while index < count { index <<= 1 }
      return index
    }
    let state = UnsafeMutablePointer<WaitDonationState>.allocate(capacity: 1)
    frees.append { state.deallocate() }
    graph = WaitDonation(
      state: state, edges: buffer(threads) { WaitPropagationSlot() },
      waiterIndex: buffer(power(threads)) { -1 }, ownerIndex: buffer(power(threads)) { -1 },
      threads: buffer(threads) { UInt64(0) })!
    let table = UnsafeMutablePointer<FenceDonationState>.allocate(capacity: 1)
    frees.append { table.deallocate() }
    fences = FenceDonation(
      state: table, entries: buffer(fenceCount) { FenceDonationEntry() },
      groups: buffer(groups) { FenceDonationGroup() },
      workers: buffer(workers) { FenceDonationWorker() },
      entryIndex: buffer(power(fenceCount)) { -1 }, groupIndex: buffer(power(groups)) { -1 },
      workerIndex: buffer(power(workers)) { -1 })!
    self.frees = frees
  }
  deinit { for free in frees { free() } }

  func donate<S: DonationScheduler>(_ fence: UInt64, group: UInt64, _ priority: UInt8, _ s: S) {
    fences.donate(
      fence: fence, group: group, priority: UInt32(priority), graph: graph, scheduler: s)
  }
  @discardableResult
  func add<S: DonationScheduler>(_ thread: UInt64, group: UInt64, _ s: S) -> FenceWorkerOutcome {
    fences.addWorker(thread: thread, group: group, graph: graph, scheduler: s)
  }
  @discardableResult
  func remove<S: DonationScheduler>(_ thread: UInt64, _ s: S) -> Bool {
    fences.removeWorker(thread: thread, graph: graph, scheduler: s)
  }
  /// A wait of the kernel's graph, as a kernel with fences begins it.
  func begin<S: DonationScheduler>(waiter: UInt64, owner: UInt64, _ s: S) {
    XCTAssertTrue(graph.begin(.mutex, waiter: waiter, owner: owner, scheduler: fences.lending(s)))
  }
  func end<S: DonationScheduler>(waiter: UInt64, owner: UInt64, _ s: S) {
    XCTAssertTrue(graph.end(.mutex, waiter: waiter, owner: owner, scheduler: fences.lending(s)))
  }
}
