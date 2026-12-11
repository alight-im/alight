import TarwinFirmware

// ACPI system-power evidence and transition methods (ACPI 6.5 §7.4 and §7.5).
// The root `_S0`…`_S5` objects are cold firmware evidence, while `_TTS`,
// `_PTS`, `_WAK` and `_SWS` are control-method surfaces used at exact points
// of a sleep or shutdown transition. These functions validate and invoke those
// surfaces; they deliberately do not write PM1 or hardware-reduced sleep
// registers, because only the architecture/board composition owns that
// point-of-no-return primitive.

/// An ACPI system power state number.
///
/// Tarwin does not hibernate and its portable sleep machinery is
/// suspend-to-idle, but ACPI firmware still uses this vocabulary for S0
/// low-power-idle evidence, legacy sleeping states and the orderly S5
/// soft-off transition.
public enum AcpiSystemPowerState: UInt8, Equatable, Sendable {
  case s0 = 0
  case s1 = 1
  case s2 = 2
  case s3 = 3
  case s4 = 4
  case s5 = 5
}

/// The register values firmware declares for entering one system state.
///
/// `pm1aSleepType` and `pm1bSleepType` are bytes zero and one of the DWORD in
/// the state's `_Sx` package. Each names a value of the three-bit SLP_TYP
/// field, so a byte above seven is malformed. On hardware-reduced ACPI the
/// first value is the `SLEEP_CONTROL_REG.SLP_TYP` input and the second is
/// ignored by hardware; it is still validated and preserved here because it
/// is exact firmware evidence. Bits 16…31 of the DWORD are reserved and a
/// nonzero value makes the object malformed.
public struct AcpiSystemSleepType: Equatable, Sendable {
  /// The system state whose `_Sx` object supplied this row.
  public let state: AcpiSystemPowerState
  /// Byte zero: the PM1a or hardware-reduced sleep-type value.
  public let pm1aSleepType: UInt8
  /// Byte one: the PM1b sleep-type value.
  public let pm1bSleepType: UInt8

  public init(state: AcpiSystemPowerState, pm1aSleepType: UInt8, pm1bSleepType: UInt8) {
    self.state = state
    self.pm1aSleepType = pm1aSleepType
    self.pm1bSleepType = pm1bSleepType
  }
}

/// How much caller-pinned output `acpiSystemPowerStates` filled.
public struct AcpiSystemPowerStateTables: Equatable, Sendable {
  /// Initialized leading elements of the state output.
  public let stateCount: Int

  public init(stateCount: Int) {
    self.stateCount = stateCount
  }
}

/// Why ACPI system-power evidence or a control method was not usable.
public enum AcpiSystemPowerFailure: UInt8, Equatable, Sendable, Error {
  /// A present firmware object or control method could not be evaluated.
  case evaluation = 1
  /// A present `_Sx` object is not the one-DWORD package ACPI defines.
  case malformedSystemState = 2
  /// The caller's state output is too small.
  case capacity = 3
  /// A control object exists but is not a method with ACPI's argument count,
  /// or a method that must return nothing returned a value.
  case malformedControlMethod = 4
  /// `_WAK` did not return exactly two integers using the defined vocabulary.
  case malformedWakeResult = 5
  /// The requested operation is not defined for that system state.
  case invalidState = 6
  /// `_SWS` was requested for a node that is not `\_GPE`, `\_SB` or a GPE
  /// block device scope.
  case invalidWakeSourceScope = 7
}

/// Whether an optional no-return ACPI control method ran.
public enum AcpiSystemControlInvocation: Equatable, Sendable {
  /// The method existed, received the exact state argument and completed
  /// without a return value.
  case invoked
  /// The firmware namespace does not provide the optional method.
  case absent
}

/// The validated result of `_WAK`.
///
/// The two failure bits are independent bitfield values. `effectivePowerSupplyState`
/// is nil when element one is zero, ACPI's indication that the targeted state
/// was entered; a nonzero value one through five is preserved as the effective
/// power-supply state firmware reported.
public struct AcpiSystemWake: Equatable, Sendable {
  /// Wake was signalled but failed because power was insufficient.
  public let failedForPower: Bool
  /// Wake was signalled but failed because of a thermal condition.
  public let failedForThermal: Bool
  /// The effective power-supply system state, when firmware reports one.
  public let effectivePowerSupplyState: AcpiSystemPowerState?

  public init(
    failedForPower: Bool, failedForThermal: Bool,
    effectivePowerSupplyState: AcpiSystemPowerState?
  ) {
    self.failedForPower = failedForPower
    self.failedForThermal = failedForThermal
    self.effectivePowerSupplyState = effectivePowerSupplyState
  }
}

