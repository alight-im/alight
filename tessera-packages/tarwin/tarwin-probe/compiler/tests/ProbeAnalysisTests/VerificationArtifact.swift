import TarwinProbe
import Testing

@testable import ProbeAnalysis

private func sameTerm(_ lhs: ProbeTerm, _ rhs: ProbeTerm) -> Bool {
  switch (lhs, rhs) {
  case (.definedScalar, .definedScalar), (.recursiveCall, .recursiveCall),
    (.assembly, .assembly), (.targetIntrinsic, .targetIntrinsic),
    (.rawPointerConversion, .rawPointerConversion),
    (.unmanagedInstruction, .unmanagedInstruction), (.heapAllocation, .heapAllocation),
    (.indirectCall, .indirectCall), (.unprovenLoop, .unprovenLoop),
    (.unsupported, .unsupported):
    return true
  case (.context(let a), .context(let b)):
    return a.offset == b.offset && a.width == b.width
  case (.packet(let a), .packet(let b)):
    return a.width == b.width
  case (.helper(let a), .helper(let b)):
    return a == b
  case (.mapHelper(let a), .mapHelper(let b)):
    return a.map == b.map && a.operation == b.operation
  case (.mapLoad(let a), .mapLoad(let b)), (.mapStore(let a), .mapStore(let b)):
    return a.map == b.map && a.elementBound == b.elementBound
      && a.elementOffset == b.elementOffset && a.width == b.width
  case (.sequence(let a), .sequence(let b)), (.choice(let a), .choice(let b)):
    return a.a == b.a && a.b == b.b
  case (.counted(let a), .counted(let b)):
    return a.body == b.body && a.bound == b.bound
  case (.directCall(let a), .directCall(let b)):
    return a == b
  default:
    return false
  }
}

private func artifactBytes(_ terms: [ProbeTerm]) -> [UInt8]? {
  guard let count = ProbeVerificationArtifactLayout.bytes(terms: UInt64(terms.count))
  else { return nil }
  var bytes = [UInt8](repeating: 0, count: Int(count))
  guard writeProbeVerificationArtifact(terms, write: { index, byte in
    guard index < UInt64(bytes.count) else { return false }
    bytes[Int(index)] = byte
    return true
  }) else { return nil }
  return bytes
}

