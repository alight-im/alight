import TarwinFirmware

// ACPI general-purpose event control methods (ACPI 6.5 §5.6.4.1 and §5.6.7).
// The fixed GPE number space is named by methods directly under the root
// `\_GPE` scope; a device whose `_HID` is ACPI0006 owns a separate GPE block
// and names block-relative events with the same `_Lxx`/`_Exx` methods under
// that device. `_Wxx` wake-source methods use the same two exact namespaces
// after `_SWS` supplies their index (ACPI 6.5 §5.6.4.2.2 and §7.4.3). This
// file preserves all of that namespace evidence exactly. It does not read or
// clear hardware registers: the architecture port owns that access, while
// the trigger and method node are the namespace evidence its dispatch and
// wake-source consumption need.

/// Whether one general-purpose event is level- or edge-triggered.
///
/// The trigger is not a hardware guess or policy choice. ACPI encodes it in
/// the method name: `_Lxx` is level-triggered and `_Exx` edge-triggered.
public enum AcpiGPEEventTrigger: UInt8, Equatable, Sendable {
  case level = 0
  case edge = 1
}

/// The number space one GPE event method belongs to.
public enum AcpiGPEEventSpace: Equatable, Sendable {
  /// The system-wide fixed GPE number space methods directly under `\_GPE`
  /// use. `_SWS` under that scope and integer `_PRW` GPE numbers use the
  /// same numbering.
  case fixed
  /// The block-relative number space of one ACPI0006 GPE block device.
  /// `_SWS` and package-form `_PRW` numbers scoped by that device use this
  /// numbering.
  case blockDevice(AcpiNodeID)
}

/// One validated zero-argument GPE event control method.
///
/// `event` is the two hexadecimal digits of the method name and is therefore
/// exactly zero through 255 in this namespace vocabulary. `method` remains a
/// namespace node rather than an evaluated or copied method body; invocation
/// happens only when serialized composition consumes the event.
public struct AcpiGPEEventMethod: Equatable, Sendable {
  public let method: AcpiNodeID
  public let space: AcpiGPEEventSpace
  public let event: UInt8
  public let trigger: AcpiGPEEventTrigger

  public init(
    method: AcpiNodeID, space: AcpiGPEEventSpace,
    event: UInt8, trigger: AcpiGPEEventTrigger
  ) {
    self.method = method
    self.space = space
    self.event = event
    self.trigger = trigger
  }

  /// Whether this row is the method for one event number in one exact
  /// number space. Fixed and block-relative numbers never alias here even
  /// when their bytes are equal.
  @_semantics("tarwin.context.any")
  public func handles(event: UInt8, space: AcpiGPEEventSpace) -> Bool {
    self.event == event && self.space == space
  }
}

/// Why GPE event method evidence or invocation was not usable.
public enum AcpiGPEEventFailure: UInt8, Equatable, Sendable, Error {
  /// A present event method could not be evaluated.
  case evaluation = 1
  /// A method in the reserved event-name form has a malformed hexadecimal
  /// event number, a nonzero argument count, or returned a value even though
  /// ACPI gives event methods no return value.
  case malformedEventMethod = 2
  /// One event number in one number space has more than one event method.
  case conflictingEvent = 3
  /// The caller's output storage is too small; no row was published.
  case capacity = 4
}


/// One validated zero-argument GPE wake-source control method.
///
/// `_Wxx` is the optional method OSPM invokes after `_SWS` names a shared GPE
/// index. The row keeps the exact number space because an index relative to
/// an ACPI0006 block device is not the fixed system-wide index with the same
/// byte value.
public struct AcpiGPEWakeMethod: Equatable, Sendable {
  public let method: AcpiNodeID
  public let space: AcpiGPEEventSpace
  public let event: UInt8

  public init(method: AcpiNodeID, space: AcpiGPEEventSpace, event: UInt8) {
    self.method = method
    self.space = space
    self.event = event
  }

