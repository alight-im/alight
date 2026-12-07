import XCTest

import TarwinArchHostedHV
import TarwinArchHostedMachine
import TarwinHV
import Synchronization

private final class HostedHVPages {
  let base: UnsafeMutableRawPointer
  let pageBytes: Int
  let count: Int

  init(_ count: Int, pageBytes: Int) {
    self.count = count
    self.pageBytes = pageBytes
    base = UnsafeMutableRawPointer.allocate(byteCount: count * pageBytes, alignment: pageBytes)
    base.initializeMemory(as: UInt8.self, repeating: 0, count: count * pageBytes)
  }

  deinit { base.deallocate() }

  func page(_ index: Int) -> UnsafeMutableRawPointer { base + index * pageBytes }

  func word(_ index: Int, at offset: Int = 0) -> UInt64 {
    page(index).loadUnaligned(fromByteOffset: offset, as: UInt64.self)
  }
}

final class HostedHypervisorTests: XCTestCase {
  private let codeAddress: UInt64 = 0x10_0000
  private let dataAddress: UInt64 = 0x80_0000
  private let instructionBytes = UInt64(HostedGuestInstruction.byteCount)

  private func configuration(nested: Bool = false, confidential: Bool = false, features: UInt64 = 0)
    -> VirtualMachineConfiguration?
  {
    VirtualMachineConfiguration(
      architecture: .aarch64, interruptController: .vGicv3Its, addressBits: 40,
      cpuFeatures: features, nested: nested, confidential: confidential)
  }

  private func machineAndUnit(cpus: Int = 1) throws -> (HostedMachine, HostedVirtualizationUnit) {
    let machine = try XCTUnwrap(HostedMachine(cpuCount: cpus, lineCount: 0, counter: .manual(start: 0)))
    let unit = try XCTUnwrap(HostedVirtualizationUnit(machine: machine, portIO: true))
    return (machine, unit)
  }

  private func virtualMachine(
    _ unit: HostedVirtualizationUnit, entitlement: Bool = true, resource: Bool = true
  ) throws -> HostedVirtualMachine? {
    guard let configuration = configuration() else { return nil }
    return HostedVirtualMachine(
      unit: unit, identifier: 1, configuration: configuration,
      hasEntitlement: entitlement, hasResource: resource, liveMachines: 0)
  }

  func testCreateAdmissionIsProductionAdmissionOverMachineCapabilities() throws {
    let (_, unit) = try machineAndUnit()
    let baseConfiguration = try XCTUnwrap(configuration())
    XCTAssertEqual(
      unit.admitHostedGuest(baseConfiguration, hasEntitlement: false, hasResource: false, liveMachines: 0),
      .accessDenied)
    XCTAssertEqual(
      unit.admitHostedGuest(baseConfiguration, hasEntitlement: true, hasResource: false, liveMachines: 0),
      .ok)
    XCTAssertEqual(
      unit.admitHostedGuest(baseConfiguration, hasEntitlement: false, hasResource: true, liveMachines: 0),
      .ok)
    XCTAssertEqual(
      unit.admitHostedGuest(baseConfiguration, hasEntitlement: true, hasResource: true, liveMachines: 64),
      .limit)

    let nestedConfiguration = try XCTUnwrap(configuration(nested: true))
    XCTAssertEqual(
      unit.admitHostedGuest(
        nestedConfiguration, hasEntitlement: true, hasResource: true, liveMachines: 0),
      .ok)
    let capabilities = unit.hostedGuestCapabilities(for: .aarch64)
    if capabilities.confidential && capabilities.attestation {
      let nestedConfidential = try XCTUnwrap(configuration(nested: true, confidential: true))
      XCTAssertEqual(
        unit.admitHostedGuest(
          nestedConfidential, hasEntitlement: true, hasResource: true, liveMachines: 0),
        .featureUnavailable,
        "nested confidential isolation is a separate capability the hosted machine does not have")
    }

    let validUnsupportedFeature = try XCTUnwrap(configuration(features: ArmGuestFeatures.mte2.rawValue))
    XCTAssertEqual(
      unit.admitHostedGuest(
        validUnsupportedFeature, hasEntitlement: true, hasResource: true, liveMachines: 0),
      .featureUnavailable)
    let malformedFeature = try XCTUnwrap(configuration(features: 1 << 63))
    XCTAssertEqual(
      unit.admitHostedGuest(malformedFeature, hasEntitlement: true, hasResource: true, liveMachines: 0),
      .invalid)

    XCTAssertNil(try virtualMachine(unit, entitlement: false, resource: false))
    XCTAssertNotNil(try virtualMachine(unit))

    let listOnlyMachine = try XCTUnwrap(
      HostedMachine(cpuCount: 1, lineCount: 0, counter: .manual(start: 0)))
    let listOnlyUnit = try XCTUnwrap(
      HostedVirtualizationUnit(machine: listOnlyMachine, directInjection: false, portIO: true))
    XCTAssertTrue(
      listOnlyUnit.hostedGuestCapabilities(for: .aarch64).interruptController,
      "direct-injection files are an acceleration, not the interrupt controller itself")
    XCTAssertNil(listOnlyUnit.makeInterruptFile())
  }

