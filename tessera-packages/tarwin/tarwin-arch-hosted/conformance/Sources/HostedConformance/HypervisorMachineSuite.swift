import Foundation
import Synchronization
import TarwinArchHostedHV
import TarwinArchHostedMachine
import TarwinHV

// Hypervisor creation and execution (section 23.1 through section 23.3)
// through production tarwin-hv and `TarwinArchHostedHV`. The hosted machine
// is not a stub of these cases: guest programs execute as instructions in
// memory through stage two, a write trap is a real access refusal, an unmap
// really removes the translation and a cancellation kicks a running hardware
// guest. The architecture-independent rules being scored — authority,
// creator ownership, run cancellation and the map/protect/unmap lifecycle —
// are tarwin-hv's production implementation.

final class HostedHVConformancePages: @unchecked Sendable {
  let base: UnsafeMutableRawPointer
  let pageBytes: Int

  init(count: Int, pageBytes: Int) {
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

func hostedHVConfiguration(
  architecture: GuestArchitecture = .aarch64, features: UInt64 = 0,
  nested: Bool = false, confidential: Bool = false
) -> VirtualMachineConfiguration? {
  let controller: GuestInterruptControllerKind
  switch architecture {
  case .aarch64: controller = .vGicv3Its
  case .x64: controller = .localApic
  case .rv64: controller = .aiaImsic
  }
  return VirtualMachineConfiguration(
    architecture: architecture, interruptController: controller, addressBits: 40,
    cpuFeatures: features, nested: nested, confidential: confidential)
}

func hostedHVUnit(_ machine: HostedMachine) -> HostedVirtualizationUnit? {
  HostedVirtualizationUnit(machine: machine, portIO: true)
}

func hostedHVMachine(
  _ unit: HostedVirtualizationUnit, entitlement: Bool = true, resource: Bool = true,
  identifier: UInt16 = 1, architecture: GuestArchitecture = .aarch64
) -> HostedVirtualMachine? {
  guard let configuration = hostedHVConfiguration(architecture: architecture) else { return nil }
  return HostedVirtualMachine(
    unit: unit, identifier: identifier, configuration: configuration,
    hasEntitlement: entitlement, hasResource: resource, liveMachines: 0)
}

func hostedHVOutcome(
  behavior: String, passed: Bool, rows: [String], pass: String, failures: [String]
) -> HostedCaseOutcome {
  let evidence = rows + [
    "hypervisor-behavior\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")"
  ]
  return passed
    ? .passed(pass, rows: evidence)
    : .failed(failures.joined(separator: ","), rows: evidence)
}

func hostedHVExit(_ result: Result<ExitRecord, HvError>?) -> ExitRecord? {
  guard let result, case .success(let record) = result else { return nil }
  return record
}

/// `hv.access`: machine creation is gated by production authority,
/// capability, feature-closure and population admission rather than by the
/// hosted port's own policy.
func makeHypervisorAccessCase() -> HostedCase {
  HostedCase(
    key: "hv.access", suite: HostedSuiteName.hypervisor,
    title: "virtual machine create access and capability admission",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    var rows: [String] = []
    var failures: [String] = []
    guard let unit = hostedHVUnit(machine), let configuration = hostedHVConfiguration() else {
      return .failed(
        "the machine refused its virtualization unit",
        rows: ["hypervisor-behavior\taccess\tcompleted-failed"])
    }

    let capabilities = unit.hostedGuestCapabilities(for: .aarch64)
    let capabilityEvidence = capabilities.stageTwo && capabilities.interruptController
      && capabilities.architecturalTimer && capabilities.addressBits == UInt64(unit.guestAddressBits)
      && capabilities.cpuFeatures == 0
    let withoutAuthority = unit.admitHostedGuest(
      configuration, hasEntitlement: false, hasResource: false, liveMachines: 0)
    let withEntitlement = unit.admitHostedGuest(
      configuration, hasEntitlement: true, hasResource: false, liveMachines: 0)
    let withResource = unit.admitHostedGuest(
      configuration, hasEntitlement: false, hasResource: true, liveMachines: 0)
    let fullPopulation = unit.admitHostedGuest(
      configuration, hasEntitlement: true, hasResource: true, liveMachines: 64)
    let nestedAdmission = hostedHVConfiguration(nested: true).map {
      unit.admitHostedGuest($0, hasEntitlement: true, hasResource: true, liveMachines: 0)
    }
    let nestedConfidentialAdmission = hostedHVConfiguration(nested: true, confidential: true).map {
      unit.admitHostedGuest($0, hasEntitlement: true, hasResource: true, liveMachines: 0)
    }
    let unsupported = hostedHVConfiguration(features: ArmGuestFeatures.mte2.rawValue).map {
      unit.admitHostedGuest($0, hasEntitlement: true, hasResource: true, liveMachines: 0)
    }
    let malformed = hostedHVConfiguration(features: 1 << 63).map {
      unit.admitHostedGuest($0, hasEntitlement: true, hasResource: true, liveMachines: 0)
    }
    let objectRefused = hostedHVMachine(unit, entitlement: false, resource: false) == nil
    let objectAdmitted = hostedHVMachine(unit) != nil

    let passed = capabilityEvidence && withoutAuthority == .accessDenied && withEntitlement == .ok
      && withResource == .ok && fullPopulation == .limit && nestedAdmission == .ok
      && nestedConfidentialAdmission == .featureUnavailable && unsupported == .featureUnavailable
      && malformed == .invalid && objectRefused && objectAdmitted
      && machine.frameFaultCount == 0
    if !capabilityEvidence { failures.append("capabilities") }
    if withoutAuthority != .accessDenied { failures.append("authority") }
    if withEntitlement != .ok || withResource != .ok { failures.append("admission") }
    if fullPopulation != .limit { failures.append("population") }
    if nestedAdmission != .ok || nestedConfidentialAdmission != .featureUnavailable {
      failures.append("nested-capability")
    }
    if unsupported != .featureUnavailable || malformed != .invalid { failures.append("features") }
    if !objectRefused || !objectAdmitted { failures.append("object-create") }
    rows.append("authority\t\(withoutAuthority == .accessDenied ? "exact" : "wrong")")
    rows.append("capability-admission\t\(withEntitlement == .ok && withResource == .ok ? "exact" : "wrong")")
    rows.append(
      "nested-admission\t\(nestedAdmission == .ok && nestedConfidentialAdmission == .featureUnavailable ? "exact" : "wrong")")
    rows.append("feature-distinction\t\(unsupported == .featureUnavailable && malformed == .invalid ? "exact" : "wrong")")
    return hostedHVOutcome(
      behavior: "access", passed: passed, rows: rows,
      pass: "production create admission accepted only authorized supported machines",
      failures: failures)
  }
}

/// `hv.creator-thread`: the virtual CPU runs only for its creator while real
/// guest instructions execute and stop at architectural exits.
func makeHypervisorCreatorThreadCase() -> HostedCase {
  HostedCase(
    key: "hv.creator-thread", suite: HostedSuiteName.hypervisor,
    title: "creator-thread virtual CPU execution",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    var rows: [String] = []
    var failures: [String] = []
    guard let unit = hostedHVUnit(machine), let vm = hostedHVMachine(unit) else {
      return .failed(
        "the machine refused its virtual machine",
        rows: ["hypervisor-behavior\tcreator-thread\tcompleted-failed"])
    }
    let code: UInt64 = 0x10_0000
    let size = UInt64(HostedGuestInstruction.byteCount)
    let pages = HostedHVConformancePages(count: 1, pageBytes: vm.space.pageBytes)
    HostedGuestInstruction.assemble([.hypercall(7), .shutdown], into: pages.page(0))
    let mapped = vm.mapMemory(
      guest: code, host: pages.page(0), length: UInt64(pages.pageBytes),
      objectSize: UInt64(pages.pageBytes), permissions: 5)
    guard mapped, let cpu = vm.makeCPU(index: 0, present: false, count: 0, creator: 11),
      cpu.hardware.setProgramCounter(code)
    else {
      return .failed(
        "the guest could not be built",
        rows: ["hypervisor-behavior\tcreator-thread\tcompleted-failed"])
    }

    let wrong = machine.run(cpu: 0) { cpu.run(thread: 12) }
    let wrongThread = wrong.map { result -> Bool in
      if case .failure(.wrongThread) = result { return true }
      return false
    } ?? false
    let instructionsAfterWrongThread = cpu.hardware.instructionCount == 0
    let first = machine.run(cpu: 0) { cpu.run(thread: 11) }
    let hypercall = hostedHVExit(first)
    let hypercallExact = hypercall?.reason == .hypercall && hypercall?.hypercall?.kind == .hvc
      && hypercall?.hypercall?.immediate == 7
      && cpu.hardware.programCounter == code + size
    let second = machine.run(cpu: 0) { cpu.run(thread: 11) }
    let shutdownExact = hostedHVExit(second)?.reason == .shutdown

    let passed = wrongThread && instructionsAfterWrongThread && hypercallExact && shutdownExact
      && machine.frameFaultCount == 0
    if !wrongThread { failures.append("wrong-thread") }
    if !instructionsAfterWrongThread { failures.append("wrong-thread-executed") }
    if !hypercallExact { failures.append("hypercall-exit") }
    if !shutdownExact { failures.append("shutdown-exit") }
    rows.append("wrong-thread\t\(wrongThread ? "refused" : "entered")")
    rows.append("architectural-exits\t\(hypercallExact && shutdownExact ? "exact" : "wrong")")
    return hostedHVOutcome(
      behavior: "creator-thread", passed: passed, rows: rows,
      pass: "only the creator entered the real guest and exits preserved architecture evidence",
      failures: failures)
  }
}

/// `hv.map-protect-unmap`: production extent lifecycle drives real stage-two
/// mappings, write protection is observable as an exact MMIO exit and unmap
/// retires translation before reuse.
func makeHypervisorMapProtectUnmapCase() -> HostedCase {
  HostedCase(
    key: "hv.map-protect-unmap", suite: HostedSuiteName.hypervisor,
    title: "map write-protect and unmap through stage two",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    var rows: [String] = []
    var failures: [String] = []
    guard let unit = hostedHVUnit(machine), let vm = hostedHVMachine(unit) else {
      return .failed(
        "the machine refused its virtual machine",
        rows: ["hypervisor-behavior\tmap-protect-unmap\tcompleted-failed"])
    }
    let code: UInt64 = 0x10_0000
    let data: UInt64 = 0x80_0000
    let size = UInt64(HostedGuestInstruction.byteCount)
    let pages = HostedHVConformancePages(count: 2, pageBytes: vm.space.pageBytes)
    HostedGuestInstruction.assemble(
      [
        .move(register: 1, value: data), .move(register: 2, value: 0xabcd),
        .store(register: 2, base: 1, offset: 0, width: 8),
        .move(register: 2, value: 0x55), .store(register: 2, base: 1, offset: 8, width: 8),
        .load(register: 3, base: 1, offset: 0, width: 8), .shutdown,
      ], into: pages.page(0))
    let mapped = vm.mapMemory(
      guest: code, host: pages.page(0), length: UInt64(pages.pageBytes),
      objectSize: UInt64(2 * pages.pageBytes), permissions: 5)
      && vm.mapMemory(
        guest: data, host: pages.page(1), length: UInt64(pages.pageBytes),
        objectSize: UInt64(2 * pages.pageBytes), permissions: 3)
    guard mapped, let cpu = vm.makeCPU(index: 0, present: false, count: 0, creator: 11),
      cpu.hardware.setProgramCounter(code)
    else {
      return .failed(
        "the guest could not be built",
        rows: ["hypervisor-behavior\tmap-protect-unmap\tcompleted-failed"])
    }

    let first = machine.run(cpu: 0) { cpu.run(thread: 11) }
    let mappedExecution = hostedHVExit(first)?.reason == .shutdown
      && pages.word(1) == 0xabcd && pages.word(1, at: 8) == 0x55
      && cpu.hardware.register(3) == 0xabcd

    // Give the backing a value the trapped store does not carry. If the
    // access reaches memory the evidence changes; if protection works it is
    // exactly preserved.
    pages.page(1).storeBytes(of: UInt64(0xdead), as: UInt64.self)
    let trappedArmed = cpu.hardware.setProgramCounter(code) && vm.setWriteTrapped(guest: data, enabled: true)
    let trappedResult = machine.run(cpu: 0) { cpu.run(thread: 11) }
    let trapped = hostedHVExit(trappedResult)
    let trappedExact = trappedArmed && trapped?.reason == .mmio && trapped?.write == true
      && trapped?.address == data && trapped?.width == 8 && trapped?.data == 0xabcd
    let trappedWroteNothing = pages.word(1) == 0xdead

    let released = vm.setWriteTrapped(guest: data, enabled: false) && cpu.hardware.skipInstruction()
    let finished = machine.run(cpu: 0) { cpu.run(thread: 11) }
    let releaseExact = released && hostedHVExit(finished)?.reason == .shutdown
      && cpu.hardware.register(3) == 0xdead

    let mismatchedUnmapRefused = !vm.unmapMemory(guest: data, length: UInt64(pages.pageBytes / 2))
    let unmapped = mismatchedUnmapRefused
      && vm.unmapMemory(guest: data, length: UInt64(pages.pageBytes))
    let resetToLoad = cpu.hardware.setProgramCounter(code + 5 * size)
    let unmappedResult = machine.run(cpu: 0) { cpu.run(thread: 11) }
    let unmappedExit = hostedHVExit(unmappedResult)
    let unmappedExact = unmapped && resetToLoad && unmappedExit?.reason == .mmio
      && unmappedExit?.write == false && unmappedExit?.address == data
      && unmappedExit?.width == 8 && unmappedExit?.registerIndex == 3

    let passed = mappedExecution && trappedExact && trappedWroteNothing && releaseExact
      && unmappedExact && machine.frameFaultCount == 0
    if !mappedExecution { failures.append("mapped-execution") }
    if !trappedExact || !trappedWroteNothing { failures.append("write-trap") }
    if !releaseExact { failures.append("release") }
    if !unmappedExact { failures.append("unmap-shootdown") }
    rows.append("mapped-execution\t\(mappedExecution ? "exact" : "wrong")")
    rows.append("write-protection\t\(trappedExact && trappedWroteNothing ? "exact" : "wrong")")
    rows.append("retired-translation\t\(unmappedExact ? "exact" : "wrong")")
    return hostedHVOutcome(
      behavior: "map-protect-unmap", passed: passed, rows: rows,
      pass: "production extent lifecycle controlled real stage-two execution and retirement",
      failures: failures)
  }
}

/// `hv.dirty-log`: clearing a hardware dirty mark first invalidates cached
/// writable translations, so a later store cannot reuse a stale dirty-only
/// cache entry and vanish from the log.
func makeHypervisorDirtyLogCase() -> HostedCase {
  HostedCase(
    key: "hv.dirty-log", suite: HostedSuiteName.hypervisor,
    title: "clear dirty logging without losing writes",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    var failures: [String] = []
    guard let unit = hostedHVUnit(machine), let vm = hostedHVMachine(unit) else {
      return .failed(
        "the machine refused its virtual machine",
        rows: ["hypervisor-behavior\tdirty-log\tcompleted-failed"])
    }
    let code: UInt64 = 0x10_0000
    let data: UInt64 = 0x80_0000
    let pages = HostedHVConformancePages(count: 2, pageBytes: vm.space.pageBytes)
    HostedGuestInstruction.assemble(
      [
        .move(register: 1, value: data), .move(register: 2, value: 1),
        .store(register: 2, base: 1, offset: 0, width: 8), .shutdown,
      ], into: pages.page(0))
    let bitmap = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: 1)
    bitmap.initialize(repeating: 0)
    defer { bitmap.deallocate() }
    guard
      vm.mapMemory(
        guest: code, host: pages.page(0), length: UInt64(pages.pageBytes),
        objectSize: UInt64(2 * pages.pageBytes), permissions: 5),
      vm.mapMemory(
        guest: data, host: pages.page(1), length: UInt64(pages.pageBytes),
        objectSize: UInt64(2 * pages.pageBytes), permissions: 3),
      let cpu = vm.makeCPU(index: 0, present: false, count: 0, creator: 11),
      cpu.hardware.setProgramCounter(code)
    else {
      return .failed(
        "the guest could not be built",
        rows: ["hypervisor-behavior\tdirty-log\tcompleted-failed"])
    }

    let firstRun = machine.run(cpu: 0) { cpu.run(thread: 11) }
    let firstExact = hostedHVExit(firstRun)?.reason == .shutdown
      && vm.collectDirty(guest: data, pageCount: 1, clear: true, into: bitmap) == 1
      && bitmap[0] == 1
    bitmap[0] = 0
    let reentered = cpu.hardware.setProgramCounter(code)
    let secondRun = reentered ? machine.run(cpu: 0) { cpu.run(thread: 11) } : nil
    let secondExact = hostedHVExit(secondRun)?.reason == .shutdown
      && vm.collectDirty(guest: data, pageCount: 1, clear: true, into: bitmap) == 1
      && bitmap[0] == 1

    let passed = firstExact && secondExact && machine.frameFaultCount == 0
    if !firstExact { failures.append("initial-dirty") }
    if !secondExact { failures.append("rewrite-after-clear") }
    return hostedHVOutcome(
      behavior: "dirty-log", passed: passed,
      rows: [
        "initial-dirty\t\(firstExact ? "exact" : "wrong")",
        "rewrite-after-clear\t\(secondExact ? "exact" : "wrong")",
      ],
      pass: "dirty-log clearing invalidated cached translations before later writes",
      failures: failures)
  }
}

