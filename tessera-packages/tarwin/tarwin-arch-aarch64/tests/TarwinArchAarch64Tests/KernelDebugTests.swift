import TarwinArchAarch64
import Testing

/// A software model of the architecture's match rules, written from the
/// register field definitions rather than from the encoder under test.
private func modelBreakpointMatches(
  value: UInt64, control: UInt64, programCounter: UInt64, exceptionLevel: Int
) -> Bool {
  guard control & 1 != 0 else { return false }
  let higherMode = control & (1 << 13) != 0
  let privilege = (control >> 1) & 3
  switch exceptionLevel {
  case 2: guard higherMode else { return false }
  case 1: guard privilege & 1 != 0 else { return false }
  default: guard privilege & 2 != 0 else { return false }
  }
  guard (control >> 20) & 0xf == 0, (control >> 5) & 0xf == 0xf else { return false }
  return value == programCounter
}

private func modelWatchpointMatches(
  value: UInt64, control: UInt64, address: UInt64, isStore: Bool, exceptionLevel: Int
) -> Bool {
  guard control & 1 != 0 else { return false }
  let higherMode = control & (1 << 13) != 0
  let privilege = (control >> 1) & 3
  switch exceptionLevel {
  case 2: guard higherMode else { return false }
  case 1: guard privilege & 1 != 0 else { return false }
  default: guard privilege & 2 != 0 else { return false }
  }
  let direction = (control >> 3) & 3
  guard direction & (isStore ? 2 : 1) != 0 else { return false }
  let maskBits = (control >> 24) & 0x1f
  let select = (control >> 5) & 0xff
  if maskBits != 0 {
    let mask: UInt64 = (1 << maskBits) - 1
    return address & ~mask == value & ~mask
  }
  guard address & ~7 == value else { return false }
  return select & (1 << (address & 7)) != 0
}

@Test func debugFeaturesCountImplementedRegisters() {
  for breakpoints in 2...16 {
    for watchpoints in 2...16 {
      let raw = UInt64(6) | UInt64(breakpoints - 1) << 12 | UInt64(watchpoints - 1) << 20
      let features = ArmDebugFeatures(rawValue: raw)
      #expect(features.breakpointCount == breakpoints)
      #expect(features.watchpointCount == watchpoints)
    }
  }
}

@Test func debugProcessorSetUsesOnlyResourcesEveryCPUImplements() throws {
  func evidence(version: UInt64, breakpoints: Int, watchpoints: Int) -> ArmDebugFeatures {
    ArmDebugFeatures(
      rawValue: version | UInt64(breakpoints - 1) << 12 | UInt64(watchpoints - 1) << 20)
  }

  var machine = ArmDebugProcessorSetFeatures()
  #expect(!machine.supportsKernelDebug)
  #expect(machine.sessionFeatures == nil)
  machine.insert(evidence(version: 7, breakpoints: 4, watchpoints: 3))
  machine.insert(evidence(version: 6, breakpoints: 2, watchpoints: 6))
  machine.insert(evidence(version: 8, breakpoints: 6, watchpoints: 2))
  #expect(machine.cpuCount == 3)
  #expect(machine.supportsKernelDebug)

  let common = try #require(machine.sessionFeatures)
  var session = ArmKernelDebugSet(features: common)
  var breakpointOutcomes: [Bool] = []
  for index in UInt64(0)..<3 {
    breakpointOutcomes.append(session.insert(
      try #require(ArmKernelBreakpoint(address: 0x4000 + index * 4))))
  }
  #expect(breakpointOutcomes == [true, true, false])
  var watchpointOutcomes: [Bool] = []
  for index in UInt64(0)..<3 {
    watchpointOutcomes.append(session.insert(
      try #require(ArmKernelWatchpoint(
        address: 0x8000 + index * 64, length: 64, access: .any))))
  }
  #expect(watchpointOutcomes == [true, true, false])
}

