import TarwinBoot
import Testing
import KCore

@testable import TVMM

private func be(_ value: UInt64, _ width: Int) -> [UInt8] {
  (0..<width).map { UInt8(truncatingIfNeeded: value >> (8 * (width - 1 - $0))) }
}

private func command(_ tag: UInt16, _ code: UInt32, _ body: [UInt8]) -> [UInt8] {
  be(UInt64(tag), 2) + be(UInt64(body.count + 10), 4) + be(UInt64(code), 4) + body
}

private func word(_ bytes: [UInt8], _ at: Int, _ width: Int) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<width { value = value << 8 | UInt64(bytes[at + i]) }
  return value
}

private final class TPMEntropy: VirtualTPMEntropySource {
  var bytes: [UInt8]
  var calls: [Int] = []
  init(_ bytes: [UInt8]) { self.bytes = bytes }
  func randomBytes(_ count: Int) -> [UInt8]? {
    calls.append(count)
    guard bytes.count >= count else { return nil }
    let selected = Array(bytes.prefix(count))
    bytes.removeFirst(count)
    return selected
  }
}

private func tpmFixture(
  entropy: TPMEntropy = TPMEntropy(Array(0..<64)), indexes: [VirtualTPMNVIndex] = []
) -> VirtualTPM? {
  VirtualTPM(entropy: entropy, platformAuthorization: [9, 8, 7], indexes: indexes)
}

private func startupClear() -> [UInt8] { command(0x8001, 0x144, [0, 0]) }

private func extendPcrCommand(_ index: UInt8, digest: [UInt8]) -> [UInt8] {
  command(
    0x8002, 0x182,
    [0, 0, 0, index]
      + [0, 0, 0, 9, 0x40, 0, 0, 0x09, 0, 0, 0, 0, 0]
      + [0, 0, 0, 1, 0, 0x0b] + digest)
}

@Test func tpmSHA256MatchesStandardVectors() {
  #expect(TPM2SHA256.hash([]).map { String(format: "%02x", $0) }.joined() == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
  #expect(TPM2SHA256.hash(Array("abc".utf8)).map { String(format: "%02x", $0) }.joined() == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  let boundaryCases: [(Int, String)] = [
    (55, "463eb28e72f82e0a96c0a4cc53690c571281131f672aa229e0d45ae59b598b59"),
    (56, "da2ae4d6b36748f2a318f23e7ab1dfdf45acdc9d049bd80e59de82a60895f562"),
    (57, "2fe741af801cc238602ac0ec6a7b0c3a8a87c7fc7d7f02a3fe03d1c12eac4d8f"),
    (64, "fdeab9acf3710362bd2658cdc9a29e8f9c757fcf9811603a8c447cd1d9151108"),
    (65, "4bfd2c8b6f1eec7a2afeb48b934ee4b2694182027e6d0fc075074f2fabb31781"),
    (1000, "4e4c294b331f7a2099a379bec34b9f9fc03dc46ab465d998f4d683da53487e6d"),
  ]
  for (count, expected) in boundaryCases {
    let bytes = (0..<count).map { UInt8($0 % 251) }
    #expect(TPM2SHA256.hash(bytes).map { String(format: "%02x", $0) }.joined() == expected)
  }
}

@Test func tpmStartupPCRExtendAndReadUseExactSHA256Bank() throws {
  let entropy = TPMEntropy(Array(0..<64))
  var tpm = try #require(tpmFixture(entropy: entropy))
  #expect(word(tpm.execute(command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3, 0, 1, 0])), 6, 4) == 0x100)
  let started = tpm.execute(startupClear())
  #expect(started == [128, 1, 0, 0, 0, 10, 0, 0, 0, 0])
  #expect(word(tpm.execute(startupClear()), 6, 4) == 0x100)

  let digest = Array(0..<32).map(UInt8.init)
  let extendCommand =
    [128, 2, 0, 0, 0, 65, 0, 0, 1, 130, 0, 0, 0, 8, 0, 0, 0, 9, 64, 0, 0, 9, 0, 0, 0, 0, 0]
    + [0, 0, 0, 1, 0, 11] + digest
  let extended = tpm.execute(extendCommand)
  #expect(extended.count == 19)
  #expect(word(extended, 6, 4) == 0)
  #expect(word(extended, 10, 4) == 0)
  #expect(Array(extended[14...]) == [0, 0, 1, 0, 0])

  let read = tpm.execute(command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3, 0, 1, 0]))
  #expect(read.count == 62)
  #expect(word(read, 6, 4) == 0)
  #expect(Array(read[14..<30]) == [0, 0, 0, 1, 0, 11, 3, 0, 1, 0, 0, 0, 0, 1, 0, 32])
  #expect(Array(read[30..<62]).map { String(format: "%02x", $0) }.joined() == "bb2275c49f28ad52cae6d55e34a974a58c7a3ba26f976e8ecbbe7a536918dc73")
}

