import TarwinProbe
import Testing

@testable import ProbeAnalysis

private let x64ProbeHardening = ProbeHardeningPolicy.minimumWord(for: .x64)

private let compileSignTrain = ProbeTrainVersion(year: 26, month: 11, week: 1)
private let compileSignCode: [UInt8] = [0x90, 0x90, 0x90, 0xf3, 0x0f, 0x1e, 0xfa, 0xc3]

@Test func compileAndSignPipelineProducesOneVerifiableArtifactPair() {
  let shape = ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)
  let terms: [ProbeTerm] = [
    .mapStore(MapAccess(map: 0, elementBound: 4, elementOffset: 0, width: 8))
  ]
  var image: [UInt8] = []
  var signature: [UInt8] = []
  var signedMessages: [[UInt8]] = []
  let result = compileAndSignVerifiedProbeImage(
    terms: terms, hook: .tracepoint, hookIdentifier: 77,
    maps: [shape], architecture: .x64, train: compileSignTrain, hardening: x64ProbeHardening,
    codeBytes: UInt64(compileSignCode.count), codeByte: { compileSignCode[Int($0)] },
    entryOffset: 3, elfFlags: 0,
    ed25519Sign: { message in
      signedMessages.append(Array(message))
      return [UInt8](repeating: 0x45, count: 64)
    },
    mldsa65Sign: { message in
      signedMessages.append(Array(message))
      return [UInt8](repeating: 0x4d, count: 3309)
    },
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

  guard case .signed(let cost, let imageBytes, let signatureBytes) = result else {
    Issue.record("compile/sign pipeline did not sign")
    return
  }
  #expect(cost == 1)
  #expect(imageBytes == UInt64(image.count))
  #expect(signatureBytes == UInt64(signature.count))
  #expect(signature.count == 3373)
  #expect(signature.prefix(64).allSatisfy { $0 == 0x45 })
  #expect(signature.dropFirst(64).allSatisfy { $0 == 0x4d })
  #expect(signedMessages.count == 2 && signedMessages[0] == signedMessages[1])

  var expectedInput: [UInt8] = []
  #expect(
    writeProbeSigningInput(imageLength: imageBytes, imageByte: { image[Int($0)] }) { index, byte in
      guard index == UInt64(expectedInput.count) else { return false }
      expectedInput.append(byte)
      return true
    })
  #expect(signedMessages[0] == expectedInput)

  guard let layout = parseProbeELFImage(
    length: imageBytes, architecture: .x64, read: { image[Int($0)] }),
    let manifest = parseProbeManifest(
      layout.manifestLength, { image[Int(layout.manifestOffset + $0)] },
      architecture: .x64, hardening: x64ProbeHardening, train: compileSignTrain)
  else {
    Issue.record("signed image does not parse")
    return
  }
  #expect(manifest.hook == .tracepoint && manifest.hookIdentifier == 77)
  #expect(manifest.worstCaseCost == cost && manifest.mapCount == 1)
  #expect(manifest.map(0, read: { image[Int(layout.manifestOffset + $0)] }) == shape)
}

@Test func compileAndSignFailureExposesNoArtifactOrSigningOracle() {
  var imageBytes = 0
  var signatureBytes = 0
  var signCalls = 0
  let rejected = compileAndSignVerifiedProbeImage(
    terms: [.recursiveCall], hook: .tracepoint, hookIdentifier: 77,
    maps: [], architecture: .x64, train: compileSignTrain, hardening: x64ProbeHardening,
    codeBytes: UInt64(compileSignCode.count), codeByte: { compileSignCode[Int($0)] },
    entryOffset: 3, elfFlags: 0,
    ed25519Sign: { _ in
      signCalls += 1
      return nil
    },
    mldsa65Sign: { _ in
      signCalls += 1
      return nil
    },
    writeImage: { _, _ in
      imageBytes += 1
      return true
    },
    writeSignature: { _, _ in
      signatureBytes += 1
      return true
    })
  guard case .analysisFailed(let failure) = rejected else {
    Issue.record("recursive probe reached signing")
    return
  }
  #expect(failure == .forbidden)
  #expect(imageBytes == 0 && signatureBytes == 0 && signCalls == 0)

  let unpaddedCode: [UInt8] = [0x90, 0x90, 0x90, 0xc3]
  let unpadded = compileAndSignVerifiedProbeImage(
    terms: [.definedScalar], hook: .tracepoint, hookIdentifier: 77,
    maps: [], architecture: .x64, train: compileSignTrain, hardening: x64ProbeHardening,
    codeBytes: UInt64(unpaddedCode.count), codeByte: { unpaddedCode[Int($0)] },
    entryOffset: 3, elfFlags: 0,
    ed25519Sign: { _ in
      signCalls += 1
      return [UInt8](repeating: 0x45, count: 64)
    },
    mldsa65Sign: { _ in
      signCalls += 1
      return [UInt8](repeating: 0x4d, count: 3309)
    },
    writeImage: { _, _ in
      imageBytes += 1
      return true
    },
    writeSignature: { _, _ in
      signatureBytes += 1
      return true
    })
  guard case .imageInvalid = unpadded else {
    Issue.record("unpadded probe entry reached signing")
    return
  }
  #expect(imageBytes == 0 && signatureBytes == 0 && signCalls == 0)

  let unsigned = compileAndSignVerifiedProbeImage(
    terms: [.definedScalar], hook: .tracepoint, hookIdentifier: 77,
    maps: [], architecture: .x64, train: compileSignTrain, hardening: x64ProbeHardening,
    codeBytes: UInt64(compileSignCode.count), codeByte: { compileSignCode[Int($0)] },
    entryOffset: 3, elfFlags: 0,
    ed25519Sign: { _ in [UInt8](repeating: 0, count: 64) },
    mldsa65Sign: { _ in nil },
    writeImage: { _, _ in
      imageBytes += 1
      return true
    },
    writeSignature: { _, _ in
      signatureBytes += 1
      return true
    })
  guard case .signingFailed = unsigned else {
    Issue.record("failed private-key operation produced an artifact")
    return
  }
  #expect(imageBytes == 0 && signatureBytes == 0)
}

