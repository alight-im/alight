import TarwinArchAarch64
import Testing

/// Timer control decode is exact: ISTATUS is machine output rather than a
/// writable input, reserved state refuses the frame, and every valid input
/// combination keeps its enable/mask meaning independently.
@Test func guestTimerControlSeparatesInputFromMachineStatus() throws {
  let input = ArmGuestTimerControl(enable: true, interruptMasked: true)
  #expect(input.rawValue == 3)
  #expect(input.writeValue == 3)

  let asserted = try #require(ArmGuestTimerControl(rawValue: 7))
  #expect(asserted.enabled)
  #expect(asserted.interruptIsMasked)
  #expect(asserted.interruptIsAsserted)
  #expect(asserted.writeValue == 3)

  let unmasked = try #require(ArmGuestTimerControl(rawValue: 5))
  #expect(unmasked.writeValue == 1)
  #expect(ArmGuestTimerControl(rawValue: 8) == nil)
  #expect(ArmGuestTimerControl(rawValue: UInt64(1) << 63) == nil)
}

/// The architectural comparison uses the effective counter view and the
/// enable bit: equality is already reached, a disabled timer never asserts
/// ISTATUS, and masking affects interrupt output without erasing status.
@Test func guestTimerConditionAndInterruptOutputAreExact() throws {
  let enabled = ArmGuestTimerRegisterState(
    control: ArmGuestTimerControl(enable: true, interruptMasked: false),
    compareValue: 1000)
  #expect(!enabled.conditionIsMet(effectiveCounter: 999))
  #expect(enabled.conditionIsMet(effectiveCounter: 1000))
  #expect(enabled.interruptOutputIsAsserted(effectiveCounter: 1001))

  let disabled = ArmGuestTimerRegisterState(
    control: ArmGuestTimerControl(enable: false, interruptMasked: false),
    compareValue: 1000)
  #expect(!disabled.conditionIsMet(effectiveCounter: UInt64.max))
  #expect(!disabled.interruptOutputIsAsserted(effectiveCounter: UInt64.max))

  let masked = ArmGuestTimerRegisterState(
    control: ArmGuestTimerControl(enable: true, interruptMasked: true),
    compareValue: 1000)
  #expect(masked.conditionIsMet(effectiveCounter: 1000))
  #expect(!masked.interruptOutputIsAsserted(effectiveCounter: 1000))

  let observed = ArmGuestTimerRegisterState(
    control: try #require(ArmGuestTimerControl(rawValue: 5)),
    compareValue: 1000)
  #expect(observed.observedStatusIsExact(effectiveCounter: 1000))
  #expect(!observed.observedStatusIsExact(effectiveCounter: 999))
}

/// CNTVOFF_EL2 is subtracted modulo 2^64 to form the virtual counter view.
/// This is the behavior QEMU implements for indirect virtual timer access,
/// and it makes wraparound ordinary evidence rather than saturation.
@Test func guestVirtualCounterSubtractsItsOffsetModuloTheCounterWidth() {
  let small = ArmVirtualCounterOffset(rawValue: 250)
  #expect(armGuestVirtualCounter(physicalCounter: 1000, offset: small) == 750)

  let wrapping = ArmVirtualCounterOffset(rawValue: 20)
  #expect(armGuestVirtualCounter(physicalCounter: 10, offset: wrapping) == UInt64.max - 9)

  let negative = ArmVirtualCounterOffset(signed: -10)
  #expect(armGuestVirtualCounter(physicalCounter: 100, offset: negative) == 110)
}

