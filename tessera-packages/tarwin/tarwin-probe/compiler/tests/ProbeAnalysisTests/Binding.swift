import TarwinProbe
import Testing

@testable import ProbeAnalysis

private let bindingTrain = ProbeTrainVersion(year: 26, month: 11, week: 1)
private let bindingHardening = ProbeHardeningPolicy.minimumWord(for: .x64)
private let bindingCode: [UInt8] = [0x90, 0x90, 0x90, 0xf3, 0x0f, 0x1e, 0xfa, 0xc3]
private let bindingStackBytes: UInt64 = 128

private struct BindingFixture {
  let terms: [ProbeTerm]
  let unboundLength: UInt64
  let unbound: [UInt8]
  let binding: ProbeCompileBinding
  let bound: [UInt8]
}

private func makeBindingFixture(
  terms: [ProbeTerm] = [.definedScalar, .definedScalar],
  hook: ProbeHook = .tracepoint,
  hookIdentifier: UInt64 = 77,
  maps: [ProbeMapShape] = [ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)],
  architecture: ProbeArchitecture = .x64,
  train: ProbeTrainVersion = bindingTrain,
  hardening: UInt64 = bindingHardening,
  code: [UInt8] = bindingCode,
  entryOffset: UInt64 = 3,
  stackBytes: UInt64 = bindingStackBytes
) -> BindingFixture? {
  guard let unboundLength = ProbeVerificationArtifactLayout.bytes(terms: UInt64(terms.count))
  else { return nil }
  var unbound = [UInt8](repeating: 0, count: Int(unboundLength))
  guard writeProbeVerificationArtifact(terms, write: { index, byte in
    guard index < UInt64(unbound.count) else { return false }
    unbound[Int(index)] = byte
    return true
  }),
    let binding = probeCompileBindingDigest(
      artifactLength: unboundLength, artifactByte: { unbound[Int($0)] },
      hook: hook, hookIdentifier: hookIdentifier,
      maps: maps, architecture: architecture, train: train, hardening: hardening,
      stackBytes: stackBytes,
      codeBytes: UInt64(code.count), codeByte: { code[Int($0)] }, entryOffset: entryOffset)
  else { return nil }
  let boundLength = unboundLength + ProbeVerificationArtifactLayout.bindingBytes
  var bound = [UInt8](repeating: 0, count: Int(boundLength))
  guard writeBoundProbeVerificationArtifact(terms, binding: binding, write: { index, byte in
    guard index < UInt64(bound.count) else { return false }
    bound[Int(index)] = byte
    return true
  }) else { return nil }
  return BindingFixture(
    terms: terms, unboundLength: unboundLength, unbound: unbound,
    binding: binding, bound: bound)
}

private func compileBoundArtifact(
  _ artifact: [UInt8],
  hook: ProbeHook = .tracepoint,
  hookIdentifier: UInt64 = 77,
  maps: [ProbeMapShape] = [ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)],
  architecture: ProbeArchitecture = .x64,
  train: ProbeTrainVersion = bindingTrain,
  hardening: UInt64 = bindingHardening,
  code: [UInt8] = bindingCode,
  entryOffset: UInt64 = 3,
  stackBytes: UInt64 = bindingStackBytes,
  signCalls: inout Int,
  imageWrites: inout Int,
  signatureWrites: inout Int
) -> ProbeCompileSignResult {
  compileAndSignVerifiedProbeArtifact(
    artifactLength: UInt64(artifact.count), artifactByte: { artifact[Int($0)] },
    hook: hook, hookIdentifier: hookIdentifier,
    maps: maps, architecture: architecture, train: train, hardening: hardening,
    stackBytes: stackBytes,
    codeBytes: UInt64(code.count), codeByte: { code[Int($0)] },
    entryOffset: entryOffset, elfFlags: 0,
    ed25519Sign: { _ in
      signCalls += 1
      return [UInt8](repeating: 0x45, count: 64)
    },
    mldsa65Sign: { _ in
      signCalls += 1
      return [UInt8](repeating: 0x4d, count: 3309)
    },
    writeImage: { _, _ in
      imageWrites += 1
      return true
    },
    writeSignature: { _, _ in
      signatureWrites += 1
      return true
    })
}

@Test func boundVerificationArtifactRoundTripsEvidenceAndCompileBinding() throws {
  let fixture = try #require(makeBindingFixture())
  #expect(fixture.bound.count == fixture.unbound.count + 32)
  #expect(Array(fixture.bound.prefix(fixture.unbound.count)) == fixture.unbound)

  let parsed = try #require(
    parseBoundProbeVerificationArtifact(
      length: UInt64(fixture.bound.count), byte: { fixture.bound[Int($0)] }))
  #expect(parsed.terms.count == fixture.terms.count)
  #expect(parsed.unboundLength == fixture.unboundLength)
  #expect(parsed.binding == fixture.binding)

  // The bound form is not a loosely extensible container: an unbound parser
  // rejects the trailer, and the bound parser rejects missing or extra bytes.
  #expect(
    parseProbeVerificationArtifact(
      length: UInt64(fixture.bound.count), byte: { fixture.bound[Int($0)] }) == nil)
  #expect(
    parseBoundProbeVerificationArtifact(
      length: UInt64(fixture.bound.count - 1), byte: { fixture.bound[Int($0)] }) == nil)
  #expect(
    parseBoundProbeVerificationArtifact(
      length: UInt64(fixture.bound.count + 1),
      byte: { $0 < UInt64(fixture.bound.count) ? fixture.bound[Int($0)] : 0 }) == nil)
}

