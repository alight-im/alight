import TarwinFirmware

// ACPI per-device system-state power evidence (ACPI 6.5 §7.3.15 through
// §7.3.24 and §7.3.27). These integer objects constrain which device power
// state may be used for a system sleep, wake or configuration access. They
// are evidence for the serialized device power plane, never transitions in
// themselves.

/// One ACPI device's system-state power constraints.
///
/// `s1DState`…`s4DState` are the shallowest device states firmware supports
/// in the corresponding system sleeping states. `s0WakeDState`…`s4WakeDState`
/// are the deepest device states in which wake remains supported. Values are
/// ACPI's exact integer vocabulary: zero through three are D0 through D3,
/// while four in a wake or configuration field is D3cold evidence meaningful
/// only when the platform has `_PR3` support. `inrushCurrent` is true exactly
/// when the device has an `_IRC` object; ACPI gives that object presence-only
/// semantics and OSPM does not evaluate it.
public struct AcpiDevicePowerStateEvidence: Equatable, Sendable {
  /// The namespace device carrying this evidence.
  public let node: AcpiNodeID
  public let inrushCurrent: Bool
  public let s1DState: UInt8?
  public let s2DState: UInt8?
  public let s3DState: UInt8?
  public let s4DState: UInt8?
  public let s0WakeDState: UInt8?
  public let s1WakeDState: UInt8?
  public let s2WakeDState: UInt8?
  public let s3WakeDState: UInt8?
  public let s4WakeDState: UInt8?
  /// `_DSC`: the deepest device state in which configuration objects remain
  /// safe to evaluate, when firmware supplies it.
  public let configurationDState: UInt8?

  public init(
    node: AcpiNodeID, inrushCurrent: Bool,
    s1DState: UInt8?, s2DState: UInt8?, s3DState: UInt8?, s4DState: UInt8?,
    s0WakeDState: UInt8?, s1WakeDState: UInt8?, s2WakeDState: UInt8?,
    s3WakeDState: UInt8?, s4WakeDState: UInt8?, configurationDState: UInt8?
  ) {
    self.node = node
    self.inrushCurrent = inrushCurrent
    self.s1DState = s1DState
    self.s2DState = s2DState
    self.s3DState = s3DState
    self.s4DState = s4DState
    self.s0WakeDState = s0WakeDState
    self.s1WakeDState = s1WakeDState
    self.s2WakeDState = s2WakeDState
    self.s3WakeDState = s3WakeDState
    self.s4WakeDState = s4WakeDState
    self.configurationDState = configurationDState
  }
}

/// How much caller-pinned output `acpiDevicePowerStateEvidence` filled.
public struct AcpiDevicePowerStateEvidenceTables: Equatable, Sendable {
  /// Initialized leading elements of the device output.
  public let deviceCount: Int

  public init(deviceCount: Int) {
    self.deviceCount = deviceCount
  }
}

/// Why ACPI device system-state power evidence could not be read.
public enum AcpiDevicePowerStateEvidenceFailure: UInt8, Equatable, Sendable, Error {
  /// A present integer object could not be evaluated.
  case evaluation = 1
  /// A state object is not an integer in ACPI's defined range, a wake state
  /// is shallower than the corresponding `_SxD`, or `_DSC` names an
  /// unsupported state or D3cold without `_PR3`.
  case malformedStateEvidence = 2
  /// The caller's device output is too small.
  case capacity = 3
}

private struct PendingPowerStateEvidence {
  var s1DState: UInt8?
  var s2DState: UInt8?
  var s3DState: UInt8?
  var s4DState: UInt8?
  var s0WakeDState: UInt8?
  var s1WakeDState: UInt8?
  var s2WakeDState: UInt8?
  var s3WakeDState: UInt8?
  var s4WakeDState: UInt8?
  var configurationDState: UInt8?
  var inrushCurrent = false
  var any = false
}

private func acpiStateEvidenceInteger<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID,
  name: [UInt8], maximum: UInt8
) -> Result<UInt8?, AcpiDevicePowerStateEvidenceFailure> {
  switch acpi.ownValue(node, name) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard let integer = acpiUInt32(value), integer <= UInt32(maximum) else {
      return .failure(.malformedStateEvidence)
    }
    return .success(UInt8(integer))
  }
}

private func acpiDeviceSupportsState<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID, state: UInt8
) -> Bool {
  if state == 0 { return true }
  if state == 4 { return acpi.ownObject(node, acpiName("_PR3")) != nil }
  let control: [UInt8]
  let resources: [UInt8]
  switch state {
  case 1:
    control = acpiName("_PS1")
    resources = acpiName("_PR1")
  case 2:
    control = acpiName("_PS2")
    resources = acpiName("_PR2")
  default:
    control = acpiName("_PS3")
    resources = acpiName("_PR3")
  }
  return acpi.ownObject(node, control) != nil || acpi.ownObject(node, resources) != nil
}