  private func runningGuest(
    program: [HostedGuestInstruction], cpus: Int = 1
  ) throws -> (
    machine: HostedMachine, vm: HostedVirtualMachine, cpu: HostedVirtualCPU, pages: HostedHVPages
  ) {
    let (machine, unit) = try machineAndUnit(cpus: cpus)
    let vm = try XCTUnwrap(try virtualMachine(unit))
    let pages = HostedHVPages(2, pageBytes: vm.space.pageBytes)
    HostedGuestInstruction.assemble(program, into: pages.page(0))
    XCTAssertTrue(
      vm.mapMemory(
        guest: codeAddress, host: pages.page(0), length: UInt64(pages.pageBytes),
        objectSize: UInt64(2 * pages.pageBytes), permissions: 5))
    XCTAssertTrue(
      vm.mapMemory(
        guest: dataAddress, host: pages.page(1), length: UInt64(pages.pageBytes),
        objectSize: UInt64(2 * pages.pageBytes), permissions: 3))
    let cpu = try XCTUnwrap(vm.makeCPU(index: 0, present: false, count: 0, creator: 11))
    XCTAssertTrue(cpu.hardware.setProgramCounter(codeAddress))
    return (machine, vm, cpu, pages)
  }

  private func exitRecord(_ result: Result<ExitRecord, HvError>) throws -> ExitRecord {
    switch result {
    case .success(let record): return record
    case .failure(let error):
      XCTFail("the guest run failed: \(error)")
      throw NSError(domain: "HostedHypervisorTests", code: 1)
    }
  }

  func testProductionRunStateExecutesRealGuestCodeAndKeepsTheCreatorRule() throws {
    let program: [HostedGuestInstruction] = [
      .move(register: 1, value: dataAddress),
      .move(register: 2, value: 5),
      .move(register: 3, value: 0),
      .add(register: 3, value: 10),
      .add(register: 2, value: UInt64.max),
      .branchIfNotZero(register: 2, to: codeAddress + 3 * instructionBytes),
      .store(register: 3, base: 1, offset: 8, width: 8),
      .hypercall(7),
      .shutdown,
    ]
    let guest = try runningGuest(program: program)

    let first = try XCTUnwrap(
      guest.machine.run(cpu: 0) { guest.cpu.run(thread: 11) })
    let hypercall = try exitRecord(first)
    XCTAssertEqual(hypercall.reason, .hypercall)
    XCTAssertEqual(hypercall.hypercall?.kind, .hvc)
    XCTAssertEqual(hypercall.hypercall?.immediate, 7)
    XCTAssertEqual(guest.pages.word(1, at: 8), 50, "the loop really ran through stage two")
    XCTAssertEqual(guest.cpu.hardware.programCounter, codeAddress + 7 * instructionBytes)

    let wrongThread = try XCTUnwrap(
      guest.machine.run(cpu: 0) { guest.cpu.run(thread: 12) })
    if case .success(let record) = wrongThread {
      XCTFail("a non-creator entered the guest: \(record.reason)")
    } else if case .failure(let error) = wrongThread {
      XCTAssertEqual(error, .wrongThread)
    }

    let second = try XCTUnwrap(
      guest.machine.run(cpu: 0) { guest.cpu.run(thread: 11) })
    XCTAssertEqual(try exitRecord(second).reason, .shutdown)
  }

