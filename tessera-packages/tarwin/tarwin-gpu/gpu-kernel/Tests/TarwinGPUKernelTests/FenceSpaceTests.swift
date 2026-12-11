import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinDevice
import TarwinDeviceKernel
import TarwinGPU
import TarwinGPUKernel
import TarwinKernelCalls
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

typealias Context = KernelCallContext<Host.Machine>
typealias Devices = KernelDeviceContext<Host.Machine>
typealias Fences = KernelGpuFenceContext<Host.Machine>

func status(_ code: UInt32) -> UInt64 { syscallStatus(code, 5) }

/// One thread's view of the kernel: the fence provider registered over the
/// kernel fence context, the device context that makes slots, and the
/// handle calls beside them.
struct FenceKernel {
  let host: Host
  let process: UnsafeMutablePointer<ProcessCallState>
  var devices: Devices
  var fences: Fences
  var fenceCalls: FenceCalls<Fences>
  var driverCalls: FenceDriverCalls<Fences>
  var handles: HandleCalls<Context>
  var root: UInt64 = 0
  var me: UInt64 = 0

  init(_ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, thread: Int = 0) {
    self.host = host
    self.process = process
    let context = host.context(process, thread: thread)
    devices = Devices(calls: context, devices: UnsafePointer(host.devices))
    fences = Fences(calls: context, space: UnsafePointer(host.fences))
    fenceCalls = FenceCalls(fences)
    driverCalls = FenceDriverCalls(fences)
    handles = HandleCalls(context: context)
  }

  /// What the launcher does when it hands a process its first handles.
  mutating func install(_ header: UnsafePointer<ObjectHeader>, rights: UInt64) -> UInt64 {
    devices.calls.withWriter { table, _ in
      guard case .installed(let name) = table.install(header, rights: rights) else { return 0 }
      return name
    }
  }
  mutating func installRoots() {
    root = install(UnsafePointer(host.deviceRoot), rights: ResourceDirectory.maximumRights)
    me = install(process.pointee.header, rights: TarwinRights.manage | TarwinRights.inspect)
  }

  mutating func call(_ number: UInt64, _ arguments: [UInt64]) -> CallResult {
    switch number {
    case TarwinCall.fenceWait, TarwinCall.fenceSignal: return fenceCalls.call(number, arguments)
    case TarwinCall.fenceCreate, TarwinCall.deviceSlotSetCompletionThread:
      return driverCalls.call(number, arguments)
    default: return handles.call(number, arguments)
    }
  }

  mutating func slot(_ node: UInt64, file: StaticString = #filePath, line: UInt = #line) -> UInt64 {
    let made = devices.createSlot(root: root, node: node, driver: me)
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return made.first
  }
  mutating func memory(words: Int) -> (name: UInt64, object: UnsafePointer<ObjectHeader>) {
    let object = host.memory(words: words)
    return (install(object, rights: TarwinRights.read | TarwinRights.write), object)
  }
  mutating func fence(
    _ slot: UInt64, _ memory: UInt64, word: Int = 0, initial: UInt64 = 0,
    file: StaticString = #filePath, line: UInt = #line
  ) -> UInt64 {
    let made = createFence(slot: slot, memory: memory, offset: UInt64(word * 8), initial: initial)
    XCTAssertEqual(made.status, 0, file: file, line: line)
    return made.first
  }
  /// `Fence.create`, as a driver makes it: by its call number.
  mutating func createFence(slot: UInt64, memory: UInt64, offset: UInt64, initial: UInt64)
    -> CallResult
  {
    call(TarwinCall.fenceCreate, [slot, memory, offset, initial])
  }
  /// `DeviceSlot.setCompletionThread`, by its call number.
  mutating func setCompletionThread(slot: UInt64, register: Bool) -> CallResult {
    call(TarwinCall.deviceSlotSetCompletionThread, [slot, register ? 1 : 0])
  }
  mutating func wait(_ fence: UInt64, _ value: UInt64) -> UInt64 {
    call(TarwinCall.fenceWait, [fence, value]).status
  }
  mutating func signal(_ fence: UInt64, _ value: UInt64) -> UInt64 {
    call(TarwinCall.fenceSignal, [fence, value]).status
  }
  mutating func close(_ name: UInt64, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(call(TarwinCall.handleClose, [name]).status, 0, file: file, line: line)
  }
}