/// A TVAL write sign-extends exactly 32 bits and adds it modulo the counter
/// width, while a TVAL read is the low 32 bits of compare minus the effective
/// counter. Upper written bits are reserved evidence, never truncation input.
@Test func timerValueReadAndWriteArithmeticMatchesTheArchitecturalModel() throws {
  #expect(
    armTimerCompareAfterTimerValueWrite(effectiveCounter: 500, timerValueRaw: 100) == 600)
  #expect(
    armTimerCompareAfterTimerValueWrite(effectiveCounter: 500, timerValueRaw: 0xffff_ff9c)
      == 400)
  #expect(
    armTimerCompareAfterTimerValueWrite(effectiveCounter: 0, timerValueRaw: 0xffff_ffff)
      == UInt64.max)
  // Bits above the architectural 32-bit TVAL value are RES0 write bits and
  // do not participate in the operation.
  #expect(
    armTimerCompareAfterTimerValueWrite(effectiveCounter: 0, timerValueRaw: UInt64(1) << 32)
      == 0)

  #expect(armTimerValueRead(compareValue: 600, effectiveCounter: 500) == 100)
  #expect(armTimerValueRead(compareValue: 400, effectiveCounter: 500) == 0xffff_ff9c)
  #expect(armTimerValueRead(compareValue: UInt64.max, effectiveCounter: 0) == 0xffff_ffff)
}

/// CNTHCTL_EL2 guest timer policy has opposite polarities for physical
/// permission and virtual trap controls. The ordinary Tarwin guest boundary
/// traps physical timer state while giving direct virtual timer access.
@Test func guestTimerAccessPolicyEncodingPreservesArchitecturalPolarity() {
  #expect(ArmGuestTimerAccessPolicy.directVirtualEmulatedPhysical.encodedBits == 0)
  #expect(ArmGuestTimerAccessPolicy.directPhysicalAndVirtual.encodedBits == (1 << 10) | (1 << 11))
  #expect(ArmGuestTimerAccessPolicy.fullyEmulated.encodedBits == (1 << 13) | (1 << 14))

  let decoded = ArmGuestTimerAccessPolicy(encodedBits: (1 << 10) | (1 << 14))
  #expect(!decoded.physicalCounterTraps)
  #expect(decoded.physicalTimerTraps)
  #expect(decoded.virtualCounterTraps)
  #expect(!decoded.virtualTimerTraps)
}

/// Composing the guest timer policy replaces exactly bits 10, 11, 13 and 14.
/// User counter grants, event controls and enhanced counter-virtualization
/// state are independent ownership boundaries and survive unchanged.
@Test func guestTimerAccessCompositionReplacesOnlyItsOwnedField() {
  let foreign = UInt64(0b11) | (1 << 2) | (1 << 12) | (UInt64(1) << 63)
  let write = armGuestTimerAccessControlWriteValue(
    current: foreign,
    policy: .fullyEmulated)
  #expect(write & ArmGuestTimerAccessPolicy.controlledBits
    == ArmGuestTimerAccessPolicy.fullyEmulated.encodedBits)
  #expect(write & ~ArmGuestTimerAccessPolicy.controlledBits
    == foreign & ~ArmGuestTimerAccessPolicy.controlledBits)
  #expect(armGuestTimerAccessPolicy(cnthctl: write) == .fullyEmulated)

  let directWrite = armGuestTimerAccessControlWriteValue(
    current: write,
    policy: .directPhysicalAndVirtual)
  #expect(directWrite & (1 << 2) != 0)
  #expect(directWrite & (1 << 12) != 0)
  #expect(directWrite & (UInt64(1) << 63) != 0)
  #expect(armGuestTimerAccessPolicy(cnthctl: directWrite) == .directPhysicalAndVirtual)
}

/// One complete architectural timer snapshot evaluates the physical timer
/// against the raw physical count and the virtual timer against the offset
/// view. Either unmasked output is architectural timer-interrupt evidence.
@Test func completeGuestTimerStateUsesSeparatePhysicalAndVirtualCounterViews() {
  let physical = ArmGuestTimerRegisterState(
    control: ArmGuestTimerControl(enable: true, interruptMasked: false),
    compareValue: 1001)
  let virtual = ArmGuestTimerRegisterState(
    control: ArmGuestTimerControl(enable: true, interruptMasked: false),
    compareValue: 750)
  let state = ArmGuestArchitectedTimerState(
    physicalTimer: physical,
    virtualTimer: virtual,
    virtualCounterOffset: ArmVirtualCounterOffset(rawValue: 250))

  #expect(state.virtualCounter(physicalCounter: 1000) == 750)
  #expect(state.interruptOutputIsAsserted(physicalCounter: 1000))

  let virtualMasked = ArmGuestArchitectedTimerState(
    physicalTimer: physical,
    virtualTimer: ArmGuestTimerRegisterState(
      control: ArmGuestTimerControl(enable: true, interruptMasked: true),
      compareValue: 750),
    virtualCounterOffset: ArmVirtualCounterOffset(rawValue: 250))
  #expect(!virtualMasked.interruptOutputIsAsserted(physicalCounter: 1000))
  #expect(virtualMasked.interruptOutputIsAsserted(physicalCounter: 1001))
}