  func testAWriteTrapExposesAProductionMMIOExitAndCanBeReleasedExactly() throws {
    let program: [HostedGuestInstruction] = [
      .move(register: 1, value: dataAddress),
      .move(register: 2, value: 0xABCD),
      .store(register: 2, base: 1, offset: 0, width: 8),
      .shutdown,
    ]
    let guest = try runningGuest(program: program)
    XCTAssertTrue(guest.vm.setWriteTrapped(guest: dataAddress, enabled: true))

    let trappedResult = try XCTUnwrap(
      guest.machine.run(cpu: 0) { guest.cpu.run(thread: 11) })
    let trapped = try exitRecord(trappedResult)
    XCTAssertEqual(trapped.reason, .mmio)
    XCTAssertEqual(trapped.address, dataAddress)
    XCTAssertTrue(trapped.write)
    XCTAssertEqual(trapped.width, 8)
    XCTAssertEqual(trapped.data, 0xABCD)
    XCTAssertEqual(guest.pages.word(1), 0, "the trapped write reached no memory")

    XCTAssertTrue(guest.vm.setWriteTrapped(guest: dataAddress, enabled: false))
    XCTAssertTrue(guest.cpu.hardware.skipInstruction())
    let finished = try XCTUnwrap(
      guest.machine.run(cpu: 0) { guest.cpu.run(thread: 11) })
    XCTAssertEqual(try exitRecord(finished).reason, .shutdown)
    XCTAssertEqual(guest.pages.word(1), 0, "a completed trapped instruction is skipped, not repeated")
  }

  func testUnmapRetiresThroughProductionShootdownBeforeBackingCanBeReused() throws {
    let program: [HostedGuestInstruction] = [
      .move(register: 1, value: dataAddress),
      .load(register: 2, base: 1, offset: 0, width: 8),
      .shutdown,
    ]
    let guest = try runningGuest(program: program)
    XCTAssertFalse(guest.vm.unmapMemory(guest: dataAddress, length: UInt64(guest.pages.pageBytes / 2)))
    XCTAssertTrue(guest.vm.unmapMemory(guest: dataAddress, length: UInt64(guest.pages.pageBytes)))

    let result = try XCTUnwrap(
      guest.machine.run(cpu: 0) { guest.cpu.run(thread: 11) })
    let record = try exitRecord(result)
    XCTAssertEqual(record.reason, .mmio)
    XCTAssertEqual(record.address, dataAddress)
    XCTAssertFalse(record.write)
    XCTAssertEqual(record.width, 8)
    XCTAssertEqual(record.registerIndex, 2)
  }

  func testIdleWaitBlocksCreatorAndRequestExitWakesItWithoutEntering() throws {
    let guest = try runningGuest(program: [.waitForInterrupt, .shutdown], cpus: 2)
    let first = try XCTUnwrap(
      guest.machine.run(cpu: 0) { guest.cpu.run(thread: 11) })
    XCTAssertEqual(try exitRecord(first).reason, .wait)
    let instructionsBeforeBlock = guest.cpu.hardware.instructionCount
    let machine = guest.machine
    let cpu = guest.cpu

    let finished = Atomic<UInt64>(0)
    let canceled = Atomic<UInt64>(0)
    let worker = try XCTUnwrap(
      machine.start(cpu: 1) {
        if case .success(let record) = cpu.run(thread: 11), record.reason == .canceled {
          canceled.store(1, ordering: .releasing)
        }
        finished.store(1, ordering: .releasing)
      })
    let blockedDeadline = Date().addingTimeInterval(2)
    while !cpu.isCreatorBlockedForInterrupt, Date() < blockedDeadline { usleep(50) }
    XCTAssertTrue(cpu.isCreatorBlockedForInterrupt, "the second run blocks outside the guest")
    XCTAssertTrue(cpu.requestExit())

    let end = Date().addingTimeInterval(2)
    while finished.load(ordering: .acquiring) == 0, Date() < end { usleep(50) }
    if finished.load(ordering: .acquiring) == 0 {
      cpu.hardware.requestExit()
      _ = cpu.requestExit()
    }
    worker.join()
    XCTAssertEqual(canceled.load(ordering: .acquiring), 1)
    XCTAssertEqual(
      cpu.hardware.instructionCount, instructionsBeforeBlock,
      "the woken creator cancels before another hardware entry")
  }

