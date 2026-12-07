import TarwinArchRv64
import Testing

/// A deterministic DBTR firmware model for host tests. It implements the wire
/// effects a test explicitly installs rather than silently pretending firmware
/// accepts every operation.
private final class DebugTriggerFirmware {
  var available = true
  var triggerCount: UInt64 = 16
  var supportsBreakpoints = true
  var supportsNAPOT = true
  var supportsSteps = true
  var installImplementation: ((UInt64) -> RvSBIReturn)?
  var updateImplementation: ((UInt64) -> RvSBIReturn)?
  var readImplementation: ((UInt64, UInt64) -> RvSBIReturn)?
  var uninstallError: Int64 = 0
  var calls: [(function: UInt32, a0: UInt64, a1: UInt64)] = []

  func call(functionID: UInt32, arguments: Rv64SBIArguments) -> RvSBIReturn {
    calls.append((functionID, arguments.a0, arguments.a1))
    switch functionID {
    case Rv64DebugTriggerABI.numberOfTriggersFunction:
      if arguments.a0 == 0 { return RvSBIReturn(error: 0, value: Int64(triggerCount)) }
      if arguments.a0 == Rv64DebugTriggerProgram.breakpointDiscoveryControl {
        return RvSBIReturn(error: 0, value: supportsBreakpoints ? Int64(triggerCount) : 0)
      }
      if arguments.a0 == Rv64DebugTriggerProgram.napotWatchDiscoveryControl {
        return RvSBIReturn(error: 0, value: supportsNAPOT ? Int64(triggerCount) : 0)
      }
      if arguments.a0 == Rv64DebugTriggerProgram.step.tdata1 {
        return RvSBIReturn(error: 0, value: supportsSteps ? 1 : 0)
      }
      return RvSBIReturn(error: 0, value: 0)
    case Rv64DebugTriggerABI.installTriggersFunction:
      return installImplementation?(arguments.a0) ?? RvSBIReturn(error: -2, value: 0)
    case Rv64DebugTriggerABI.updateTriggersFunction:
      return updateImplementation?(arguments.a0) ?? RvSBIReturn(error: -2, value: 0)
    case Rv64DebugTriggerABI.readTriggersFunction:
      return readImplementation?(arguments.a0, arguments.a1) ?? RvSBIReturn(error: -2, value: 0)
    case Rv64DebugTriggerABI.uninstallTriggersFunction:
      return RvSBIReturn(error: uninstallError, value: 0)
    case Rv64DebugTriggerABI.enableTriggersFunction,
      Rv64DebugTriggerABI.disableTriggersFunction,
      Rv64DebugTriggerABI.setSharedMemoryFunction:
      return RvSBIReturn(error: 0, value: 0)
    default:
      return RvSBIReturn(error: -2, value: 0)
    }
  }
}

private struct DebugTriggerTransport: Rv64SBITransport {
  let firmware: DebugTriggerFirmware

  mutating func probeExtension(_ extensionID: UInt32) -> Bool {
    extensionID == Rv64DebugTriggerABI.extensionID && firmware.available
  }

  mutating func call(
    extensionID: UInt32, functionID: UInt32, arguments: Rv64SBIArguments
  ) -> RvSBIReturn {
    guard extensionID == Rv64DebugTriggerABI.extensionID else {
      return RvSBIReturn(error: -2, value: 0)
    }
    return firmware.call(functionID: functionID, arguments: arguments)
  }
}

private func kernelAddress(_ offset: UInt64) -> UInt64 {
  rvKernelHalfBase(sv57: false) + offset
}