extension Host {
  var bootMachine: Machine { Machine(host: self, threadSlot: 0, cpuSlot: 0, objectWait: false) }

  /// Commit an inventory: the kernel's enumeration, not a call.
  func plug(_ inventory: [HardwareDevice], reason: Unplug = .orderly) -> Bool {
    devices.pointee.reconcile { registry in
      var teardown = bootMachine.teardown()
      return inventory.withUnsafeBufferPointer { devices in
        registry.stage(devices, replaced: UnsafeBufferPointer(start: nil, count: 0), reason: reason)
      } && registry.commit(&teardown)
    }
  }

  /// The node identifier the registry gave the function with requester `id`.
  func node(_ id: UInt16, file: StaticString = #filePath, line: UInt = #line) -> UInt64 {
    let found = devices.pointee.reconcile { registry -> UInt64? in
      guard case .snapshot(_, let count) = registry.change(deviceRoot: true, after: nil) else {
        return nil
      }
      for index in 0..<count {
        if let node = registry.snapshotNode(at: index),
          node.device.location == .pci(segment: 0, requester: id)
        {
          return node.id
        }
      }
      return nil
    }
    XCTAssertNotNil(found, file: file, line: line)
    return found ?? 0
  }

  func settleAll() {
    var teardown = bootMachine.teardown()
    devices.pointee.settle(limit: 1 << 20, cpu: 0, teardown: &teardown)
  }

  /// Run the epoch until every destroyed fence is back in the pool.
  func drainFences(file: StaticString = #filePath, line: UInt = #line) {
    var rounds = 0
    while fences.pointee.retiredCount != 0 {
      _ = reclaimFences()
      rounds += 1
      guard rounds < 1000 else { return XCTFail("fences never drained", file: file, line: line) }
    }
  }
}

final class FenceSpaceTests: XCTestCase {
  /// A driver with one slot (group 7) and a Memory object of eight words.
  private func driver(_ host: Host, thread: Int = 0) -> (
    kernel: FenceKernel, slot: UInt64, memory: UInt64, object: UnsafePointer<ObjectHeader>
  ) {
    XCTAssertTrue(host.plug([function(1, group: 7), function(2, group: 8)]))
    var kernel = FenceKernel(host, host.process(handles: 32), thread: thread)
    kernel.installRoots()
    let slot = kernel.slot(host.node(1))
    let memory = kernel.memory(words: 8)
    return (kernel, slot, memory.name, memory.object)
  }

  func testAFenceIsATimelineInTheDriversMemory() {
    let host = Host(slots: 4)
    var (driver, slot, memory, object) = driver(host)
    let fence = driver.fence(slot, memory, word: 3, initial: 5)
    // The device and other CPUs read the value in the Memory object.
    XCTAssertEqual(host.word(object, 3), 5)
    XCTAssertEqual(host.word(object, 2), 0)
    XCTAssertEqual(host.pinCount(), 1)
    // A value already reached does not sleep.
    XCTAssertEqual(driver.wait(fence, 5), 0)
    XCTAssertEqual(driver.signal(fence, 9), 0)
    XCTAssertEqual(host.word(object, 3), 9)
    XCTAssertEqual(driver.wait(fence, 9), 0)
    // The timeline never goes back.
    XCTAssertNotEqual(driver.signal(fence, 4), 0)
    XCTAssertEqual(host.word(object, 3), 9)
    // §28.2: the kernel is told of the one signal that advanced the
    // timeline, for its trace ring, and of nothing else.
    XCTAssertEqual(host.signaledKoids(), 1)
    XCTAssertEqual(host.signaledValues(), [9])
  }

