import Foundation

/// A simulator device and the runtime it belongs to, decoded from
/// CoreSimulator's `simctl list -j` external interface.
struct SimulatorDeviceSelection: Sendable, Equatable {
  /// The device UDID `simctl` operations use.
  var udid: String
  /// The device name, for diagnostics.
  var name: String
  /// The device state when it was selected.
  var state: String
  /// The runtime's root directory, which carries the platform's `xctest`
  /// runner under `Developer/usr/bin`.
  var runtimeRoot: URL
}

/// CoreSimulator's externally documented device state. Only the fields a
/// simulator test run consumes are decoded; the rest of simctl's JSON remains
/// forward-compatible.
struct SimulatorInventory: Decodable {
  struct Device: Decodable {
    var udid: String
    var name: String
    var state: String
    var isAvailable: Bool
  }

  struct Runtime: Decodable {
    var identifier: String
    var platform: String
    var version: String
    var name: String?
    var runtimeRoot: String
    var isAvailable: Bool
    var supportedArchitectures: [String]?
  }

  var devices: [String: [Device]]
  var runtimes: [Runtime]

  /// Chooses the simulator `destination` names. A device without a name or
  /// UDID prefers one already booted so repeated test runs do not churn the
  /// fleet through simulator boots; ties are ordered for reproducibility.
  func selection(for destination: Destination) throws -> SimulatorDeviceSelection {
    guard destination.platform == .iOSSimulator else {
      throw KCodeError.invalidArgument(
        "simulator tests are implemented for iOS Simulator, not \(destination.platform.rawValue)")
    }
    guard let triple = destination.targetTriple,
          let architecture = triple.split(separator: "-").first
    else {
      throw KCodeError.invalidArgument("the iOS Simulator destination has no target triple")
    }
    let architectureName = String(architecture)
    let runtimes = self.runtimes.filter { runtime in
      runtime.isAvailable
        && runtime.platform.caseInsensitiveCompare("iOS") == .orderedSame
        && runtime.version == destination.osVersion
        && (runtime.supportedArchitectures?.contains(architectureName) ?? true)
    }
    var candidates: [(device: Device, runtime: Runtime)] = []
    for runtime in runtimes {
      for device in devices[runtime.identifier] ?? [] where device.isAvailable {
        if let id = destination.id, device.udid != id { continue }
        if let name = destination.name, device.name != name { continue }
        candidates.append((device: device, runtime: runtime))
      }
    }
    if candidates.isEmpty {
      let description = [
        destination.name.map { "name `\($0)`" },
        destination.id.map { "id `\($0)`" },
      ].compactMap { $0 }.joined(separator: " and ")
      throw KCodeError.invalidArgument(
        "no available iOS \(destination.osVersion) simulator \(description.isEmpty ? "matches the destination" : description)")
    }
    let chosen = candidates.sorted { left, right in
      let leftBooted = left.device.state == "Booted"
      let rightBooted = right.device.state == "Booted"
      if leftBooted != rightBooted { return leftBooted }
      if left.device.name != right.device.name { return left.device.name < right.device.name }
      return left.device.udid < right.device.udid
    }[0]
    return SimulatorDeviceSelection(
      udid: chosen.device.udid,
      name: chosen.device.name,
      state: chosen.device.state,
      runtimeRoot: URL(fileURLWithPath: chosen.runtime.runtimeRoot)
    )
  }
}

/// The small CoreSimulator surface KCode needs. `xcrun` is the platform's
/// supported lookup mechanism for CoreSimulator and the simulator SDK; the
/// system xcrun is used rather than KCode's own compatibility shim, which
/// intentionally implements toolchain lookup rather than recursive simulator
/// control.
struct SimulatorControl: Sendable {
  /// The system `xcrun` executable.
  var xcrun: String

  /// Creates a controller. `KCODE_SYSTEM_XCRUN` is test and image tooling's
  /// explicit override; the production default is Darwin's stable system
  /// xcrun path, never a machine-specific Xcode installation path.
  init(environment: [String: String] = ProcessInfo.processInfo.environment) {
    xcrun = environment["KCODE_SYSTEM_XCRUN"].flatMap { $0.isEmpty ? nil : $0 } ?? "/usr/bin/xcrun"
  }

  /// A simctl invocation.
  func simctlCommand(_ arguments: [String]) -> Command {
    Command(executable: xcrun, arguments: ["simctl"] + arguments)
  }

  /// Reads CoreSimulator's device and runtime inventory.
  func inventory() async throws -> SimulatorInventory {
    let lines = try await ProcessRunner.output(of: simctlCommand(["list", "-j"]))
    let data = Data(lines.joined(separator: "\n").utf8)
    do {
      return try JSONDecoder().decode(SimulatorInventory.self, from: data)
    } catch {
      throw KCodeError.invalidArgument("could not read simctl's simulator inventory: \(error)")
    }
  }

  /// Resolves the destination to a concrete device.
  func selection(for destination: Destination) async throws -> SimulatorDeviceSelection {
    try await inventory().selection(for: destination)
  }

  /// Boots the selected device when needed and waits for the boot to finish.
  func boot(_ device: SimulatorDeviceSelection) async throws {
    if device.state == "Shutdown" {
      let boot = simctlCommand(["boot", device.udid])
      let bootStatus = try await ProcessRunner.run(boot)
      guard bootStatus == 0 else {
        throw KCodeError.commandFailed(command: boot.display, status: bootStatus)
      }
    }
    let command = simctlCommand(["bootstatus", device.udid, "-b"])
    let status = try await ProcessRunner.run(command)
    guard status == 0 else {
      throw KCodeError.commandFailed(command: command.display, status: status)
    }
  }

