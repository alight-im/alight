import TarwinFirmware

// Interrupt-signaled ACPI events (ACPI 6.5 §5.6.9). A Generic Event Device
// (GED) is the namespace boundary between interrupt-controller evidence and
// AML event consumption: its `_CRS` lists the exact interrupt descriptors the
// platform assigns to ACPI events, while `_EVT` or a correctly triggered
// `_Lxx`/`_Exx` method consumes one assertion. This file validates and copies
// that firmware evidence. It does not claim or mask an interrupt controller
// input and does not decide whether a method runs in interrupt context or is
// deferred; those are machine composition decisions.

/// How one Generic Event Device interrupt is consumed.
public enum AcpiGenericEventHandler: Equatable, Sendable {
  /// The zero-argument `_Lxx` or `_Exx` method whose trigger and two-digit
  /// event number exactly match the interrupt descriptor.
  case numbered(AcpiNodeID)
  /// The device's one-argument `_EVT` method. The argument is the interrupt
  /// number, not the descriptor index.
  case event(AcpiNodeID)
}

/// One interrupt descriptor of one Generic Event Device.
///
/// `index` is the zero-based `_CRS` descriptor index that package-form `_PRW`
/// uses for the device. `interrupt` preserves the descriptor's exact number,
/// trigger, polarity, sharing and wake capability. `handler` is already
/// resolved against the device's namespace: for event numbers zero through
/// 254 a matching `_Lxx`/`_Exx` method takes precedence over `_EVT`, exactly
/// as ACPI specifies; larger numbers always use `_EVT`.
public struct AcpiGenericEvent: Equatable, Sendable {
  public let device: AcpiNodeID
  public let index: UInt32
  public let interrupt: AcpiInterruptResource
  public let handler: AcpiGenericEventHandler

  public init(
    device: AcpiNodeID, index: UInt32, interrupt: AcpiInterruptResource,
    handler: AcpiGenericEventHandler
  ) {
    self.device = device
    self.index = index
    self.interrupt = interrupt
    self.handler = handler
  }
}

/// One validated ACPI0013 Generic Event Device and its slice of the flat
/// interrupt-event output.
public struct AcpiGenericEventDevice: Equatable, Sendable {
  public let node: AcpiNodeID
  public let eventMethod: AcpiNodeID
  public let eventStart: Int
  public let eventCount: Int

  public init(node: AcpiNodeID, eventMethod: AcpiNodeID, eventStart: Int, eventCount: Int) {
    self.node = node
    self.eventMethod = eventMethod
    self.eventStart = eventStart
    self.eventCount = eventCount
  }
}

/// How much caller-pinned output `acpiGenericEventDevices` filled.
public struct AcpiGenericEventTables: Equatable, Sendable {
  public let deviceCount: Int
  public let eventCount: Int

  public init(deviceCount: Int, eventCount: Int) {
    self.deviceCount = deviceCount
    self.eventCount = eventCount
  }
}

/// Why Generic Event Device evidence or invocation was not usable.
public enum AcpiGenericEventFailure: UInt8, Equatable, Sendable, Error {
  /// `_CRS` or an event method could not be evaluated.
  case evaluation = 1
  /// The ACPI0013 device lacks the required `_CRS` or `_EVT`, `_CRS` is not
  /// a resource-template Buffer containing only valid one-interrupt extended
  /// Interrupt descriptors, `_EVT` is not a one-argument method, a numbered
  /// event method has the wrong shape, a numbered method contradicts its
  /// descriptor's trigger, or an event method returned a value.
  case malformedDevice = 2
  /// The caller's device or event output storage is too small; nothing was
  /// published.
  case capacity = 3
  /// One event number has duplicate or dual-trigger namespace evidence, or
  /// one interrupt number is claimed twice by one Generic Event Device.
  case conflictingEvent = 4
}

private struct PendingGenericEventDevice {
  let node: AcpiNodeID
  let eventMethod: AcpiNodeID
  var events: [AcpiGenericEvent]
}

private enum AcpiNumberedEventName: Equatable {
  case notEvent
  case malformed
  case event(UInt8, AcpiGPEEventTrigger)
}

