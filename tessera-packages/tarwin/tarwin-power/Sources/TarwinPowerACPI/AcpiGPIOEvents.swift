import TarwinFirmware

// GPIO-signaled ACPI events (ACPI 6.5 §5.6.5). A GPIO controller's `_AEI`
// object names the interrupt-connection descriptors whose pins are ACPI event
// inputs rather than ordinary consumer GPIO. This file validates that exact
// resource-template evidence, expands the pins into fixed rows and resolves
// the `_EVT`/numbered-method interface. It does not claim a GPIO line, program
// a controller register, mask or acknowledge an interrupt, defer AML execution
// or route the Notify methods firmware may issue; those remain machine and
// GPIO-controller composition.

/// The polarity of one GPIO interrupt-connection descriptor.
public enum AcpiGPIOEventPolarity: UInt8, Equatable, Sendable {
  /// The interrupt is sampled while the signal is high.
  case activeHigh = 0
  /// The interrupt is sampled while the signal is low.
  case activeLow = 1
  /// The edge-triggered interrupt is sampled on both signal transitions.
  case activeBoth = 2
}

/// How one GPIO-signaled ACPI event is consumed.
public enum AcpiGPIOEventHandler: Equatable, Sendable {
  /// The zero-argument `_Lxx` or `_Exx` method whose trigger and two-digit
  /// event number exactly match the pin and descriptor trigger.
  case numbered(AcpiNodeID)
  /// The controller's one-argument `_EVT` method. The argument is the
  /// controller-relative pin number, not the `_AEI` descriptor index.
  case event(AcpiNodeID)
}

/// One GPIO Interrupt Connection descriptor in a controller's `_AEI`.
///
/// `index` is the zero-based descriptor index that package-form `_PRW` uses.
/// The flat pin rows belonging to this descriptor are
/// `pinStart ..< pinStart + pinCount`; pin number `0xffff` is ACPI's no-pin
/// marker and is not present in those rows. `pinConfiguration` is the exact
/// descriptor byte, including vendor-defined values in `0x80...0xff`, and
/// `debounceTimeout` is the exact descriptor field in hundredths of a
/// millisecond. Vendor data is controller-driver evidence and is not copied
/// into the power-event row.
public struct AcpiGPIOEventDescriptor: Equatable, Sendable {
  public let controller: AcpiNodeID
  public let index: UInt32
  public let pinStart: Int
  public let pinCount: Int
  public let trigger: AcpiGPEEventTrigger
  public let polarity: AcpiGPIOEventPolarity
  public let shared: Bool
  public let wakeCapable: Bool
  public let pinConfiguration: UInt8
  public let debounceTimeout: UInt16

  public init(
    controller: AcpiNodeID, index: UInt32, pinStart: Int, pinCount: Int,
    trigger: AcpiGPEEventTrigger, polarity: AcpiGPIOEventPolarity,
    shared: Bool, wakeCapable: Bool, pinConfiguration: UInt8,
    debounceTimeout: UInt16
  ) {
    self.controller = controller
    self.index = index
    self.pinStart = pinStart
    self.pinCount = pinCount
    self.trigger = trigger
    self.polarity = polarity
    self.shared = shared
    self.wakeCapable = wakeCapable
    self.pinConfiguration = pinConfiguration
    self.debounceTimeout = debounceTimeout
  }
}

/// One usable pin of one `_AEI` interrupt descriptor.
///
/// `descriptorIndex` remains the package-form `_PRW` evidence while `pin` is
/// the controller-relative number interrupt dispatch and `_EVT` use. `handler`
/// is already resolved: for pins zero through 254 a correctly triggered
/// `_Lxx`/`_Exx` method takes precedence over `_EVT`; pin 255 and larger pins
/// always use `_EVT`.
public struct AcpiGPIOEventPin: Equatable, Sendable {
  public let controller: AcpiNodeID
  public let descriptorIndex: UInt32
  public let pin: UInt16
  public let handler: AcpiGPIOEventHandler

  public init(
    controller: AcpiNodeID, descriptorIndex: UInt32, pin: UInt16,
    handler: AcpiGPIOEventHandler
  ) {
    self.controller = controller
    self.descriptorIndex = descriptorIndex
    self.pin = pin
    self.handler = handler
  }
}

/// One GPIO controller publishing ACPI event evidence and its slice of the
/// flat descriptor output.
public struct AcpiGPIOEventDevice: Equatable, Sendable {
  public let node: AcpiNodeID
  public let eventMethod: AcpiNodeID
  public let descriptorStart: Int
  public let descriptorCount: Int