@Test func rv64DebugTriggerProgramsAreKernelOnlyAndStrictlyValidated() {
  let pc = kernelAddress(0x2000)
  let breakpoint = Rv64KernelBreakpoint(address: pc)
  #expect(breakpoint != nil)
  #expect(Rv64KernelBreakpoint(address: pc + 1) == nil)
  #expect(Rv64KernelBreakpoint(address: 0x2000) == nil)
  #expect(Rv64KernelBreakpoint(address: 0xff00_0000_0000_2000, sv57: false) == nil)
  #expect(Rv64KernelBreakpoint(address: 0xff00_0000_0000_2000, sv57: true) != nil)

  guard let breakpoint else { return }
  #expect(breakpoint.matches(programCounter: pc))
  #expect(!breakpoint.matches(programCounter: pc + 2))
  #expect(breakpoint.program.tdata2 == pc)
  #expect(
    Rv64DebugTriggerProgram(
      tdata1: breakpoint.program.tdata1,
      tdata2: breakpoint.program.tdata2,
      tdata3: breakpoint.program.tdata3) == breakpoint.program)

  // Privilege escape, chaining, native nonzero actions, data-value matching,
  // machine-mode ownership and reserved control bits are not normalized into
  // kernel-debug state.
  #expect(Rv64DebugTriggerProgram(tdata1: breakpoint.program.tdata1 | (1 << 6), tdata2: pc, tdata3: 0) == nil)
  #expect(Rv64DebugTriggerProgram(tdata1: breakpoint.program.tdata1 | (1 << 3), tdata2: pc, tdata3: 0) == nil)
  #expect(Rv64DebugTriggerProgram(tdata1: breakpoint.program.tdata1 | (1 << 11), tdata2: pc, tdata3: 0) == nil)
  #expect(Rv64DebugTriggerProgram(tdata1: breakpoint.program.tdata1 | (1 << 12), tdata2: pc, tdata3: 0) == nil)
  #expect(Rv64DebugTriggerProgram(tdata1: breakpoint.program.tdata1 | (1 << 21), tdata2: pc, tdata3: 0) == nil)
  #expect(Rv64DebugTriggerProgram(tdata1: breakpoint.program.tdata1 | (1 << 30), tdata2: pc, tdata3: 0) == nil)
  #expect(Rv64DebugTriggerProgram(tdata1: breakpoint.program.tdata1, tdata2: pc, tdata3: 1) == nil)
  #expect(Rv64DebugTriggerProgram(tdata1: breakpoint.program.tdata1 | (1 << 59), tdata2: pc, tdata3: 0) == nil)
  #expect(Rv64DebugTriggerProgram(tdata1: breakpoint.program.tdata1 | (1 << 22), tdata2: pc, tdata3: 0) == nil)
  #expect(
    Rv64DebugTriggerProgram(
      tdata1: breakpoint.program.tdata1 | (1 << 22), tdata2: pc, tdata3: 0,
      allowHitEvidence: true) != nil)

  #expect(Rv64DebugTriggerProgram.step.tdata1 >> 60 == Rv64DebugTriggerType.icount.rawValue)
  #expect(Rv64DebugTriggerProgram(tdata1: Rv64DebugTriggerProgram.step.tdata1, tdata2: 0, tdata3: 0) != nil)
  #expect(Rv64DebugTriggerProgram(tdata1: Rv64DebugTriggerProgram.step.tdata1 | (1 << 24), tdata2: 0, tdata3: 0) == nil)
  #expect(
    Rv64DebugTriggerProgram(
      tdata1: Rv64DebugTriggerProgram.step.tdata1 | (1 << 24),
      tdata2: 0, tdata3: 0, allowHitEvidence: true) != nil)
  #expect(
    Rv64DebugTriggerProgram(
      tdata1: (Rv64DebugTriggerProgram.step.tdata1 & ~(UInt64(0x3fff) << 10)) | (1 << 24),
      tdata2: 0, tdata3: 0, allowHitEvidence: true) != nil)
  #expect(
    Rv64DebugTriggerProgram(
      tdata1: (Rv64DebugTriggerProgram.step.tdata1 & ~(UInt64(0x3fff) << 10)) | (UInt64(2) << 10),
      tdata2: 0, tdata3: 0, allowHitEvidence: true) == nil)
}