  func testAPendingArmInterruptLetsAWaitingGuestEnter() throws {
    let guest = try runningGuest(program: [.waitForInterrupt, .shutdown], cpus: 2)
    let first = try XCTUnwrap(
      guest.machine.run(cpu: 0) { guest.cpu.run(thread: 11) })
    XCTAssertEqual(try exitRecord(first).reason, .wait)
    let machine = guest.machine
    let cpu = guest.cpu

    let outcome = Atomic<UInt64>(0)
    let finished = Atomic<UInt64>(0)
    let worker = try XCTUnwrap(
      machine.start(cpu: 1) {
        if case .success(let record) = cpu.run(thread: 11) {
          outcome.store(record.reason == .shutdown ? 1 : 2, ordering: .releasing)
        } else {
          outcome.store(3, ordering: .releasing)
        }
        finished.store(1, ordering: .releasing)
      })
    let blockedEnd = Date().addingTimeInterval(2)
    while !cpu.isCreatorBlockedForInterrupt, Date() < blockedEnd { usleep(50) }
    XCTAssertTrue(cpu.isCreatorBlockedForInterrupt, "the waiting guest blocks outside hardware")
    XCTAssertTrue(cpu.injectArmInterrupt(33, priority: 0x80))
    XCTAssertTrue(cpu.interruptArrived(), "posting the interrupt wakes the blocked creator")
    let end = Date().addingTimeInterval(2)
    while finished.load(ordering: .acquiring) == 0, Date() < end { usleep(50) }
    if finished.load(ordering: .acquiring) == 0 {
      XCTAssertTrue(cpu.requestExit())
    }
    worker.join()
    XCTAssertEqual(outcome.load(ordering: .acquiring), 1, "the pending interrupt re-enters the guest")
  }

  func testDirtyCollectionInvalidatesBeforeClearingSoLaterWritesAreNotLost() throws {
    let program: [HostedGuestInstruction] = [
      .move(register: 1, value: dataAddress),
      .move(register: 2, value: 1),
      .store(register: 2, base: 1, offset: 0, width: 8),
      .shutdown,
    ]
    let guest = try runningGuest(program: program)
    let bitmap = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    bitmap.initialize(repeating: 0)
    defer { bitmap.deallocate() }

    let firstRun = try XCTUnwrap(
      guest.machine.run(cpu: 0) { guest.cpu.run(thread: 11) })
    XCTAssertEqual(try exitRecord(firstRun).reason, .shutdown)
    XCTAssertEqual(guest.vm.collectDirty(guest: dataAddress, pageCount: 1, clear: true, into: bitmap), 1)
    XCTAssertEqual(bitmap[0], 1)

    bitmap[0] = 0
    XCTAssertTrue(guest.cpu.hardware.setProgramCounter(codeAddress))
    let secondRun = try XCTUnwrap(
      guest.machine.run(cpu: 0) { guest.cpu.run(thread: 11) })
    XCTAssertEqual(try exitRecord(secondRun).reason, .shutdown)
    XCTAssertEqual(
      guest.vm.collectDirty(guest: dataAddress, pageCount: 1, clear: true, into: bitmap), 1,
      "a write through a formerly cached dirty translation is not lost by clearing the log")
    XCTAssertEqual(bitmap[0], 1)
  }