  public init(
    node: AcpiNodeID, eventMethod: AcpiNodeID,
    descriptorStart: Int, descriptorCount: Int
  ) {
    self.node = node
    self.eventMethod = eventMethod
    self.descriptorStart = descriptorStart
    self.descriptorCount = descriptorCount
  }
}

/// How much caller-pinned output `acpiGPIOEventDevices` filled.
public struct AcpiGPIOEventTables: Equatable, Sendable {
  public let deviceCount: Int
  public let descriptorCount: Int
  public let pinCount: Int

  public init(deviceCount: Int, descriptorCount: Int, pinCount: Int) {
    self.deviceCount = deviceCount
    self.descriptorCount = descriptorCount
    self.pinCount = pinCount
  }
}

/// Why GPIO-signaled event evidence or invocation was not usable.
public enum AcpiGPIOEventFailure: UInt8, Equatable, Sendable, Error {
  /// `_AEI` or an event method could not be evaluated.
  case evaluation = 1
  /// `_AEI` is absent or not a resource-template Buffer containing only
  /// valid GPIO Interrupt Connection descriptors for this controller, `_EVT`
  /// is absent or not a one-argument method, a numbered event method has the
  /// wrong shape, a numbered method contradicts the descriptor trigger, or an
  /// event method returned a value.
  case malformedController = 2
  /// The caller's device, descriptor or pin output storage is too small;
  /// nothing was published.
  case capacity = 3
  /// One pin is claimed twice or one event number has duplicate or
  /// dual-trigger namespace evidence.
  case conflictingEvent = 4
}

enum AcpiGPIOEventTemplateFailure: UInt8, Equatable, Error {
  case malformed = 1
  case conflicting = 2
}

struct AcpiGPIOEventTemplateDescriptor {
  let index: UInt32
  let trigger: AcpiGPEEventTrigger
  let polarity: AcpiGPIOEventPolarity
  let shared: Bool
  let wakeCapable: Bool
  let pinConfiguration: UInt8
  let debounceTimeout: UInt16
  var pins: [UInt16]
}

private func acpiGPIOLittle16(_ bytes: [UInt8], _ at: Int) -> Int {
  Int(bytes[at]) | Int(bytes[at + 1]) << 8
}

/// Whether one controller uses a usable pin twice. GPIO pins are 16-bit
/// keys. Counts inside a small constant bound use direct comparison; beyond
/// it two byte-wise radix passes order copies in time proportional to the
/// pin count without depending on hash quality or changing the descriptor
/// and pin order firmware published. The no-pin marker is not present in
/// these rows.
private func acpiHasDuplicateGPIOEventPins(
  _ descriptors: [AcpiGPIOEventTemplateDescriptor]
) -> Bool {
  var pinCount = 0
  for descriptor in descriptors { pinCount += descriptor.pins.count }
  guard pinCount > 1 else { return false }
  var keys: [UInt16] = []
  keys.reserveCapacity(pinCount)
  for descriptor in descriptors { keys += descriptor.pins }
  if keys.count <= 16 {
    for first in 0..<keys.count {
      for second in first + 1..<keys.count where keys[first] == keys[second] {
        return true
      }
    }
    return false
  }
  var scratch = [UInt16](repeating: 0, count: keys.count)
  var positions = [Int](repeating: 0, count: 256)
  for shift in [0, 8] {
    for digit in 0..<256 { positions[digit] = 0 }
    for key in keys {
      positions[Int((key >> UInt16(shift)) & 0xff)] += 1
    }
    var sum = 0
    for digit in 0..<256 {
      let count = positions[digit]
      positions[digit] = sum
      sum += count
    }
    for key in keys {
      let digit = Int((key >> UInt16(shift)) & 0xff)
      scratch[positions[digit]] = key
      positions[digit] += 1
    }
    swap(&keys, &scratch)
  }
  for index in 1..<keys.count where keys[index] == keys[index - 1] {
    return true
  }
  return false
}

