import KCore
import Tarboot
import Testing

private func put64(_ value: UInt64, at offset: Int, into bytes: inout [UInt8]) {
  for i in 0..<8 { bytes[offset + i] = UInt8((value >> (8 * i)) & 255) }
}

private func put32(_ value: UInt32, at offset: Int, into bytes: inout [UInt8]) {
  for i in 0..<4 { bytes[offset + i] = UInt8((value >> (8 * i)) & 255) }
}

private func configurationDigest(_ bytes: [UInt8]) -> [UInt8] {
  // Test-only checksum for the injected cryptographic boundary. Tarboot's
  // composition is required to supply BLAKE3; these tests verify ordering and
  // exact-extent composition, not the primitive.
  var digest = Array(repeating: UInt8(0), count: 32)
  var sum = UInt8(0)
  for byte in bytes { sum ^= byte }
  digest[0] = sum
  return digest
}

private func bootSetArchive(
  configuration: [UInt8], compressed: Bool = false, digest: [UInt8]? = nil,
  memberName: String = "boot.json"
) -> ArchiveBytes {
  let path = Array(memberName.utf8)
  let table = 24 + configuration.count
  let entry = table + 1 + path.count
  var bytes = Array(repeating: UInt8(0), count: entry + 57)
  bytes[0] = 84
  bytes[1] = 73
  bytes[2] = 82
  bytes[3] = 65
  bytes[4] = 1
  put32(1, at: 8, into: &bytes)
  put64(UInt64(table), at: 16, into: &bytes)
  bytes.replaceSubrange(24..<(24 + configuration.count), with: configuration)
  bytes[table] = UInt8(path.count)
  bytes.replaceSubrange((table + 1)..<(table + 1 + path.count), with: path)
  put64(24, at: entry, into: &bytes)
  put64(UInt64(configuration.count), at: entry + 8, into: &bytes)
  put64(UInt64(configuration.count), at: entry + 16, into: &bytes)
  bytes[entry + 24] = compressed ? 1 : 0
  let digestBytes = digest ?? configurationDigest(configuration)
  bytes.replaceSubrange((entry + 25)..<(entry + 57), with: digestBytes)
  return ArchiveBytes(data: bytes, size: UInt64(bytes.count))
}

private func digestOfMember(
  _ archive: ArchiveBytes, offset: UInt64, size: UInt64, expected: UnsafeRawBufferPointer
) -> Bool {
  guard expected.count == 32 else { return false }
  var sum = UInt8(0)
  for i in 0..<size { sum ^= archive.byteAt(offset + i) }
  if expected[0] != sum { return false }
  for i in 1..<32 where expected[i] != 0 { return false }
  return true
}

private func flagBit(_ bytes: UnsafeRawBufferPointer) -> UInt8? {
  guard bytes.count == 5 else { return nil }
  let debug: [UInt8] = [100, 101, 98, 117, 103]
  for i in 0..<5 where bytes[i] != debug[i] { return nil }
  return 0
}

private func authenticate(
  _ archive: ArchiveBytes,
  scratch: inout [UInt8],
  events: inout [String],
  signatureValid: Bool = true
) -> BootSetConfigurationAuthentication {
  scratch.withUnsafeMutableBytes { buffer in
    authenticateBootSetConfiguration(
      archive: archive,
      scratch: buffer,
      allowedKernelOptions: { 4 },
      flagBit: flagBit,
      archiveSignature: { source in
        events.append("archive-signature")
        return signatureValid && source.byteCount() == archive.byteCount()
      },
      memberDigest: { source, offset, size, expected in
        events.append("member-digest")
        return digestOfMember(source, offset: offset, size: size, expected: expected)
      })
  }
}

