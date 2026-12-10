import Foundation

/// A parsed `xcodebuild` invocation, the "old API" KCode emulates so tools
/// that shell out to xcodebuild work unmodified against SwiftPM packages.
public struct XcodebuildRequest: Sendable, Equatable {
  /// What the invocation asks for.
  public enum Action: Sendable, Equatable {
    /// `build` (the default when no action word is given).
    case build
    /// `test`
    case test
    /// `clean`
    case clean
    /// `-list`: print the package's schemes (products and targets).
    case list
    /// `-showBuildSettings`: print resolved settings as `KEY = value`.
    case showBuildSettings
    /// `-version`.
    case version
  }

  /// The action to perform.
  public var action: Action
  /// The package directory, from `-package`, or the directory containing
  /// the `-project`/`-workspace` path. Nil means the current directory.
  public var package: URL?
  /// The `.xcodeproj` wrapper named by `-project`, when one was given.
  public var project: URL?
  /// `-scheme`.
  public var scheme: String?
  /// `-target`.
  public var target: String?
  /// `-configuration`.
  public var configuration: BuildConfiguration?
  /// `-destination`.
  public var destination: Destination?
  /// `-sdk` (a canonical name or a path).
  public var sdk: String?
  /// `-derivedDataPath`.
  public var derivedData: URL?
  /// `-toolchain`: an installed toolchain identifier or path.
  public var toolchain: String?
  /// `-jobs`: the maximum number of concurrent SwiftPM build jobs.
  public var jobs: Int?
  /// `-only-testing:` identifiers, joined for `swift test --filter`.
  public var testFilter: String?
  /// `-skip-testing:` identifiers, joined for `swift test --skip`.
  public var testSkip: String?
  /// `-enableCodeCoverage`.
  public var coverage: Bool
  /// `-resolvePackageDependencies` before building or testing.
  public var resolveDependencies: Bool
  /// `-resultBundlePath`: where a test result bundle is written.
  public var resultBundle: URL?
  /// `-quiet`.
  public var quiet: Bool
  /// `SETTING=value` pairs and `-` options KCode records but does not act
  /// on (`CODE_SIGNING_ALLOWED=NO`, `-parallelizeTargets`, …).
  public var settings: [String: String]

