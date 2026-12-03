import KCore
import XCTest

@testable import TarwinArchHostedMachine

final class MutexBox: @unchecked Sendable {
  let mutex: KernelMutex<HostedSleepBackend>
  var value = 0
  init(_ backend: HostedSleepBackend) { mutex = KernelMutex(backend: backend) }
}

final class RwBox: @unchecked Sendable {
  let lock: KernelRwLock<HostedSleepBackend>
  var value = 0
  init(_ backend: HostedSleepBackend) { lock = KernelRwLock(backend: backend) }
}

final class SpinBox: @unchecked Sendable {
  let lock: InterruptMaskingSpinLock<HostedInterruptMask>
  var value = 0
  init(_ machine: HostedMachine) { lock = InterruptMaskingSpinLock(mask: HostedInterruptMask(machine: machine)) }
}

func hostThreads(_ count: Int, _ body: @escaping @Sendable (Int) -> Void) {
  let threads = (0..<count).compactMap { index in HostThreadHandle(stack: nil) { body(index) } }
  XCTAssertEqual(threads.count, count)
  threads.forEach { $0.join() }
}

final class SleepBackendTests: XCTestCase {
  func testOwnerTokensAreValidUniqueAndStablePerThread() {
    let tokens = Recorder<UInt32>()
    let gate = Flag()
    // All threads alive at once, so no token may repeat.
    let threads = (0..<16).compactMap { _ in
      HostThreadHandle(stack: nil) {
        let token = hostedCurrentOwnerToken()!
        XCTAssertEqual(token, hostedCurrentOwnerToken())
        XCTAssertTrue(KernelMutex<HostedSleepBackend>.validOwnerToken(token))
        tokens.append(token)
        while !gate.isSet { usleep(100) }
      }
    }
    while tokens.count < 16 { usleep(100) }
    XCTAssertEqual(Set(tokens.values).count, 16)
    gate.set()
    threads.forEach { $0.join() }
  }

  func testWaitRefusesAStaleValueAndWakeIsFIFOAndCounted() {
    let backend = HostedSleepBackend()
    let word = UnsafeMutablePointer<KernelAtomicUInt64>.allocate(capacity: 1)
    word.initialize(to: KernelAtomicUInt64(7))
    defer { word.deallocate() }
    let address = UInt(bitPattern: word)
    XCTAssertFalse(backend.wait64(wordAddress: address, expected: 8), "value changed: no sleep")
    XCTAssertEqual(backend.wake(wordAddress: address, count: 1), 0)

    let order = Recorder<Int>()
    var threads: [HostThreadHandle] = []
    for index in 0..<4 {
      threads.append(HostThreadHandle(stack: nil) {
        XCTAssertTrue(backend.wait64(wordAddress: address, expected: 7))
        order.append(index)
      }!)
      while backend.lot.waiterCount(wordAddress: address) < index + 1 { usleep(100) }
    }
    XCTAssertEqual(backend.wake(wordAddress: address, count: 1), 1)
    while order.count < 1 { usleep(100) }
    XCTAssertEqual(order.values, [0], "longest waiter first")
    XCTAssertEqual(backend.wake(wordAddress: address, count: 2), 2)
    while order.count < 3 { usleep(100) }
    XCTAssertEqual(Set(order.values), [0, 1, 2])
    XCTAssertEqual(backend.wake(wordAddress: address, count: .max), 1)
    threads.forEach { $0.join() }
    XCTAssertEqual(backend.lot.waiterCount(wordAddress: address), 0)
  }

  func testOwnerCanSpinFollowsWhetherTheOwnerIsBlocked() {
    let backend = HostedSleepBackend()
    let word = UnsafeMutablePointer<KernelAtomicUInt32>.allocate(capacity: 1)
    word.initialize(to: KernelAtomicUInt32(0))
    defer { word.deallocate() }
    let address = UInt(bitPattern: word)
    let token = Recorder<UInt32>()
    let thread = HostThreadHandle(stack: nil) {
      token.append(backend.currentOwnerToken()!)
      XCTAssertTrue(backend.wait32(wordAddress: address, expected: 0, ownerToken: 1))
    }!
    while backend.lot.waiterCount(wordAddress: address) == 0 { usleep(100) }
    let owner = token.values[0]
    XCTAssertFalse(backend.ownerCanSpin(owner), "a blocked owner cannot make progress")
    XCTAssertEqual(backend.wake(wordAddress: address, count: 1), 1)
    thread.join()
    XCTAssertFalse(backend.ownerCanSpin(owner), "a dead owner cannot either")
    XCTAssertTrue(backend.ownerCanSpin(backend.currentOwnerToken()!))
  }