  /// Whether this row is the wake method for one event number in one exact
  /// number space.
  @_semantics("tarwin.context.any")
  public func handles(event: UInt8, space: AcpiGPEEventSpace) -> Bool {
    self.event == event && self.space == space
  }
}

/// Why GPE wake-method evidence or invocation was not usable.
public enum AcpiGPEWakeMethodFailure: UInt8, Equatable, Sendable, Error {
  /// A present wake method could not be evaluated.
  case evaluation = 1
  /// A method in the reserved `_Wxx` form has a malformed hexadecimal event
  /// number, a nonzero argument count, or returned a value even though the
  /// wake-source interface has no result.
  case malformedWakeMethod = 2
  /// The caller's output storage is too small; no row was published.
  case capacity = 3
}

private enum AcpiGPEMethodName: Equatable {
  case notEvent
  case malformed
  case event(UInt8, AcpiGPEEventTrigger)
}

private func acpiGPEHexDigit(_ byte: UInt8) -> UInt8? {
  switch byte {
  case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
  case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
  default: return nil
  }
}

private func acpiGPEMethodName(_ name: [UInt8]?) -> AcpiGPEMethodName {
  guard let name, name.count == 4 else { return .notEvent }
  guard name[0] == UInt8(ascii: "_") else { return .notEvent }
  let trigger: AcpiGPEEventTrigger
  switch name[1] {
  case UInt8(ascii: "L"): trigger = .level
  case UInt8(ascii: "E"): trigger = .edge
  default: return .notEvent
  }
  guard let high = acpiGPEHexDigit(name[2]), let low = acpiGPEHexDigit(name[3])
  else { return .malformed }
  return .event(high << 4 | low, trigger)
}

private enum AcpiGPEWakeMethodName: Equatable {
  case notWakeMethod
  case malformed
  case wake(UInt8)
}

private func acpiGPEWakeMethodName(_ name: [UInt8]?) -> AcpiGPEWakeMethodName {
  guard let name, name.count == 4 else { return .notWakeMethod }
  guard name[0] == UInt8(ascii: "_"), name[1] == UInt8(ascii: "W") else {
    return .notWakeMethod
  }
  guard let high = acpiGPEHexDigit(name[2]), let low = acpiGPEHexDigit(name[3])
  else { return .malformed }
  return .wake(high << 4 | low)
}

private func acpiScanGPEEventMethods<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, scope: AcpiNodeID, space: AcpiGPEEventSpace,
  into rows: inout [AcpiGPEEventMethod]
) -> AcpiGPEEventFailure? {
  var present = [Bool](repeating: false, count: 256)
  var child = acpi.firstChild(of: scope)
  while let node = child {
    defer { child = acpi.nextSibling(of: node) }
    guard case .method(let arguments) = acpi.kind(of: node) else { continue }
    switch acpiGPEMethodName(acpi.name(of: node)) {
    case .notEvent:
      continue
    case .malformed:
      return .malformedEventMethod
    case .event(let event, let trigger):
      guard arguments == 0 else { return .malformedEventMethod }
      guard !present[Int(event)] else { return .conflictingEvent }
      present[Int(event)] = true
      rows.append(
        AcpiGPEEventMethod(method: node, space: space, event: event, trigger: trigger))
    }
  }
  return nil
}

private func acpiScanGPEWakeMethods<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, scope: AcpiNodeID, space: AcpiGPEEventSpace,
  into rows: inout [AcpiGPEWakeMethod]
) -> AcpiGPEWakeMethodFailure? {
  var child = acpi.firstChild(of: scope)
  while let node = child {
    defer { child = acpi.nextSibling(of: node) }
    guard case .method(let arguments) = acpi.kind(of: node) else { continue }
    switch acpiGPEWakeMethodName(acpi.name(of: node)) {
    case .notWakeMethod:
      continue
    case .malformed:
      return .malformedWakeMethod
    case .wake(let event):
      guard arguments == 0 else { return .malformedWakeMethod }
      rows.append(AcpiGPEWakeMethod(method: node, space: space, event: event))
    }
  }
  return nil
}