  func testAWaiterSleepsUntilItsValueIsSignaledFromAnotherThread() {
    let host = Host(slots: 4)
    var (driver, slot, memory, _) = driver(host)
    let fence = driver.fence(slot, memory)
    let process = driver.process
    let waiter = Running { () -> UInt64 in
      var client = FenceKernel(host, process, thread: 1)
      return client.wait(fence, 3)
    }
    waitUntil { host.isBlocked(1) }
    XCTAssertEqual(driver.signal(fence, 2), 0)
    usleep(2000)
    XCTAssertTrue(host.isBlocked(1), "a value short of the target woke the waiter")
    XCTAssertEqual(driver.signal(fence, 3), 0)
    XCTAssertEqual(waiter.result(), 0)
    XCTAssertFalse(host.isBlocked(1))
  }

  func testAnExportedFenceWaitsInAnotherProcessWithReducedRights() {
    let host = Host(slots: 4)
    var (driver, slot, memory, _) = driver(host)
    let fence = driver.fence(slot, memory)
    let reduced = driver.call(
      TarwinCall.handleDuplicate, [fence, TarwinRights.wait | TarwinRights.transfer])
    XCTAssertEqual(reduced.status, 0)
    // The transfer itself is IPC's; the launcher's install stands in for it.
    var header: UnsafePointer<ObjectHeader>? = nil
    _ = driver.fences.calls.withObject(named: reduced.first, need: 0) { header = $0 }
    let clientProcess = host.process(handles: 8)
    var client = FenceKernel(host, clientProcess, thread: 1)
    let theirs = client.install(header!, rights: TarwinRights.wait)
    XCTAssertNotEqual(theirs, 0)
    XCTAssertEqual(client.signal(theirs, 1), status(4))
    let waiter = Running { () -> UInt64 in
      var again = FenceKernel(host, clientProcess, thread: 1)
      return again.wait(theirs, 1)
    }
    waitUntil { host.isBlocked(1) }
    XCTAssertEqual(driver.signal(fence, 1), 0)
    XCTAssertEqual(waiter.result(), 0)
    // The driver's names mean nothing in the client's table.
    XCTAssertEqual(client.wait(fence &+ 0x1000_0000, 0), status(2))
  }

  func testAThreadToldToStopLeavesItsWaitCancelled() {
    let host = Host(slots: 4)
    var (driver, slot, memory, _) = driver(host)
    let fence = driver.fence(slot, memory)
    let process = driver.process
    let waiter = Running { () -> UInt64 in
      var client = FenceKernel(host, process, thread: 2)
      return client.wait(fence, 1)
    }
    waitUntil { host.isBlocked(2) }
    XCTAssertTrue(host.interrupt(2))
    XCTAssertEqual(waiter.result(), status(26))
    // The fence is unharmed: a later wait is served.
    XCTAssertEqual(driver.signal(fence, 1), 0)
    XCTAssertEqual(driver.wait(fence, 1), 0)
    XCTAssertFalse(host.interrupt(2))
  }

  func testRevokingTheSlotWakesWaitersWithDeviceLost() {
    let host = Host(slots: 4)
    var (driver, slot, memory, _) = driver(host)
    let fence = driver.fence(slot, memory)
    let process = driver.process
    let waiter = Running { () -> UInt64 in
      var client = FenceKernel(host, process, thread: 1)
      return client.wait(fence, 1)
    }
    waitUntil { host.isBlocked(1) }
    XCTAssertEqual(driver.setCompletionThread(slot: slot, register: true).status, 0)
    XCTAssertEqual(host.completionGroup(thread: 0), 7)
    driver.close(slot)
    host.settleAll()
    XCTAssertEqual(waiter.result(), status(70))
    XCTAssertNil(host.completionGroup(thread: 0),
      "the group's completion worker leaves with the fences that fed its floor")
    // The handle still names the fence, which answers DeviceLost from now.
    XCTAssertEqual(driver.wait(fence, 0), status(70))
    XCTAssertEqual(driver.signal(fence, 1), status(70))
    XCTAssertEqual(host.signaledValues(), [], "a signal on a revoked fence was traced")
    XCTAssertEqual(host.board.teardown.first, "mask-7")
  }

