import KCore
import XCTest

@testable import TarwinArchHostedMachine

/// Direct injection of virtual interrupts (sections 5.1, 18.2 and 23.4).
final class DirectInjectionTests: XCTestCase {
  private let code: UInt64 = 0x10_0000
  private let data: UInt64 = 0x80_0000
  private let size = UInt64(HostedGuestInstruction.byteCount)

  private struct Guest {
    let machine: HostedMachine
    let unit: HostedVirtualizationUnit
    let space: HostedGuestSpace
    let cpu: HostedGuestCPU
    let file: HostedGuestInterruptFile
    let memory: GuestPages
  }

  /// A guest whose handler, at instruction 16, acknowledges one interrupt
  /// into register 2, adds one to register 3 and stores the number at
  /// `data`.
  private func makeGuest(
    _ program: [HostedGuestInstruction], cpus: Int = 1, lines: Int = 1, vectors: Int = 0,
    interrupts: Int = 256
  ) throws -> Guest {
    let machine = try XCTUnwrap(
      HostedMachine(cpuCount: cpus, lineCount: lines, messageVectorCount: vectors))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
    let memory = GuestPages(2)
    XCTAssertLessThanOrEqual(program.count, 16)
    HostedGuestInstruction.assemble(program, into: memory.page(0))
    HostedGuestInstruction.assemble(
      [
        .acknowledgeInterrupt(register: 2),
        .add(register: 3, value: 1),
        .store(register: 2, base: 0, offset: data, width: 8),
        .endInterrupt(register: 2),
        .returnFromInterrupt,
      ], into: memory.page(0) + 16 * Int(size))
    let space = unit.makeSpace()
    XCTAssertTrue(space.map(code, host: memory.page(0), pageCount: 1, access: [.read, .execute]))
    XCTAssertTrue(space.map(data, host: memory.page(1), pageCount: 1, access: [.read, .write]))
    let cpu = HostedGuestCPU()
    XCTAssertTrue(cpu.setProgramCounter(code))
    let file = try XCTUnwrap(unit.makeInterruptFile(interruptCount: interrupts))
    XCTAssertTrue(cpu.setInterruptFile(file))
    return Guest(machine: machine, unit: unit, space: space, cpu: cpu, file: file, memory: memory)
  }

  private var handler: UInt64 { code + 16 * size }

  private func enter(_ guest: Guest, budget: UInt64 = 100_000) -> HostedGuestExit? {
    guest.unit.enter(guest.cpu, space: guest.space, identifier: 1, instructionBudget: budget)
  }

  func testAPendingInterruptReachesTheGuestWithoutAnExit() throws {
    let guest = try makeGuest([
      .setInterruptVector(handler),
      .unmaskInterrupts,
      .hypercall(1),
    ])
    XCTAssertTrue(guest.file.post(37))
    XCTAssertEqual(guest.file.pendingCount, 1)
    let exit = guest.machine.run(cpu: 0) { self.enter(guest) }
    XCTAssertEqual(exit, .hypercall(1), "the only exit is the guest's own")
    XCTAssertEqual(guest.cpu.register(2), 37)
    XCTAssertEqual(guest.cpu.register(3), 1)
    XCTAssertEqual(guest.memory.word(1), 37)
    XCTAssertEqual(guest.file.pendingCount, 0)
    XCTAssertEqual(guest.file.directDeliveryCount, 1)
    XCTAssertEqual(guest.cpu.listRegister(0), .empty, "no list register was used")
  }

  func testAnInterruptPostedByAnotherThreadIsTakenWhileTheGuestRuns() throws {
    // The guest spins until its handler has run.
    let guest = try makeGuest([
      .setInterruptVector(handler),
      .unmaskInterrupts,
      .branchIfNotZero(register: 3, to: code + 4 * size),
      .branch(to: code + 2 * size),
      .hypercall(9),
    ])
    let poster = try XCTUnwrap(
      HostThreadHandle(stack: nil) {
        while guest.file.residentCPU == nil { sched_yield() }
        guest.file.post(200)
      })
    let exit = guest.machine.run(cpu: 0) { self.enter(guest, budget: .max) }
    poster.join()
    XCTAssertEqual(exit, .hypercall(9))
    XCTAssertEqual(guest.cpu.register(2), 200)
    XCTAssertEqual(guest.file.doorbellCount, 0)
    XCTAssertNil(guest.file.residentCPU)
  }