@Test func tpmEntropyIsExactlyHostSuppliedAndNeverSynthesized() throws {
  let entropy = TPMEntropy(Array(0xaa..<0xaa + 40).map(UInt8.init))
  var tpm = try #require(tpmFixture(entropy: entropy))
  _ = tpm.execute(startupClear())
  let response = tpm.execute(command(0x8001, 0x17b, [0, 32]))
  #expect(response.count == 44)
  #expect(word(response, 10, 2) == 32)
  #expect(Array(response[12..<44]) == Array(0xaa..<0xaa + 32).map(UInt8.init))
  #expect(entropy.calls == [32])

  let failing = TPMEntropy([])
  var starved = try #require(tpmFixture(entropy: failing))
  _ = starved.execute(startupClear())
  let failure = starved.execute(command(0x8001, 0x17b, [0, 8]))
  #expect(word(failure, 6, 4) == 0x101)
  #expect(failing.calls == [8])
}

private func passwordArea(_ password: [UInt8]) -> [UInt8] {
  be(UInt64(9 + password.count), 4) + [64, 0, 0, 9, 0, 0, 0] + be(UInt64(password.count), 2)
    + password
}

@Test func tpmNVCounterPublicReadAndIncrementMatchBootWire() throws {
  let index = VirtualTPMNVIndex(
    index: 0x0100_0010, attributes: 0x6204_0011,
    data: [0, 0, 0, 0, 0, 0, 0, 7], authorization: [])!
  var tpm = try #require(tpmFixture(indexes: [index]))
  _ = tpm.execute(startupClear())

  let publicReply = tpm.execute(command(0x8001, 0x169, be(0x0100_0010, 4)))
  #expect(publicReply.count == 62)
  #expect(word(publicReply, 6, 4) == 0)
  #expect(word(publicReply, 10, 2) == 14)
  #expect(word(publicReply, 12, 4) == 0x0100_0010)
  #expect(word(publicReply, 16, 2) == 0x000b)
  #expect(word(publicReply, 18, 4) == 0x6204_0011)
  #expect(word(publicReply, 24, 2) == 8)
  #expect(word(publicReply, 26, 2) == 34)
  #expect(word(publicReply, 28, 2) == 0x000b)

  let auth = passwordArea([])
  let readCommand = command(
    0x8002, 0x14e,
    be(0x0100_0010, 4) + be(0x0100_0010, 4) + auth + [0, 8, 0, 0])
  let read = tpm.execute(readCommand)
  #expect(read.count == 29)
  #expect(word(read, 10, 4) == 10)
  #expect(word(read, 14, 2) == 8)
  #expect(Array(read[16..<24]) == [0, 0, 0, 0, 0, 0, 0, 7])
  #expect(Array(read[24...]) == [0, 0, 1, 0, 0])

  let platformAuth = passwordArea([9, 8, 7])
  let incrementCommand = command(
    0x8002, 0x134, be(UInt64(VirtualTPM.platformHandle), 4) + be(0x0100_0010, 4) + platformAuth)
  let increment = tpm.execute(incrementCommand)
  #expect(increment.count == 19 && word(increment, 6, 4) == 0)
  let after = tpm.execute(readCommand)
  #expect(Array(after[16..<24]) == [0, 0, 0, 0, 0, 0, 0, 8])
}