@Test func rv64DebugWatchpointsValidateCanonicalRangesAndModelOverlap() {
  let base = kernelAddress(0x4000)
  #expect(Rv64KernelWatchpoint(address: base, length: 0, access: .any) == nil)
  #expect(Rv64KernelWatchpoint(address: base, length: 3, access: .any) == nil)
  #expect(Rv64KernelWatchpoint(address: base + 4, length: 8, access: .any) == nil)
  #expect(Rv64KernelWatchpoint(address: 0x4000, length: 8, access: .any) == nil)
  #expect(Rv64KernelWatchpoint(address: base, length: UInt64(1) << 63, access: .any) == nil)

  guard let byte = Rv64KernelWatchpoint(address: base + 1, length: 1, access: .load),
    let range = Rv64KernelWatchpoint(address: base, length: 8, access: .store)
  else { return }

  #expect(!byte.usesNAPOT)
  #expect(byte.value == base + 1)
  #expect(range.usesNAPOT)
  #expect(range.value == base + 3)
  #expect(range.program.tdata2 == range.value)
  #expect(Rv64DebugTriggerProgram(tdata1: range.program.tdata1, tdata2: range.value, tdata3: 0) != nil)

  #expect(!range.matches(accessAddress: base - 4, bytes: 4, isStore: true))
  #expect(range.matches(accessAddress: base - 4, bytes: 5, isStore: true))
  #expect(range.matches(accessAddress: base + 7, bytes: 1, isStore: true))
  #expect(range.matches(accessAddress: base, bytes: 8, isStore: true))
  #expect(!range.matches(accessAddress: base + 8, bytes: 1, isStore: true))
  #expect(!range.matches(accessAddress: base, bytes: 8, isStore: false))
  #expect(byte.matches(accessAddress: base, bytes: 2, isStore: false))
  #expect(!byte.matches(accessAddress: base + 2, bytes: 1, isStore: false))
}

@Test func rv64DebugTriggerRecordsUseTheFirmwareWireOrder() {
  let program = Rv64DebugTriggerProgram(
    tdata1: Rv64DebugTriggerProgram.breakpointDiscoveryControl,
    tdata2: 0x1122_3344_5566_7788, tdata3: 0)!
  var bytes = [UInt8](repeating: 0xff, count: Rv64DebugTriggerABI.recordBytes)
  bytes.withUnsafeMutableBytes { memory in
    #expect(unsafe rv64DebugTriggerWriteInstallRecord(program, ordinal: 0, into: memory))
    #expect(memory[8] == UInt8(truncatingIfNeeded: program.tdata1))
    #expect(memory[16] == 0x88)
    #expect(memory[17] == 0x77)
    #expect(memory[23] == 0x11)
    #expect(rv64DebugTriggerReadRecord(ordinal: 0, from: UnsafeRawBufferPointer(memory)) != nil)
    if let record = rv64DebugTriggerReadRecord(ordinal: 0, from: UnsafeRawBufferPointer(memory)) {
      #expect(record.word0 == 0)
      #expect(record.tdata1 == program.tdata1)
      #expect(record.tdata2 == program.tdata2)
      #expect(record.tdata3 == 0)
    }
  }

  bytes.withUnsafeMutableBytes { memory in
    #expect(unsafe rv64DebugTriggerWriteUpdateRecord(logicalIndex: 9, program: program, ordinal: 0, into: memory))
    if let record = rv64DebugTriggerReadRecord(ordinal: 0, from: UnsafeRawBufferPointer(memory)) {
      #expect(record.word0 == 9)
      #expect(record.tdata2 == program.tdata2)
    }
  }

  var short = [UInt8](repeating: 0, count: Rv64DebugTriggerABI.recordBytes - 1)
  short.withUnsafeMutableBytes { memory in
    #expect(unsafe rv64DebugTriggerWriteInstallRecord(program, ordinal: 0, into: memory) == false)
  }
}

