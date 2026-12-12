import TarwinFirmware

// ACPI fan devices (ACPI 6.5 §11.3) are the firmware's active-cooling
// actuators. A PNP0C0B device carrying the complete `_FIF`/`_FPS`/`_FSL`/`_FST`
// object set is the advanced control interface; a device missing any of them
// falls back to ACPI 1.0 simple control, in which the fan is assumed running
// while it is in D0. This file preserves that boundary exactly: the cold scan
// publishes validated capability and performance-state evidence, the runtime
// functions invoke `_FSL` and `_FST` with the exact argument and return shapes,
// and the Notify arithmetic classifies the one device-specific value. Which
// thermal zone or active relationship engages a performance state, the linear
// noise/power interpolation ACPI describes, and any cooling policy remain
// machine composition.

/// How one PNP0C0B fan device is controlled.
public enum AcpiFanSupport: UInt8, Equatable, Sendable {
  /// At least one of `_FIF`, `_FPS`, `_FSL` or `_FST` is absent, so ACPI
  /// directs OSPM to ACPI 1.0 simple fan control: the fan is assumed to be in
  /// operation while the device is in D0. Partial object evidence is not
  /// consumed because the specification defines no partial interface.
  case simple = 0
  /// All four fan objects exist and their evidence validated, so the
  /// performance-state interface of `_FSL`/`_FST` is available.
  case advanced = 1
}

/// One fan performance state of an advanced fan's `_FPS` list, in firmware
/// order. Numeric fields are the exact ACPI DWORDs.
public struct AcpiFanPerformanceState: Equatable, Sendable {
  /// The trip-point field value ACPI defines for a performance state that
  /// does not correspond to a specific active cooling trip point.
  public static let noTripPoint: UInt32 = 0xffff_ffff
  /// The noise-level or power field value ACPI defines for a field the
  /// platform did not populate.
  public static let unpopulated: UInt32 = 0xffff_ffff

  /// The exact `_FSL` level argument that engages this performance state.
  /// With fine-grained control this is a percentage of maximum speed zero
  /// through 100; without it the value is opaque firmware evidence.
  public let control: UInt32
  /// The active cooling trip point number zero through nine this state
  /// corresponds to, or `noTripPoint` exactly.
  public let tripPoint: UInt32
  /// Fan speed in revolutions per minute in this performance state.
  public let speed: UInt32
  /// Noise in tenths of decibels, or `unpopulated` exactly.
  public let noiseLevel: UInt32
  /// Power consumption in milliwatts, or `unpopulated` exactly.
  public let power: UInt32

  public init(control: UInt32, tripPoint: UInt32, speed: UInt32, noiseLevel: UInt32, power: UInt32)
  {
    self.control = control
    self.tripPoint = tripPoint
    self.speed = speed
    self.noiseLevel = noiseLevel
    self.power = power
  }
}

/// One PNP0C0B fan device in namespace order, with its validated `_FIF`
/// capability evidence and a slice of the flat caller-pinned performance-state
/// output. A simple fan carries no capability evidence and no states: ACPI
/// gives it no objects to read, so every field is at its zero value.
public struct AcpiFan: Equatable, Sendable {
  public let node: AcpiNodeID
  public let support: AcpiFanSupport
  /// `_FIF` fine-grain control: `_FSL` accepts any level zero through 100 as
  /// a percentage of maximum speed rather than only `_FPS` control values.
  public let fineGrainControl: Bool
  /// `_FIF` step size in percentage points, exact. ACPI bounds the value to
  /// one through nine only for a fine-grained fan.
  public let stepSize: UInt32
  /// `_FIF` low-speed notification support: the platform issues Notify 0x80
  /// when it detects a low or errant fan speed.
  public let lowSpeedNotification: Bool
  /// Start position and count of this fan's rows in the flat
  /// performance-state output, in `_FPS` list order.
  public let stateStart: Int
  public let stateCount: Int

  public init(
    node: AcpiNodeID, support: AcpiFanSupport, fineGrainControl: Bool, stepSize: UInt32,
    lowSpeedNotification: Bool, stateStart: Int, stateCount: Int
  ) {
    self.node = node
    self.support = support
    self.fineGrainControl = fineGrainControl
    self.stepSize = stepSize
    self.lowSpeedNotification = lowSpeedNotification
    self.stateStart = stateStart
    self.stateCount = stateCount
  }
}