private func acpiGenericHexDigit(_ byte: UInt8) -> UInt8? {
  switch byte {
  case UInt8(ascii: "0")...UInt8(ascii: "9"): return byte - UInt8(ascii: "0")
  case UInt8(ascii: "A")...UInt8(ascii: "F"): return byte - UInt8(ascii: "A") + 10
  default: return nil
  }
}

private func acpiNumberedEventName(_ name: [UInt8]?) -> AcpiNumberedEventName {
  guard let name, name.count == 4 else { return .notEvent }
  guard name[0] == UInt8(ascii: "_") else { return .notEvent }
  // `_EVT` is the generic fallback method, not a malformed two-digit `_Exx`
  // name: `V` and `T` are ordinary letters in its separately specified name.
  if name == [UInt8(ascii: "_"), UInt8(ascii: "E"), UInt8(ascii: "V"), UInt8(ascii: "T")] {
    return .notEvent
  }
  let trigger: AcpiGPEEventTrigger
  switch name[1] {
  case UInt8(ascii: "L"): trigger = .level
  case UInt8(ascii: "E"): trigger = .edge
  default: return .notEvent
  }
  guard let high = acpiGenericHexDigit(name[2]), let low = acpiGenericHexDigit(name[3])
  else { return .malformed }
  let number = high << 4 | low
  // ACPI gives the numbered-method fallback to event numbers less than
  // 255. Although two hexadecimal digits can spell FF, event number 255 is
  // outside that rule and remains `_EVT` evidence rather than a numbered
  // method.
  guard number < UInt8.max else { return .notEvent }
  return .event(number, trigger)
}

private struct NumberedEventMethods {
  var level: [AcpiNodeID?] = [AcpiNodeID?](repeating: nil, count: 256)
  var edge: [AcpiNodeID?] = [AcpiNodeID?](repeating: nil, count: 256)
}

/// Validate the `_Lxx`/`_Exx` namespace evidence directly under one GED.
/// Ordinary methods are irrelevant, but the reserved event-name form is exact:
/// a malformed hexadecimal name, a nonzero argument count, duplicate methods
/// or dual-trigger evidence make the device's event evidence unusable rather
/// than leaving dispatch to guess which firmware statement is authoritative.
private func acpiScanNumberedEventMethods<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device: AcpiNodeID
) -> Result<NumberedEventMethods, AcpiGenericEventFailure> {
  var methods = NumberedEventMethods()
  var child = acpi.firstChild(of: device)
  while let node = child {
    defer { child = acpi.nextSibling(of: node) }
    guard case .method(let arguments) = acpi.kind(of: node) else { continue }
    switch acpiNumberedEventName(acpi.name(of: node)) {
    case .notEvent:
      continue
    case .malformed:
      return .failure(.malformedDevice)
    case .event(let number, let trigger):
      guard arguments == 0 else { return .failure(.malformedDevice) }
      let index = Int(number)
      switch trigger {
      case .level:
        guard methods.level[index] == nil, methods.edge[index] == nil else {
          return .failure(.conflictingEvent)
        }
        methods.level[index] = node
      case .edge:
        guard methods.level[index] == nil, methods.edge[index] == nil else {
          return .failure(.conflictingEvent)
        }
        methods.edge[index] = node
      }
    }
  }
  return .success(methods)
}