@Test func rv64DebugTriggerEvidenceIntersectsPerHartResources() {
  guard let hartA = Rv64DebugTriggerHartEvidence(
    triggerCount: 12, breakpointCapableCount: 10, napotWatchCapableCount: 8,
    stepCapableCount: 2),
    let hartB = Rv64DebugTriggerHartEvidence(
      triggerCount: 5, breakpointCapableCount: 4, napotWatchCapableCount: 0,
      stepCapableCount: 1)
  else { return }

  var machine = Rv64DebugTriggerProcessorSetEvidence()
  #expect(!machine.supportsKernelDebug)
  machine.insert(hartA)
  #expect(machine.supportsKernelDebug)
  #expect(machine.sessionCapacity == hartA.sessionCapacity)
  machine.insert(hartB)
  #expect(machine.hartCount == 2)
  #expect(machine.minimumTriggerCount == 5)
  #expect(machine.minimumBreakpointCapableCount == 4)
  #expect(machine.minimumStepCapableCount == 1)
  #expect(machine.supportsKernelDebug)
  #expect(!machine.supportsNAPOTWatchpoints)
  #expect(machine.sessionCapacity == Int(hartB.triggerCount - 1))

  #expect(
    Rv64DebugTriggerHartEvidence(
      triggerCount: 2, breakpointCapableCount: 3, napotWatchCapableCount: 0,
      stepCapableCount: 0) == nil)
  #expect(
    Rv64DebugTriggerHartEvidence(
      triggerCount: 0, breakpointCapableCount: 0, napotWatchCapableCount: 0,
      stepCapableCount: 0) == nil)
}

@Test func rv64DebugTriggerProbeUsesExactFirmwareEvidence() {
  let firmware = DebugTriggerFirmware()
  var transport = DebugTriggerTransport(firmware: firmware)
  let evidence = rv64ProbeDebugTriggerHart(machine: &transport)
  #expect(evidence != nil)
  #expect(evidence?.triggerCount == firmware.triggerCount)
  #expect(evidence?.breakpointCapableCount == firmware.triggerCount)
  #expect(evidence?.stepCapableCount == 1)

  firmware.supportsSteps = false
  var steppedOut = DebugTriggerTransport(firmware: firmware)
  #expect(rv64ProbeDebugTriggerHart(machine: &steppedOut)?.stepCapableCount == 0)

  firmware.available = false
  var absent = DebugTriggerTransport(firmware: firmware)
  #expect(rv64ProbeDebugTriggerHart(machine: &absent) == nil)
}

@Test func rv64KernelDebugSetOwnsSlotsWithDuplicateAndCapacitySemantics() {
  guard var set = Rv64KernelDebugSet(capacity: Rv64KernelDebugSet.slotCapacity) else { return }
  let base = kernelAddress(0x8000)
  for index in 0..<Rv64KernelDebugSet.slotCapacity {
    guard let breakpoint = Rv64KernelBreakpoint(address: base + UInt64(index * 4)) else { return }
    let inserted = set.insert(breakpoint)
    let duplicateInserted = set.insert(breakpoint)
    #expect(inserted)
    #expect(duplicateInserted)
    #expect(set.matchCount == index + 1)
  }
  let steppingWhenFull = set.setStepping(true)
  #expect(!steppingWhenFull)

  guard let first = Rv64KernelBreakpoint(address: base),
    let replacement = Rv64KernelBreakpoint(address: base + 0x100)
  else { return }
  let absentRemove = set.remove(replacement)
  let firstRemove = set.remove(first)
  let repeatedRemove = set.remove(first)
  #expect(!absentRemove)
  #expect(firstRemove)
  #expect(!repeatedRemove)
  let steppingAfterRemove = set.setStepping(true)
  #expect(steppingAfterRemove)
  #expect(set.programCount == Rv64KernelDebugSet.slotCapacity)
  #expect(set.program(ordinal: Rv64KernelDebugSet.slotCapacity - 1) == .step)
  #expect(set.program(ordinal: Rv64KernelDebugSet.slotCapacity) == nil)
}

