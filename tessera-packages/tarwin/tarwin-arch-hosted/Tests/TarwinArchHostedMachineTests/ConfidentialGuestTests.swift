import Foundation
import KCore
import XCTest

@testable import TarwinArchHostedMachine

final class ConfidentialGuestTests: XCTestCase {
  private let codeAddress: UInt64 = 0x10_0000
  private let dataAddress: UInt64 = 0x80_0000
  private let size = UInt64(HostedGuestInstruction.byteCount)

  /// A confidential guest with its program in one private page, private
  /// data pages after it and one shared page. `frames` are what the
  /// kernel gave: page 0 for the code, 1... for data; `shared` is the
  /// kernel's own page, mapped at `sharedAddress`.
  private struct Guest {
    let machine: HostedMachine
    let unit: HostedVirtualizationUnit
    let guest: HostedConfidentialGuest
    let space: HostedGuestSpace
    let cpu: HostedGuestCPU
    let frames: GuestPages
    let shared: GuestPages
    var sharedAddress: UInt64 { guest.privateLimit + 16 * UInt64(unit.pageBytes) }
    /// A shared address nothing is mapped at.
    var deviceAddress: UInt64 { guest.privateLimit + 64 * UInt64(unit.pageBytes) }
    func enter(budget: UInt64 = .max) -> HostedGuestExit? {
      unit.enter(cpu, space: space, identifier: 3, instructionBudget: budget)
    }
  }

  private func build(
    _ unit: HostedVirtualizationUnit, _ program: [HostedGuestInstruction], frames: GuestPages,
    dataPages: Int, entry: UInt64? = nil
  ) throws -> (HostedConfidentialGuest, HostedGuestCPU) {
    let guest = try XCTUnwrap(unit.makeConfidentialGuest())
    let image = GuestPages(1)
    HostedGuestInstruction.assemble(program, into: image.page(0))
    XCTAssertTrue(guest.populate(codeAddress, frame: frames.page(0), from: image.page(0)))
    for index in 0..<dataPages {
      XCTAssertTrue(
        guest.populate(
          dataAddress + UInt64(index * unit.pageBytes), frame: frames.page(1 + index)))
    }
    let cpu = try XCTUnwrap(guest.makeCPU(entry: entry ?? codeAddress))
    return (guest, cpu)
  }