/// `hv.cancel-running`: production cancellation both latches outside a run
/// and kicks a guest already executing instructions.
func makeHypervisorCancelRunningCase() -> HostedCase {
  HostedCase(
    key: "hv.cancel-running", suite: HostedSuiteName.hypervisor,
    title: "cancel a running virtual CPU",
    cpuCount: 2
  ) { context in
    let machine = context.machine
    var rows: [String] = []
    var failures: [String] = []
    guard let unit = hostedHVUnit(machine), let vm = hostedHVMachine(unit) else {
      return .failed(
        "the machine refused its virtual machine",
        rows: ["hypervisor-behavior\tcancel-running\tcompleted-failed"])
    }
    let code: UInt64 = 0x10_0000
    let data: UInt64 = 0x80_0000
    let size = UInt64(HostedGuestInstruction.byteCount)
    let pages = HostedHVConformancePages(count: 2, pageBytes: vm.space.pageBytes)
    let loop = code + 2 * size
    HostedGuestInstruction.assemble(
      [
        .move(register: 1, value: data), .branch(to: loop),
        .load(register: 2, base: 1, offset: 0, width: 8),
        .add(register: 2, value: 1), .store(register: 2, base: 1, offset: 0, width: 8),
        .branch(to: loop),
      ], into: pages.page(0))
    let mapped = vm.mapMemory(
      guest: code, host: pages.page(0), length: UInt64(pages.pageBytes),
      objectSize: UInt64(2 * pages.pageBytes), permissions: 5)
      && vm.mapMemory(
        guest: data, host: pages.page(1), length: UInt64(pages.pageBytes),
        objectSize: UInt64(2 * pages.pageBytes), permissions: 3)
    guard mapped, let cpu = vm.makeCPU(index: 0, present: false, count: 0, creator: 11),
      cpu.hardware.setProgramCounter(code)
    else {
      return .failed(
        "the guest could not be built",
        rows: ["hypervisor-behavior\tcancel-running\tcompleted-failed"])
    }

    let latched = cpu.requestExit()
    let before = machine.run(cpu: 0) { cpu.run(thread: 11) }
    let latchedExact = latched && hostedHVExit(before)?.reason == .canceled
      && cpu.hardware.instructionCount == 0

    let entered = Atomic<UInt64>(0)
    let finished = Atomic<UInt64>(0)
    let canceled = Atomic<UInt64>(0)
    let worker = machine.start(cpu: 1) {
      entered.store(1, ordering: .releasing)
      if case .success(let record) = cpu.run(thread: 11), record.reason == .canceled {
        canceled.store(1, ordering: .releasing)
      }
      finished.store(1, ordering: .releasing)
    }
    var ran = false
    if worker != nil {
      let limit = Date().addingTimeInterval(2)
      while pages.word(1) == 0, Date() < limit { usleep(50) }
      ran = pages.word(1) != 0
      _ = cpu.requestExit()
      let end = Date().addingTimeInterval(2)
      while finished.load(ordering: .acquiring) == 0, Date() < end { usleep(50) }
      if finished.load(ordering: .acquiring) == 0 {
        cpu.hardware.requestExit()
        _ = machine.reset(.warm)
        _ = machine.powerOff()
      }
      worker?.join()
    }
    let runningCanceled = worker != nil && entered.load(ordering: .acquiring) == 1 && ran
      && canceled.load(ordering: .acquiring) == 1

    let passed = latchedExact && runningCanceled && machine.frameFaultCount == 0
    if !latchedExact { failures.append("latched-cancel") }
    if !runningCanceled { failures.append("running-cancel") }
    rows.append("latched-before-entry\t\(latchedExact ? "exact" : "wrong")")
    rows.append("running-kick\t\(runningCanceled ? "exact" : "wrong")")
    return hostedHVOutcome(
      behavior: "cancel-running", passed: passed, rows: rows,
      pass: "production request-exit latched before entry and kicked real running guest code",
      failures: failures)
  }
}