/// Scan every fixed and GPE-block-device event control method into fixed
/// caller-pinned rows.
///
/// Rows directly under the root `\_GPE` scope are published first in
/// namespace order, followed by the rows of every ACPI0006 device in
/// namespace order. A method is admitted only when its name is exactly `_L`
/// or `_E` followed by two uppercase hexadecimal digits and it takes no
/// arguments. Both trigger forms of one event number, or any other duplicate
/// method for that number in one scope, make the evidence conflicting rather
/// than letting composition choose a trigger. Methods outside these scopes
/// and non-hexadecimal names that are not in the reserved four-character
/// `_Lxx`/`_Exx` form are ignored as ordinary namespace objects.
///
/// Validation completes before the first output row is initialized. Capacity
/// failure publishes nothing. The interpreter may allocate while loading or
/// evaluating firmware, so this is boot/transition-composition work; the
/// copied rows are what interrupt or deferred event dispatch uses afterwards.
public func acpiGPEEventMethods<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  events: UnsafeMutableBufferPointer<AcpiGPEEventMethod>
) -> Result<Int, AcpiGPEEventFailure> {
  var rows: [AcpiGPEEventMethod] = []
  if let fixedScope = acpi.ownObject(acpi.root, acpiName("_GPE")) {
    if let failure = acpiScanGPEEventMethods(&acpi, scope: fixedScope, space: .fixed, into: &rows) {
      return .failure(failure)
    }
  }
  for device in acpi.namespaceObjects(where: { $0 == .device }) {
    guard acpi.hardwareIdentifier(of: device, is: acpiName("ACPI0006")) else { continue }
    if let failure = acpiScanGPEEventMethods(
      &acpi, scope: device, space: .blockDevice(device), into: &rows)
    {
      return .failure(failure)
    }
  }
  guard rows.count <= events.count else { return .failure(.capacity) }
  for (index, row) in rows.enumerated() {
    events.initializeElement(at: index, to: row)
  }
  return .success(rows.count)
}

/// Find one scanned method by exact event number and number space. `count`
/// is the scan's successful row count, not the backing buffer's capacity;
/// rows after that count are uninitialized and are never inspected. This
/// linear small-set lookup inspects every earlier row; a large dispatch
/// composition uses `AcpiGPEEventMethodLookup` over the same copied rows.
@_semantics("tarwin.context.any")
public func acpiGPEEventMethod(
  in rows: UnsafeBufferPointer<AcpiGPEEventMethod>, count: Int,
  event: UInt8, space: AcpiGPEEventSpace
) -> AcpiGPEEventMethod? {
  guard count >= 0, count <= rows.count else { return nil }
  for index in 0..<count where rows[index].handles(event: event, space: space) {
    return rows[index]
  }
  return nil
}

/// Invoke one scanned event method with no arguments.
///
/// ACPI gives `_Lxx` and `_Exx` no return value. A method that returns one is
/// malformed rather than having its value ignored, because the trigger and
/// consumption ordering depend on this being the exact event-handling surface.
/// The caller owns serialization of the interpreter and the decision whether
/// invocation happens in interrupt context or is deferred; this function only
/// performs the validated namespace evaluation.
public func acpiInvokeGPEEvent<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, event: AcpiGPEEventMethod
) -> Result<Void, AcpiGPEEventFailure> {
  switch acpi.evaluate(event.method, []) {
  case .success(.uninitialized): return .success(())
  case .success: return .failure(.malformedEventMethod)
  case .failure: return .failure(.evaluation)
  }
}

