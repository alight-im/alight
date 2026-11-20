// Driver thread QoS policy (DeviceKit.md section 9.3) and the launch-time
// job policy shape (section 8.1.1). Pure decision logic: the manager shell
// applies ceilings to jobs and threads; family definitions supply memory
// limits and deadline budgets as policy input.

/// The QoS ceiling of a driver's threads. Ordered here from lowest to
/// highest so a multi-family driver receives the strictest ceiling any of
/// its families requires: a process serving both a utility family and an
/// interactive one must still answer its interactive work at interactive
/// latency.
public enum DriverQoSCeiling: Int, Equatable, Comparable, Sendable {
  case utility = 0
  case userInitiated = 1
  case userInteractive = 2

  public static func < (a: DriverQoSCeiling, b: DriverQoSCeiling) -> Bool {
    a.rawValue < b.rawValue
  }
}

public enum FamilyPolicy {
  /// The section 9.3 ceiling table. Display, input and audio drivers are
  /// UserInteractive; storage, network, GPU, camera and sensor drivers are
  /// UserInitiated; everything else is Utility. Network families are
  /// `NetworkInterface` itself and the link-specific network families
  /// `Wifi` and `Cellular`, whose drivers carry network traffic exactly as
  /// an Ethernet driver does (DV-028). Unknown families default to Utility:
  /// a family absent from the table has no interactive latency requirement
  /// the specification names.
  public static func ceiling(family: String) -> DriverQoSCeiling {
    switch family {
    case "Display", "Input", "Audio":
      return .userInteractive
    case "Block", "NetworkInterface", "Wifi", "Cellular", "Gpu", "Camera", "Sensors":
      return .userInitiated
    default:
      return .utility
    }
  }

  /// The ceiling of one driver process from the families it offers. With no
  /// families the driver has no latency requirement at all: Utility.
  public static func ceiling(families: [String]) -> DriverQoSCeiling {
    families.map { ceiling(family: $0) }.max() ?? .utility
  }

  /// Section 9.3: audio and display drivers — and only those — may use the
  /// Deadline class, within the budget their family's policy allows. The
  /// budget itself is family policy input to the shell, not a constant here.
  public static func mayUseDeadlineClass(families: [String]) -> Bool {
    families.contains("Audio") || families.contains("Display")
  }
}