/// `hv.idle-interrupt`: production idle-aware run state blocks a waiting
/// guest outside the hardware, cancellation wakes that blocked creator
/// without an entry, and a pending injected interrupt re-enters.
func makeHypervisorIdleInterruptCase() -> HostedCase {
  HostedCase(
    key: "hv.idle-interrupt", suite: HostedSuiteName.hypervisor,
    title: "block and wake a waiting virtual CPU",
    cpuCount: 2
  ) { context in
    let machine = context.machine
    var failures: [String] = []
    guard let unit = hostedHVUnit(machine), let vm = hostedHVMachine(unit) else {
      return .failed(
        "the machine refused its virtual machine",
        rows: ["hypervisor-behavior\tidle-interrupt\tcompleted-failed"])
    }
    let code: UInt64 = 0x10_0000
    let pages = HostedHVConformancePages(count: 2, pageBytes: vm.space.pageBytes)
    HostedGuestInstruction.assemble([.waitForInterrupt, .shutdown], into: pages.page(0))
    guard
      vm.mapMemory(
        guest: code, host: pages.page(0), length: UInt64(pages.pageBytes),
        objectSize: UInt64(2 * pages.pageBytes), permissions: 5),
      let cpu = vm.makeCPU(index: 0, present: false, count: 0, creator: 11),
      cpu.hardware.setProgramCounter(code)
    else {
      return .failed(
        "the guest could not be built",
        rows: ["hypervisor-behavior\tidle-interrupt\tcompleted-failed"])
    }

    let first = machine.run(cpu: 0) { cpu.run(thread: 11) }
    let waitExact = hostedHVExit(first)?.reason == .wait
    let instructionsAtWait = cpu.hardware.instructionCount

    let canceled = Atomic<UInt64>(0)
    let firstFinished = Atomic<UInt64>(0)
    let firstWorker = machine.start(cpu: 1) {
      if case .success(let record) = cpu.run(thread: 11), record.reason == .canceled {
        canceled.store(1, ordering: .releasing)
      }
      firstFinished.store(1, ordering: .releasing)
    }
    var sawBlocked = false
    if firstWorker != nil {
      let limit = Date().addingTimeInterval(2)
      while !cpu.isCreatorBlockedForInterrupt, Date() < limit { usleep(50) }
      sawBlocked = cpu.isCreatorBlockedForInterrupt
      _ = cpu.requestExit()
      let end = Date().addingTimeInterval(2)
      while firstFinished.load(ordering: .acquiring) == 0, Date() < end { usleep(50) }
      if firstFinished.load(ordering: .acquiring) == 0 {
        cpu.hardware.requestExit()
        _ = machine.reset(.warm)
        _ = machine.powerOff()
      }
      firstWorker?.join()
    }
    let blockedCancelExact = waitExact && sawBlocked
      && canceled.load(ordering: .acquiring) == 1
      && cpu.hardware.instructionCount == instructionsAtWait

    let entered = Atomic<UInt64>(0)
    let secondWorker = machine.start(cpu: 1) {
      if case .success(let record) = cpu.run(thread: 11), record.reason == .shutdown {
        entered.store(1, ordering: .releasing)
      } else {
        entered.store(2, ordering: .releasing)
      }
    }
    var sawSecondBlocked = false
    var injected = false
    var arrivalWake = false
    if secondWorker != nil {
      let blockedLimit = Date().addingTimeInterval(2)
      while !cpu.isCreatorBlockedForInterrupt, Date() < blockedLimit { usleep(50) }
      sawSecondBlocked = cpu.isCreatorBlockedForInterrupt
      injected = cpu.injectArmInterrupt(33, priority: 0x80)
      arrivalWake = cpu.interruptArrived()
      let limit = Date().addingTimeInterval(2)
      while entered.load(ordering: .acquiring) == 0, Date() < limit { usleep(50) }
      if entered.load(ordering: .acquiring) == 0 { _ = cpu.requestExit() }
      secondWorker?.join()
    }
    let pendingEntryExact = sawSecondBlocked && injected && arrivalWake
      && entered.load(ordering: .acquiring) == 1

    let passed = waitExact && blockedCancelExact && pendingEntryExact && machine.frameFaultCount == 0
    if !waitExact { failures.append("wait-exit") }
    if !blockedCancelExact { failures.append("blocked-cancel") }
    if !pendingEntryExact { failures.append("pending-entry") }
    return hostedHVOutcome(
      behavior: "idle-interrupt", passed: passed,
      rows: [
        "wait-exit\t\(waitExact ? "exact" : "wrong")",
        "blocked-cancel\t\(blockedCancelExact ? "exact" : "wrong")",
        "pending-entry\t\(pendingEntryExact ? "exact" : "wrong")",
      ],
      pass: "production idle-aware state blocked, woke and re-entered the waiting guest",
      failures: failures)
  }
}

