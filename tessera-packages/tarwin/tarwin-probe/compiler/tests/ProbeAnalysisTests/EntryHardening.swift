import TarwinProbe
import Testing

@testable import ProbeAnalysis

@Test func probeEntryValidationAcceptsTheArchitectureLandingPads() {
  let x64: [UInt8] = [0x90, 0x90, 0x90, 0xf3, 0x0f, 0x1e, 0xfa, 0xc3]
  #expect(
    probeEntryLandingPadValid(
      architecture: .x64, codeBytes: UInt64(x64.count), entryOffset: 3,
      byte: { x64[Int($0)] }))

  for firstWord in [UInt32(0xd503_245f), 0xd503_233f, 0xd503_237f] {
    var aarch64: [UInt8] = [0, 0, 0, 0]
    for index in 0..<4 { aarch64.append(UInt8((firstWord >> (index * 8)) & 255)) }
    aarch64.append(contentsOf: [0xc0, 0x03, 0x5f, 0xd6])  // ret
    #expect(
      probeEntryLandingPadValid(
        architecture: .aarch64, codeBytes: UInt64(aarch64.count), entryOffset: 4,
        byte: { aarch64[Int($0)] }))
  }

  // LPAD label zero followed by the uncompressed RV64 ret encoding.
  let rv64: [UInt8] = [
    0, 0, 0, 0,
    0x17, 0x00, 0x00, 0x00,
    0x67, 0x80, 0x00, 0x00,
  ]
  #expect(
    probeEntryLandingPadValid(
      architecture: .rv64, codeBytes: UInt64(rv64.count), entryOffset: 4,
      byte: { rv64[Int($0)] }))
}

@Test func probeEntryValidationRejectsMissingWrongUnalignedOrTruncatedLandingPads() {
  let x64ReturnOnly: [UInt8] = [0x90, 0x90, 0x90, 0xc3]
  #expect(
    !probeEntryLandingPadValid(
      architecture: .x64, codeBytes: UInt64(x64ReturnOnly.count), entryOffset: 3,
      byte: { x64ReturnOnly[Int($0)] }))
  #expect(
    !probeEntryLandingPadValid(
      architecture: .x64, codeBytes: 3, entryOffset: 0,
      byte: { _ in 0xf3 }))

  // AUTIASP is return authentication, not a forward-edge landing pad.
  let aarch64AuthenticationOnly: [UInt8] = [0xbf, 0x23, 0x03, 0xd5]
  #expect(
    !probeEntryLandingPadValid(
      architecture: .aarch64, codeBytes: UInt64(aarch64AuthenticationOnly.count),
      entryOffset: 0,
      byte: { aarch64AuthenticationOnly[Int($0)] }))
  let aarch64Landing: [UInt8] = [0, 0x5f, 0x24, 0x03, 0xd5]
  #expect(
    !probeEntryLandingPadValid(
      architecture: .aarch64, codeBytes: UInt64(aarch64Landing.count), entryOffset: 1,
      byte: { aarch64Landing[Int($0)] }))

  // A nonzero LPAD label is user ABI control-flow metadata, not Tarwin's
  // exported kernel-entry label zero.
  let rv64NonzeroLabel: [UInt8] = [0x17, 0x10, 0x00, 0x00]
  #expect(
    !probeEntryLandingPadValid(
      architecture: .rv64, codeBytes: UInt64(rv64NonzeroLabel.count), entryOffset: 0,
      byte: { rv64NonzeroLabel[Int($0)] }))
  // Under the compressed-instruction code model even alignment is enough
  // (PR-056): the same pad at an odd offset is not an instruction at all.
  let rv64EvenLanding: [UInt8] = [0, 0, 0x17, 0, 0, 0, 0, 0]
  #expect(
    probeEntryLandingPadValid(
      architecture: .rv64, codeBytes: UInt64(rv64EvenLanding.count), entryOffset: 2,
      byte: { rv64EvenLanding[Int($0)] }))
  let rv64OddLanding: [UInt8] = [0, 0, 0, 0x17, 0, 0, 0, 0]
  #expect(
    !probeEntryLandingPadValid(
      architecture: .rv64, codeBytes: UInt64(rv64OddLanding.count), entryOffset: 3,
      byte: { rv64OddLanding[Int($0)] }))
}

@Test func verifiedImageEmissionRejectsACodeEntryWithoutItsLandingPadBeforeWriting() {
  let code: [UInt8] = [0x90, 0x90, 0x90, 0xc3]
  var writes = 0
  let result = emitVerifiedProbeELFImage(
    terms: [.definedScalar], hook: .tracepoint, hookIdentifier: 77,
    maps: [], architecture: .x64, train: ProbeTrainVersion(year: 26, month: 11, week: 1),
    hardening: ProbeHardeningPolicy.minimumWord(for: .x64),
    codeBytes: UInt64(code.count), codeByte: { code[Int($0)] },
    entryOffset: 3, elfFlags: 0,
    write: { _, _ in
      writes += 1
      return true
    })
  guard case .imageInvalid = result else {
    Issue.record("unpadded x64 entry emitted")
    return
  }
  #expect(writes == 0)
}