  func testRequestExitCompositionLatchesOutsideARunAndKicksARunningGuest() throws {
    let loop: [HostedGuestInstruction] = [.branch(to: codeAddress)]
    let latched = try runningGuest(program: loop)
    XCTAssertTrue(latched.cpu.requestExit())
    let canceledBeforeEntry = try XCTUnwrap(
      latched.machine.run(cpu: 0) { latched.cpu.run(thread: 11) })
    XCTAssertEqual(try exitRecord(canceledBeforeEntry).reason, .canceled)
    XCTAssertEqual(latched.cpu.hardware.instructionCount, 0)

    let (machine, unit) = try machineAndUnit(cpus: 2)
    let vm = try XCTUnwrap(try virtualMachine(unit))
    let pages = HostedHVPages(2, pageBytes: vm.space.pageBytes)
    let loopStart = codeAddress + 2 * instructionBytes
    HostedGuestInstruction.assemble(
      [
        .move(register: 1, value: dataAddress), .branch(to: loopStart),
        .load(register: 2, base: 1, offset: 0, width: 8),
        .add(register: 2, value: 1), .store(register: 2, base: 1, offset: 0, width: 8),
        .branch(to: loopStart),
      ], into: pages.page(0))
    XCTAssertTrue(
      vm.mapMemory(
        guest: codeAddress, host: pages.page(0), length: UInt64(pages.pageBytes),
        objectSize: UInt64(2 * pages.pageBytes), permissions: 5))
    XCTAssertTrue(
      vm.mapMemory(
        guest: dataAddress, host: pages.page(1), length: UInt64(pages.pageBytes),
        objectSize: UInt64(2 * pages.pageBytes), permissions: 3))
    let cpu = try XCTUnwrap(vm.makeCPU(index: 0, present: false, count: 0, creator: 11))
    XCTAssertTrue(cpu.hardware.setProgramCounter(codeAddress))
    let entered = Atomic<UInt64>(0)
    let finished = Atomic<UInt64>(0)
    let canceled = Atomic<UInt64>(0)
    let worker = try XCTUnwrap(
      machine.start(cpu: 1) {
        entered.store(1, ordering: .releasing)
        if case .success(let exit) = cpu.run(thread: 11), exit.reason == .canceled {
          canceled.store(1, ordering: .releasing)
        }
        finished.store(1, ordering: .releasing)
      })
    let deadline = Date().addingTimeInterval(2)
    while entered.load(ordering: .acquiring) == 0, Date() < deadline { usleep(50) }
    let runningDeadline = Date().addingTimeInterval(2)
    while pages.word(1) == 0, Date() < runningDeadline { usleep(50) }
    XCTAssertNotEqual(pages.word(1), 0, "the guest really entered before cancellation")
    XCTAssertTrue(cpu.requestExit())
    let end = Date().addingTimeInterval(2)
    while finished.load(ordering: .acquiring) == 0, Date() < end { usleep(50) }
    if finished.load(ordering: .acquiring) == 0 {
      cpu.hardware.requestExit()
    }
    worker.join()
    XCTAssertEqual(canceled.load(ordering: .acquiring), 1)
    XCTAssertGreaterThan(cpu.hardware.instructionCount ?? 0, 0)
  }

  func testInterruptInjectionUsesProductionListSelectionAndMachineDirectFiles() throws {
    let (_, unit) = try machineAndUnit(cpus: 1)
    let vm = try XCTUnwrap(try virtualMachine(unit))
    let cpu = try XCTUnwrap(vm.makeCPU(index: 0, present: false, count: 0, creator: 11))

    XCTAssertFalse(cpu.injectArmInterrupt(1020, priority: 0x80), "the architectural special range stays out")
    for interrupt in [UInt32(33), 34, 35, 36] {
      XCTAssertTrue(cpu.injectArmInterrupt(interrupt, priority: 0x80))
    }
    XCTAssertEqual(cpu.hardware.listRegister(0), .pending(33))
    XCTAssertEqual(cpu.hardware.listRegister(3), .pending(36))
    XCTAssertFalse(cpu.injectArmInterrupt(37, priority: 0x80), "an occupied bank accepts no more")

    let file = try XCTUnwrap(vm.makeInterruptFile(interruptCount: 128))
    XCTAssertTrue(cpu.attachInterruptFile(file))
    XCTAssertTrue(file.post(40))
    XCTAssertEqual(file.nextPending(), 40)
    XCTAssertTrue(cpu.attachInterruptFile(nil))
  }
}
