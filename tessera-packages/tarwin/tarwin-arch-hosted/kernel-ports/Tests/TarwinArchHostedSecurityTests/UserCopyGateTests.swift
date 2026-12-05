import TarwinArchHostedMachine
import TarwinSecurity
import XCTest

@testable import TarwinArchHostedSecurity

/// The hosted port of tarwin-security's copy gate: the production gate opens
/// exactly the user-access window inside a masked bounded copy and restores
/// the CPU's prior control and interrupt state on success and failure.
final class UserCopyGateTests: XCTestCase {
  private func machine() throws -> HostedMachine {
    try XCTUnwrap(HostedMachine(cpuCount: 1))
  }

  private func userPage(
    _ machine: HostedMachine, _ space: HostedAddressSpace
  ) -> (memory: UnsafeMutableRawPointer, address: UInt64) {
    let memory = UnsafeMutableRawPointer.allocate(
      byteCount: space.pageBytes, alignment: space.pageBytes)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: space.pageBytes)
    let address = UInt64(0x3000_0000)
    XCTAssertTrue(space.map(UInt(address), host: memory, pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(machine.activate(space))
    return (memory, address)
  }

  func testACopyOpensOnlyUserAccessInsideTheMaskAndRestoresEverything() throws {
    let machine = try machine()
    let space = HostedAddressSpace(machine: machine)
    let gate = HostedUserCopyGate(machine: machine)
    machine.run(cpu: 0) {
      let user = userPage(machine, space)
      defer { user.memory.deallocate() }
      let kernel = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 16)
      defer { kernel.deallocate() }
      let kernelBase = UInt64(UInt(bitPattern: kernel))
      let controls: HostedExecutionControls = [
        .neverExecuteUser, .neverAccessUser, .branchTargets, .pointerSigning,
      ]
      XCTAssertTrue(machine.setExecutionControls(controls))
      machine.restoreInterrupts(0)

      var entered = false
      let outcome = gate.copy(
        userRange: user.address..<(user.address + UInt64(space.pageBytes)),
        userAddress: user.address,
        kernelRange: kernelBase..<(kernelBase + 16), kernelAddress: kernelBase,
        byteCount: 8,
        copyBytes: {
          entered = true
          XCTAssertTrue(machine.interruptsMasked)
          XCTAssertEqual(
            machine.executionControls, controls.subtracting(.neverAccessUser))
          return HostedUserCopy(machine: machine).storeUserWord(0x1122_3344_5566_7788, to: user.address)
        })
      XCTAssertEqual(outcome, .copied)
      XCTAssertTrue(entered)
      XCTAssertFalse(machine.interruptsMasked)
      XCTAssertEqual(machine.executionControls, controls)
      XCTAssertEqual(HostedUserCopy(machine: machine).loadUserWord(from: user.address), 0x1122_3344_5566_7788)
    }
  }

  func testAFailedCopyStillClosesTheWindowAndRestoresInterrupts() throws {
    let machine = try machine()
    let space = HostedAddressSpace(machine: machine)
    let gate = HostedUserCopyGate(machine: machine)
    machine.run(cpu: 0) {
      let user = userPage(machine, space)
      defer { user.memory.deallocate() }
      let kernel = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 16)
      defer { kernel.deallocate() }
      let kernelBase = UInt64(UInt(bitPattern: kernel))
      let controls: HostedExecutionControls = [.neverExecuteUser, .neverAccessUser]
      XCTAssertTrue(machine.setExecutionControls(controls))
      machine.restoreInterrupts(0)
      var entered = false
      let outcome = gate.copy(
        userRange: user.address..<(user.address + UInt64(space.pageBytes)),
        userAddress: user.address,
        kernelRange: kernelBase..<(kernelBase + 16), kernelAddress: kernelBase,
        byteCount: 8,
        copyBytes: {
          entered = true
          XCTAssertFalse(machine.executionControls.contains(.neverAccessUser))
          return false
        })
      XCTAssertEqual(outcome, .copyFailed)
      XCTAssertTrue(entered)
      XCTAssertEqual(machine.executionControls, controls)
      XCTAssertFalse(machine.interruptsMasked)
    }
  }

  func testNestedCopyIsBusyAndInvalidRangesNeverOpenTheWindow() throws {
    let machine = try machine()
    let space = HostedAddressSpace(machine: machine)
    let gate = HostedUserCopyGate(machine: machine)
    machine.run(cpu: 0) {
      let user = userPage(machine, space)
      defer { user.memory.deallocate() }
      let kernel = UnsafeMutableRawPointer.allocate(byteCount: 16, alignment: 16)
      defer { kernel.deallocate() }
      let kernelBase = UInt64(UInt(bitPattern: kernel))
      let userRange = user.address..<(user.address + UInt64(space.pageBytes))
      let kernelRange = kernelBase..<(kernelBase + 16)
      XCTAssertTrue(machine.setExecutionControls([.neverAccessUser]))
      machine.restoreInterrupts(0)

      var nestedOutcome: UserCopyOutcome?
      let outer = gate.copy(
        userRange: userRange, userAddress: user.address,
        kernelRange: kernelRange, kernelAddress: kernelBase,
        byteCount: 8,
        copyBytes: {
          nestedOutcome = gate.copy(
            userRange: userRange, userAddress: user.address,
            kernelRange: kernelRange, kernelAddress: kernelBase,
            byteCount: 8,
            copyBytes: { true })
          return true
        })
      XCTAssertEqual(nestedOutcome, .busy)
      XCTAssertEqual(outer, .copied)
      XCTAssertEqual(machine.executionControls, [.neverAccessUser])

      var invalidEntered = false
      let invalid = gate.copy(
        userRange: userRange, userAddress: user.address,
        kernelRange: userRange, kernelAddress: user.address,
        byteCount: 8,
        copyBytes: {
          invalidEntered = true
          return true
        })
      XCTAssertEqual(invalid, .invalidRange)
      XCTAssertFalse(invalidEntered)
      XCTAssertEqual(machine.executionControls, [.neverAccessUser])
      XCTAssertFalse(machine.interruptsMasked)
    }
  }

  func testOffCPURefusesBeforeOpeningAWindow() throws {
    let machine = try machine()
    let gate = HostedUserCopyGate(machine: machine)
    let outcome = gate.copy(
      userRange: 0x1000..<0x2000, userAddress: 0x1000,
      kernelRange: 0x8000..<0x9000, kernelAddress: 0x8000,
      byteCount: 8,
      copyBytes: { true })
    XCTAssertEqual(outcome, .openFailed)
    XCTAssertFalse(machine.interruptsMasked)

    var zeroEntered = false
    let zero = gate.copy(
      userRange: 0x1000..<0x2000, userAddress: 0x1000,
      kernelRange: 0x8000..<0x9000, kernelAddress: 0x8000,
      byteCount: 0,
      copyBytes: {
        zeroEntered = true
        return true
      })
    XCTAssertEqual(zero, .copied)
    XCTAssertFalse(zeroEntered)
    let invalidZero = gate.copy(
      userRange: 0x1000..<0x2000, userAddress: 0x1000,
      kernelRange: 0x1000..<0x2000, kernelAddress: 0x1000,
      byteCount: 0,
      copyBytes: { true })
    XCTAssertEqual(invalidZero, .invalidRange)
  }
}