/// Scan every fixed and GPE-block-device wake-source control method into
/// fixed caller-pinned rows.
///
/// Rows directly under the root `\_GPE` scope are published first in
/// namespace order, followed by the rows of every ACPI0006 device in
/// namespace order. `_Wxx` uses the same exact uppercase two-digit event
/// vocabulary as `_Lxx`/`_Exx`, but its number is wake-source evidence rather
/// than trigger evidence. Validation completes before the first output row is
/// initialized; capacity failure publishes nothing.
public func acpiGPEWakeMethods<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  methods: UnsafeMutableBufferPointer<AcpiGPEWakeMethod>
) -> Result<Int, AcpiGPEWakeMethodFailure> {
  var rows: [AcpiGPEWakeMethod] = []
  if let fixedScope = acpi.ownObject(acpi.root, acpiName("_GPE")) {
    if let failure = acpiScanGPEWakeMethods(&acpi, scope: fixedScope, space: .fixed, into: &rows) {
      return .failure(failure)
    }
  }
  for device in acpi.namespaceObjects(where: { $0 == .device }) {
    guard acpi.hardwareIdentifier(of: device, is: acpiName("ACPI0006")) else { continue }
    if let failure = acpiScanGPEWakeMethods(
      &acpi, scope: device, space: .blockDevice(device), into: &rows)
    {
      return .failure(failure)
    }
  }
  guard rows.count <= methods.count else { return .failure(.capacity) }
  for (index, row) in rows.enumerated() {
    methods.initializeElement(at: index, to: row)
  }
  return .success(rows.count)
}

/// Find one scanned wake method by exact event number and number space. This
/// linear small-set lookup inspects every earlier row; a large resume
/// composition uses `AcpiGPEWakeMethodLookup` over the same copied rows.
@_semantics("tarwin.context.any")
public func acpiGPEWakeMethod(
  in rows: UnsafeBufferPointer<AcpiGPEWakeMethod>, count: Int,
  event: UInt8, space: AcpiGPEEventSpace
) -> AcpiGPEWakeMethod? {
  guard count >= 0, count <= rows.count else { return nil }
  for index in 0..<count where rows[index].handles(event: event, space: space) {
    return rows[index]
  }
  return nil
}

/// Resolve the exact event number and number space one `_SWS` answer can
/// name. This is shared by the small-set scan helper and the immutable wake
/// lookup so domain and range evidence cannot diverge.
func acpiGPEWakeEventForSystemWakeSource(
  _ source: AcpiSystemWakeSource, blockDevice: AcpiNodeID?
) -> (event: UInt8, space: AcpiGPEEventSpace)? {
  guard let index = source.index, index <= UInt64(UInt8.max) else { return nil }
  let space: AcpiGPEEventSpace
  switch source.domain {
  case .gpe:
    space = .fixed
  case .gpeBlockDevice:
    guard let blockDevice else { return nil }
    space = .blockDevice(blockDevice)
  case .pm1Status:
    return nil
  }
  return (event: UInt8(index), space: space)
}

/// Resolve one `_SWS` answer to the scanned `_Wxx` row in its exact number
/// space.
///
/// `_SWS` preserves only the integer and its domain; the GPE-block caller
/// still knows which ACPI0006 scope it evaluated and passes that node as
/// `blockDevice`. A fixed answer uses the root fixed space, a PM1-status
/// answer has no `_Wxx` method in this namespace and an unknown or above-255
/// index cannot name one of the two-digit methods. No range or domain is
/// silently reinterpreted.
@_semantics("tarwin.context.any")
public func acpiGPEWakeMethodForSystemWakeSource(
  in rows: UnsafeBufferPointer<AcpiGPEWakeMethod>, count: Int,
  source: AcpiSystemWakeSource, blockDevice: AcpiNodeID? = nil
) -> AcpiGPEWakeMethod? {
  guard let resolved = acpiGPEWakeEventForSystemWakeSource(
    source, blockDevice: blockDevice)
  else { return nil }
  return acpiGPEWakeMethod(
    in: rows, count: count, event: resolved.event, space: resolved.space)
}

/// Invoke one scanned `_Wxx` wake-source method with no arguments. The
/// method's defined effect is its wake Notify; the interface supplies no
/// input value and consumes no result.
public func acpiInvokeGPEWakeMethod<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, method: AcpiGPEWakeMethod
) -> Result<Void, AcpiGPEWakeMethodFailure> {
  switch acpi.evaluate(method.method, []) {
  case .success(.uninitialized): return .success(())
  case .success: return .failure(.malformedWakeMethod)
  case .failure: return .failure(.evaluation)
  }
}
