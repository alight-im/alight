import TarwinFirmware

// ACPI device wake evidence (Tarwin §26.2–3's firmware input). The device
// inventory already knows whether `_PRW` exists; this reader keeps the exact
// object contents a power composition needs: which GPE carries the wake, the
// deepest system sleep the device says it can wake from, which power
// resources must be on for wake, and the separate `_S0W` deepest device state
// for wake from S0. It does not infer a bus interrupt or arm anything.

/// How `_PRW` names the event a device wakes through.
public enum AcpiWakeGPE: Equatable, Sendable {
  /// A bit number in the fixed GPE blocks.
  case fixed(UInt32)
  /// A bit number in the named ACPI0006 GPE block device.
  case block(device: AcpiNodeID, bit: UInt32)
  /// A zero-based `_AEI` index of the named GPIO controller device.
  case gpioEvent(controller: AcpiNodeID, index: UInt32)
  /// A zero-based `_CRS` interrupt-descriptor index of the named ACPI0013
  /// Generic Event Device.
  case genericEvent(device: AcpiNodeID, index: UInt32)
}

/// One wake-capable ACPI device and the power resources its `_PRW` names.
///
/// `node` is the exact namespace device. `lowestSleepState` is `_PRW`'s
/// system-state number exactly as firmware states it (0 for S0 through 4 for
/// S5). `s0WakeDState` is `_S0W` when present: the deepest device power
/// state in which the device can still wake an S0-running system. References
/// are in `_PRW` order in the flat caller-pinned reference slice
/// `powerResourceStart ..< powerResourceStart + powerResourceCount`; the
/// decoder preserves duplicate references if firmware writes them rather
/// than inventing a set canonicalization ACPI does not specify.
public struct AcpiDeviceWake: Equatable, Sendable {
  /// The device whose `_PRW` this row decoded.
  public let node: AcpiNodeID
  /// The general-purpose event firmware binds the wake to.
  public let gpe: AcpiWakeGPE
  /// Deepest system sleep state the device can wake from.
  public let lowestSleepState: UInt32
  /// Deepest device state for wake while the system is in S0, when `_S0W` exists.
  public let s0WakeDState: UInt32?
  /// Start of this device's references in the caller's power-resource output.
  public let powerResourceStart: Int
  /// Number of initialized power-resource references for this device.
  public let powerResourceCount: Int

  public init(
    node: AcpiNodeID, gpe: AcpiWakeGPE, lowestSleepState: UInt32,
    s0WakeDState: UInt32?, powerResourceStart: Int, powerResourceCount: Int
  ) {
    self.node = node
    self.gpe = gpe
    self.lowestSleepState = lowestSleepState
    self.s0WakeDState = s0WakeDState
    self.powerResourceStart = powerResourceStart
    self.powerResourceCount = powerResourceCount
  }
}

/// How much caller-pinned output `acpiDeviceWakeResources` filled.
public struct AcpiDeviceWakeTables: Equatable, Sendable {
  /// Initialized leading elements of the device row output.
  public let deviceCount: Int
  /// Initialized leading elements of the flat power-resource reference output.
  public let referenceCount: Int

  public init(deviceCount: Int, referenceCount: Int) {
    self.deviceCount = deviceCount
    self.referenceCount = referenceCount
  }
}

/// Why ACPI device wake evidence could not be read.
public enum AcpiDeviceWakeFailure: UInt8, Equatable, Sendable, Error {
  /// `_PRW` or `_S0W` exists but could not be evaluated.
  case evaluation = 1
  /// `_PRW` or `_S0W` is not the shape ACPI defines, a state number is
  /// outside 0...4, a package-form event reference is not an ACPI0006 GPE
  /// block, an ACPI0013 Generic Event Device or a GPIO controller whose
  /// validated `_AEI` descriptors contain the referenced index, or a wake
  /// power reference is not a power-resource node.
  case malformedWake = 2
  /// The caller's device or power-reference output is too small.
  case capacity = 3
}

private struct PendingDeviceWake {
  let node: AcpiNodeID
  let gpe: AcpiWakeGPE
  let lowestSleepState: UInt32
  let s0WakeDState: UInt32?
  var resources: [AcpiNodeID]
}

/// A namespace object reference as ACPI package elements carry it, including
/// the interpreter's forward-reference form. Nil for method-local, argument,
/// indexed or byte references, none of which can name firmware wake evidence.
private func acpiWakeReferenceNode<Host: AcpiHost>(
  _ value: AcpiValue, in acpi: inout AcpiInterpreter<Host>
) -> AcpiNodeID? {
  acpi.acpiPackageObjectNode(value)
}

private func acpiWakeUInt32<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> UInt32? {
  guard let plain = acpi.plain(value) else { return nil }
  return acpiUInt32(plain)
}