@Test func verificationArtifactRoundTripsTheCanonicalPostorderDAG() {
  let terms: [ProbeTerm] = [
    .definedScalar,
    .context(ByteRead(offset: 8, width: 8)),
    .sequence(Edges(a: 0, b: 1)),
    .counted(Bound(body: 2, bound: 5)),
    .helper(.pass),
    .mapHelper(MapHelperAccess(map: 0, operation: .hashLookup)),
    .mapLoad(MapAccess(map: 0, elementBound: 4, elementOffset: 2, width: 4)),
    .mapStore(MapAccess(map: 1, elementBound: 8, elementOffset: 0, width: 8)),
    .packet(PacketAccess(width: 2)),
    .choice(Edges(a: 0, b: 1)),
    .directCall(2),
  ]
  guard let bytes = artifactBytes(terms),
    let decoded = parseProbeVerificationArtifact(
      length: UInt64(bytes.count), byte: { bytes[Int($0)] })
  else {
    Issue.record("artifact round trip")
    return
  }
  #expect(decoded.count == terms.count)
  for index in terms.indices { #expect(sameTerm(decoded[index], terms[index])) }

  guard let again = artifactBytes(terms) else {
    Issue.record("second emission")
    return
  }
  #expect(bytes == again)
}

@Test func verificationArtifactRejectsNoncanonicalBytesAndHiddenOperands() {
  let terms: [ProbeTerm] = [.definedScalar]
  guard let canonical = artifactBytes(terms) else {
    Issue.record("canonical emission")
    return
  }
  #expect(canonical.count == 56)
  #expect(Array(canonical[0..<6]) == [84, 80, 86, 70, 2, 7])

  var bytes = canonical
  bytes[0] = 0
  #expect(parseProbeVerificationArtifact(length: UInt64(bytes.count), byte: { bytes[Int($0)] }) == nil)

  bytes = canonical
  bytes[5] = 1
  #expect(parseProbeVerificationArtifact(length: UInt64(bytes.count), byte: { bytes[Int($0)] }) == nil)

  bytes = canonical
  bytes[17] = 1  // Reserved byte in the first fixed-size term record.
  #expect(parseProbeVerificationArtifact(length: UInt64(bytes.count), byte: { bytes[Int($0)] }) == nil)

  bytes = canonical
  bytes[24] = 1  // .definedScalar may not carry an operand.
  #expect(parseProbeVerificationArtifact(length: UInt64(bytes.count), byte: { bytes[Int($0)] }) == nil)

  bytes = canonical
  bytes[16] = 99  // Unknown opcode.
  #expect(parseProbeVerificationArtifact(length: UInt64(bytes.count), byte: { bytes[Int($0)] }) == nil)

  bytes = canonical
  bytes.append(0)
  #expect(parseProbeVerificationArtifact(length: UInt64(bytes.count), byte: { bytes[Int($0)] }) == nil)

  bytes = canonical
  bytes[8] = 2  // Declared count no longer matches the exact byte length.
  #expect(parseProbeVerificationArtifact(length: UInt64(bytes.count), byte: { bytes[Int($0)] }) == nil)

  let tooMany = ProbeVerificationArtifactLayout.maxTerms + 1
  let tooManyLength = ProbeVerificationArtifactLayout.headerBytes
    + tooMany * ProbeVerificationArtifactLayout.termBytes
  let oversizedHeader: (UInt64) -> UInt8 = { index in
    switch index {
    case 0: return 84
    case 1: return 80
    case 2: return 86
    case 3: return 70
    case 4: return 2
    case 5: return 7
    case 8: return UInt8(tooMany & 255)
    case 9: return UInt8((tooMany >> 8) & 255)
    case 10: return UInt8((tooMany >> 16) & 255)
    case 11: return UInt8((tooMany >> 24) & 255)
    default: return 0
    }
  }
  #expect(parseProbeVerificationArtifact(length: tooManyLength, byte: oversizedHeader) == nil)
}

@Test func verificationArtifactRequiresEmbeddedSwiftStrictConcurrencyAndKernelCodeModelEvidence() {
  let terms: [ProbeTerm] = [.definedScalar]
  guard let canonical = artifactBytes(terms) else {
    Issue.record("canonical emission")
    return
  }

  // Header byte 5 is compiler evidence, not term data: every bit of the
  // kernel-probe compilation profile must be present together. Losing any one
  // means the compile service cannot re-establish that fact from the control-
  // flow terms and the artifact is invalid before analysis or signing.
  for mode in [UInt8(0), 1, 2, 3, 4, 5, 6, 8] {
    var bytes = canonical
    bytes[5] = mode
    #expect(parseProbeVerificationArtifact(length: UInt64(bytes.count), byte: { bytes[Int($0)] }) == nil)
  }

  var priorFormat = canonical
  priorFormat[4] = 1
  priorFormat[5] = 0
  #expect(parseProbeVerificationArtifact(length: UInt64(priorFormat.count), byte: { priorFormat[Int($0)] }) == nil)
}

@Test func forbiddenArtifactTermsDecodeSoTheVerifierReportsTheProfileEscape() {
  let terms: [ProbeTerm] = [.definedScalar, .assembly]
  guard let bytes = artifactBytes(terms),
    let decoded = parseProbeVerificationArtifact(
      length: UInt64(bytes.count), byte: { bytes[Int($0)] })
  else {
    Issue.record("artifact decode")
    return
  }
  #expect(decoded.count == 2)
  switch worstCase(decoded, .tracepoint, maps: []) {
  case .failure(let failure): #expect(failure == .forbidden)
  case .success: Issue.record("assembly artifact verified")
  }
}

@Test func verificationArtifactWriterRejectsNegativeGraphIndexesBeforeWriting() {
  let invalid: [[ProbeTerm]] = [
    [.mapHelper(MapHelperAccess(map: -1, operation: .hashLookup))],
    [.mapLoad(MapAccess(map: -1, elementBound: 1, elementOffset: 0, width: 1))],
    [.sequence(Edges(a: -1, b: 0))],
    [.counted(Bound(body: -1, bound: 1))],
    [.directCall(-1)],
  ]
  for terms in invalid {
    var writes = 0
    #expect(!writeProbeVerificationArtifact(terms, write: { _, _ in
      writes += 1
      return true
    }))
    #expect(writes == 0)
  }
}
