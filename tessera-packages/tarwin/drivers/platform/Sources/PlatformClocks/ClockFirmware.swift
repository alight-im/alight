// A clock firmware keeps (the ACPI Time and Alarm device, `drivers/rtc`) on
// this package's namespace: its control methods evaluated by the AML
// interpreter, and the notification firmware issues for it recognized
// among the platform's changes.

import PlatformDevices
import RealTimeClockDriver
import TarwinDeviceKit

/// The control methods of the clock at one namespace path. Evaluations must
/// be made where the platform's namespace is used: the process that owns it
/// serializes them with its own.
public struct ACPINamespaceClockFirmware: ClockFirmware, @unchecked Sendable {
  private let namespace: AMLNamespace
  public let path: String

  public init(namespace: AMLNamespace, path: String) {
    self.namespace = namespace
    self.path = path
  }

  public func evaluate(
    _ method: String, _ arguments: [ClockFirmwareValue]
  ) -> Result<ClockFirmwareValue?, DriverError> {
    // Only the device's own objects: a four-character name, never a path.
    let name = Array(method.utf8)
    guard name.count == 4,
      name.allSatisfy({
        $0 == UInt8(ascii: "_") || ($0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z"))
          || ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9"))
      }), namespace.kind(of: path + "." + method) != nil
    else { return .failure(.unsupported("firmware does not define \(method)")) }
    let values = arguments.map { argument -> AMLValue in
      switch argument {
      case .integer(let number): .integer(number)
      case .buffer(let bytes): .buffer(bytes)
      }
    }
    switch namespace.evaluate(path + "." + method, arguments: values) {
    case .success(.integer(let number)): return .success(.integer(number))
    case .success(.buffer(let bytes)): return .success(.buffer(bytes))
    case .success: return .success(nil)
    case .failure(.regionRefused(let region)):
      // The hardware behind the method (an embedded controller or a serial
      // bus, usually) is not there to be asked.
      return .failure(.hardware(0, "\(method): region \(region) refused"))
    case .failure(let error):
      return .failure(.firmwareRejected("\(method) failed: \(error)"))
    }
  }

  /// What `change` notified this clock's device of, for
  /// `RealTimeClockDeviceDriver.firmwareNotified`; nil when the change is
  /// about something else.
  public func notification(in change: PlatformChange) -> UInt64? {
    switch change {
    case .wake(path): return ACPITimeAlarmClock.wakeNotification
    case .notified(path, let value): return value
    default: return nil
    }
  }
}

extension ACPIPlatform {
  /// The control methods of the clock at `path`, for its driver.
  public func clockFirmware(of path: String) -> ACPINamespaceClockFirmware {
    ACPINamespaceClockFirmware(namespace: namespace, path: path)
  }

  /// The Time and Alarm devices firmware describes.
  public var firmwareClocks: [PlatformNode] {
    inventory.nodes(answeringTo: ACPITimeAlarmClock.acpiHardwareID)
  }
}