  private func makeGuest(
    _ program: (_ shared: UInt64, _ device: UInt64) -> [HostedGuestInstruction],
    dataPages: Int = 2, cpus: Int = 1, portIO: Bool = false
  ) throws -> Guest {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: 0))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine, portIO: portIO))
    let limit = UInt64(1) << UInt64(unit.guestAddressBits - 1)
    let page = UInt64(unit.pageBytes)
    let frames = GuestPages(1 + dataPages)
    let (guest, cpu) = try build(
      unit, program(limit + 16 * page, limit + 64 * page), frames: frames, dataPages: dataPages)
    XCTAssertEqual(guest.privateLimit, limit)
    XCTAssertTrue(guest.activate())
    let shared = GuestPages(1)
    let space = unit.makeSpace()
    XCTAssertTrue(
      space.map(limit + 16 * page, host: shared.page(0), pageCount: 1, access: [.read, .write]))
    return Guest(
      machine: machine, unit: unit, guest: guest, space: space, cpu: cpu, frames: frames,
      shared: shared)
  }

  private func isZero(_ pages: GuestPages) -> Bool {
    let bytes = UnsafeRawBufferPointer(start: pages.base, count: pages.count * pages.pageBytes)
    return !bytes.contains { $0 != 0 }
  }

  func testGuestMemoryAndRegistersStayOutOfTheKernelsReach() throws {
    let secret: UInt64 = 0x5EC2_E7C0_DE00_0001
    let guest = try makeGuest { _, _ in
      [
        .move(register: 9, value: secret),
        .store(register: 9, base: 0, offset: self.dataAddress + 8, width: 8),
        .move(register: 2, value: 40),
        .hypercall(5),
        // What the host answered in register 1, doubled, back in register 0.
        .add(register: 1, value: 2),
        .store(register: 1, base: 0, offset: self.dataAddress + 16, width: 8),
        .load(register: 0, base: 0, offset: self.dataAddress + 16, width: 8),
        .hypercall(6),
        .shutdown,
      ]
    }
    XCTAssertTrue(isZero(guest.frames), "the image left the kernel's frame when it was given")
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(guest.enter(), .hypercall(5))
      XCTAssertTrue(isZero(guest.frames), "the guest's stores are not in the kernel's frames")
      XCTAssertEqual(guest.cpu.register(2), 40, "a hypercall discloses its argument registers")
      XCTAssertNil(guest.cpu.register(9), "and no other")
      XCTAssertFalse(guest.cpu.setRegister(9, 0))
      XCTAssertNil(guest.cpu.programCounter)
      XCTAssertFalse(guest.cpu.setProgramCounter(codeAddress))
      XCTAssertNil(guest.cpu.interruptsMasked)
      XCTAssertNil(guest.cpu.instructionCount)
      XCTAssertFalse(guest.cpu.skipInstruction(), "a hypercall leaves nothing to skip")
      XCTAssertTrue(guest.cpu.setRegister(1, 100))
      XCTAssertEqual(guest.enter(), .hypercall(6))
      XCTAssertEqual(guest.cpu.register(0), 102, "the guest ran on with the host's answer")
      XCTAssertEqual(guest.enter(), .shutdown)
      XCTAssertNil(guest.cpu.register(0), "what an exit disclosed is withdrawn by the next entry")
    }
    // Taking the page back returns the frame, not the guest's data.
    let returned = try XCTUnwrap(guest.guest.reclaim(dataAddress))
    XCTAssertEqual(returned, guest.frames.page(1))
    XCTAssertTrue(isZero(guest.frames))
    XCTAssertNil(guest.guest.reclaim(dataAddress))
  }

  func testAPrivateFaultTellsThePageOnlyAndIsRepairedWithZeros() throws {
    let page = UInt64(hostPageBytes())
    let missing = dataAddress + 8 * page
    let guest = try makeGuest { _, _ in
      [
        .move(register: 4, value: 77),
        .store(register: 4, base: 0, offset: missing + 24, width: 4),
        .load(register: 0, base: 0, offset: missing + 24, width: 8),
        .hypercall(1),
        .load(register: 0, base: 0, offset: missing + 24, width: 8),
        .hypercall(2),
      ]
    }
    let extra = GuestPages(2)
    extra.page(0).storeBytes(of: UInt64.max, as: UInt64.self)
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(
        guest.enter(),
        .stageTwoFault(
          HostedStageTwoFault(
            address: missing, access: .write, isPermission: false, width: 0, register: 0, value: 0)),
        "neither the offset, the register nor the value stored")
      XCTAssertFalse(guest.cpu.skipInstruction(), "the host cannot make the store vanish")
      XCTAssertFalse(guest.cpu.setRegister(4, 0))
      XCTAssertNil(guest.cpu.register(4))
      XCTAssertFalse(
        guest.guest.populate(missing, frame: extra.page(0), from: extra.page(1)),
        "no contents of the host's choosing once the guest runs")
      XCTAssertEqual(extra.word(0), .max, "a refused frame is left alone")
      XCTAssertTrue(guest.guest.populate(missing, frame: extra.page(0)))
      XCTAssertEqual(extra.word(0), 0)
      XCTAssertFalse(guest.guest.populate(missing, frame: extra.page(1)), "one page an address")
      XCTAssertEqual(guest.enter(), .hypercall(1))
      XCTAssertEqual(guest.cpu.register(0), 77)
      // Taken away, the page is gone for good: its data cannot be
      // replaced by zeros behind the guest's back.
      XCTAssertEqual(guest.guest.reclaim(missing), extra.page(0))
      XCTAssertFalse(guest.guest.populate(missing, frame: extra.page(0)))
      XCTAssertEqual(
        guest.enter(),
        .stageTwoFault(
          HostedStageTwoFault(
            address: missing, access: .read, isPermission: false, width: 0, register: 0, value: 0)))
      XCTAssertEqual(guest.enter(), guest.enter(), "and the guest stays at the load")
    }
  }

  func testSharedMemoryIsTheHostsToSeeAndEmulate() throws {
    let guest = try makeGuest { shared, device in
      [
        .move(register: 7, value: 0xABCD),
        .store(register: 7, base: 0, offset: shared + 8, width: 8),
        .load(register: 5, base: 0, offset: device + 4, width: 2),
        .store(register: 5, base: 0, offset: device + 32, width: 4),
        .load(register: 0, base: 0, offset: shared + 16, width: 8),
        .hypercall(9),
      ]
    }
    guest.shared.page(0).storeBytes(of: UInt64(31), toByteOffset: 16, as: UInt64.self)
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(
        guest.enter(),
        .stageTwoFault(
          HostedStageTwoFault(
            address: guest.deviceAddress + 4, access: .read, isPermission: false, width: 2,
            register: 5, value: 0)))
      XCTAssertEqual(guest.shared.word(0, at: 8), 0xABCD, "a store to shared memory is the host's")
      XCTAssertNil(guest.cpu.register(5), "a load discloses nothing of the register it fills")
      XCTAssertFalse(guest.cpu.setRegister(7, 1), "only the register the load fills")
      XCTAssertTrue(guest.cpu.setRegister(5, 0x1234))
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertFalse(guest.cpu.skipInstruction(), "one instruction, once")
      XCTAssertFalse(guest.cpu.setRegister(5, 0), "and the register is the guest's again")
      XCTAssertEqual(
        guest.enter(),
        .stageTwoFault(
          HostedStageTwoFault(
            address: guest.deviceAddress + 32, access: .write, isPermission: false, width: 4,
            register: 5, value: 0x1234)),
        "the guest stored what the host supplied, and a shared store shows its value")
      XCTAssertFalse(guest.cpu.setRegister(5, 0))
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(guest.enter(), .hypercall(9))
      XCTAssertEqual(guest.cpu.register(0), 31)
    }
  }

  func testSystemRegisterTrapsDiscloseOneRegisterEachWay() throws {
    let guest = try makeGuest { _, _ in
      [
        .move(register: 3, value: 55),
        .move(register: 4, value: 66),
        .writeSystemRegister(id: 12, register: 3),
        .readSystemRegister(id: 13, register: 4),
        .add(register: 0, value: 0),
        .store(register: 4, base: 0, offset: self.dataAddress, width: 8),
        .load(register: 0, base: 0, offset: self.dataAddress, width: 8),
        .hypercall(1),
      ]
    }
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(guest.enter(), .systemRegister(id: 12, isWrite: true, register: 3))
      XCTAssertEqual(guest.cpu.register(3), 55)
      XCTAssertNil(guest.cpu.register(4))
      XCTAssertFalse(guest.cpu.setRegister(3, 0), "a write takes nothing back")
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(guest.enter(), .systemRegister(id: 13, isWrite: false, register: 4))
      XCTAssertNil(guest.cpu.register(4), "a read does not show what it replaces")
      XCTAssertTrue(guest.cpu.setRegister(4, 99))
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(guest.enter(), .hypercall(1))
      XCTAssertEqual(guest.cpu.register(0), 99)
    }
  }

  func testPortIOTrapsDiscloseOneRegisterEachWay() throws {
    let guest = try makeGuest(
      { _, _ in
        [
          .move(register: 3, value: 55),
          .move(register: 4, value: 66),
          .writePort(port: 0x3F8, register: 3, width: 2),
          .readPort(port: 0x3F9, register: 4, width: 4),
          .add(register: 0, value: 0),
          .store(register: 4, base: 0, offset: self.dataAddress, width: 8),
          .load(register: 0, base: 0, offset: self.dataAddress, width: 8),
          .hypercall(1),
        ]
      }, portIO: true)
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(
        guest.enter(),
        .portIO(HostedPortIOAccess(port: 0x3F8, isWrite: true, width: 2, register: 3, value: 55)))
      XCTAssertEqual(guest.cpu.register(3), 55)
      XCTAssertNil(guest.cpu.register(4))
      XCTAssertFalse(guest.cpu.setRegister(3, 0), "a write takes nothing back")
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(
        guest.enter(),
        .portIO(HostedPortIOAccess(port: 0x3F9, isWrite: false, width: 4, register: 4, value: 0)))
      XCTAssertNil(guest.cpu.register(4), "a read does not show what it replaces")
      XCTAssertTrue(guest.cpu.setRegister(4, 99))
      XCTAssertTrue(guest.cpu.skipInstruction())
      XCTAssertEqual(guest.enter(), .hypercall(1))
      XCTAssertEqual(guest.cpu.register(0), 99)
    }
  }

  /// A guest that puts four words of challenge in private memory, asks
  /// for a report and copies it to the shared page.
  private func attesting(_ challenge: [UInt64], shared: UInt64) -> [HostedGuestInstruction] {
    let challengeAt = dataAddress + 64
    // The report straddles the two data pages.
    let reportAt = dataAddress + UInt64(hostPageBytes()) - 48
    var program: [HostedGuestInstruction] = []
    for (index, word) in challenge.enumerated() {
      program += [
        .move(register: 3, value: word),
        .store(register: 3, base: 0, offset: challengeAt + UInt64(index * 8), width: 8),
      ]
    }
    program += [
      .move(register: 1, value: challengeAt), .move(register: 2, value: reportAt),
      .attest(challenge: 1, report: 2),
    ]
    for offset in stride(from: 0, to: HostedAttestationReport.byteCount, by: 8) {
      program += [
        .load(register: 3, base: 2, offset: UInt64(offset), width: 8),
        .store(register: 3, base: 0, offset: shared + UInt64(offset), width: 8),
      ]
    }
    return program + [.hypercall(1)]
  }

  func testTheGuestGetsAReportOfItsMeasurementAndChallengeThatOnlyThePlatformMakes() throws {
    let challenge: [UInt64] = [1, 0xFFFF_0000_FFFF_0000, 3, 0x0123_4567_89AB_CDEF]
    let guest = try makeGuest { shared, _ in self.attesting(challenge, shared: shared) }
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(guest.enter(), .hypercall(1))
    }
    let count = HostedAttestationReport.byteCount
    let bytes = UnsafeMutableRawBufferPointer(start: guest.shared.page(0), count: count)
    let report = try XCTUnwrap(guest.unit.verifyAttestationReport(UnsafeRawBufferPointer(bytes)))
    XCTAssertEqual(report.measurement, guest.guest.measurement)
    XCTAssertEqual(
      report.challenge, challenge.flatMap { word in (0..<8).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) } })
    // A report is the hardware's word: not this one changed anywhere,
    // and not one from other hardware.
    for index in [0, 9, 41, count - 1] {
      bytes[index] ^= 1
      XCTAssertNil(guest.unit.verifyAttestationReport(UnsafeRawBufferPointer(bytes)), "byte \(index)")
      bytes[index] ^= 1
    }
    XCTAssertNotNil(guest.unit.verifyAttestationReport(UnsafeRawBufferPointer(bytes)))
    XCTAssertNil(
      guest.unit.verifyAttestationReport(UnsafeRawBufferPointer(rebasing: bytes[..<(count - 1)])))
    let other = try XCTUnwrap(HostedVirtualizationUnit(machine: guest.machine))
    XCTAssertNil(other.verifyAttestationReport(UnsafeRawBufferPointer(bytes)))
  }

  func testAttestationIsOfPrivateMemoryAndOfConfidentialGuestsOnly() throws {
    let guest = try makeGuest { shared, _ in
      [
        .move(register: 1, value: self.dataAddress), .move(register: 2, value: shared),
        .attest(challenge: 1, report: 2),
      ]
    }
    let missing = dataAddress + 32 * UInt64(hostPageBytes())
    let second = try makeGuest { _, _ in
      [
        .move(register: 1, value: self.dataAddress), .move(register: 2, value: missing + 8),
        .attest(challenge: 1, report: 2),
        .load(register: 0, base: 2, offset: 8, width: 8),
        .hypercall(1),
      ]
    }
    let extra = GuestPages(1)
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(
        guest.enter(), .exception(.unprotectedAccess), "a report where the host could rewrite it")
      XCTAssertTrue(self.isZero(guest.shared))
    }
    second.machine.run(cpu: 0) {
      XCTAssertEqual(
        second.enter(),
        .stageTwoFault(
          HostedStageTwoFault(
            address: missing, access: .write, isPermission: false, width: 0, register: 0, value: 0)))
      XCTAssertTrue(second.guest.populate(missing, frame: extra.page(0)))
      XCTAssertEqual(second.enter(), .hypercall(1))
      XCTAssertNotEqual(second.cpu.register(0), 0, "the report was written once the page was there")
    }
    // An ordinary guest has no such instruction.
    let memory = GuestPages(2)
    HostedGuestInstruction.assemble([.attest(challenge: 1, report: 2)], into: memory.page(0))
    let space = guest.unit.makeSpace()
    XCTAssertTrue(space.map(codeAddress, host: memory.page(0), pageCount: 1, access: [.read, .execute]))
    let cpu = HostedGuestCPU()
    XCTAssertFalse(cpu.isConfidential)
    XCTAssertTrue(cpu.setProgramCounter(codeAddress))
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(
        guest.unit.enter(cpu, space: space, identifier: 1), .exception(.undefinedInstruction))
    }
  }

  func testTheMeasurementIsOfWhatTheGuestWasBuiltFromInOrder() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
    let program: [HostedGuestInstruction] = [.move(register: 1, value: 4), .hypercall(1)]
    func measure(
      _ program: [HostedGuestInstruction], dataPages: Int = 1, entry: UInt64? = nil,
      then: (HostedConfidentialGuest, GuestPages) -> Void = { _, _ in }
    ) throws -> [UInt8] {
      let frames = GuestPages(4)
      let (guest, _) = try build(unit, program, frames: frames, dataPages: dataPages, entry: entry)
      then(guest, frames)
      XCTAssertTrue(guest.activate())
      return guest.measurement
    }
    let base = try measure(program)
    XCTAssertEqual(base.count, HostedAttestationReport.measurementByteCount)
    XCTAssertEqual(try measure(program), base, "the same build measures the same on other frames")
    XCTAssertNotEqual(try measure([.move(register: 1, value: 5), .hypercall(1)]), base)
    XCTAssertNotEqual(try measure(program, dataPages: 2), base)
    XCTAssertNotEqual(try measure(program, entry: codeAddress + size), base)
    XCTAssertNotEqual(
      try measure(program) { guest, _ in XCTAssertNotNil(guest.makeCPU(entry: self.codeAddress)) },
      base, "a second CPU")
    XCTAssertNotEqual(
      try measure(program) { guest, frames in
        XCTAssertTrue(guest.populate(self.dataAddress * 2, frame: frames.page(3)))
        XCTAssertNotNil(guest.reclaim(self.dataAddress * 2))
      }, base, "a page put in and taken out while building is part of how it was built")
    // Nothing done to an active guest changes what it is known as.
    let frames = GuestPages(4)
    let (guest, _) = try build(unit, program, frames: frames, dataPages: 1)
    XCTAssertTrue(guest.activate())
    XCTAssertTrue(guest.populate(dataAddress * 2, frame: frames.page(3)))
    XCTAssertNotNil(guest.reclaim(dataAddress))
    XCTAssertEqual(guest.measurement, base)
  }

  func testAGuestIsBuiltActivatedAndDestroyedInThatOrder() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0))
    XCTAssertNil(
      try XCTUnwrap(HostedVirtualizationUnit(machine: machine, confidential: false))
        .makeConfidentialGuest())
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
    XCTAssertTrue(unit.hasConfidentialGuests)
    let page = UInt64(unit.pageBytes)
    let frames = GuestPages(3)
    let program: [HostedGuestInstruction] = [
      .hypercall(1), .branch(to: (UInt64(1) << UInt64(unit.guestAddressBits - 1)) + 16 * page),
    ]
    let (guest, cpu) = try build(unit, program, frames: frames, dataPages: 1)
    XCTAssertTrue(cpu.isConfidential)
    XCTAssertEqual(unit.confidentialFrameCount, 2)
    XCTAssertFalse(guest.populate(dataAddress + page, frame: frames.page(1)), "a frame twice")
    XCTAssertFalse(guest.populate(dataAddress + page, frame: frames.page(2) + 8), "not a frame")
    XCTAssertFalse(guest.populate(dataAddress + 8, frame: frames.page(2)), "not a page address")
    XCTAssertFalse(guest.populate(guest.privateLimit, frame: frames.page(2)), "shared, not private")
    XCTAssertNil(guest.makeCPU(entry: codeAddress + 4))
    XCTAssertNil(guest.makeCPU(entry: guest.privateLimit))
    let other = try XCTUnwrap(unit.makeConfidentialGuest())
    XCTAssertFalse(other.populate(codeAddress, frame: frames.page(0)), "another guest's frame")
    let shared = GuestPages(1)
    HostedGuestInstruction.assemble([.hypercall(2)], into: shared.page(0))
    let space = unit.makeSpace()
    XCTAssertTrue(
      space.map(
        guest.privateLimit + 16 * page, host: shared.page(0), pageCount: 1,
        access: [.read, .write, .execute]))
    let elsewhere = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
    machine.run(cpu: 0) {
      XCTAssertNil(unit.enter(cpu, space: space, identifier: 1), "not before it is activated")
      XCTAssertTrue(cpu.setCounterOffset(5))
      XCTAssertTrue(guest.activate())
      XCTAssertFalse(guest.activate())
      XCTAssertFalse(cpu.setCounterOffset(6), "its time is fixed once it can run")
      XCTAssertNil(guest.makeCPU(entry: self.codeAddress), "no CPU the measurement lacks")
      XCTAssertNil(elsewhere.enter(cpu, space: elsewhere.makeSpace(), identifier: 1))
      XCTAssertEqual(unit.enter(cpu, space: space, identifier: 1), .hypercall(1))
      XCTAssertEqual(
        unit.enter(cpu, space: space, identifier: 1), .exception(.unprotectedAccess),
        "it does not run what the host can write")
      guest.destroy()
      XCTAssertTrue(guest.isDestroyed)
      XCTAssertNil(unit.enter(cpu, space: space, identifier: 1))
    }
    XCTAssertFalse(guest.populate(dataAddress + page, frame: frames.page(2)))
    XCTAssertEqual(guest.reclaim(codeAddress), frames.page(0))
    XCTAssertEqual(guest.reclaim(dataAddress), frames.page(1))
    XCTAssertEqual(unit.confidentialFrameCount, 0)
    XCTAssertTrue(other.populate(codeAddress, frame: frames.page(0)), "a returned frame is free")
  }

  func testDestroyingAGuestStopsACPUThatIsInIt() throws {
    let guest = try makeGuest({ _, _ in [.add(register: 1, value: 1), .branch(to: self.codeAddress)] }, cpus: 2)
    let destroyer = Thread {
      Thread.sleep(forTimeInterval: 0.05)
      guest.guest.destroy()
    }
    destroyer.start()
    guest.machine.run(cpu: 1) {
      XCTAssertEqual(guest.enter(), .shutdown)
      XCTAssertNil(guest.enter())
    }
  }

  func testInterruptsReachAConfidentialGuestThroughListRegisters() throws {
    let guest = try makeGuest { _, _ in
      [
        .setInterruptVector(self.codeAddress + 3 * self.size),
        .unmaskInterrupts,
        .waitForInterrupt,
        .acknowledgeInterrupt(register: 0),
        .endInterrupt(register: 0),
        .hypercall(1),
      ]
    }
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(guest.enter(), .waitForInterrupt)
      XCTAssertFalse(guest.cpu.skipInstruction())
      XCTAssertTrue(guest.cpu.setListRegister(0, .pending(41)))
      XCTAssertEqual(guest.enter(), .hypercall(1))
      XCTAssertEqual(guest.cpu.listRegister(0), .empty)
      XCTAssertEqual(guest.cpu.register(0), 41)
    }
  }

  func testANarrowerConfidentialWidthHasItsOwnMeasuredGeometry() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1, lineCount: 0))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
    let narrow = try XCTUnwrap(unit.makeConfidentialGuest(addressBits: 39))
    let full = try XCTUnwrap(unit.makeConfidentialGuest())
    XCTAssertEqual(narrow.privateLimit, UInt64(1) << 38)
    XCTAssertEqual(narrow.addressLimit, UInt64(1) << 39)
    XCTAssertNotEqual(
      narrow.measurement, full.measurement, "the width is launch-measurement input")
    XCTAssertNil(unit.makeConfidentialGuest(addressBits: 31))
    XCTAssertNil(unit.makeConfidentialGuest(addressBits: unit.guestAddressBits + 1))

    let frames = GuestPages(2)
    let page = UInt64(unit.pageBytes)
    XCTAssertTrue(narrow.populate(narrow.privateLimit - page, frame: frames.page(0)))
    XCTAssertFalse(
      narrow.populate(narrow.privateLimit, frame: frames.page(1)),
      "the first narrow upper-half address is shared, not donatable private memory")
    XCTAssertNotNil(narrow.reclaim(narrow.privateLimit - page))

    let narrowSpace = try XCTUnwrap(unit.makeSpace(addressBits: 39))
    XCTAssertEqual(narrowSpace.addressLimit, narrow.addressLimit)
    XCTAssertFalse(
      narrowSpace.map(
        narrow.addressLimit, host: frames.page(1), pageCount: 1, access: [.read, .write]),
      "the narrower space ends at its own width rather than the unit's")

    let image = GuestPages(1)
    HostedGuestInstruction.assemble([.shutdown], into: image.page(0))
    XCTAssertTrue(narrow.populate(codeAddress, frame: frames.page(1), from: image.page(0)))
    let cpu = try XCTUnwrap(narrow.makeCPU(entry: codeAddress))
    XCTAssertTrue(narrow.activate())
    machine.run(cpu: 0) {
      XCTAssertNil(
        unit.enter(cpu, space: unit.makeSpace(), identifier: 4),
        "a full-width space is not the narrower confidential machine's translation input")
      XCTAssertEqual(unit.enter(cpu, space: narrowSpace, identifier: 4), .shutdown)
    }
  }
}
