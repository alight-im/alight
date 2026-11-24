import KCore
import XCTest

@testable import TarwinArchHostedMachine

final class NestedVirtualizationTests: XCTestCase {
  private let codeAddress: UInt64 = 0x10_0000
  private let registerPage: UInt64 = 0x80_0000
  private let innerCode: UInt64 = 0x200_0000
  private let size = UInt64(HostedGuestInstruction.byteCount)
  private let base = HostedGuestCPU.nestedRegisterBase

  private struct Guest {
    let machine: HostedMachine
    let unit: HostedVirtualizationUnit
    let space: HostedGuestSpace
    let cpu: HostedGuestCPU
    /// Page 0 is the outer guest's code, 1 its register page, 2 the
    /// inner guest's code.
    let memory: GuestPages
  }

  private func makeGuest(
    _ program: [HostedGuestInstruction], inner: [HostedGuestInstruction] = [], nested: Bool = true
  ) throws -> Guest {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine, nested: nested))
    let memory = GuestPages(3)
    HostedGuestInstruction.assemble(program, into: memory.page(0))
    HostedGuestInstruction.assemble(inner, into: memory.page(2))
    let space = unit.makeSpace()
    XCTAssertTrue(space.map(codeAddress, host: memory.page(0), pageCount: 1, access: [.read, .execute]))
    XCTAssertTrue(space.map(registerPage, host: memory.page(1), pageCount: 1, access: [.read, .write]))
    XCTAssertTrue(space.map(innerCode, host: memory.page(2), pageCount: 1, access: [.read, .write]))
    let cpu = HostedGuestCPU()
    XCTAssertTrue(cpu.setProgramCounter(codeAddress))
    return Guest(machine: machine, unit: unit, space: space, cpu: cpu, memory: memory)
  }

  func testAGuestHypervisorsRegistersLiveInItsPageWithoutLeavingTheGuest() throws {
    let guest = try makeGuest([
      .move(register: 1, value: 0xAAAA),
      .writeSystemRegister(id: base + 3, register: 1),
      .readSystemRegister(id: base + 3, register: 2),
      .readSystemRegister(id: base + 5, register: 3),
      .hypercall(1),
      // Not one of the hypervisor's registers: still the host's.
      .writeSystemRegister(id: 77, register: 1),
    ])
    guest.memory.page(1).storeBytes(of: UInt64(0xBBBB), toByteOffset: 40, as: UInt64.self)
    XCTAssertTrue(guest.unit.hasNestedVirtualization)
    XCTAssertFalse(guest.cpu.hasNestedVirtualization)
    XCTAssertTrue(guest.unit.setNestedVirtualization(guest.cpu, registerPage: registerPage))
    XCTAssertTrue(guest.cpu.hasNestedVirtualization)
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .hypercall(1))
      XCTAssertEqual(guest.memory.word(1, at: 24), 0xAAAA)
      XCTAssertEqual(guest.cpu.register(2), 0xAAAA)
      XCTAssertEqual(guest.cpu.register(3), 0xBBBB, "what the kernel left in the page")
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .systemRegister(id: 77, isWrite: true, register: 1))
    }
  }

  func testWithoutNestedVirtualizationTheRegistersTrapAndEnteringAGuestIsNoInstruction() throws {
    let program: [HostedGuestInstruction] = [
      .writeSystemRegister(id: base + 3, register: 1),
      .enterGuest,
    ]
    let guest = try makeGuest(program)
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .systemRegister(id: self.base + 3, isWrite: true, register: 1))
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .exception(.undefinedInstruction))
      // Turned on, the same instruction asks the kernel for the inner
      // guest; turned off again, it is undefined again.
      XCTAssertTrue(guest.unit.setNestedVirtualization(guest.cpu, registerPage: self.registerPage))
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .nestedEntry)
      XCTAssertTrue(guest.unit.setNestedVirtualization(guest.cpu, registerPage: nil))
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .exception(.undefinedInstruction))
    }
    let plain = try makeGuest(program, nested: false)
    XCTAssertFalse(plain.unit.hasNestedVirtualization)
    XCTAssertFalse(plain.unit.setNestedVirtualization(plain.cpu, registerPage: registerPage))
    XCTAssertTrue(plain.unit.setNestedVirtualization(plain.cpu, registerPage: nil))
    XCTAssertFalse(plain.cpu.hasNestedVirtualization)
  }

  func testTheRegisterPageIsAGuestPageReachedThroughStageTwo() throws {
    let page = UInt64(hostPageBytes())
    let guest = try makeGuest([
      .move(register: 1, value: 9),
      .writeSystemRegister(id: base + 2, register: 1),
      .readSystemRegister(id: base + UInt32(page / 8), register: 2),
    ])
    XCTAssertFalse(guest.unit.setNestedVirtualization(guest.cpu, registerPage: registerPage + 8))
    XCTAssertFalse(
      guest.unit.setNestedVirtualization(
        guest.cpu, registerPage: UInt64(1) << UInt64(guest.unit.guestAddressBits)))
    let unmapped = registerPage + 4 * page
    XCTAssertTrue(guest.unit.setNestedVirtualization(guest.cpu, registerPage: unmapped))
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .stageTwoFault(
          HostedStageTwoFault(
            address: unmapped + 16, access: .write, isPermission: false, width: 8, register: 1,
            value: 9)), "the kernel maps the page as it would any guest memory")
      XCTAssertTrue(
        guest.space.map(unmapped, host: guest.memory.page(1), pageCount: 1, access: [.read, .write]))
      XCTAssertEqual(
        guest.unit.enter(guest.cpu, space: guest.space, identifier: 1),
        .systemRegister(id: self.base + UInt32(page / 8), isWrite: false, register: 2),
        "a register past the page is not kept there")
      XCTAssertEqual(guest.memory.word(1, at: 16), 9)
    }
    // A confidential guest's CPU is not given virtualization.
    let confidential = try XCTUnwrap(guest.unit.makeConfidentialGuest())
    let sealed = try XCTUnwrap(confidential.makeCPU(entry: codeAddress))
    XCTAssertFalse(guest.unit.setNestedVirtualization(sealed, registerPage: registerPage))
  }

  /// The whole of section 23.6 item 1 as the kernel would do it: the
  /// outer guest sets up its guest in its registers and enters it; the
  /// kernel runs the inner guest on its own state, and gives its
  /// hypercall to the outer guest as an exit reason in a register.
  func testTheKernelRunsAnInnerGuestForAGuestHypervisor() throws {
    let entryRegister = base + 0
    let reasonRegister = base + 1
    let argumentRegister = base + 2
    let guest = try makeGuest(
      [
        .move(register: 1, value: innerCode),
        .writeSystemRegister(id: entryRegister, register: 1),
        .enterGuest,
        .readSystemRegister(id: reasonRegister, register: 4),
        .readSystemRegister(id: argumentRegister, register: 5),
        .hypercall(2),
      ],
      inner: [
        .move(register: 0, value: 1234),
        .hypercall(40),
      ])
    XCTAssertTrue(guest.unit.setNestedVirtualization(guest.cpu, registerPage: registerPage))
    // The inner guest's memory is the outer guest's page, executable for
    // the inner guest only.
    let innerSpace = guest.unit.makeSpace()
    XCTAssertTrue(
      innerSpace.map(innerCode, host: guest.memory.page(2), pageCount: 1, access: [.read, .execute]))
    let inner = HostedGuestCPU()
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .nestedEntry)
      XCTAssertEqual(guest.cpu.programCounter, self.codeAddress + 2 * self.size)
      XCTAssertTrue(inner.setProgramCounter(guest.memory.word(1, at: 0)))
      XCTAssertEqual(guest.unit.enter(inner, space: innerSpace, identifier: 2), .hypercall(40))
      // Reflected: the outer guest's registers say why its guest stopped.
      guest.memory.page(1).storeBytes(of: UInt64(40), toByteOffset: 8, as: UInt64.self)
      guest.memory.page(1).storeBytes(of: inner.register(0)!, toByteOffset: 16, as: UInt64.self)
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(guest.unit.enter(guest.cpu, space: guest.space, identifier: 1), .hypercall(2))
      XCTAssertEqual(guest.cpu.register(4), 40)
      XCTAssertEqual(guest.cpu.register(5), 1234)
    }
  }
}
