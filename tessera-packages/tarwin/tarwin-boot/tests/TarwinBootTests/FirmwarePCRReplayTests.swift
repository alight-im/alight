@testable import TarwinBoot
import Foundation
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
  Array("abc".utf8).withUnsafeBytes {
    #expect(bytes(firmwareSHA256($0)) == abcExpect)
    #expect(bootMeasurementSHA256($0).map(bytes) == abcExpect)
  }
  [UInt8]().withUnsafeBytes { #expect(bootMeasurementSHA256($0) == nil) }
}

@available(macOS 26, *)
@Test func sha256HandlesBlockBoundariesAndLargeBootSets() {
  let vectors: [(Int, String)] = [
    (55, "463eb28e72f82e0a96c0a4cc53690c571281131f672aa229e0d45ae59b598b59"),
    (56, "da2ae4d6b36748f2a318f23e7ab1dfdf45acdc9d049bd80e59de82a60895f562"),
    (63, "29af2686fd53374a36b0846694cc342177e428d1647515f078784d69cdb9e488"),
    (64, "fdeab9acf3710362bd2658cdc9a29e8f9c757fcf9811603a8c447cd1d9151108"),
    (65, "4bfd2c8b6f1eec7a2afeb48b934ee4b2694182027e6d0fc075074f2fabb31781"),
    (1000, "4e4c294b331f7a2099a379bec34b9f9fc03dc46ab465d998f4d683da53487e6d"),
    (1 << 20, "631b84027d6b9e52b539c4e8373622d23032dfadc64d60af87339c9037e4f769"),
  ]
  for (length, expected) in vectors {
    let input = (0..<length).map { UInt8($0 % 251) }
    let digest = input.withUnsafeBytes { firmwareSHA256($0) }
    let actual = (0..<32).map { String(format: "%02x", digest[$0]) }.joined()
    #expect(actual == expected, "SHA-256 input length \(length)")
  }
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

@available(macOS 26, *)
@Test func processExpectationUsesExactImageAndCompletePCR10Log() throws {
  let image = Array("abc".utf8)
  let log = firmwareLog(logEvent(10, "previous process", 3) + logEvent(11, "snapshot", 4))
  let initial = inline32([UInt8](repeating: 0, count: 32))
  let imageDigest = inline32([
    0xba,0x78,0x16,0xbf,0x8f,0x01,0xcf,0xea,0x41,0x41,0x40,0xde,0x5d,0xae,0x22,0x23,
    0xb0,0x03,0x61,0xa3,0x96,0x17,0x7a,0x9c,0xb4,0x10,0xff,0x61,0xf2,0x00,0x15,0xad,
  ])
  let before = extendSHA256PCR(previous: initial, event: inline32([UInt8](repeating: 3, count: 32)))
  let after = extendSHA256PCR(previous: before, event: imageDigest)
  try image.withUnsafeBytes { input in
    try log.withUnsafeBytes { events in
      let result = try #require(processMeasurementExpectation(image: input, log: events, initialPCR: initial))
      #expect(bytes(result.image) == bytes(imageDigest))
      #expect(bytes(result.before) == bytes(before))
      #expect(bytes(result.after) == bytes(after))
      #expect(processMeasurementExpectation(
        image: input, log: .init(rebasing: events.dropLast()), initialPCR: initial) == nil)
      #expect(processMeasurementExpectation(
        image: .init(start: nil, count: 0), log: events, initialPCR: initial) == nil)
      let wrapping = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: 8)
      #expect(processMeasurementExpectation(image: wrapping, log: events, initialPCR: initial) == nil)
    }
  }
}

