import Foundation

/// The compiler front KCode puts between SwiftPM and `swiftc` for a build
/// whose destination differs from the host tools SwiftPM also compiles.
///
/// SwiftPM applies package-wide `-Xswiftc` and `-Xlinker` flags to every
/// compile in the graph. In a KiOS cross build those flags name the
/// destination's module set, while macro and build-plugin executables are
/// host programs and must keep the host SDK. The proxy rewrites the target
/// platform's versioned triples exactly as the build needs, removes the
/// target-only KiOS compile surface from host compiles, and then execs the
/// toolchain's real compiler. It is invoked through `SWIFT_EXEC`; the
/// marker variables below mean an ordinary `kcode` invocation is never
/// affected.
public enum SwiftCompilerProxy {
  /// Set to `1` in the compiler subprocess environment when KCode is acting
  /// as the compiler proxy.
  public static let activationVariable = "KCODE_SWIFTC_PROXY"
  /// Names the toolchain's real `swiftc`.
  public static let realCompilerVariable = "KCODE_SWIFTC_REAL"
  /// The destination triple target compiles use.
  public static let targetTripleVariable = "KCODE_SWIFTC_TARGET_TRIPLE"
  /// The number of indexed target module-directory variables.
  public static let moduleDirectoryCountVariable = "KCODE_SWIFTC_MODULE_DIR_COUNT"

  /// The indexed environment variable for one target module directory.
  static func moduleDirectoryVariable(_ index: Int) -> String {
    "KCODE_SWIFTC_MODULE_DIR_\(index)"
  }

  /// Whether this process was launched as the compiler proxy.
  public static func isActive(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
    environment[activationVariable] == "1"
  }

  /// The environment SwiftPM needs so its compiler invocations come back to
  /// this KCode executable as proxy invocations.
  public static func environment(
    targetTriple: String,
    moduleDirectories: [URL],
    realCompiler: String,
    proxyExecutable: String
  ) -> [String: String] {
    var environment = [
      "SWIFT_EXEC": proxyExecutable,
      activationVariable: "1",
      realCompilerVariable: realCompiler,
      targetTripleVariable: targetTriple,
      moduleDirectoryCountVariable: String(moduleDirectories.count),
    ]
    for (index, directory) in moduleDirectories.enumerated() {
      environment[moduleDirectoryVariable(index)] = directory.path
    }
    return environment
  }

  /// The executable SwiftPM should call to reach this running KCode again.
  /// An absolute invocation is reused; a bare invocation is resolved on the
  /// same `PATH` that found it. The bare name is the last resort and still
  /// behaves correctly in installations where SwiftPM resolves `SWIFT_EXEC`
  /// through `PATH`.
  public static func proxyExecutablePath(
    arguments: [String] = ProcessInfo.processInfo.arguments,
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> String {
    let invoked = arguments.first ?? "kcode"
    if invoked.contains("/") || invoked.contains("\\") {
      return URL(fileURLWithPath: invoked).standardizedFileURL.path
    }
    return ExecutableLocator.find(invoked, path: environment["PATH"]) ?? invoked
  }

  /// The `swiftc` belonging to a `swift` executable. Toolchain layouts keep
  /// the two beside each other. When `swift` is a launcher outside that
  /// layout, its `-print-target-info` names the real toolchain's runtime;
  /// using an unrelated `swiftc` from `PATH` would compile host tools with a
  /// different language version and SDK than the build itself.
  public static func swiftCompiler(forSwift swiftExecutable: String) throws -> String {
    #if os(Windows)
    let compilerName = "swiftc.exe"
    #else
    let compilerName = "swiftc"
    #endif

    let resolvedSwift: String
    if swiftExecutable.contains("/") || swiftExecutable.contains("\\") {
      resolvedSwift = swiftExecutable
    } else {
      resolvedSwift = ExecutableLocator.find(swiftExecutable) ?? swiftExecutable
    }
    if resolvedSwift.contains("/") || resolvedSwift.contains("\\") {
      let sibling = URL(fileURLWithPath: resolvedSwift)
        .deletingLastPathComponent()
        .appending(path: compilerName)
        .path
      if FileManager.default.isExecutableFile(atPath: sibling) {
        return sibling
      }
    }

    let command = Command(executable: resolvedSwift, arguments: ["-print-target-info"])
    let process = try ProcessRunner.makeProcess(command)
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    try process.run()
    try pipe.fileHandleForWriting.close()
    let output = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      throw KCodeError.commandFailed(command: command.display, status: process.terminationStatus)
    }
    let object = try JSONSerialization.jsonObject(with: output)
    guard let targetInfo = object as? [String: Any],
          let paths = targetInfo["paths"] as? [String: Any],
          let runtimeResourcePath = paths["runtimeResourcePath"] as? String,
          !runtimeResourcePath.isEmpty
    else {
      throw KCodeError.invalidArgument(
        "`\(resolvedSwift) -print-target-info` did not report paths.runtimeResourcePath")
    }
    // `<toolchain>/usr/lib/swift` goes up to `<toolchain>/usr`, then into
    // the toolchain's binary directory.
    let compiler = URL(fileURLWithPath: runtimeResourcePath)
      .deletingLastPathComponent()
      .deletingLastPathComponent()
      .appending(path: "bin", directoryHint: .isDirectory)
      .appending(path: compilerName)
      .path
    guard FileManager.default.isExecutableFile(atPath: compiler) else {
      throw KCodeError.programMissing(
        name: compiler,
        hint: "The Swift toolchain reported by `\(resolvedSwift) -print-target-info` has no compiler there.")
    }
    return compiler
  }