  func testKernelMutexExcludesUnderContention() {
    let box = MutexBox(HostedSleepBackend())
    hostThreads(6) { _ in
      for _ in 0..<2_000 {
        XCTAssertTrue(box.mutex.lock())
        box.value += 1
        box.mutex.unlock()
      }
    }
    XCTAssertEqual(box.value, 12_000)
  }

  func testKernelMutexWaiterSleepsUntilUnlock() {
    let backend = HostedSleepBackend()
    let box = MutexBox(backend)
    XCTAssertTrue(box.mutex.lock())
    let got = Flag()
    let thread = HostThreadHandle(stack: nil) {
      XCTAssertTrue(box.mutex.lock())
      got.set()
      box.mutex.unlock()
    }!
    usleep(20_000)
    XCTAssertFalse(got.isSet)
    box.mutex.unlock()
    thread.join()
    XCTAssertTrue(got.isSet)
  }

  func testKernelRwLockSharesReadersExcludesWritersAndRegistersOwners() {
    let backend = HostedSleepBackend()
    let box = RwBox(backend)
    XCTAssertTrue(box.lock.lockExclusive())
    XCTAssertEqual(backend.lot.ownedLockCount, 1)
    box.lock.unlockExclusive()
    XCTAssertEqual(backend.lot.ownedLockCount, 0)
    XCTAssertTrue(box.lock.lockShared())
    XCTAssertEqual(backend.lot.ownedLockCount, 1)
    let reader = HostThreadHandle(stack: nil) {
      XCTAssertTrue(box.lock.lockShared(), "readers share")
      box.lock.unlockShared()
    }!
    reader.join()
    box.lock.unlockShared()

    hostThreads(6) { index in
      for round in 0..<1_000 {
        if (index + round) % 4 == 0 {
          XCTAssertTrue(box.lock.lockExclusive())
          box.value += 1
          box.lock.unlockExclusive()
        } else {
          XCTAssertTrue(box.lock.lockShared())
          _ = box.value
          box.lock.unlockShared()
        }
      }
    }
    XCTAssertEqual(box.value, 1_500)
    XCTAssertEqual(backend.lot.ownedLockCount, 0, "every ownership was released")
  }

  func testInterruptMaskingSpinLockOverTheMachineMaskExcludesAcrossCPUs() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4))
    let box = SpinBox(machine)
    let delivered = Flag()
    machine.setInterruptHandler { _ in
      delivered.add()
      // An interrupt taken while this CPU held the lock would deadlock here.
      box.lock.withCritical(pause: hostedSpinPause) { box.value += 1 }
    }
    let threads = try (0..<4).map { cpu in
      try XCTUnwrap(machine.start(cpu: cpu) {
        machine.restoreInterrupts(0)
        for _ in 0..<500 {
          box.lock.withCritical(pause: hostedSpinPause) {
            machine.sendReschedule(to: cpu)
            machine.pollInterrupts()
            box.value += 1
          }
        }
      })
    }
    threads.forEach { $0.join() }
    XCTAssertEqual(UInt64(box.value), 2_000 + delivered.total)
    XCTAssertGreaterThan(delivered.total, 0)
  }
}

final class KernelStackTests: XCTestCase {
  func testStackHasAGuardImmediatelyBelowAndRefusesUndersize() throws {
    XCTAssertNil(HostedKernelStack(bytes: HostedKernelStack.kernelStackBytes - 1))
    let stack = try XCTUnwrap(HostedKernelStack(bytes: HostedKernelStack.kernelStackBytes + 1))
    XCTAssertGreaterThan(stack.stackBytes, HostedKernelStack.kernelStackBytes, "rounded up to pages")
    XCTAssertEqual(stack.stackBytes % hostPageBytes(), 0)
    let base = UInt(bitPattern: stack.base)
    XCTAssertTrue(stack.isGuard(base - 1))
    XCTAssertFalse(stack.isGuard(base))
    XCTAssertTrue(stack.contains(base))
    XCTAssertTrue(stack.contains(UInt(bitPattern: stack.top) - 1))
    XCTAssertFalse(stack.contains(UInt(bitPattern: stack.top)))
    XCTAssertGreaterThan(stack.guardBytes, 0)
  }