/// The counts a successful fan scan published.
public struct AcpiFanTables: Equatable, Sendable {
  public let fanCount: Int
  public let stateCount: Int

  public init(fanCount: Int, stateCount: Int) {
    self.fanCount = fanCount
    self.stateCount = stateCount
  }
}

/// The exact `_FST` status of one advanced fan.
public struct AcpiFanStatus: Equatable, Sendable {
  /// The speed field value ACPI defines for a fan that does not support
  /// speed reporting.
  public static let unreported: UInt32 = 0xffff_ffff

  /// The control value currently operating the fan: zero when the fan is
  /// not operating, otherwise the exact level argument of the `_FSL`
  /// evaluation that set it.
  public let control: UInt32
  /// The current speed in revolutions per minute, or `unreported` exactly.
  public let speed: UInt32

  public init(control: UInt32, speed: UInt32) {
    self.control = control
    self.speed = speed
  }
}

/// Why fan evidence could not be decoded or a fan operation could not run.
public enum AcpiFanFailure: UInt8, Equatable, Sendable, Error {
  /// Firmware evaluation failed or exceeded the interpreter budget.
  case evaluation = 1
  /// Package shape, revision, field vocabulary, trip-point uniqueness,
  /// method shape or return shape violates ACPI's fan-device interface.
  case malformedFan = 2
  /// Caller-pinned row or performance-state output is too small.
  case capacity = 3
  /// A runtime operation named a node that is not a device or lacks the
  /// object.
  case absent = 4
  /// The caller asked for a control input outside the range ACPI defines,
  /// so no firmware method was invoked.
  case invalidInput = 5
}

/// What one PNP0C0B fan Notify means.
public enum AcpiFanNotify: Equatable, Sendable {
  /// Notify 0x80: OSPM is to evaluate `_FST` for the fan's current speed.
  /// When the fan's `_FIF` declares low-speed notification support this is
  /// also the platform's low or errant speed report; the two meanings share
  /// the one response the specification defines.
  case speedStatus
  /// Any other notification value is outside ACPI's fan-device contract.
  case unsupported(UInt64)
}

/// Classify one fan-device Notify. The node binding, the `_FST` evaluation
/// and any cooling response are machine composition; this arithmetic
/// preserves only the exact device-specific value ACPI defines.
@_semantics("tarwin.context.any")
public func acpiFanNotify(value: UInt64) -> AcpiFanNotify {
  switch value {
  case 0x80: return .speedStatus
  default: return .unsupported(value)
  }
}

private struct PendingFanState {
  var control: UInt32
  var tripPoint: UInt32
  var speed: UInt32
  var noiseLevel: UInt32
  var power: UInt32
}

private struct PendingFan {
  let node: AcpiNodeID
  var support: AcpiFanSupport = .simple
  var fineGrain = false
  var stepSize: UInt32 = 0
  var lowSpeedNotification = false
  var states: [PendingFanState] = []
}

private func acpiFanValue<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID, name: [UInt8]
) -> Result<AcpiValue?, AcpiFanFailure> {
  switch acpi.ownValue(node, name) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value): return .success(value)
  }
}

private func acpiFanDword<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> UInt32? {
  guard let plain = acpi.plain(value) else { return nil }
  return acpiUInt32(plain)
}

/// Decode the `_FIF` package: exactly four integers, revision zero, the two
/// booleans as integer-zero/nonzero evidence, and a step size inside ACPI's
/// one-through-nine bound whenever fine-grained control is nonzero.
private func acpiFanInformation<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, value: AcpiValue,
  fineGrain: inout Bool, stepSize: inout UInt32, lowSpeedNotification: inout Bool
) -> Bool {
  guard case .package(let package) = value, package.elements.count == 4,
    let revision = acpiFanDword(&acpi, package.elements[0]),
    let fine = acpiFanDword(&acpi, package.elements[1]),
    let step = acpiFanDword(&acpi, package.elements[2]),
    let notification = acpiFanDword(&acpi, package.elements[3])
  else { return false }
  guard revision == 0 else { return false }
  if fine != 0, step < 1 || step > 9 { return false }
  fineGrain = fine != 0
  stepSize = step
  lowSpeedNotification = notification != 0
  return true
}

