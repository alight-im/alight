import Testing

@testable import ProbeAnalysis
@testable import TarwinProbe

private let x64ProbeHardening = ProbeHardeningPolicy.minimumWord(for: .x64)
private func probeHardening(for architecture: ProbeArchitecture) -> UInt64 {
  ProbeHardeningPolicy.minimumWord(for: architecture)
}

private let elfTrain = ProbeTrainVersion(year: 26, month: 11, week: 1)
private let elfCode: [UInt8] = [0x90, 0x90, 0x90, 0xc3]

private func nativeEntryFixture(_ architecture: ProbeArchitecture) -> (code: [UInt8], entry: UInt64) {
  switch architecture {
  case .x64:
    return ([0x90, 0x90, 0x90, 0xf3, 0x0f, 0x1e, 0xfa, 0xc3], 3)
  case .aarch64:
    // Four filler bytes, BTI c, then RET (little-endian instruction words).
    return ([0, 0, 0, 0, 0x5f, 0x24, 0x03, 0xd5, 0xc0, 0x03, 0x5f, 0xd6], 4)
  case .rv64:
    // Four filler bytes, LPAD label zero, then uncompressed RET.
    return ([0, 0, 0, 0, 0x17, 0, 0, 0, 0x67, 0x80, 0, 0], 4)
  }
}

private func emissionFixture(
  architecture: ProbeArchitecture,
  terms: [ProbeTerm],
  maps: [ProbeMapShape]
) -> (result: ProbeImageEmission, bytes: [UInt8], entry: UInt64, code: [UInt8])? {
  let native = nativeEntryFixture(architecture)
  let manifestLength = ProbeManifestLayout.headerBytes
    + UInt64(maps.count) * ProbeManifestLayout.mapBytes
  guard let plan = planProbeELFImage(
    codeBytes: UInt64(native.code.count), entryOffset: native.entry,
    manifestBytes: manifestLength)
  else { return nil }
  var output = [UInt8](repeating: 0, count: Int(plan.imageBytes))
  let result = emitVerifiedProbeELFImage(
    terms: terms, hook: .tracepoint, hookIdentifier: 77,
    maps: maps, architecture: architecture, train: elfTrain, hardening: probeHardening(for: architecture),
    codeBytes: UInt64(native.code.count), codeByte: { native.code[Int($0)] },
    entryOffset: native.entry, elfFlags: 0,
    write: { offset, byte in
      guard offset < UInt64(output.count) else { return false }
      output[Int(offset)] = byte
      return true
    })
  return (result, output, native.entry, native.code)
}

@Test func compilePipelineBuildsCanonicalELFAroundTheVerifiedManifest() {
  let shape = ProbeMapShape(kind: .arrayMap, capacity: 4, elementSize: 8)
  let terms: [ProbeTerm] = [
    .mapStore(MapAccess(map: 0, elementBound: 4, elementOffset: 0, width: 8))
  ]
  for architecture: ProbeArchitecture in [.aarch64, .x64, .rv64] {
    guard let fixture = emissionFixture(architecture: architecture, terms: terms, maps: [shape])
    else {
      Issue.record("fixture plan")
      continue
    }
    guard case .emitted(let cost, let imageBytes) = fixture.result else {
      Issue.record("verified image was not emitted")
      continue
    }
    #expect(cost == 1)
    #expect(imageBytes == UInt64(fixture.bytes.count))

    guard let image = parseProbeELFImage(
      length: imageBytes, architecture: architecture, read: { fixture.bytes[Int($0)] })
    else {
      Issue.record("emitted image rejected")
      continue
    }
    #expect(image.entry == 0x1000 + fixture.entry)
    #expect(image.executableBytes == UInt64(fixture.code.count))

    guard let manifest = parseProbeManifest(
      image.manifestLength, { fixture.bytes[Int(image.manifestOffset + $0)] },
      architecture: architecture, hardening: probeHardening(for: architecture), train: elfTrain)
    else {
      Issue.record("emitted manifest rejected")
      continue
    }
    #expect(manifest.hook == .tracepoint)
    #expect(manifest.hookIdentifier == 77)
    #expect(manifest.worstCaseCost == cost)
    #expect(manifest.mapCount == 1)
    #expect(
      manifest.map(0, read: { fixture.bytes[Int(image.manifestOffset + $0)] }) == shape)

    for index in fixture.code.indices {
      #expect(fixture.bytes[0x1000 + index] == fixture.code[index])
    }
  }
}

