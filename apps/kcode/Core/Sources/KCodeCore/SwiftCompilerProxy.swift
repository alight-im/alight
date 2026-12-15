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

  static let incrementalLimitVariable = "KCODE_SWIFTC_INCREMENTAL_SOURCE_LIMIT"

  /// SwiftPM supplies a line-delimited response file to the native driver.
  /// Stop counting as soon as the target needs a full compile. The compiler
  /// still receives its original source list, output map and batching flags.
  static func boundedIncrementalArguments(_ arguments: [String], limit: Int) throws -> [String] {
    guard arguments.contains("-incremental"), arguments.contains("-c") else { return arguments }
    var remaining = limit
    for argument in arguments {
      if argument.hasPrefix("@") {
        let path = URL(fileURLWithPath: String(argument.dropFirst()))
        guard path.lastPathComponent == "sources" else { continue }
        let file = try FileHandle(forReadingFrom: path)
        defer { file.closeFile() }
        var endsWithNewline = true
        while let chunk = try file.read(upToCount: 32_768), !chunk.isEmpty {
          for byte in chunk where byte == 10 {
            remaining -= 1
            if remaining < 0 { break }
          }
          if remaining < 0 { break }
          endsWithNewline = chunk.last == 10
        }
        if !endsWithNewline { remaining -= 1 }
      } else if argument.hasSuffix(".swift") {
        remaining -= 1
      }
      if remaining < 0 { return arguments.filter { $0 != "-incremental" } }
    }
    return arguments
  }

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
    // A launcher directory can contain both swift and swiftc (for example
    // Swiftly). Calling the second launcher from inside the first recurses.
    // Trust siblings only inside a toolchain's usr/bin directory.
    let bin = URL(fileURLWithPath: resolvedSwift).deletingLastPathComponent()
    let sibling = bin.appending(path: compilerName).path
    if bin.lastPathComponent == "bin", bin.deletingLastPathComponent().lastPathComponent == "usr",
       FileManager.default.isExecutableFile(atPath: sibling) {
      return sibling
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

    var invocation = arguments
    if let limit = environment[incrementalLimitVariable].flatMap(Int.init) {
      do {
        invocation = try boundedIncrementalArguments(arguments, limit: limit)
      } catch {
        writeError("kcode compiler proxy: cannot read the target source list: \(error)")
        return 1
      }
    }
    let transformed = transformArguments(
      invocation,
      targetTriple: environment[targetTripleVariable],
      moduleDirectories: moduleDirectories)
    var removals: Set<String> = [
      "SWIFT_EXEC",
      "SWIFT_EXEC_MANIFEST",
      incrementalLimitVariable,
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

  /// Whether host compilers can import the Darwin module. Apple platforms
  /// carry it in their toolchain; Linux, Windows, Android and web hosts do
  /// not. A cross build toward an Apple target still imports Darwin into the
  /// destination compile, but the same forced import must not reach the host
  /// tools SwiftPM compiles for those non-Apple hosts.
  static var hostSupportsDarwinModule: Bool {
    #if canImport(Darwin)
    true
    #else
    false
    #endif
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
    let carriesKiosModuleSet = !moduleDirectories.isEmpty
    // Native SwiftPM puts host tools in *-tool.build directories, including
    // dependencies shared with the destination. They run on the build machine
    // even when the application is also a macOS executable.
    if carriesKiosModuleSet, arguments.indices.dropLast().contains(where: { index in
      ["-output-file-map", "-emit-module-path", "-o"].contains(arguments[index])
        && arguments[index + 1].split(whereSeparator: { $0 == "/" || $0 == "\\" })
          .contains(where: { $0.hasSuffix("-tool.build") || $0 == "Modules-tool" })
    }) {
      return strippingTargetOnlyArguments(arguments, moduleDirectories: moduleDirectories)
    }
    guard let targetTriple, !targetTriple.isEmpty else {
      guard carriesKiosModuleSet else { return arguments }
      // Dependency manifests often specify older deployment floors than
      // the SDK. Raise only macOS targets below the module set's floor.
      var host = arguments
      for index in host.indices.dropLast() where host[index] == "-target" {
        let triple = host[index + 1]
        guard let separator = triple.range(of: "-apple-macos") else { continue }
        let version = triple[separator.upperBound...].drop(while: { $0 == "x" })
        let floor = Platform.macOS.defaultOSVersion
        if version.allSatisfy({ $0.isNumber || $0 == "." }),
           String(version).compare(floor, options: .numeric) == .orderedAscending {
          host[index + 1] = String(triple[..<separator.lowerBound]) + "-apple-macosx" + floor
        }
      }
      return applyingDependencyModuleTransforms(host)
    }
    var transformed = arguments
    for index in transformed.indices.dropLast()
    where transformed[index] == "-target" && sameTripleShape(transformed[index + 1], targetTriple) {
      transformed[index + 1] = targetTriple
    }

    var finalTarget: String?
    for index in transformed.indices.dropLast() where transformed[index] == "-target" {
      finalTarget = transformed[index + 1]
    }
    guard finalTarget == targetTriple else {
      return strippingTargetOnlyArguments(transformed, moduleDirectories: moduleDirectories)
    }
    return carriesKiosModuleSet ? applyingDependencyModuleTransforms(transformed) : transformed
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

  /// Applies the module-specific compile behavior needed by packages in
  /// Harmony's dependency graph. These are source-level compatibility
  /// constraints, not patches to the dependency checkouts:
  ///
  /// - `Atomics` compiles outside Foundation's compatibility surface, so the
  ///   imports that make the open-source Foundation look like Apple's one
  ///   module must not be forced into it.
  /// - `Crypto` must never see `CryptoKit=Crypto`: inside swift-crypto that
  ///   alias makes the module import itself.
  /// - SwiftTLS, X509, SwiftNetwork and NIOQUIC use CoreFoundation
  ///   or Security names that Apple's module re-exports used to make visible.
  ///   The proxy makes the same modules visible as compiler inputs where the
  ///   KiOS compile surface provides them, instead of patching the dependency
  ///   checkouts.
  static func applyingDependencyModuleTransforms(_ arguments: [String]) -> [String] {
    guard let moduleName = moduleName(in: arguments) else { return arguments }
    let transformsAtomics = moduleName == "Atomics"
    let transformsCrypto = moduleName == "Crypto"
    let implicitImports = dependencyImplicitImports(for: moduleName)

    guard transformsAtomics || transformsCrypto || !implicitImports.isEmpty
    else { return arguments }

    var output: [String] = []
    var index = 0
    while index < arguments.count {
      let argument = arguments[index]
      let next = index + 1 < arguments.count ? arguments[index + 1] : nil
      let next2 = index + 2 < arguments.count ? arguments[index + 2] : nil
      let next3 = index + 3 < arguments.count ? arguments[index + 3] : nil

      if transformsAtomics,
         argument == "-Xfrontend", next == "-import-module", next2 == "-Xfrontend",
         implicitlyImportedFoundationModule(next3) {
        index += 4
      } else if transformsAtomics,
                argument == "-import-module", implicitlyImportedFoundationModule(next) {
        index += 2
      } else if transformsCrypto,
                argument == "-module-alias", next == "CryptoKit=Crypto" {
        index += 2
      } else {
        output.append(argument)
        index += 1
      }
    }

    return appendingDependencyImplicitImports(implicitImports, to: output)
  }

  /// The compatibility imports one dependency module needs when the Kios
  /// open-source-Foundation surface replaces Apple's mutually re-exporting
  /// module arrangement.
  static func dependencyImplicitImports(for moduleName: String) -> [String] {
    switch moduleName {
    case "SwiftTLS", "SwiftNetwork":
      return ["Security"]
    case "X509":
      return ["CoreFoundation", "Security"]
    case "NIOQUIC":
      return ["CoreFoundation"]
    default:
      return []
    }
  }

  /// Adds the dependency's compatibility imports unless the compile already
  /// has them or the module surface does not provide the underlying module.
  static func appendingDependencyImplicitImports(_ modules: [String], to arguments: [String]) -> [String] {
    var output = arguments
    for module in modules
    where shouldInjectDependencyImplicitImport(module, in: output) && !hasImplicitImport(module, in: output) {
      output += ["-Xfrontend", "-import-module", "-Xfrontend", module]
    }
    return output
  }

  /// Whether a compatibility import can resolve in this compile. Core
  /// Foundation comes from the open-source Foundation replacement; Security
  /// comes from the KSecurity alias or, for an Apple destination, from the
  /// platform SDK when the compile intentionally does not replace Security.
  static func shouldInjectDependencyImplicitImport(_ module: String, in arguments: [String]) -> Bool {
    switch module {
    case "CoreFoundation":
      return arguments.contains("-DKIOS_OPEN_SOURCE_FOUNDATION")
    case "Security":
      return aliasesSecurity(arguments) || hasAppleTarget(arguments)
    default:
      return false
    }
  }

  /// Whether the compiler invocation already carries `-import-module` for
  /// `module`, in either the driver's frontend-pair spelling or the direct
  /// frontend spelling the harness emits.
  static func hasImplicitImport(_ module: String, in arguments: [String]) -> Bool {
    var index = 0
    while index < arguments.count {
      let next = index + 1 < arguments.count ? arguments[index + 1] : nil
      let next2 = index + 2 < arguments.count ? arguments[index + 2] : nil
      let next3 = index + 3 < arguments.count ? arguments[index + 3] : nil
      if arguments[index] == "-import-module", next == module { return true }
      if arguments[index] == "-Xfrontend", next == "-import-module",
         next2 == "-Xfrontend", next3 == module {
        return true
      }
      index += 1
    }
    return false
  }

  /// The `-module-name` of one compiler invocation.
  static func moduleName(in arguments: [String]) -> String? {
    for index in arguments.indices.dropLast() where arguments[index] == "-module-name" {
      return arguments[index + 1]
    }
    return nil
  }

  /// Whether `module` is one of the open-source Foundation pieces Apple's
  /// Foundation folds into the `Foundation` module.
  static func implicitlyImportedFoundationModule(_ module: String?) -> Bool {
    module == "FoundationNetworking" || module == "FoundationXML"
  }

  /// Whether an implicit compatibility import belongs only to the target
  /// compile when a host compile is being stripped. Networking and XML are
  /// always target-owned here because host tools use their own toolchain's
  /// Foundation layout. Darwin is target-owned only when the host cannot
  /// import it; on an Apple host the same module is already part of the
  /// host's Foundation compile surface.
  static func targetOnlyImplicitFoundationModule(
    _ module: String?,
    hostSupportsDarwinModule: Bool
  ) -> Bool {
    if implicitlyImportedFoundationModule(module) { return true }
    return module == "Darwin" && !hostSupportsDarwinModule
  }

  /// Whether the compiler invocation's final target is an Apple triple.
  static func hasAppleTarget(_ arguments: [String]) -> Bool {
    var finalTarget: String?
    for index in arguments.indices.dropLast() where arguments[index] == "-target" {
      finalTarget = arguments[index + 1]
    }
    return finalTarget?.contains("-apple-") == true
  }

  /// Whether the arguments already alias `Security` to another module.
  static func aliasesSecurity(_ arguments: [String]) -> Bool {
    for index in arguments.indices.dropLast()
    where arguments[index] == "-module-alias" && arguments[index + 1].hasPrefix("Security=") {
      return true
    }
    return false
  }

  /// Removes the compile and link surface that belongs only to the target's
  /// KiOS module set. The open-source Foundation's `Darwin` implicit import
  /// stays for host compiles on Apple platforms, whose Foundation surface
  /// includes the same Darwin symbols, and is removed on non-Apple hosts,
  /// whose toolchains have no Darwin module.
  static func strippingTargetOnlyArguments(
    _ arguments: [String],
    moduleDirectories: [URL],
    hostSupportsDarwinModule: Bool = Self.hostSupportsDarwinModule
  ) -> [String] {
    let modulePaths = moduleDirectories.map { $0.standardizedFileURL.path }
    func insideModuleSet(_ path: String) -> Bool {
      modulePaths.contains { modulePath in
        path == modulePath || path.hasPrefix(modulePath + "/")
      }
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
      } else if argument == "-Xcc", (next == "-I" || next == "-idirafter"), next2 == "-Xcc",
                let next3, insideModuleSet(next3) {
        index += 4
      } else if argument == "-Xcc", (next == "-I" || next == "-idirafter"), let next2, insideModuleSet(next2) {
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
         targetOnlyImplicitFoundationModule(
          next3, hostSupportsDarwinModule: hostSupportsDarwinModule) {
        index += 4
      } else if argument == "-import-module",
                targetOnlyImplicitFoundationModule(
                  next, hostSupportsDarwinModule: hostSupportsDarwinModule) {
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
      } else if argument == "-Xcc", next == "-DKIOS_OPEN_SOURCE_FOUNDATION" {
        // The open-source Foundation define reaches Clang compilations as a forwarded pair. Strip
        // the pair together: removing only the value would leave a dangling `-Xcc`, which the
        // frontend then misreads as another compiler argument.
        index += 2
      } else if argument == "-D",
                next == "KIOS_OPEN_SOURCE_FOUNDATION" || next == "KIOS" {
        index += 2
      } else if argument == "-DKIOS_OPEN_SOURCE_FOUNDATION" || argument == "-DKIOS" {
        index += 1
      } else if argument == "-typecheck" {
        // A destination typecheck-only pass describes how target modules are emitted, not how the
        // host's macro and plugin executables link. Leaving the flag on host compiles makes their
        // objects intentionally absent and every executable link fail.
        index += 1
      } else if argument == "-Xfrontend", next == "-disable-objc-attr-requires-foundation-module" {
        index += 2
      } else if argument == "-disable-objc-attr-requires-foundation-module" {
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