@Test func tpmRejectsUnsupportedCommandsAndMalformedPCRDigestsWithoutEffects() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(command(0x8001, 0x9999, [])), 6, 4) == 0x143)

  let malformedExtend =
    [128, 2, 0, 0, 0, 65, 0, 0, 1, 130, 0, 0, 0, 8, 0, 0, 0, 9, 64, 0, 0, 9, 0, 0, 0, 0, 0]
    + [0, 0, 0, 1, 0, 4] + [UInt8](repeating: 0, count: 32)
  #expect(word(tpm.execute(malformedExtend), 6, 4) != 0)
  let read = tpm.execute(command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3, 0, 1, 0]))
  #expect(Array(read[30..<62]) == [UInt8](repeating: 0, count: 32))
}

private func fifoTransact(_ fifo: inout VirtualTPMFIFO, _ packet: [UInt8]) -> [UInt8] {
  #expect(fifo.readByte(0) & 0x80 != 0)
  fifo.writeByte(0, 0x02)
  #expect(fifo.readByte(0) & 0xa0 == 0xa0)
  fifo.writeByte(0x18, 0x40)
  #expect(fifo.readByte(0x18) & 0xc8 == 0xc8)
  for byte in packet { fifo.writeByte(0x24, byte) }
  #expect(fifo.readByte(0x18) & 0x88 == 0x80)
  fifo.writeByte(0x18, 0x20)
  #expect(fifo.readByte(0x18) & 0x90 == 0x90)
  var response: [UInt8] = []
  for _ in 0..<10 { response.append(fifo.readByte(0x24)) }
  let size = response[2..<6].reduce(0) { ($0 << 8) | Int($1) }
  for _ in 10..<size { response.append(fifo.readByte(0x24)) }
  #expect(fifo.readByte(0x18) & 0x90 == 0x80)
  fifo.writeByte(0x18, 0x40)
  fifo.writeByte(0, 0x20)
  #expect(fifo.readByte(0) & 0xa0 == 0x80)
  return response
}

@Test func tpmFIFOExecutesThroughTheTISStateMachine() throws {
  let entropy = TPMEntropy(Array(0..<64))
  let core = try #require(tpmFixture(entropy: entropy))
  var fifo = VirtualTPMFIFO(tpm: core)
  #expect(fifo.readByte(0xf00) == 0x4d)
  #expect(fifo.readByte(0xf03) == 0x54)
  let startup = fifoTransact(&fifo, startupClear())
  #expect(startup == [128, 1, 0, 0, 0, 10, 0, 0, 0, 0])
  let random = fifoTransact(&fifo, command(0x8001, 0x17b, [0, 4]))
  #expect(random.count == 16)
  #expect(Array(random[12..<16]) == [0, 1, 2, 3])
}

private struct TPMTestBytes: ByteBuffer {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
}

private struct TPMFIFOAdapter: TPMFIFORegisters {
  var device: VirtualTPMFIFO
  mutating func access() -> UInt8 { device.readByte(0) }
  mutating func setAccess(_ value: UInt8) { device.writeByte(0, value) }
  mutating func status() -> UInt32 {
    var value: UInt32 = 0
    for i in 0..<4 { value |= UInt32(device.readByte(0x18 + UInt16(i))) << UInt32(8 * i) }
    return value
  }
  mutating func setStatus(_ value: UInt8) { device.writeByte(0x18, value) }
  mutating func receive() -> UInt8 { device.readByte(0x24) }
  mutating func send(_ value: UInt8) { device.writeByte(0x24, value) }
}