@Test func rv64DebugTriggerInstallationPublishesAndRetiresExactOwnership() {
  let firmware = DebugTriggerFirmware()
  var transport = DebugTriggerTransport(firmware: firmware)
  let pc = kernelAddress(0x9000)
  let data = kernelAddress(0xc000)
  guard let breakpoint = Rv64KernelBreakpoint(address: pc),
    let watchpoint = Rv64KernelWatchpoint(address: data, length: 8, access: .any),
    var set = Rv64KernelDebugSet(capacity: 4)
  else { return }
  let breakpointInserted = set.insert(breakpoint)
  let watchpointInserted = set.insert(watchpoint)
  let steppingInserted = set.setStepping(true)
  #expect(breakpointInserted)
  #expect(watchpointInserted)
  #expect(steppingInserted)

  var bytes = [UInt8](repeating: 0, count: Rv64DebugTriggerABI.recordBytes * 4)
  let outcome = bytes.withUnsafeMutableBytes { memory in
    firmware.installImplementation = { count in
      #expect(count == 3)
      for ordinal in 0..<Int(count) {
        memory.baseAddress?.storeBytes(
        of: UInt64(9 - ordinal * 3).littleEndian,
        toByteOffset: ordinal * Rv64DebugTriggerABI.recordBytes, as: UInt64.self)
      }
      return RvSBIReturn(error: 0, value: 0)
    }
    return unsafe rv64DebugTriggerInstall(
      set, triggerCount: firmware.triggerCount, sharedMemory: memory,
      machine: &transport)
  }

  guard case .installed(var installation) = outcome else {
    Issue.record("firmware model refused a valid installation")
    return
  }
  #expect(installation.count == 3)
  #expect(installation.logicalIndex(ordinal: 0) == 9)
  #expect(installation.logicalIndex(ordinal: 1) == 6)
  #expect(installation.logicalIndex(ordinal: 2) == 3)
  #expect(installation.program(ordinal: 0) == breakpoint.program)
  #expect(installation.program(ordinal: 1) == watchpoint.program)
  #expect(installation.program(ordinal: 2) == .step)

  let disabled = installation.disable(machine: &transport)
  let enabled = installation.enable(machine: &transport)
  let uninstalled = installation.uninstall(machine: &transport)
  #expect(disabled == .success)
  #expect(enabled == .success)
  #expect(uninstalled == .success)
  #expect(installation.fullyUninstalled)
  #expect(installation.logicalIndex(ordinal: 0) == nil)

  let installCalls = firmware.calls.filter { $0.function == Rv64DebugTriggerABI.installTriggersFunction }
  let uninstallCalls = firmware.calls.filter { $0.function == Rv64DebugTriggerABI.uninstallTriggersFunction }
  #expect(installCalls.count == 1)
  #expect(installCalls.first?.a0 == 3)
  #expect(uninstallCalls.count == 3)
  #expect(uninstallCalls.allSatisfy { $0.a1 == 1 })
}

@Test func rv64DebugTriggerInstallFailureUninstallsPartialFirmwareOwnership() {
  let firmware = DebugTriggerFirmware()
  var transport = DebugTriggerTransport(firmware: firmware)
  guard let breakpoint = Rv64KernelBreakpoint(address: kernelAddress(0xa000)),
    var set = Rv64KernelDebugSet(capacity: 2)
  else { return }
  let breakpointInserted = set.insert(breakpoint)
  let steppingInserted = set.setStepping(true)
  #expect(breakpointInserted)
  #expect(steppingInserted)

  var bytes = [UInt8](repeating: 0, count: Rv64DebugTriggerABI.recordBytes * 2)
  let outcome = bytes.withUnsafeMutableBytes { memory in
    firmware.installImplementation = { _ in
      memory.baseAddress?.storeBytes(of: UInt64(7).littleEndian, toByteOffset: 0, as: UInt64.self)
      return RvSBIReturn(error: -3, value: 1)
    }
    return unsafe rv64DebugTriggerInstall(
      set, triggerCount: firmware.triggerCount, sharedMemory: memory,
      machine: &transport)
  }

  guard case .refused(let failure, let failingRecord) = outcome else {
    Issue.record("a partial installation was not closed")
    return
  }
  #expect(failure == .error(.invalidParameter))
  #expect(failingRecord == 1)
  let cleanup = firmware.calls.filter { $0.function == Rv64DebugTriggerABI.uninstallTriggersFunction }
  #expect(cleanup.count == 1)
  #expect(cleanup.first?.a0 == 7)
  #expect(cleanup.first?.a1 == 1)
}