  func testSurpriseRemovalRevokesOnlyThatGroupsFences() {
    let host = Host(slots: 4)
    var (driver, slot, memory, _) = driver(host)
    let other = driver.slot(host.node(2))
    let gone = driver.fence(slot, memory, word: 0)
    let kept = driver.fence(other, memory, word: 1)
    XCTAssertTrue(host.plug([function(2, group: 8)], reason: .surprise))
    XCTAssertEqual(driver.signal(gone, 1), status(70))
    XCTAssertEqual(driver.signal(kept, 1), 0)
    // The lost slot makes no more fences; the other still does.
    XCTAssertEqual(
      driver.createFence(slot: slot, memory: memory, offset: 16, initial: 0).status,
      status(70))
    XCTAssertNotEqual(driver.fence(other, memory, word: 3), 0)
  }

  func testASlotGrantedAgainStartsWithoutThePreviousLeasesFences() {
    let host = Host(slots: 1)
    var (driver, slot, memory, _) = driver(host)
    let old = driver.fence(slot, memory)
    driver.close(slot)
    host.settleAll()
    // The one slot object is reused for the new lease.
    let again = driver.slot(host.node(1))
    let fresh = driver.fence(again, memory, word: 1)
    XCTAssertEqual(driver.signal(old, 1), status(70))
    XCTAssertEqual(driver.signal(fresh, 1), 0)
  }

  func testWaitersDonateTheirQosToTheDriver() {
    let host = Host(slots: 4)
    var (driver, slot, memory, _) = driver(host)
    let fence = driver.fence(slot, memory)
    var koid: UInt64 = 0
    _ = driver.fences.calls.withObject(named: fence, need: 0) { koid = $0.pointee.koid }
    host.qos[1] = 2
    host.qos[2] = 4
    let process = driver.process
    let low = Running { () -> UInt64 in
      var client = FenceKernel(host, process, thread: 1)
      return client.wait(fence, 1)
    }
    waitUntil { host.isBlocked(1) }
    XCTAssertEqual(host.donated(koid).last, 2)
    let high = Running { () -> UInt64 in
      var client = FenceKernel(host, process, thread: 2)
      return client.wait(fence, 2)
    }
    waitUntil { host.isBlocked(2) }
    XCTAssertEqual(host.donated(koid).last, 4)
    XCTAssertEqual(driver.signal(fence, 1), 0)
    XCTAssertEqual(low.result(), 0)
    XCTAssertEqual(host.donated(koid).last, 4)
    XCTAssertEqual(driver.signal(fence, 2), 0)
    XCTAssertEqual(high.result(), 0)
    XCTAssertEqual(host.donated(koid).last, 0)
  }