private func acpiWakeLittle16(_ bytes: [UInt8], _ at: Int) -> Int {
  Int(bytes[at]) | Int(bytes[at + 1]) << 8
}

/// The number of GPIO Interrupt Connection descriptors in a controller's
/// `_AEI`, or nil when the object is not exactly the resource-template Buffer
/// ACPI defines. Every descriptor is checked structurally here because a
/// package-form `_PRW` index counts those descriptors: accepting a truncated
/// or non-GPIO template would make the index meaningless. The controller's
/// own textual resource-source name must also resolve back to the controller;
/// `_AEI` is defined as evidence for that controller's pins, not for pins of
/// some other device.
private func acpiGPIOEventDescriptorCount<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, controller: AcpiNodeID
) -> Int? {
  // ACPI requires one one-argument `_EVT` in the GPIO controller scope even
  // when some pins also have numbered methods; without it the `_AEI` rows do
  // not form the specified event interface at all.
  guard let eventMethod = acpi.ownObject(controller, acpiName("_EVT")),
    case .method(let eventArguments) = acpi.kind(of: eventMethod), eventArguments == 1
  else { return nil }
  let bytes: [UInt8]
  switch acpi.ownValue(controller, acpiName("_AEI")) {
  case .value(.buffer(let buffer)):
    bytes = buffer.bytes
  case .absent, .failed, .value:
    return nil
  }

  var count = 0
  var at = 0
  while at < bytes.count {
    if bytes[at] == 0x79 {
      guard at + 1 < bytes.count, bytes[at + 1] == 0, at + 2 == bytes.count else {
        return nil
      }
      return count
    }
    guard bytes[at] == 0x8c, bytes.count - at >= 3 else { return nil }
    let length = Int(bytes[at + 1]) | Int(bytes[at + 2]) << 8
    guard length >= 22, bytes.count - at - 3 >= length else { return nil }
    let end = at + 3 + length

    // Fixed descriptor fields. Offsets in the resource template format are
    // relative to the descriptor tag byte, not to the body.
    guard bytes[at + 3] == 1, bytes[at + 4] == 0 else { return nil }
    let generalLow = bytes[at + 5]
    guard bytes[at + 6] == 0, generalLow & 0xfe == 0, generalLow & 1 != 0 else {
      return nil
    }
    let interruptLow = bytes[at + 7]
    guard bytes[at + 8] == 0, interruptLow & 0xe0 == 0 else { return nil }
    let polarity = (interruptLow >> 1) & 0x03
    guard polarity != 0x03, polarity != 0x02 || interruptLow & 1 != 0 else {
      return nil
    }
    let pinConfiguration = bytes[at + 9]
    guard pinConfiguration <= 0x03 || pinConfiguration >= 0x80 else { return nil }
    guard bytes[at + 16] == 0 else { return nil }

    let pinTableOffset = acpiWakeLittle16(bytes, at + 14)
    let sourceOffset = acpiWakeLittle16(bytes, at + 17)
    let vendorOffset = acpiWakeLittle16(bytes, at + 19)
    let vendorLength = acpiWakeLittle16(bytes, at + 21)
    guard pinTableOffset >= 23, sourceOffset >= pinTableOffset,
      vendorOffset >= sourceOffset, vendorOffset + vendorLength == end - at,
      (sourceOffset - pinTableOffset) & 1 == 0, sourceOffset - pinTableOffset >= 2
    else { return nil }

    var source = Array(bytes[(at + sourceOffset)..<(at + vendorOffset)])
    if source.last == 0 { source.removeLast() }
    guard !source.isEmpty, !source.contains(0),
      acpi.lookup(source, from: controller) == controller
    else { return nil }

    count += 1
    at = end
  }
  return nil
}

private func acpiWakeGPE<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, _ value: AcpiValue
) -> AcpiWakeGPE? {
  guard let plain = acpi.plain(value) else { return nil }
  if let fixed = acpiUInt32(plain) { return .fixed(fixed) }
  guard case .package(let package) = plain, package.elements.count == 2 else { return nil }
  guard let device = acpiWakeReferenceNode(package.elements[0], in: &acpi),
    acpi.kind(of: device) == .device,
    let bit = acpiWakeUInt32(&acpi, package.elements[1])
  else { return nil }
  if acpi.hardwareIdentifier(of: device, is: acpiName("ACPI0006")) {
    return .block(device: device, bit: bit)
  }
  if acpi.hardwareIdentifier(of: device, is: acpiName("ACPI0013")) {
    return .genericEvent(device: device, index: bit)
  }
  // A GPIO controller is not identified by one fixed HID. `_AEI` is the
  // exact namespace evidence that its controller-relative interrupt indexes
  // are ACPI events. Its descriptors are counted and validated so the `_PRW`
  // index is known to exist; a device without that exact resource-template
  // evidence is not package-form wake evidence at all.
  if let eventCount = acpiGPIOEventDescriptorCount(&acpi, controller: device),
    bit < UInt32(eventCount)
  {
    return .gpioEvent(controller: device, index: bit)
  }
  return nil
}