  /// Parses an xcodebuild argument list (without the program name).
  ///
  /// Bare action words (`build`, `test`, `clean`) set the action;
  /// `archive`, `analyze` and `exportArchive` throw
  /// `KCodeError.unsupportedOption`. `KEY=value` arguments go to
  /// `settings`. Options that take a value consume the next argument;
  /// `-enableCodeCoverage`, `-allowProvisioningUpdates` and similar
  /// boolean flags are recorded in `settings` and ignored.
  public init(arguments: [String]) throws {
    action = .build
    package = nil
    project = nil
    scheme = nil
    target = nil
    configuration = nil
    destination = nil
    sdk = nil
    derivedData = nil
    toolchain = nil
    jobs = nil
    testFilter = nil
    testSkip = nil
    coverage = false
    resolveDependencies = false
    resultBundle = nil
    quiet = false
    settings = [:]

    /// Options that consume the following argument.
    let valueOptions: Set<String> = [
      "-project", "-workspace", "-package", "-scheme", "-target",
      "-configuration", "-destination", "-sdk", "-derivedDataPath",
      "-resultBundlePath", "-xcconfig", "-toolchain", "-jobs",
      "-parallel-testing-worker-count", "-maximum-concurrent-test-simulators",
    ]
    /// Boolean options recorded but ignored.
    let flagOptions: Set<String> = [
      "-quiet", "-verbose", "-parallelizeTargets", "-enableCodeCoverage",
      "-allowProvisioningUpdates", "-allowProvisioningDeviceRegistration",
      "-skipUnavailableActions", "-disableAutomaticPackageResolution",
      "-onlyUsePackageVersionsFromResolvedFile", "-skipMacroValidation",
      "-test-timeouts-enabled", "-resolvePackageDependencies",
      "-skipPackageUpdates", "-disablePackageRepositoryCache",
      "-skipPackagePluginValidation", "-skipPackageSignatureValidation",
    ]

    var index = arguments.startIndex
    func optionValue(_ option: String, at index: inout Int) throws -> String {
      index += 1
      guard index < arguments.endIndex else {
        throw KCodeError.invalidArgument("`\(option)` needs a value")
      }
      return arguments[index]
    }

    while index < arguments.endIndex {
      let argument = arguments[index]
      switch argument {
      case "build": action = .build
      case "test": action = .test
      case "clean": action = .clean
      case "archive", "analyze", "exportArchive", "exportLocalizations", "importLocalizations":
        throw KCodeError.unsupportedOption(
          "xcodebuild \(argument): KCode builds and tests SwiftPM packages; it cannot \(argument) yet"
        )
      case "-list": action = .list
      case "-showBuildSettings": action = .showBuildSettings
      case "-version": action = .version
      case "-usage", "-help", "-h":
        action = .version
      case let option where valueOptions.contains(option):
        let value = try optionValue(option, at: &index)
        switch option {
        case "-package":
          package = URL(fileURLWithPath: value)
        case "-project":
          let url = URL(fileURLWithPath: value)
          project = url
          package = url.deletingLastPathComponent()
        case "-workspace":
          package = URL(fileURLWithPath: value).deletingLastPathComponent()
        case "-scheme": scheme = value
        case "-target": target = value
        case "-configuration": configuration = try BuildConfiguration(argument: value)
        case "-destination": destination = try Destination(specifier: value)
        case "-sdk": sdk = value
        case "-derivedDataPath": derivedData = URL(fileURLWithPath: value)
        case "-resultBundlePath": resultBundle = URL(fileURLWithPath: value)
        case "-toolchain": toolchain = value
        case "-jobs":
          guard let count = Int(value), count > 0 else {
            throw KCodeError.invalidArgument("-jobs must be a positive integer, not `\(value)`")
          }
          jobs = count
        default:
          settings[option] = value
        }
      case let option where option.hasPrefix("-only-testing:"):
        let filter = String(option.dropFirst("-only-testing:".count))
        testFilter = testFilter.map { $0 + "|" + filter } ?? filter
      case let option where option.hasPrefix("-skip-testing:"):
        let skip = String(option.dropFirst("-skip-testing:".count))
        testSkip = testSkip.map { $0 + "|" + skip } ?? skip
      case let option where flagOptions.contains(option):
        if option == "-quiet" { quiet = true }
        if option == "-enableCodeCoverage" { coverage = true }
        if option == "-resolvePackageDependencies" { resolveDependencies = true }
        settings[option] = "YES"
      case let pair where pair.contains("=") && !pair.hasPrefix("-"):
        let parts = pair.split(separator: "=", maxSplits: 1)
        settings[String(parts[0])] = parts.count > 1 ? String(parts[1]) : ""
      case let unknown where unknown.hasPrefix("-"):
        settings[unknown] = "YES"
      default:
        throw KCodeError.invalidArgument("unexpected argument `\(argument)`")
      }
      index += 1
    }
  }

  /// The `BuildRequest` equivalent of this invocation, defaulting the
  /// package to `defaultPackage` and the configuration to Debug.
  public func buildRequest(defaultPackage: URL) -> BuildRequest {
    var request = BuildRequest(
      package: package ?? defaultPackage,
      configuration: configuration ?? .debug
    )
    request.destination = destination
    request.derivedData = derivedData
    request.toolchain = toolchain
    request.jobs = jobs
    request.sdk = sdk
    request.codeCoverage = coverage
    request.resultBundle = resultBundle
    if let target {
      request.target = target
    }
    // A scheme resolves to a product or target lazily, in
    // `XcodebuildCompat`, because it needs the manifest.
    if settings["ENABLE_KIOS_ALIASING"] == "NO" {
      request.kiosAliasing = false
    }
    request.settings = settings
    return request
  }
}