/// Decode the exact GPIO Interrupt Connection descriptor list of one `_AEI`
/// template. The parser is shared with package-form `_PRW` validation because
/// that object names the same descriptor indexes. Resource-source resolution
/// is part of the evidence: `_AEI` designates pins of the controller whose
/// scope carries it, so a descriptor naming another device is not event
/// evidence for this controller.
func acpiGPIOEventTemplateDescriptors<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, controller: AcpiNodeID, template bytes: [UInt8]
) -> Result<[AcpiGPIOEventTemplateDescriptor], AcpiGPIOEventTemplateFailure> {
  var descriptors: [AcpiGPIOEventTemplateDescriptor] = []
  var at = 0
  while at < bytes.count {
    if bytes[at] == 0x79 {
      // End tag: a small item with length byte zero, and the final object of
      // this exact resource template. Bytes after it have no resource meaning.
      guard at + 1 < bytes.count, bytes[at + 1] == 0, at + 2 == bytes.count else {
        return .failure(.malformed)
      }
      guard !acpiHasDuplicateGPIOEventPins(descriptors) else {
        return .failure(.conflicting)
      }
      return .success(descriptors)
    }
    guard bytes[at] == 0x8c, bytes.count - at >= 3 else { return .failure(.malformed) }
    let length = Int(bytes[at + 1]) | Int(bytes[at + 2]) << 8
    guard length >= 22, bytes.count - at - 3 >= length else { return .failure(.malformed) }
    let end = at + 3 + length

    // Fixed descriptor fields. Offsets in the resource template format are
    // relative to the descriptor tag byte, not to the body.
    guard bytes[at + 3] == 1, bytes[at + 4] == 0 else { return .failure(.malformed) }
    let generalLow = bytes[at + 5]
    guard bytes[at + 6] == 0, generalLow & 0xfe == 0, generalLow & 1 != 0 else {
      return .failure(.malformed)
    }
    let interruptLow = bytes[at + 7]
    guard bytes[at + 8] == 0, interruptLow & 0xe0 == 0 else { return .failure(.malformed) }
    let polarityValue = (interruptLow >> 1) & 0x03
    guard polarityValue != 0x03, polarityValue != 0x02 || interruptLow & 1 != 0 else {
      return .failure(.malformed)
    }
    let polarity: AcpiGPIOEventPolarity
    switch polarityValue {
    case 0: polarity = .activeHigh
    case 1: polarity = .activeLow
    default: polarity = .activeBoth
    }
    let pinConfiguration = bytes[at + 9]
    guard pinConfiguration <= 0x03 || pinConfiguration >= 0x80 else {
      return .failure(.malformed)
    }
    guard bytes[at + 16] == 0 else { return .failure(.malformed) }

    let pinTableOffset = acpiGPIOLittle16(bytes, at + 14)
    let sourceOffset = acpiGPIOLittle16(bytes, at + 17)
    let vendorOffset = acpiGPIOLittle16(bytes, at + 19)
    let vendorLength = acpiGPIOLittle16(bytes, at + 21)
    guard pinTableOffset >= 23, sourceOffset >= pinTableOffset,
      vendorOffset >= sourceOffset, vendorOffset + vendorLength == end - at,
      (sourceOffset - pinTableOffset) & 1 == 0, sourceOffset - pinTableOffset >= 2
    else { return .failure(.malformed) }

    var source = Array(bytes[(at + sourceOffset)..<(at + vendorOffset)])
    if source.last == 0 { source.removeLast() }
    guard !source.isEmpty, !source.contains(0),
      acpi.lookup(source, from: controller) == controller
    else { return .failure(.malformed) }

    var pins: [UInt16] = []
    pins.reserveCapacity((sourceOffset - pinTableOffset) / 2)
    var pinAt = at + pinTableOffset
    while pinAt < at + sourceOffset {
      let pin = UInt16(bytes[pinAt]) | UInt16(bytes[pinAt + 1]) << 8
      pinAt += 2
      // ACPI defines 0xffff as No Pin. It is ignored rather than claimed as
      // an event input or passed to `_EVT`.
      guard pin != UInt16.max else { continue }
      pins.append(pin)
    }

    descriptors.append(
      AcpiGPIOEventTemplateDescriptor(
        index: UInt32(descriptors.count),
        trigger: interruptLow & 1 == 0 ? .level : .edge,
        polarity: polarity,
        shared: interruptLow & 0x08 != 0,
        wakeCapable: interruptLow & 0x10 != 0,
        pinConfiguration: pinConfiguration,
        debounceTimeout: UInt16(acpiGPIOLittle16(bytes, at + 12)),
        pins: pins))
    at = end
  }
  return .failure(.malformed)
}

private struct PendingGPIOEventDevice {
  let node: AcpiNodeID
  let eventMethod: AcpiNodeID
  var descriptors: [AcpiGPIOEventTemplateDescriptor]
  var handlers: [[AcpiGPIOEventHandler]]
}