@Test func compilePipelineELFOutputIsDeterministicAndContainerTamperingIsRejected() {
  let terms: [ProbeTerm] = [.definedScalar]
  guard let first = emissionFixture(architecture: .x64, terms: terms, maps: []),
    let second = emissionFixture(architecture: .x64, terms: terms, maps: [])
  else {
    Issue.record("fixture plan")
    return
  }
  #expect(first.bytes == second.bytes)

  var tampered = first.bytes
  tampered[68] |= 2  // Add PF_W to the executable PT_LOAD.
  #expect(
    parseProbeELFImage(
      length: UInt64(tampered.count), architecture: .x64,
      read: { tampered[Int($0)] }) == nil)
}

@Test func elfImageEmitterRejectsInvalidInputBeforeWriting() {
  let cases: [(UInt64, UInt64, UInt64)] = [
    (0, 0, ProbeManifestLayout.headerBytes),  // no code
    (4, 4, ProbeManifestLayout.headerBytes),  // entry outside file-backed code
    (4, 0, ProbeManifestLayout.headerBytes - 1),  // short manifest
    (4, 0, ProbeManifestLayout.maxBytes + 1),  // unbounded manifest
    (UInt64.max, 0, ProbeManifestLayout.headerBytes),  // overflowing layout
  ]
  for (codeBytes, entryOffset, manifestBytes) in cases {
    var writes = 0
    let emitted = emitProbeELFImage(
      architecture: .x64,
      codeBytes: codeBytes, codeByte: { _ in 0 }, entryOffset: entryOffset,
      elfFlags: 0,
      manifestBytes: manifestBytes, manifestByte: { _ in 0 },
      write: { _, _ in
        writes += 1
        return true
      })
    #expect(emitted == 0)
    #expect(writes == 0)
  }

  var flagWrites = 0
  let flagged = emitProbeELFImage(
    architecture: .rv64,
    codeBytes: 4, codeByte: { _ in 0 }, entryOffset: 0,
    elfFlags: 1,
    manifestBytes: ProbeManifestLayout.headerBytes, manifestByte: { _ in 0 },
    write: { _, _ in
      flagWrites += 1
      return true
    })
  #expect(flagged == 0)
  #expect(flagWrites == 0)
}

@Test func elfImageEmitterPropagatesWriteFailureInsteadOfClaimingAnImage() {
  var writes = 0
  let emitted = emitProbeELFImage(
    architecture: .x64,
    codeBytes: 4, codeByte: { _ in 0 }, entryOffset: 0,
    elfFlags: 0,
    manifestBytes: ProbeManifestLayout.headerBytes, manifestByte: { _ in 0 },
    write: { _, _ in
      writes += 1
      return writes < 20
    })
  #expect(emitted == 0)
  #expect(writes == 20)
}

@Test func rejectedProbeControlFlowNeverStartsImageEmission() {
  var writes = 0
  let result = emitVerifiedProbeELFImage(
    terms: [.recursiveCall], hook: .tracepoint, hookIdentifier: 77,
    maps: [], architecture: .x64, train: elfTrain, hardening: x64ProbeHardening,
    codeBytes: UInt64(elfCode.count), codeByte: { elfCode[Int($0)] },
    entryOffset: 0, elfFlags: 0,
    write: { _, _ in
      writes += 1
      return true
    })
  guard case .analysisFailed(let failure) = result else {
    Issue.record("recursive probe accepted")
    return
  }
  #expect(failure == .forbidden)
  #expect(writes == 0)
}