/// Decode one `_CRS` buffer as the exact list of extended Interrupt
/// descriptors a GED may carry. The small IRQ descriptor is not accepted as
/// GED evidence: ACPI's GED interface names GSIVs, while the small form is a
/// legacy PC-AT IRQ mask and even permits several bits in one descriptor. The
/// extended form used by the ACPI examples carries one 32-bit interrupt number
/// and, when returned by `_CRS`, is required to contain exactly one number.
private func acpiGenericEventInterrupts(
  _ bytes: [UInt8]
) -> Result<[AcpiInterruptResource], AcpiGenericEventFailure> {
  var interrupts: [AcpiInterruptResource] = []
  var at = 0
  while at < bytes.count {
    let tag = bytes[at]
    if tag == 0x79 {
      // End tag: a small item with length byte zero, and the final object of
      // this exact resource template. Bytes after it have no resource meaning.
      guard at + 1 < bytes.count, bytes[at + 1] == 0, at + 2 == bytes.count else {
        return .failure(.malformedDevice)
      }
      return .success(interrupts)
    }
    guard tag == 0x89 else { return .failure(.malformedDevice) }
    guard bytes.count - at >= 3 else { return .failure(.malformedDevice) }
    let length = Int(bytes[at + 1]) | Int(bytes[at + 2]) << 8
    guard length == 6, bytes.count - at - 3 >= length else {
      return .failure(.malformedDevice)
    }
    let body = at + 3
    let flags = bytes[body]
    let count = bytes[body + 1]
    // Bits seven through five are reserved. Bit zero must mark the device as
    // the consumer, and no ResourceSource may follow: the `_EVT` argument is
    // specified as the GSIV number, so a producer-local or source-relative
    // interrupt cannot be reinterpreted as that global number.
    guard flags & 0xe0 == 0, flags & 1 != 0, count == 1 else {
      return .failure(.malformedDevice)
    }
    var number = UInt32(0)
    for index in 0..<4 {
      number |= UInt32(bytes[body + 2 + index]) << UInt32(8 * index)
    }
    for existing in interrupts where existing.number == number {
      return .failure(.conflictingEvent)
    }
    interrupts.append(
      AcpiInterruptResource(
        number: number,
        levelTriggered: flags & 0x02 == 0,
        activeLow: flags & 0x04 != 0,
        shared: flags & 0x08 != 0,
        wakeCapable: flags & 0x10 != 0))
    at = body + length
  }
  return .failure(.malformedDevice)
}

private func acpiReadGenericEventDevice<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device: AcpiNodeID
) -> Result<PendingGenericEventDevice, AcpiGenericEventFailure> {
  guard let eventMethod = acpi.ownObject(device, acpiName("_EVT")),
    case .method(let eventArguments) = acpi.kind(of: eventMethod), eventArguments == 1
  else { return .failure(.malformedDevice) }

  let template: [UInt8]
  switch acpi.ownValue(device, acpiName("_CRS")) {
  case .absent:
    return .failure(.malformedDevice)
  case .failed:
    return .failure(.evaluation)
  case .value(let value):
    guard case .buffer(let buffer) = value else { return .failure(.malformedDevice) }
    template = buffer.bytes
  }

  let interrupts: [AcpiInterruptResource]
  switch acpiGenericEventInterrupts(template) {
  case .success(let decoded): interrupts = decoded
  case .failure(let failure): return .failure(failure)
  }
  let numbered: NumberedEventMethods
  switch acpiScanNumberedEventMethods(&acpi, device: device) {
  case .success(let methods): numbered = methods
  case .failure(let failure): return .failure(failure)
  }

  var events: [AcpiGenericEvent] = []
  events.reserveCapacity(interrupts.count)
  for (index, interrupt) in interrupts.enumerated() {
    var handler = AcpiGenericEventHandler.event(eventMethod)
    if interrupt.number < UInt32(UInt8.max) {
      let eventIndex = Int(interrupt.number)
      if interrupt.levelTriggered {
        if let method = numbered.level[eventIndex] {
          handler = .numbered(method)
        } else if numbered.edge[eventIndex] != nil {
          return .failure(.malformedDevice)
        }
      } else {
        if let method = numbered.edge[eventIndex] {
          handler = .numbered(method)
        } else if numbered.level[eventIndex] != nil {
          return .failure(.malformedDevice)
        }
      }
    }
    events.append(
      AcpiGenericEvent(
        device: device, index: UInt32(index), interrupt: interrupt, handler: handler))
  }
  return .success(
    PendingGenericEventDevice(node: device, eventMethod: eventMethod, events: events))
}