@Test func rv64DebugTriggerPublicationStaysFixedAtArchitecturalSessionCeiling() {
  let firmware = DebugTriggerFirmware()
  firmware.triggerCount = 17
  var transport = DebugTriggerTransport(firmware: firmware)
  guard var set = Rv64KernelDebugSet(capacity: Rv64KernelDebugSet.slotCapacity) else { return }
  let base = kernelAddress(0x1_0000)
  for index in 0..<(Rv64KernelDebugSet.slotCapacity - 1) {
    guard let breakpoint = Rv64KernelBreakpoint(address: base + UInt64(index * 4)) else { return }
    let inserted = set.insert(breakpoint)
    #expect(inserted)
  }
  let steppingInserted = set.setStepping(true)
  #expect(steppingInserted)
  #expect(set.programCount == Rv64KernelDebugSet.slotCapacity)
  if let duplicate = Rv64KernelBreakpoint(address: base) {
    let duplicateInserted = set.insert(duplicate)
    #expect(duplicateInserted)
    #expect(set.programCount == Rv64KernelDebugSet.slotCapacity)
  }

  var bytes = [UInt8](
    repeating: 0, count: Rv64DebugTriggerABI.recordBytes * Rv64KernelDebugSet.slotCapacity)
  let outcome = bytes.withUnsafeMutableBytes { memory in
    firmware.installImplementation = { count in
      for ordinal in 0..<Int(count) {
        memory.baseAddress?.storeBytes(
          of: UInt64(15 - ordinal).littleEndian,
          toByteOffset: ordinal * Rv64DebugTriggerABI.recordBytes,
          as: UInt64.self)
      }
      return RvSBIReturn(error: 0, value: 0)
    }
    return unsafe rv64DebugTriggerInstall(
      set, triggerCount: firmware.triggerCount, sharedMemory: memory,
      machine: &transport)
  }
  guard case .installed(let installation) = outcome else {
    Issue.record("architectural-ceiling installation failed")
    return
  }
  #expect(installation.count == Rv64KernelDebugSet.slotCapacity)
  #expect(installation.activeCount == Rv64KernelDebugSet.slotCapacity)
  #expect(installation.program(ordinal: Rv64KernelDebugSet.slotCapacity - 1) == .step)
  let installs = firmware.calls.filter { $0.function == Rv64DebugTriggerABI.installTriggersFunction }
  #expect(installs.count == 1)
  #expect(installs.first?.a0 == UInt64(Rv64KernelDebugSet.slotCapacity))
}

@Test func rv64DebugTriggerMalformedSuccessDoesNotInventOwnership() {
  let firmware = DebugTriggerFirmware()
  var transport = DebugTriggerTransport(firmware: firmware)
  guard let breakpoint = Rv64KernelBreakpoint(address: kernelAddress(0xb000)),
    var set = Rv64KernelDebugSet(capacity: 2)
  else { return }
  let breakpointInserted = set.insert(breakpoint)
  let steppingInserted = set.setStepping(true)
  #expect(breakpointInserted)
  #expect(steppingInserted)

  var bytes = [UInt8](repeating: 0, count: Rv64DebugTriggerABI.recordBytes * 2)
  let outcome = bytes.withUnsafeMutableBytes { memory in
    firmware.installImplementation = { count in
      for ordinal in 0..<Int(count) {
        memory.baseAddress?.storeBytes(
          of: UInt64(4).littleEndian,
          toByteOffset: ordinal * Rv64DebugTriggerABI.recordBytes,
          as: UInt64.self)
      }
      return RvSBIReturn(error: 0, value: 0)
    }
    return unsafe rv64DebugTriggerInstall(
      set, triggerCount: firmware.triggerCount, sharedMemory: memory,
      machine: &transport)
  }
  #expect(outcome == .malformedSuccess)
  #expect(firmware.calls.allSatisfy { $0.function != Rv64DebugTriggerABI.uninstallTriggersFunction })
}

