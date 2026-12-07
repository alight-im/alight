import TarwinProbe

public enum ProbeCompileSignResult: Sendable {
  case signed(cost: UInt64, imageBytes: UInt64, signatureBytes: UInt64)
  case analysisFailed(AnalysisFailure)
  case artifactInvalid
  case bindingMismatch
  case manifestInvalid
  case imageInvalid
  case signingFailed
  case writeFailed
}

/// One synchronous device-key operation used by the compile pipeline. The
/// operation never escapes compilation: custody backends with borrowed keyring
/// or secure-element state can therefore sign without pretending that the
/// compiler retains their private operation.
private typealias ProbeImageSigner = (
  UInt64, (UInt64) -> UInt8, (UInt64, UInt8) -> Bool
) -> ProbeDeviceImageSigning

/// The compile service's complete verified-native-image pipeline through the
/// device-key boundary: analyze the structured probe, encode its manifest,
/// emit the canonical ELF in memory, sign exactly those bytes, and only then
/// expose image and detached signature through the caller's output writers.
/// Output storage can still fail partway through the final copy; any result
/// other than `signed` means the caller must destroy both partial outputs and
/// present no artifact to the kernel.
private func compileAndSignVerifiedProbeImage(
  terms: [ProbeTerm], hook: ProbeHook, hookIdentifier: UInt64,
  maps: [ProbeMapShape], architecture: ProbeArchitecture, train: ProbeTrainVersion,
  hardening: UInt64,
  codeBytes: UInt64, codeByte: (UInt64) -> UInt8, entryOffset: UInt64,
  elfFlags: UInt64, signImage: ProbeImageSigner,
  writeImage: (UInt64, UInt8) -> Bool,
  writeSignature: (UInt64, UInt8) -> Bool
) -> ProbeCompileSignResult {
  guard elfFlags == 0, maps.count <= 64 else { return .manifestInvalid }
  let manifestBytes = ProbeManifestLayout.headerBytes
    + UInt64(maps.count) * ProbeManifestLayout.mapBytes
  guard let plan = planProbeELFImage(
    codeBytes: codeBytes, entryOffset: entryOffset, manifestBytes: manifestBytes),
    plan.imageBytes <= UInt64(Int.max)
  else { return .imageInvalid }

  var image = [UInt8](repeating: 0, count: Int(plan.imageBytes))
  let emission = emitVerifiedProbeELFImage(
    terms: terms, hook: hook, hookIdentifier: hookIdentifier,
    maps: maps, architecture: architecture, train: train, hardening: hardening,
    codeBytes: codeBytes, codeByte: codeByte, entryOffset: entryOffset,
    elfFlags: elfFlags,
    write: { index, byte in
      guard index < UInt64(image.count) else { return false }
      image[Int(index)] = byte
      return true
    })
  let cost: UInt64
  let imageBytes: UInt64
  switch emission {
  case .analysisFailed(let failure): return .analysisFailed(failure)
  case .manifestInvalid: return .manifestInvalid
  case .imageInvalid, .writeFailed: return .imageInvalid
  case .emitted(let emittedCost, let emittedBytes):
    cost = emittedCost
    imageBytes = emittedBytes
  }
  guard imageBytes == plan.imageBytes else { return .imageInvalid }

  var signature = [UInt8](repeating: 0, count: Int(ProbeDeviceSignatureLayout.bytes))
  let signing = signImage(
    imageBytes, { image[Int($0)] },
    { index, byte in
      guard index < UInt64(signature.count) else { return false }
      signature[Int(index)] = byte
      return true
    })
  guard signing == .signed(bytes: ProbeDeviceSignatureLayout.bytes) else { return .signingFailed }

  var index: UInt64 = 0
  while index < imageBytes {
    if !writeImage(index, image[Int(index)]) { return .writeFailed }
    index += 1
  }
  index = 0
  while index < ProbeDeviceSignatureLayout.bytes {
    if !writeSignature(index, signature[Int(index)]) { return .writeFailed }
    index += 1
  }
  return .signed(
    cost: cost, imageBytes: imageBytes, signatureBytes: ProbeDeviceSignatureLayout.bytes)
}

