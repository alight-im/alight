import KCore
import XCTest

@testable import TarwinArchHostedMachine

private final class Progress: @unchecked Sendable {
  private let count = KernelAtomicUInt32(0)
  var value: UInt32 { count.loadAcquire() }
  func advance() { _ = count.wrappingAddRelease(1) }
}

final class ShadowStackTests: XCTestCase {
  private func withUserShadowStack(
    pages: Int = 1,
    _ body: (HostedMachine, HostedAddressSpace, _ low: UInt64, _ top: UInt64) throws -> Void
  ) throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let page = hostPageBytes()
    let memory = try XCTUnwrap(hostAllocatePages(bytes: (pages + 1) * page))
    defer { hostReleasePages(memory, bytes: (pages + 1) * page) }
    let space = HostedAddressSpace(machine: machine)
    // An ordinary data page directly below would be reachable by an
    // overflow if nothing stopped it; the page between is left unmapped.
    let low = UInt(0x4000_0000)
    XCTAssertTrue(space.map(low, host: memory, pageCount: pages, access: [.read, .shadowStack]))
    XCTAssertTrue(
      space.map(low - UInt(2 * page), host: memory + pages * page, pageCount: 1, access: [.read, .write]))
    try machine.run(cpu: 0) {
      machine.activate(space)
      try body(machine, space, UInt64(low), UInt64(low) + UInt64(pages * page))
    }!
  }

  func testReturnsMustMatchTheCallsThatRecordedThem() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let stack = try XCTUnwrap(HostedShadowStack())
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.selectShadowStack(stack))
      XCTAssertNil(machine.shadowCall(0x1000))
      XCTAssertNil(machine.shadowCall(0x2000))
      XCTAssertEqual(stack.returnAddress(at: 0), 0x2000)
      XCTAssertEqual(stack.returnAddress(at: 1), 0x1000)
      XCTAssertNil(stack.returnAddress(at: 2))
      // A return somewhere else is refused and nothing is consumed.
      XCTAssertEqual(machine.shadowReturn(to: 0xBAD), .mismatch(expected: 0x2000, found: 0xBAD))
      XCTAssertEqual(stack.depth, 2)
      XCTAssertNil(machine.shadowReturn(to: 0x2000))
      // Skipping a frame is refused as well.
      XCTAssertEqual(machine.shadowReturn(to: 0x2000), .mismatch(expected: 0x1000, found: 0x2000))
      XCTAssertNil(machine.shadowReturn(to: 0x1000))
      XCTAssertEqual(stack.pointer, stack.top)
    }
  }

  func testRunningOffEitherEndFaultsAtTheGuardPage() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let stack = try XCTUnwrap(HostedShadowStack(bytes: 64))
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.selectShadowStack(stack))
      guard case .access(let above, .read)? = machine.shadowReturn(to: 1) else {
        return XCTFail("a return on an empty shadow stack must fault")
      }
      XCTAssertTrue(stack.isGuard(UInt(above)))
      for index in 0..<stack.entryCapacity { XCTAssertNil(machine.shadowCall(UInt64(index))) }
      guard case .access(let below, .write)? = machine.shadowCall(7) else {
        return XCTFail("a call on a full shadow stack must fault")
      }
      XCTAssertTrue(stack.isGuard(UInt(below)))
      XCTAssertFalse(stack.contains(UInt(below)))
      // The refused call recorded nothing.
      XCTAssertEqual(stack.depth, stack.entryCapacity)
      XCTAssertNil(machine.shadowReturn(to: UInt64(stack.entryCapacity - 1)))
    }
  }

  func testWithoutAShadowStackNothingIsChecked() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.run(cpu: 0) {
      XCTAssertNil(machine.activeShadowStack)
      XCTAssertNil(machine.shadowCall(1))
      XCTAssertNil(machine.shadowReturn(to: 2))
    }
    // Off the machine there is no context to select one on.
    XCTAssertFalse(machine.selectShadowStack(try XCTUnwrap(HostedShadowStack())))
  }

  func testOneContextHoldsAShadowStackAtATime() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    let stack = try XCTUnwrap(HostedShadowStack())
    let other = try XCTUnwrap(HostedShadowStack())
    let refused = Flag()
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.selectShadowStack(stack))
      XCTAssertNil(machine.shadowCall(0x51))
      let thread = machine.start(cpu: 1) {
        if !machine.selectShadowStack(stack) { refused.set() }
      }
      thread?.join()
      XCTAssertTrue(refused.isSet)
      // Giving it up keeps what it holds; taking it back resumes there.
      XCTAssertTrue(machine.selectShadowStack(other))
      XCTAssertFalse(stack.isBusy)
      XCTAssertNotNil(machine.shadowReturn(to: 0x51), "the call was recorded on the stack given up")
    }
    XCTAssertFalse(other.isBusy, "leaving the CPU frees the stack")
    let taken = Flag()
    machine.start(cpu: 1) {
      if machine.selectShadowStack(stack), machine.shadowReturn(to: 0x51) == nil { taken.set() }
    }?.join()
    XCTAssertTrue(taken.isSet)
  }

  func testAContextRunsOnItsOwnShadowStackAcrossSwitches() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let bootShadow = try XCTUnwrap(HostedShadowStack())
    let threadShadow = try XCTUnwrap(HostedShadowStack())
    let seen = Recorder<UInt64?>()
    try machine.run(cpu: 0) {
      let boot = try XCTUnwrap(machine.currentContext)
      XCTAssertTrue(machine.selectShadowStack(bootShadow))
      XCTAssertNil(machine.shadowCall(0xB007))
      let context = try XCTUnwrap(
        HostedMachineContext(stack: try XCTUnwrap(HostedKernelStack()), shadowStack: threadShadow) {
          seen.append(machine.activeShadowStack === threadShadow ? 1 : 0)
          _ = machine.shadowCall(0x7EAD)
          _ = machine.switchContext(to: boot)
          // Resumed: still on its own stack, with its own call recorded.
          seen.append(machine.shadowReturn(to: 0x7EAD) == nil ? 1 : 0)
          return boot
        })
      XCTAssertTrue(threadShadow.isBusy, "held from creation")
      XCTAssertNil(HostedMachineContext(stack: try XCTUnwrap(HostedKernelStack()), shadowStack: threadShadow) { boot })
      XCTAssertTrue(machine.switchContext(to: context))
      // Back on the boot context: its stack is untouched by the other's call.
      XCTAssertTrue(machine.activeShadowStack === bootShadow)
      XCTAssertEqual(bootShadow.depth, 1)
      XCTAssertEqual(threadShadow.returnAddress(at: 0), 0x7EAD)
      XCTAssertTrue(machine.switchContext(to: context))
      XCTAssertNil(machine.shadowReturn(to: 0xB007))
      context.join()
    }!
    XCTAssertEqual(seen.values, [1, 1])
    XCTAssertFalse(threadShadow.isBusy, "a finished context gives its shadow stack up")
  }

  func testAContextThatNeverRanGivesItsShadowStackBack() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let shadow = try XCTUnwrap(HostedShadowStack())
    try machine.run(cpu: 0) {
      let boot = try XCTUnwrap(machine.currentContext)
      var context = HostedMachineContext(stack: try XCTUnwrap(HostedKernelStack()), shadowStack: shadow) { boot }
      XCTAssertNotNil(context)
      XCTAssertTrue(shadow.isBusy)
      context = nil
      XCTAssertFalse(shadow.isBusy)
    }!
  }

  func testAKernelViolationIsAPanicAndAUserOneAUserFault() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let stack = try XCTUnwrap(HostedShadowStack())
    let seen = Recorder<HostedExceptionDisposition>()
    machine.setExceptionHandler { _, _, disposition in seen.append(disposition) }
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.selectShadowStack(stack))
      XCTAssertNil(machine.shadowCall(0x10))
      let fault = machine.shadowReturn(to: 0x20)
      var kernel = HostedTrapFrame(origin: .kernel)
      XCTAssertEqual(machine.takeShadowStackFault(fault!, frame: &kernel), .kernelPanic)
      var user = HostedTrapFrame(origin: .user)
      XCTAssertEqual(
        machine.takeShadowStackFault(.mismatch(expected: 1, found: 2), frame: &user),
        .userFault(.shadowStack))
      // Running off a user shadow stack is the page fault at its guard.
      XCTAssertEqual(
        machine.takeShadowStackFault(.access(address: 0x4000, access: .write), frame: &user),
        .userFault(.dataFault))
    }
    XCTAssertEqual(seen.values.count, 3)
  }

  func testUserStoresCannotReachShadowStackMemory() throws {
    try withUserShadowStack { machine, space, low, top in
      let copy = HostedUserCopy(machine: machine)
      var state = HostedUserShadowStack(pointer: top)
      XCTAssertNil(machine.userShadowCall(&state, returnAddress: 0x1111))
      // Substituting the return address through an ordinary store fails,
      // by byte, by word and by copy, and the entry is intact.
      XCTAssertFalse(copy.storeUserByte(0xFF, to: state.pointer))
      XCTAssertFalse(copy.storeUserWord(0x2222, to: state.pointer))
      var forged = UInt64(0x2222)
      XCTAssertFalse(withUnsafeBytes(of: &forged) { copy.copyOut($0, to: state.pointer) })
      XCTAssertEqual(copy.loadUserWord(from: state.pointer), 0x1111, "user code may read its shadow stack")
      XCTAssertEqual(machine.userShadowReturn(&state, to: 0x2222), .mismatch(expected: 0x1111, found: 0x2222))
      XCTAssertNil(machine.userShadowReturn(&state, to: 0x1111))
      XCTAssertEqual(state.pointer, top)
      // No mapping is both writable and shadow stack.
      XCTAssertFalse(space.protect(UInt(low), pageCount: 1, access: [.read, .write, .shadowStack]))
      XCTAssertFalse(copy.storeUserWord(1, to: low))
    }
  }

  func testUserShadowStackStaysWithinItsMapping() throws {
    try withUserShadowStack { machine, _, low, top in
      let copy = HostedUserCopy(machine: machine)
      var state = HostedUserShadowStack(pointer: top)
      XCTAssertEqual(machine.userShadowReturn(&state, to: 0), .access(address: top, access: .read))
      for index in 0..<(top - low) / 8 {
        XCTAssertNil(machine.userShadowCall(&state, returnAddress: index))
      }
      XCTAssertEqual(state.pointer, low)
      XCTAssertEqual(
        machine.userShadowCall(&state, returnAddress: 9), .access(address: low - 8, access: .write))
      XCTAssertEqual(state.pointer, low)
      // A pointer steered at ordinary writable memory is not a shadow stack.
      let data = low - UInt64(2 * hostPageBytes())
      var steered = HostedUserShadowStack(pointer: data + 64)
      XCTAssertTrue(copy.storeUserWord(0x77, to: data + 64))
      XCTAssertEqual(
        machine.userShadowReturn(&steered, to: 0x77), .access(address: data + 64, access: .read))
      XCTAssertEqual(
        machine.userShadowCall(&steered, returnAddress: 1), .access(address: data + 56, access: .write))
      XCTAssertFalse(copy.storeUserShadowWord(1, to: data + 64))
      XCTAssertNil(copy.loadUserShadowWord(from: data + 64))
      // A misaligned pointer names no entry.
      var odd = HostedUserShadowStack(pointer: top - 4)
      XCTAssertNotNil(machine.userShadowReturn(&odd, to: 0))
    }
  }

  func testARestoreTokenSwitchesExactlyOnce() throws {
    try withUserShadowStack(pages: 2) { machine, _, low, top in
      let copy = HostedUserCopy(machine: machine)
      let page = UInt64(hostPageBytes())
      // The kernel prepares a second stack (the lower page) for a new
      // thread by writing its first restore token.
      let firstToken = low + page - 8
      XCTAssertTrue(copy.storeUserShadowWord(HostedUserShadowStack.restoreToken(at: firstToken), to: firstToken))
      var thread = HostedUserShadowStack(pointer: top)
      XCTAssertNil(machine.userShadowCall(&thread, returnAddress: 0xAAAA))
      // It leaves a token on its own stack and switches to the prepared one.
      var saved: UInt64 = 0
      XCTAssertNil(machine.userShadowSaveToken(&thread, token: &saved))
      XCTAssertNil(machine.userShadowRestore(&thread, token: firstToken))
      XCTAssertEqual(thread.pointer, low + page)
      // The token is spent: nothing can switch there again.
      var second = HostedUserShadowStack(pointer: top)
      XCTAssertEqual(machine.userShadowRestore(&second, token: firstToken), .token(address: firstToken))
      XCTAssertEqual(second.pointer, top)
      // A return address is not a token, and neither is ordinary memory.
      XCTAssertEqual(machine.userShadowRestore(&second, token: top - 8), .token(address: top - 8))
      let data = low - 2 * page
      XCTAssertTrue(copy.storeUserWord(HostedUserShadowStack.restoreToken(at: data), to: data))
      XCTAssertEqual(
        machine.userShadowRestore(&second, token: data), .access(address: data, access: .read))
      // Switching back lands above the saved token, on the recorded call.
      XCTAssertNil(machine.userShadowRestore(&thread, token: saved))
      XCTAssertNil(machine.userShadowReturn(&thread, to: 0xAAAA))
      XCTAssertEqual(thread.pointer, top)
    }
  }

  func testRacingThreadsCannotBothTakeOneToken() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4))
    let page = hostPageBytes()
    let memory = try XCTUnwrap(hostAllocatePages(bytes: page))
    defer { hostReleasePages(memory, bytes: page) }
    let space = HostedAddressSpace(machine: machine)
    let low = UInt64(0x4000_0000)
    XCTAssertTrue(space.map(UInt(low), host: memory, pageCount: 1, access: [.read, .shadowStack]))
    let rounds = 200
    let wins = Progress()
    let go = Progress()
    let threads = (1..<4).compactMap { cpu in
      machine.start(cpu: cpu) {
        machine.activate(space)
        var round: UInt32 = 0
        while round < UInt32(rounds) {
          if go.value <= round { hostedSpinPause(); continue }
          var state = HostedUserShadowStack(pointer: 0)
          if machine.userShadowRestore(&state, token: low + UInt64(round) * 8) == nil { wins.advance() }
          round += 1
        }
      }
    }
    machine.run(cpu: 0) {
      machine.activate(space)
      let copy = HostedUserCopy(machine: machine)
      for round in 0..<UInt64(rounds) {
        let at = low + round * 8
        XCTAssertTrue(copy.storeUserShadowWord(HostedUserShadowStack.restoreToken(at: at), to: at))
        go.advance()
      }
    }
    threads.forEach { $0.join() }
    XCTAssertEqual(threads.count, 3)
    XCTAssertEqual(wins.value, UInt32(rounds))
  }

  func testUnmappingAShadowStackEndsItsUse() throws {
    try withUserShadowStack { machine, space, low, top in
      var state = HostedUserShadowStack(pointer: top)
      XCTAssertNil(machine.userShadowCall(&state, returnAddress: 5))
      XCTAssertEqual(space.unmap(UInt(low), pageCount: 1), 1)
      XCTAssertEqual(
        machine.userShadowReturn(&state, to: 5), .access(address: top - 8, access: .read))
    }
  }
}