@Test func tpmFIFOInteroperatesWithTarwinMeasuredBootClient() throws {
  let entropy = TPMEntropy(Array(0..<64))
  let core = try #require(tpmFixture(entropy: entropy))
  var scratch = [UInt8](repeating: 0, count: 4096)
  try scratch.withUnsafeMutableBytes { raw in
    var port = try #require(
      TPMFIFO(registers: TPMFIFOAdapter(device: VirtualTPMFIFO(tpm: core)), scratch: raw, pollLimit: 512))
    for (i, byte) in startupClear().enumerated() { port.putByte(UInt64(i), value: byte) }
    #expect(port.submit(12) == 10)

    let digest = TPMTestBytes(bytes: Array(0..<32).map(UInt8.init))
    #expect(encodePcrExtend(8, digest: digest, command: &port) == 65)
    #expect(port.submit(65) == 19)
    let reply = TPMTestBytes(bytes: (0..<19).map { port.byteAt(UInt64($0)) })
    #expect(pcrExtendSucceeded(reply))

    let readCommand: [UInt8] = [128, 1, 0, 0, 0, 20, 0, 0, 1, 126, 0, 0, 0, 1, 0, 11, 3, 0, 1, 0]
    for (i, byte) in readCommand.enumerated() { port.putByte(UInt64(i), value: byte) }
    #expect(port.submit(20) == 62)
    let observed = (0..<32).map { String(format: "%02x", port.byteAt(UInt64(30 + $0))) }.joined()
    #expect(observed == "bb2275c49f28ad52cae6d55e34a974a58c7a3ba26f976e8ecbbe7a536918dc73")
  }
}

@Test func tpmFIFOInteroperatesWithSecurityFloorClient() throws {
  let index = VirtualTPMNVIndex(
    index: 0x0100_0010, attributes: 0x6204_0011,
    data: [0, 0, 0, 0, 0, 0, 0, 7], authorization: [])!
  let entropy = TPMEntropy(Array(0..<64))
  let core = try #require(tpmFixture(entropy: entropy, indexes: [index]))
  var scratch = [UInt8](repeating: 0, count: 4096)
  try scratch.withUnsafeMutableBytes { raw in
    var port = try #require(
      TPMFIFO(registers: TPMFIFOAdapter(device: VirtualTPMFIFO(tpm: core)), scratch: raw, pollLimit: 512))
    for (i, byte) in startupClear().enumerated() { port.putByte(UInt64(i), value: byte) }
    #expect(port.submit(12) == 10)

    let nameBytes = Array([
      0x98, 0x44, 0x80, 0xe3, 0xad, 0xbb, 0x82, 0x3a,
      0xf4, 0x4f, 0x92, 0xaf, 0xc2, 0xef, 0x88, 0x75,
      0x06, 0x1d, 0xb7, 0xb2, 0xd4, 0xbc, 0x08, 0x39,
      0x8b, 0x2a, 0xa2, 0x6f, 0xbb, 0x5d, 0x14, 0x06,
    ].map(UInt8.init))
    let authorization: [UInt8] = [9, 8, 7]
    nameBytes.withUnsafeBytes { name in
      authorization.withUnsafeBytes { password in
        #expect(readTPMSecurityFloor(&port, index: 0x0100_0010, name: name) == 7)
        #expect(
          advanceTPMSecurityFloor(
            &port, index: 0x0100_0010, name: name, platformAuthorization: password,
            confirmedVersion: 9, incrementBudget: 3))
        #expect(readTPMSecurityFloor(&port, index: 0x0100_0010, name: name) == 9)
      }
    }
  }
}


/// TPM2_PCR_Event follows the reference TPM contract: the TPM itself hashes
/// the event bytes for its SHA-256 bank, returns that digest and extends the
/// selected resettable application PCR.
@Test func tpmPcrEventHashesEventAndExtendsItExactly() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let event = Array("measure this".utf8)
  let eventCommand = command(
    0x8002, 0x13c,
    be(23, 4) + passwordArea([]) + be(UInt64(event.count), 2) + event)
  let response = tpm.execute(eventCommand)
  #expect(word(response, 6, 4) == 0)
  let eventDigest = TPM2SHA256.hash(event)
  #expect(word(response, 14, 4) == 1)
  #expect(word(response, 18, 2) == 0x000b)
  #expect(Array(response[20..<52]) == eventDigest)
  #expect(Array(response[20..<52]) != TPM2SHA256.hash([UInt8](repeating: 0, count: event.count)))

  let read = tpm.execute(command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3, 0, 0, 0x80]))
  #expect(word(read, 6, 4) == 0)
  #expect(Array(read[30..<62]) == TPM2SHA256.hash([UInt8](repeating: 0, count: 32) + eventDigest))
}

