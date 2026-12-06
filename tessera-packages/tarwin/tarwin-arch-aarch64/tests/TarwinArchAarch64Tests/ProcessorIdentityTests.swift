import TarwinArchAarch64
import Testing

private func encodedMIDR(
  implementer: UInt64, variant: UInt64, architecture: UInt64,
  part: UInt64, revision: UInt64
) -> UInt64 {
  implementer << 24 | variant << 20 | architecture << 16 | part << 4 | revision
}

@Test func processorIdentityDecodesEveryMIDRFieldExactly() {
  let raw = encodedMIDR(implementer: 0x61, variant: 0xa, architecture: 0xf, part: 0xd48, revision: 0xc)
  let identity = ArmProcessorIdentity(rawMIDR: raw)

  #expect(identity.rawMIDR == raw)
  #expect(identity.implementer == 0x61)
  #expect(identity.variant == 0xa)
  #expect(identity.architecture == 0xf)
  #expect(identity.part == 0xd48)
  #expect(identity.revision == 0xc)
}

@Test func processorIdentityKeepsCompleteEvidenceAndNeverCoalescesImplementations() {
  let base = encodedMIDR(implementer: 0x41, variant: 1, architecture: 0xf, part: 0xd46, revision: 2)
  let differentRevision = encodedMIDR(
    implementer: 0x41, variant: 1, architecture: 0xf, part: 0xd46, revision: 3)
  let differentImplementer = encodedMIDR(
    implementer: 0x51, variant: 1, architecture: 0xf, part: 0xd46, revision: 2)

  #expect(ArmProcessorIdentity(rawMIDR: base) != ArmProcessorIdentity(rawMIDR: differentRevision))
  #expect(ArmProcessorIdentity(rawMIDR: base) != ArmProcessorIdentity(rawMIDR: differentImplementer))
  #expect(ArmProcessorIdentity(rawMIDR: base | 1 << 63).rawMIDR == base | 1 << 63)
}

@Test func mitigationRowMatchingIsImplementerAndPartAcrossEveryStepping() {
  let first = encodedMIDR(implementer: 0x41, variant: 0, architecture: 0xf, part: 0xd4a, revision: 0)
  let later = encodedMIDR(implementer: 0x41, variant: 7, architecture: 0xf, part: 0xd4a, revision: 9)
  let otherPart = encodedMIDR(implementer: 0x41, variant: 0, architecture: 0xf, part: 0xd4b, revision: 0)

  #expect(ArmProcessorIdentity(rawMIDR: first).matchesMitigationRow(implementer: 0x41, part: 0xd4a))
  #expect(ArmProcessorIdentity(rawMIDR: later).matchesMitigationRow(implementer: 0x41, part: 0xd4a))
  #expect(!ArmProcessorIdentity(rawMIDR: otherPart).matchesMitigationRow(implementer: 0x41, part: 0xd4a))
  #expect(!ArmProcessorIdentity(rawMIDR: first).matchesMitigationRow(implementer: 0x51, part: 0xd4a))
}

@Test func processorIdentityUsesExactlyTheSnapshotMIDRWord() {
  var words = Array(repeating: UInt64(0xaaaa_aaaa_aaaa_aaaa), count: 17)
  let midr = encodedMIDR(implementer: 0xc0, variant: 3, architecture: 0xf, part: 0xac3, revision: 1)
  words[10] = midr

  let decoded = words.withUnsafeBufferPointer { ArmProcessorIdentity(snapshot: $0) }
  #expect(decoded == ArmProcessorIdentity(rawMIDR: midr))

  let truncated = Array(words[..<10]).withUnsafeBufferPointer { ArmProcessorIdentity(snapshot: $0) }
  #expect(truncated == nil)
}

@Test func everySpeculationModelMatchesItsCanonicalIdentityRow() {
  for index in 0..<ArmSpeculationModelTable.count {
    let model = ArmSpeculationModelTable.model(at: index)
    #expect(model != nil)
    guard let model else { continue }
    let raw = encodedMIDR(
      implementer: UInt64(model.implementer), variant: 5, architecture: 0xf,
      part: UInt64(model.part), revision: 0xb)
    let identity = ArmProcessorIdentity(rawMIDR: raw)
    #expect(identity.matchesMitigationRow(implementer: model.implementer, part: model.part))
    #expect(model.matches(midr: raw))
    #expect(ArmSpeculationModelTable.lookup(midr: raw) != nil)
  }
}

@Test func processorIdentityFieldExtractionIsStableAtScale() {
  for implementer in stride(from: UInt64(0), through: 0xff, by: 17) {
    for part in stride(from: UInt64(0), through: 0xfff, by: 151) {
      for revision in UInt64(0)...15 {
        let raw = encodedMIDR(
          implementer: implementer, variant: revision ^ 3, architecture: 0xf,
          part: part, revision: revision)
        let identity = ArmProcessorIdentity(rawMIDR: raw)
        #expect(identity.implementer == UInt8(implementer))
        #expect(identity.part == UInt16(part))
        #expect(identity.revision == UInt8(revision))
      }
    }
  }
}