  /// Runs the proxy: transform the compiler arguments for the compile's
  /// target, invoke the real compiler, and return its status.
  public static func main(
    _ arguments: [String],
    environment: [String: String] = ProcessInfo.processInfo.environment
  ) -> Int32 {
    guard let realCompiler = environment[realCompilerVariable], !realCompiler.isEmpty else {
      writeError("kcode compiler proxy: \(realCompilerVariable) does not name swiftc")
      return 1
    }

    var moduleDirectories: [URL] = []
    let moduleDirectoryCount = Int(environment[moduleDirectoryCountVariable] ?? "") ?? 0
    for index in 0..<moduleDirectoryCount {
      guard let path = environment[moduleDirectoryVariable(index)], !path.isEmpty else { continue }
      moduleDirectories.append(URL(fileURLWithPath: path, isDirectory: true))
    }

    let transformed = transformArguments(
      arguments,
      targetTriple: environment[targetTripleVariable],
      moduleDirectories: moduleDirectories)
    var removals: Set<String> = [
      "SWIFT_EXEC",
      "SWIFT_EXEC_MANIFEST",
      activationVariable,
      realCompilerVariable,
      targetTripleVariable,
      moduleDirectoryCountVariable,
    ]
    for index in 0..<moduleDirectoryCount {
      removals.insert(moduleDirectoryVariable(index))
    }
    let command = Command(
      executable: realCompiler,
      arguments: transformed,
      environmentRemovals: removals,
      inheritsTerminal: true)
    do {
      let process = try ProcessRunner.makeProcess(command)
      try process.run()
      // This proxy process exists for exactly one compiler invocation, so a
      // blocking wait adds no scheduler or polling latency here.
      process.waitUntilExit()
      return process.terminationStatus
    } catch {
      writeError("kcode compiler proxy: could not run \(realCompiler): \(error)")
      return 1
    }
  }

  /// Rewrites target-platform compile triples and removes target-only KiOS
  /// flags from host compiles. A target compile is one whose final `-target`
  /// is the destination triple; SwiftPM's native engine may first plan it at
  /// a package's older deployment target, so same-platform triples are
  /// rewritten before that check.
  static func transformArguments(
    _ arguments: [String],
    targetTriple: String?,
    moduleDirectories: [URL]
  ) -> [String] {
    guard let targetTriple, !targetTriple.isEmpty else { return arguments }
    var transformed = arguments
    for index in transformed.indices.dropLast()
    where transformed[index] == "-target" && sameTripleShape(transformed[index + 1], targetTriple) {
      transformed[index + 1] = targetTriple
    }

    var finalTarget: String?
    for index in transformed.indices.dropLast() where transformed[index] == "-target" {
      finalTarget = transformed[index + 1]
    }
    guard finalTarget != targetTriple else { return transformed }
    return strippingTargetOnlyArguments(transformed, moduleDirectories: moduleDirectories)
  }

  /// Whether two triples differ only by OS version numbers. Unlike a plain
  /// text substitution, architectures stay significant: `arm64` and
  /// `x86_64` compiles of one OS are not the same target.
  static func sameTripleShape(_ left: String, _ right: String) -> Bool {
    normalizedTripleShape(left) == normalizedTripleShape(right)
  }

  /// A target triple with version digits removed from its OS components.
  static func normalizedTripleShape(_ triple: String) -> String {
    triple.split(separator: "-", omittingEmptySubsequences: false)
      .enumerated()
      .map { index, component in
        guard index >= 2 else { return String(component) }
        return strippingTrailingVersion(component)
      }
      .joined(separator: "-")
  }