private func acpiGPIOEventHandler(
  pin: UInt16, trigger: AcpiGPEEventTrigger, eventMethod: AcpiNodeID,
  numbered: AcpiNumberedEventMethods
) -> Result<AcpiGPIOEventHandler, AcpiGPIOEventFailure> {
  guard pin < UInt16(UInt8.max) else { return .success(.event(eventMethod)) }
  let eventIndex = Int(pin)
  switch trigger {
  case .level:
    if let method = numbered.level[eventIndex] { return .success(.numbered(method)) }
    guard numbered.edge[eventIndex] == nil else { return .failure(.malformedController) }
  case .edge:
    if let method = numbered.edge[eventIndex] { return .success(.numbered(method)) }
    guard numbered.level[eventIndex] == nil else { return .failure(.malformedController) }
  }
  return .success(.event(eventMethod))
}

private func acpiReadGPIOEventDevice<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device: AcpiNodeID
) -> Result<PendingGPIOEventDevice, AcpiGPIOEventFailure> {
  guard let eventMethod = acpi.ownObject(device, acpiName("_EVT")),
    case .method(let eventArguments) = acpi.kind(of: eventMethod), eventArguments == 1
  else { return .failure(.malformedController) }

  let template: [UInt8]
  switch acpi.ownValue(device, acpiName("_AEI")) {
  case .absent:
    return .failure(.malformedController)
  case .failed:
    return .failure(.evaluation)
  case .value(let value):
    guard case .buffer(let buffer) = value else { return .failure(.malformedController) }
    template = buffer.bytes
  }

  let descriptors: [AcpiGPIOEventTemplateDescriptor]
  switch acpiGPIOEventTemplateDescriptors(&acpi, controller: device, template: template) {
  case .success(let decoded): descriptors = decoded
  case .failure(.malformed): return .failure(.malformedController)
  case .failure(.conflicting): return .failure(.conflictingEvent)
  }
  let numbered: AcpiNumberedEventMethods
  switch acpiScanNumberedEventMethods(&acpi, device: device) {
  case .success(let methods): numbered = methods
  case .failure(.malformed): return .failure(.malformedController)
  case .failure(.conflicting): return .failure(.conflictingEvent)
  }

  var handlers: [[AcpiGPIOEventHandler]] = []
  handlers.reserveCapacity(descriptors.count)
  for descriptor in descriptors {
    var row: [AcpiGPIOEventHandler] = []
    row.reserveCapacity(descriptor.pins.count)
    for pin in descriptor.pins {
      switch acpiGPIOEventHandler(
        pin: pin, trigger: descriptor.trigger,
        eventMethod: eventMethod, numbered: numbered)
      {
      case .success(let handler): row.append(handler)
      case .failure(let failure): return .failure(failure)
      }
    }
    handlers.append(row)
  }
  return .success(
    PendingGPIOEventDevice(
      node: device, eventMethod: eventMethod,
      descriptors: descriptors, handlers: handlers))
}