  func testGuardPageFaultsInsteadOfBeingWritten() throws {
    // The guard is inaccessible to the host: the kernel reports it as such.
    let stack = try XCTUnwrap(HostedKernelStack())
    let guardAddress = UInt(bitPattern: stack.base) - 1
    #if canImport(Glibc)
      // mincore-free probe: writing through the kernel fails with EFAULT.
      var pipeEnds: [Int32] = [0, 0]
      XCTAssertEqual(pipe(&pipeEnds), 0)
      defer { close(pipeEnds[0]); close(pipeEnds[1]) }
      XCTAssertEqual(write(pipeEnds[1], UnsafeRawPointer(bitPattern: guardAddress), 1), -1)
      XCTAssertEqual(errno, EFAULT)
      XCTAssertEqual(write(pipeEnds[1], UnsafeRawPointer(stack.base), 1), 1)
    #endif
  }

  func testHighWaterMeasuresDepthAndTheDepthRule() throws {
    let stack = try XCTUnwrap(HostedKernelStack())
    XCTAssertEqual(stack.highWaterBytes(), 0)
    XCTAssertTrue(stack.withinDepthRule())
    let shallow = stack.top - 128
    shallow.storeBytes(of: 1, as: UInt.self)
    let small = stack.highWaterBytes()
    XCTAssertEqual(small, 128)
    XCTAssertTrue(stack.withinDepthRule())
    stack.base.storeBytes(of: 1, as: UInt.self)
    XCTAssertEqual(stack.highWaterBytes(), stack.stackBytes)
    XCTAssertFalse(stack.withinDepthRule())
    XCTAssertFalse(stack.withinDepthRule(of: HostedKernelStack.kernelStackBytes))
  }
}

final class ContextTests: XCTestCase {
  func testContextRunsOnItsOwnStackAndSwitchesBack() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let stack = try XCTUnwrap(HostedKernelStack())
    let trace = Recorder<String>()
    machine.run(cpu: 0) {
      let boot = machine.currentContext!
      XCTAssertTrue(boot === machine.currentContext)
      XCTAssertFalse(machine.switchContext(to: boot), "already running")
      let worker = HostedMachineContext(stack: stack) {
        var local = 0
        withUnsafePointer(to: &local) { XCTAssertTrue(stack.contains(UInt(bitPattern: $0))) }
        XCTAssertEqual(machine.currentCPU, 0)
        trace.append("worker 1")
        XCTAssertTrue(machine.switchContext(to: boot))
        trace.append("worker 2")
        return boot
      }!
      trace.append("boot 1")
      XCTAssertTrue(machine.switchContext(to: worker))
      XCTAssertEqual(machine.currentCPU, 0)
      trace.append("boot 2")
      XCTAssertFalse(worker.isFinished)
      XCTAssertTrue(machine.switchContext(to: worker))
      trace.append("boot 3")
      worker.join()
      XCTAssertTrue(worker.isFinished)
      XCTAssertFalse(machine.switchContext(to: worker), "finished contexts never resume")
    }
    XCTAssertEqual(trace.values, ["boot 1", "worker 1", "boot 2", "worker 2", "boot 3"])
    XCTAssertGreaterThan(stack.highWaterBytes(), 0)
    XCTAssertNil(machine.currentContext)
  }

  func testSwitchKeepsCPUStateAndDeliversInterruptsToTheRunningContext() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let seen = Recorder<String>()
    machine.setInterruptHandler { _ in seen.append("interrupt") }
    machine.run(cpu: 0) {
      let boot = machine.currentContext!
      XCTAssertTrue(machine.installPerCPUBase(0x4000))
      let worker = HostedMachineContext(stack: HostedKernelStack()!) {
        XCTAssertEqual(machine.perCPUBase(), 0x4000, "per-CPU state belongs to the CPU")
        XCTAssertTrue(machine.interruptsMasked)
        machine.sendReschedule(to: 0)
        seen.append("worker unmasks")
        machine.restoreInterrupts(0)
        return boot
      }!
      XCTAssertTrue(machine.switchContext(to: worker))
      XCTAssertFalse(machine.interruptsMasked, "the mask travels with the CPU")
      worker.join()
    }
    XCTAssertEqual(seen.values, ["worker unmasks", "interrupt"])
  }

  func testAContextMigratesBetweenCPUs() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let cpus = Recorder<Int>()
    let parked = Flag()
    let holder = Recorder<HostedMachineContext>()
    let worker = HostedMachineContext(stack: HostedKernelStack()!) {
      cpus.append(machine.currentCPU!)
      XCTAssertTrue(machine.switchContext(to: holder.values[0]))
      cpus.append(machine.currentCPU!)
      return holder.values[1]
    }!
    machine.run(cpu: 0) {
      holder.append(machine.currentContext!)
      XCTAssertTrue(machine.switchContext(to: worker))
      parked.set()
    }
    XCTAssertTrue(parked.isSet)
    let other = try XCTUnwrap(machine.start(cpu: 1) {
      holder.append(machine.currentContext!)
      XCTAssertTrue(machine.switchContext(to: worker))
    })
    other.join()
    worker.join()
    XCTAssertEqual(cpus.values, [0, 1])
  }

  func testOnlyOneResumerWinsASuspendedContext() throws {
    for _ in 0..<50 {
      let context = try XCTUnwrap(HostedMachineContext(stack: HostedKernelStack()!) { fatalError("never runs") })
      let wins = Flag()
      hostThreads(4) { _ in if context.claim() { wins.add() } }
      XCTAssertEqual(wins.total, 1)
    }
  }

  func testAContextThatNeverRanIsReleasedWithItsThread() throws {
    let stack = try XCTUnwrap(HostedKernelStack())
    weak var weakContext: HostedMachineContext?
    do {
      let context = HostedMachineContext(stack: stack) { fatalError("never runs") }
      weakContext = context
    }
    XCTAssertNil(weakContext)
    XCTAssertEqual(stack.highWaterBytes() >= 0, true)
  }
}