/// Structured-image compile/sign entry kept as the package's internal testing
/// boundary. It is the split-primitive adapter over the same synchronous core;
/// production artifact entry points copy and bind their evidence before using
/// either this shape or the hybrid operation.
func compileAndSignVerifiedProbeImage(
  terms: [ProbeTerm], hook: ProbeHook, hookIdentifier: UInt64,
  maps: [ProbeMapShape], architecture: ProbeArchitecture, train: ProbeTrainVersion,
  hardening: UInt64,
  codeBytes: UInt64, codeByte: (UInt64) -> UInt8, entryOffset: UInt64,
  elfFlags: UInt64,
  ed25519Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  mldsa65Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  writeImage: (UInt64, UInt8) -> Bool,
  writeSignature: (UInt64, UInt8) -> Bool
) -> ProbeCompileSignResult {
  compileAndSignVerifiedProbeImage(
    terms: terms, hook: hook, hookIdentifier: hookIdentifier,
    maps: maps, architecture: architecture, train: train, hardening: hardening,
    codeBytes: codeBytes, codeByte: codeByte, entryOffset: entryOffset,
    elfFlags: elfFlags,
    signImage: { imageLength, imageByte, write in
      signProbeDeviceImage(
        imageLength: imageLength, imageByte: imageByte,
        ed25519Sign: ed25519Sign, mldsa65Sign: mldsa65Sign, write: write)
    },
    writeImage: writeImage, writeSignature: writeSignature)
}

/// Decode a bound canonical compiler verification artifact and run one
/// compile/sign pipeline. The artifact is evidence input, not authority: its
/// compile-input binding is recomputed over the canonical term prefix and
/// exact native-code/compile facts, every term is analyzed again before
/// manifest emission, and signing happens only after the emitted ELF exists.
private func compileAndSignVerifiedProbeArtifact(
  artifactLength: UInt64, artifactByte: (UInt64) -> UInt8,
  hook: ProbeHook, hookIdentifier: UInt64,
  maps: [ProbeMapShape], architecture: ProbeArchitecture, train: ProbeTrainVersion,
  hardening: UInt64, stackBytes: UInt64,
  codeBytes: UInt64, codeByte: (UInt64) -> UInt8, entryOffset: UInt64,
  elfFlags: UInt64, signImage: ProbeImageSigner,
  writeImage: (UInt64, UInt8) -> Bool,
  writeSignature: (UInt64, UInt8) -> Bool
) -> ProbeCompileSignResult {
  // Copy both variable-length inputs exactly once. The digest, ELF emission
  // and signing input must describe the same bytes even if the caller's
  // accessors are unstable or side-effecting; evidence consistency cannot be
  // established by reading mutable input twice. The artifact itself is bounded
  // by the TPVF term limit, and the ELF plan is validated before the native
  // code copy so malformed scalar sizes do not become allocation sizes.
  guard artifactLength <= UInt64(Int.max),
    let unboundMaximum = ProbeVerificationArtifactLayout.bytes(
      terms: ProbeVerificationArtifactLayout.maxTerms),
    artifactLength <= unboundMaximum + ProbeVerificationArtifactLayout.bindingBytes
  else { return .artifactInvalid }
  var artifactBytes = [UInt8](repeating: 0, count: Int(artifactLength))
  var copyIndex: UInt64 = 0
  while copyIndex < artifactLength {
    artifactBytes[Int(copyIndex)] = artifactByte(copyIndex)
    copyIndex += 1
  }

  guard elfFlags == 0, maps.count <= 64 else { return .manifestInvalid }
  let manifestBytes = ProbeManifestLayout.headerBytes
    + UInt64(maps.count) * ProbeManifestLayout.mapBytes
  guard let inputPlan = planProbeELFImage(
    codeBytes: codeBytes, entryOffset: entryOffset, manifestBytes: manifestBytes),
    inputPlan.imageBytes <= UInt64(Int.max), codeBytes <= UInt64(Int.max)
  else { return .imageInvalid }
  var inputCode = [UInt8](repeating: 0, count: Int(codeBytes))
  copyIndex = 0
  while copyIndex < codeBytes {
    inputCode[Int(copyIndex)] = codeByte(copyIndex)
    copyIndex += 1
  }

  guard let artifact = parseBoundProbeVerificationArtifact(
    length: artifactLength, byte: { artifactBytes[Int($0)] })
  else { return .artifactInvalid }
  guard let expectedBinding = probeCompileBindingDigest(
    artifactLength: artifact.unboundLength, artifactByte: { artifactBytes[Int($0)] },
    hook: hook, hookIdentifier: hookIdentifier,
    maps: maps, architecture: architecture, train: train, hardening: hardening,
    stackBytes: stackBytes,
    codeBytes: codeBytes, codeByte: { inputCode[Int($0)] }, entryOffset: entryOffset)
  else { return .artifactInvalid }
  guard expectedBinding == artifact.binding else { return .bindingMismatch }
  return compileAndSignVerifiedProbeImage(
    terms: artifact.terms, hook: hook, hookIdentifier: hookIdentifier,
    maps: maps, architecture: architecture, train: train, hardening: hardening,
    codeBytes: codeBytes, codeByte: { inputCode[Int($0)] }, entryOffset: entryOffset,
    elfFlags: elfFlags, signImage: signImage,
    writeImage: writeImage, writeSignature: writeSignature)
}

