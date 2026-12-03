import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall
import XCTest

private func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 5) }

extension DeviceKernel {
  /// The handles `DeviceSlot.interrupts` writes for `slot`.
  mutating func wired(_ slot: UInt64, file: StaticString = #filePath, line: UInt = #line)
    -> [UInt64]
  {
    let total = call(TarwinCall.deviceSlotInterrupts, [slot, 0, 0])
    XCTAssertEqual(total.status, 0, file: file, line: line)
    let listed = call(TarwinCall.deviceSlotInterrupts, [slot, Host.userBase, total.first])
    XCTAssertEqual(listed.status, 0, file: file, line: line)
    XCTAssertEqual(listed.second, total.first, file: file, line: line)
    return (0..<Int(listed.second)).map { host.words[$0] }
  }

  mutating func vectors(_ slot: UInt64, _ count: UInt64, at address: UInt64 = Host.userBase)
    -> CallResult
  {
    call(TarwinCall.deviceSlotAllocateVectors, [slot, count, address, count])
  }

  /// The signals among `mask` that a holder of `name` with the Wait right
  /// sees raised on its object: what `Object.wait` and `Object.waitAsync`
  /// read. Zero when the name carries no such right.
  mutating func signals(_ name: UInt64, _ mask: UInt32) -> UInt32 {
    var seen: UInt32 = 0
    devices.calls.withRead { reader, lifecycle in
      if case .found(let grant) = reader.pinWithinEpoch(
        name, kind: TarwinKind.interrupt, need: TarwinRights.wait)
      {
        seen = grant.header.pointee.signals & mask
        grant.drop { lifecycle.retire($0) }
      }
    }
    return seen
  }
}

/// Tarwin §18.2 rule 1 and §19.2: a device interrupt is acknowledged and
/// masked by the kernel, its driver is told through the interrupt object,
/// and `Interrupt.complete` unmasks it.
final class InterruptTests: XCTestCase {
  private func host(slots: Int = 4, interrupts: Int = 8, wired: UInt16 = 2) -> Host {
    let host = Host(slots: slots, interrupts: interrupts)
    XCTAssertTrue(
      host.plug([function(1, group: 7, wired: wired), function(2, group: 8, wired: 1)]))
    return host
  }

  func testAnInterruptIsMaskedFromItsDeliveryUntilTheDriverCompletesIt() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    // Nothing is unmasked before the driver has asked for its interrupts.
    XCTAssertTrue(host.board.unmasked.isEmpty)
    let lines = driver.wired(slot)
    XCTAssertEqual(lines.count, 2)
    XCTAssertNotEqual(lines[0], lines[1])
    let sources = host.board.unmasked.values.sorted { $0.index < $1.index }
    XCTAssertEqual(sources.map(\.index), [0, 1])
    XCTAssertTrue(sources.allSatisfy { $0.wired && $0.lease.group == 7 })
    XCTAssertNotEqual(sources[0].route, sources[1].route)

    // Nothing to complete before an interrupt came.
    XCTAssertEqual(driver.call(TarwinCall.interruptComplete, [lines[0]]).status, status(23))
    XCTAssertEqual(driver.signals(lines[0], TarwinSignal.signaled), 0)

    let before = host.counts().changes
    XCTAssertTrue(host.fire(sources[0].route, driver.process))
    // The driver is told through the object it holds, and only that one.
    XCTAssertEqual(driver.signals(lines[0], TarwinSignal.signaled), TarwinSignal.signaled)
    XCTAssertEqual(driver.signals(lines[1], TarwinSignal.signaled), 0)
    XCTAssertEqual(host.counts().changes, before + 1)
    // Masked: the device cannot interrupt again until the driver is done.
    XCTAssertNil(host.board.unmasked[sources[0].route])
    XCTAssertFalse(host.fire(sources[0].route, driver.process))
    XCTAssertNotNil(host.board.unmasked[sources[1].route])

    XCTAssertEqual(driver.call(TarwinCall.interruptComplete, [lines[0]]).status, 0)
    XCTAssertEqual(driver.signals(lines[0], TarwinSignal.signaled), 0)
    XCTAssertEqual(host.board.unmasked[sources[0].route], sources[0])
    // One completion per delivery.
    XCTAssertEqual(driver.call(TarwinCall.interruptComplete, [lines[0]]).status, status(23))
    XCTAssertTrue(host.fire(sources[0].route, driver.process))
    XCTAssertEqual(driver.call(TarwinCall.interruptComplete, [lines[0]]).status, 0)