/// Read every ACPI0013 Generic Event Device in namespace order.
///
/// On success `devices` receives one row per device and `events` receives the
/// flat interrupt rows those devices slice into. Every descriptor index is
/// preserved because package-form `_PRW` names that index rather than the
/// interrupt number. A numbered `_Lxx`/`_Exx` handler is selected only when
/// both its number and trigger match the descriptor; `_EVT` remains the exact
/// fallback and is mandatory even when every interrupt has a numbered method.
///
/// Namespace evaluation may allocate and is therefore boot or transition
/// composition work, but the output contract is fixed and atomic: all devices,
/// methods and resource templates validate before the first caller-pinned row
/// is initialized, and failure publishes nothing.
public func acpiGenericEventDevices<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  devices: UnsafeMutableBufferPointer<AcpiGenericEventDevice>,
  events: UnsafeMutableBufferPointer<AcpiGenericEvent>
) -> Result<AcpiGenericEventTables, AcpiGenericEventFailure> {
  var pending: [PendingGenericEventDevice] = []
  var eventCount = 0
  for device in acpi.namespaceObjects(where: { $0 == .device }) {
    guard acpi.hardwareIdentifier(of: device, is: acpiName("ACPI0013")) else { continue }
    switch acpiReadGenericEventDevice(&acpi, device: device) {
    case .success(let row):
      eventCount += row.events.count
      pending.append(row)
    case .failure(let failure):
      return .failure(failure)
    }
  }

  guard pending.count <= devices.count, eventCount <= events.count else {
    return .failure(.capacity)
  }
  var eventAt = 0
  for (deviceIndex, row) in pending.enumerated() {
    let start = eventAt
    for event in row.events {
      events.initializeElement(at: eventAt, to: event)
      eventAt += 1
    }
    devices.initializeElement(
      at: deviceIndex,
      to: AcpiGenericEventDevice(
        node: row.node, eventMethod: row.eventMethod,
        eventStart: start, eventCount: row.events.count))
  }
  return .success(AcpiGenericEventTables(deviceCount: pending.count, eventCount: eventCount))
}

/// Find one interrupt row by the exact package-form `_PRW` evidence: a GED
/// node and zero-based `_CRS` descriptor index.
@_semantics("tarwin.context.any")
public func acpiGenericEvent(
  in rows: UnsafeBufferPointer<AcpiGenericEvent>, count: Int,
  device: AcpiNodeID, index: UInt32
) -> AcpiGenericEvent? {
  guard count >= 0, count <= rows.count else { return nil }
  for rowIndex in 0..<count
  where rows[rowIndex].device == device && rows[rowIndex].index == index {
    return rows[rowIndex]
  }
  return nil
}

/// Find one interrupt row by the GSIV a dispatching interrupt controller
/// reports. The device remains part of the key because different ACPI0013
/// devices own independent `_CRS` lists even when firmware uses the same
/// interrupt-number bytes.
@_semantics("tarwin.context.any")
public func acpiGenericEventForInterrupt(
  in rows: UnsafeBufferPointer<AcpiGenericEvent>, count: Int,
  device: AcpiNodeID, number: UInt32
) -> AcpiGenericEvent? {
  guard count >= 0, count <= rows.count else { return nil }
  for rowIndex in 0..<count
  where rows[rowIndex].device == device && rows[rowIndex].interrupt.number == number {
    return rows[rowIndex]
  }
  return nil
}

/// Invoke the exact handler of one validated interrupt event.
///
/// A numbered `_Lxx`/`_Exx` method takes no arguments, while `_EVT` receives
/// the interrupt's GSIV number. Neither interface has a return value. This
/// function only performs the serialized namespace evaluation; interrupt
/// masking, device-level clearing, deferred execution and Notify routing are
/// machine composition.
public func acpiInvokeGenericEvent<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, event: AcpiGenericEvent
) -> Result<Void, AcpiGenericEventFailure> {
  let result: Result<AcpiValue, AcpiError>
  switch event.handler {
  case .numbered(let method):
    result = acpi.evaluate(method, [])
  case .event(let method):
    result = acpi.evaluate(method, [.integer(UInt64(event.interrupt.number))])
  }
  switch result {
  case .success(.uninitialized): return .success(())
  case .success: return .failure(.malformedDevice)
  case .failure: return .failure(.evaluation)
  }
}
