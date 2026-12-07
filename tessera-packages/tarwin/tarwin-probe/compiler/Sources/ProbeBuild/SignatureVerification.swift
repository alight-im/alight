import ProbeAnalysis
import TarwinProbe
import TarwinSecurity

/// Whether the non-secret halves of one signed build form one evidence chain:
/// the image is canonical, its embedded text is exactly the convenience text,
/// the manifest cost and map list are the verifier result, the TPVF artifact
/// decodes and reanalyzes to that cost under the manifest hook and maps, and
/// its trailing SHA-256 compile binding recomputes exactly over the artifact
/// prefix, manifest facts and native text. False means the tuple is not
/// compile-service evidence even when the image signature itself is valid.
private func probeSignedBuildEvidenceIsExact(_ signed: ProbeSignedBuild) -> Bool {
  guard let image = parseSignedProbeImageManifest(
    length: UInt64(signed.image.count), read: { signed.image[Int($0)] })
  else { return false }
  let layout = image.layout
  let manifest = image.manifest
  guard layout.executableBytes == UInt64(signed.text.count),
    layout.entry >= 0x1000, signed.entryOffset == layout.entry - 0x1000,
    manifest.worstCaseCost == signed.worstCaseCost,
    let artifact = parseBoundProbeVerificationArtifact(
      length: UInt64(signed.artifact.count), byte: { signed.artifact[Int($0)] })
  else { return false }

  var textIndex = 0
  while textIndex < signed.text.count {
    guard signed.image[0x1000 + textIndex] == signed.text[textIndex] else { return false }
    textIndex += 1
  }

  var maps: [ProbeMapShape] = []
  var mapIndex: UInt64 = 0
  while mapIndex < manifest.mapCount {
    guard let shape = manifest.map(
      mapIndex, read: { signed.image[Int(layout.manifestOffset + $0)] })
    else { return false }
    maps.append(shape)
    mapIndex += 1
  }

  guard case .success(let analyzedCost) = worstCase(
    artifact.terms, manifest.hook, maps: maps),
    analyzedCost == manifest.worstCaseCost,
    let binding = probeCompileBindingDigest(
      artifactLength: artifact.unboundLength,
      artifactByte: { signed.artifact[Int($0)] },
      hook: manifest.hook, hookIdentifier: manifest.hookIdentifier,
      maps: maps, architecture: manifest.architecture, train: manifest.train,
      hardening: manifest.hardening, stackBytes: signed.stackBytes,
      codeBytes: UInt64(signed.text.count), codeByte: { signed.text[Int($0)] },
      entryOffset: signed.entryOffset)
  else { return false }
  return binding == artifact.binding
}

/// Verify one completed compile result as a whole. The verifier first proves
/// that the artifact, canonical image, embedded convenience text and signed
/// manifest facts are one compile chain, then reconstructs the canonical
/// signing input through the same encoder used when the private-key operations
/// were invoked and verifies the detached Ed25519 and ML-DSA-65 halves against
/// the two public halves of the device probe-signing key. There is no second
/// signing or evidence representation for a compile service or host tool to
/// accidentally accept.
///
/// Both public-key buffers and both signature halves must have their exact
/// algorithm lengths. `work` is caller-pinned ML-DSA verification scratch of
/// at least 2,048 lanes and is treated as scratch rather than as key or
/// message evidence. False is the only answer for malformed input, inconsistent
/// evidence or either cryptographic half failing; this function never selects
/// a partial hybrid result.
public func verifyProbeSignedBuild(
  _ signed: ProbeSignedBuild,
  ed25519PublicKey: UnsafeRawBufferPointer,
  mldsa65PublicKey: UnsafeRawBufferPointer,
  work: UnsafeMutableBufferPointer<Int32>
) -> Bool {
  guard probeSignedBuildEvidenceIsExact(signed),
    ed25519PublicKey.count == 32, mldsa65PublicKey.count == 1952,
    signed.signature.count == Int(ProbeDeviceSignatureLayout.bytes),
    let inputBytes = probeSigningInputBytes(UInt64(signed.image.count)),
    inputBytes <= UInt64(Int.max)
  else { return false }

  var input = [UInt8](repeating: 0, count: Int(inputBytes))
  guard writeProbeSigningInput(
    imageLength: UInt64(signed.image.count), imageByte: { signed.image[Int($0)] },
    write: { index, byte in
      input[Int(index)] = byte
      return true
    })
  else { return false }

  let edSignature = Array(signed.signature[..<Int(ProbeDeviceSignatureLayout.ed25519Bytes)])
  let mlSignature = Array(signed.signature[Int(ProbeDeviceSignatureLayout.ed25519Bytes)...])
  let emptyContext = UnsafeRawBufferPointer(start: nil, count: 0)
  return input.withUnsafeBytes { message in
    let classicalValid = edSignature.withUnsafeBytes { signature in
      ed25519Verify(publicKey: ed25519PublicKey, signature: signature, message: message)
    }
    guard classicalValid else { return false }
    return mlSignature.withUnsafeBytes { signature in
      verifyMLDSA65(
        key: mldsa65PublicKey, message: message, context: emptyContext,
        signature: signature, work: work)
    }
  }
}