@Test func rv64DebugTriggerReadbackSeparatesHitEvidenceAndClearHitsUsesUpdate() {
  let firmware = DebugTriggerFirmware()
  var transport = DebugTriggerTransport(firmware: firmware)
  guard let breakpoint = Rv64KernelBreakpoint(address: kernelAddress(0xd000)),
    var set = Rv64KernelDebugSet(capacity: 2)
  else { return }
  let breakpointInserted = set.insert(breakpoint)
  #expect(breakpointInserted)

  var bytes = [UInt8](repeating: 0, count: Rv64DebugTriggerABI.recordBytes * 2)
  let outcome = bytes.withUnsafeMutableBytes { memory in
    firmware.installImplementation = { _ in
      memory.baseAddress?.storeBytes(of: UInt64(3).littleEndian, toByteOffset: 0, as: UInt64.self)
      return RvSBIReturn(error: 0, value: 0)
    }
    return unsafe rv64DebugTriggerInstall(
      set, triggerCount: firmware.triggerCount, sharedMemory: memory,
      machine: &transport)
  }
  guard case .installed(var installation) = outcome else {
    Issue.record("readback test installation failed")
    return
  }

  let observed = bytes.withUnsafeMutableBytes { memory -> Rv64DebugTriggerSnapshot? in
    firmware.readImplementation = { base, count in
      #expect(base == 3)
      #expect(count == 1)
      guard let pointer = memory.baseAddress else { return RvSBIReturn(error: -1, value: 0) }
      pointer.storeBytes(of: UInt64(1 | 4).littleEndian, toByteOffset: 0, as: UInt64.self)
      pointer.storeBytes(
        of: (breakpoint.program.tdata1 | (1 << 22)).littleEndian,
        toByteOffset: 8, as: UInt64.self)
      pointer.storeBytes(of: breakpoint.program.tdata2.littleEndian, toByteOffset: 16, as: UInt64.self)
      pointer.storeBytes(of: UInt64(0), toByteOffset: 24, as: UInt64.self)
      return RvSBIReturn(error: 0, value: 0)
    }
    return unsafe rv64DebugTriggerReadOne(
      installation: installation, ordinal: 0, sharedMemory: memory,
      machine: &transport)
  }
  #expect(observed?.logicalIndex == 3)
  #expect(observed?.hit == .beforeInstruction(uncertain: false))
  #expect(observed?.state.hasKernelPrivilegeState == true)
  #expect(observed?.program.sameConfiguration(as: breakpoint.program) == true)

  let clearOutcome = bytes.withUnsafeMutableBytes { memory in
    firmware.updateImplementation = { count in
      #expect(count == 1)
      if let record = rv64DebugTriggerReadRecord(ordinal: 0, from: UnsafeRawBufferPointer(memory)) {
        #expect(record.word0 == 3)
        #expect(record.tdata1 == breakpoint.program.tdata1)
        #expect(record.tdata2 == breakpoint.program.tdata2)
      }
      return RvSBIReturn(error: 0, value: 0)
    }
    return unsafe installation.clearHits(sharedMemory: memory, machine: &transport)
  }
  #expect(clearOutcome == .success)
}