private func acpiWakeDState<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<UInt32?, AcpiDeviceWakeFailure> {
  switch acpi.ownValue(node, acpiName("_S0W")) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard let state = acpiWakeUInt32(&acpi, value), state <= 4 else {
      return .failure(.malformedWake)
    }
    return .success(state)
  }
}

private func acpiPowerWake<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID, s0WakeDState: UInt32?
) -> Result<PendingDeviceWake?, AcpiDeviceWakeFailure> {
  switch acpi.ownValue(node, acpiName("_PRW")) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard case .package(let package) = value, package.elements.count >= 2 else {
      return .failure(.malformedWake)
    }
    guard let gpe = acpiWakeGPE(&acpi, package.elements[0]),
      let sleep = acpiWakeUInt32(&acpi, package.elements[1]), sleep <= 4
    else { return .failure(.malformedWake) }
    var pending = PendingDeviceWake(
      node: node, gpe: gpe, lowestSleepState: sleep, s0WakeDState: s0WakeDState,
      resources: [])
    pending.resources.reserveCapacity(package.elements.count - 2)
    for index in 2..<package.elements.count {
      guard let resource = acpiWakeReferenceNode(package.elements[index], in: &acpi),
        acpi.kind(of: resource) == .powerResource
      else { return .failure(.malformedWake) }
      pending.resources.append(resource)
    }
    return .success(pending)
  }
}

/// Read every ACPI device's exact wake-resource evidence in namespace order.
///
/// On success `devices` receives one row for each device carrying `_PRW` and
/// `powerResources` receives the flat `_PRW` power-resource references those
/// rows point into. `_PRW` requires at least the GPE and deepest system sleep
/// elements. A fixed integer GPE is preserved exactly, and the package form
/// keeps whether firmware named an ACPI0006 GPE block, an ACPI0013 Generic
/// Event Device or a GPIO controller's `_AEI` index rather than treating the
/// three distinct event hardware spaces as one. Every additional element must resolve
/// to a namespace `PowerResource` object; a device reference, integer or
/// unresolved name is malformed rather than silently dropped. `_S0W` is
/// validated wherever it exists and carried on a `_PRW` row as supplementary
/// connected-standby evidence; by itself it is not a `_PRW` wake registration
/// and does not manufacture a GPE.
///
/// The interpreter allocates, and validation uses bounded temporary arrays of
/// the same cold-boot character, but caller output remains fixed and atomic:
/// every device object is evaluated at most once, the whole namespace shape
/// validates before the first output byte is written, and capacity or
/// malformed firmware leaves both output buffers untouched. Run this at boot
/// or firmware-table reload composition, never on an interrupt or idle path.
public func acpiDeviceWakeResources<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  devices: UnsafeMutableBufferPointer<AcpiDeviceWake>,
  powerResources: UnsafeMutableBufferPointer<AcpiNodeID>
) -> Result<AcpiDeviceWakeTables, AcpiDeviceWakeFailure> {
  var pending: [PendingDeviceWake] = []
  var referenceCount = 0
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    let s0Wake: UInt32?
    switch acpiWakeDState(&acpi, device: node) {
    case .success(let state): s0Wake = state
    case .failure(let failure): return .failure(failure)
    }
    switch acpiPowerWake(&acpi, device: node, s0WakeDState: s0Wake) {
    case .success(.none): continue
    case .success(.some(let read)):
      referenceCount += read.resources.count
      pending.append(read)
    case .failure(let failure): return .failure(failure)
    }
  }

  guard pending.count <= devices.count, referenceCount <= powerResources.count else {
    return .failure(.capacity)
  }
  var referenceAt = 0
  for (deviceIndex, row) in pending.enumerated() {
    let start = referenceAt
    for resource in row.resources {
      powerResources.initializeElement(at: referenceAt, to: resource)
      referenceAt += 1
    }
    devices.initializeElement(
      at: deviceIndex,
      to: AcpiDeviceWake(
        node: row.node, gpe: row.gpe, lowestSleepState: row.lowestSleepState,
        s0WakeDState: row.s0WakeDState,
        powerResourceStart: start, powerResourceCount: row.resources.count))
  }
  return .success(AcpiDeviceWakeTables(deviceCount: pending.count, referenceCount: referenceCount))
}