    // Asking again names the same objects and disturbs nothing.
    let again = driver.wired(slot)
    XCTAssertEqual(again.count, 2)
    XCTAssertTrue(host.fire(sources[1].route, driver.process))
    XCTAssertEqual(driver.signals(again[1], TarwinSignal.signaled), TarwinSignal.signaled)
    XCTAssertEqual(driver.call(TarwinCall.interruptComplete, [again[1]]).status, 0)
    // A slot handle is not an interrupt.
    XCTAssertEqual(driver.call(TarwinCall.interruptComplete, [slot]).status, status(3))
  }

  func testTheListingFollowsTheCallersArray() {
    let host = host()
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let total = driver.call(TarwinCall.deviceSlotInterrupts, [slot, 0, 0])
    XCTAssertEqual(total.status, 0)
    XCTAssertEqual(total.first, 2)
    XCTAssertEqual(total.second, 0)
    XCTAssertTrue(host.board.unmasked.isEmpty)
    // An array the kernel cannot write publishes nothing: the names it
    // would have held are closed again.
    let free = driver.devices.calls.withWriter { table, _ in table.freeCount }
    let outside = Host.userBase + UInt64(host.wordCount * 8)
    XCTAssertNotEqual(driver.call(TarwinCall.deviceSlotInterrupts, [slot, outside, 2]).status, 0)
    XCTAssertEqual(driver.devices.calls.withWriter { table, _ in table.freeCount }, free)
    // Another process's slot is not this one's to ask about.
    var other = DeviceKernel(host, host.process(handles: 32))
    XCTAssertNotEqual(other.call(TarwinCall.deviceSlotInterrupts, [slot, 0, 0]).status, 0)
  }

  func testVectorsAreAllocatedWholeAndDeliverLikeWiredInterrupts() {
    let host = host(wired: 1)
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let made = driver.vectors(slot, 3)
    XCTAssertEqual(made.status, 0)
    XCTAssertEqual(made.first, 3)
    XCTAssertEqual(made.second, 3)
    let names = (0..<3).map { host.words[$0] }
    XCTAssertEqual(Set(names).count, 3)
    // Remapped for exactly this group and lease, and unmasked once the
    // driver holds the handles.
    XCTAssertEqual(host.board.vectors[7]?.map(\.count), [3])
    XCTAssertNil(host.board.vectors[8])
    let sources = host.board.unmasked.values.sorted { $0.index < $1.index }
    XCTAssertEqual(sources.map(\.index), [0, 1, 2])
    XCTAssertTrue(sources.allSatisfy { !$0.wired && $0.lease.group == 7 })
    XCTAssertEqual(host.board.vectors[7]?.first?.route, sources[0].route)

    XCTAssertTrue(host.fire(sources[2].route, driver.process))
    XCTAssertEqual(driver.signals(names[2], TarwinSignal.signaled), TarwinSignal.signaled)
    XCTAssertEqual(driver.signals(names[0], TarwinSignal.signaled), 0)
    XCTAssertEqual(driver.call(TarwinCall.interruptComplete, [names[2]]).status, 0)
    XCTAssertEqual(host.board.unmasked[sources[2].route], sources[2])

    // A later batch continues after the first and overlaps nothing.
    let more = driver.vectors(slot, 2)
    XCTAssertEqual(more.status, 0)
    XCTAssertEqual(host.board.vectors[7]?.map(\.first), [0, 3])
    XCTAssertEqual(Set(host.board.unmasked.keys).count, 5)
    // The wired interrupt is still the device's own.
    XCTAssertEqual(driver.wired(slot).count, 1)
    XCTAssertEqual(host.board.unmasked.values.filter(\.wired).count, 1)
  }