/// Read every GPIO controller carrying an `_AEI` object in namespace order.
///
/// On success `devices` receives one row per controller, `descriptors` the
/// flat `_AEI` descriptor rows those controllers slice into, and `pins` the
/// flat usable-pin rows the descriptors slice into. Descriptor indexes are
/// preserved because package-form `_PRW` names them; pin rows omit only the
/// descriptor's ACPI-defined no-pin entries. A numbered `_Lxx`/`_Exx` handler
/// is selected only when both its event number and trigger match the pin and
/// descriptor. `_EVT` remains mandatory even when every pin has a numbered
/// method.
///
/// Namespace evaluation may allocate and is therefore boot or transition
/// composition work, but the output contract is fixed and atomic: all devices,
/// methods and resource templates validate before the first caller-pinned row
/// is initialized, and failure publishes nothing.
public func acpiGPIOEventDevices<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  devices: UnsafeMutableBufferPointer<AcpiGPIOEventDevice>,
  descriptors: UnsafeMutableBufferPointer<AcpiGPIOEventDescriptor>,
  pins: UnsafeMutableBufferPointer<AcpiGPIOEventPin>
) -> Result<AcpiGPIOEventTables, AcpiGPIOEventFailure> {
  var pending: [PendingGPIOEventDevice] = []
  var descriptorCount = 0
  var pinCount = 0
  for device in acpi.namespaceObjects(where: { $0 == .device }) {
    guard acpi.ownObject(device, acpiName("_AEI")) != nil else { continue }
    switch acpiReadGPIOEventDevice(&acpi, device: device) {
    case .success(let row):
      descriptorCount += row.descriptors.count
      for descriptor in row.descriptors { pinCount += descriptor.pins.count }
      pending.append(row)
    case .failure(let failure):
      return .failure(failure)
    }
  }

  guard pending.count <= devices.count, descriptorCount <= descriptors.count,
    pinCount <= pins.count
  else { return .failure(.capacity) }

  var descriptorAt = 0
  var pinAt = 0
  for (deviceIndex, row) in pending.enumerated() {
    let descriptorStart = descriptorAt
    for (localIndex, descriptor) in row.descriptors.enumerated() {
      let pinStart = pinAt
      for (pinIndex, pin) in descriptor.pins.enumerated() {
        pins.initializeElement(
          at: pinAt,
          to: AcpiGPIOEventPin(
            controller: row.node, descriptorIndex: descriptor.index,
            pin: pin, handler: row.handlers[localIndex][pinIndex]))
        pinAt += 1
      }
      descriptors.initializeElement(
        at: descriptorAt,
        to: AcpiGPIOEventDescriptor(
          controller: row.node, index: descriptor.index,
          pinStart: pinStart, pinCount: descriptor.pins.count,
          trigger: descriptor.trigger, polarity: descriptor.polarity,
          shared: descriptor.shared, wakeCapable: descriptor.wakeCapable,
          pinConfiguration: descriptor.pinConfiguration,
          debounceTimeout: descriptor.debounceTimeout))
      descriptorAt += 1
    }
    devices.initializeElement(
      at: deviceIndex,
      to: AcpiGPIOEventDevice(
        node: row.node, eventMethod: row.eventMethod,
        descriptorStart: descriptorStart, descriptorCount: row.descriptors.count))
  }
  return .success(
    AcpiGPIOEventTables(
      deviceCount: pending.count, descriptorCount: descriptorCount, pinCount: pinCount))
}

/// Find one descriptor row by the exact package-form `_PRW` evidence: a GPIO
/// controller node and zero-based `_AEI` descriptor index.
@_semantics("tarwin.context.any")
public func acpiGPIOEventDescriptor(
  in rows: UnsafeBufferPointer<AcpiGPIOEventDescriptor>, count: Int,
  controller: AcpiNodeID, index: UInt32
) -> AcpiGPIOEventDescriptor? {
  guard count >= 0, count <= rows.count else { return nil }
  for rowIndex in 0..<count
  where rows[rowIndex].controller == controller && rows[rowIndex].index == index {
    return rows[rowIndex]
  }
  return nil
}

/// Find one event pin by the controller-relative pin number a GPIO interrupt
/// dispatch reports. The controller remains part of the key because pin
/// numbers are controller-relative, not system-wide interrupt numbers. This
/// linear small-set lookup inspects every earlier row; a large dispatch
/// composition uses `AcpiGPIOEventPinLookup` over the same copied rows.
@_semantics("tarwin.context.any")
public func acpiGPIOEventPin(
  in rows: UnsafeBufferPointer<AcpiGPIOEventPin>, count: Int,
  controller: AcpiNodeID, pin: UInt16
) -> AcpiGPIOEventPin? {
  guard count >= 0, count <= rows.count else { return nil }
  for rowIndex in 0..<count
  where rows[rowIndex].controller == controller && rows[rowIndex].pin == pin {
    return rows[rowIndex]
  }
  return nil
}

/// Invoke the exact handler of one validated GPIO event pin.
///
/// A numbered `_Lxx`/`_Exx` method takes no arguments, while `_EVT` receives
/// the controller-relative pin number. Neither interface has a return value.
/// This function only performs the serialized namespace evaluation; GPIO
/// interrupt claiming, masking, acknowledgement, pin-level clearing, deferred
/// execution and Notify routing are machine composition.
public func acpiInvokeGPIOEvent<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, event: AcpiGPIOEventPin
) -> Result<Void, AcpiGPIOEventFailure> {
  let result: Result<AcpiValue, AcpiError>
  switch event.handler {
  case .numbered(let method):
    result = acpi.evaluate(method, [])
  case .event(let method):
    result = acpi.evaluate(method, [.integer(UInt64(event.pin))])
  }
  switch result {
  case .success(.uninitialized): return .success(())
  case .success: return .failure(.malformedController)
  case .failure: return .failure(.evaluation)
  }
}