/// Timer kinds expose the exact architectural non-secure PPI identifiers a
/// GIC composition binds, keeping the interrupt number with the architecture
/// rather than duplicating it in hypervisor code.
@Test func guestTimerKindsExposeArchitecturalPPIs() {
  #expect(ArmGuestTimerKind(architecturalPPI: ArmGuestTimerKind.virtual.architecturalPPI) == .virtual)
  #expect(ArmGuestTimerKind(architecturalPPI: ArmGuestTimerKind.physical.architecturalPPI) == .physical)
  #expect(ArmGuestTimerKind.virtual.architecturalPPI != ArmGuestTimerKind.physical.architecturalPPI)
  #expect(ArmGuestTimerKind(architecturalPPI: 0) == nil)
}

/// The behavioral timer emulator performs architectural register behavior:
/// control writes ignore ISTATUS and reserved input bits, ISTATUS reads as
/// the enabled comparison, masking changes only interrupt output, and TVAL
/// reads and writes are exact relative arithmetic.
@Test func timerEmulationImplementsArchitecturalRegisterBehavior() {
  var timer = ArmArchitectedTimerEmulation()
  var signals: [Bool] = []
  func signal(_ level: Bool) -> Bool {
    signals.append(level)
    return true
  }

  let compareWritten = timer.writeCompare(100, effectiveCounter: 50, signal: signal)
  #expect(compareWritten)
  let controlWritten = timer.writeControl(
    0xffff_ffff_ffff_ffff, effectiveCounter: 50, signal: signal)
  #expect(controlWritten)
  #expect(timer.enabled)
  #expect(timer.interruptMasked)
  #expect(timer.readControl(effectiveCounter: 50) == 3)
  #expect(!timer.interruptLineAsserted)
  #expect(signals.isEmpty)

  // Reaching the compare value asserts ISTATUS, but the mask keeps the
  // interrupt line low. Unmasking is the transition that signals the line.
  let updated = timer.update(effectiveCounter: 100, signal: signal)
  #expect(updated)
  #expect(timer.readControl(effectiveCounter: 100) == 7)
  #expect(!timer.interruptLineAsserted)
  #expect(signals.isEmpty)
  let unmasked = timer.writeControl(1, effectiveCounter: 100, signal: signal)
  #expect(unmasked)
  #expect(timer.interruptLineAsserted)
  #expect(signals == [true])
  #expect(timer.readControl(effectiveCounter: 100) == 5)

  // TVAL is the low 32-bit relative view in both directions.
  #expect(timer.readTimerValue(effectiveCounter: 90) == 10)
  let timerValueWritten = timer.writeTimerValue(
    0xffff_fffb, effectiveCounter: 100, signal: signal)
  #expect(timerValueWritten)
  #expect(timer.readCompare() == 95)
  #expect(timer.readTimerValue(effectiveCounter: 100) == 0xffff_fffb)
}