  func testADonationNamesTheGroupOfTheFencesDevice() {
    let host = Host(slots: 4)
    var (driver, slot, memory, _) = driver(host)
    let other = driver.slot(host.node(2))
    let first = driver.fence(slot, memory, word: 0)
    let second = driver.fence(other, memory, word: 1)
    var koids: [UInt64] = [0, 0]
    _ = driver.fences.calls.withObject(named: first, need: 0) { koids[0] = $0.pointee.koid }
    _ = driver.fences.calls.withObject(named: second, need: 0) { koids[1] = $0.pointee.koid }
    host.qos[1] = 3
    host.qos[2] = 5
    let process = driver.process
    let a = Running { () -> UInt64 in
      var client = FenceKernel(host, process, thread: 1)
      return client.wait(first, 1)
    }
    let b = Running { () -> UInt64 in
      var client = FenceKernel(host, process, thread: 2)
      return client.wait(second, 1)
    }
    waitUntil { host.isBlocked(1) && host.isBlocked(2) }
    // Each wait reaches the completion threads of its own fence's device.
    XCTAssertEqual(host.donatedGroup(koids[0]), 7)
    XCTAssertEqual(host.donatedGroup(koids[1]), 8)
    XCTAssertEqual(driver.signal(first, 1), 0)
    XCTAssertEqual(driver.signal(second, 1), 0)
    XCTAssertEqual(a.result(), 0)
    XCTAssertEqual(b.result(), 0)
  }

  func testADriverRegistersItsCompletionThreadForItsOwnDevice() {
    let host = Host(slots: 4)
    var (driver, slot, _, _) = driver(host, thread: 3)
    let other = driver.slot(host.node(2))
    XCTAssertEqual(driver.setCompletionThread(slot: slot, register: true).status, 0)
    XCTAssertEqual(host.completionGroup(thread: 3), 7)
    // One thread handles one device's completions.
    XCTAssertEqual(driver.setCompletionThread(slot: other, register: true).status, status(22))
    XCTAssertEqual(host.completionGroup(thread: 3), 7)
    XCTAssertEqual(driver.setCompletionThread(slot: slot, register: false).status, 0)
    XCTAssertNil(host.completionGroup(thread: 3))
    XCTAssertEqual(driver.setCompletionThread(slot: other, register: true).status, 0)
    XCTAssertEqual(host.completionGroup(thread: 3), 8)

    // Neither a name that is not a slot nor a slot without Manage registers.
    XCTAssertEqual(driver.setCompletionThread(slot: driver.me, register: true).status, status(3))
    XCTAssertEqual(driver.setCompletionThread(slot: 0xdead, register: true).status, status(2))
    XCTAssertEqual(host.completionGroup(thread: 3), 8)

    // A removed device takes no new thread, and its thread still stops.
    XCTAssertTrue(host.plug([function(1, group: 7)], reason: .surprise))
    XCTAssertEqual(driver.setCompletionThread(slot: other, register: true).status, status(70))
    XCTAssertEqual(driver.setCompletionThread(slot: other, register: false).status, 0)
    XCTAssertNil(host.completionGroup(thread: 3))
  }

  func testClosingTheLastHandleReturnsTheFenceAndItsWord() {
    let host = Host(slots: 4, fences: 2)
    var (driver, slot, memory, object) = driver(host)
    // More fences than the pool holds, one after another: each slot and
    // each pin comes back once the readers have left.
    for round in 0..<20 {
      let a = driver.fence(slot, memory, word: 0, initial: UInt64(round))
      let b = driver.fence(slot, memory, word: 1)
      XCTAssertEqual(host.word(object, 0), UInt64(round))
      XCTAssertEqual(host.fences.pointee.fenceCount, 2)
      driver.close(a)
      driver.close(b)
    }
    host.drainFences()
    XCTAssertEqual(host.fences.pointee.fenceCount, 0)
    XCTAssertEqual(host.pinCount(), 0)
  }

  func testAWaiterKeepsItsFenceAliveAfterTheHandleCloses() {
    let host = Host(slots: 4)
    var (driver, slot, memory, _) = driver(host)
    let fence = driver.fence(slot, memory)
    let process = driver.process
    let waiter = Running { () -> UInt64 in
      var client = FenceKernel(host, process, thread: 1)
      return client.wait(fence, 1)
    }
    waitUntil { host.isBlocked(1) }
    driver.close(fence)
    XCTAssertEqual(host.pinCount(), 1)
    // Nobody can signal it any more; the slot's revocation ends the wait.
    driver.close(slot)
    host.settleAll()
    XCTAssertEqual(waiter.result(), status(70))
    host.drainFences()
    XCTAssertEqual(host.fences.pointee.fenceCount, 0)
    XCTAssertEqual(host.pinCount(), 0)
  }