@Test func unboundVerificationArtifactCannotReachCompileEmissionOrSigning() throws {
  let fixture = try #require(makeBindingFixture())
  var signCalls = 0
  var imageWrites = 0
  var signatureWrites = 0
  let result = compileBoundArtifact(
    fixture.unbound,
    signCalls: &signCalls, imageWrites: &imageWrites, signatureWrites: &signatureWrites)
  guard case .artifactInvalid = result else {
    Issue.record("unbound artifact reached the compile/sign pipeline")
    return
  }
  #expect(signCalls == 0 && imageWrites == 0 && signatureWrites == 0)
}

@Test func artifactMissingCompilerModeEvidenceCannotReachCompileEvenWithARecomputedBinding() throws {
  let fixture = try #require(makeBindingFixture(terms: [.definedScalar], maps: []))
  let modes = [
    ProbeVerificationArtifactLayout.requiredCompilerModes ^ ProbeVerificationArtifactLayout.embeddedSwiftMode,
    ProbeVerificationArtifactLayout.requiredCompilerModes ^ ProbeVerificationArtifactLayout.strictConcurrencyMode,
    ProbeVerificationArtifactLayout.requiredCompilerModes ^ ProbeVerificationArtifactLayout.kernelCodeModel,
    ProbeVerificationArtifactLayout.requiredCompilerModes | 8,
  ]
  for mode in modes {
    var artifact = fixture.bound
    artifact[5] = mode
    let rebound = try #require(
      probeCompileBindingDigest(
        artifactLength: fixture.unboundLength, artifactByte: { artifact[Int($0)] },
        hook: .tracepoint, hookIdentifier: 77,
        maps: [], architecture: .x64, train: bindingTrain, hardening: bindingHardening,
        stackBytes: bindingStackBytes,
        codeBytes: UInt64(bindingCode.count), codeByte: { bindingCode[Int($0)] }, entryOffset: 3))
    var index: UInt64 = 0
    while index < ProbeVerificationArtifactLayout.bindingBytes {
      artifact[Int(fixture.unboundLength + index)] = rebound.byte(index)
      index += 1
    }

    var signCalls = 0
    var imageWrites = 0
    var signatureWrites = 0
    let result = compileBoundArtifact(
      artifact, maps: [],
      signCalls: &signCalls, imageWrites: &imageWrites, signatureWrites: &signatureWrites)
    guard case .artifactInvalid = result else {
      Issue.record("artifact without the complete kernel-probe compiler profile reached compile/sign")
      return
    }
    #expect(signCalls == 0 && imageWrites == 0 && signatureWrites == 0)
  }
}