/// Decode one `_FPS` list: a revision-zero first integer followed by
/// performance-state packages of exactly five DWORD integers. Trip points
/// are zero through nine or exactly the no-trip-point marker, no two entries
/// share one trip-point number, and a fine-grained fan's control values stay
/// inside the zero-through-100 percentage domain.
private func acpiFanPerformanceStates<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, value: AcpiValue, fineGrain: Bool
) -> [PendingFanState]? {
  guard case .package(let package) = value, !package.elements.isEmpty,
    let revision = acpiFanDword(&acpi, package.elements[0]), revision == 0
  else { return nil }
  var states: [PendingFanState] = []
  states.reserveCapacity(package.elements.count - 1)
  for element in package.elements.dropFirst() {
    guard case .package(let state) = element, state.elements.count == 5,
      let control = acpiFanDword(&acpi, state.elements[0]),
      let tripPoint = acpiFanDword(&acpi, state.elements[1]),
      let speed = acpiFanDword(&acpi, state.elements[2]),
      let noiseLevel = acpiFanDword(&acpi, state.elements[3]),
      let power = acpiFanDword(&acpi, state.elements[4])
    else { return nil }
    let noTrip = tripPoint == AcpiFanPerformanceState.noTripPoint
    guard noTrip || tripPoint <= 9 else { return nil }
    if fineGrain, control > 100 { return nil }
    if !noTrip {
      for prior in states where prior.tripPoint == tripPoint { return nil }
    }
    states.append(
      PendingFanState(
        control: control, tripPoint: tripPoint, speed: speed, noiseLevel: noiseLevel,
        power: power))
  }
  return states
}

private func acpiFanMethod<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID, name: [UInt8], arguments: Int
) -> Bool? {
  guard let method = acpi.ownObject(node, name) else { return nil }
  return acpi.argumentCount(of: method) == arguments
}

/// Read one PNP0C0B device. A nil success means the device carries none of
/// the four fan objects and is a simple fan; complete object presence is the
/// advanced interface and validates strictly.
private func acpiPendingFan<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<PendingFan, AcpiFanFailure> {
  var row = PendingFan(node: node)
  let informationPresent = acpi.ownObject(node, acpiName("_FIF")) != nil
  let statesPresent = acpi.ownObject(node, acpiName("_FPS")) != nil
  let setLevelPresent = acpi.ownObject(node, acpiName("_FSL")) != nil
  let statusPresent = acpi.ownObject(node, acpiName("_FST")) != nil
  guard informationPresent, statesPresent, setLevelPresent, statusPresent else {
    return .success(row)
  }
  // `_FSL` takes exactly one level argument and `_FST` none; a wrong shape
  // is malformed firmware rather than the simple fallback, because the
  // specification's fallback covers absence, never a malformed present object.
  guard acpiFanMethod(&acpi, device: node, name: acpiName("_FSL"), arguments: 1) == true,
    acpiFanMethod(&acpi, device: node, name: acpiName("_FST"), arguments: 0) == true
  else { return .failure(.malformedFan) }

  let informationValue: AcpiValue?
  switch acpiFanValue(&acpi, device: node, name: acpiName("_FIF")) {
  case .success(let value): informationValue = value
  case .failure(let failure): return .failure(failure)
  }
  guard let informationValue,
    acpiFanInformation(
      &acpi, value: informationValue, fineGrain: &row.fineGrain, stepSize: &row.stepSize,
      lowSpeedNotification: &row.lowSpeedNotification)
  else { return .failure(.malformedFan) }

  let statesValue: AcpiValue?
  switch acpiFanValue(&acpi, device: node, name: acpiName("_FPS")) {
  case .success(let value): statesValue = value
  case .failure(let failure): return .failure(failure)
  }
  guard let statesValue, let states = acpiFanPerformanceStates(
    &acpi, value: statesValue, fineGrain: row.fineGrain)
  else { return .failure(.malformedFan) }
  row.states = states
  row.support = .advanced
  return .success(row)
}

