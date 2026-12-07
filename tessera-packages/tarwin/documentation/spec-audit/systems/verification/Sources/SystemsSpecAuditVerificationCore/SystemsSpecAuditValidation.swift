import Foundation

/// One failed step in the end-to-end systems audit validation pass.
public struct SystemsSpecAuditValidationFailure {
  /// Machine-readable step name.
  public var step: String
  /// Human-readable failure summary.
  public var message: String
  /// Combined process output when the step was an external compiler invocation.
  public var processOutput: String

  /// Create a validation failure.
  public init(step: String, message: String, processOutput: String = "") {
    self.step = step
    self.message = message
    self.processOutput = processOutput
  }
}

/// Dimensions and elapsed time for one validation pass.
///
/// The measurement is operational evidence, not a machine-specific time
/// budget: callers compare the dimensions first and use the elapsed time to
/// investigate a regression rather than to accept or reject the shard.
public struct SystemsSpecAuditValidationMeasurement {
  /// Wall-clock milliseconds spent in the complete validation driver.
  public var elapsedMilliseconds: Int
  /// Root DocKit page files in the systems shard.
  public var pageCount: Int
  /// UTF-8 bytes in the rolling markdown ledger input.
  public var markdownByteCount: Int

  /// Create a validation measurement.
  public init(elapsedMilliseconds: Int, pageCount: Int, markdownByteCount: Int) {
    self.elapsedMilliseconds = elapsedMilliseconds
    self.pageCount = pageCount
    self.markdownByteCount = markdownByteCount
  }
}

/// Result of an end-to-end systems audit validation pass.
public struct SystemsSpecAuditValidationReport {
  /// Steps the driver attempted, in invocation order.
  public var attemptedSteps: [String]
  /// Every failure accumulated by independent steps.
  public var failures: [SystemsSpecAuditValidationFailure]
  /// Optional operation measurement requested by the caller.
  public var measurement: SystemsSpecAuditValidationMeasurement?

  /// Whether every attempted validation step passed.
  public var succeeded: Bool {
    failures.isEmpty
  }

  /// Create a validation report.
  public init(
    attemptedSteps: [String],
    failures: [SystemsSpecAuditValidationFailure],
    measurement: SystemsSpecAuditValidationMeasurement?
  ) {
    self.attemptedSteps = attemptedSteps
    self.failures = failures
    self.measurement = measurement
  }
}

/// End-to-end host validation driver for the systems audit shard.
///
/// The fidelity checker deliberately does not invoke the Swift toolchain: it
/// is a small pure checker that can inspect corrupted fixtures quickly. This
/// driver is the opposite adaptation layer. It keeps the compiler, typecheck
/// and strict documentation-extraction gates as separate processes while
/// tying them into one auditable operation with no machine-specific paths.
public struct SystemsSpecAuditValidationDriver {
  struct ProcessResult {
    var exitCode: Int32
    var output: String
  }

  struct BuildProducts {
    var dockitPath: String
    var modulesPath: String
  }

  enum DriverError: Error {
    case missingTool(String)
    case malformedPage(String, String)
  }

  /// Create a validation driver.
  public init() {}

  /// Validate the systems audit shard end to end.
  ///
  /// The default scratch directory is ignored build output inside the shard's
  /// verification package. `swift` and `swiftc` are resolved through the
  /// caller's `PATH`, so a queued shared-machine shim remains in control of
  /// compilation without any toolchain path being written into the tool.
  public func validate(
    repositoryOverride: String? = nil,
    scratchOverride: String? = nil,
    benchmark: Bool = false
  ) -> SystemsSpecAuditValidationReport {
    let started = Date()
    var attemptedSteps: [String] = []
    var failures: [SystemsSpecAuditValidationFailure] = []

    func pass(_ step: String) {
      attemptedSteps.append(step)
    }

    func fail(_ step: String, _ message: String, processOutput: String = "") {
      attemptedSteps.append(step)
      failures.append(
        SystemsSpecAuditValidationFailure(
          step: step,
          message: message,
          processOutput: processOutput
        )
      )
    }

    let verifier = SystemsSpecAuditVerifier()
    guard let repository = repositoryOverride.map({
      URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path
    }) ?? verifier.inferRepositoryRoot(from: FileManager.default.currentDirectoryPath) else {
      return SystemsSpecAuditValidationReport(
        attemptedSteps: ["repository"],
        failures: [
          SystemsSpecAuditValidationFailure(
            step: "repository",
            message: "could not infer repository root; pass --repo"
          ),
        ],
        measurement: nil
      )
    }

    let shardDirectory = (repository as NSString).appendingPathComponent(
      "tessera-packages/tarwin/documentation/spec-audit/systems"
    )
    let verificationDirectory = (shardDirectory as NSString).appendingPathComponent("verification")
    let scratchDirectory = scratchOverride.map {
      URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath).standardizedFileURL.path
    } ?? (verificationDirectory as NSString).appendingPathComponent(".build/systems-validation")
    let markdownPath = (repository as NSString).appendingPathComponent("tessera-packages/tarwin/docs/spec-audit.md")

