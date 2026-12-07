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
/// canonical executable image whose text it describes and the detached hybrid
/// signature. The artifact is compile-service evidence returned beside the
/// image; PR-016 deliberately keeps it out of the signed ELF's exact section
/// set.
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

  /// One complete compile-service result, whether freshly produced or
  /// reconstructed for independent audit from the artifact, image and detached
  /// signature bytes the service published. The initializer deliberately does
  /// not validate the tuple: `verifyProbeSignedBuild` is the behavioral proof
  /// that the evidence, executable container, convenience text and hybrid
  /// signature describe one probe.
  public init(
    artifact: [UInt8], image: [UInt8], signature: [UInt8], text: [UInt8],
    entryOffset: UInt64, worstCaseCost: UInt64, stackBytes: UInt64
  ) {
    self.artifact = artifact
    self.image = image
    self.signature = signature
    self.text = text
    self.entryOffset = entryOffset
    self.worstCaseCost = worstCaseCost
    self.stackBytes = stackBytes
  }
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
  /// The source or kit input changed after its one compile-time snapshot, or
  /// the exact verified module changed before/during backend lowering. No
  /// image or signature is published for input whose reads cannot be shown to
  /// describe one module.
  case compileInputChanged
  /// The verified term graph could not be written as canonical evidence or
  /// bound to the exact native text. No artifact is emitted for that build.
  case evidence
  /// The canonical evidence pipeline refused to sign or emit the pair. The
  /// precise result is kept for diagnostics; it is never a signed success.
  case signing(ProbeCompileSignResult)
  /// The private-key operations returned bytes but the complete detached
  /// signature did not verify against the device key's public halves. No such
  /// artifact is a signed success, even when both signing calls appeared to
  /// complete.
  case signatureInvalid
}

private struct VerifiedNativeProbe {
  let build: ProbeBuild
  let terms: [ProbeTerm]
}

/// The first executable named `name` on `PATH`.
private func probeExecutableOnPath(_ name: String) -> String? {
  guard let path = ProcessInfo.processInfo.environment["PATH"] else { return nil }
  for folder in path.split(separator: ":") {
    let candidate = "\(folder)/\(name)"
    if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
  }
  return nil
}

/// The first `swiftc` on `PATH`.
public func probeSwiftCompiler() -> String? {
  probeExecutableOnPath("swiftc")
}

/// The LLVM C compiler used as the backend for the exact verified IR module.
/// When `swiftc` is a toolchain executable rather than a compile-queue shim,
/// prefer the executable `clang` beside it after resolving symbolic links:
/// exact-module lowering must understand the IR emitted by that Swift
/// compiler, so an unrelated earlier `clang` on `PATH` is weaker evidence.
/// If no sibling exists (including when a machine-wide queue shim is the
/// compiler entry point), fall back to the first `clang` on `PATH`, which is
/// still part of the trusted host-compiler boundary and is validated by the
/// backend option and linker evidence tests.
public func probeLLVMBackendCompiler(matchingSwiftc swiftc: String? = nil) -> String? {
  if let swiftc {
    let resolved = URL(fileURLWithPath: swiftc).resolvingSymlinksInPath()
    let sibling = resolved.deletingLastPathComponent().appendingPathComponent("clang").path
    if FileManager.default.isExecutableFile(atPath: sibling) { return sibling }
  }
  return probeExecutableOnPath("clang")
}

/// One compile input copied exactly once into the build's private working
/// folder. The byte array is the snapshot evidence used to detect replacement
/// of the file while the compiler is reading it.
struct ProbeCompileInput {
  let path: String
  let bytes: [UInt8]
}

private func readCompileInput(_ path: String, named name: String, into folder: URL)
  -> ProbeCompileInput?
{
  guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), !data.isEmpty
  else { return nil }
  let destination = folder.appendingPathComponent(name)
  do {
    try data.write(to: destination, options: [.withoutOverwriting])
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o400], ofItemAtPath: destination.path)
  } catch {
    return nil
  }
  guard let reread = try? Data(contentsOf: destination), reread == data else { return nil }
  return ProbeCompileInput(path: destination.path, bytes: Array(data))
}

func probeCompileInputUnchanged(_ input: ProbeCompileInput) -> Bool {
  guard let current = try? Data(contentsOf: URL(fileURLWithPath: input.path)) else { return false }
  return current == Data(input.bytes)
}