@Test func bootSetConfigurationIsAuthenticatedBeforeItIsInterpreted() {
  let text = #"{"flags":["debug"],"kernelOptions":[2],"securityVersion":7,"slot":"B"}"#
  let archive = bootSetArchive(configuration: Array(text.utf8))
  var scratch = Array(repeating: UInt8(0xaa), count: 4096)
  var events: [String] = []
  let result = authenticate(archive, scratch: &scratch, events: &events)

  #expect(result == .authenticated(BootConfiguration(
    slot: 1, flags: debugImageBootFlag, kernelOptions: 4, securityVersion: 7)))
  #expect(events == ["archive-signature", "member-digest"])

  guard case .authenticated(let configuration) = result else {
    Issue.record("expected authenticated boot configuration")
    return
  }
  #expect(admitBootConfiguration(configuration, selection: .slot(.b), securityFloor: 7) == .normal(.b))
  #expect(admitBootConfiguration(configuration, selection: .slot(.a), securityFloor: 7) == .slotMismatch)
  #expect(admitBootConfiguration(configuration, selection: .slot(.b), securityFloor: 8) == .rollback)
}

@Test func bootSetConfigurationRefusesDebugOnlyOptionsWithoutDebugFlag() {
  let text = #"{"flags":[],"kernelOptions":[2],"securityVersion":7,"slot":"B"}"#
  let archive = bootSetArchive(configuration: Array(text.utf8))
  var scratch = Array(repeating: UInt8(0), count: 4096)
  var events: [String] = []
  #expect(authenticate(archive, scratch: &scratch, events: &events)
    == .refused(.debugOnlyKernelOptionsOnNonDebugImage))
  #expect(events == ["archive-signature", "member-digest"])
}

@Test func bootSetConfigurationFailureCannotReachMemberDigestOrParser() {
  let text = #"{"flags":[],"kernelOptions":[],"securityVersion":1,"slot":"A"}"#
  let archive = bootSetArchive(configuration: Array(text.utf8))
  var scratch = Array(repeating: UInt8(0), count: 4096)
  var events: [String] = []
  #expect(authenticate(
    archive, scratch: &scratch, events: &events, signatureValid: false)
    == .refused(.archiveSignatureInvalid))
  #expect(events == ["archive-signature"])
}

@Test func bootSetConfigurationRequiresExactMemberDigest() {
  let text = #"{"flags":[],"kernelOptions":[],"securityVersion":1,"slot":"A"}"#
  var archive = bootSetArchive(configuration: Array(text.utf8))
  archive.set(24, value: archive.byteAt(24) ^ 1)
  var scratch = Array(repeating: UInt8(0), count: 4096)
  var events: [String] = []
  #expect(authenticate(archive, scratch: &scratch, events: &events)
    == .refused(.configurationDigestInvalid))
  #expect(events == ["archive-signature", "member-digest"])
}

@Test func bootSetConfigurationRejectsMalformedCompressedAndMissingMembers() {
  let validText = #"{"flags":[],"kernelOptions":[],"securityVersion":1,"slot":"A"}"#
  var scratch = Array(repeating: UInt8(0), count: 4096)
  var events: [String] = []

  let malformed = bootSetArchive(configuration: Array((validText + " ").utf8))
  #expect(authenticate(malformed, scratch: &scratch, events: &events)
    == .refused(.malformedConfiguration))

  events = []
  let compressed = bootSetArchive(configuration: Array(validText.utf8), compressed: true)
  #expect(authenticate(compressed, scratch: &scratch, events: &events)
    == .refused(.compressedConfiguration))
  #expect(events == ["archive-signature"])

  events = []
  let missing = bootSetArchive(
    configuration: Array(validText.utf8), memberName: "other.json")
  #expect(authenticate(missing, scratch: &scratch, events: &events)
    == .refused(.missingConfiguration))
  #expect(events == ["archive-signature"])
}

@Test func bootSetConfigurationRequiresPrivateBoundedScratch() {
  let text = #"{"flags":[],"kernelOptions":[],"securityVersion":1,"slot":"A"}"#
  let archive = bootSetArchive(configuration: Array(text.utf8))
  var scratch = Array(repeating: UInt8(0), count: 4095)
  var events: [String] = []
  #expect(authenticate(archive, scratch: &scratch, events: &events)
    == .refused(.scratchUnavailable))
  #expect(events == ["archive-signature"])
}