    var conversionPassed = false
    do {
      let converter = SystemsSpecAuditConverter()
      let converted = try converter.convert(repositoryOverride: repository)
      let differences = converter.conversionDifferences(converted, shardDirectory: shardDirectory)
      if differences.isEmpty {
        conversionPassed = true
        pass("conversion-check")
      } else {
        fail("conversion-check", differences.joined(separator: "\n"))
      }
    } catch {
      fail("conversion-check", error.localizedDescription)
    }

    var sourcePassed = false
    var sourceVerifier = SystemsSpecAuditVerifier()
    let sourceExit = sourceVerifier.run(arguments: [
      "verify-systems-spec-audit",
      "--repo",
      repository,
    ])
    if sourceExit == 0 {
      sourcePassed = true
      pass("source-fidelity")
    } else {
      let detail = sourceVerifier.failureSummaries.joined(separator: "\n")
      fail(
        "source-fidelity",
        "verify-systems-spec-audit exited \(sourceExit)" + (detail.isEmpty ? "" : "\n\(detail)")
      )
    }

    var pageFiles: [String] = []
    do {
      pageFiles = try rootPageFiles(shardDirectory: shardDirectory)
      if pageFiles.isEmpty {
        fail("page-inventory", "no root Swift documentation pages found")
      } else {
        pass("page-inventory")
      }
    } catch {
      fail("page-inventory", error.localizedDescription)
    }

    let compilerGatesAllowed = conversionPassed && sourcePassed && !pageFiles.isEmpty
    if compilerGatesAllowed {
      do {
        let swiftc = try executable(named: "swiftc")
        let result = try runProcess(
          executable: swiftc,
          arguments: ["-parse"] + pageFiles,
          workingDirectory: repository
        )
        if result.exitCode == 0 {
          pass("swift-parse")
        } else {
          fail("swift-parse", "swiftc -parse exited \(result.exitCode)", processOutput: result.output)
        }
      } catch {
        fail("swift-parse", error.localizedDescription)
      }
    }

    var buildProducts: BuildProducts?
    if compilerGatesAllowed {
      do {
        let swift = try executable(named: "swift")
        let dokitPackage = (repository as NSString).appendingPathComponent("swift-packages/dokit")
        let dokitScratch: String
        if scratchOverride == nil {
          dokitScratch = (verificationDirectory as NSString).appendingPathComponent(".build/dockit-scratch")
        } else {
          dokitScratch = (scratchDirectory as NSString).appendingPathComponent("dokit-scratch")
        }
        let result = try runProcess(
          executable: swift,
          arguments: [
            "build",
            "-Xswiftc", "-disable-batch-mode",
            "--jobs", "2",
            "--package-path", dokitPackage,
            "--scratch-path", dokitScratch,
            "--product", "dockit",
          ],
          workingDirectory: repository
        )
        if result.exitCode == 0 {
          pass("dokit-build")
          buildProducts = discoverBuildProducts(scratchDirectory: dokitScratch)
          if buildProducts == nil {
            fail(
              "dokit-products",
              "dockit or Modules/DocKit.swiftmodule missing under \(dokitScratch)"
            )
          } else {
            pass("dokit-products")
          }
        } else {
          fail("dokit-build", "swift build --product dockit exited \(result.exitCode)", processOutput: result.output)
        }
      } catch {
        fail("dokit-build", error.localizedDescription)
      }
    }

