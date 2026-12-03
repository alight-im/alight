import TarwinDeviceKit

// The `Input` family (DeviceKit.md section 13.2) as a driver registers it on
// a device's node. Input reports do not pass through here: they go to the
// input service on the device's ring, written by `InputReportWriter`. This
// is the control side: what the device is, and the reports sent to it.

/// One input device as the input service holds it.
public protocol InputDeviceEndpoint: Sendable {
  /// The HID report descriptor, exactly as the device (or the translating
  /// driver) gave it.
  var reportDescriptor: [UInt8] { get }
  /// Sends an output or feature report (keyboard lights, rumble, pen
  /// haptics). Refused unless the descriptor declares it at this size.
  func send(_ bytes: [UInt8], kind: HIDReportKind) -> Result<Void, DriverError>
  /// Reads a feature or input report on request.
  func read(_ kind: HIDReportKind, reportID: UInt8) -> Result<[UInt8], DriverError>
}

public enum InputFamily: DeviceKitFamilyType {
  public static let familyName = "Input"
  public typealias Implementation = any InputDeviceEndpoint
  public typealias Client = any InputDeviceEndpoint
}
