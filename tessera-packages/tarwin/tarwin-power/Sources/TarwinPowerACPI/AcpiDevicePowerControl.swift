import TarwinFirmware

// Runtime ACPI device and power-resource control surfaces (ACPI 6.5 §7.2 and
// §7.3). These functions validate method shape, argument vocabulary and return
// shape at the firmware boundary. They do not infer that a successful `_PSx`,
// `_ON` or `_OFF` changed every dependent device: power-resource sharing,
// resource-order sequencing and device-state accounting remain serialized
// machine composition.

/// An ACPI device power state number used by `_PSC` and `_PS0`…`_PS3`.
///
/// ACPI wake mapping objects can additionally use numeric value four for
/// D3cold when OSPM has advertised `_PR3` support. That value is deliberately
/// not part of this control-state enum because no `_PS4` control method and no
/// `_PSC` D4 state exist.
public enum AcpiDevicePowerState: UInt8, Equatable, Sendable {
  case d0 = 0
  case d1 = 1
  case d2 = 2
  case d3 = 3
}

/// Whether a firmware control method existed and completed.
public enum AcpiPowerControlInvocation: Equatable, Sendable {
  /// The method existed, received the exact arguments and completed without a
  /// return value.
  case invoked
  /// The object is absent. For a passive power resource this can mean the
  /// platform rather than OSPM controls the resource.
  case absent
}

/// The current status of an ACPI power resource.
public enum AcpiPowerResourceStatus: Equatable, Sendable {
  case on
  case off
  /// The resource has no `_STA` object, so the composition must use the state
  /// it reached through its own serialized `_ON`/`_OFF` operations or treat
  /// the state as unknown.
  case unknown
}

/// Which wake-control surface a device used.
public enum AcpiDeviceWakeControl: Equatable, Sendable {
  /// The current `_DSW` surface ran with its three exact arguments.
  case deviceSleepWake
  /// `_DSW` was absent and the deprecated `_PSW` fallback ran.
  case legacyPowerStateWake
  /// Neither wake-control method exists.
  case absent
}

/// Why an ACPI power-control operation could not be trusted.
public enum AcpiDevicePowerControlFailure: UInt8, Equatable, Sendable, Error {
  /// Firmware evaluation failed or exceeded the interpreter budget.
  case evaluation = 1
  /// The object exists but is not a control method with the argument count
  /// ACPI defines, or a no-return method returned a value.
  case malformedControlMethod = 2
  /// `_PSC` or power-resource `_STA` returned a value outside the defined
  /// vocabulary.
  case malformedResult = 3
  /// The namespace node is not the kind of object the operation names.
  case wrongNodeKind = 4
  /// The caller requested a state combination ACPI does not define.
  case invalidState = 5
}

private func acpiControlMethod<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, node: AcpiNodeID, name: [UInt8], arguments: [AcpiValue]
) -> Result<AcpiPowerControlInvocation, AcpiDevicePowerControlFailure> {
  guard let method = acpi.ownObject(node, name) else { return .success(.absent) }
  guard acpi.argumentCount(of: method) == arguments.count else {
    return .failure(.malformedControlMethod)
  }
  switch acpi.evaluate(method, arguments) {
  case .success(.uninitialized): return .success(.invoked)
  case .success: return .failure(.malformedControlMethod)
  case .failure: return .failure(.evaluation)
  }
}

private func acpiDevicePowerStateName(_ state: AcpiDevicePowerState) -> [UInt8] {
  switch state {
  case .d0: return acpiName("_PS0")
  case .d1: return acpiName("_PS1")
  case .d2: return acpiName("_PS2")
  case .d3: return acpiName("_PS3")
  }
}

/// Evaluate a device's `_PSC` power-state query.
///
/// A nil success means `_PSC` is absent. ACPI permits that absence when the
/// state can be inferred from power resources, so callers must not treat it as
/// D0. A present method must take no arguments and return integer zero through
/// three; every other shape is malformed firmware evidence.
public func acpiDevicePowerState<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<AcpiDevicePowerState?, AcpiDevicePowerControlFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.wrongNodeKind) }
  guard let method = acpi.ownObject(node, acpiName("_PSC")) else { return .success(nil) }
  guard acpi.argumentCount(of: method) == 0 else { return .failure(.malformedControlMethod) }
  switch acpi.evaluate(method) {
  case .success(.integer(let value)):
    guard value <= UInt64(AcpiDevicePowerState.d3.rawValue),
      let state = AcpiDevicePowerState(rawValue: UInt8(value))
    else { return .failure(.malformedResult) }
    return .success(state)
  case .success: return .failure(.malformedResult)
  case .failure: return .failure(.evaluation)
  }
}

/// Invoke a device's `_PS0`…`_PS3` control method when it exists.
///
/// A successful invocation is evidence only that firmware completed the
/// method. The composition still owns the surrounding power-resource ordering:
/// resources needed by a more-powered state are on before its `_PSx`, while a
/// transition toward D3 runs `_PSx` before releasing resources no longer
/// required. Use `_PSC` or the composition's serialized power-resource state
/// when evidence of the resulting state is needed.
public func acpiSetDevicePowerState<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  state: AcpiDevicePowerState
) -> Result<AcpiPowerControlInvocation, AcpiDevicePowerControlFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.wrongNodeKind) }
  return acpiControlMethod(&acpi, node: node, name: acpiDevicePowerStateName(state), arguments: [])
}