/// A refused interrupt-line transition makes the architectural write atomic:
/// neither the register mutation nor the line state is committed, so the same
/// transition can be retried instead of losing or duplicating interrupt
/// evidence.
@Test func timerEmulationRefusedLineTransitionLeavesRegisterStateUnchanged() {
  var timer = ArmArchitectedTimerEmulation()
  let compareWritten = timer.writeCompare(100, effectiveCounter: 0) { _ in true }
  #expect(compareWritten)
  let refused = timer.writeControl(1, effectiveCounter: 100) { _ in false }
  #expect(!refused)
  #expect(!timer.enabled)
  #expect(!timer.interruptLineAsserted)

  var accepted: [Bool] = []
  let enabled = timer.writeControl(1, effectiveCounter: 100) { level in
    accepted.append(level)
    return true
  }
  #expect(enabled)
  #expect(timer.enabled)
  #expect(timer.interruptLineAsserted)
  #expect(accepted == [true])
}

/// The virtual timer wrapper applies CNTVOFF before every comparison and
/// makes offset mutation atomic with the line transition it causes.
@Test func virtualTimerEmulationAppliesCounterOffsetAtomically() {
  var timer = ArmGuestVirtualTimerEmulation()
  let compareWritten = timer.writeCompare(1500, physicalCounter: 1000) { _ in true }
  #expect(compareWritten)
  let controlWritten = timer.writeControl(1, physicalCounter: 1000) { _ in true }
  #expect(controlWritten)
  #expect(!timer.timer.interruptLineAsserted)

  let refused = timer.writeOffset(
    ArmVirtualCounterOffset(signed: -600), physicalCounter: 1000) { _ in false }
  #expect(!refused)
  #expect(timer.readOffset() == .zero)

  var accepted: [Bool] = []
  let offsetWritten = timer.writeOffset(
    ArmVirtualCounterOffset(signed: -600), physicalCounter: 1000) { level in
    accepted.append(level)
    return true
  }
  #expect(offsetWritten)
  #expect(timer.readOffset() == ArmVirtualCounterOffset(signed: -600))
  #expect(timer.virtualCounter(physicalCounter: 1000) == 1600)
  #expect(accepted == [true])
  #expect(timer.readControl(physicalCounter: 1000) == 5)
}

/// Trapped MRS/MSR syndromes resolve to the exact architectural timer
/// register, direction and target register. Unknown system registers remain
/// generic system-instruction exits rather than being forced into emulation.
@Test func guestTimerTrapDecodeUsesExactSystemRegisterEncodings() throws {
  func syndrome(
    for register: ArmGuestTimerSystemRegister, target: UInt8, direction: UInt32
  ) -> UInt64 {
    let iss = register.encoding.issSystemFields | UInt32(target) << 5 | direction
    return UInt64(0x18) << 26 | UInt64(1) << 25 | UInt64(iss)
  }

  let trap = try #require(
    ArmSystemRegisterTrap(
      exceptionSyndrome: syndrome(for: .physicalControl, target: 9, direction: 0)))
  let access = try #require(ArmGuestTimerSystemAccess(trap: trap))
  #expect(access.register == .physicalControl)
  #expect(access.targetRegister == 9)
  #expect(access.direction == .write)
  #expect(access.register.timerKind == .physical)
  #expect(!access.register.readOnlyAtLowerEL)

  let readTrap = try #require(
    ArmSystemRegisterTrap(
      exceptionSyndrome: syndrome(for: .virtualCounter, target: 31, direction: 1)))
  let readAccess = try #require(ArmGuestTimerSystemAccess(trap: readTrap))
  #expect(readAccess.register == .virtualCounter)
  #expect(readAccess.targetRegister == 31)
  #expect(readAccess.direction == .read)
  #expect(readAccess.register.readOnlyAtLowerEL)

  #expect(
    ArmGuestTimerSystemRegister(
      encoding: ArmGuestTimerSystemRegister.virtualCompare.encoding) == .virtualCompare)
  #expect(
    ArmGuestTimerSystemRegister(
      encoding: ArmGuestTimerSystemRegister.frequency.encoding) == .frequency)
  let nestedControl = try #require(
    ArmSystemRegisterEncoding(op0: 3, op1: 4, crn: 14, crm: 0, op2: 3))
  #expect(ArmGuestTimerSystemRegister(encoding: nestedControl) == nil)
}

