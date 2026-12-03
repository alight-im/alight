// What the drivers of ACPI thermal zones and fans need from their process,
// and how they read firmware's answers (ACPI 6.4 section 11).

import ACPIPowerDevices
import TarwinDeviceKit

/// What the driver's process gives a thermal driver. A thermal zone is an
/// object of the namespace and not a device the kernel enumerates, so it
/// has no device slot: everything is named by the driver's node.
public protocol ACPIThermalEnvironment: Sendable {
  /// The control methods of the object behind `node`.
  func methods(_ node: NodeHandle) -> Result<any ACPIDeviceMethods, DriverError>
  /// The monotonic time, taken when a reading is made.
  func timestampNanoseconds() -> UInt64
  /// What the node reports has changed: wake whoever reads it.
  func signalChange(_ node: NodeHandle)
  /// Asks for the node's driver to be polled once, this long from now; any
  /// earlier request for the node is replaced, and nil withdraws it.
  func schedulePoll(_ node: NodeHandle, afterMilliseconds: UInt32?)
}

enum ThermalRefusal {
  static func shape(_ method: String) -> DriverError {
    .firmwareRejected("\(method) did not return what ACPI defines for it")
  }
  static let suspended = DriverError.invalidRequest("device is suspended")
  static let notStarted = DriverError.invalidRequest("driver is not started")
}

enum ThermalPhase: Sendable { case running, suspended, stopped, removed }

/// A temperature firmware gives in tenths of a kelvin, in millidegrees
/// Celsius: the kernel's conversion for the same objects (0.1 K is 100
/// millidegrees and 2731.5 is the freezing point).
func millidegrees(_ object: ACPIObject, _ method: String) throws(DriverError) -> Int {
  guard case .integer(let tenths) = object, tenths <= UInt64(UInt32.max) else {
    throw ThermalRefusal.shape(method)
  }
  return Int(tenths) * 100 - 273_150
}

/// A 32-bit field of a package where all ones means firmware does not know.
func field(_ object: ACPIObject, _ method: String) throws(DriverError) -> UInt32? {
  guard case .integer(let wide) = object, wide <= UInt64(UInt32.max) else {
    throw ThermalRefusal.shape(method)
  }
  return wide == UInt64(UInt32.max) ? nil : UInt32(wide)
}

extension ACPIDeviceMethods {
  func temperature(_ method: String) throws(DriverError) -> Int {
    switch evaluate(method, []) {
    case .success(let object): return try millidegrees(object, method)
    case .failure(let error): throw error
    }
  }
}
