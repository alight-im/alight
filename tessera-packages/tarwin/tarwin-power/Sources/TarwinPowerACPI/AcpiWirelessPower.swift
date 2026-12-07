import TarwinFirmware

// Wireless Power Calibration devices (ACPI0014) are firmware power-control
// evidence for radios. The package keeps `_WPC` and `_WPP` exact and leaves
// participant-radio selection, polling cadence and Notify routing to the
// machine composition that owns those devices.

/// The operational control state ACPI's `_WPC` object reports.
public enum AcpiWirelessPowerControl: UInt32, Equatable, Sendable {
  case directProximityPowerControl = 0
  case interferenceMitigationControl = 1
  case operationalBandChangeControl = 2
}

/// Why wireless power-calibration evidence could not be read.
public enum AcpiWirelessPowerFailure: UInt8, Equatable, Sendable, Error {
  /// A required or present object exists but its evaluation failed.
  case evaluation = 1
  /// The object returned a noninteger or a value outside ACPI's vocabulary.
  case malformedWirelessPower = 2
  /// The node is not a device or lacks required `_WPC` evidence.
  case absent = 3
  /// Caller-pinned scan output is too small.
  case capacity = 4
}

private func acpiWirelessPowerDword<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID, name: [UInt8]
) -> Result<UInt32?, AcpiWirelessPowerFailure> {
  guard acpi.kind(of: node) == .device else { return .failure(.absent) }
  switch acpi.ownValue(node, name) {
  case .absent: return .success(nil)
  case .failed: return .failure(.evaluation)
  case .value(let value):
    guard let plain = acpi.plain(value), let integer = acpiUInt32(plain) else {
      return .failure(.malformedWirelessPower)
    }
    return .success(integer)
  }
}

/// Scan ACPI0014 Wireless Power Calibration devices in namespace order.
///
/// The scan validates the required `_WPC` shape and any present `_WPP` shape
/// for every device before publishing nodes into caller-pinned output. It
/// deliberately does not cache the operational state or polling interval:
/// both are runtime evidence that firmware notifications can invalidate.
/// Malformed firmware or insufficient capacity publishes nothing.
public func acpiWirelessPowerDevices<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>,
  devices: UnsafeMutableBufferPointer<AcpiNodeID>
) -> Result<Int, AcpiWirelessPowerFailure> {
  var pending: [AcpiNodeID] = []
  for node in acpi.namespaceObjects(where: { $0 == .device }) {
    guard acpi.hardwareIdentifier(of: node, is: Array("ACPI0014".utf8)) else { continue }
    switch acpiWirelessPowerDword(&acpi, device: node, name: acpiName("_WPC")) {
    case .failure(let failure): return .failure(failure)
    case .success(.none): return .failure(.malformedWirelessPower)
    case .success(.some(let control)):
      guard AcpiWirelessPowerControl(rawValue: control) != nil else {
        return .failure(.malformedWirelessPower)
      }
    }
    switch acpiWirelessPowerDword(&acpi, device: node, name: acpiName("_WPP")) {
    case .failure(let failure): return .failure(failure)
    case .success: break
    }
    pending.append(node)
  }
  guard pending.count <= devices.count else { return .failure(.capacity) }
  for (index, node) in pending.enumerated() {
    devices.initializeElement(at: index, to: node)
  }
  return .success(pending.count)
}

/// Evaluate the required `_WPC` operational state of one ACPI0014 device.
///
/// Only direct proximity power control, interference mitigation and
/// operational band change are valid. ACPI reserves every other value,
/// including `0xff`, so they fail closed rather than being mapped onto a
/// harmless radio action.
public func acpiWirelessPowerControlState<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<AcpiWirelessPowerControl, AcpiWirelessPowerFailure> {
  switch acpiWirelessPowerDword(&acpi, device: node, name: acpiName("_WPC")) {
  case .failure(let failure): return .failure(failure)
  case .success(.none): return .failure(.absent)
  case .success(.some(let value)):
    guard let control = AcpiWirelessPowerControl(rawValue: value) else {
      return .failure(.malformedWirelessPower)
    }
    return .success(control)
  }
}

/// Evaluate optional `_WPP` polling evidence in tenths of seconds.
///
/// ACPI defines both a zero return and absence of `_WPP` while other WPC
/// objects exist as "polling is not required". This function therefore
/// returns zero for either exact encoding and never manufactures a cadence.
/// A device with `_WPP` but without required `_WPC` is malformed power
/// evidence rather than an asynchronous-only controller.
public func acpiWirelessPowerPollingTenthsSeconds<Host: AcpiHost>(
  _ acpi: inout AcpiInterpreter<Host>, device node: AcpiNodeID
) -> Result<UInt32, AcpiWirelessPowerFailure> {
  switch acpiWirelessPowerControlState(&acpi, device: node) {
  case .failure(let failure): return .failure(failure)
  case .success: break
  }
  switch acpiWirelessPowerDword(&acpi, device: node, name: acpiName("_WPP")) {
  case .failure(let failure): return .failure(failure)
  case .success(.none): return .success(0)
  case .success(.some(let tenths)): return .success(tenths)
  }
}

/// The action family encoded by an ACPI Wireless Power Calibration Notify
/// value.
public enum AcpiWirelessPowerEventKind: UInt8, Equatable, Sendable {
  case proximityPowerCalibration = 0
  case wifiBluetoothInterferenceMitigation = 1
  case wifiCellularInterferenceMitigation = 2
  case bluetoothCellularInterferenceMitigation = 3
}

/// Interpret one WPC Notify value.
///
/// `0x80` is proximity calibration; `0x81` is Wi-Fi/Bluetooth interference,
/// `0x82`…`0x85` are reserved in that family; `0x86` is Wi-Fi/cellular and
/// `0x87`…`0x90` reserved; `0x91` is Bluetooth/cellular and `0x92`…`0x95`
/// reserved. Reserved and unrelated values return nil so event routing never
/// guesses a participant-radio pair.
public func acpiWirelessPowerEventKind(_ value: UInt64) -> AcpiWirelessPowerEventKind? {
  switch value {
  case 0x80: return .proximityPowerCalibration
  case 0x81: return .wifiBluetoothInterferenceMitigation
  case 0x86: return .wifiCellularInterferenceMitigation
  case 0x91: return .bluetoothCellularInterferenceMitigation
  default: return nil
  }
}