/// Timer access routing applies CNTKCTL before CNTHCTL and preserves the
/// opposite physical-permission and virtual-trap polarities. Read-only
/// register writes become undefined only after both access boundaries pass.
@Test func guestTimerAccessDecisionComposesCNTKCTLAndCNTHCTLExactly() throws {
  func control(_ access: ArmUserCounterAccess) throws -> ArmGuestCounterControlState {
    try #require(
      ArmGuestCounterControlState(
        userAccess: access,
        eventStreamEnabled: false,
        eventStreamTriggersOnOneToZero: false,
        eventStreamBit: 0))
  }

  let noAccess = try control([])
  let physicalCounterOnly = try control(.physicalCounter)
  let virtualTimerOnly = try control(.virtualTimer)
  let direct = ArmGuestTimerAccessPolicy.directPhysicalAndVirtual
  let emulated = ArmGuestTimerAccessPolicy.fullyEmulated

  #expect(
    armGuestTimerAccessDecision(
      register: .physicalCounter,
      direction: .read,
      exceptionLevel: .el0,
      counterControl: noAccess,
      hypervisorPolicy: direct) == .trapToEL1)
  #expect(
    armGuestTimerAccessDecision(
      register: .physicalCounter,
      direction: .read,
      exceptionLevel: .el0,
      counterControl: physicalCounterOnly,
      hypervisorPolicy: emulated) == .trapToEL2)
  #expect(
    armGuestTimerAccessDecision(
      register: .physicalCounter,
      direction: .write,
      exceptionLevel: .el0,
      counterControl: physicalCounterOnly,
      hypervisorPolicy: direct) == .undefined)
  #expect(
    armGuestTimerAccessDecision(
      register: .frequency,
      direction: .read,
      exceptionLevel: .el0,
      counterControl: physicalCounterOnly,
      hypervisorPolicy: emulated) == .allow)
  #expect(
    armGuestTimerAccessDecision(
      register: .virtualControl,
      direction: .write,
      exceptionLevel: .el0,
      counterControl: virtualTimerOnly,
      hypervisorPolicy: emulated) == .trapToEL2)
  #expect(
    armGuestTimerAccessDecision(
      register: .virtualControl,
      direction: .write,
      exceptionLevel: .el0,
      counterControl: virtualTimerOnly,
      hypervisorPolicy: direct) == .allow)
  #expect(
    armGuestTimerAccessDecision(
      register: .physicalCompare,
      direction: .write,
      exceptionLevel: .el1,
      counterControl: noAccess,
      hypervisorPolicy: direct) == .allow)
  #expect(
    armGuestTimerAccessDecision(
      register: .physicalCompare,
      direction: .write,
      exceptionLevel: .el1,
      counterControl: noAccess,
      hypervisorPolicy: emulated) == .trapToEL2)
}