/// A NULL PCR handle makes TPM2_PCR_Event a hashing oracle without PCR
/// authority; malformed event data changes neither the PCR nor the
/// result into a partial event.
@Test func tpmPcrEventNullHandleHashesWithoutExtendingAndMalformedInputHasNoEffect() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let event: [UInt8] = [1, 2, 3, 4]
  let nullEvent = command(
    0x8002, 0x13c,
    be(0x4000_0007, 4) + passwordArea([]) + be(UInt64(event.count), 2) + event)
  let response = tpm.execute(nullEvent)
  #expect(word(response, 6, 4) == 0)
  #expect(Array(response[20..<52]) == TPM2SHA256.hash(event))

  let before = tpm.execute(command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3, 0, 0, 0x80]))
  let malformed = command(
    0x8002, 0x13c,
    be(23, 4) + passwordArea([]) + be(1025, 2) + [UInt8](repeating: 0, count: 1025))
  #expect(word(tpm.execute(malformed), 6, 4) != 0)
  let after = tpm.execute(command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3, 0, 0, 0x80]))
  #expect(Array(after[30..<62]) == Array(before[30..<62]))
}

/// TPM2_PCR_Reset clears exactly the PCRs the PC Client allocation exposes
/// to locality zero. Static RTM PCR 0 keeps its measurement history, while
/// debug PCR 16 and application PCR 23 return to zero.
@Test func tpmPcrResetHonoursLocalityZeroResetMatrix() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let digest = [UInt8](repeating: 0x77, count: 32)
  for pcr: UInt8 in [0, 16, 23] {
    #expect(word(tpm.execute(extendPcrCommand(pcr, digest: digest)), 6, 4) == 0)
  }
  func reset(_ pcr: UInt32) -> [UInt8] {
    tpm.execute(command(0x8002, 0x13d, be(UInt64(pcr), 4) + passwordArea([])))
  }
  #expect(word(reset(0), 6, 4) != 0)
  #expect(word(reset(16), 6, 4) == 0)
  #expect(word(reset(23), 6, 4) == 0)

  let selection: [UInt8] = [1, 0, 0x81]
  let read = tpm.execute(command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3] + selection))
  #expect(word(read, 6, 4) == 0)
  let extendedZero = TPM2SHA256.hash([UInt8](repeating: 0, count: 32) + digest)
  #expect(Array(read[30..<62]) == extendedZero)
  #expect(Array(read[64..<96]) == [UInt8](repeating: 0, count: 32))
  #expect(Array(read[98..<130]) == [UInt8](repeating: 0, count: 32))
}

/// TPM2_Hash is the TPM's SHA-256 oracle. Non-NULL hierarchy tickets use
/// that hierarchy's generated proof and the exact reference HMAC input;
/// generated-value input is unsafe and therefore receives the empty ticket.
@Test func tpmHashProducesSha256AndArchitecturalHashcheckTickets() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let data = Array("abc".utf8)
  func hash(_ data: [UInt8], hierarchy: UInt32) -> [UInt8] {
    tpm.execute(command(
      0x8001, 0x17d,
      be(UInt64(data.count), 2) + data + be(0x000b, 2) + be(UInt64(hierarchy), 4)))
  }
  let nullResponse = hash(data, hierarchy: 0x4000_0007)
  #expect(word(nullResponse, 6, 4) == 0)
  #expect(word(nullResponse, 10, 2) == 32)
  #expect(Array(nullResponse[12..<44]) == TPM2SHA256.hash(data))
  #expect(word(nullResponse, 44, 2) == 0x8024)
  #expect(word(nullResponse, 46, 4) == 0x4000_0007)
  #expect(word(nullResponse, 50, 2) == 0)

  // HMAC key 00..1f over TPM_ST_HASHCHECK || SHA256 || TPM2B_DIGEST(sha256("abc")),
  // independently pinned against RFC 2104 HMAC-SHA256.
  let platformResponse = hash(data, hierarchy: 0x4000_000c)
  #expect(word(platformResponse, 6, 4) == 0)
  #expect(word(platformResponse, 46, 4) == 0x4000_000c)
  #expect(word(platformResponse, 50, 2) == 32)
  #expect(Array(platformResponse[52..<84]).map { String(format: "%02x", $0) }.joined() == "a5d274adb36f06b03df6987d3991ffbf1f04adecfe84378a3121bbd63f07c144")

  let generated: [UInt8] = [0xff, 0x54, 0x43, 0x47, 0]
  let unsafeResponse = hash(generated, hierarchy: 0x4000_000c)
  #expect(word(unsafeResponse, 6, 4) == 0)
  #expect(word(unsafeResponse, 46, 4) == 0x4000_0007)
  #expect(word(unsafeResponse, 50, 2) == 0)

  var writer = StateWriter()
  tpm.encodeState(into: &writer)
  let freshEntropy = TPMEntropy((64..<128).map(UInt8.init))
  var restored = try #require(tpmFixture(entropy: freshEntropy))
  var reader = StateReader(writer.bytes)
  #expect(restored.restoreState(from: &reader) && reader.finished)
  let restoredResponse = restored.execute(command(
    0x8001, 0x17d,
    be(UInt64(data.count), 2) + data + be(0x000b, 2) + be(0x4000_000c, 4)))
  #expect(Array(restoredResponse[52..<84]) == Array(platformResponse[52..<84]))
  #expect(freshEntropy.calls.isEmpty)

  let invalidHierarchy = tpm.execute(command(
    0x8001, 0x17d,
    be(UInt64(data.count), 2) + data + be(0x000b, 2) + be(0x4000_0002, 4)))
  #expect(word(invalidHierarchy, 6, 4) != 0)
}