  /// The iPhone Simulator platform directory the selected toolchain's Xcode
  /// installation reports. XCTest, Swift Testing and their support libraries
  /// are platform content rather than part of the simulator runtime.
  func iPhoneSimulatorPlatformPath() async throws -> URL {
    let command = Command(
      executable: xcrun,
      arguments: ["--sdk", "iphonesimulator", "--show-sdk-platform-path"])
    let lines = try await ProcessRunner.output(of: command)
    guard let path = lines.last?.trimmingCharacters(in: .whitespacesAndNewlines), !path.isEmpty else {
      throw KCodeError.invalidArgument("xcrun gave no iPhone Simulator platform path")
    }
    return URL(fileURLWithPath: path)
  }

  /// The command spawning a process inside the simulator. Child environment
  /// variables must already carry simctl's `SIMCTL_CHILD_` prefix.
  func spawnCommand(
    device: SimulatorDeviceSelection,
    executable: URL,
    arguments: [String],
    childEnvironment: [String: String]
  ) -> Command {
    Command(
      executable: xcrun,
      arguments: ["simctl", "spawn", device.udid, executable.path] + arguments,
      environment: childEnvironment
    )
  }
}

/// The generated SwiftPM package for KCode's simulator test launcher. The
/// launcher is embedded and generated beside derived data rather than resolved
/// through KCode's own source checkout, so an installed KCode can cross-build
/// it without depending on paths that existed only on the build machine.
enum SimulatorTestHelperPackage {
  /// Writes or refreshes the package below `directory` and returns its root.
  static func write(in directory: URL) throws -> URL {
    let package = directory.appending(path: "Source", directoryHint: .isDirectory)
    let sources = package.appending(
      path: "Sources/KCodeSimulatorTestHelper", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: true)
    try write(Self.packageManifest, to: package.appending(path: "Package.swift"))
    try write(Self.entrypoint, to: sources.appending(path: "Entrypoint.swift"))
    return package
  }

  /// Writes `contents` only when they differ, preserving SwiftPM's inputs and
  /// therefore the helper's cache when nothing changed.
  private static func write(_ contents: String, to url: URL) throws {
    if let existing = FileManager.default.contents(atPath: url.path),
       existing == Data(contents.utf8) {
      return
    }
    try Data(contents.utf8).write(to: url, options: .atomic)
  }

  private static let packageManifest = #"""
// swift-tools-version: 6.4
import PackageDescription

let package = Package(
  name: "KCodeSimulatorTestHelper",
  platforms: [.iOS("17.0")],
  products: [.executable(name: "KCodeSimulatorTestHelper", targets: ["KCodeSimulatorTestHelper"])],
  targets: [.executableTarget(name: "KCodeSimulatorTestHelper")],
  swiftLanguageModes: [.v6]
)
"""#;

  /// Opens the test-bundle binary in-process and enters Swift Testing's
  /// SwiftPM-facing entry point. The unmodified argument vector intentionally
  /// reaches the entry point: Swift Testing recognises `--test-bundle-path`
  /// and interprets the remaining filter and library arguments exactly as it
  /// does in SwiftPM's host helper.
  private static let entrypoint = #"""
import Foundation
import Testing

@main
struct Entrypoint {
  static func main() async {
    let arguments = CommandLine.arguments
    guard arguments.count >= 3, arguments[1] == "--test-bundle-path" else { return }
    let bundlePath = arguments[2]
    guard dlopen(bundlePath, RTLD_LAZY | RTLD_FIRST) != nil else {
      let message = dlerror().flatMap { String(validatingCString: $0) } ?? "An unknown error occurred."
      fatalError("Failed to open test bundle at path \(bundlePath): \(message)")
    }

    // The image stays loaded for the rest of the process: Swift Testing
    // enumerates test declarations from every loaded image when its entry
    // point starts. iOS test bundles are loadable bundles and intentionally
    // do not contain the generated executable `main` SwiftPM uses on macOS.
    let status: CInt = await __swiftPMEntryPoint(passing: nil)
    exit(status)
  }
}
"""#;
}

/// A built `.xctest` bundle and the binary inside it.
struct SimulatorTestBundle: Sendable, Equatable {
  var bundle: URL
  var binary: URL

  /// Resolves the executable for the flat iOS bundle layout and the
  /// Contents/MacOS layout SwiftPM uses on macOS. `Info.plist` is authoritative;
  /// the bundle name is only the fallback for a missing or malformed entry.
  init(bundle: URL) throws {
    let flatInfo = bundle.appending(path: "Info.plist")
    let contents = bundle.appending(path: "Contents", directoryHint: .isDirectory)
    let contentsInfo = contents.appending(path: "Info.plist")
    let info = FileManager.default.fileExists(atPath: flatInfo.path) ? flatInfo : contentsInfo
    var executable = bundle.deletingPathExtension().lastPathComponent
    if let data = FileManager.default.contents(atPath: info.path) {
      do {
        if let entries = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
           let declared = entries["CFBundleExecutable"] as? String,
           !declared.isEmpty {
          executable = declared
        }
      } catch {
        throw KCodeError.invalidArgument("could not read \(info.path): \(error)")
      }
    }
    let candidates = [
      contents.appending(path: "MacOS", directoryHint: .isDirectory).appending(path: executable),
      bundle.appending(path: executable),
    ]
    guard let binary = candidates.first(where: {
      FileManager.default.isExecutableFile(atPath: $0.path)
    }) else {
      throw KCodeError.artifactMissing(
        "the test executable in \(bundle.path) (tried \(candidates.map(\.path).joined(separator: ", ")))")
    }
    self.bundle = bundle
    self.binary = binary
  }
}