/// The namespace meaning of a `_SWS` result.
public enum AcpiSystemWakeSourceDomain: UInt8, Equatable, Sendable {
  /// The index is system-wide in the FADT-described GPE space (`\_GPE`).
  case gpe = 0
  /// The index is relative to one GPE block device.
  case gpeBlockDevice = 1
  /// The index is a PM1 status bit (`\_SB`).
  case pm1Status = 2
}

/// One validated `_SWS` answer.
///
/// `index` is nil for ACPI's Ones answer, meaning firmware could not determine
/// the event that ended the sleep. Otherwise the integer is preserved without
/// inventing a bit width; its meaning is fixed by `domain`.
public struct AcpiSystemWakeSource: Equatable, Sendable {
  public let domain: AcpiSystemWakeSourceDomain
  public let index: UInt64?

  public init(domain: AcpiSystemWakeSourceDomain, index: UInt64?) {
    self.domain = domain
    self.index = index
  }
}

private func acpiSystemStateName(_ state: AcpiSystemPowerState) -> [UInt8] {
  switch state {
  case .s0: return acpiName("_S0_")
  case .s1: return acpiName("_S1_")
  case .s2: return acpiName("_S2_")
  case .s3: return acpiName("_S3_")
  case .s4: return acpiName("_S4_")
  case .s5: return acpiName("_S5_")
  }
}

private func acpiDecodeSystemState(
  _ state: AcpiSystemPowerState, _ value: AcpiValue
) -> Result<AcpiSystemSleepType, AcpiSystemPowerFailure> {
  guard case .package(let package) = value, package.elements.count == 1,
    case .integer(let dword) = package.elements[0], dword <= UInt64(UInt32.max),
    dword & 0xffff_0000 == 0, (dword & 0xff) <= 7, ((dword >> 8) & 0xff) <= 7
  else { return .failure(.malformedSystemState) }
  return .success(
    AcpiSystemSleepType(
      state: state,
      pm1aSleepType: UInt8(dword & 0xff),
      pm1bSleepType: UInt8((dword >> 8) & 0xff)))
}

private func acpiReadSystemState<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, state: AcpiSystemPowerState
) -> Result<AcpiSystemSleepType?, AcpiSystemPowerFailure> {
  switch acpi.ownValue(acpi.root, acpiSystemStateName(state)) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value): return acpiDecodeSystemState(state, value).map { $0 }
  }
}

/// Read every root `_S0`…`_S5` system-state package into fixed caller-pinned
/// rows in state order.
///
/// Absent states are simply absent rows; a present object must evaluate to
/// exactly one integer DWORD whose upper two bytes are zero. Validation of all
/// six objects completes before any output is written, so malformed firmware
/// or insufficient capacity never leaves a partial table. The interpreter may
/// allocate while evaluating firmware methods, making this boot composition
/// work rather than an interrupt or transition hot path.
public func acpiSystemPowerStates<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  states: UnsafeMutableBufferPointer<AcpiSystemSleepType>
) -> Result<AcpiSystemPowerStateTables, AcpiSystemPowerFailure> {
  var decoded: [AcpiSystemSleepType] = []
  decoded.reserveCapacity(6)
  for raw in UInt8(0)...UInt8(5) {
    guard let state = AcpiSystemPowerState(rawValue: raw) else { continue }
    switch acpiReadSystemState(&acpi, state: state) {
    case .success(.none): continue
    case .success(.some(let row)): decoded.append(row)
    case .failure(let failure): return .failure(failure)
    }
  }
  guard decoded.count <= states.count else { return .failure(.capacity) }
  for (index, row) in decoded.enumerated() { states.initializeElement(at: index, to: row) }
  return .success(AcpiSystemPowerStateTables(stateCount: decoded.count))
}

/// Read one system state's `_Sx` package.
///
/// A missing object is a successful nil: firmware does not support that ACPI
/// state. A present malformed object is a failure rather than a fallback to
/// zero sleep-type bits.
public func acpiSystemSleepType<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, state: AcpiSystemPowerState
) -> Result<AcpiSystemSleepType?, AcpiSystemPowerFailure> {
  acpiReadSystemState(&acpi, state: state)
}

private func acpiInvokeNoReturnSystemMethod<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, name: [UInt8], state: AcpiSystemPowerState
) -> Result<AcpiSystemControlInvocation, AcpiSystemPowerFailure> {
  guard let method = acpi.ownObject(acpi.root, name) else { return .success(.absent) }
  guard acpi.argumentCount(of: method) == 1 else { return .failure(.malformedControlMethod) }
  switch acpi.evaluate(method, [.integer(UInt64(state.rawValue))]) {
  case .success(.uninitialized): return .success(.invoked)
  case .success: return .failure(.malformedControlMethod)
  case .failure: return .failure(.evaluation)
  }
}