  func testAnAllocationThatCannotBePublishedLeavesNothingBehind() {
    let host = host(wired: 1)
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let free = driver.devices.calls.withWriter { table, _ in table.freeCount }
    func untouched(file: StaticString = #filePath, line: UInt = #line) {
      XCTAssertEqual(host.board.vectors[7] ?? [], [], file: file, line: line)
      XCTAssertTrue(host.board.unmasked.isEmpty, file: file, line: line)
      XCTAssertEqual(
        driver.devices.calls.withWriter { table, _ in table.freeCount }, free, file: file,
        line: line)
    }
    // The hardware has no vectors to give.
    host.board.note { $0.refuseVectors = true }
    XCTAssertEqual(driver.vectors(slot, 2).status, status(30))
    untouched()
    host.board.note { $0.refuseVectors = false }
    // The caller's array cannot be written.
    let outside = Host.userBase + UInt64(host.wordCount * 8)
    XCTAssertNotEqual(driver.vectors(slot, 2, at: outside).status, 0)
    untouched()
    // More than a lease can hold, in one call or over several.
    XCTAssertNotEqual(driver.vectors(slot, 9).status, 0)
    untouched()
    XCTAssertEqual(driver.vectors(slot, 3).status, 0)
    XCTAssertNotEqual(driver.vectors(slot, 5).status, 0)
    XCTAssertEqual(host.board.vectors[7]?.map(\.count), [3])
    XCTAssertEqual(host.board.unmasked.count, 3)
    // Zero vectors is not an allocation.
    XCTAssertEqual(driver.vectors(slot, 0).status, status(1))
  }

  func testALostDeviceEndsItsInterrupts() {
    let host = host(slots: 1, wired: 1)
    var driver = DeviceKernel(host, host.process(handles: 32))
    let slot = driver.slot(host.node(1))
    let line = driver.wired(slot)[0]
    XCTAssertEqual(driver.vectors(slot, 2).status, 0)
    let vector = host.words[0]
    let second = host.words[1]
    let routes = Array(host.board.unmasked.keys)
    XCTAssertEqual(routes.count, 3)
    XCTAssertTrue(host.fire(host.board.unmasked.values.first { $0.wired }!.route, driver.process))

    driver.close(slot)
    // The next device call, or the timer tick, carries the revocation out.
    driver.devices.settle()
    // The group's teardown masked everything and freed its vectors.
    XCTAssertTrue(host.board.unmasked.isEmpty)
    XCTAssertNil(host.board.vectors[7])
    // The driver's handles still name objects: each says the device is
    // lost, to a waiter and to a completion alike.
    for name in [line, vector] {
      XCTAssertEqual(driver.signals(name, TarwinSignal.error), TarwinSignal.error)
      XCTAssertEqual(driver.call(TarwinCall.interruptComplete, [name]).status, status(70))
    }
    XCTAssertTrue(host.board.unmasked.isEmpty)
    // A late interrupt on an old route reaches nobody.
    for route in routes {
      XCTAssertFalse(
        host.devices.pointee.deliver(route: route, acknowledgeAndMask: {}, notify: { _ in }))
    }
    XCTAssertFalse(
      host.devices.pointee.deliver(route: 1 << 40, acknowledgeAndMask: {}, notify: { _ in }))

    // While an interrupt handle is held, the slot's storage is not used
    // for another lease: the handle can never come to name a new device's
    // interrupt.
    func retry() -> CallResult {
      host.settleAll()
      host.devices.pointee.reclaim()
      host.devices.pointee.reclaim()
      return driver.devices.createSlot(root: driver.root, node: host.node(1), driver: driver.me)
    }
    XCTAssertEqual(retry().status, status(30))
    driver.close(line)
    driver.close(second)
    XCTAssertEqual(retry().status, status(30))
    driver.close(vector)
    let next = retry()
    XCTAssertEqual(next.status, 0)
    // The new lease starts masked, with interrupts of its own.
    XCTAssertTrue(host.board.unmasked.isEmpty)
    let fresh = driver.wired(next.first)
    XCTAssertEqual(fresh.count, 1)
    XCTAssertEqual(driver.signals(fresh[0], TarwinSignal.signaled | TarwinSignal.error), 0)
    XCTAssertEqual(host.board.unmasked.count, 1)
  }

  func testAMachineWithoutInterruptStorageRefusesTheCalls() {
    let host = Host(slots: 2)
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    var driver = DeviceKernel(host, host.process(handles: 16))
    let slot = driver.slot(host.node(1))
    XCTAssertEqual(driver.call(TarwinCall.deviceSlotInterrupts, [slot, 0, 0]).status, status(10))
    XCTAssertEqual(driver.vectors(slot, 1).status, status(10))
  }

