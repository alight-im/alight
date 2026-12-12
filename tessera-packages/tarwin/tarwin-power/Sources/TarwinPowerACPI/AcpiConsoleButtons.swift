import TarwinFirmware

// ACPI console buttons are power input, not policy. The namespace control
// method form is identified only by PNP0C0C/PNP0C0E, while the FADT flags
// decide whether the fixed PM1 event bits may be used when no control-method
// device exists. This file preserves that boundary; wake programming and the
// machine's response to a button remain power composition.

/// Which console button a control-method device represents.
public enum AcpiConsoleButtonKind: UInt8, Equatable, Sendable {
  /// PNP0C0C, the power button.
  case power = 0
  /// PNP0C0E, the sleep button.
  case sleep = 1
}

/// How one kind of console button is implemented.
public enum AcpiConsoleButtonSupport: UInt8, Equatable, Sendable {
  /// No control-method device exists and the corresponding FADT flag is
  /// clear, so the fixed PM1 event programming model is the button.
  case fixedHardware = 0
  /// A namespace button device exists. ACPI says device presence selects the
  /// control-method programming model independent of the FADT flag.
  case controlMethod = 1
  /// No control-method device exists and the corresponding FADT flag is set.
  /// For a machine with no such button this is also the representation ACPI
  /// directs firmware to use.
  case absent = 2
}

/// Combine one FADT button flag with namespace presence exactly.
///
/// The flag is the raw PWR_BUTTON or SLP_BUTTON sense: true is the table's
/// set/one value. A present device always means control method; otherwise a
/// clear flag means fixed hardware and a set flag means no fixed button.
@_semantics("tarwin.context.any")
public func acpiConsoleButtonSupport(
  flagSet: Bool, devicePresent: Bool
) -> AcpiConsoleButtonSupport {
  if devicePresent { return .controlMethod }
  return flagSet ? .absent : .fixedHardware
}

/// One control-method console button in namespace order.
public struct AcpiConsoleButton: Equatable, Sendable {
  public let node: AcpiNodeID
  public let kind: AcpiConsoleButtonKind

  public init(node: AcpiNodeID, kind: AcpiConsoleButtonKind) {
    self.node = node
    self.kind = kind
  }
}

/// Why control-method console-button evidence could not be published.
public enum AcpiConsoleButtonFailure: UInt8, Equatable, Sendable, Error {
  /// Caller-pinned scan output is too small.
  case capacity = 1
}

/// Scan control-method power and sleep buttons in namespace order.
///
/// PNP0C0C and PNP0C0E require no other control methods for this evidence:
/// AML's event handler, not the button object, clears generic-hardware status
/// input and issues Notify. The scan therefore does not invent mandatory
/// `_PRW`, operation-region or event-handler shape. Capacity publishes
/// nothing.
public func acpiConsoleButtons<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  buttons: UnsafeMutableBufferPointer<AcpiConsoleButton>
) -> Result<Int, AcpiConsoleButtonFailure> {
  var pending: [AcpiConsoleButton] = []
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    let kind: AcpiConsoleButtonKind?
    if acpi.hardwareIdentifier(of: node, is: Array("PNP0C0C".utf8)) {
      kind = .power
    } else if acpi.hardwareIdentifier(of: node, is: Array("PNP0C0E".utf8)) {
      kind = .sleep
    } else {
      kind = nil
    }
    if let kind { pending.append(AcpiConsoleButton(node: node, kind: kind)) }
  }
  guard pending.count <= buttons.count else { return .failure(.capacity) }
  for (index, button) in pending.enumerated() {
    buttons.initializeElement(at: index, to: button)
  }
  return .success(pending.count)
}

/// What one control-method console-button Notify means.
public enum AcpiConsoleButtonNotify: Equatable, Sendable {
  /// Notify 0x80 while the machine is in G0: the user requested a transition
  /// out of the working state. Whether that request means sleep or soft-off
  /// is power policy, not button evidence.
  case workingStateRequest(AcpiConsoleButtonKind)
  /// Notify 0x2 after a G1 wake: this button caused the wake.
  case wake(AcpiConsoleButtonKind)
  /// Any other notification value is outside ACPI's console-button contract.
  case unsupported(UInt64)
}

/// Classify one Notify for a button of the supplied kind. The node binding
/// and interrupt routing are machine composition; this arithmetic preserves
/// only the exact device-specific values ACPI defines.
@_semantics("tarwin.context.any")
public func acpiConsoleButtonNotify(
  kind: AcpiConsoleButtonKind, value: UInt64
) -> AcpiConsoleButtonNotify {
  switch value {
  case 0x80: return .workingStateRequest(kind)
  case 2: return .wake(kind)
  default: return .unsupported(value)
  }
}
