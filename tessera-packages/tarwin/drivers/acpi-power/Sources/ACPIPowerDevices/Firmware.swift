// What the drivers of the standard ACPI power devices need from firmware:
// the control methods of their own device (ACPI 6.4 section 10 for power
// sources, 6.3 and 9.5 for buttons and lids), evaluated wherever the
// platform's AML interpreter runs.

import TarwinDeviceKit

/// What a control method returned. Firmware is not trusted: every consumer
/// checks the shape it needs and treats anything else as an answer the
/// device did not give.
public indirect enum ACPIObject: Equatable, Sendable {
  /// The method returned nothing.
  case none
  case integer(UInt64)
  /// A string, as its bytes.
  case text([UInt8])
  case buffer([UInt8])
  case package([ACPIObject])
  /// Another object of the namespace, by its path: what the elements of a
  /// device list (`_ALx`, `_PSL`) are.
  case reference(String)
}

/// The control methods of one device. The driver's process implements it
/// over the device's slot (Tarwin.md section 19.2, `DeviceSlot.firmwareCall`)
/// or over the platform's namespace; a driver reaches no other device's
/// methods through it.
public protocol ACPIDeviceMethods: Sendable {
  /// Whether firmware defines `method` (a four-character name such as
  /// `_BIX`) for the device.
  func defines(_ method: String) -> Bool
  /// Evaluates `method` with integer arguments. A method firmware does not
  /// define fails with `unsupported`.
  func evaluate(_ method: String, _ arguments: [UInt64]) -> Result<ACPIObject, DriverError>
  /// Evaluates `method` with ACPI objects as arguments. Implementations of
  /// the original integer-only interface use the default, which rejects
  /// anything but integers; namespace implementations override it so that
  /// buffer-bearing methods such as `_OSC` can be evaluated exactly.
  func evaluateObjects(_ method: String, _ arguments: [ACPIObject]) -> Result<ACPIObject, DriverError>
}

extension ACPIDeviceMethods {
  public func evaluateObjects(_ method: String, _ arguments: [ACPIObject]) -> Result<ACPIObject, DriverError> {
    var integers: [UInt64] = []
    integers.reserveCapacity(arguments.count)
    for argument in arguments {
      guard case .integer(let value) = argument else {
        return .failure(.unsupported("firmware access does not carry object arguments"))
      }
      integers.append(value)
    }
    return evaluate(method, integers)
  }

  /// The integer `method` returns; anything else is not an answer.
  public func integer(_ method: String, _ arguments: [UInt64] = []) throws(DriverError) -> UInt64 {
    switch evaluate(method, arguments) {
    case .success(.integer(let value)): return value
    case .success: throw ACPIPowerRefusal.shape(method)
    case .failure(let error): throw error
    }
  }

  /// The elements of the package `method` returns.
  public func package(_ method: String) throws(DriverError) -> [ACPIObject] {
    switch evaluate(method, []) {
    case .success(.package(let elements)): return elements
    case .success: throw ACPIPowerRefusal.shape(method)
    case .failure(let error): throw error
    }
  }

  /// The device's status (`_STA`); a device without the method is present
  /// and working (ACPI 6.4 section 6.3.7).
  public func status() throws(DriverError) -> UInt64 {
    defines("_STA") ? try integer("_STA") : 0x1f
  }
}

enum ACPIPowerRefusal {
  static func shape(_ method: String) -> DriverError {
    .firmwareRejected("\(method) did not return what ACPI defines for it")
  }
  static let suspended = DriverError.invalidRequest("device is suspended")
  static let notStarted = DriverError.invalidRequest("driver is not started")
}

/// What the driver's process gives a standard ACPI device's driver.
public protocol ACPIPowerEnvironment: Sendable {
  /// The control methods of the device behind `slot`.
  func methods(_ slot: DeviceSlotHandle) -> Result<any ACPIDeviceMethods, DriverError>
  /// The monotonic time, taken when a reading is made.
  func timestampNanoseconds() -> UInt64
  /// What the device reports has changed: wake the service that reads it.
  func signalChange(_ slot: DeviceSlotHandle)
}

/// Whether a node's `acpi.hid` or `acpi.cid` names one of `identities`.
public func acpiNode(_ properties: [String: PropertyValue], answersTo identities: [String]) -> Bool {
  for key in ["acpi.hid", "acpi.cid"] {
    switch properties[key] {
    case .string(let name)? where identities.contains(name): return true
    case .array(let values)?:
      for case .string(let name) in values where identities.contains(name) { return true }
    default: break
    }
  }
  return false
}

/// Match dictionaries for a driver of the devices known by `identities`: a
/// hardware ID outranks a compatible ID.
public func acpiMatchDictionaries(_ identities: [String]) -> [MatchDictionary] {
  identities.flatMap { identity in
    [
      MatchDictionary(forms: [("acpi.hid", .scalar(.string(identity)))], score: 500)!,
      MatchDictionary(forms: [("acpi.cid", .scalar(.string(identity)))], score: 400)!,
    ]
  }
}
