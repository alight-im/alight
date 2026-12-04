/// A platform KCode can target, as xcodebuild's `-destination` names them.
public enum Platform: String, Sendable, CaseIterable {
  case macOS = "macOS"
  /// An iOS-family build that runs on the Mac (`platform=macOS,variant=Mac
  /// Catalyst`): UIKit-shaped sources, the Mac's process model.
  case macCatalyst = "Mac Catalyst"
  case iOS = "iOS"
  case iOSSimulator = "iOS Simulator"
  case tvOS = "tvOS"
  case tvOSSimulator = "tvOS Simulator"
  case watchOS = "watchOS"
  case watchOSSimulator = "watchOS Simulator"
  case visionOS = "visionOS"
  case visionOSSimulator = "visionOS Simulator"

  /// Parses the platform spelling used in destination specifiers
  /// (`platform=iOS Simulator`) and common shorthand (`ios`, `iossimulator`).
  public init(argument: String) throws {
    switch argument.lowercased() {
    case "macos", "osx": self = .macOS
    case "mac catalyst", "maccatalyst", "macabi": self = .macCatalyst
    case "ios": self = .iOS
    case "ios simulator", "iossimulator", "iphonesimulator": self = .iOSSimulator
    case "tvos": self = .tvOS
    case "tvos simulator", "tvossimulator": self = .tvOSSimulator
    case "watchos": self = .watchOS
    case "watchos simulator", "watchossimulator": self = .watchOSSimulator
    case "visionos", "xros": self = .visionOS
    case "visionos simulator", "visionossimulator": self = .visionOSSimulator
    default:
      throw KCodeError.invalidArgument(
        "unknown platform `\(argument)`; expected one of: "
          + Platform.allCases.map(\.rawValue).joined(separator: ", ")
      )
    }
  }

  /// The Swift target triple for `osVersion` (a dotted version such as
  /// `"26.0"`), or nil for a host macOS build whose architecture is not named.
  /// `architecture` replaces the Apple Silicon default; naming it for macOS
  /// makes the triple explicit instead of leaving SwiftPM on the host.
  ///
  /// Simulator triples end in `-simulator`, the spelling LLVM and the SDK
  /// layout both use.
  public func triple(osVersion: String, architecture explicitArchitecture: String? = nil) -> String? {
    if self == .macOS, explicitArchitecture == nil { return nil }
    let architecture = explicitArchitecture ?? "arm64"
    return switch self {
    case .macOS: "\(architecture)-apple-macosx\(osVersion)"
    case .macCatalyst: "\(architecture)-apple-ios\(osVersion)-macabi"
    case .iOS: "\(architecture)-apple-ios\(osVersion)"
    case .iOSSimulator: "\(architecture)-apple-ios\(osVersion)-simulator"
    case .tvOS: "\(architecture)-apple-tvos\(osVersion)"
    case .tvOSSimulator: "\(architecture)-apple-tvos\(osVersion)-simulator"
    case .watchOS: "\(architecture)-apple-watchos\(osVersion)"
    case .watchOSSimulator: "\(architecture)-apple-watchos\(osVersion)-simulator"
    case .visionOS: "\(architecture)-apple-xros\(osVersion)"
    case .visionOSSimulator: "\(architecture)-apple-xros\(osVersion)-simulator"
    }
  }

  /// Whether the platform uses an iOS runtime triple. Mac Catalyst is one:
  /// its triple is `ios…-macabi`, so it needs the same iOS-family compile
  /// and link treatment as device and simulator builds.
  public var isIOSFamily: Bool {
    switch self {
    case .macCatalyst, .iOS, .iOSSimulator: true
    case .macOS, .tvOS, .tvOSSimulator, .watchOS, .watchOSSimulator, .visionOS, .visionOSSimulator: false
    }
  }

  /// The default OS version used when a destination says `OS=latest` or
  /// gives none. KCode ships against the iOS 27-era SDKs.
  public var defaultOSVersion: String {
    switch self {
    case .macOS: "27.0"
    case .macCatalyst: "27.0"
    case .iOS, .iOSSimulator: "27.0"
    case .tvOS, .tvOSSimulator: "27.0"
    case .watchOS, .watchOSSimulator: "27.0"
    case .visionOS, .visionOSSimulator: "27.0"
    }
  }
}