/// Read every ACPI fan device's control evidence in namespace order.
///
/// A PNP0C0B device missing any of `_FIF`, `_FPS`, `_FSL` or `_FST` publishes
/// as a simple fan exactly as ACPI's fallback rule states; one carrying all
/// four publishes validated `_FIF` capabilities and the complete `_FPS` list
/// in firmware order. Evaluation is cold-boot work; every fan validates
/// before output publication, and capacity or malformed firmware leaves all
/// output buffers untouched.
public func acpiFans<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  fans: UnsafeMutableBufferPointer<AcpiFan>,
  states: UnsafeMutableBufferPointer<AcpiFanPerformanceState>
) -> Result<AcpiFanTables, AcpiFanFailure> {
  var pending: [PendingFan] = []
  var stateCount = 0
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    guard acpi.hardwareIdentifier(of: node, is: Array("PNP0C0B".utf8)) else { continue }
    switch acpiPendingFan(&acpi, device: node) {
    case .failure(let failure): return .failure(failure)
    case .success(let row):
      stateCount += row.states.count
      pending.append(row)
    }
  }
  guard pending.count <= fans.count, stateCount <= states.count else {
    return .failure(.capacity)
  }
  var stateAt = 0
  for (index, row) in pending.enumerated() {
    let first = stateAt
    for state in row.states {
      states.initializeElement(
        at: stateAt,
        to: AcpiFanPerformanceState(
          control: state.control, tripPoint: state.tripPoint, speed: state.speed,
          noiseLevel: state.noiseLevel, power: state.power))
      stateAt += 1
    }
    fans.initializeElement(
      at: index,
      to: AcpiFan(
        node: row.node, support: row.support, fineGrainControl: row.fineGrain,
        stepSize: row.stepSize, lowSpeedNotification: row.lowSpeedNotification,
        stateStart: first, stateCount: row.states.count))
  }
  return .success(AcpiFanTables(fanCount: pending.count, stateCount: stateCount))
}

/// Evaluate one fan's `_FST` status object.
///
/// The returned control and speed are the exact ACPI DWORDs: a control of
/// zero is a fan that is not operating, and a speed of all ones remains the
/// specification's not-reported marker. A device whose fan object set is
/// incomplete is absent here exactly as it is absent to the composition:
/// simple-control firmware has no status interface to evaluate.
public func acpiFanStatus<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, fan node: AcpiNodeID
) -> Result<AcpiFanStatus, AcpiFanFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  guard let method = acpi.ownObject(node, acpiName("_FST")) else { return .failure(.absent) }
  guard acpi.argumentCount(of: method) == 0 else { return .failure(.malformedFan) }
  switch acpi.evaluate(method) {
  case .failure: return .failure(.evaluation)
  case .success(let value):
    guard case .package(let package) = value, package.elements.count == 3,
      let revision = acpiFanDword(&acpi, package.elements[0]), revision == 0,
      let control = acpiFanDword(&acpi, package.elements[1]),
      let speed = acpiFanDword(&acpi, package.elements[2])
    else { return .failure(.malformedFan) }
    return .success(AcpiFanStatus(control: control, speed: speed))
  }
}

/// Invoke one fan's `_FSL` control method with the exact level argument.
///
/// `fineGrainControl` is the fan row's `_FIF` evidence: with it the level is
/// a percentage and a value above 100 is outside the domain ACPI defines, so
/// firmware is never invoked; without it the level is an opaque `_FPS`
/// control value whose only validation belongs to the platform. A successful
/// invocation is evidence that firmware completed the method, not that the
/// fan reached the requested speed; the composition reads `_FST` for that.
public func acpiInvokeFanSetLevel<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, fan node: AcpiNodeID, level: UInt32,
  fineGrainControl: Bool = false
) -> Result<Void, AcpiFanFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  guard !fineGrainControl || level <= 100 else { return .failure(.invalidInput) }
  guard let method = acpi.ownObject(node, acpiName("_FSL")) else { return .failure(.absent) }
  guard acpi.argumentCount(of: method) == 1 else { return .failure(.malformedFan) }
  switch acpi.evaluate(method, [.integer(UInt64(level))]) {
  case .failure: return .failure(.evaluation)
  case .success(.uninitialized): return .success(())
  case .success: return .failure(.malformedFan)
  }
}