/// Invoke `_PSE` to put a device into or out of enumeration power.
///
/// The single integer argument is exactly one for ON and zero for OFF. The
/// power resources `_PRE` names must already be on when enumeration power is
/// being enabled; this function deliberately does not invent that resource
/// ordering.
public func acpiSetDeviceEnumerationPower<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID, on: Bool
) -> Result<AcpiPowerControlInvocation, AcpiDevicePowerControlFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.wrongNodeKind) }
  return acpiControlMethod(
    &acpi, node: node, name: acpiName("_PSE"), arguments: [.integer(on ? 1 : 0)])
}

/// Invoke `_DSW` with ACPI's exact three-argument wake-control vocabulary.
///
/// `targetSystemState` is the eventual S0…S4 system state and `targetDeviceState`
/// the eventual device state class. ACPI does not define a wake-control sleep
/// target of S5, so `.s5` is refused before firmware is touched. This function
/// does not fall back to `_PSW`; use `acpiDeviceWakeControl` when the standard
/// prefer-`_DSW`, fallback-`_PSW` operation is wanted.
public func acpiDeviceSleepWake<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  enable: Bool, targetSystemState: AcpiSystemPowerState,
  targetDeviceState: AcpiDevicePowerState
) -> Result<AcpiPowerControlInvocation, AcpiDevicePowerControlFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.wrongNodeKind) }
  guard targetSystemState != .s5 else { return .failure(.invalidState) }
  return acpiControlMethod(
    &acpi, node: node, name: acpiName("_DSW"),
    arguments: [
      .integer(enable ? 1 : 0),
      .integer(UInt64(targetSystemState.rawValue)),
      .integer(UInt64(targetDeviceState.rawValue)),
    ])
}

/// Control device wake using the standard ACPI method preference.
///
/// `_DSW` is the current interface and is used whenever present. When it is
/// absent the deprecated one-argument `_PSW` is the compatibility fallback.
/// A malformed `_DSW` is a failure rather than a reason to fall back silently,
/// because firmware claimed the current interface but did not implement its
/// contract.
public func acpiDeviceWakeControl<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  enable: Bool, targetSystemState: AcpiSystemPowerState,
  targetDeviceState: AcpiDevicePowerState
) -> Result<AcpiDeviceWakeControl, AcpiDevicePowerControlFailure> {
  switch acpiDeviceSleepWake(
    &acpi, device: node, enable: enable,
    targetSystemState: targetSystemState, targetDeviceState: targetDeviceState
  ) {
  case .success(.invoked): return .success(.deviceSleepWake)
  case .success(.absent): break
  case .failure(let failure): return .failure(failure)
  }
  guard acpi.kind(of: node) == .device else { return .failure(.wrongNodeKind) }
  switch acpiControlMethod(
    &acpi, node: node, name: acpiName("_PSW"), arguments: [.integer(enable ? 1 : 0)]
  ) {
  case .success(.invoked): return .success(.legacyPowerStateWake)
  case .success(.absent): return .success(.absent)
  case .failure(let failure): return .failure(failure)
  }
}

/// Evaluate a power resource's `_STA` status.
///
/// Only integers zero and one are valid. Absence is `.unknown`, not `.off`:
/// passive power resources may be platform controlled and synthesizing a
/// state would hide the missing evidence.
public func acpiPowerResourceStatus<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, powerResource node: AcpiNodeID
) -> Result<AcpiPowerResourceStatus, AcpiDevicePowerControlFailure> {
  guard acpi.kind(of: node) == .powerResource else { return .failure(.wrongNodeKind) }
  guard let method = acpi.ownObject(node, acpiName("_STA")) else { return .success(.unknown) }
  guard acpi.argumentCount(of: method) == 0 else { return .failure(.malformedControlMethod) }
  switch acpi.evaluate(method) {
  case .success(.integer(0)): return .success(.off)
  case .success(.integer(1)): return .success(.on)
  case .success: return .failure(.malformedResult)
  case .failure: return .failure(.evaluation)
  }
}

/// Invoke a power resource's `_ON` or `_OFF` method when OSPM control exists.
///
/// ACPI requires the method not to complete until the resource and any
/// sequencing delays have finished, and requires OSPM to operate on only one
/// resource at a time. The interpreter must therefore be used under the
/// composition's serialized power-control lock; this function validates and
/// performs the single firmware invocation but cannot itself provide that
/// serialization. Absence is explicit so passive platform-managed resources
/// are not confused with successful OSPM control.
public func acpiSetPowerResource<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, powerResource node: AcpiNodeID, on: Bool
) -> Result<AcpiPowerControlInvocation, AcpiDevicePowerControlFailure> {
  guard acpi.kind(of: node) == .powerResource else { return .failure(.wrongNodeKind) }
  return acpiControlMethod(
    &acpi, node: node, name: acpiName(on ? "_ON_" : "_OFF"), arguments: [])
}

/// Invoke `_RST` on a device or reset power resource.
///
/// In a device scope this is the function-level reset surface. In a power
/// resource named by `_PRR` it resets every ACPI-described device referencing
/// that reset resource. The distinction remains in the namespace node the
/// caller passes; this function only enforces that the target is one of those
/// two kinds and that the method has ACPI's zero-argument/no-return shape.
public func acpiResetPowerManagedObject<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, node: AcpiNodeID
) -> Result<AcpiPowerControlInvocation, AcpiDevicePowerControlFailure> {
  guard acpi.kind(of: node) == .device || acpi.kind(of: node) == .powerResource else {
    return .failure(.wrongNodeKind)
  }
  return acpiControlMethod(&acpi, node: node, name: acpiName("_RST"), arguments: [])
}