/// The members of tarwin-syscall's `UserCopyPrimitive`, which the port
/// matches without importing it.
protocol UserCopyPrimitiveShape {
  func loadUserByte(from address: UInt64) -> UInt8?
  func storeUserByte(_ value: UInt8, to address: UInt64) -> Bool
  func loadUserWord(from address: UInt64) -> UInt64?
  func storeUserWord(_ value: UInt64, to address: UInt64) -> Bool
  func loadUserBytes(from address: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool
  func storeUserBytes(_ source: UnsafeRawBufferPointer, to address: UInt64) -> Bool
}
extension HostedUserCopy: UserCopyPrimitiveShape {}

final class UserAccessTests: XCTestCase {
  private func pages(_ count: Int) -> UnsafeMutableRawPointer {
    let page = hostPageBytes()
    let memory = UnsafeMutableRawPointer.allocate(byteCount: count * page, alignment: page)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: count * page)
    return memory
  }

  func testCheckedAccessFailsInsteadOfFaulting() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let page = UInt(space.pageBytes)
    let memory = pages(3)
    defer { memory.deallocate() }
    let copy = HostedUserCopy(machine: machine)
    XCTAssertFalse(space.map(0x10001, host: memory, pageCount: 1, access: [.read]))
    XCTAssertFalse(space.map(HostedAddressSpace.userLimit, host: memory, pageCount: 1, access: [.read]))
    XCTAssertFalse(space.map(HostedAddressSpace.userLimit - page, host: memory, pageCount: 2, access: [.read]))
    XCTAssertTrue(space.map(0x10000, host: memory, pageCount: 2, access: [.read, .write]))
    XCTAssertTrue(space.map(0x10000 + 2 * page, host: memory + 2 * Int(page), pageCount: 1, access: [.read]))
    XCTAssertFalse(space.map(0x10000 + page, host: memory, pageCount: 4, access: [.read]), "overlap")