/// `hv.interrupt-injection`: production aarch64 list-register injection
/// selects real machine list registers, while direct-injection files remain
/// hardware objects attached to the stopped vCPU.
func makeHypervisorInterruptInjectionCase() -> HostedCase {
  HostedCase(
    key: "hv.interrupt-injection", suite: HostedSuiteName.hypervisor,
    title: "inject virtual interrupts",
    cpuCount: 1
  ) { context in
    let machine = context.machine
    var failures: [String] = []
    guard let unit = hostedHVUnit(machine), let vm = hostedHVMachine(unit),
      let cpu = vm.makeCPU(index: 0, present: false, count: 0, creator: 11)
    else {
      return .failed(
        "the machine refused its virtual CPU",
        rows: ["hypervisor-behavior\tinterrupt-injection\tcompleted-failed"])
    }

    let specialRefused = !cpu.injectArmInterrupt(1020, priority: 0x80)
    var filled = specialRefused
    for interrupt in [UInt32(33), 34, 35, 36] {
      filled = filled && cpu.injectArmInterrupt(interrupt, priority: 0x80)
    }
    let bankExact = filled && cpu.hardware.listRegister(0) == .pending(33)
      && cpu.hardware.listRegister(3) == .pending(36)
      && !cpu.injectArmInterrupt(37, priority: 0x80)

    let file = vm.makeInterruptFile(interruptCount: 128)
    let directExact = file != nil && cpu.attachInterruptFile(file) && file?.post(40) == true
      && file?.nextPending() == 40 && cpu.attachInterruptFile(nil)

    let passed = bankExact && directExact && machine.frameFaultCount == 0
    if !specialRefused { failures.append("special-intid") }
    if !bankExact { failures.append("list-register") }
    if !directExact { failures.append("direct-file") }
    return hostedHVOutcome(
      behavior: "interrupt-injection", passed: passed,
      rows: [
        "special-intid\t\(specialRefused ? "refused" : "accepted")",
        "list-bank\t\(bankExact ? "exact" : "wrong")",
        "direct-file\t\(directExact ? "exact" : "wrong")",
      ],
      pass: "production interrupt injection controlled real machine list registers and files",
      failures: failures)
  }
}