/// Decode a bound canonical compiler verification artifact and run the
/// complete compile/sign pipeline through split primitive signing callbacks.
/// An unbound artifact or a binding mismatch reaches neither emission nor a
/// private-key operation.
public func compileAndSignVerifiedProbeArtifact(
  artifactLength: UInt64, artifactByte: (UInt64) -> UInt8,
  hook: ProbeHook, hookIdentifier: UInt64,
  maps: [ProbeMapShape], architecture: ProbeArchitecture, train: ProbeTrainVersion,
  hardening: UInt64, stackBytes: UInt64,
  codeBytes: UInt64, codeByte: (UInt64) -> UInt8, entryOffset: UInt64,
  elfFlags: UInt64,
  ed25519Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  mldsa65Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  writeImage: (UInt64, UInt8) -> Bool,
  writeSignature: (UInt64, UInt8) -> Bool
) -> ProbeCompileSignResult {
  compileAndSignVerifiedProbeArtifact(
    artifactLength: artifactLength, artifactByte: artifactByte,
    hook: hook, hookIdentifier: hookIdentifier,
    maps: maps, architecture: architecture, train: train, hardening: hardening,
    stackBytes: stackBytes,
    codeBytes: codeBytes, codeByte: codeByte, entryOffset: entryOffset,
    elfFlags: elfFlags,
    signImage: { imageLength, imageByte, write in
      signProbeDeviceImage(
        imageLength: imageLength, imageByte: imageByte,
        ed25519Sign: ed25519Sign, mldsa65Sign: mldsa65Sign, write: write)
    },
    writeImage: writeImage, writeSignature: writeSignature)
}

/// Decode a bound canonical compiler verification artifact and run the
/// complete compile/sign pipeline through one atomic hybrid device-key
/// operation. This is the preferred boundary for keyring, secure-element and
/// TPM custody because the two halves cannot be mixed across messages or key
/// generations inside the compile service. `hybridSign` receives the canonical
/// signing input and an output buffer of exactly `ProbeDeviceSignatureLayout.bytes`.
public func compileAndSignVerifiedProbeArtifactHybrid(
  artifactLength: UInt64, artifactByte: (UInt64) -> UInt8,
  hook: ProbeHook, hookIdentifier: UInt64,
  maps: [ProbeMapShape], architecture: ProbeArchitecture, train: ProbeTrainVersion,
  hardening: UInt64, stackBytes: UInt64,
  codeBytes: UInt64, codeByte: (UInt64) -> UInt8, entryOffset: UInt64,
  elfFlags: UInt64,
  hybridSign: (UnsafeRawBufferPointer, UnsafeMutableRawBufferPointer) -> Bool,
  writeImage: (UInt64, UInt8) -> Bool,
  writeSignature: (UInt64, UInt8) -> Bool
) -> ProbeCompileSignResult {
  compileAndSignVerifiedProbeArtifact(
    artifactLength: artifactLength, artifactByte: artifactByte,
    hook: hook, hookIdentifier: hookIdentifier,
    maps: maps, architecture: architecture, train: train, hardening: hardening,
    stackBytes: stackBytes,
    codeBytes: codeBytes, codeByte: codeByte, entryOffset: entryOffset,
    elfFlags: elfFlags,
    signImage: { imageLength, imageByte, write in
      signProbeDeviceImageHybrid(
        imageLength: imageLength, imageByte: imageByte,
        hybridSign: hybridSign, write: write)
    },
    writeImage: writeImage, writeSignature: writeSignature)
}