@Test func debugProcessorSetFailsClosedWhenAnyCPULacksArmv8Debug() {
  func evidence(version: UInt64) -> ArmDebugFeatures {
    ArmDebugFeatures(rawValue: version | 3 << 12 | 3 << 20)
  }

  var machine = ArmDebugProcessorSetFeatures()
  machine.insert(evidence(version: 8))
  #expect(machine.supportsKernelDebug)
  machine.insert(evidence(version: 5))
  #expect(!machine.supportsKernelDebug)
  #expect(machine.sessionFeatures == nil)

  // Another capable CPU cannot erase evidence already admitted for the
  // machine: debug registers would still be absent or reserved there.
  machine.insert(evidence(version: 9))
  #expect(!machine.supportsKernelDebug)
  #expect(machine.sessionFeatures == nil)
}

@Test func monitorControlEnablesKernelDebugOnlyWhenAsked() {
  let idle = ArmDebugMonitorControl(stepping: false, matching: false).rawValue
  let step = ArmDebugMonitorControl(stepping: true, matching: false).rawValue
  let match = ArmDebugMonitorControl(stepping: false, matching: true).rawValue
  let both = ArmDebugMonitorControl(stepping: true, matching: true).rawValue
  let softwareStep: UInt64 = 1
  let kernelDebug: UInt64 = 1 << 13
  let monitorEnable: UInt64 = 1 << 15
  #expect(idle & (softwareStep | kernelDebug | monitorEnable) == 0)
  #expect(step & (softwareStep | kernelDebug | monitorEnable) == softwareStep | kernelDebug)
  #expect(match & (softwareStep | kernelDebug | monitorEnable) == kernelDebug | monitorEnable)
  #expect(both & (softwareStep | kernelDebug | monitorEnable)
    == softwareStep | kernelDebug | monitorEnable)
  // Whatever else the word holds does not depend on the debug activity.
  let rest = ~(softwareStep | kernelDebug | monitorEnable)
  #expect(idle & rest == step & rest && idle & rest == match & rest && idle & rest == both & rest)
}

@Test func kernelBreakpointMatchesKernelExecutionAtItsAddressOnly() throws {
  #expect(ArmKernelBreakpoint(address: 0xffff_8000_0000_1002) == nil)
  let breakpoint = try #require(ArmKernelBreakpoint(address: 0xffff_8000_0000_1004))
  let value = breakpoint.valueRegister
  let control = breakpoint.controlRegister
  #expect(modelBreakpointMatches(
    value: value, control: control, programCounter: 0xffff_8000_0000_1004, exceptionLevel: 2))
  for level in 0...1 {
    #expect(!modelBreakpointMatches(
      value: value, control: control, programCounter: 0xffff_8000_0000_1004,
      exceptionLevel: level))
  }
  for neighbor: UInt64 in [0xffff_8000_0000_1000, 0xffff_8000_0000_1008] {
    #expect(!modelBreakpointMatches(
      value: value, control: control, programCounter: neighbor, exceptionLevel: 2))
  }
}

@Test func kernelWatchpointReportsExactlyTheWatchedBytes() throws {
  let base: UInt64 = 0xffff_8000_0040_0000
  // Every byte-select form inside one doubleword, and block forms.
  var shapes: [(UInt64, UInt64)] = []
  for offset in UInt64(0)..<8 {
    for length in 1...(8 - offset) { shapes.append((base + offset, length)) }
  }
  for shift in 4...12 { shapes.append((base, UInt64(1) << shift)) }
  for (address, length) in shapes {
    for access in [ArmWatchedAccess.load, .store, .any] {
      let watchpoint = try #require(
        ArmKernelWatchpoint(address: address, length: length, access: access))
      let lower = address & ~7 &- 16
      let upper = address + length + 16
      var probe = lower
      while probe < upper {
        for isStore in [false, true] {
          let wanted = watchpoint.covers(probe)
            && (access == .any || (access == .store) == isStore)
          let matched = modelWatchpointMatches(
            value: watchpoint.valueRegister, control: watchpoint.controlRegister,
            address: probe, isStore: isStore, exceptionLevel: 2)
          #expect(matched == wanted, "\(address) \(length) \(access) \(probe) \(isStore)")
          #expect(!modelWatchpointMatches(
            value: watchpoint.valueRegister, control: watchpoint.controlRegister,
            address: probe, isStore: isStore, exceptionLevel: 0))
        }
        probe += 1
      }
    }
  }
}