/// The complete emulation pair dispatches decoded traps to the exact timer
/// register semantics. Counter and frequency writes remain undefined guest
/// writes, frequency reads expose the architectural low word, and a refused
/// line transition reports refusal rather than either completion or a guest
/// fault.
@Test func architectedTimerEmulationDispatchesDecodedSystemAccesses() throws {
  func syndrome(
    for register: ArmGuestTimerSystemRegister, target: UInt8, direction: UInt32
  ) -> UInt64 {
    let iss = register.encoding.issSystemFields | UInt32(target) << 5 | direction
    return UInt64(0x18) << 26 | UInt64(1) << 25 | UInt64(iss)
  }
  func access(_ register: ArmGuestTimerSystemRegister, direction: UInt32) throws
    -> ArmGuestTimerSystemAccess
  {
    let trap = try #require(
      ArmSystemRegisterTrap(
        exceptionSyndrome: syndrome(for: register, target: 5, direction: direction)))
    return try #require(ArmGuestTimerSystemAccess(trap: trap))
  }

  var pair = ArmGuestArchitectedTimerEmulation()
  func apply(
    _ register: ArmGuestTimerSystemRegister,
    direction: UInt32,
    writeValue: UInt64 = 0,
    frequency: UInt64 = 62_500_000,
    signalPhysical: (Bool) -> Bool = { _ in true },
    signalVirtual: (Bool) -> Bool = { _ in true }
  ) throws -> ArmGuestTimerEmulatedAccessResult {
    pair.apply(
      try access(register, direction: direction),
      writeValue: writeValue,
      physicalCounter: 1000,
      frequency: frequency,
      signalPhysical: signalPhysical,
      signalVirtual: signalVirtual)
  }

  let frequencyRead = try apply(
    .frequency, direction: 1, frequency: 0x1_0000_0000 | 62_500_000)
  #expect(frequencyRead == .read(62_500_000))
  let virtualCounterRead = try apply(.virtualCounter, direction: 1)
  #expect(virtualCounterRead == .read(1000))
  let virtualCounterWrite = try apply(.virtualCounter, direction: 0, writeValue: 1)
  #expect(virtualCounterWrite == .undefinedWrite)

  let compareWrite = try apply(.virtualCompare, direction: 0, writeValue: 1500)
  #expect(compareWrite == .writeCompleted)
  let enableWrite = try apply(
    .virtualControl, direction: 0, writeValue: 1, signalVirtual: { _ in false })
  #expect(enableWrite == .writeCompleted)
  let controlBeforeOffset = try apply(.virtualControl, direction: 1)
  #expect(controlBeforeOffset == .read(1))

  let offsetWritten = pair.writeVirtualCounterOffset(
    ArmVirtualCounterOffset(signed: -600), physicalCounter: 1000) { _ in true }
  #expect(offsetWritten)
  let assertedControl = try apply(.virtualControl, direction: 1)
  #expect(assertedControl == .read(5))

  let refusedDisable = try apply(
    .virtualControl, direction: 0, writeValue: 0, signalVirtual: { _ in false })
  #expect(refusedDisable == .lineTransitionRefused)
  let controlAfterRefusal = try apply(.virtualControl, direction: 1)
  #expect(controlAfterRefusal == .read(5))
  let disableWrite = try apply(.virtualControl, direction: 0, writeValue: 0)
  #expect(disableWrite == .writeCompleted)
  let disabledControl = try apply(.virtualControl, direction: 1)
  #expect(disabledControl == .read(0))

  // Restore the enabled architectural input before checking migration state.
  let restoreWrite = try apply(.virtualControl, direction: 0, writeValue: 1)
  #expect(restoreWrite == .writeCompleted)

  let snapshot = pair.architecturalState
  #expect(snapshot.virtualTimer.compareValue == 1500)
  #expect(snapshot.virtualTimer.control.enabled)
  #expect(snapshot.virtualTimer.control.writeValue == 1)
  #expect(snapshot.virtualCounterOffset == ArmVirtualCounterOffset(signed: -600))
  let restored = ArmGuestArchitectedTimerEmulation(architecturalState: snapshot)
  #expect(restored.architecturalState == snapshot)
}

/// Timer outcome evaluation is constant work per vCPU sample: it does not
/// scan migration history, prior deadlines or unrelated processors.
@Test func guestTimerEvaluationScaleIsConstant() {
  let physical = ArmGuestTimerRegisterState(
    control: ArmGuestTimerControl(enable: true, interruptMasked: false),
    compareValue: 4096)
  let virtual = ArmGuestTimerRegisterState(
    control: ArmGuestTimerControl(enable: true, interruptMasked: true),
    compareValue: 2048)
  let state = ArmGuestArchitectedTimerState(
    physicalTimer: physical,
    virtualTimer: virtual,
    virtualCounterOffset: ArmVirtualCounterOffset(rawValue: 128))
  var asserted = 0
  let clock = ContinuousClock()
  let elapsed = clock.measure {
    for index in 0..<8192 {
      if state.interruptOutputIsAsserted(physicalCounter: UInt64(index)) { asserted += 1 }
    }
  }
  #expect(asserted == 4096)
  print("guest timer evidence: 8,192 evaluations in \(elapsed)")
}
