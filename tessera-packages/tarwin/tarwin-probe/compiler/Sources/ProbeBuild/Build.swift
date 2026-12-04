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

/// A complete compile-service output: the canonical evidence artifact, the
/// executable image it is embedded in and the detached hybrid signature.
public struct ProbeSignedBuild: Sendable {
  public let artifact: [UInt8]
  public let image: [UInt8]
  public let signature: [UInt8]
  /// The linked text embedded in `image`, for hosts and target fixtures that
  /// map probe text directly rather than loading the canonical ELF first.
  public let text: [UInt8]
  public let entryOffset: UInt64
  public let worstCaseCost: UInt64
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
  /// The verified term graph could not be written as canonical evidence or
  /// bound to the exact native text. No artifact is emitted for that build.
  case evidence
  /// The canonical evidence pipeline refused to sign or emit the pair. The
  /// precise result is kept for diagnostics; it is never a signed success.
  case signing(ProbeCompileSignResult)
}

private struct VerifiedNativeProbe {
  let build: ProbeBuild
  let terms: [ProbeTerm]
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

/// Compile, verify, compile and link one probe, retaining the verified term
/// graph for canonical evidence. The object is temporary host state only.
private func buildVerifiedProbe(
  source: String, kit: String, architecture: ProbeArchitecture, hook: ProbeHook,
  maps: [ProbeMapShape], swiftc: String?
) -> Result<VerifiedNativeProbe, ProbeBuildFailure> {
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
  let verified: (cost: UInt64, lowering: ProbeLowering)
  switch verifyProbeModule(module, hook: hook, maps: maps, architecture: architecture) {
  case .verified(let bound, let lowering): verified = (bound, lowering)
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
      VerifiedNativeProbe(
        build: ProbeBuild(
          text: code, entryOffset: entryOffset, worstCaseCost: verified.cost,
          stackBytes: verified.lowering.stackBytes),
        terms: verified.lowering.terms))
  case .refused(let refusal): return .failure(.link(refusal))
  }
}

/// Build the probe in the file `source` for `architecture`, to attach at
/// `hook` with `maps` in manifest order. `kit` is the path of `ProbeKit.swift`.
public func buildProbe(
  source: String, kit: String, architecture: ProbeArchitecture, hook: ProbeHook,
  maps: [ProbeMapShape], swiftc: String? = nil
) -> Result<ProbeBuild, ProbeBuildFailure> {
  buildVerifiedProbe(
    source: source, kit: kit, architecture: architecture, hook: hook, maps: maps, swiftc: swiftc
  ).map(\.build)
}

/// Emit the verification evidence exactly as it will be carried in the image,
/// then bind that byte string to every compile input and to the linked text.
private func boundProbeArtifact(
  terms: [ProbeTerm], hook: ProbeHook, hookIdentifier: UInt64, maps: [ProbeMapShape],
  architecture: ProbeArchitecture, train: ProbeTrainVersion, hardening: UInt64,
  code: [UInt8], entryOffset: UInt64
) -> [UInt8]? {
  guard let unboundLength = ProbeVerificationArtifactLayout.bytes(terms: UInt64(terms.count)),
    unboundLength <= UInt64(Int.max)
  else { return nil }
  var unbound = [UInt8](repeating: 0, count: Int(unboundLength))
  guard writeProbeVerificationArtifact(terms, write: { index, byte in
    guard index < UInt64(unbound.count) else { return false }
    unbound[Int(index)] = byte
    return true
  }),
    let binding = probeCompileBindingDigest(
      artifactLength: unboundLength, artifactByte: { unbound[Int($0)] },
      hook: hook, hookIdentifier: hookIdentifier, maps: maps, architecture: architecture,
      train: train, hardening: hardening,
      codeBytes: UInt64(code.count), codeByte: { code[Int($0)] }, entryOffset: entryOffset)
  else { return nil }
  let artifactLength = unboundLength + ProbeVerificationArtifactLayout.bindingBytes
  guard artifactLength <= UInt64(Int.max) else { return nil }
  var artifact = [UInt8](repeating: 0, count: Int(artifactLength))
  guard writeBoundProbeVerificationArtifact(terms, binding: binding, write: { index, byte in
    guard index < UInt64(artifact.count) else { return false }
    artifact[Int(index)] = byte
    return true
  }) else { return nil }
  return artifact
}

/// Compile one source module through the full §27.4 compile-service pipeline:
/// verify it, bind the canonical evidence artifact to the exact linked native
/// text and compile facts, embed both in one canonical image and invoke the
/// device key's two private-key operations over the signing input. Neither
/// private key leaves its holder: the compile service supplies operations, not
/// key bytes.
public func buildAndSignProbe(
  source: String, kit: String, architecture: ProbeArchitecture, hook: ProbeHook,
  hookIdentifier: UInt64, maps: [ProbeMapShape] = [], train: ProbeTrainVersion,
  hardening: UInt64,
  ed25519Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  mldsa65Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  swiftc: String? = nil
) -> Result<ProbeSignedBuild, ProbeBuildFailure> {
  switch buildVerifiedProbe(
    source: source, kit: kit, architecture: architecture, hook: hook, maps: maps, swiftc: swiftc)
  {
  case .failure(let failure): return .failure(failure)
  case .success(let verified):
    let build = verified.build
    guard let artifact = boundProbeArtifact(
      terms: verified.terms, hook: hook, hookIdentifier: hookIdentifier, maps: maps,
      architecture: architecture, train: train, hardening: hardening,
      code: build.text, entryOffset: build.entryOffset)
    else { return .failure(.evidence) }

    var image: [UInt8] = []
    var signature: [UInt8] = []
    let result = compileAndSignVerifiedProbeArtifact(
      artifactLength: UInt64(artifact.count), artifactByte: { artifact[Int($0)] },
      hook: hook, hookIdentifier: hookIdentifier, maps: maps, architecture: architecture,
      train: train, hardening: hardening,
      codeBytes: UInt64(build.text.count), codeByte: { build.text[Int($0)] },
      entryOffset: build.entryOffset, elfFlags: 0,
      ed25519Sign: ed25519Sign, mldsa65Sign: mldsa65Sign,
      writeImage: { index, byte in
        guard index == UInt64(image.count) else { return false }
        image.append(byte)
        return true
      },
      writeSignature: { index, byte in
        guard index == UInt64(signature.count) else { return false }
        signature.append(byte)
        return true
      })
    switch result {
    case .signed(let cost, let imageBytes, let signatureBytes):
      guard cost == build.worstCaseCost, imageBytes == UInt64(image.count),
        signatureBytes == UInt64(signature.count)
      else { return .failure(.evidence) }
      return .success(
        ProbeSignedBuild(
          artifact: artifact, image: image, signature: signature, text: build.text,
          entryOffset: build.entryOffset, worstCaseCost: cost, stackBytes: build.stackBytes))
    case .analysisFailed, .artifactInvalid, .bindingMismatch, .manifestInvalid, .imageInvalid,
      .signingFailed, .writeFailed:
      return .failure(.signing(result))
    }
  }
}