@Test func rv64DebugTriggerRollbackEvidenceAlsoClosesPartialInstallOwnership() {
  let firmware = DebugTriggerFirmware()
  firmware.uninstallError = Rv64SBIError.invalidParameter.rawValue
  var transport = DebugTriggerTransport(firmware: firmware)
  guard let breakpoint = Rv64KernelBreakpoint(address: kernelAddress(0xe000)),
    var set = Rv64KernelDebugSet(capacity: 2)
  else { return }
  let breakpointInserted = set.insert(breakpoint)
  let steppingInserted = set.setStepping(true)
  #expect(breakpointInserted)
  #expect(steppingInserted)

  var bytes = [UInt8](repeating: 0, count: Rv64DebugTriggerABI.recordBytes * 2)
  let outcome = bytes.withUnsafeMutableBytes { memory in
    firmware.installImplementation = { _ in
      memory.baseAddress?.storeBytes(of: UInt64(7).littleEndian, toByteOffset: 0, as: UInt64.self)
      return RvSBIReturn(error: -1, value: 1)
    }
    return unsafe rv64DebugTriggerInstall(
      set, triggerCount: firmware.triggerCount, sharedMemory: memory,
      machine: &transport)
  }
  guard case .refused(let failure, let failingRecord) = outcome else {
    Issue.record("rollback evidence was treated as uncertain ownership")
    return
  }
  #expect(failure == .error(.failed))
  #expect(failingRecord == 1)
}

@Test func rv64DebugTriggerHitEvidenceAndSharedMemoryValidation() {
  let base = Rv64DebugTriggerProgram.breakpointDiscoveryControl
  #expect(Rv64DebugTriggerHit(tdata1: base) == .none)
  #expect(Rv64DebugTriggerHit(tdata1: base | (1 << 22)) == .beforeInstruction(uncertain: false))
  #expect(Rv64DebugTriggerHit(tdata1: base | (1 << 25)) == .afterInstruction(uncertain: false))
  #expect(Rv64DebugTriggerHit(tdata1: base | (1 << 22) | (1 << 25) | (1 << 26)) == .immediatelyAfterInstruction(uncertain: true))
  #expect(Rv64DebugTriggerHit(tdata1: Rv64DebugTriggerProgram.step.tdata1 | (1 << 8)) == .icountPending)
  #expect(Rv64DebugTriggerHit(tdata1: Rv64DebugTriggerProgram.step.tdata1 | (1 << 24)) == .icountHit)

  #expect(rv64DebugTriggerSharedMemoryOperands(physicalBase: 0x1000, triggerCount: 0) == nil)
  #expect(rv64DebugTriggerSharedMemoryOperands(physicalBase: 0x1004, triggerCount: 1) == nil)
  #expect(rv64DebugTriggerSharedMemoryOperands(physicalBase: 0x1000, triggerCount: 1) != nil)
  #expect(rv64DebugTriggerSharedMemoryOperands(physicalBase: UInt64.max - 15, triggerCount: 1) == nil)
  let disabled = rv64DebugTriggerDisabledSharedMemoryOperands()
  #expect(disabled.low == UInt64.max && disabled.high == UInt64.max)

  let firmware = DebugTriggerFirmware()
  var transport = DebugTriggerTransport(firmware: firmware)
  #expect(rv64DebugTriggerSetSharedMemory(physicalBase: 0x1000, triggerCount: 1, machine: &transport)?.succeeded == true)
  #expect(rv64DebugTriggerSetSharedMemory(physicalBase: 0x1004, triggerCount: 1, machine: &transport) == nil)
  #expect(rv64DebugTriggerDisableSharedMemory(machine: &transport).succeeded)
}

@Test func rv64DebugTriggerStateRejectsReservedFirmwareEvidence() {
  #expect(Rv64DebugTriggerState(rawValue: 1 | 4) != nil)
  #expect(Rv64DebugTriggerState(rawValue: 1 | 4)?.hasKernelPrivilegeState == true)
  #expect(Rv64DebugTriggerState(rawValue: 1 | 4 | 2)?.hasKernelPrivilegeState == false)
  #expect(Rv64DebugTriggerState(rawValue: 1 | 4 | 0x40) == nil)
  #expect(Rv64DebugTriggerState(rawValue: 1 | 4 | 0x80) == nil)
  #expect(Rv64DebugTriggerState(rawValue: (UInt64(0x1234) << 8) | 1 | 4 | 0x20)?.hardwareIndex == 0x1234)
}