  func testInterruptsAreTakenLowestFirstAndEachOnce() throws {
    let guest = try makeGuest([
      .setInterruptVector(handler),
      .unmaskInterrupts,
      .waitForInterrupt,
      .hypercall(2),
    ])
    for interrupt: UInt32 in [255, 64, 3, 64] { XCTAssertTrue(guest.file.post(interrupt)) }
    XCTAssertEqual(guest.file.pendingCount, 3, "an interrupt is pending once")
    XCTAssertEqual(guest.file.nextPending(), 3)
    XCTAssertEqual(guest.file.nextPending(from: 4), 64)
    XCTAssertEqual(guest.file.nextPending(from: 65), 255)
    guest.machine.run(cpu: 0) {
      // One instruction and one interrupt at a time.
      XCTAssertEqual(self.enter(guest, budget: 2), .budget)
      var seen: [UInt64] = []
      for _ in 0..<3 {
        XCTAssertEqual(self.enter(guest, budget: 5), .budget)
        seen.append(guest.memory.word(1))
      }
      XCTAssertEqual(seen, [3, 64, 255])
      XCTAssertEqual(self.enter(guest), .waitForInterrupt)
    }
    XCTAssertEqual(guest.cpu.register(3), 3)
    XCTAssertFalse(guest.file.hasDeliverable)
  }