    if let buildProducts, !pageFiles.isEmpty {
      do {
        let swiftc = try executable(named: "swiftc")
        let typecheckPages = (scratchDirectory as NSString).appendingPathComponent("typecheck-pages")
        let copies = try writeTypecheckCopies(pageFiles: pageFiles, destinationDirectory: typecheckPages)
        let moduleCache = (scratchDirectory as NSString).appendingPathComponent("typecheck-module-cache")
        try FileManager.default.createDirectory(atPath: moduleCache, withIntermediateDirectories: true)
        let result = try runProcess(
          executable: swiftc,
          arguments: [
            "-typecheck",
            "-I", buildProducts.modulesPath,
            "-module-cache-path", moduleCache,
          ] + copies,
          workingDirectory: repository
        )
        if result.exitCode == 0 {
          pass("swift-typecheck")
        } else {
          fail("swift-typecheck", "swiftc -typecheck exited \(result.exitCode)", processOutput: result.output)
        }
      } catch {
        fail("swift-typecheck", error.localizedDescription)
      }

      do {
        let outputDirectory = (scratchDirectory as NSString).appendingPathComponent("documentation-output")
        if FileManager.default.fileExists(atPath: outputDirectory) {
          try FileManager.default.removeItem(atPath: outputDirectory)
        }
        try FileManager.default.createDirectory(atPath: outputDirectory, withIntermediateDirectories: true)
        let result = try runProcess(
          executable: buildProducts.dockitPath,
          arguments: dockitArguments(pageFiles: pageFiles, outputDirectory: outputDirectory),
          workingDirectory: repository
        )
        if result.exitCode == 0 {
          pass("strict-dockit-extraction")

          let bundlePath = (outputDirectory as NSString).appendingPathComponent("documentation-bundle.json")
          var extractedVerifier = SystemsSpecAuditVerifier()
          let extractedExit = extractedVerifier.run(arguments: [
            "verify-systems-spec-audit",
            "--repo",
            repository,
            "--extracted-bundle",
            bundlePath,
          ])
          if extractedExit == 0 {
            pass("extracted-wire-fidelity")
          } else {
            let detail = extractedVerifier.failureSummaries.joined(separator: "\n")
            fail(
              "extracted-wire-fidelity",
              "verify-systems-spec-audit --extracted-bundle exited \(extractedExit)"
                + (detail.isEmpty ? "" : "\n\(detail)")
            )
          }
        } else {
          fail(
            "strict-dockit-extraction",
            "dockit build --strict exited \(result.exitCode)",
            processOutput: result.output
          )
        }
      } catch {
        fail("strict-dockit-extraction", error.localizedDescription)
      }
    }

    let measurement: SystemsSpecAuditValidationMeasurement?
    if benchmark {
      let markdownBytes = (try? Data(contentsOf: URL(fileURLWithPath: markdownPath)).count) ?? 0
      measurement = SystemsSpecAuditValidationMeasurement(
        elapsedMilliseconds: Int((Date().timeIntervalSince(started) * 1_000).rounded()),
        pageCount: pageFiles.count,
        markdownByteCount: markdownBytes
      )
    } else {
      measurement = nil
    }