@available(macOS 26, *)
@Test func processExpectationAcceptsImagesLargerThanEightMiB() throws {
  let image = [UInt8](repeating: 0x61, count: (8 << 20) + 1)
  let log = firmwareLog([])
  let expected = "c92697f4cc3b569dff3d484285d22487e523d4b439ae7c9a6747dc258e35b275"
  try image.withUnsafeBytes { input in
    try log.withUnsafeBytes { events in
      let result = try #require(processMeasurementExpectation(
        image: input, log: events, initialPCR: .init(repeating: 0)))
      let digest = (0..<32).map { String(format: "%02x", result.image[$0]) }.joined()
      #expect(digest == expected)
    }
  }
}

private func logEvent(_ pcr: UInt32, _ label: String, digest: [UInt8], type: UInt32 = 13) -> [UInt8]
{
  le(pcr) + le(type) + le(1) + [11, 0] + digest + le(UInt32(label.utf8.count)) + label.utf8
}

@available(macOS 26, *)
@Test func aLogRecordsTheBootSetOnlyWithItsDigestOnceAndInOrder() {
  let bootSet = (0..<5000).map { UInt8($0 % 239) }
  let digest = bootSet.withUnsafeBytes { bytes(firmwareSHA256($0)) }
  let archive = logEvent(8, "Tarwin boot set", digest: digest)
  let configuration = logEvent(9, "Tarwin boot configuration", 2)
  let firmware = logEvent(4, "firmware", 7)

  func recorded(_ records: [UInt8], set: [UInt8]? = nil) -> Bool {
    firmwareLog(records).withUnsafeBytes { log in
      (set ?? bootSet).withUnsafeBytes { eventLogRecordsBootSet(log, bootSet: $0) }
    }
  }
  #expect(recorded(firmware + archive + configuration))
  #expect(recorded(archive + firmware + configuration + firmware))

  // Another boot set in memory than the one measured.
  var other = bootSet
  other[4999] ^= 1
  #expect(!recorded(archive + configuration, set: other))
  // Missing, repeated, reordered, on another register, or not extended.
  #expect(!recorded(firmware))
  #expect(!recorded(archive))
  #expect(!recorded(configuration))
  #expect(!recorded(configuration + archive))
  #expect(!recorded(archive + archive + configuration))
  #expect(!recorded(archive + configuration + configuration))
  #expect(!recorded(logEvent(9, "Tarwin boot set", digest: digest) + configuration))
  #expect(!recorded(logEvent(8, "Tarwin boot set", digest: digest, type: 3) + configuration))
  // A log that does not walk to its end.
  #expect(!recorded(archive + configuration + [0, 0, 0]))
  #expect(!recorded(Array((archive + configuration).dropLast())))
}

@available(macOS 26, *)
@Test func bootSetRecordBenchmark() {
  // The check costs one SHA-256 pass over the boot set plus one walk of the
  // log; both are linear and run once per boot.
  let bootSet = (0..<(8 << 20)).map { UInt8(truncatingIfNeeded: $0 &* 31) }
  let digest = bootSet.withUnsafeBytes { bytes(firmwareSHA256($0)) }
  var records: [UInt8] = []
  for index in 0..<400 { records += logEvent(UInt32(index % 8), "firmware event", 9) }
  let log = firmwareLog(
    records + logEvent(8, "Tarwin boot set", digest: digest)
      + logEvent(9, "Tarwin boot configuration", 2))
  let clock = ContinuousClock()
  var held = true
  let elapsed = clock.measure {
    log.withUnsafeBytes { log in
      bootSet.withUnsafeBytes { held = held && eventLogRecordsBootSet(log, bootSet: $0) }
    }
  }
  #expect(held)
  print("boot set record check, 8 MiB set and 402 events: \(elapsed)")
}

@available(macOS 26, *)
private func developerModeStatement() -> (label: String, digest: [UInt8]) {
  let label = String(describing: developerModeMeasurementLabel)
  let digest = Array(label.utf8).withUnsafeBytes { bytes(firmwareSHA256($0)) }
  return (label, digest)
}