  func testAMaskedGuestAndAMaskedInterruptAreNotInterrupted() throws {
    let guest = try makeGuest([
      .setInterruptVector(handler),
      .hypercall(1),
      .unmaskInterrupts,
      .hypercall(2),
      .waitForInterrupt,
      .hypercall(3),
    ])
    XCTAssertTrue(guest.file.setMasked(9, true))
    XCTAssertTrue(guest.file.post(9))
    XCTAssertTrue(guest.file.post(8))
    XCTAssertTrue(guest.file.isMasked(9))
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(self.enter(guest), .hypercall(1))
      XCTAssertEqual(guest.cpu.register(3), 0, "the guest has interrupts masked")
      XCTAssertEqual(self.enter(guest), .hypercall(2))
      XCTAssertEqual(guest.memory.word(1), 8)
      XCTAssertEqual(self.enter(guest), .waitForInterrupt, "the masked one wakes nothing")
      XCTAssertTrue(guest.file.isPending(9))
      XCTAssertFalse(guest.file.hasDeliverable)
      XCTAssertTrue(guest.file.setMasked(9, false))
      XCTAssertTrue(guest.file.hasDeliverable)
      // Taken before the wait, which then finds nothing more.
      XCTAssertEqual(self.enter(guest), .waitForInterrupt)
      XCTAssertEqual(guest.memory.word(1), 9)
      XCTAssertEqual(guest.cpu.register(3), 2)
    }
  }

  func testListRegistersAndTheFileDeliverTogether() throws {
    let guest = try makeGuest([
      .setInterruptVector(handler),
      .unmaskInterrupts,
      .waitForInterrupt,
      .hypercall(1),
    ])
    XCTAssertTrue(guest.cpu.setListRegister(0, .pending(700)))
    XCTAssertTrue(guest.file.post(5))
    guest.machine.run(cpu: 0) {
      XCTAssertEqual(self.enter(guest, budget: 7), .budget)
      XCTAssertEqual(guest.memory.word(1), 700, "the kernel's own injection comes first")
      XCTAssertEqual(self.enter(guest), .waitForInterrupt)
      XCTAssertEqual(guest.memory.word(1), 5)
    }
    XCTAssertEqual(guest.cpu.listRegister(0), .empty)
    XCTAssertEqual(guest.file.directDeliveryCount, 1)
  }

  func testAPostToAGuestThatIsNotRunningRingsTheDoorbell() throws {
    let guest = try makeGuest([
      .setInterruptVector(handler),
      .unmaskInterrupts,
      .waitForInterrupt,
      .hypercall(1),
    ])
    let rung = KernelAtomicUInt64(0)
    let sequence = KernelAtomicUInt64(0)
    guest.machine.setInterruptHandler { interrupt in
      if interrupt.source == .line(0) {
        _ = rung.wrappingAddRelease(1)
        sequence.storeRelease(interrupt.sequence)
      }
    }
    XCTAssertFalse(guest.file.setDoorbell(line: 1), "no such line")
    XCTAssertTrue(guest.file.setDoorbell(line: 0))
    guest.machine.run(cpu: 0) {
      XCTAssertTrue(guest.machine.enableLine(0, target: 0))
      XCTAssertEqual(self.enter(guest), .waitForInterrupt)
      // What a kernel does before it blocks the guest CPU.
      XCTAssertFalse(guest.file.hasDeliverable)
      XCTAssertTrue(guest.file.post(12))
      XCTAssertEqual(guest.file.doorbellCount, 1)
      XCTAssertTrue(guest.file.post(12))
      XCTAssertEqual(guest.file.doorbellCount, 1, "already pending: nothing new arrived")
      XCTAssertEqual(self.enter(guest), .hostInterrupt, "the doorbell is a host interrupt")
      let token = guest.machine.maskInterrupts()
      guest.machine.restoreInterrupts(0)
      guest.machine.restoreInterrupts(token)
      XCTAssertEqual(rung.loadAcquire(), 1)
      XCTAssertTrue(guest.machine.completeLine(0, sequence: sequence.loadAcquire()))
      XCTAssertEqual(self.enter(guest), .waitForInterrupt)
      XCTAssertEqual(guest.memory.word(1), 12)
      // A masked interrupt rings only once it could be taken.
      XCTAssertTrue(guest.file.setMasked(13, true))
      XCTAssertTrue(guest.file.post(13))
      XCTAssertEqual(guest.file.doorbellCount, 1)
      XCTAssertTrue(guest.file.setMasked(13, false))
      XCTAssertEqual(guest.file.doorbellCount, 2)
      XCTAssertTrue(guest.file.setDoorbell(line: nil))
      XCTAssertTrue(guest.file.post(14))
      XCTAssertEqual(guest.file.doorbellCount, 2)
    }
  }

  func testWithdrawnInterruptsNeverReachTheGuest() throws {
    let guest = try makeGuest([
      .setInterruptVector(handler),
      .unmaskInterrupts,
      .waitForInterrupt,
      .hypercall(1),
    ])
    XCTAssertTrue(guest.file.post(40))
    XCTAssertTrue(guest.file.withdraw(40))
    XCTAssertFalse(guest.file.withdraw(40))
    XCTAssertFalse(guest.file.post(256), "the file has 256 interrupts")
    XCTAssertFalse(guest.file.isPending(256))
    XCTAssertNil(guest.file.nextPending())
    let exit = guest.machine.run(cpu: 0) { self.enter(guest) }
    XCTAssertEqual(exit, .waitForInterrupt)
    XCTAssertEqual(guest.cpu.register(3), 0)
  }

  func testADeviceMessageRemappedToAGuestNeverInterruptsTheHost() throws {
    let guest = try makeGuest(
      [
        .setInterruptVector(handler),
        .unmaskInterrupts,
        .waitForInterrupt,
        .hypercall(1),
      ], lines: 0, vectors: 4)
    let machine = guest.machine
    let hostDeliveries = KernelAtomicUInt64(0)
    let sequence = KernelAtomicUInt64(0)
    machine.setInterruptHandler { interrupt in
      _ = hostDeliveries.wrappingAddRelease(1)
      sequence.storeRelease(interrupt.sequence)
    }
    let vector = try XCTUnwrap(machine.allocateMessageVectors(slot: 7, count: 1, target: 0))[0]
    XCTAssertFalse(machine.routeMessageVector(slot: 8, vector, toGuest: guest.file, interrupt: 33))
    XCTAssertFalse(machine.routeMessageVector(slot: 7, vector, toGuest: guest.file, interrupt: 256))
    XCTAssertTrue(machine.routeMessageVector(slot: 7, vector, toGuest: guest.file, interrupt: 33))
    XCTAssertNil(machine.messageVectorTarget(vector))
    XCTAssertEqual(machine.messageVectorGuestTarget(vector)?.interrupt, 33)
    XCTAssertTrue(machine.messageVectorGuestTarget(vector)?.file === guest.file)

    machine.run(cpu: 0) {
      XCTAssertTrue(machine.signalMessage(from: 7, vector: vector))
      XCTAssertFalse(machine.signalMessage(from: 8, vector: vector), "another device's vector")
      XCTAssertEqual(machine.blockedMessageCount, 1)
      XCTAssertEqual(self.enter(guest), .waitForInterrupt)
      XCTAssertEqual(guest.memory.word(1), 33)
      XCTAssertEqual(guest.cpu.register(3), 1)

      // Masked, a message waits in the vector, not in the guest.
      XCTAssertTrue(machine.setMessageVectorMasked(slot: 7, vector, masked: true))
      XCTAssertTrue(machine.signalMessage(from: 7, vector: vector))
      XCTAssertFalse(guest.file.isPending(33))
      XCTAssertTrue(machine.setMessageVectorMasked(slot: 7, vector, masked: false))
      XCTAssertTrue(guest.file.isPending(33))
      XCTAssertEqual(self.enter(guest), .waitForInterrupt)
      XCTAssertEqual(guest.cpu.register(3), 2)
      machine.pollInterrupts()
      XCTAssertEqual(hostDeliveries.loadAcquire(), 0)
      XCTAssertEqual(machine.spuriousInterruptCount, 0)

      // Routed back, the host takes the vector's messages again.
      XCTAssertTrue(machine.routeMessageVector(slot: 7, vector, to: 0))
      XCTAssertNil(machine.messageVectorGuestTarget(vector))
      XCTAssertTrue(machine.signalMessage(from: 7, vector: vector))
      let token = machine.maskInterrupts()
      machine.restoreInterrupts(0)
      machine.restoreInterrupts(token)
      XCTAssertEqual(hostDeliveries.loadAcquire(), 1)
      XCTAssertEqual(guest.file.pendingCount, 0)

      // In service on the host, the vector cannot move to a guest.
      XCTAssertFalse(machine.routeMessageVector(slot: 7, vector, toGuest: guest.file, interrupt: 33))
      XCTAssertTrue(machine.completeLine(vector, sequence: sequence.loadAcquire()))
      // A message pending on a CPU moves with the vector.
      XCTAssertTrue(machine.signalMessage(from: 7, vector: vector))
      XCTAssertTrue(machine.routeMessageVector(slot: 7, vector, toGuest: guest.file, interrupt: 34))
      XCTAssertTrue(guest.file.isPending(34))
      machine.restoreInterrupts(0)
      machine.restoreInterrupts(token)
      XCTAssertEqual(hostDeliveries.loadAcquire(), 1)
      XCTAssertEqual(machine.spuriousInterruptCount, 0)

      // A released vector is nobody's route to the guest.
      XCTAssertTrue(machine.releaseMessageVectors(slot: 7, [vector]))
      let again = machine.allocateMessageVectors(slot: 9, count: 4, target: 0)
      XCTAssertEqual(again?.contains(vector), true)
      XCTAssertNil(machine.messageVectorGuestTarget(vector))
      XCTAssertTrue(machine.signalMessage(from: 9, vector: vector))
      XCTAssertEqual(guest.file.pendingCount, 1, "only what was moved before the release")
    }
  }

  func testAFileBelongsToOneGuestCPUInOneMachineAtATime() throws {
    let guest = try makeGuest([.branch(to: code)], cpus: 2)
    let other = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let otherUnit = try XCTUnwrap(HostedVirtualizationUnit(machine: other))
    let foreign = try XCTUnwrap(otherUnit.makeInterruptFile())
    let plain = try XCTUnwrap(
      HostedVirtualizationUnit(machine: guest.machine, directInjection: false))
    XCTAssertFalse(plain.hasDirectInjection)
    XCTAssertNil(plain.makeInterruptFile(), "a unit without it has list registers only")
    XCTAssertNil(guest.unit.makeInterruptFile(interruptCount: 0))
    XCTAssertNil(
      guest.unit.makeInterruptFile(
        interruptCount: HostedGuestInterruptFile.maximumInterruptCount + 1))

    // A second guest CPU given the same file cannot run beside the first.
    let second = HostedGuestCPU()
    XCTAssertTrue(second.setProgramCounter(code))
    XCTAssertTrue(second.setInterruptFile(guest.file))
    let (machine, unit, space, cpu) = (guest.machine, guest.unit, guest.space, guest.cpu)
    let first = try XCTUnwrap(
      machine.start(cpu: 1) {
        let token = machine.maskInterrupts()
        XCTAssertEqual(unit.enter(cpu, space: space, identifier: 1), .hostInterrupt)
        machine.restoreInterrupts(token)
      })
    guest.machine.run(cpu: 0) {
      while guest.file.residentCPU != 1 { sched_yield() }
      XCTAssertFalse(guest.cpu.setInterruptFile(nil), "the hardware has it")
      XCTAssertNil(guest.unit.enter(second, space: guest.space, identifier: 2, instructionBudget: 1))
      XCTAssertTrue(guest.machine.sendReschedule(to: 1))
    }
    first.join()
    XCTAssertNil(guest.file.residentCPU)

    XCTAssertTrue(guest.cpu.setInterruptFile(foreign))
    XCTAssertNil(guest.machine.run(cpu: 0) { self.enter(guest, budget: 1) } ?? nil)
    XCTAssertTrue(guest.cpu.setInterruptFile(nil))
    XCTAssertNil(guest.cpu.interruptFile)
    XCTAssertEqual(guest.machine.run(cpu: 0) { self.enter(guest, budget: 1) }, .budget)
  }
}