@Test func kernelWatchpointRefusesRangesTheHardwareCannotExpress() {
  let base: UInt64 = 0xffff_8000_0040_0000
  #expect(ArmKernelWatchpoint(address: base, length: 0, access: .any) == nil)
  // Crosses a doubleword without being an aligned block.
  #expect(ArmKernelWatchpoint(address: base + 6, length: 4, access: .any) == nil)
  #expect(ArmKernelWatchpoint(address: base, length: 12, access: .any) == nil)
  #expect(ArmKernelWatchpoint(address: base, length: 24, access: .any) == nil)
  #expect(ArmKernelWatchpoint(address: base + 8, length: 16, access: .any) == nil)
  #expect(ArmKernelWatchpoint(address: .max, length: 2, access: .any) == nil)
  #expect(ArmKernelWatchpoint(address: 0, length: 1 << 32, access: .any) == nil)
}

@Test func watchpointReportAddressAttribution() throws {
  let watchpoint = try #require(
    ArmKernelWatchpoint(address: 0x1004, length: 2, access: .store))
  // An eight-byte store at 0x1000 touches the watched bytes; the report may
  // name the access's first byte.
  #expect(watchpoint.mayHaveReported(0x1000, accessBytes: 8))
  #expect(watchpoint.mayHaveReported(0x1005, accessBytes: 1))
  #expect(!watchpoint.mayHaveReported(0x1000, accessBytes: 4))
  #expect(!watchpoint.mayHaveReported(0x1006, accessBytes: 8))
}

@Test func kernelDebugTrapClassification() {
  func syndrome(_ exceptionClass: UInt64, _ low: UInt64 = 0) -> ArmExceptionSyndrome {
    ArmExceptionSyndrome(rawValue: exceptionClass << 26 | 1 << 25 | low)
  }
  #expect(armKernelDebugTrap(slot: .currentSPxSync, syndrome: syndrome(0x3c, 0x1234))
    == .breakInstruction(0x1234))
  #expect(armKernelDebugTrap(slot: .currentSPxSync, syndrome: syndrome(0x33, 0x22)) == .step)
  #expect(armKernelDebugTrap(slot: .currentSP0Sync, syndrome: syndrome(0x31, 0x22))
    == .breakpoint)
  #expect(armKernelDebugTrap(slot: .currentSPxSync, syndrome: syndrome(0x35, 0x22 | 1 << 6))
    == .watchpoint(isStore: true, isCacheMaintenance: false))
  #expect(armKernelDebugTrap(slot: .currentSPxSync, syndrome: syndrome(0x35, 0x22))
    == .watchpoint(isStore: false, isCacheMaintenance: false))
  // A kernel data abort is not a debug trap, and user debug exceptions stay
  // user faults.
  #expect(armKernelDebugTrap(slot: .currentSPxSync, syndrome: syndrome(0x25, 0x04)) == nil)
  #expect(armKernelDebugTrap(slot: .lowerA64Sync, syndrome: syndrome(0x3c, 1)) == nil)
  #expect(armKernelDebugTrap(slot: .lowerA64Sync, syndrome: syndrome(0x32)) == nil)
  #expect(armKernelDebugTrap(slot: .currentSPxIRQ, syndrome: syndrome(0x33)) == nil)
  // The release-image answer for the same exceptions is unchanged.
  for exceptionClass: UInt64 in [0x31, 0x33, 0x35, 0x3c] {
    #expect(armExceptionDisposition(
      slot: .currentSPxSync, syndrome: syndrome(exceptionClass), exceptionLink: 0x1000,
      copyFaults: ArmExpectedUserCopyFaults(
        load8Access: 0x1000, load8Fixup: 0x1010,
        store8Access: 0x1020, store8Fixup: 0x1030,
        copyinHeadAccess: 0x2000, copyinChunkAccess: 0x2010,
        copyinTailAccess: 0x2020, copyinByteAccess: 0x2030,
        copyinFixup: 0x2040,
        copyoutHeadAccess: 0x3000, copyoutChunkAccess: 0x3010,
        copyoutTailAccess: 0x3020, copyoutByteAccess: 0x3030,
        copyoutFixup: 0x3040))
      == .kernelPanic)
  }
}

