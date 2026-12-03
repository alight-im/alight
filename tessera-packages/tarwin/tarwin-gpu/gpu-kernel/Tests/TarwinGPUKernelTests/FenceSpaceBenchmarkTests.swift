import Foundation
import TarwinABI
import TarwinSyscall
import XCTest

/// A fence call resolves a name, finds the fence by its header's address and
/// its waiters by value; creation finds the slot's lease, pins a word and
/// takes a pool slot; revocation finds the group's slot through an index.
/// None of it may cost more when thousands of other fences exist on
/// thousands of other slots (Tarwin §22.2: nothing walks the fences).
final class FenceSpaceBenchmarkTests: XCTestCase {
  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one signal + wait on a standing fence, for one fence's
  /// create + signal + close, and for one slot's create + fence + revoke,
  /// while `population` other slots each hold a fence: the fastest of equal
  /// batches, so a preemption on the shared host does not count.
  private func measure(population: Int) -> (call: Double, life: Double, revoke: Double) {
    let failed = (Double.infinity, Double.infinity, Double.infinity)
    let host = Host(
      slots: population + 8, devices: population + 8, fences: population + 8, waiters: 2)
    XCTAssertTrue(
      host.plug((1...population + 2).map { function(UInt16($0), group: UInt64($0)) }))
    var driver = FenceKernel(host, host.process(handles: population * 2 + 32))
    driver.installRoots()
    let memory = driver.memory(words: population + 8).name
    for id in 1...population {
      _ = driver.fence(driver.slot(host.node(UInt16(id))), memory, word: id)
    }
    let slot = driver.slot(host.node(UInt16(population + 1)))
    let standing = driver.fence(slot, memory, word: 0)
    let cycled = host.node(UInt16(population + 2))
    let batches = 12
    let rounds = 500
    var call = UInt64.max
    var life = UInt64.max
    var revoke = UInt64.max
    var value: UInt64 = 0
    for _ in 0..<batches {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        value += 1
        guard driver.signal(standing, value) == 0, driver.wait(standing, value) == 0 else {
          XCTFail("the fence call failed")
          return failed
        }
      }
      call = min(call, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        let made = driver.fences.createFence(
          slot: slot, memory: memory, offset: UInt64((population + 1) * 8), initial: 0)
        guard made.status == 0, driver.signal(made.first, 1) == 0,
          driver.call(TarwinCall.handleClose, [made.first]).status == 0
        else {
          XCTFail("the fence's life failed")
          return failed
        }
      }
      life = min(life, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds {
        let made = driver.devices.createSlot(root: driver.root, node: cycled, driver: driver.me)
        guard made.status == 0 else {
          XCTFail("the slot was refused")
          return failed
        }
        let fence = driver.fences.createFence(
          slot: made.first, memory: memory, offset: UInt64((population + 2) * 8), initial: 0)
        guard fence.status == 0, driver.call(TarwinCall.handleClose, [made.first]).status == 0
        else {
          XCTFail("the slot's fence failed")
          return failed
        }
        host.settleAll()
        guard driver.signal(fence.first, 1) == status(70),
          driver.call(TarwinCall.handleClose, [fence.first]).status == 0
        else {
          XCTFail("the revocation did not reach the fence")
          return failed
        }
      }
      revoke = min(revoke, Self.nanoseconds() - start)
      host.board.note {
        $0.teardown.removeAll(keepingCapacity: true)
        $0.isolated.removeAll(keepingCapacity: true)
        $0.recorded.removeAll(keepingCapacity: true)
      }
    }
    let per = Double(rounds)
    return (Double(call) / per, Double(life) / per, Double(revoke) / per)
  }

  func testAFenceCostsTheSameHoweverManyFencesAndSlotsExist() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 4_000)
    print("KernelFenceSpace signal+wait: \(small.call) ns at 16 fences, \(large.call) ns at 4000")
    print(
      "KernelFenceSpace create+signal+close: \(small.life) ns at 16 fences, \(large.life) ns at 4000"
    )
    print(
      "KernelFenceSpace slot+fence+revoke: \(small.revoke) ns at 16 fences, \(large.revoke) ns at 4000"
    )
    XCTAssertLessThan(large.call, small.call * 4)
    XCTAssertLessThan(large.life, small.life * 4)
    XCTAssertLessThan(large.revoke, small.revoke * 4)
  }
}