/// TPM2_GetTestResult reports the observable self-test state rather than
/// implying success before TPM2_SelfTest ran.
@Test func tpmGetTestResultFollowsSelfTestExecution() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let before = tpm.execute(command(0x8001, 0x17c, []))
  #expect(word(before, 6, 4) == 0)
  #expect(word(before, 10, 2) == 0)
  #expect(word(before, 12, 4) != 0)
  #expect(word(tpm.execute(command(0x8001, 0x143, [1])), 6, 4) == 0)
  let after = tpm.execute(command(0x8001, 0x17c, []))
  #expect(word(after, 6, 4) == 0)
  #expect(word(after, 10, 2) == 0)
  #expect(word(after, 12, 4) == 0)
}

@Test func tpmCapabilitiesExposeExactlyTheImplementedProfile() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  func capability(_ cap: UInt32, _ property: UInt32, _ count: UInt32) -> [UInt8] {
    tpm.execute(command(0x8001, 0x17a, be(UInt64(cap), 4) + be(UInt64(property), 4) + be(UInt64(count), 4)))
  }

  let fixedReply = capability(6, 0x100, 64)
  #expect(word(fixedReply, 6, 4) == 0)
  #expect(fixedReply[10] == 0 && word(fixedReply, 11, 4) == 6)
  let fixedCount = Int(word(fixedReply, 15, 4))
  #expect(fixedCount == 47)
  var fixed: [UInt64: UInt64] = [:]
  for i in 0..<fixedCount {
    fixed[word(fixedReply, 19 + i * 8, 4)] = word(fixedReply, 23 + i * 8, 4)
  }
  #expect(fixed[0x100] == 0x322e_3000)
  #expect(fixed[0x10d] == UInt64(VirtualTPM.nvBufferLimit))
  #expect(fixed[0x112] == 24)
  #expect(fixed[0x113] == 3)
  #expect(fixed[0x116] == 2048)
  #expect(fixed[0x11e] == UInt64(VirtualTPM.commandLimit))
  #expect(fixed[0x11f] == UInt64(VirtualTPM.commandLimit))
  #expect(fixed[0x120] == 32)
  #expect(fixed[0x129] == 11)
  #expect(fixed[0x12c] == UInt64(VirtualTPM.nvBufferLimit))

  let pcrReply = capability(5, 0, 1)
  #expect(pcrReply[10] == 0 && word(pcrReply, 15, 4) == 1)
  #expect(Array(pcrReply[19..<25]) == [0, 11, 3, 0xff, 0xff, 0xff])

  let commandReply = capability(2, 0, 32)
  let commandCount = Int(word(commandReply, 15, 4))
  #expect(commandCount == 15)
  let commands = Set((0..<commandCount).map { word(commandReply, 19 + $0 * 4, 4) & 0xffff })
  #expect(commands == [0x134, 0x137, 0x13c, 0x13d, 0x143, 0x144, 0x145, 0x14e, 0x169, 0x17a, 0x17b, 0x17c, 0x17d, 0x17e, 0x182])
}