@Test func compileBindingMismatchNeverReachesEmissionOrSigning() throws {
  let fixture = try #require(makeBindingFixture())
  let shape = ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)

  var wrongCode = bindingCode
  wrongCode[0] ^= 1
  let inputVariants: [(String, ProbeHook, UInt64, [ProbeMapShape], ProbeArchitecture, ProbeTrainVersion, UInt64, [UInt8], UInt64)] = [
    ("code", .tracepoint, 77, [shape], .x64, bindingTrain, bindingHardening, wrongCode, 3),
    ("entry", .tracepoint, 77, [shape], .x64, bindingTrain, bindingHardening, bindingCode, 2),
    ("hook identifier", .tracepoint, 78, [shape], .x64, bindingTrain, bindingHardening, bindingCode, 3),
    ("hook", .entry, 77, [shape], .x64, bindingTrain, bindingHardening, bindingCode, 3),
    ("map", .tracepoint, 77, [ProbeMapShape(kind: .arrayMap, capacity: 5, elementSize: 8)], .x64, bindingTrain, bindingHardening, bindingCode, 3),
    ("architecture", .tracepoint, 77, [shape], .aarch64, bindingTrain, bindingHardening, bindingCode, 3),
    ("train", .tracepoint, 77, [shape], .x64, ProbeTrainVersion(year: 26, month: 11, week: 2), bindingHardening, bindingCode, 3),
    ("hardening", .tracepoint, 77, [shape], .x64, bindingTrain, bindingHardening ^ 1, bindingCode, 3),
  ]
  for (name, hook, hookIdentifier, maps, architecture, train, hardening, code, entry) in inputVariants {
    var signCalls = 0
    var imageWrites = 0
    var signatureWrites = 0
    let result = compileBoundArtifact(
      fixture.bound,
      hook: hook, hookIdentifier: hookIdentifier, maps: maps,
      architecture: architecture, train: train, hardening: hardening,
      code: code, entryOffset: entry,
      signCalls: &signCalls, imageWrites: &imageWrites, signatureWrites: &signatureWrites)
    guard case .bindingMismatch = result else {
      Issue.record("changed \(name) did not mismatch its compile binding")
      return
    }
    #expect(signCalls == 0 && imageWrites == 0 && signatureWrites == 0)
  }

  // The verified stack depth is a compile fact bound with the native text:
  // the same artifact and bytes under another depth do not authenticate.
  var stackSignCalls = 0
  var stackImageWrites = 0
  var stackSignatureWrites = 0
  let stackResult = compileBoundArtifact(
    fixture.bound, stackBytes: bindingStackBytes + 8,
    signCalls: &stackSignCalls, imageWrites: &stackImageWrites,
    signatureWrites: &stackSignatureWrites)
  guard case .bindingMismatch = stackResult else {
    Issue.record("changed stack depth did not mismatch its compile binding")
    return
  }
  #expect(stackSignCalls == 0 && stackImageWrites == 0 && stackSignatureWrites == 0)

  // Changing evidence bytes while keeping them parseable is also a mismatch:
  // the digest covers the canonical term bytes, not just the compile scalars.
  var changedTerms = fixture.bound
  changedTerms[Int(ProbeVerificationArtifactLayout.headerBytes + ProbeVerificationArtifactLayout.termBytes)] = 12
  var signCalls = 0
  var imageWrites = 0
  var signatureWrites = 0
  let evidenceResult = compileBoundArtifact(
    changedTerms,
    signCalls: &signCalls, imageWrites: &imageWrites, signatureWrites: &signatureWrites)
  guard case .bindingMismatch = evidenceResult else {
    Issue.record("changed verification evidence did not mismatch its compile binding")
    return
  }
  #expect(signCalls == 0 && imageWrites == 0 && signatureWrites == 0)

  // Flipping a trailer bit cannot be repaired or ignored.
  var changedBinding = fixture.bound
  changedBinding[changedBinding.count - 1] ^= 1
  signCalls = 0
  imageWrites = 0
  signatureWrites = 0
  let trailerResult = compileBoundArtifact(
    changedBinding,
    signCalls: &signCalls, imageWrites: &imageWrites, signatureWrites: &signatureWrites)
  guard case .bindingMismatch = trailerResult else {
    Issue.record("changed binding trailer reached compile/sign")
    return
  }
  #expect(signCalls == 0 && imageWrites == 0 && signatureWrites == 0)
}

@Test func correctlyBoundArtifactStillCompilesAndSigns() throws {
  let fixture = try #require(makeBindingFixture(terms: [.definedScalar], maps: []))
  var signCalls = 0
  var imageWrites = 0
  var signatureWrites = 0
  let result = compileBoundArtifact(
    fixture.bound, maps: [],
    signCalls: &signCalls, imageWrites: &imageWrites, signatureWrites: &signatureWrites)
  guard case .signed(let cost, let imageBytes, let signatureBytes) = result else {
    Issue.record("correctly bound artifact did not compile and sign")
    return
  }
  #expect(cost == 1)
  #expect(imageBytes == UInt64(imageWrites))
  #expect(signatureBytes == UInt64(signatureWrites))
  #expect(signCalls == 2)
}

@Test func compileInputsAreReadExactlyOnceBeforeBindingAndEmission() throws {
  let fixture = try #require(makeBindingFixture(terms: [.definedScalar], maps: []))
  var artifactReads = [Int](repeating: 0, count: fixture.bound.count)
  var codeReads = [Int](repeating: 0, count: bindingCode.count)
  var signCalls = 0
  var imageWrites = 0
  var signatureWrites = 0

  let result = compileAndSignVerifiedProbeArtifact(
    artifactLength: UInt64(fixture.bound.count),
    artifactByte: { index in
      let at = Int(index)
      artifactReads[at] += 1
      let byte = fixture.bound[at]
      // A second read of the same input byte is deliberately different. The
      // pipeline must copy once and use that one immutable input everywhere.
      return artifactReads[at] == 1 ? byte : byte ^ 0xff
    },
    hook: .tracepoint, hookIdentifier: 77,
    maps: [], architecture: .x64, train: bindingTrain, hardening: bindingHardening,
    stackBytes: bindingStackBytes,
    codeBytes: UInt64(bindingCode.count),
    codeByte: { index in
      let at = Int(index)
      codeReads[at] += 1
      let byte = bindingCode[at]
      return codeReads[at] == 1 ? byte : byte ^ 0xff
    },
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
      imageWrites += 1
      return true
    },
    writeSignature: { _, _ in
      signatureWrites += 1
      return true
    })

  guard case .signed(_, let imageBytes, let signatureBytes) = result else {
    Issue.record("single-copied input did not compile and sign")
    return
  }
  #expect(imageBytes == UInt64(imageWrites))
  #expect(signatureBytes == UInt64(signatureWrites))
  #expect(signCalls == 2)
  #expect(artifactReads.allSatisfy { $0 == 1 })
  #expect(codeReads.allSatisfy { $0 == 1 })
}
