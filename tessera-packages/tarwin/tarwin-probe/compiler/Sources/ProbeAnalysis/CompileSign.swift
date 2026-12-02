import TarwinProbe

public enum ProbeCompileSignResult {
  case signed(cost: UInt64, imageBytes: UInt64, signatureBytes: UInt64)
  case analysisFailed(AnalysisFailure)
  case artifactInvalid
  case manifestInvalid
  case imageInvalid
  case signingFailed
  case writeFailed
}

/// The compile service's complete verified-native-image pipeline through the
/// device-key boundary: analyze the structured probe, encode its manifest,
/// emit the canonical ELF in memory, sign exactly those bytes with both device
/// key halves, and only then expose image and detached signature through the
/// caller's output writers. Output storage can still fail partway through the
/// final copy; any result other than `signed` means the caller must destroy
/// both partial outputs and present no artifact to the kernel.
public func compileAndSignVerifiedProbeImage(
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
  let signing = signProbeDeviceImage(
    imageLength: imageBytes, imageByte: { image[Int($0)] },
    ed25519Sign: ed25519Sign, mldsa65Sign: mldsa65Sign,
    write: { index, byte in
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

/// Decode a canonical compiler verification artifact and run the complete
/// compile/sign pipeline. The artifact is evidence input, not authority: every
/// term is analyzed again before manifest emission, and signing happens only
/// after the emitted ELF exists.
public func compileAndSignVerifiedProbeArtifact(
  artifactLength: UInt64, artifactByte: (UInt64) -> UInt8,
  hook: ProbeHook, hookIdentifier: UInt64,
  maps: [ProbeMapShape], architecture: ProbeArchitecture, train: ProbeTrainVersion,
  hardening: UInt64,
  codeBytes: UInt64, codeByte: (UInt64) -> UInt8, entryOffset: UInt64,
  elfFlags: UInt64,
  ed25519Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  mldsa65Sign: (UnsafeRawBufferPointer) -> [UInt8]?,
  writeImage: (UInt64, UInt8) -> Bool,
  writeSignature: (UInt64, UInt8) -> Bool
) -> ProbeCompileSignResult {
  guard let terms = parseProbeVerificationArtifact(length: artifactLength, byte: artifactByte)
  else { return .artifactInvalid }
  return compileAndSignVerifiedProbeImage(
    terms: terms, hook: hook, hookIdentifier: hookIdentifier,
    maps: maps, architecture: architecture, train: train, hardening: hardening,
    codeBytes: codeBytes, codeByte: codeByte, entryOffset: entryOffset,
    elfFlags: elfFlags,
    ed25519Sign: ed25519Sign, mldsa65Sign: mldsa65Sign,
    writeImage: writeImage, writeSignature: writeSignature)
}