  func testADeviceWithMoreWiredInterruptsThanALeaseHoldsGetsNoSlot() {
    let host = host(interrupts: 2, wired: 3)
    var driver = DeviceKernel(host, host.process(handles: 16))
    XCTAssertEqual(
      driver.devices.createSlot(root: driver.root, node: host.node(1), driver: driver.me).status,
      status(30))
    XCTAssertEqual(host.devices.pointee.slotCount, 0)
    _ = driver.slot(host.node(2))
  }

  private static func nanoseconds() -> UInt64 {
    var ts = timespec()
    clock_gettime(CLOCK_MONOTONIC, &ts)
    return UInt64(ts.tv_sec) &* 1_000_000_000 &+ UInt64(ts.tv_nsec)
  }

  /// Nanoseconds for one delivery with its completion, and for one
  /// allocation of four vectors with the slot's whole life around it, while
  /// `population` other devices are assigned with their interrupts armed:
  /// the fastest of equal batches.
  private func measure(population: Int) -> (deliver: Double, allocate: Double) {
    let host = Host(slots: population + 8, devices: population + 8, interrupts: 8)
    XCTAssertTrue(
      host.plug((1...population + 2).map { function(UInt16($0), group: UInt64($0)) }))
    var driver = DeviceKernel(host, host.process(handles: population * 2 + 64))
    for id in 1...population { _ = driver.wired(driver.slot(host.node(UInt16(id)))) }
    let standing = driver.slot(host.node(UInt16(population + 1)))
    let line = driver.wired(standing)[0]
    let route = host.board.unmasked.values.first { $0.lease.group == UInt64(population + 1) }!.route
    let cycled = host.node(UInt16(population + 2))
    let calls = host.context(driver.process, thread: 0)
    let rounds = 1_000
    var deliver = UInt64.max
    var allocate = UInt64.max
    for _ in 0..<20 {
      var start = Self.nanoseconds()
      for _ in 0..<rounds {
        guard
          host.devices.pointee.deliver(
            route: route, acknowledgeAndMask: {}, notify: { publishDeviceSignals(calls, $0) }),
          driver.call(TarwinCall.interruptComplete, [line]).status == 0
        else {
          XCTFail("the delivery failed")
          return (.infinity, .infinity)
        }
      }
      deliver = min(deliver, Self.nanoseconds() - start)
      start = Self.nanoseconds()
      for _ in 0..<rounds / 10 {
        let made = driver.devices.createSlot(root: driver.root, node: cycled, driver: driver.me)
        guard made.status == 0, driver.vectors(made.first, 4).status == 0 else {
          XCTFail("the allocation failed")
          return (.infinity, .infinity)
        }
        for index in 0..<4 { _ = driver.call(TarwinCall.handleClose, [host.words[index]]) }
        _ = driver.call(TarwinCall.handleClose, [made.first])
        host.devices.pointee.reclaim()
        host.devices.pointee.reclaim()
      }
      allocate = min(allocate, Self.nanoseconds() - start)
      host.board.note {
        $0.teardown.removeAll(keepingCapacity: true)
        $0.isolated.removeAll(keepingCapacity: true)
      }
    }
    return (Double(deliver) / Double(rounds), Double(allocate) / Double(rounds / 10))
  }

  /// Delivery takes no lock and finds its object by arithmetic; allocation
  /// touches one lease's run. Neither walks the device population.
  func testAnInterruptCostsTheSameHoweverManyDevicesAreAssigned() {
    _ = measure(population: 16)
    let small = measure(population: 16)
    let large = measure(population: 2_000)
    print(
      "KernelDeviceSpace deliver+complete: \(small.deliver) ns at 16 slots, \(large.deliver) ns at 2000"
    )
    print(
      "KernelDeviceSpace slot+allocateVectors(4)+close: \(small.allocate) ns at 16 slots, \(large.allocate) ns at 2000"
    )
    XCTAssertLessThan(large.deliver, small.deliver * 4)
    XCTAssertLessThan(large.allocate, small.allocate * 4)
  }
}