@Test func debugSetAllocatesWithinImplementedRegisters() throws {
  // Two breakpoints, four watchpoints.
  let features = ArmDebugFeatures(rawValue: 6 | 1 << 12 | 3 << 20)
  var set = ArmKernelDebugSet(features: features)
  #expect(!set.isMatching)
  #expect(!set.monitorControl(stepping: false).matching)
  let first = try #require(ArmKernelBreakpoint(address: 0x1000))
  let second = try #require(ArmKernelBreakpoint(address: 0x2000))
  let third = try #require(ArmKernelBreakpoint(address: 0x3000))
  var outcomes: [Bool] = []
  outcomes.append(set.insert(first))
  outcomes.append(set.insert(first))
  outcomes.append(set.insert(second))
  outcomes.append(set.insert(third))
  #expect(outcomes == [true, true, true, false])
  #expect(set.isMatching)
  outcomes = [set.remove(first), set.remove(first), set.insert(third)]
  #expect(outcomes == [true, false, true])
  var programmed: [UInt64] = []
  for slot in 0..<16 {
    let registers = set.breakpointRegisters(slot)
    if registers.control != 0 { programmed.append(registers.value) }
  }
  #expect(programmed.sorted() == [0x2000, 0x3000])

  var watchpoints: [ArmKernelWatchpoint] = []
  for index in UInt64(0)..<5 {
    watchpoints.append(try #require(
      ArmKernelWatchpoint(address: 0x8000 + index * 8, length: 8, access: .store)))
  }
  outcomes = watchpoints.map { set.insert($0) }
  #expect(outcomes == [true, true, true, true, false])
  // The same bytes watched for loads is a different watchpoint.
  let loads = try #require(ArmKernelWatchpoint(address: 0x8000, length: 8, access: .load))
  outcomes = [set.remove(loads), set.remove(watchpoints[0]), set.insert(loads)]
  #expect(outcomes == [false, true, true])
  outcomes = [set.remove(second), set.remove(third)]
  #expect(outcomes == [true, true])
  #expect(set.isMatching)
  outcomes = watchpoints[1...3].map { set.remove($0) } + [set.remove(loads)]
  #expect(outcomes == [true, true, true, true])
  #expect(!set.isMatching)
  for slot in -1..<17 {
    #expect(set.breakpointRegisters(slot).control == 0)
    #expect(set.watchpointRegisters(slot).control == 0)
  }
}

private func withFrame(
  programState: UInt64, _ body: (inout ArmTrapFrame) -> Void
) {
  let bytes = UnsafeMutableRawBufferPointer.allocate(
    byteCount: ArmTrapLayout.allocationSize, alignment: 16)
  defer { bytes.deallocate() }
  bytes.initializeMemory(as: UInt8.self, repeating: 0)
  bytes.baseAddress!.storeBytes(
    of: programState, toByteOffset: ArmTrapLayout.spsr, as: UInt64.self)
  guard case .some(var frame) = ArmTrapFrame(bytes: bytes) else {
    Issue.record("missing trap frame view")
    return
  }
  body(&frame)
}