  /// Removes a trailing numeric version (`ios27.0` → `ios`) from one triple
  /// component, leaving non-version text (`macabi`, `gnu`) untouched.
  static func strippingTrailingVersion(_ component: Substring) -> String {
    guard let firstVersionCharacter = component.firstIndex(where: { character in
      character.isNumber || character == "."
    }) else {
      return String(component)
    }
    let suffix = component[firstVersionCharacter...]
    guard suffix.contains(where: \.isNumber),
          suffix.allSatisfy({ character in character.isNumber || character == "." })
    else {
      return String(component)
    }
    return String(component[..<firstVersionCharacter])
  }

  /// Removes the compile and link surface that belongs only to the target's
  /// KiOS module set. The open-source Foundation's `Darwin` implicit import
  /// deliberately stays: host Apple compiles use Apple's Foundation, whose
  /// surface includes the same Darwin symbols.
  static func strippingTargetOnlyArguments(
    _ arguments: [String],
    moduleDirectories: [URL]
  ) -> [String] {
    let modulePaths = moduleDirectories.map { $0.standardizedFileURL.path }
    func insideModuleSet(_ path: String) -> Bool {
      modulePaths.contains { modulePath in
        path == modulePath || path.hasPrefix(modulePath + "/")
      }
    }
    func implicitlyImportedFoundationModule(_ module: String?) -> Bool {
      module == "FoundationNetworking" || module == "FoundationXML"
    }

    var output: [String] = []
    var index = 0
    while index < arguments.count {
      let argument = arguments[index]
      let next = index + 1 < arguments.count ? arguments[index + 1] : nil
      let next2 = index + 2 < arguments.count ? arguments[index + 2] : nil
      let next3 = index + 3 < arguments.count ? arguments[index + 3] : nil

      if argument == "-Xlinker", next == "-L", next2 == "-Xlinker",
         let next3, insideModuleSet(next3) {
        index += 4
      } else if argument == "-Xlinker", next == "-L", let next2, insideModuleSet(next2) {
        index += 3
      } else if argument == "-Xlinker", let next, next.hasPrefix("-L"), next != "-L",
                insideModuleSet(String(next.dropFirst(2))) {
        index += 2
      } else if argument == "-Xcc", let next, next.hasPrefix("-I"), next != "-I",
                insideModuleSet(String(next.dropFirst(2))) {
        index += 2
      } else if argument == "-Xcc", next == "-I", next2 == "-Xcc",
                let next3, insideModuleSet(next3) {
        index += 4
      } else if argument == "-Xcc", next == "-I", let next2, insideModuleSet(next2) {
        index += 3
      } else if argument == "-Xcc", let next, next.hasPrefix("-fmodule-map-file="),
                insideModuleSet(String(next.dropFirst("-fmodule-map-file=".count))) {
        index += 2
      } else if argument == "-Xcc", next == "-fmodule-map-file", next2 == "-Xcc",
                let next3, insideModuleSet(next3) {
        index += 4
      } else if argument == "-Xcc", next == "-fmodule-map-file", let next2, insideModuleSet(next2) {
        index += 3
      } else if argument == "-Xfrontend", next == "-import-module", next2 == "-Xfrontend",
         implicitlyImportedFoundationModule(next3) {
        index += 4
      } else if argument == "-import-module", implicitlyImportedFoundationModule(next) {
        index += 2
      } else if argument == "-I", let next, insideModuleSet(next) {
        index += 2
      } else if argument.hasPrefix("-I"), insideModuleSet(String(argument.dropFirst(2))) {
        index += 1
      } else if argument == "-L", let next, insideModuleSet(next) {
        index += 2
      } else if argument.hasPrefix("-L"), insideModuleSet(String(argument.dropFirst(2))) {
        index += 1
      } else if argument == "-fmodule-map-file", let next, insideModuleSet(next) {
        index += 2
      } else if argument.hasPrefix("-fmodule-map-file="),
                insideModuleSet(String(argument.dropFirst("-fmodule-map-file=".count))) {
        index += 1
      } else if argument == "-Xlinker", let next, insideModuleSet(next) {
        index += 2
      } else if argument == "-module-alias", next != nil {
        index += 2
      } else if argument == "-DKIOS_OPEN_SOURCE_FOUNDATION" {
        index += 1
      } else {
        output.append(argument)
        index += 1
      }
    }
    return output
  }

  private static func writeError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
  }
}
