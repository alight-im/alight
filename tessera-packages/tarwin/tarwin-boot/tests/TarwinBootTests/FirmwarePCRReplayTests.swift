@testable import TarwinBoot
import Testing

@available(macOS 26, *)
private func inline32(_ bytes: [UInt8]) -> InlineArray<32, UInt8> {
  var result = InlineArray<32, UInt8>(repeating: 0)
  for i in 0..<32 { result[i] = bytes[i] }
  return result
}

@available(macOS 26, *)
private func bytes(_ value: borrowing InlineArray<32, UInt8>) -> [UInt8] {
  var result: [UInt8] = []
  result.reserveCapacity(32)
  for i in 0..<32 { result.append(value[i]) }
  return result
}

private func le(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func firmwareLog(_ records: [UInt8]) -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + le(0) + [0, 2, 0, 2] + le(1)
    + [11, 0, 32, 0, 0]
  return le(0) + le(3) + [UInt8](repeating: 0, count: 20) + le(UInt32(spec.count)) + spec + records
}

private func logEvent(_ pcr: UInt32, _ label: String, _ digest: UInt8, type: UInt32 = 13) -> [UInt8]
{
  le(pcr) + le(type) + le(1) + [11, 0] + [UInt8](repeating: digest, count: 32)
    + le(UInt32(label.utf8.count)) + label.utf8
}

@available(macOS 26, *)
@Test func sha256MatchesStandardVectors() {
  let emptyExpect: [UInt8] = [
    0xe3, 0xb0, 0xc4, 0x42, 0x98, 0xfc, 0x1c, 0x14,
    0x9a, 0xfb, 0xf4, 0xc8, 0x99, 0x6f, 0xb9, 0x24,
    0x27, 0xae, 0x41, 0xe4, 0x64, 0x9b, 0x93, 0x4c,
    0xa4, 0x95, 0x99, 0x1b, 0x78, 0x52, 0xb8, 0x55,
  ]
  let abcExpect: [UInt8] = [
    0xba, 0x78, 0x16, 0xbf, 0x8f, 0x01, 0xcf, 0xea,
    0x41, 0x41, 0x40, 0xde, 0x5d, 0xae, 0x22, 0x23,
    0xb0, 0x03, 0x61, 0xa3, 0x96, 0x17, 0x7a, 0x9c,
    0xb4, 0x10, 0xff, 0x61, 0xf2, 0x00, 0x15, 0xad,
  ]
  [UInt8]().withUnsafeBytes { #expect(bytes(firmwareSHA256($0)) == emptyExpect) }
  Array("abc".utf8).withUnsafeBytes { #expect(bytes(firmwareSHA256($0)) == abcExpect) }
}

@available(macOS 26, *)
@Test func firmwarePCRReplayRequiresOrderedMeasurementsAndSuccessfulExit() throws {
  let archive = logEvent(8, "Tarwin boot set", 1)
  let configuration = logEvent(9, "Tarwin boot configuration", 2)
  let exit = logEvent(5, "Exit Boot Services Returned with Success", 3, type: 0x8000_0007)
  let unrelated = logEvent(5, "firmware", 4)
  let note = logEvent(9, "not extended", 5, type: 3)
  let archiveDigest = inline32([UInt8](repeating: 1, count: 32))
  let configurationDigest = inline32([UInt8](repeating: 2, count: 32))

  func replay(_ records: [UInt8], archiveByte: UInt8 = 1, configurationByte: UInt8 = 2)
    -> (archive: InlineArray<32, UInt8>, configuration: InlineArray<32, UInt8>)?
  {
    firmwareLog(records).withUnsafeBytes {
      replayColdFirmwarePCRs(
        $0, archive: inline32([UInt8](repeating: archiveByte, count: 32)),
        configuration: inline32([UInt8](repeating: configurationByte, count: 32)),
        dedicatedBanks: true)
    }
  }

  let zero = inline32([UInt8](repeating: 0, count: 32))
  let expectedArchive = extendSHA256PCR(previous: zero, event: archiveDigest)
  let expectedConfiguration = extendSHA256PCR(previous: zero, event: configurationDigest)
  let valid = try #require(replay(unrelated + archive + note + configuration + exit))
  #expect(bytes(valid.archive) == bytes(expectedArchive))
  #expect(bytes(valid.configuration) == bytes(expectedConfiguration))

  #expect(replay(archive + configuration) == nil)
  #expect(replay(configuration + archive + exit) == nil)
  #expect(replay(archive + archive + configuration + exit) == nil)
  #expect(replay(archive + configuration + configuration + exit) == nil)
  #expect(replay(archive + configuration + exit + exit) == nil)
  #expect(replay(archive + configuration + logEvent(4, "Exit Boot Services Returned with Success", 3, type: 0x8000_0007)) == nil)
  #expect(replay(archive + configuration + logEvent(5, "Exit Boot Services Returned with Success", 3)) == nil)
  #expect(replay(archive + configuration + exit + logEvent(10, "other", 0)) == nil)
  #expect(replay(archive + configuration + exit, archiveByte: 7) == nil)
  #expect(replay(archive + configuration + exit, configurationByte: 7) == nil)
  let matchingArchive = try #require(
    replay(logEvent(8, "Tarwin boot set", 7) + configuration + exit, archiveByte: 7))
  let seven = inline32([UInt8](repeating: 7, count: 32))
  #expect(bytes(matchingArchive.archive) == bytes(extendSHA256PCR(previous: zero, event: seven)))
  #expect(replay(archive + configuration.dropLast() + exit) == nil)
  #expect(replay(logEvent(8, "firmware", 4) + archive + configuration + exit) == nil)
  #expect(replay(archive + logEvent(9, "firmware", 4) + configuration + exit) == nil)
}

@available(macOS 26, *)
@Test func replaySnapshotAndSoftRebootPCRsFromCompleteLog() throws {
  let initial = inline32([UInt8](repeating: 7, count: 32))
  let snapshot = inline32([UInt8](repeating: 11, count: 32))
  let reboot = inline32([UInt8](repeating: 12, count: 32))
  let records = logEvent(11, "snapshot", 11) + logEvent(11, "no action", 99, type: 3)
    + logEvent(12, "new set", 12) + logEvent(11, "next snapshot", 11)
  let log = firmwareLog(records)
  try log.withUnsafeBytes { buffer in
    let snapshotPCR = try #require(replayMeasuredPCR(buffer, index: 11, initial: initial))
    let first = extendSHA256PCR(previous: initial, event: snapshot)
    #expect(bytes(snapshotPCR) == bytes(extendSHA256PCR(previous: first, event: snapshot)))
    let rebootPCR = try #require(replayMeasuredPCR(buffer, index: 12, initial: initial))
    #expect(bytes(rebootPCR) == bytes(extendSHA256PCR(previous: initial, event: reboot)))
    #expect(replayMeasuredPCR(buffer, index: 7, initial: initial) == nil)
    #expect(replayMeasuredPCR(buffer, index: 13, initial: initial) == nil)
    #expect(replayMeasuredPCR(.init(rebasing: buffer.dropLast()), index: 11, initial: initial) == nil)
  }
}