@Test func compileAndSignOutputFailureNeverClaimsAnArtifactPair() {
  for failure in 0..<2 {
    var imageBytes = 0
    var signatureBytes = 0
    let result = compileAndSignVerifiedProbeImage(
      terms: [.definedScalar], hook: .tracepoint, hookIdentifier: 77,
      maps: [], architecture: .x64, train: compileSignTrain, hardening: x64ProbeHardening,
      codeBytes: UInt64(compileSignCode.count), codeByte: { compileSignCode[Int($0)] },
      entryOffset: 3, elfFlags: 0,
      ed25519Sign: { _ in [UInt8](repeating: 0x45, count: 64) },
      mldsa65Sign: { _ in [UInt8](repeating: 0x4d, count: 3309) },
      writeImage: { _, _ in
        imageBytes += 1
        return failure == 1
      },
      writeSignature: { _, _ in
        signatureBytes += 1
        return signatureBytes < 100
      })

    guard case .writeFailed = result else {
      Issue.record("failed output writer produced a signed artifact pair")
      return
    }
    if failure == 0 {
      #expect(imageBytes == 1 && signatureBytes == 0)
    } else {
      #expect(imageBytes > 0 && signatureBytes == 100)
    }
  }
}

@Test func compileAndSignVerifiedArtifactPipelineConsumesCanonicalAnalysisEvidence() {
  let terms: [ProbeTerm] = [.definedScalar]
  guard let unboundLength = ProbeVerificationArtifactLayout.bytes(terms: 1) else {
    Issue.record("artifact length")
    return
  }
  var unbound = [UInt8](repeating: 0, count: Int(unboundLength))
  guard writeProbeVerificationArtifact(terms, write: { index, byte in
    guard index < UInt64(unbound.count) else { return false }
    unbound[Int(index)] = byte
    return true
  }) else {
    Issue.record("unbound artifact emission")
    return
  }
  guard let binding = probeCompileBindingDigest(
    artifactLength: unboundLength, artifactByte: { unbound[Int($0)] },
    hook: .tracepoint, hookIdentifier: 77,
    maps: [], architecture: .x64, train: compileSignTrain, hardening: x64ProbeHardening,
    stackBytes: 128,
    codeBytes: UInt64(compileSignCode.count), codeByte: { compileSignCode[Int($0)] },
    entryOffset: 3)
  else {
    Issue.record("compile binding")
    return
  }
  let artifactLength = unboundLength + ProbeVerificationArtifactLayout.bindingBytes
  var artifact = [UInt8](repeating: 0, count: Int(artifactLength))
  guard writeBoundProbeVerificationArtifact(terms, binding: binding, write: { index, byte in
    guard index < UInt64(artifact.count) else { return false }
    artifact[Int(index)] = byte
    return true
  }) else {
    Issue.record("bound artifact emission")
    return
  }

  var imageBytes = 0
  var signatureBytes = 0
  var signCalls = 0
  let result = compileAndSignVerifiedProbeArtifact(
    artifactLength: artifactLength, artifactByte: { artifact[Int($0)] },
    hook: .tracepoint, hookIdentifier: 77,
    maps: [], architecture: .x64, train: compileSignTrain, hardening: x64ProbeHardening,
    stackBytes: 128,
    codeBytes: UInt64(compileSignCode.count), codeByte: { compileSignCode[Int($0)] },
    entryOffset: 3, elfFlags: 0,
    ed25519Sign: { _ in
      signCalls += 1
      return [UInt8](repeating: 0x45, count: 64)
    },
    mldsa65Sign: { _ in
      signCalls += 1
      return [UInt8](repeating: 0x4d, count: 3309)
    },
    writeImage: { _, _ in
      imageBytes += 1
      return true
    },
    writeSignature: { _, _ in
      signatureBytes += 1
      return true
    })
  guard case .signed(let cost, let emittedImage, let emittedSignature) = result else {
    Issue.record("canonical artifact did not compile and sign")
    return
  }
  #expect(cost == 1)
  #expect(emittedImage == UInt64(imageBytes) && emittedSignature == UInt64(signatureBytes))
  #expect(signCalls == 2 && imageBytes > 0 && signatureBytes == 3373)

  imageBytes = 0
  signatureBytes = 0
  signCalls = 0
  artifact[5] = 1
  let invalid = compileAndSignVerifiedProbeArtifact(
    artifactLength: artifactLength, artifactByte: { artifact[Int($0)] },
    hook: .tracepoint, hookIdentifier: 77,
    maps: [], architecture: .x64, train: compileSignTrain, hardening: x64ProbeHardening,
    stackBytes: 128,
    codeBytes: UInt64(compileSignCode.count), codeByte: { compileSignCode[Int($0)] },
    entryOffset: 3, elfFlags: 0,
    ed25519Sign: { _ in
      signCalls += 1
      return nil
    },
    mldsa65Sign: { _ in
      signCalls += 1
      return nil
    },
    writeImage: { _, _ in
      imageBytes += 1
      return true
    },
    writeSignature: { _, _ in
      signatureBytes += 1
      return true
    })
  guard case .artifactInvalid = invalid else {
    Issue.record("malformed analysis artifact reached compilation")
    return
  }
  #expect(imageBytes == 0 && signatureBytes == 0 && signCalls == 0)
}