    return SystemsSpecAuditValidationReport(
      attemptedSteps: attemptedSteps,
      failures: failures,
      measurement: measurement
    )
  }

  /// Return every root Swift documentation page in deterministic order.
  ///
  /// The verifier package is executable host tooling rather than page input,
  /// so recursion is deliberately absent: only files directly in the shard
  /// root become explicit `--pages` inputs.
  func rootPageFiles(shardDirectory: String) throws -> [String] {
    try FileManager.default.contentsOfDirectory(atPath: shardDirectory)
      .filter { $0.hasSuffix(".swift") }
      .sorted()
      .map { (shardDirectory as NSString).appendingPathComponent($0) }
  }

  /// Remove the one-line structural `@DocPage` attribute from a page source.
  ///
  /// Exactly one such line must exist. Removing more or less would mean the
  /// typecheck copy no longer represents the structural documentation input.
  func strippingStructuralPageAttribute(_ source: String, fileName: String) throws -> String {
    var removed = 0
    let lines = source.components(separatedBy: "\n").map { line -> String? in
      if line.hasPrefix("@DocPage(") {
        removed += 1
        return nil
      }
      return line
    }
    guard removed == 1 else {
      throw DriverError.malformedPage(
        fileName,
        "expected exactly one structural @DocPage line, found \(removed)"
      )
    }
    return lines.compactMap { $0 }.joined(separator: "\n")
  }

  /// Write attribute-stripped page copies for the typecheck gate.
  func writeTypecheckCopies(pageFiles: [String], destinationDirectory: String) throws -> [String] {
    if FileManager.default.fileExists(atPath: destinationDirectory) {
      try FileManager.default.removeItem(atPath: destinationDirectory)
    }
    try FileManager.default.createDirectory(atPath: destinationDirectory, withIntermediateDirectories: true)
    var copies: [String] = []
    for pageFile in pageFiles {
      let source = try String(contentsOfFile: pageFile, encoding: .utf8)
      let fileName = (pageFile as NSString).lastPathComponent
      let stripped = try strippingStructuralPageAttribute(source, fileName: fileName)
      let destination = (destinationDirectory as NSString).appendingPathComponent(fileName)
      try Data(stripped.utf8).write(to: URL(fileURLWithPath: destination), options: .atomic)
      copies.append(destination)
    }
    return copies
  }

  /// Construct the strict extraction invocation with every root page as an
  /// explicit repeated input.
  func dockitArguments(pageFiles: [String], outputDirectory: String) -> [String] {
    var arguments = ["build"]
    for pageFile in pageFiles {
      arguments.append(contentsOf: ["--pages", pageFile])
    }
    arguments.append(contentsOf: ["--output", outputDirectory, "--strict"])
    return arguments
  }

  /// Discover the platform build-products layout created inside this driver's
  /// dedicated scratch directory without encoding a processor or OS triple.
  func discoverBuildProducts(scratchDirectory: String) -> BuildProducts? {
    let currentDebugPath = (scratchDirectory as NSString).appendingPathComponent("debug")
    if let products = buildProducts(debugPath: currentDebugPath) {
      return products
    }
    guard let triples = try? FileManager.default.contentsOfDirectory(atPath: scratchDirectory) else {
      return nil
    }
    for triple in triples.sorted() {
      let debugPath = ((scratchDirectory as NSString).appendingPathComponent(triple) as NSString)
        .appendingPathComponent("debug")
      if let products = buildProducts(debugPath: debugPath) {
        return products
      }
    }
    return nil
  }

  /// Return complete compiler products for one SwiftPM debug directory.
  func buildProducts(debugPath: String) -> BuildProducts? {
    let dockitPath = (debugPath as NSString).appendingPathComponent("dockit")
    let modulesPath = (debugPath as NSString).appendingPathComponent("Modules")
    let docKitModule = (modulesPath as NSString).appendingPathComponent("DocKit.swiftmodule")
    guard FileManager.default.isExecutableFile(atPath: dockitPath),
          FileManager.default.fileExists(atPath: docKitModule) else {
      return nil
    }
    return BuildProducts(dockitPath: dockitPath, modulesPath: modulesPath)
  }

  /// Resolve a host tool through `PATH` and fail when the caller's toolchain
  /// equipment does not provide it.
  func executable(named name: String) throws -> String {
    let path = ProcessInfo.processInfo.environment["PATH"] ?? ""
    for directory in path.split(separator: ":") {
      let expandedDirectory = (String(directory) as NSString).expandingTildeInPath
      let absoluteDirectory = URL(fileURLWithPath: expandedDirectory).standardizedFileURL.path
      let candidate = (absoluteDirectory as NSString).appendingPathComponent(name)
      if FileManager.default.isExecutableFile(atPath: candidate) {
        return candidate
      }
    }
    throw DriverError.missingTool(name)
  }

  /// Run a host process, combining standard output and standard error in
  /// invocation order for diagnostics.
  func runProcess(
    executable: String,
    arguments: [String],
    workingDirectory: String
  ) throws -> ProcessResult {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.currentDirectoryURL = URL(fileURLWithPath: workingDirectory)
    process.standardInput = FileHandle.nullDevice
    let pipe = Pipe()
    process.standardOutput = pipe.fileHandleForWriting
    process.standardError = pipe.fileHandleForWriting
    try process.run()
    pipe.fileHandleForWriting.closeFile()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    pipe.fileHandleForReading.closeFile()
    return ProcessResult(
      exitCode: process.terminationStatus,
      output: String(data: data, encoding: .utf8) ?? ""
    )
  }
}

extension SystemsSpecAuditValidationDriver.DriverError: LocalizedError {
  var errorDescription: String? {
    switch self {
    case let .missingTool(name):
      return "required host tool \(name) is not executable on PATH"
    case let .malformedPage(fileName, message):
      return "\(fileName): \(message)"
    }
  }
}