/// Copy the probe source and ProbeKit exactly once for one build. Swift's
/// driver consumes paths, so the compile service cannot pass memory directly;
/// the private copies are the closest exact input boundary available to a host
/// compiler. They are read-only in a private folder and their bytes are
/// compared again after the one frontend compilation, closing the ordinary
/// rename or overwrite race instead of silently verifying a module read from
/// replaced inputs. A machine that lets an attacker write inside the compile service's
/// private folder is outside the trusted-compiler boundary.
func installProbeCompileInputs(source: String, kit: String, into folder: URL)
  -> (source: ProbeCompileInput, kit: ProbeCompileInput)?
{
  guard let copiedKit = readCompileInput(kit, named: "ProbeKit.swift", into: folder),
    let copiedSource = readCompileInput(source, named: "Probe.swift", into: folder)
  else { return nil }
  return (copiedSource, copiedKit)
}

private func compileProcess(
  _ executable: String, arguments: [String], to destination: URL
) -> Result<[UInt8], ProbeBuildFailure> {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: executable)
  process.arguments = arguments
  let errors = Pipe()
  process.standardOutput = FileHandle.nullDevice
  process.standardError = errors
  guard (try? process.run()) != nil else {
    return .failure(.environment("cannot run \(executable)"))
  }
  let diagnostics = errors.fileHandleForReading.readDataToEndOfFile()
  process.waitUntilExit()
  guard process.terminationStatus == 0, let data = try? Data(contentsOf: destination) else {
    return .failure(.compiler(String(decoding: diagnostics, as: UTF8.self)))
  }
  return .success(Array(data))
}

private func compileSwift(
  _ swiftc: String, _ architecture: ProbeArchitecture, _ output: ProbeCompilerOutput,
  kit: String, source: String, to destination: URL
) -> Result<[UInt8], ProbeBuildFailure> {
  compileProcess(
    swiftc,
    arguments: probeCompilerArguments(
      architecture: architecture, output: output, kit: kit, source: source,
      to: destination.path),
    to: destination)
}

/// Copy the verified module into the backend's read-only input file. The
/// bytes copied here are exactly the bytes `verifyProbeModule` accepted;
/// comparing them again after backend compilation proves the object was not
/// produced from a replaced module file.
private func installVerifiedModule(_ module: [UInt8], into folder: URL) -> String? {
  let destination = folder.appendingPathComponent("verified-module.ll")
  do {
    try Data(module).write(to: destination, options: [.withoutOverwriting])
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o400], ofItemAtPath: destination.path)
  } catch {
    return nil
  }
  guard let reread = try? Data(contentsOf: destination), reread == Data(module) else {
    return nil
  }
  return destination.path
}

private func compileVerifiedModule(
  _ clang: String, _ architecture: ProbeArchitecture, modulePath: String, to destination: URL
) -> Result<[UInt8], ProbeBuildFailure> {
  compileProcess(
    clang,
    arguments: probeLLVMBackendArguments(
      architecture: architecture, module: modulePath, to: destination.path),
    to: destination)
}

