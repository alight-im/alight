import KCore
import XCTest

@testable import TarwinArchHostedMachine

final class DebugHardwareTests: XCTestCase {
  func testABreakpointStopsOnlyTheCodeItIsFor() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertFalse(machine.setBreakpoint(0, HostedBreakpoint(address: 0x1000, scope: .user)))
    XCTAssertNil(machine.debugFetch(at: 0x1000, origin: .user))
    machine.run(cpu: 0) {
      XCTAssertNil(machine.debugFetch(at: 0x1000, origin: .user))
      XCTAssertTrue(machine.setBreakpoint(1, HostedBreakpoint(address: 0x1000, scope: .user)))
      XCTAssertEqual(
        machine.debugFetch(at: 0x1000, origin: .user), .breakpoint(index: 1, address: 0x1000))
      // It keeps stopping until the debugger takes it off.
      XCTAssertEqual(
        machine.debugFetch(at: 0x1000, origin: .user), .breakpoint(index: 1, address: 0x1000))
      XCTAssertNil(machine.debugFetch(at: 0x1004, origin: .user))
      XCTAssertNil(machine.debugFetch(at: 0x1000, origin: .kernel))
      XCTAssertTrue(
        machine.setBreakpoint(2, HostedBreakpoint(address: 0x2000, scope: [.user, .kernel])))
      XCTAssertNotNil(machine.debugFetch(at: 0x2000, origin: .kernel))
      XCTAssertNotNil(machine.debugFetch(at: 0x2000, origin: .user))
      XCTAssertTrue(machine.setBreakpoint(1, nil))
      XCTAssertNil(machine.debugFetch(at: 0x1000, origin: .user))
      XCTAssertNil(machine.debugRegisters?.breakpoint(1))
      XCTAssertEqual(machine.debugRegisters?.breakpoint(2)?.address, 0x2000)
      // Registers the CPU does not have, and a breakpoint for no code.
      XCTAssertFalse(
        machine.setBreakpoint(
          HostedMachine.breakpointRegisterCount, HostedBreakpoint(address: 0, scope: .user)))
      XCTAssertFalse(machine.setBreakpoint(-1, nil))
      XCTAssertFalse(machine.setBreakpoint(0, HostedBreakpoint(address: 0, scope: [])))
    }
  }

  func testEveryBreakpointRegisterIsIndependent() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.run(cpu: 0) {
      for index in 0..<HostedMachine.breakpointRegisterCount {
        XCTAssertTrue(
          machine.setBreakpoint(
            index, HostedBreakpoint(address: UInt64(index) * 16, scope: .kernel)))
      }
      for index in 0..<HostedMachine.breakpointRegisterCount {
        XCTAssertEqual(
          machine.debugFetch(at: UInt64(index) * 16, origin: .kernel),
          .breakpoint(index: index, address: UInt64(index) * 16))
      }
    }
  }

  func testAWatchpointStopsTheAccessesItCovers() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.run(cpu: 0) {
      XCTAssertNil(machine.debugAccess(at: 0x8000, byteCount: 8, write: true, origin: .user))
      XCTAssertTrue(
        machine.setWatchpoint(
          0, HostedWatchpoint(address: 0x8008, byteCount: 4, kind: .write, scope: .user)))
      // Any store that touches a watched byte, of any size.
      XCTAssertEqual(
        machine.debugAccess(at: 0x8008, byteCount: 1, write: true, origin: .user),
        .watchpoint(index: 0, address: 0x8008, write: true))
      XCTAssertEqual(
        machine.debugAccess(at: 0x8004, byteCount: 8, write: true, origin: .user),
        .watchpoint(index: 0, address: 0x8004, write: true))
      XCTAssertNotNil(machine.debugAccess(at: 0x800b, byteCount: 1, write: true, origin: .user))
      // Beside it, loads, and the kernel's own stores.
      XCTAssertNil(machine.debugAccess(at: 0x800c, byteCount: 4, write: true, origin: .user))
      XCTAssertNil(machine.debugAccess(at: 0x8000, byteCount: 8, write: true, origin: .user))
      XCTAssertNil(machine.debugAccess(at: 0x8008, byteCount: 4, write: false, origin: .user))
      XCTAssertNil(machine.debugAccess(at: 0x8008, byteCount: 4, write: true, origin: .kernel))
      XCTAssertNil(machine.debugAccess(at: 0x8008, byteCount: 0, write: true, origin: .user))

      XCTAssertTrue(
        machine.setWatchpoint(
          1, HostedWatchpoint(address: 0x9000, byteCount: 8, kind: .read, scope: .kernel)))
      XCTAssertNotNil(machine.debugAccess(at: 0x9007, byteCount: 1, write: false, origin: .kernel))
      XCTAssertNil(machine.debugAccess(at: 0x9000, byteCount: 8, write: true, origin: .kernel))
      XCTAssertTrue(
        machine.setWatchpoint(
          1, HostedWatchpoint(address: 0x9000, byteCount: 8, kind: .access, scope: .kernel)))
      XCTAssertNotNil(machine.debugAccess(at: 0x9000, byteCount: 8, write: true, origin: .kernel))
      XCTAssertNotNil(machine.debugAccess(at: 0x9000, byteCount: 8, write: false, origin: .kernel))
      // At the top of the address space nothing wraps.
      XCTAssertNil(
        machine.debugAccess(at: UInt64.max - 3, byteCount: 8, write: true, origin: .kernel))

      // What the hardware cannot watch.
      XCTAssertFalse(
        machine.setWatchpoint(
          2, HostedWatchpoint(address: 0x9000, byteCount: 3, kind: .write, scope: .user)))
      XCTAssertFalse(
        machine.setWatchpoint(
          2, HostedWatchpoint(address: 0x9002, byteCount: 4, kind: .write, scope: .user)))
      XCTAssertFalse(
        machine.setWatchpoint(
          HostedMachine.watchpointRegisterCount,
          HostedWatchpoint(address: 0x9000, byteCount: 4, kind: .write, scope: .user)))
      XCTAssertNil(machine.debugRegisters?.watchpoint(2))
      XCTAssertTrue(machine.setWatchpoint(0, nil))
      XCTAssertNil(machine.debugAccess(at: 0x8008, byteCount: 4, write: true, origin: .user))
    }
  }

  func testSingleStepStopsAfterOneInstruction() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    XCTAssertFalse(machine.setSingleStep(.user))
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.setSingleStep(.user))
      XCTAssertNil(machine.debugFetch(at: 0x1000, origin: .user))
      // The kernel's instructions in between do not count.
      XCTAssertNil(machine.debugFetch(at: 0xffff_0000, origin: .kernel))
      XCTAssertNil(machine.debugFetch(at: 0xffff_0004, origin: .kernel))
      XCTAssertEqual(machine.debugFetch(at: 0x1004, origin: .user), .step(address: 0x1004))
      // Still pending until the debugger arms it again or turns it off.
      XCTAssertEqual(machine.debugFetch(at: 0x1004, origin: .user), .step(address: 0x1004))
      machine.setSingleStep(.user)
      XCTAssertNil(machine.debugFetch(at: 0x1004, origin: .user))
      XCTAssertEqual(machine.debugFetch(at: 0x1008, origin: .user), .step(address: 0x1008))
      machine.setSingleStep([])
      XCTAssertNil(machine.debugFetch(at: 0x1008, origin: .user))
      XCTAssertNil(machine.debugFetch(at: 0x100c, origin: .user))

      // An instruction with a breakpoint on it has not run, so stepping
      // does not move past it.
      machine.setBreakpoint(0, HostedBreakpoint(address: 0x2000, scope: .user))
      machine.setSingleStep(.user)
      XCTAssertEqual(
        machine.debugFetch(at: 0x2000, origin: .user), .breakpoint(index: 0, address: 0x2000))
      XCTAssertEqual(
        machine.debugFetch(at: 0x2000, origin: .user), .breakpoint(index: 0, address: 0x2000))
      machine.setBreakpoint(0, nil)
      XCTAssertNil(machine.debugFetch(at: 0x2000, origin: .user))
      XCTAssertEqual(machine.debugFetch(at: 0x2004, origin: .user), .step(address: 0x2004))
    }
  }

  func testRegistersBelongToTheCPUAndFollowTheThread() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    var building = HostedDebugRegisters()
    XCTAssertTrue(building.setBreakpoint(0, HostedBreakpoint(address: 0x1000, scope: .user)))
    XCTAssertTrue(
      building.setWatchpoint(
        0, HostedWatchpoint(address: 0x8000, byteCount: 8, kind: .write, scope: .user)))
    building.setSingleStep(.user)
    let debugged = building
    let other = HostedDebugRegisters()
    machine.run(cpu: 0) {
      machine.setBreakpoint(3, HostedBreakpoint(address: 0x5000, scope: .kernel))
      let second = machine.start(cpu: 1) {
        // Nothing of the first CPU's is here.
        XCTAssertNil(machine.debugFetch(at: 0x5000, origin: .kernel))
        XCTAssertEqual(machine.debugRegisters, other)
        // A debugged thread arrives with its registers.
        XCTAssertTrue(machine.installDebugRegisters(debugged))
        XCTAssertNotNil(machine.debugFetch(at: 0x1000, origin: .user))
        XCTAssertNotNil(machine.debugAccess(at: 0x8000, byteCount: 1, write: true, origin: .user))
        XCTAssertNil(machine.debugFetch(at: 0x3000, origin: .user))
        // Switched out mid-step and back in, the step is still owed.
        let saved = machine.debugRegisters!
        machine.installDebugRegisters(other)
        XCTAssertNil(machine.debugFetch(at: 0x1000, origin: .user))
        XCTAssertNil(machine.debugFetch(at: 0x7000, origin: .user))
        machine.installDebugRegisters(saved)
        XCTAssertEqual(machine.debugFetch(at: 0x3004, origin: .user), .step(address: 0x3004))
      }
      second?.join()
      XCTAssertNotNil(machine.debugFetch(at: 0x5000, origin: .kernel))
      XCTAssertNil(machine.debugFetch(at: 0x1000, origin: .user))
    }
    // A CPU that went offline comes back with nothing set.
    machine.run(cpu: 0) {
      XCTAssertNil(machine.debugFetch(at: 0x5000, origin: .kernel))
      XCTAssertEqual(machine.debugRegisters, other)
    }
  }

  func testUserEventsAreDebugFaultsAndKernelEventsEnterTheDebugger() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let delivered = KernelAtomicUInt32(0)
    let entered = KernelAtomicUInt32(0)
    machine.setExceptionHandler { _, cause, disposition in
      if cause == .breakpoint, disposition == .userFault(.debug) {
        _ = delivered.wrappingAddRelease(1)
      }
    }
    var user = HostedTrapFrame(origin: .user)
    XCTAssertNil(machine.takeDebugEvent(.step(address: 0), frame: &user))
    machine.run(cpu: 0) {
      machine.restoreInterrupts(0)
      machine.setBreakpoint(0, HostedBreakpoint(address: 0x1000, scope: [.user, .kernel]))
      let event = machine.debugFetch(at: 0x1000, origin: .user)!
      XCTAssertEqual(machine.takeDebugEvent(event, frame: &user), .userFault)
      XCTAssertEqual(delivered.loadAcquire(), 1)

      // A release image has no kernel debugger: a kernel breakpoint is a
      // kernel fault like any other.
      var kernel = HostedTrapFrame(origin: .kernel)
      kernel.programCounter = 0x1000
      XCTAssertEqual(machine.takeDebugEvent(event, frame: &kernel), .kernelPanic)

      machine.setDebugHandler { frame, event in
        _ = entered.wrappingAddRelease(1)
        // The debugger runs with interrupts masked and may move the CPU.
        if machine.maskInterrupts() == 0 { _ = entered.wrappingAddRelease(100) }
        if case .breakpoint(_, let address) = event { frame.programCounter = address + 4 }
      }
      XCTAssertEqual(machine.takeDebugEvent(event, frame: &kernel), .debugger)
      XCTAssertEqual(entered.loadAcquire(), 1)
      XCTAssertEqual(kernel.programCounter, 0x1004)
      XCTAssertFalse(kernel.interruptsMasked)
      // Interrupts are as they were once the debugger returns.
      XCTAssertEqual(machine.maskInterrupts(), 0)
      // User events never reach the kernel debugger.
      XCTAssertEqual(machine.takeDebugEvent(event, frame: &user), .userFault)
      XCTAssertEqual(entered.loadAcquire(), 1)
      XCTAssertEqual(delivered.loadAcquire(), 2)
      machine.setDebugHandler(nil)
      XCTAssertEqual(machine.takeDebugEvent(event, frame: &kernel), .kernelPanic)
    }
  }
}
