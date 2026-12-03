import Foundation
import ProbeAnalysis
import ProbeFrontend
import ProbeLink
import TarwinProbe

// One probe source to the text the kernel maps (§27.1, §27.2): compile it
// with the kit under the probe profile and code model, verify the module the
// compiler printed, compile the same module to an object and link it. The
// text is only produced for a module that verified.

public struct ProbeBuild: Sendable {
  /// The linked text, mapped directly above the helper vector page.
  public let text: [UInt8]
  /// Where in `text` the kernel enters.
  public let entryOffset: UInt64
  /// The verified bound on one hit.
  public let worstCaseCost: UInt64
  /// The verified bound on the stack one hit uses.
  public let stackBytes: UInt64
}

public enum ProbeBuildFailure: Error {
  /// No `swiftc` to run, or the working folder could not be made.
  case environment(String)
  /// The compiler refused the source; its diagnostics.
  case compiler(String)
  case unreadable(ProbeFrontendError)
  case refused([ProbeFinding])
  case rejected(AnalysisFailure)
  case link(ProbeLinkRefusal)
}

/// The first `swiftc` on `PATH`.
public func probeSwiftCompiler() -> String? {
  guard let path = ProcessInfo.processInfo.environment["PATH"] else { return nil }
  for folder in path.split(separator: ":") {
    let candidate = "\(folder)/swiftc"
    if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
  }
  return nil
}

private func compile(
  _ swiftc: String, _ architecture: ProbeArchitecture, _ output: ProbeCompilerOutput,
  kit: String, source: String, to destination: URL
) -> Result<[UInt8], ProbeBuildFailure> {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: swiftc)
  process.arguments = probeCompilerArguments(
    architecture: architecture, output: output, kit: kit, source: source, to: destination.path)
  let errors = Pipe()
  process.standardOutput = FileHandle.nullDevice
  process.standardError = errors
  guard (try? process.run()) != nil else { return .failure(.environment("cannot run \(swiftc)")) }
  let diagnostics = errors.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  guard process.terminationStatus == 0, let data = try? Data(contentsOf: destination) else {
    return .failure(.compiler(String(decoding: diagnostics, as: UTF8.self)))
  }
  return .success(Array(data))
}

/// Build the probe in the file `source` for `architecture`, to attach at
/// `hook` with `maps` in manifest order. `kit` is the path of `ProbeKit.swift`.
public func buildProbe(
  source: String, kit: String, architecture: ProbeArchitecture, hook: ProbeHook,
  maps: [ProbeMapShape], swiftc: String? = nil
) -> Result<ProbeBuild, ProbeBuildFailure> {
  guard let swiftc = swiftc ?? probeSwiftCompiler() else {
    return .failure(.environment("no swiftc on PATH"))
  }
  let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-probe-build-\(UUID().uuidString)")
  guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true))
    != nil
  else { return .failure(.environment("cannot create \(folder.path)")) }
  defer { try? FileManager.default.removeItem(at: folder) }

  let module: [UInt8]
  switch compile(
    swiftc, architecture, .module, kit: kit, source: source,
    to: folder.appendingPathComponent("probe.ll"))
  {
  case .success(let bytes): module = bytes
  case .failure(let failure): return .failure(failure)
  }
  let cost: UInt64
  let stackBytes: UInt64
  switch verifyProbeModule(module, hook: hook, maps: maps, architecture: architecture) {
  case .verified(let bound, let lowering):
    cost = bound
    stackBytes = lowering.stackBytes
  case .refused(let findings): return .failure(.refused(findings))
  case .rejected(let failure): return .failure(.rejected(failure))
  case .unreadable(let error): return .failure(.unreadable(error))
  }

  let object: [UInt8]
  switch compile(
    swiftc, architecture, .object, kit: kit, source: source,
    to: folder.appendingPathComponent("probe.o"))
  {
  case .success(let bytes): object = bytes
  case .failure(let failure): return .failure(failure)
  }
  switch linkProbeObject(object, architecture: architecture) {
  case .linked(let code, let entryOffset):
    return .success(
      ProbeBuild(text: code, entryOffset: entryOffset, worstCaseCost: cost, stackBytes: stackBytes))
  case .refused(let refusal): return .failure(.link(refusal))
  }
}
