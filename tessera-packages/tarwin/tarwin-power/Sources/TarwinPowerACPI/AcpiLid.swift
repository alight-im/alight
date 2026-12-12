import TarwinFirmware

// The ACPI control method lid device (ACPI 6.5 §9.5) is the firmware's lid
// open/closed input: power input, not policy. PNP0C0D carries the one object
// `_LID` and a Notify 0x80 whenever the status changes; wake selection
// through `_PRW`/`_PSW` is the generic wake decoding the package already
// performs, not lid-specific evidence. Whether a closed lid sleeps the
// machine or an open lid wakes it remains power policy and machine
// composition.

/// One PNP0C0D lid device in namespace order.
public struct AcpiLidDevice: Equatable, Sendable {
  public let node: AcpiNodeID
  /// Whether the device carries `_LID`. ACPI requires the object for the
  /// device to report at all, so its absence is exact evidence of a device
  /// the machine cannot interrogate rather than a closed or open lid.
  public let hasStatusMethod: Bool

  public init(node: AcpiNodeID, hasStatusMethod: Bool) {
    self.node = node
    self.hasStatusMethod = hasStatusMethod
  }
}

/// Why lid evidence could not be decoded or the status could not be read.
public enum AcpiLidFailure: UInt8, Equatable, Sendable, Error {
  /// Firmware evaluation failed or exceeded the interpreter budget.
  case evaluation = 1
  /// `_LID` is not a zero-argument method or returned a value outside the
  /// integer vocabulary ACPI defines.
  case malformedLid = 2
  /// Caller-pinned scan output is too small.
  case capacity = 3
  /// A read named a node that is not a device or lacks `_LID`.
  case absent = 4
}

/// The exact `_LID` answer.
public enum AcpiLidState: UInt8, Equatable, Sendable {
  /// The integer answer zero: the lid is closed.
  case closed = 0
  /// Any nonzero integer answer: the lid is open.
  case open = 1
}

/// What one lid-device Notify means.
public enum AcpiLidNotify: Equatable, Sendable {
  /// Notify 0x80: the lid status changed and OSPM is to re-evaluate `_LID`.
  case statusChanged
  /// Any other notification value is outside ACPI's lid-device contract.
  case unsupported(UInt64)
}

/// Classify one lid-device Notify. The node binding, the `_LID`
/// re-evaluation and any power response are machine composition; this
/// arithmetic preserves only the exact device-specific value ACPI defines.
@_semantics("tarwin.context.any")
public func acpiLidNotify(value: UInt64) -> AcpiLidNotify {
  switch value {
  case 0x80: return .statusChanged
  default: return .unsupported(value)
  }
}

/// Scan control method lid devices in namespace order. Capacity publishes
/// nothing.
public func acpiLidDevices<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  lids: UnsafeMutableBufferPointer<AcpiLidDevice>
) -> Result<Int, AcpiLidFailure> {
  var pending: [AcpiLidDevice] = []
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    guard acpi.hardwareIdentifier(of: node, is: Array("PNP0C0D".utf8)) else { continue }
    pending.append(
      AcpiLidDevice(node: node, hasStatusMethod: acpi.ownObject(node, acpiName("_LID")) != nil))
  }
  guard pending.count <= lids.count else { return .failure(.capacity) }
  for (index, row) in pending.enumerated() {
    lids.initializeElement(at: index, to: row)
  }
  return .success(pending.count)
}

/// Evaluate one lid device's `_LID` object.
///
/// The answer is the exact integer vocabulary ACPI defines: zero closed,
/// any nonzero value open. A non-integer return is malformed firmware rather
/// than either state.
public func acpiLidState<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, lid node: AcpiNodeID
) -> Result<AcpiLidState, AcpiLidFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  guard let method = acpi.ownObject(node, acpiName("_LID")) else { return .failure(.absent) }
  guard acpi.argumentCount(of: method) == 0 else { return .failure(.malformedLid) }
  switch acpi.evaluate(method) {
  case .failure: return .failure(.evaluation)
  case .success(.integer(let value)): return .success(value == 0 ? .closed : .open)
  case .success: return .failure(.malformedLid)
  }
}
