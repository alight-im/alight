import KCore
import XCTest

@testable import TarwinArchHostedMachine

final class SpeculationBoundaryTests: XCTestCase {
  private let codeAddress: UInt64 = 0x10_0000
  private let dataAddress: UInt64 = 0x80_0000
  private let size = UInt64(HostedGuestInstruction.byteCount)

  /// A model that needs everything section 25.8 asks for at the guest
  /// boundary and between hardware threads, and can do it.
  private var exposed: HostedProcessorModel {
    HostedProcessorModel(
      identifier: 1, isolatesPrivilege: true, hasHistoryClear: false, hasPredictionBarrier: true,
      historyDepth: 32, isolatesGuests: false, buffersHoldStaleData: true, hasBufferClear: true,
      leaksAcrossThreads: true)
  }

  private struct Guest {
    let unit: HostedVirtualizationUnit
    let space: HostedGuestSpace
    let memory: GuestPages
    /// A guest CPU at the start of the program.
    func cpu(at address: UInt64) -> HostedGuestCPU {
      let cpu = HostedGuestCPU()
      XCTAssertTrue(cpu.setProgramCounter(address))
      return cpu
    }
  }

  private func makeGuest(_ machine: HostedMachine, _ program: [HostedGuestInstruction]) throws -> Guest {
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine))
    let memory = GuestPages(2)
    HostedGuestInstruction.assemble(program, into: memory.page(0))
    let space = unit.makeSpace()
    XCTAssertTrue(space.map(codeAddress, host: memory.page(0), pageCount: 1, access: [.read, .execute]))
    XCTAssertTrue(space.map(dataAddress, host: memory.page(1), pageCount: 1, access: [.read, .write]))
    return Guest(unit: unit, space: space, memory: memory)
  }

  private func waitUntil(_ flag: Flag) {
    while !flag.isSet { usleep(50) }
  }

  // MARK: Guest to host

  func testAGuestsTrainingSteersTheHostUntilTheCPUIsAdmitted() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.installProcessorModel(exposed)
    let target = codeAddress + 2 * size
    let guest = try makeGuest(machine, [.branch(to: target), .breakpoint, .hypercall(1)])
    machine.run(cpu: 0) {
      XCTAssertNil(machine.guestSpeculationControl)
      XCTAssertEqual(guest.unit.enter(guest.cpu(at: codeAddress), space: guest.space, identifier: 1), .hypercall(1))
      // Unmitigated, the model does leak: this is what the exit flush is for.
      XCTAssertEqual(machine.guestSteeredHostBranchTarget, target)
      XCTAssertEqual(machine.inheritedUserBranchTarget, target, "and a host process inherits it")
      XCTAssertEqual(machine.guestExitFlushCount, 0)

      XCTAssertEqual(machine.admitSpeculation(), .mitigated(HostedEntrySpeculationControl.none))
      XCTAssertEqual(machine.guestSpeculationControl, hostedGuestSpeculationControl(exposed))
      XCTAssertEqual(guest.unit.enter(guest.cpu(at: codeAddress), space: guest.space, identifier: 1), .hypercall(1))
      XCTAssertNil(machine.guestSteeredHostBranchTarget)
      XCTAssertNil(machine.inheritedUserBranchTarget)
      XCTAssertEqual(machine.guestExitFlushCount, 1)
    }
  }

  func testWhatTheHostTrainedAndHandledReachesAGuestOnlyBeforeAdmission() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.installProcessorModel(exposed)
    let guest = try makeGuest(
      machine, [.sampleBuffers(register: 1), .samplePredictor(register: 2), .hypercall(1)])
    machine.run(cpu: 0) {
      func sampled() -> (UInt64?, UInt64?) {
        machine.runUserBranches(target: 0x7777)
        machine.leaveDataInBuffers(0x5EC)
        let cpu = guest.cpu(at: codeAddress)
        XCTAssertEqual(guest.unit.enter(cpu, space: guest.space, identifier: 1), .hypercall(1))
        return (cpu.register(1), cpu.register(2))
      }
      let before = sampled()
      XCTAssertEqual(before.0, 0x5EC)
      XCTAssertEqual(before.1, 0x7777)
      XCTAssertEqual(machine.guestEntryFlushCount, 0)
      machine.admitSpeculation()
      let after = sampled()
      XCTAssertEqual(after.0, 0)
      XCTAssertEqual(after.1, 0)
      XCTAssertEqual(machine.guestEntryFlushCount, 1)
    }
  }

  func testWhatAGuestHandledReachesTheHostAndTheNextGuestOnlyBeforeAdmission() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    machine.installProcessorModel(exposed)
    let spy = codeAddress + 6 * size
    let guest = try makeGuest(
      machine,
      [
        .move(register: 1, value: 0xABC), .move(register: 2, value: dataAddress),
        .store(register: 1, base: 2, offset: 0, width: 8),
        // A guest's own data is not something it has to sample.
        .sampleBuffers(register: 3), .hypercall(1), .breakpoint,
        // Another guest, entered next on the same CPU.
        .sampleBuffers(register: 3), .hypercall(2),
      ])
    machine.run(cpu: 0) {
      func run() -> (own: UInt64?, host: UInt64?, next: UInt64?) {
        let first = guest.cpu(at: codeAddress)
        XCTAssertEqual(guest.unit.enter(first, space: guest.space, identifier: 1), .hypercall(1))
        let host = machine.guestDataInBuffers
        let second = guest.cpu(at: spy)
        XCTAssertEqual(guest.unit.enter(second, space: guest.space, identifier: 2), .hypercall(2))
        return (first.register(3), host, second.register(3))
      }
      let before = run()
      XCTAssertEqual(before.own, 0)
      XCTAssertEqual(before.host, 0xABC)
      XCTAssertEqual(before.next, 0xABC)
      machine.admitSpeculation()
      let after = run()
      XCTAssertEqual(after.own, 0)
      XCTAssertNil(after.host)
      XCTAssertEqual(after.next, 0)
      XCTAssertEqual(guest.memory.word(1), 0xABC, "the store itself is untouched")
    }
  }

  func testAModelThatKeepsGuestsApartSpendsNothingOnThem() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    let target = codeAddress + size
    let guest = try makeGuest(
      machine,
      [
        .branch(to: target), .move(register: 2, value: dataAddress),
        .store(register: 2, base: 2, offset: 0, width: 8), .sampleBuffers(register: 1),
        .samplePredictor(register: 3), .hypercall(1),
      ])
    machine.run(cpu: 0) {
      machine.admitSpeculation()
      let control = machine.guestSpeculationControl
      XCTAssertEqual(control?.flushesPredictor, false)
      XCTAssertEqual(control?.clearsBuffers, false)
      machine.runUserBranches(target: 0x7777)
      machine.leaveDataInBuffers(0x5EC)
      let cpu = guest.cpu(at: codeAddress)
      XCTAssertEqual(guest.unit.enter(cpu, space: guest.space, identifier: 1), .hypercall(1))
      XCTAssertEqual(cpu.register(1), 0)
      XCTAssertEqual(cpu.register(3), 0)
      XCTAssertNil(machine.guestSteeredHostBranchTarget)
      XCTAssertNil(machine.guestDataInBuffers)
      XCTAssertEqual(machine.guestEntryFlushCount, 0)
      XCTAssertEqual(machine.guestExitFlushCount, 0)
    }
    XCTAssertNil(machine.guestSpeculationControl, "a host thread is no CPU")
  }

  func testACPUThatCannotClearBuffersItMustClearIsUnsupported() throws {
    var model = exposed
    model.hasBufferClear = false
    XCTAssertEqual(hostedSpeculationAdmission(model), .unsupported(.noBufferClear))
    model.buffersHoldStaleData = false
    XCTAssertEqual(hostedSpeculationAdmission(model), .mitigated(HostedEntrySpeculationControl.none))
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 1))
    model.buffersHoldStaleData = true
    machine.installProcessorModel(model)
    machine.run(cpu: 0) {
      XCTAssertEqual(machine.admitSpeculation(), .unsupported(.noBufferClear))
      XCTAssertNil(machine.guestSpeculationControl)
      XCTAssertNil(machine.entrySpeculationControl)
    }
  }

  func testTheSamplingInstructionsDecodeToThemselves() {
    let memory = GuestPages(1)
    let program: [HostedGuestInstruction] = [.sampleBuffers(register: 30), .samplePredictor(register: 4)]
    HostedGuestInstruction.assemble(program, into: memory.page(0))
    for (index, instruction) in program.enumerated() {
      let offset = index * HostedGuestInstruction.byteCount
      XCTAssertEqual(
        HostedGuestInstruction(memory.word(0, at: offset), memory.word(0, at: offset + 8)), instruction)
    }
  }

  // MARK: Same-core siblings

  func testCoresAreWhatFirmwareDescribes() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 5))
    // Until cores are installed every CPU is a core of its own.
    XCTAssertEqual(machine.coreCount, 5)
    XCTAssertEqual(machine.core(ofCPU: 3), 3)
    XCTAssertEqual(machine.hardwareThreadCount(ofCore: 3), 1)
    XCTAssertEqual(machine.cpu(ofCore: 3, thread: 0), 3)
    XCTAssertNil(machine.core(ofCPU: 5))

    XCTAssertFalse(machine.installCores([0, 0, 1]), "one entry for every CPU")
    XCTAssertFalse(machine.installCores([0, 0, 2, 2, 3]), "no core left out")
    XCTAssertFalse(machine.installCores([0, 0, 1, 1, -1]))
    XCTAssertFalse(machine.installCores(threadsPerCore: 0))
    XCTAssertFalse(machine.installCores(threadsPerCore: HostedMachine.maximumHardwareThreadsPerCore + 1))
    XCTAssertTrue(machine.installCores([1, 0, 1, 2, 0]))
    XCTAssertFalse(machine.installCores(threadsPerCore: 2), "cores are described once")

    XCTAssertEqual(machine.coreCount, 3)
    var seen = Set<Int>()
    for core in 0..<machine.coreCount {
      for thread in 0..<machine.hardwareThreadCount(ofCore: core) {
        let cpu = try XCTUnwrap(machine.cpu(ofCore: core, thread: thread))
        XCTAssertEqual(machine.core(ofCPU: cpu), core)
        XCTAssertTrue(seen.insert(cpu).inserted)
      }
      XCTAssertNil(machine.cpu(ofCore: core, thread: machine.hardwareThreadCount(ofCore: core)))
    }
    XCTAssertEqual(seen.count, 5)
    XCTAssertEqual(machine.hardwareThreadCount(ofCore: 3), 0)

    let wide = try XCTUnwrap(HostedMachine(cpuCount: HostedMachine.maximumHardwareThreadsPerCore + 1))
    XCTAssertFalse(wide.installCores(threadsPerCore: HostedMachine.maximumHardwareThreadsPerCore + 1))
    XCTAssertFalse(wide.installCores([Int](repeating: 0, count: wide.cpuCount)), "too many threads on a core")
    XCTAssertTrue(wide.installCores(threadsPerCore: HostedMachine.maximumHardwareThreadsPerCore))
    XCTAssertEqual(wide.coreCount, 2)
    XCTAssertEqual(wide.hardwareThreadCount(ofCore: 1), 1)
  }

  func testAModelsExposureIsReportedPerCPU() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    XCTAssertFalse(machine.vulnerableToSiblingLeak(cpu: 0))
    machine.installProcessorModel(exposed)
    XCTAssertTrue(machine.vulnerableToSiblingLeak(cpu: 0), "a CPU not yet online has the machine's model")
    machine.run(cpu: 0) {}
    var fixed = exposed
    fixed.leaksAcrossThreads = false
    machine.installProcessorModel(fixed)
    XCTAssertTrue(machine.vulnerableToSiblingLeak(cpu: 0), "a model takes effect when the CPU next comes online")
    XCTAssertFalse(machine.vulnerableToSiblingLeak(cpu: 1))
    machine.run(cpu: 0) {}
    XCTAssertFalse(machine.vulnerableToSiblingLeak(cpu: 0))
    XCTAssertFalse(machine.vulnerableToSiblingLeak(cpu: 2))
  }

  /// Runs `sibling` as CPU 1 until `body`, run as CPU 0, has returned.
  private func withSibling(
    _ machine: HostedMachine, cpu: Int = 1, _ sibling: @escaping @Sendable () -> Void, _ body: () -> Void
  ) throws {
    let ready = Flag()
    let done = Flag()
    let thread = try XCTUnwrap(
      machine.start(cpu: cpu) {
        sibling()
        ready.set()
        while !done.isSet { usleep(50) }
      })
    machine.run(cpu: 0) {
      waitUntil(ready)
      body()
    }
    done.set()
    thread.join()
  }

  func testTwoJobsOnOneLeakingCoreAreSeenAndCounted() throws {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4))
    machine.installProcessorModel(exposed)
    XCTAssertTrue(machine.installCores(threadsPerCore: 2))
    try withSibling(
      machine,
      {
        XCTAssertTrue(machine.setCoreOccupant(job: 7), "alone on the core")
        machine.leaveDataInBuffers(0x5EC)
      },
      {
        XCTAssertEqual(machine.coreOccupant(ofCPU: 1), .some(7))
        XCTAssertEqual(machine.coreOccupant(ofCPU: 0), .some(nil))
        // The idle thread beside a job is what the section allows.
        XCTAssertTrue(machine.setCoreOccupant(job: nil))
        // The same job: allowed, and it does see its own job's data.
        XCTAssertTrue(machine.setCoreOccupant(job: 7))
        XCTAssertEqual(machine.siblingDataSampled, 0x5EC)
        XCTAssertEqual(machine.coreSharingViolationCount, 0)
        // Another job: the leak the scheduler must never set up.
        XCTAssertFalse(machine.setCoreOccupant(job: 8))
        XCTAssertEqual(machine.siblingDataSampled, 0x5EC)
        XCTAssertEqual(machine.coreSharingViolationCount, 1)
        // An unknown job is never evidence of sharing one.
        XCTAssertFalse(machine.setCoreOccupant(job: 0))
        XCTAssertEqual(machine.coreSharingViolationCount, 2)
        XCTAssertTrue(machine.setCoreOccupant(job: nil))
        XCTAssertEqual(machine.coreSharingViolationCount, 2)
      })
    // A CPU that went offline runs nothing.
    XCTAssertEqual(machine.coreOccupant(ofCPU: 1), .some(nil))
    machine.run(cpu: 0) {
      XCTAssertTrue(machine.setCoreOccupant(job: 8))
      XCTAssertNil(machine.siblingDataSampled, "nothing runs beside it")
    }
    XCTAssertNil(machine.coreOccupant(ofCPU: 4) as Any?)
    XCTAssertTrue(machine.setCoreOccupant(job: 1), "a host thread is no CPU")
    XCTAssertNil(machine.siblingDataSampled)
  }

  func testAnotherCoreAndAModelThatDoesNotLeakAreNoExposure() throws {
    // Another core of a leaking machine.
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 4))
    machine.installProcessorModel(exposed)
    XCTAssertTrue(machine.installCores(threadsPerCore: 2))
    try withSibling(
      machine, cpu: 2,
      {
        machine.setCoreOccupant(job: 7)
        machine.leaveDataInBuffers(0x5EC)
      },
      {
        XCTAssertTrue(machine.setCoreOccupant(job: 8))
        XCTAssertNil(machine.siblingDataSampled)
      })
    XCTAssertEqual(machine.coreSharingViolationCount, 0)

    // The same core of a machine whose model keeps its threads apart.
    var model = exposed
    model.leaksAcrossThreads = false
    let sound = try XCTUnwrap(HostedMachine(cpuCount: 2))
    sound.installProcessorModel(model)
    XCTAssertTrue(sound.installCores(threadsPerCore: 2))
    try withSibling(
      sound,
      {
        sound.setCoreOccupant(job: 7)
        sound.leaveDataInBuffers(0x5EC)
      },
      {
        XCTAssertTrue(sound.setCoreOccupant(job: 8))
        XCTAssertNil(sound.siblingDataSampled)
      })
    XCTAssertEqual(sound.coreSharingViolationCount, 0)
  }

  func testOneLeakingThreadMakesItsCoreLeak() throws {
    // CPU 1 comes online with a leaking model, CPU 0 with a sound one.
    let machine = try XCTUnwrap(HostedMachine(cpuCount: 2))
    XCTAssertTrue(machine.installCores(threadsPerCore: 2))
    machine.installProcessorModel(exposed)
    let ready = Flag()
    let done = Flag()
    let thread = try XCTUnwrap(
      machine.start(cpu: 1) {
        machine.setCoreOccupant(job: 7)
        machine.leaveDataInBuffers(0x5EC)
        ready.set()
        while !done.isSet { usleep(50) }
      })
    var model = exposed
    model.leaksAcrossThreads = false
    machine.installProcessorModel(model)
    machine.run(cpu: 0) {
      waitUntil(ready)
      XCTAssertFalse(machine.setCoreOccupant(job: 8))
      XCTAssertEqual(machine.siblingDataSampled, 0x5EC)
    }
    done.set()
    thread.join()
    XCTAssertEqual(machine.coreSharingViolationCount, 1)
  }

  func testCoreSharingRule() {
    XCTAssertTrue(hostedCoreSharingAllowed(leaks: true, nil, 5))
    XCTAssertTrue(hostedCoreSharingAllowed(leaks: true, 5, nil))
    XCTAssertTrue(hostedCoreSharingAllowed(leaks: true, 5, 5))
    XCTAssertFalse(hostedCoreSharingAllowed(leaks: true, 5, 6))
    XCTAssertFalse(hostedCoreSharingAllowed(leaks: true, 0, 0))
    XCTAssertTrue(hostedCoreSharingAllowed(leaks: false, 5, 6))
  }
}