  func testCreationChecksTypeRightsOwnershipAndTheWord() {
    let host = Host(slots: 4, fences: 2)
    var (driver, slot, memory, _) = driver(host)
    func make(_ k: inout FenceKernel, _ s: UInt64, _ m: UInt64, _ offset: UInt64 = 0) -> UInt64 {
      k.createFence(slot: s, memory: m, offset: offset, initial: 0).status
    }
    XCTAssertEqual(make(&driver, slot, memory, 4), status(1))
    XCTAssertEqual(make(&driver, slot, memory, 64), status(1), "a word past the object")
    XCTAssertEqual(make(&driver, slot &+ 0x1000_0000, memory), status(2))
    XCTAssertEqual(make(&driver, memory, memory), status(3))
    XCTAssertEqual(make(&driver, slot, slot), status(3))
    var memoryObject: UnsafePointer<ObjectHeader>? = nil
    _ = driver.fences.calls.withObject(named: memory, need: 0) { memoryObject = $0 }
    let readOnly = driver.install(memoryObject!, rights: TarwinRights.read)
    XCTAssertEqual(make(&driver, slot, readOnly), status(4))
    // Another process holding the slot object's handle is not its driver.
    var header: UnsafePointer<ObjectHeader>? = nil
    _ = driver.fences.calls.withObject(named: slot, need: 0) { header = $0 }
    var other = FenceKernel(host, host.process(handles: 8), thread: 1)
    let stolen = other.install(header!, rights: TarwinRights.manage)
    let theirs = other.memory(words: 1).name
    XCTAssertEqual(make(&other, stolen, theirs), status(4))
    XCTAssertEqual(host.pinCount(), 0, "a refused creation left a word pinned")
    XCTAssertEqual(host.fences.pointee.fenceCount, 0)
    // The pool is bounded, and a full pool pins nothing.
    _ = driver.fence(slot, memory, word: 0)
    _ = driver.fence(slot, memory, word: 1)
    XCTAssertEqual(make(&driver, slot, memory, 16), status(30))
    XCTAssertEqual(host.pinCount(), 2)
  }

  func testAFullHandleTableDestroysTheNewFence() {
    let host = Host(slots: 4)
    XCTAssertTrue(host.plug([function(1, group: 7)]))
    // Room for the roots, the slot, the Memory object and one fence.
    var driver = FenceKernel(host, host.process(handles: 5))
    driver.installRoots()
    let slot = driver.slot(host.node(1))
    let memory = driver.memory(words: 2).name
    XCTAssertNotEqual(driver.fence(slot, memory), 0)
    XCTAssertEqual(
      driver.createFence(slot: slot, memory: memory, offset: 8, initial: 0).status,
      status(30))
    host.drainFences()
    XCTAssertEqual(host.fences.pointee.fenceCount, 1)
    XCTAssertEqual(host.pinCount(), 1)
  }

  func testSignalersAndWaitersRaceWithoutLosingAWake() {
    let host = Host(slots: 4, threads: 8, waiters: 8)
    var (driver, slot, memory, _) = driver(host)
    let fence = driver.fence(slot, memory)
    let process = driver.process
    let rounds: UInt64 = 300
    let waiters = (1...4).map { thread in
      Running { () -> UInt64 in
        var client = FenceKernel(host, process, thread: thread)
        var bad: UInt64 = 0
        for value in 1...rounds where client.wait(fence, value) != 0 { bad += 1 }
        return bad
      }
    }
    for value in 1...rounds {
      XCTAssertEqual(driver.signal(fence, value), 0)
      if value % 16 == 0 { usleep(100) }
    }
    for waiter in waiters { XCTAssertEqual(waiter.result(), 0) }
  }
}