/// TPM2_Shutdown is not the machine reset that permits TPM2_Startup again:
/// a guest cannot clear PCRs and invent a different boot by command.
@Test func tpmShutdownDoesNotLetTheGuestStartAgain() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let digest = [UInt8](repeating: 0x5a, count: 32)
  #expect(word(tpm.execute(extendPcrCommand(8, digest: digest)), 6, 4) == 0)
  let readCommand = command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3, 0, 1, 0])
  let measured = tpm.execute(readCommand)
  #expect(word(measured, 6, 4) == 0)
  #expect(Array(measured[30..<62]) != [UInt8](repeating: 0, count: 32))

  #expect(word(tpm.execute(command(0x8001, 0x145, [0, 1])), 6, 4) == 0)
  #expect(word(tpm.execute(startupClear()), 6, 4) == 0x100)
  #expect(word(tpm.execute(command(0x8001, 0x144, [0, 1])), 6, 4) == 0x100)
  let after = tpm.execute(readCommand)
  #expect(word(after, 6, 4) == 0)
  #expect(Array(after[30..<62]) == Array(measured[30..<62]))
}

/// TPM2_PCR_Read's digest list holds at most eight digests; when more PCRs
/// are selected the answer names the first eight it actually returned.
@Test func tpmPcrReadReturnsOnlyTheDigestsItsListCanHold() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let read = tpm.execute(command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3, 0xff, 0x03, 0]))
  #expect(word(read, 6, 4) == 0)
  #expect(read.count == 28 + 34 * 8)
  #expect(Array(read[14..<24]) == [0, 0, 0, 1, 0, 11, 3, 0xff, 0, 0])
  #expect(word(read, 24, 4) == 8)
  for index in 0..<8 {
    #expect(word(read, 28 + index * 34, 2) == 32)
  }
}

/// TPM2_GetRandom answers no more than the TPM's maximum digest even when
/// asked for more, and asks the host only for the bytes it returns.
@Test func tpmRandomIsBoundedByTheTpmDigestSize() throws {
  let entropy = TPMEntropy((0..<80).map(UInt8.init))
  var tpm = try #require(tpmFixture(entropy: entropy))
  _ = tpm.execute(startupClear())
  let response = tpm.execute(command(0x8001, 0x17b, [0, 64]))
  #expect(word(response, 6, 4) == 0)
  #expect(word(response, 10, 2) == 32)
  #expect(response.count == 44)
  #expect(Array(response[12..<44]) == (0..<32).map(UInt8.init))
  #expect(entropy.calls == [32])
}

/// An NV index that was never written is uninitialized, and a read may not
/// exceed the maximum NV buffer the TPM states, however large the index is.
@Test func tpmNvReadHonoursWrittenStateAndTheStatedBufferLimit() throws {
  func readCommand(_ index: UInt32, size: UInt16, offset: UInt16 = 0) -> [UInt8] {
    command(
      0x8002, 0x14e,
      be(UInt64(index), 4) + be(UInt64(index), 4) + passwordArea([])
        + be(UInt64(size), 2) + be(UInt64(offset), 2))
  }
  let unwritten = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0020, attributes: 0x0004_0000, data: [1, 2, 3, 4], authorization: []))
  var tpm = try #require(tpmFixture(indexes: [unwritten]))
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(readCommand(0x0100_0020, size: 4)), 6, 4) == 0x14a)

  let large = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0021, attributes: 0x2004_0000,
      data: [UInt8](repeating: 0xa5, count: 2048), authorization: []))
  var largeTpm = try #require(tpmFixture(indexes: [large]))
  _ = largeTpm.execute(startupClear())
  #expect(word(largeTpm.execute(readCommand(0x0100_0021, size: 1024)), 6, 4) == 0)
  #expect(word(largeTpm.execute(readCommand(0x0100_0021, size: 1025)), 6, 4) != 0)
}