@Test func debuggerWritesKeepTheFrameResumable() {
  // EL2h with interrupts masked and a control bit above the low word.
  let kernelState: UInt64 = 0x9 | 0x3c0 | 1 << 22 | 1 << 34
  withFrame(programState: kernelState) { frame in
    let kernel = frame.isKernelException
    #expect(kernel)
    var outcomes: [Bool] = []
    for index in 0..<31 { outcomes.append(frame.setDebuggerRegister(index, UInt64(index) + 100)) }
    #expect(!outcomes.contains(false))
    outcomes = [frame.setDebuggerRegister(31, 1), frame.setDebuggerRegister(-1, 1)]
    #expect(outcomes == [false, false])
    let registers = [frame.integerRegister(30), frame.integerRegister(7)]
    #expect(registers == [130, 107])

    outcomes = [
      frame.setDebuggerProgramCounter(0xffff_8000_0000_2000),
      frame.setDebuggerProgramCounter(0xffff_8000_0000_2002),
      frame.setDebuggerStackPointer(0xffff_8000_0010_0000),
      frame.setDebuggerStackPointer(0xffff_8000_0010_0008),
    ]
    #expect(outcomes == [true, false, true, false])
    let link = frame.exceptionLink
    let stack = frame.stackPointer
    #expect(link == 0xffff_8000_0000_2000)
    #expect(stack == 0xffff_8000_0010_0000)

    // Arm a step with debug exceptions unmasked, flags changed.
    let low = UInt32(truncatingIfNeeded: kernelState)
    let stepped = (low | 1 << 21 | 1 << 30) & ~(1 << 9)
    let armed = frame.setDebuggerProgramState(stepped)
    let before = frame.savedProgramState
    #expect(armed)
    #expect(before == (kernelState | 1 << 21 | 1 << 30) & ~(1 << 9))
    // Leaving EL2, switching stack selection or clearing PAN is refused and
    // changes nothing.
    let now = UInt32(truncatingIfNeeded: before)
    outcomes = [
      frame.setDebuggerProgramState(now & ~0xf),
      frame.setDebuggerProgramState(now & ~1),
      frame.setDebuggerProgramState(now & ~(1 << 22)),
      frame.setDebuggerProgramState(now | 1 << 4),
    ]
    #expect(outcomes == [false, false, false, false])
    let after = frame.savedProgramState
    #expect(after == before)
  }

  // A user frame keeps its exception masks.
  withFrame(programState: 0) { frame in
    let kernel = frame.isKernelException
    #expect(!kernel)
    let outcomes = [
      frame.setDebuggerProgramState(1 << 21 | 1 << 29),
      frame.setDebuggerProgramState(1 << 21 | 1 << 7),
      frame.setDebuggerProgramState(0x9),
    ]
    #expect(outcomes == [true, false, false])
    let state = frame.savedProgramState
    let resumable = frame.canResumeUser
    #expect(state == 1 << 21 | 1 << 29)
    #expect(resumable)
  }
}

// Folding one CPU into machine-wide debug evidence is constant work; the
// debug session must not get slower as the machine inventory grows.
@Test func debugProcessorSetInsertionCostIsIndependentOfHistory() {
  var machine = ArmDebugProcessorSetFeatures()
  let evidence = ArmDebugFeatures(rawValue: 6 | 3 << 12 | 3 << 20)
  let clock = ContinuousClock()
  func inserts(_ count: Int) -> Duration {
    clock.measure {
      for _ in 0..<count { machine.insert(evidence) }
    }
  }
  let early = inserts(2_000)
  _ = inserts(1_000_000)
  let late = inserts(2_000)
  print("debug processor evidence insert: \(early / 2_000) early, \(late / 2_000) after 1,000,000")
  #expect(late < early * 8 + .milliseconds(5))
}

// An edit of the session's set and a trap classification cost a walk of at
// most sixteen registers, whatever the session did before: the time for an
// edit after a million edits is that of an edit at the start.
@Test func debugSetEditCostIsIndependentOfHistory() throws {
  var set = ArmKernelDebugSet(features: ArmDebugFeatures(rawValue: 6 | 15 << 12 | 15 << 20))
  let clock = ContinuousClock()
  var next: UInt64 = 0
  func edits(_ count: Int) -> Duration {
    clock.measure {
      for _ in 0..<count {
        next &+= 1
        guard let breakpoint = ArmKernelBreakpoint(address: next << 2),
          let watchpoint = ArmKernelWatchpoint(address: next << 6, length: 64, access: .any),
          set.insert(breakpoint), set.insert(watchpoint),
          armKernelDebugTrap(
            slot: .currentSPxSync,
            syndrome: ArmExceptionSyndrome(rawValue: 0x35 << 26 | (next & 1) << 6)) != nil,
          set.remove(breakpoint), set.remove(watchpoint)
        else {
          Issue.record("edit failed")
          return
        }
      }
    }
  }
  let early = edits(2_000)
  _ = edits(1_000_000)
  let late = edits(2_000)
  #expect(!set.isMatching)
  print("debug set edit pair and classification: \(early / 2_000) early, \(late / 2_000) after 1,000,000")
  #expect(late < early * 8 + .milliseconds(5))
}