    XCTAssertNil(copy.loadUserByte(from: 0x10000), "no CPU")
    machine.run(cpu: 0) {
      XCTAssertNil(copy.loadUserByte(from: 0x10000), "no active space")
      XCTAssertTrue(machine.activate(space))
      XCTAssertTrue(copy.storeUserByte(0xAB, to: 0x10003))
      XCTAssertEqual(copy.loadUserByte(from: 0x10003), 0xAB)
      XCTAssertEqual(memory.load(fromByteOffset: 3, as: UInt8.self), 0xAB)
      XCTAssertNil(copy.loadUserByte(from: 0x10000 - 1))
      XCTAssertNil(copy.loadUserByte(from: UInt64.max))
      XCTAssertNil(copy.loadUserByte(from: UInt64(HostedAddressSpace.userLimit)))

      // Words: aligned, unaligned, across a page, across into read-only.
      XCTAssertTrue(copy.storeUserWord(0x1122_3344_5566_7788, to: 0x10008))
      XCTAssertEqual(copy.loadUserWord(from: 0x10008), 0x1122_3344_5566_7788)
      XCTAssertEqual(copy.loadUserByte(from: 0x10008), 0x88, "little-endian")
      let straddle = UInt64(0x10000 + page - 3)
      XCTAssertTrue(copy.storeUserWord(0x0102_0304_0506_0708, to: straddle))
      XCTAssertEqual(copy.loadUserWord(from: straddle), 0x0102_0304_0506_0708)
      let intoReadOnly = UInt64(0x10000 + 2 * page - 3)
      XCTAssertEqual(copy.loadUserWord(from: intoReadOnly), 0)
      XCTAssertFalse(copy.storeUserWord(.max, to: intoReadOnly))
      XCTAssertEqual(copy.loadUserWord(from: intoReadOnly), 0, "a refused store writes nothing")
      XCTAssertFalse(copy.storeUserByte(1, to: UInt64(0x10000 + 2 * page)))
      XCTAssertNil(copy.loadUserWord(from: UInt64(0x10000 + 3 * page - 4)), "runs off the mapping")
      XCTAssertNil(copy.loadUserWord(from: UInt64.max - 3))

      // Bulk copies.
      let source = [UInt8](0..<200).map { $0 &* 3 }
      let across = UInt64(0x10000 + page - 100)
      XCTAssertTrue(source.withUnsafeBytes { copy.copyOut($0, to: across) })
      var back = [UInt8](repeating: 0, count: 200)
      XCTAssertTrue(back.withUnsafeMutableBytes { copy.copyIn(from: across, to: $0) })
      XCTAssertEqual(back, source)
      let partlyReadOnly = UInt64(0x10000 + 2 * page - 100)
      XCTAssertFalse(source.withUnsafeBytes { copy.copyOut($0, to: partlyReadOnly) })
      XCTAssertEqual(copy.loadUserByte(from: partlyReadOnly), 0, "nothing written by the refused copy")
      XCTAssertFalse(back.withUnsafeMutableBytes { copy.copyIn(from: UInt64(0x10000 + 3 * page - 100), to: $0) })

      machine.activate(nil)
      XCTAssertNil(copy.loadUserByte(from: 0x10003))
    }
    let other = try XCTUnwrap(HostedMachine(cpuCount: 1))
    other.run(cpu: 0) { XCTAssertFalse(other.activate(space), "a space belongs to its machine") }
  }

  /// The bulk members of the system-call layer's boundary do what its
  /// single accesses do, byte for byte, at every alignment and across
  /// pages, and fail where they fail.
  func testBulkBoundaryCopiesAgreeWithSingleAccesses() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let space = HostedAddressSpace(machine: machine)
    let page = UInt64(space.pageBytes)
    let memory = pages(4)
    defer { memory.deallocate() }
    let base: UInt64 = 0x40000
    XCTAssertTrue(space.map(UInt(base), host: memory, pageCount: 3, access: [.read, .write]))
    XCTAssertTrue(
      space.map(UInt(base + 3 * page), host: memory + 3 * Int(page), pageCount: 1, access: [.read]))
    let copy = HostedUserCopy(machine: machine)
    func viaSingles(_ address: UInt64, _ count: Int) -> [UInt8]? {
      var bytes: [UInt8] = []
      for index in 0..<count {
        guard let byte = copy.loadUserByte(from: address + UInt64(index)) else { return nil }
        bytes.append(byte)
      }
      return bytes
    }
    var empty = [UInt8]()
    XCTAssertFalse(
      [1 as UInt8].withUnsafeBytes { copy.storeUserBytes($0, to: base) }, "no CPU")
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.activate(space))
      for (start, count) in [
        (base, 1), (base + 1, 7), (base + 5, 16), (base + page - 3, 9), (base + 8, Int(page)),
        (base + page - 1, Int(page) + 2), (base, 3 * Int(page)),
      ] {
        let source = (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ Int(start)) }
        XCTAssertTrue(source.withUnsafeBytes { copy.storeUserBytes($0, to: start) })
        XCTAssertEqual(viaSingles(start, count), source)
        var back = [UInt8](repeating: 0, count: count)
        XCTAssertTrue(back.withUnsafeMutableBytes { copy.loadUserBytes(from: start, into: $0) })
        XCTAssertEqual(back, source)
      }
      // Nothing to copy succeeds anywhere, as the single accesses never run.
      XCTAssertTrue(empty.withUnsafeMutableBytes { copy.loadUserBytes(from: 0, into: $0) })
      XCTAssertTrue(empty.withUnsafeBytes { copy.storeUserBytes($0, to: 0) })

      // A load that reaches the read-only page succeeds; one that runs off
      // the mapping, out of the user half or around the address space fails.
      var back = [UInt8](repeating: 0, count: 64)
      XCTAssertTrue(back.withUnsafeMutableBytes { copy.loadUserBytes(from: base + 3 * page - 32, into: $0) })
      XCTAssertFalse(back.withUnsafeMutableBytes { copy.loadUserBytes(from: base + 4 * page - 32, into: $0) })
      XCTAssertFalse(back.withUnsafeMutableBytes { copy.loadUserBytes(from: base - 1, into: $0) })
      XCTAssertFalse(
        back.withUnsafeMutableBytes {
          copy.loadUserBytes(from: UInt64(HostedAddressSpace.userLimit) - 8, into: $0)
        })
      XCTAssertFalse(back.withUnsafeMutableBytes { copy.loadUserBytes(from: UInt64.max - 8, into: $0) })

      // A store that reaches the read-only page fails there: the page
      // before it was written, as by a hardware copy, and the read-only
      // page was not.
      let before = viaSingles(base + 3 * page, 32)
      let source = [UInt8](repeating: 0xEE, count: 64)
      XCTAssertFalse(source.withUnsafeBytes { copy.storeUserBytes($0, to: base + 3 * page - 32) })
      XCTAssertEqual(viaSingles(base + 3 * page - 32, 32), [UInt8](repeating: 0xEE, count: 32))
      XCTAssertEqual(viaSingles(base + 3 * page, 32), before)
      // The all-or-nothing store leaves the writable page alone too.
      let other = [UInt8](repeating: 0x11, count: 64)
      XCTAssertFalse(other.withUnsafeBytes { copy.copyOut($0, to: base + 3 * page - 32) })
      XCTAssertEqual(viaSingles(base + 3 * page - 32, 32), [UInt8](repeating: 0xEE, count: 32))

      // Protection changes are seen by the next copy.
      XCTAssertNotNil(space.unmap(UInt(base + page), pageCount: 1))
      XCTAssertFalse(back.withUnsafeMutableBytes { copy.loadUserBytes(from: base + page - 8, into: $0) })
      XCTAssertFalse(source.withUnsafeBytes { copy.storeUserBytes($0, to: base + page - 8) })
      machine.activate(nil)
      XCTAssertFalse(back.withUnsafeMutableBytes { copy.loadUserBytes(from: base, into: $0) })
    }
  }

  func testSpacesAreIsolatedAndSwitchingKeepsCachedTranslations() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let first = HostedAddressSpace(machine: machine)
    let second = HostedAddressSpace(machine: machine)
    XCTAssertNotEqual(first.identity, second.identity)
    let memory = pages(2)
    defer { memory.deallocate() }
    XCTAssertTrue(first.map(0x20000, host: memory, pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(second.map(0x20000, host: memory + first.pageBytes, pageCount: 1, access: [.read, .write]))
    let copy = HostedUserCopy(machine: machine)
    machine.run(cpu: 0) {
      machine.activate(first)
      XCTAssertTrue(copy.storeUserByte(1, to: 0x20000))
      machine.activate(second)
      XCTAssertEqual(copy.loadUserByte(from: 0x20000), 0, "same address, another space")
      XCTAssertTrue(copy.storeUserByte(2, to: 0x20000))
      machine.activate(first)
      XCTAssertEqual(copy.loadUserByte(from: 0x20000), 1)
    }
  }

  func testUnmapAndProtectInvalidateEveryCPUBeforeReturning() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 3))
    let space = HostedAddressSpace(machine: machine)
    let memory = pages(1)
    defer { memory.deallocate() }
    XCTAssertTrue(space.map(0x30000, host: memory, pageCount: 1, access: [.read, .write]))
    let copy = HostedUserCopy(machine: machine)
    let phase = Flag()
    let warmed = Flag()
    let results = Recorder<String>()
    let threads = try (1..<3).map { cpu in
      try XCTUnwrap(machine.start(cpu: cpu) {
        machine.restoreInterrupts(0)
        machine.activate(space)
        XCTAssertNotNil(copy.loadUserByte(from: 0x30000))  // cached now
        warmed.add()
        while phase.total < 1 { machine.waitForInterrupt() }
        results.append("store \(copy.storeUserByte(9, to: 0x30000)) load \(copy.loadUserByte(from: 0x30000) != nil)")
        warmed.add()
        while phase.total < 2 { machine.waitForInterrupt() }
        results.append("load \(copy.loadUserByte(from: 0x30000) != nil)")
      })
    }
    while warmed.total < 2 { usleep(100) }
    XCTAssertTrue(space.protect(0x30000, pageCount: 1, access: [.read]))
    phase.add()
    for cpu in 1..<3 { machine.sendReschedule(to: cpu) }
    while warmed.total < 4 { usleep(100) }
    XCTAssertEqual(space.unmap(0x30000, pageCount: 1), 1)
    XCTAssertEqual(space.unmap(0x30000, pageCount: 1), 0)
    XCTAssertNil(space.unmap(0x30001, pageCount: 1))
    XCTAssertFalse(space.protect(0x30000, pageCount: 1, access: [.read]))
    phase.add()
    for cpu in 1..<3 { machine.sendReschedule(to: cpu) }
    threads.forEach { $0.join() }
    XCTAssertEqual(
      results.values.sorted(),
      ["load false", "load false", "store false load true", "store false load true"])
    XCTAssertEqual(memory.load(as: UInt8.self), 0)
  }
}