/// Compile, verify, lower the same verified module through LLVM and link one
/// probe, retaining the verified term graph for canonical evidence. The object
/// is temporary host state only.
private func buildVerifiedProbe(
  source: String, kit: String, architecture: ProbeArchitecture, hook: ProbeHook,
  maps: [ProbeMapShape], swiftc: String? = nil, backend: String? = nil
) -> Result<VerifiedNativeProbe, ProbeBuildFailure> {
  guard let swiftc = swiftc ?? probeSwiftCompiler() else {
    return .failure(.environment("no swiftc on PATH"))
  }
  guard let backend = backend ?? probeLLVMBackendCompiler(matchingSwiftc: swiftc) else {
    return .failure(.environment("no clang beside swiftc or on PATH"))
  }
  let folder = FileManager.default.temporaryDirectory
    .appendingPathComponent("tarwin-probe-build-\(UUID().uuidString)")
  guard (try? FileManager.default.createDirectory(
    at: folder, withIntermediateDirectories: true,
    attributes: [.posixPermissions: 0o700])) != nil
  else { return .failure(.environment("cannot create \(folder.path)")) }
  defer { try? FileManager.default.removeItem(at: folder) }
  guard let inputs = installProbeCompileInputs(source: source, kit: kit, into: folder)
  else { return .failure(.environment("cannot snapshot the probe compile inputs")) }

  let module: [UInt8]
  switch compileSwift(
    swiftc, architecture, .module, kit: inputs.kit.path, source: inputs.source.path,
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

  guard probeCompileInputUnchanged(inputs.source), probeCompileInputUnchanged(inputs.kit)
  else { return .failure(.compileInputChanged) }

  // Verify one module and compile that same byte string. A second source
  // compilation would leave the link between verified control flow and signed
  // native text dependent on compiler reproducibility, which no evidence binds.
  guard let backendModulePath = installVerifiedModule(module, into: folder)
  else { return .failure(.environment("cannot install the verified module")) }
  let object: [UInt8]
  switch compileVerifiedModule(
    backend, architecture, modulePath: backendModulePath,
    to: folder.appendingPathComponent("probe.o"))
  {
  case .success(let bytes): object = bytes
  case .failure(let failure): return .failure(failure)
  }
  guard let rereadModule = try? Data(contentsOf: URL(fileURLWithPath: backendModulePath)),
    Array(rereadModule) == module
  else { return .failure(.compileInputChanged) }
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
  maps: [ProbeMapShape], swiftc: String? = nil, backend: String? = nil
) -> Result<ProbeBuild, ProbeBuildFailure> {
  buildVerifiedProbe(
    source: source, kit: kit, architecture: architecture, hook: hook, maps: maps,
    swiftc: swiftc, backend: backend
  ).map(\.build)
}

/// Emit the verification evidence exactly as it will be carried in the image,
/// then bind that byte string to every compile input and to the linked text.
private func boundProbeArtifact(
  terms: [ProbeTerm], hook: ProbeHook, hookIdentifier: UInt64, maps: [ProbeMapShape],
  architecture: ProbeArchitecture, train: ProbeTrainVersion, hardening: UInt64,
  code: [UInt8], entryOffset: UInt64, stackBytes: UInt64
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
      train: train, hardening: hardening, stackBytes: stackBytes,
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
///
/// This deliberately is not public compile-service API. Its result has not
/// yet been authenticated against the device key's public halves, so exposing
/// it as a normal operation would let a caller publish a tuple merely because
/// two opaque callbacks returned byte strings. The primitive remains inside
/// the module solely as the shared lower half of the public self-authenticating
/// split-callback adapter below and as test surface for canonical assembly and
/// failure propagation.
func buildAndSignProbeUnchecked(
  source: String, kit: String, architecture: ProbeArchitecture, hook: ProbeHook,
  hookIdentifier: UInt64, maps: [ProbeMapShape] = [], train: ProbeTrainVersion,
  hardening: UInt64,
  ed25519Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  mldsa65Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  swiftc: String? = nil, backend: String? = nil
) -> Result<ProbeSignedBuild, ProbeBuildFailure> {
  switch buildVerifiedProbe(
    source: source, kit: kit, architecture: architecture, hook: hook, maps: maps,
    swiftc: swiftc, backend: backend)
  {
  case .failure(let failure): return .failure(failure)
  case .success(let verified):
    let build = verified.build
    guard let artifact = boundProbeArtifact(
      terms: verified.terms, hook: hook, hookIdentifier: hookIdentifier, maps: maps,
      architecture: architecture, train: train, hardening: hardening,
      code: build.text, entryOffset: build.entryOffset, stackBytes: build.stackBytes)
    else { return .failure(.evidence) }

    var image: [UInt8] = []
    var signature: [UInt8] = []
    let result = compileAndSignVerifiedProbeArtifact(
      artifactLength: UInt64(artifact.count), artifactByte: { artifact[Int($0)] },
      hook: hook, hookIdentifier: hookIdentifier, maps: maps, architecture: architecture,
      train: train, hardening: hardening, stackBytes: build.stackBytes,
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

/// Compile and sign one probe through one atomic hybrid device-key operation,
/// then authenticate the complete result before publication. This is the
/// preferred custody boundary for a kernel keyring, secure element or TPM
/// composition that can sign both halves of the device key in one operation:
/// `hybridSign` receives exactly the canonical signing input and an output
/// buffer of exactly the detached hybrid signature size, so the compile service
/// cannot mix primitive halves across messages or key generations. Public-key
/// halves are validated before compilation and `verifyProbeSignedBuild` must
/// accept the complete tuple before success is returned.
public func buildAndSignProbeWithHybridDeviceSigner(
  source: String, kit: String, architecture: ProbeArchitecture, hook: ProbeHook,
  hookIdentifier: UInt64, maps: [ProbeMapShape] = [], train: ProbeTrainVersion,
  hardening: UInt64,
  hybridSign: (UnsafeRawBufferPointer, UnsafeMutableRawBufferPointer) -> Bool,
  ed25519PublicKey: UnsafeRawBufferPointer,
  mldsa65PublicKey: UnsafeRawBufferPointer,
  verificationWork: UnsafeMutableBufferPointer<Int32>,
  swiftc: String? = nil, backend: String? = nil
) -> Result<ProbeSignedBuild, ProbeBuildFailure> {
  guard ed25519PublicKey.count == 32, mldsa65PublicKey.count == 1952,
    verificationWork.count >= 2048
  else { return .failure(.signing(.signingFailed)) }
  switch buildVerifiedProbe(
    source: source, kit: kit, architecture: architecture, hook: hook, maps: maps,
    swiftc: swiftc, backend: backend)
  {
  case .failure(let failure): return .failure(failure)
  case .success(let verified):
    let build = verified.build
    guard let artifact = boundProbeArtifact(
      terms: verified.terms, hook: hook, hookIdentifier: hookIdentifier, maps: maps,
      architecture: architecture, train: train, hardening: hardening,
      code: build.text, entryOffset: build.entryOffset, stackBytes: build.stackBytes)
    else { return .failure(.evidence) }

    var image: [UInt8] = []
    var signature: [UInt8] = []
    let result = compileAndSignVerifiedProbeArtifactHybrid(
      artifactLength: UInt64(artifact.count), artifactByte: { artifact[Int($0)] },
      hook: hook, hookIdentifier: hookIdentifier, maps: maps, architecture: architecture,
      train: train, hardening: hardening, stackBytes: build.stackBytes,
      codeBytes: UInt64(build.text.count), codeByte: { build.text[Int($0)] },
      entryOffset: build.entryOffset, elfFlags: 0,
      hybridSign: hybridSign,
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
      let signed = ProbeSignedBuild(
        artifact: artifact, image: image, signature: signature, text: build.text,
        entryOffset: build.entryOffset, worstCaseCost: cost, stackBytes: build.stackBytes)
      guard verifyProbeSignedBuild(
        signed, ed25519PublicKey: ed25519PublicKey,
        mldsa65PublicKey: mldsa65PublicKey, work: verificationWork)
      else { return .failure(.signatureInvalid) }
      return .success(signed)
    case .analysisFailed, .artifactInvalid, .bindingMismatch, .manifestInvalid, .imageInvalid,
      .signingFailed, .writeFailed:
      return .failure(.signing(result))
    }
  }
}

/// Compile and sign one probe through arbitrary device-key custody, then
/// authenticate the complete result before publication. This is the canonical
/// adapter for secure-element, TPM, keyring or host-signing backends whose
/// private operations are callable but whose key bytes never enter the
/// compiler: the backend supplies the two operations and the corresponding
/// public halves, while `verificationWork` is pinned ML-DSA scratch. A wrong
/// key reference, malformed public half, short work area or signature that
/// does not verify is `.signatureInvalid` or `.signing(.signingFailed)`; no
/// partial artifact is a success.
public func buildAndSignProbeWithPublicKeyVerification(
  source: String, kit: String, architecture: ProbeArchitecture, hook: ProbeHook,
  hookIdentifier: UInt64, maps: [ProbeMapShape] = [], train: ProbeTrainVersion,
  hardening: UInt64,
  ed25519Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  mldsa65Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  ed25519PublicKey: UnsafeRawBufferPointer,
  mldsa65PublicKey: UnsafeRawBufferPointer,
  verificationWork: UnsafeMutableBufferPointer<Int32>,
  swiftc: String? = nil, backend: String? = nil
) -> Result<ProbeSignedBuild, ProbeBuildFailure> {
  guard ed25519PublicKey.count == 32, mldsa65PublicKey.count == 1952,
    verificationWork.count >= 2048
  else { return .failure(.signing(.signingFailed)) }
  let built = buildAndSignProbeUnchecked(
    source: source, kit: kit, architecture: architecture, hook: hook,
    hookIdentifier: hookIdentifier, maps: maps, train: train, hardening: hardening,
    ed25519Sign: ed25519Sign, mldsa65Sign: mldsa65Sign, swiftc: swiftc, backend: backend)
  guard case .success(let signed) = built else { return built }
  guard verifyProbeSignedBuild(
    signed, ed25519PublicKey: ed25519PublicKey,
    mldsa65PublicKey: mldsa65PublicKey, work: verificationWork)
  else { return .failure(.signatureInvalid) }
  return .success(signed)
}
