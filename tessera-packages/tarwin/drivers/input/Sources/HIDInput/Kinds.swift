// What kind of input device a descriptor describes, and the configuration a
// host owes some kinds before they report natively (DeviceKit.md section
// 13.2 item 4: precision touchpads, multi-touch screens, pens and game
// controllers are first-class).
//
// Reports still pass through unchanged. What the driver adds is the part
// only the host side of the bus can do: a precision touchpad or a
// multi-touch screen powers up imitating a mouse and reports contacts only
// after the host selects that mode through a feature report (HID Usage
// Tables, Digitizers page: Device Configuration, Input Mode).

/// The kind of device one top-level application collection is.
public enum HIDDeviceKind: Equatable, Hashable, Sendable {
  case keyboard
  case keypad
  case mouse
  case touchpad
  case touchScreen
  case pen
  case gameController
  case consumerControl
  case systemControl
  /// The Device Configuration collection of a touchpad or touch screen.
  case configuration
  case other(HIDUsage)

  public init(application: HIDUsage) {
    switch (application.page, application.id) {
    case (0x01, 0x02), (0x01, 0x01): self = .mouse
    case (0x01, 0x06): self = .keyboard
    case (0x01, 0x07): self = .keypad
    case (0x01, 0x04), (0x01, 0x05), (0x01, 0x08): self = .gameController
    case (0x01, 0x80): self = .systemControl
    case (0x0c, 0x01): self = .consumerControl
    case (0x0d, 0x01), (0x0d, 0x02): self = .pen
    case (0x0d, 0x04): self = .touchScreen
    case (0x0d, 0x05): self = .touchpad
    case (0x0d, 0x0e): self = .configuration
    default: self = .other(application)
    }
  }
}

/// Usages of the Digitizers page the driver itself acts on.
public enum HIDDigitizerUsage {
  public static let inputMode = HIDUsage(page: 0x0d, id: 0x52)
  public static let surfaceSwitch = HIDUsage(page: 0x0d, id: 0x57)
  public static let buttonSwitch = HIDUsage(page: 0x0d, id: 0x58)
  /// Input Mode values (HID Usage Tables, section 16.6).
  static let multiInputMode: Int64 = 2
  static let touchpadMode: Int64 = 3
}

/// Whether a device that needs its native mode selected is in it.
public enum HIDNativeMode: Equatable, Sendable {
  /// The device has one way of reporting; there was nothing to select.
  case notNeeded
  /// The device took the request to report as what it is.
  case selected
  /// The device refused: it keeps imitating a mouse, which its descriptor
  /// also declares, so it still works.
  case refused
}

/// One feature control the driver writes to select a device's native mode.
struct HIDModeControl: Sendable {
  let reportID: UInt8
  let usage: HIDUsage
  let value: Int64
}

extension HIDReportDescriptor {
  /// The kind of each top-level application collection, in descriptor order.
  public var kinds: [HIDDeviceKind] { applications.map(HIDDeviceKind.init(application:)) }

  /// The application the device's node is named by. A touchpad, touch
  /// screen or pen digitizer also declares a mouse collection, usually
  /// first, for hosts that do not know better; it is named by what it is.
  /// Every other device is named by its first application.
  public var primaryApplication: HIDUsage {
    let all = applications
    for wanted in [HIDDeviceKind.touchpad, .touchScreen, .pen] {
      if let found = all.first(where: { HIDDeviceKind(application: $0) == wanted }) {
        return found
      }
    }
    return all.first ?? HIDUsage(rawValue: 0)
  }

  /// The feature controls to write so the device reports natively, as
  /// (report ID, usage, value), grouped by report in descriptor order.
  /// Empty for devices with nothing to select.
  var nativeModeControls: [HIDModeControl] {
    let kinds = self.kinds
    var wanted: [(HIDUsage, Int64)] = []
    if kinds.contains(.touchpad) {
      // Report contacts, and keep reporting both the surface and the
      // buttons: selective reporting is the input service's to narrow.
      wanted = [
        (HIDDigitizerUsage.inputMode, HIDDigitizerUsage.touchpadMode),
        (HIDDigitizerUsage.surfaceSwitch, 1), (HIDDigitizerUsage.buttonSwitch, 1),
      ]
    } else if kinds.contains(.touchScreen) {
      wanted = [(HIDDigitizerUsage.inputMode, HIDDigitizerUsage.multiInputMode)]
    } else {
      return []
    }
    var controls: [HIDModeControl] = []
    for shape in reports where shape.kind == .feature {
      for position in fieldIndices(.feature, reportID: shape.reportID) {
        let field = fields[position]
        if field.isArray || field.flags.contains(.constant) { continue }
        for (usage, value) in wanted {
          guard value >= field.logicalMinimum, value <= field.logicalMaximum,
            !controls.contains(where: { $0.usage == usage }),
            (0..<field.count).contains(where: { field.usage(ofElement: $0) == usage })
          else { continue }
          controls.append(HIDModeControl(reportID: shape.reportID, usage: usage, value: value))
        }
      }
    }
    return controls
  }
}