private func acpiReadPowerStateEvidence<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<PendingPowerStateEvidence, AcpiDevicePowerStateEvidenceFailure> {
  var row = PendingPowerStateEvidence()
  row.inrushCurrent = acpi.ownObject(node, acpiName("_IRC")) != nil
  row.any = row.inrushCurrent

  let dNames = [acpiName("_S1D"), acpiName("_S2D"), acpiName("_S3D"), acpiName("_S4D")]
  var dStates: [UInt8?] = []
  dStates.reserveCapacity(4)
  for name in dNames {
    switch acpiStateEvidenceInteger(&acpi, device: node, name: name, maximum: 3) {
    case .success(let value):
      dStates.append(value)
      row.any = row.any || value != nil
    case .failure(let failure): return .failure(failure)
    }
  }
  row.s1DState = dStates[0]
  row.s2DState = dStates[1]
  row.s3DState = dStates[2]
  row.s4DState = dStates[3]

  let wakeNames = [acpiName("_S0W"), acpiName("_S1W"), acpiName("_S2W"), acpiName("_S3W"), acpiName("_S4W")]
  var wakeStates: [UInt8?] = []
  wakeStates.reserveCapacity(5)
  for name in wakeNames {
    switch acpiStateEvidenceInteger(&acpi, device: node, name: name, maximum: 4) {
    case .success(let value):
      wakeStates.append(value)
      row.any = row.any || value != nil
    case .failure(let failure): return .failure(failure)
    }
  }
  row.s0WakeDState = wakeStates[0]
  row.s1WakeDState = wakeStates[1]
  row.s2WakeDState = wakeStates[2]
  row.s3WakeDState = wakeStates[3]
  row.s4WakeDState = wakeStates[4]

  for index in 0..<4 {
    if let shallow = dStates[index], let deep = wakeStates[index + 1], deep < shallow {
      return .failure(.malformedStateEvidence)
    }
  }

  switch acpiStateEvidenceInteger(&acpi, device: node, name: acpiName("_DSC"), maximum: 4) {
  case .success(let value):
    if let value {
      guard acpiDeviceSupportsState(&acpi, device: node, state: value) else {
        return .failure(.malformedStateEvidence)
      }
      row.configurationDState = value
      row.any = true
    }
  case .failure(let failure): return .failure(failure)
  }
  return .success(row)
}

/// Read every ACPI device's `_SxD`, `_SxW`, `_IRC` and `_DSC` evidence in
/// namespace order.
///
/// On success `devices` receives one row for each device carrying any of
/// these objects. `_SxD` values are restricted to D0…D3, while `_SxW` and
/// `_DSC` preserve the value four as D3cold evidence. A present `_SxW` must
/// be at least as deep as the corresponding `_SxD`, as ACPI requires. `_DSC`
/// must name a state the device's `_PSn`/`_PRn` objects support; D3cold is
/// valid only when `_PR3` exists. `_IRC` is not evaluated because ACPI gives
/// it presence-only serialization significance.
///
/// The interpreter allocates while evaluating firmware methods, so this is
/// boot or firmware-table-reload composition work rather than an interrupt
/// or transition hot path. The whole namespace validates before the first
/// output byte is written, and capacity or malformed firmware leaves caller
/// output untouched. The decoder deliberately does not choose a resultant
/// D-state: ACPI's action tables and the machine's wake selection are power
/// plane policy, while these rows are exact firmware constraints.
public func acpiDevicePowerStateEvidence<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  devices: UnsafeMutableBufferPointer<AcpiDevicePowerStateEvidence>
) -> Result<AcpiDevicePowerStateEvidenceTables, AcpiDevicePowerStateEvidenceFailure> {
  var pending: [(AcpiNodeID, PendingPowerStateEvidence)] = []
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    switch acpiReadPowerStateEvidence(&acpi, device: node) {
    case .success(let row):
      if row.any { pending.append((node, row)) }
    case .failure(let failure): return .failure(failure)
    }
  }

  guard pending.count <= devices.count else { return .failure(.capacity) }
  for (index, row) in pending.enumerated() {
    let evidence = row.1
    devices.initializeElement(
      at: index,
      to: AcpiDevicePowerStateEvidence(
        node: row.0, inrushCurrent: evidence.inrushCurrent,
        s1DState: evidence.s1DState, s2DState: evidence.s2DState,
        s3DState: evidence.s3DState, s4DState: evidence.s4DState,
        s0WakeDState: evidence.s0WakeDState, s1WakeDState: evidence.s1WakeDState,
        s2WakeDState: evidence.s2WakeDState, s3WakeDState: evidence.s3WakeDState,
        s4WakeDState: evidence.s4WakeDState,
        configurationDState: evidence.configurationDState))
  }
  return .success(AcpiDevicePowerStateEvidenceTables(deviceCount: pending.count))
}