final class FeatureTests: XCTestCase {
  func testFeaturesStateWhatTheHostCanGuarantee() {
    let features = HostedProcessorFeatures.detect()
    XCTAssertEqual(features, HostedProcessorFeatures.detect())
    XCTAssertNotNil(features.instructionSet)
    XCTAssertGreaterThan(features.logicalCPUCount, 0)
    XCTAssertEqual(features.pageBytes & (features.pageBytes - 1), 0)
    XCTAssertFalse(features.memoryTagging, "not offered rather than weakened")
    XCTAssertFalse(features.shadowStacks)
    XCTAssertTrue(features.hardwareEntropy)
  }

  func testEntropyFillsEveryByteOfLargeBuffers() {
    var first = [UInt8](repeating: 0, count: 1000)
    var second = [UInt8](repeating: 0, count: 1000)
    XCTAssertTrue(first.withUnsafeMutableBytes { hostedFillEntropy($0) })
    XCTAssertTrue(second.withUnsafeMutableBytes { hostedFillEntropy($0) })
    XCTAssertNotEqual(first, second)
    XCTAssertNotEqual(Array(first[744...]), [UInt8](repeating: 0, count: 256), "the tail is filled too")
    XCTAssertTrue(hostedFillEntropy(UnsafeMutableRawBufferPointer(start: nil, count: 0)))
  }

  func testCallingThreadFormsFollowTheBoundCPU() throws {
    XCTAssertNil(hostedCurrentCPU())
    XCTAssertEqual(hostedPerCPUBase(), 0)
    XCTAssertFalse(hostedInstallPerCPUBase(0x1000))
    hostedWaitForInterrupt()
    hostedPollInterrupts()
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let seen = Flag()
    machine.setInterruptHandler { _ in seen.add() }
    machine.run(cpu: 1) {
      XCTAssertEqual(hostedCurrentCPU(), 1)
      XCTAssertTrue(hostedCurrentMachine() === machine)
      XCTAssertTrue(hostedInstallPerCPUBase(0x1000))
      XCTAssertEqual(hostedPerCPUBase(), 0x1000)
      machine.restoreInterrupts(0)
      machine.sendReschedule(to: 1)
      hostedWaitForInterrupt()
      XCTAssertEqual(seen.total, 1)
    }
  }
}