/// Invoke root `_TTS(state)` when firmware provides it.
///
/// ACPI runs `_TTS(Sx)` before native device-driver sleep notification and
/// `_TTS(S0)` after native device-driver wake notification. This function only
/// performs the validated firmware invocation; the composition owns those
/// surrounding notifications and must call this at the specified points. A
/// method returning a value is malformed because `_TTS` has no return value.
public func acpiTransitionToState<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, state: AcpiSystemPowerState
) -> Result<AcpiSystemControlInvocation, AcpiSystemPowerFailure> {
  acpiInvokeNoReturnSystemMethod(&acpi, name: acpiName("_TTS"), state: state)
}

/// Invoke root `_PTS(state)` when firmware provides it.
///
/// `_PTS` is defined for S1 through S4 and for the orderly S5 shutdown, after
/// native drivers have been notified and before the operating system finishes
/// preparing the platform sleep vector. It is not defined for entering or
/// returning to S0, so `.s0` is refused before touching firmware. A method
/// returning a value is malformed because `_PTS` has no return value.
public func acpiPrepareToSleep<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, state: AcpiSystemPowerState
) -> Result<AcpiSystemControlInvocation, AcpiSystemPowerFailure> {
  guard state != .s0 else { return .failure(.invalidState) }
  return acpiInvokeNoReturnSystemMethod(&acpi, name: acpiName("_PTS"), state: state)
}

/// Invoke and validate root `_WAK(state)` when firmware provides it.
///
/// `_WAK` is meaningful after an S1…S4 sleep or an aborted transition to one
/// of those states. It is not invoked after orderly S5 soft-off because the
/// old operating-system instance does not continue. The returned package must
/// contain exactly two integers: status bits zero/one and the effective
/// power-supply state. Reserved status bits and out-of-range state values are
/// malformed firmware evidence, never masked away.
public func acpiSystemWake<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, state: AcpiSystemPowerState
) -> Result<AcpiSystemWake?, AcpiSystemPowerFailure> {
  guard state != .s0, state != .s5 else { return .failure(.invalidState) }
  guard let method = acpi.ownObject(acpi.root, acpiName("_WAK")) else { return .success(nil) }
  guard acpi.argumentCount(of: method) == 1 else { return .failure(.malformedControlMethod) }
  let value: AcpiValue
  switch acpi.evaluate(method, [.integer(UInt64(state.rawValue))]) {
  case .success(let evaluated): value = evaluated
  case .failure: return .failure(.evaluation)
  }
  guard case .package(let package) = value, package.elements.count == 2,
    case .integer(let status) = package.elements[0],
    case .integer(let supply) = package.elements[1],
    status & ~UInt64(0x3) == 0,
    supply <= UInt64(AcpiSystemPowerState.s5.rawValue)
  else { return .failure(.malformedWakeResult) }
  let effective = supply == 0 ? nil : AcpiSystemPowerState(rawValue: UInt8(supply))
  return .success(
    AcpiSystemWake(
      failedForPower: status & 0x1 != 0,
      failedForThermal: status & 0x2 != 0,
      effectivePowerSupplyState: effective))
}

private func acpiWakeSourceDomain<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, scope: AcpiNodeID
) -> AcpiSystemWakeSourceDomain? {
  let atRoot = acpi.parent(of: scope) == acpi.root
  if atRoot, acpi.name(of: scope) == acpiName("_GPE") { return .gpe }
  if atRoot, acpi.name(of: scope) == acpiName("_SB_") { return .pm1Status }
  if acpi.kind(of: scope) == .device,
    acpi.hardwareIdentifier(of: scope, is: acpiName("ACPI0006"))
  { return .gpeBlockDevice }
  return nil
}

/// Evaluate `_SWS` directly under a wake-event scope.
///
/// The scope determines the meaning of the answer: pass the root `\_GPE`
/// scope for a system-wide GPE index, a device whose `_HID` is `ACPI0006` for
/// an index relative to that GPE block device, or the root `\_SB` scope for a
/// PM1 status bit. Passing any other node is refused because the same integer
/// would have a different meaning. ACPI's all-ones answer in either integer width becomes a nil
/// index; every other integer is preserved exactly.
public func acpiSystemWakeSource<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, scope: AcpiNodeID
) -> Result<AcpiSystemWakeSource?, AcpiSystemPowerFailure> {
  guard let domain = acpiWakeSourceDomain(&acpi, scope: scope) else {
    return .failure(.invalidWakeSourceScope)
  }
  switch acpi.ownValue(scope, acpiName("_SWS")) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(.integer(let index)):
    let unknown = index == UInt64.max || index == UInt64(UInt32.max)
    return .success(AcpiSystemWakeSource(domain: domain, index: unknown ? nil : index))
  case .value: return .failure(.malformedWakeResult)
  }
}