@available(macOS 26, *)
@Test func aLogStatesDeveloperModeOnlyOnceBehindTheConfigurationOnPCR9() {
  let (label, digest) = developerModeStatement()
  #expect(developerModeMeasurementDigest().map(bytes) == digest)
  let archive = logEvent(8, "Tarwin boot set", 1)
  let configuration = logEvent(9, "Tarwin boot configuration", 2)
  let statement = logEvent(9, label, digest: digest)
  let firmware = logEvent(4, "firmware", 7)

  func mode(_ records: [UInt8]) -> Bool? {
    firmwareLog(records).withUnsafeBytes { eventLogDeveloperMode($0) }
  }
  #expect(mode(firmware + archive + configuration) == false)
  #expect(mode(archive + configuration + statement) == true)
  #expect(mode(archive + configuration + firmware + statement + firmware) == nil)
  // Twice, ahead of the configuration, on another register, not extended,
  // with another digest, or in a log that does not walk to its end.
  #expect(mode(archive + configuration + statement + statement) == nil)
  #expect(mode(archive + statement + configuration) == nil)
  #expect(mode(archive + configuration + logEvent(8, label, digest: digest)) == nil)
  #expect(mode(archive + configuration + logEvent(9, label, digest: digest, type: 3)) == nil)
  #expect(mode(archive + configuration + logEvent(9, label, 5)) == nil)
  #expect(mode(Array((archive + configuration + statement).dropLast())) == nil)
}

@available(macOS 26, *)
@Test func developerModeChangesTheReplayedConfigurationRegister() throws {
  let (label, digest) = developerModeStatement()
  let archive = logEvent(8, "Tarwin boot set", 1)
  let configuration = logEvent(9, "Tarwin boot configuration", 2)
  let statement = logEvent(9, label, digest: digest)
  let exit = logEvent(5, "Exit Boot Services Returned with Success", 3, type: 0x8000_0007)

  func replay(_ records: [UInt8])
    -> (archive: InlineArray<32, UInt8>, configuration: InlineArray<32, UInt8>)?
  {
    firmwareLog(records).withUnsafeBytes {
      replayColdFirmwarePCRs(
        $0, archive: inline32([UInt8](repeating: 1, count: 32)),
        configuration: inline32([UInt8](repeating: 2, count: 32)), dedicatedBanks: true)
    }
  }
  let plain = try #require(replay(archive + configuration + exit))
  let developer = try #require(replay(archive + configuration + statement + exit))
  // Same boot set, same PCR 8; PCR 9 is the plain value extended once more.
  #expect(bytes(developer.archive) == bytes(plain.archive))
  #expect(
    bytes(developer.configuration)
      == bytes(extendSHA256PCR(previous: plain.configuration, event: inline32(digest))))
  #expect(bytes(developer.configuration) != bytes(plain.configuration))

  #expect(replay(archive + configuration + statement + statement + exit) == nil)
  #expect(replay(archive + statement + configuration + exit) == nil)
  #expect(replay(archive + configuration + exit + statement) == nil)
  #expect(
    replay(archive + configuration + logEvent(4, "firmware", 7) + statement + exit) == nil)
  #expect(replay(archive + configuration + logEvent(9, label, 5) + exit) == nil)
  #expect(replay(archive + configuration + logEvent(8, label, digest: digest) + exit) == nil)
}

@available(macOS 26, *)
@Test func developerModeRecordBenchmark() {
  let (label, digest) = developerModeStatement()
  var records: [UInt8] = []
  for index in 0..<4000 { records += logEvent(UInt32(index % 8), "firmware event", 9) }
  let log = firmwareLog(
    records + logEvent(9, "Tarwin boot configuration", 2) + logEvent(9, label, digest: digest))
  let clock = ContinuousClock()
  var found: Bool? = nil
  let elapsed = clock.measure {
    log.withUnsafeBytes { found = eventLogDeveloperMode($0) }
  }
  #expect(found == true)
  print("developer mode record check, 4002 events: \(elapsed)")
}
