import TarwinBoot
import Testing
import KCore
import Foundation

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

private final class TPMClock: VirtualTPMClockSource {
  var now: UInt64 = 1_000_000_000
  func monotonicNanoseconds() -> UInt64 { now }
  func advance(nanoseconds: UInt64) { now += nanoseconds }
}

private func rsaAttestationPublicArea(nullScheme: Bool = false) -> [UInt8] {
  // TPMT_PUBLIC: RSA, SHA-256 Name, sign|userWithAuth, empty policy, NULL
  // symmetric protection, RSASSA/SHA-256 unless the fixture explicitly asks
  // for the scheme-NULL unrestricted form, 2048 bits, exponent 65537 and a
  // 256-byte modulus placeholder. Key mathematics is the provider fixture's
  // custody boundary; the wire structure is exact.
  let scheme: [UInt8] = nullScheme ? [0, 0x10] : [0, 0x14, 0, 0x0b]
  return [0, 1, 0, 0x0b, 0, 4, 0, 0x40, 0, 0, 0, 0x10] + scheme
    + [0x08, 0x00, 0, 1, 0, 1, 0x01, 0x00]
    + [UInt8](repeating: 7, count: 256)
}

private func eccAttestationPublicArea() -> [UInt8] {
  // ECC, SHA-256 Name, sign|userWithAuth, empty policy, NULL symmetric
  // protection, ECDSA/SHA-256, NIST P-256, NULL KDF and two fixed-width
  // 32-byte point coordinates for structural fixture purposes.
  [0, 0x23, 0, 0x0b, 0, 4, 0, 0x40, 0, 0, 0, 0x10, 0, 0x18, 0, 0x0b, 0, 3, 0, 0x10]
    + [0, 32] + [UInt8](repeating: 7, count: 32)
    + [0, 32] + [UInt8](repeating: 8, count: 32)
}

private func rsaAttestationSignature(algorithm: UInt16 = 0x0014, hash: UInt16 = 0x000b) -> [UInt8] {
  be(UInt64(algorithm), 2) + be(UInt64(hash), 2) + be(256, 2)
    + (0..<256).map { UInt8(truncatingIfNeeded: 0xa0 + $0) }
}

private final class TPMAttestationKey: VirtualTPMAttestationKey {
  let handle: UInt32
  let hierarchy: VirtualTPMAttestationKeyHierarchy
  let authorization: [UInt8]
  let publicArea: [UInt8]
  let qualifiedName: [UInt8]
  let defaultScheme: VirtualTPMSignatureScheme?
  var supported: [VirtualTPMSignatureScheme]
  var signature: [UInt8]
  var signed: [(scheme: VirtualTPMSignatureScheme, attestation: [UInt8])] = []

  init(
    handle: UInt32 = 0x8100_0001,
    hierarchy: VirtualTPMAttestationKeyHierarchy = .endorsement, authorization: [UInt8] = [5, 6],
    publicArea: [UInt8]? = nil, qualifiedName: [UInt8]? = nil,
    scheme: VirtualTPMSignatureScheme? = VirtualTPMSignatureScheme(algorithm: 0x0014, hash: 0x000b),
    signature: [UInt8]? = nil
  ) {
    self.handle = handle
    self.hierarchy = hierarchy
    self.authorization = authorization
    self.publicArea = publicArea ?? rsaAttestationPublicArea()
    self.qualifiedName = qualifiedName
      ?? [0, 34, 0, 0x0b] + (0..<32).map { UInt8(0x40 + $0) }
    defaultScheme = scheme
    supported = scheme.map { [$0] } ?? []
    self.signature = signature ?? rsaAttestationSignature()
  }

  func supports(_ scheme: VirtualTPMSignatureScheme) -> Bool {
    supported.contains(scheme)
  }

  func signAttestation(
    _ attestation: [UInt8], scheme: VirtualTPMSignatureScheme
  ) -> [UInt8]? {
    signed.append((scheme, attestation))
    guard supports(scheme) else { return nil }
    return signature
  }
}

private func tpmFixture(
  entropy: TPMEntropy = TPMEntropy(Array(0..<64)), clock: TPMClock = TPMClock(),
  indexes: [VirtualTPMNVIndex] = [], attestationKeys: [any VirtualTPMAttestationKey] = [],
  firmwareVersion: UInt64 = 0
) -> VirtualTPM? {
  VirtualTPM(
    entropy: entropy, clock: clock, platformAuthorization: [9, 8, 7], indexes: indexes,
    attestationKeys: attestationKeys, firmwareVersion: firmwareVersion)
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

@Test func tpmSHA384AndSHA512MatchStandardVectors() {
  let hex: ([UInt8]) -> String = { $0.map { String(format: "%02x", $0) }.joined() }
  #expect(hex(TPM2SHA512Family.hash384([])) == "38b060a751ac96384cd9327eb1b1e36a21fdb71114be07434c0cc7bf63f6e1da274edebfe76f65fbd51ad2f14898b95b")
  #expect(hex(TPM2SHA512Family.hash384(Array("abc".utf8))) == "cb00753f45a35e8bb5a03d699ac65007272c32ab0eded1631a8b605a43ff5bed8086072ba1e7cc2358baeca134c825a7")
  #expect(hex(TPM2SHA512Family.hash512([])) == "cf83e1357eefb8bdf1542850d66d8007d620e4050b5715dc83f4a921d36ce9ce47d0d13c5d85f2b0ff8318d2877eec2f63b931bd47417a81a538327af927da3e")
  #expect(hex(TPM2SHA512Family.hash512(Array("abc".utf8))) == "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f")

  // Quote's concatenated-PCR input is a whole number of SHA-256 digests;
  // these zero-message vectors independently cover the one-block, boundary
  // and multi-block SHA-512-family padding forms used by those inputs.
  let zeroVectors: [(Int, String, String)] = [
    (
      32,
      "a38fff4ba26c15e4ac9cde8c03103ac89080fd47545fde9446c8f192729eab7bd03a4d5c3187f75fe2a71b0ee50a4a40",
      "5046adc1dba838867b2bbbfdd0c3423e58b57970b5267a90f57960924a87f1960a6a85eaa642dac835424b5d7c8d637c00408c7a73da672b7f498521420b6dd3"
    ),
    (
      96,
      "f57bb7ed82c6ae4a29e6c9879338c592c7d42a39135583e8ccbe3940f2344b0eb6eb8503db0ffd6a39ddd00cd07d8317",
      "e866b15da9e5b18d4b3bde250fc08a208399440f37471313c5b4006e4151b0f4464b2cd7246899935d58660c0749cd11570bb8240760a6e46bb175be18cdaffe"
    ),
    (
      112,
      "3e0cbf3aee0e3aa70415beae1bd12dd7db821efa446440f12132edffce76f635e53526a111491e75ee8e27b9700eec20",
      "2be2e788c8a8adeaa9c89a7f78904cacea6e39297d75e0573a73c756234534d6627ab4156b48a6657b29ab8beb73334040ad39ead81446bb09c70704ec707952"
    ),
    (
      160,
      "f59d532f18bf8d2dd6d3ad234500d9d2d3565ff2d6be90f729b361e7ab2f351aca32a81c7fc491468f8a263cee12b5cb",
      "648b2c1f8d18e1ca70a5be5ce9cc94870238d293eb355b19e6744084b4f29b8f3ca8735b5cda64eb5e1c790b26804f124e6c12d8c3f71cfc225002437a2350d2"
    ),
  ]
  for (count, expected384, expected512) in zeroVectors {
    let zeros = [UInt8](repeating: 0, count: count)
    #expect(hex(TPM2SHA512Family.hash384(zeros)) == expected384)
    #expect(hex(TPM2SHA512Family.hash512(zeros)) == expected512)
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

private func provisionedCommand(
  _ code: UInt32, authHandle: UInt32, password: [UInt8], parameters: [UInt8]
) -> [UInt8] {
  command(0x8002, code, be(UInt64(authHandle), 4) + passwordArea(password) + parameters)
}

private func quoteCommand(
  handle: UInt32 = 0x8100_0001, password: [UInt8] = [5, 6],
  qualifying: [UInt8] = Array(0..<32).map(UInt8.init),
  scheme: [UInt8] = [0, 0x14, 0, 0x0b], selection: [UInt8] = [0, 0, 0, 1, 0, 0x0b, 2, 0, 0x1f]
) -> [UInt8] {
  provisionedCommand(
    0x158, authHandle: handle, password: password,
    parameters: be(UInt64(qualifying.count), 2) + qualifying + scheme + selection)
}


private func certifyCommand(
  object: UInt32 = 0x8100_0002, signer: UInt32 = 0x8100_0001,
  objectPassword: [UInt8] = [1], signerPassword: [UInt8] = [5, 6],
  qualifying: [UInt8] = [1, 2, 3, 4], scheme: [UInt8] = [0, 0x10]
) -> [UInt8] {
  func session(_ password: [UInt8]) -> [UInt8] {
    [64, 0, 0, 9, 0, 0, 0] + be(UInt64(password.count), 2) + password
  }
  let objectSession = session(objectPassword)
  let signerSession = session(signerPassword)
  return command(
    0x8002, 0x148,
    be(UInt64(object), 4) + be(UInt64(signer), 4)
      + be(UInt64(objectSession.count + signerSession.count), 4) + objectSession + signerSession
      + be(UInt64(qualifying.count), 2) + qualifying + scheme)
}


private func getTimeCommand(
  privacyHandle: UInt32 = 0x4000_000b, signer: UInt32 = 0x8100_0001,
  privacyPassword: [UInt8] = [], signerPassword: [UInt8] = [5, 6],
  qualifying: [UInt8] = [1, 2, 3, 4], scheme: [UInt8] = [0, 0x10]
) -> [UInt8] {
  func session(_ password: [UInt8]) -> [UInt8] {
    [64, 0, 0, 9, 0, 0, 0] + be(UInt64(password.count), 2) + password
  }
  let privacySession = session(privacyPassword)
  let signerSession = session(signerPassword)
  return command(
    0x8002, 0x14c,
    be(UInt64(privacyHandle), 4) + be(UInt64(signer), 4)
      + be(UInt64(privacySession.count + signerSession.count), 4) + privacySession + signerSession
      + be(UInt64(qualifying.count), 2) + qualifying + scheme)
}


private func nvCertifyCommand(
  signer: UInt32 = 0x8100_0001, authHandle: UInt32 = 0x0100_0041,
  index: UInt32 = 0x0100_0041, signerPassword: [UInt8] = [5, 6],
  nvPassword: [UInt8] = [3], qualifying: [UInt8] = [1, 2, 3, 4],
  scheme: [UInt8] = [0, 0x10], size: UInt64 = 2, offset: UInt64 = 1
) -> [UInt8] {
  func session(_ password: [UInt8]) -> [UInt8] {
    [64, 0, 0, 9, 0, 0, 0] + be(UInt64(password.count), 2) + password
  }
  let signerSession = session(signerPassword)
  let nvSession = session(nvPassword)
  return command(
    0x8002, 0x184,
    be(UInt64(signer), 4) + be(UInt64(authHandle), 4) + be(UInt64(index), 4)
      + be(UInt64(signerSession.count + nvSession.count), 4) + signerSession + nvSession
      + be(UInt64(qualifying.count), 2) + qualifying + scheme + be(size, 2) + be(offset, 2))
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

@Test func tpmPcrExtendNullHandleAndLocalityFollowArchitecture() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let digest = [UInt8](repeating: 0x55, count: 32)
  func extend(handle: UInt32, password: [UInt8] = []) -> [UInt8] {
    command(
      0x8002, 0x182,
      be(UInt64(handle), 4) + passwordArea(password) + be(1, 4) + be(0x000b, 2) + digest)
  }
  #expect(word(tpm.execute(extend(handle: 8, password: [1])), 6, 4) == 0x9a2)
  // TPM authorization comparison removes trailing zero bytes: zero padding
  // of the PCR's empty authValue is the same credential, while a nonzero
  // byte is not.
  #expect(word(tpm.execute(extend(handle: 9, password: [0, 0])), 6, 4) == 0)
  #expect(word(tpm.execute(extend(handle: 0x4000_0007)), 6, 4) == 0)
  #expect(word(tpm.execute(extend(handle: 17)), 6, 4) == 0x907)
  #expect(word(tpm.execute(extend(handle: 24)), 6, 4) == 0x18b)
  let read = tpm.execute(command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3, 0, 1, 0]))
  #expect(Array(read[30..<62]) == [UInt8](repeating: 0, count: 32))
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

  fifo.machineReset()
  #expect(fifo.readByte(0) & 0xa0 == 0x80)
  let restarted = fifoTransact(&fifo, startupClear())
  #expect(restarted == startup)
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
  let data = Array("safe".utf8)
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

  // HMAC key 00..1f over TPM_ST_HASHCHECK || SHA256 || TPM2B_DIGEST(sha256("safe")),
  // independently pinned against RFC 2104 HMAC-SHA256.
  let platformResponse = hash(data, hierarchy: 0x4000_000c)
  #expect(word(platformResponse, 6, 4) == 0)
  #expect(word(platformResponse, 46, 4) == 0x4000_000c)
  #expect(word(platformResponse, 50, 2) == 32)
  #expect(Array(platformResponse[52..<84]).map { String(format: "%02x", $0) }.joined() == "4743f42db71406a5253d6f74a1da58109cc46471f909fea00efad77fb3692867")

  // Fewer than four input bytes can never be tested against the complete
  // generated-value prefix, so they are unsafe even when otherwise harmless.
  let shortResponse = hash(Array("abc".utf8), hierarchy: 0x4000_000c)
  #expect(word(shortResponse, 6, 4) == 0)
  #expect(word(shortResponse, 46, 4) == 0x4000_0007)
  #expect(word(shortResponse, 50, 2) == 0)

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
  let restoredState = restored.restoreState(from: &reader)
  #expect(restoredState && reader.finished)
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

/// TPM2_ClockRead exposes VM-local monotonic milliseconds. The observable
/// behavior is progress and the safe indication, not any host wall-clock
/// value: the controlled host clock starts at an arbitrary epoch and only
/// elapsed time may reach the guest.
@Test func tpmClockReadReportsMonotonicElapsedMilliseconds() throws {
  let clock = TPMClock()
  var tpm = try #require(tpmFixture(clock: clock))
  let beforeStartup = tpm.execute(command(0x8001, 0x181, []))
  #expect(word(beforeStartup, 6, 4) != 0)
  #expect(word(tpm.execute(startupClear()), 6, 4) == 0)

  let initial = tpm.execute(command(0x8001, 0x181, []))
  #expect(word(initial, 6, 4) == 0)
  #expect(initial.count == 35)
  #expect(word(initial, 10, 8) == 0)
  #expect(word(initial, 18, 8) == 0)
  #expect(word(initial, 26, 4) != 0)
  #expect(initial[34] == 1)

  clock.advance(nanoseconds: 1_234_500_000)
  let later = tpm.execute(command(0x8001, 0x181, []))
  #expect(word(later, 6, 4) == 0)
  #expect(word(later, 10, 8) == 1_234)
  #expect(word(later, 18, 8) == 1_234)
  #expect(later[34] == 1)
  #expect(word(later, 10, 8) >= word(initial, 10, 8))
}

/// ClockRead integration points are not quantization boundaries: repeated
/// sub-millisecond samples accumulate exactly, and stopped state carries the
/// fractional phase as well as the visible millisecond value.
@Test func tpmClockCarriesSubMillisecondPhaseThroughReadsAndSnapshots() throws {
  let clock = TPMClock()
  var tpm = try #require(tpmFixture(clock: clock))
  _ = tpm.execute(startupClear())
  clock.advance(nanoseconds: 500_000)
  #expect(word(tpm.execute(command(0x8001, 0x181, [])), 18, 8) == 0)
  clock.advance(nanoseconds: 500_000)
  #expect(word(tpm.execute(command(0x8001, 0x181, [])), 18, 8) == 1)

  clock.advance(nanoseconds: 250_000)
  #expect(word(tpm.execute(command(0x8001, 0x181, [])), 18, 8) == 1)
  var writer = StateWriter()
  tpm.encodeState(into: &writer)
  let destinationClock = TPMClock()
  destinationClock.now = 60_000_000_000
  var restored = try #require(tpmFixture(clock: destinationClock))
  var reader = StateReader(writer.bytes)
  #expect(restored.restoreState(from: &reader) && reader.finished)
  #expect(word(restored.execute(command(0x8001, 0x181, [])), 18, 8) == 1)
  destinationClock.advance(nanoseconds: 749_999)
  #expect(word(restored.execute(command(0x8001, 0x181, [])), 18, 8) == 1)
  destinationClock.advance(nanoseconds: 1)
  #expect(word(restored.execute(command(0x8001, 0x181, [])), 18, 8) == 2)
}

/// Snapshot and migration carry the TPM's logical clock, then re-anchor it
/// to the destination host clock. Different host epochs therefore do not
/// make TPM time jump backwards or forward by an epoch difference; only time
/// elapsed after restore advances it.
@Test func tpmClockSnapshotRestoresLogicalTimeAcrossHostEpochs() throws {
  let sourceClock = TPMClock()
  var source = try #require(tpmFixture(clock: sourceClock))
  #expect(word(source.execute(startupClear()), 6, 4) == 0)
  sourceClock.advance(nanoseconds: 2_000_000_000)
  let beforeCapture = source.execute(command(0x8001, 0x181, []))
  let capturedClock = word(beforeCapture, 10, 8)
  #expect(capturedClock == 2_000)

  var writer = StateWriter()
  source.encodeState(into: &writer)
  let destinationClock = TPMClock()
  destinationClock.now = 60_000_000_000
  var restored = try #require(tpmFixture(clock: destinationClock))
  var reader = StateReader(writer.bytes)
  #expect(restored.restoreState(from: &reader) && reader.finished)

  let restoredReading = restored.execute(command(0x8001, 0x181, []))
  #expect(word(restoredReading, 6, 4) == 0)
  #expect(word(restoredReading, 10, 8) == capturedClock)
  #expect(word(restoredReading, 18, 8) == capturedClock)
  #expect(restoredReading[34] == 1)
  destinationClock.advance(nanoseconds: 750_000_000)
  let progressed = restored.execute(command(0x8001, 0x181, []))
  #expect(word(progressed, 10, 8) == capturedClock + 750)
  #expect(word(progressed, 18, 8) == capturedClock + 750)
}

/// A host clock that violates its monotonic contract does not make TPM
/// evidence retreat. The unsafe indication latches and is part of stopped
/// state, so restoring onto a healthy host clock cannot erase that evidence.
@Test func tpmClockHostRetreatLatchesUnsafeIntoSnapshot() throws {
  let clock = TPMClock()
  var tpm = try #require(tpmFixture(clock: clock))
  #expect(word(tpm.execute(startupClear()), 6, 4) == 0)
  clock.advance(nanoseconds: 1_000_000_000)
  // The TPM can only integrate host time it samples: this read is what makes
  // the advanced second part of the clock's evidence before the host
  // violates its contract.
  #expect(word(tpm.execute(command(0x8001, 0x181, [])), 18, 8) == 1_000)
  clock.now = 0

  var writer = StateWriter()
  tpm.encodeState(into: &writer)

  let retreated = tpm.execute(command(0x8001, 0x181, []))
  #expect(word(retreated, 6, 4) == 0)
  #expect(word(retreated, 10, 8) == 1_000)
  #expect(word(retreated, 18, 8) == 1_000)
  #expect(retreated[34] == 0)

  let destinationClock = TPMClock()
  var restored = try #require(tpmFixture(clock: destinationClock))
  var reader = StateReader(writer.bytes)
  #expect(restored.restoreState(from: &reader) && reader.finished)
  let restoredReading = restored.execute(command(0x8001, 0x181, []))
  #expect(word(restoredReading, 10, 8) == 1_000)
  #expect(word(restoredReading, 18, 8) == 1_000)
  #expect(restoredReading[34] == 0)
}

/// TPM2_HierarchyChangeAuth rotates each permanent entity only after its
/// current authValue is proven. Owner rotation is immediately visible to the
/// owner-authorized clock command, platform rotation replaces the machine
/// input rather than adding a second valid credential, and malformed or
/// wrongly authorized changes are write-nothing.
@Test func tpmHierarchyChangeAuthRotatesPermanentCredentialsExactly() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  func change(_ handle: UInt32, password: [UInt8], replacement: [UInt8]) -> [UInt8] {
    tpm.execute(provisionedCommand(
      0x129, authHandle: handle, password: password,
      parameters: be(UInt64(replacement.count), 2) + replacement))
  }
  func setClock(_ handle: UInt32, _ password: [UInt8], _ value: UInt64) -> UInt64 {
    word(tpm.execute(provisionedCommand(
      0x128, authHandle: handle, password: password, parameters: be(value, 8))), 6, 4)
  }

  #expect(setClock(0x4000_0001, [], 2_000) == 0)
  #expect(word(change(0x4000_0001, password: [], replacement: [1, 2, 3]), 6, 4) == 0)
  #expect(setClock(0x4000_0001, [], 3_000) == 0x9a2)
  #expect(setClock(0x4000_0001, [1, 2, 3], 3_000) == 0)

  #expect(word(change(0x4000_000c, password: [9, 8, 7], replacement: [4, 5]), 6, 4) == 0)
  #expect(word(change(0x4000_000c, password: [9, 8, 7], replacement: [9]), 6, 4) == 0x9a2)
  #expect(setClock(0x4000_000c, [9, 8, 7], 4_000) == 0x9a2)
  #expect(setClock(0x4000_000c, [4, 5], 4_000) == 0)

  #expect(word(change(0x4000_000b, password: [], replacement: [6]), 6, 4) == 0)
  #expect(word(change(0x4000_000b, password: [], replacement: [7]), 6, 4) == 0x9a2)
  #expect(word(change(0x4000_000b, password: [6], replacement: []), 6, 4) == 0)
  #expect(word(change(0x4000_000a, password: [], replacement: [8]), 6, 4) == 0)

  #expect(word(change(0x4000_0007, password: [], replacement: []), 6, 4) == 0x18b)
  #expect(word(change(0x4000_0001, password: [1, 2, 3], replacement: [UInt8](repeating: 0, count: 65)), 6, 4) == 0x1d5)
  #expect(setClock(0x4000_0001, [1, 2, 3], 5_000) == 0)

  // Hierarchy authValues are nonvolatile: the machine owner's TPM reset
  // boundary does not restore either the empty owner value or the machine
  // image's initial platform value.
  tpm.machineReset()
  _ = tpm.execute(startupClear())
  #expect(setClock(0x4000_0001, [], 6_000) == 0x9a2)
  #expect(setClock(0x4000_0001, [1, 2, 3], 6_000) == 0)
  #expect(setClock(0x4000_000c, [9, 8, 7], 7_000) == 0x9a2)
  #expect(setClock(0x4000_000c, [4, 5], 7_000) == 0)
}

/// Platform-hierarchy rotation is not limited to the clock commands: NV
/// authorization uses the same current credential immediately, with the
/// superseded machine-input value refused before any write occurs.
@Test func tpmHierarchyChangeAuthRotatesPlatformNvAuthorization() throws {
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0040,
      attributes: VirtualTPMNVIndex.ppWrite | VirtualTPMNVIndex.ppRead,
      data: [0, 0, 0, 0], authorization: []))
  var tpm = try #require(tpmFixture(indexes: [index]))
  _ = tpm.execute(startupClear())
  func write(_ password: [UInt8], byte: UInt8, offset: UInt16) -> UInt64 {
    word(tpm.execute(command(
      0x8002, 0x137,
      be(0x4000_000c, 4) + be(0x0100_0040, 4) + passwordArea(password)
        + be(1, 2) + [byte] + be(UInt64(offset), 2))), 6, 4)
  }
  func read(_ password: [UInt8]) -> [UInt8] {
    tpm.execute(command(
      0x8002, 0x14e,
      be(0x4000_000c, 4) + be(0x0100_0040, 4) + passwordArea(password) + be(4, 2) + be(0, 2)))
  }

  #expect(write([9, 8, 7], byte: 1, offset: 0) == 0)
  #expect(word(tpm.execute(provisionedCommand(
    0x129, authHandle: 0x4000_000c, password: [9, 8, 7],
    parameters: be(2, 2) + [4, 5])), 6, 4) == 0)
  #expect(write([9, 8, 7], byte: 2, offset: 1) == 0x9a2)
  #expect(write([4, 5], byte: 3, offset: 1) == 0)
  let reply = read([4, 5])
  #expect(word(reply, 6, 4) == 0)
  #expect(Array(reply[16..<20]) == [1, 3, 0, 0])
}

/// Rotated hierarchy credentials are persistent machine state rather than
/// machine-shape input. A snapshot carries the complete credential inventory,
/// restore installs it atomically, and truncation is foreign state. Bytes
/// behind the self-delimiting TPM record remain the enclosing FIFO record's.
@Test func tpmHierarchyCredentialsSurviveStoppedStateExactly() throws {
  var source = try #require(tpmFixture())
  _ = source.execute(startupClear())
  func change(_ tpm: inout VirtualTPM, _ handle: UInt32, password: [UInt8], replacement: [UInt8]) -> UInt64 {
    word(tpm.execute(provisionedCommand(
      0x129, authHandle: handle, password: password,
      parameters: be(UInt64(replacement.count), 2) + replacement)), 6, 4)
  }
  func clockCode(_ tpm: inout VirtualTPM, _ handle: UInt32, _ password: [UInt8]) -> UInt64 {
    word(tpm.execute(provisionedCommand(
      0x128, authHandle: handle, password: password, parameters: be(2_000, 8))), 6, 4)
  }

  #expect(change(&source, 0x4000_0001, password: [], replacement: [1, 2, 3]) == 0)
  #expect(change(&source, 0x4000_000c, password: [9, 8, 7], replacement: []) == 0)
  #expect(change(&source, 0x4000_000a, password: [], replacement: [8]) == 0)
  var writer = StateWriter()
  source.encodeState(into: &writer)

  var restored = try #require(tpmFixture())
  var reader = StateReader(writer.bytes)
  #expect(restored.restoreState(from: &reader) && reader.finished)
  _ = restored.execute(startupClear())
  #expect(clockCode(&restored, 0x4000_0001, []) == 0x9a2)
  #expect(clockCode(&restored, 0x4000_0001, [1, 2, 3]) == 0)
  #expect(clockCode(&restored, 0x4000_000c, [9, 8, 7]) == 0x9a2)
  #expect(clockCode(&restored, 0x4000_000c, []) == 0)

  var truncatedBytes = writer.bytes
  truncatedBytes.removeLast()
  var truncatedTarget = try #require(tpmFixture())
  var truncated = StateReader(truncatedBytes)
  let truncatedState = truncatedTarget.restoreState(from: &truncated)
  #expect(!truncatedState)
  // VirtualTPM's state is an embedded self-delimiting record: bytes after
  // it belong to the enclosing FIFO state and are not for this layer to
  // consume or reject.
  let embeddedBytes = writer.bytes + [1, 0, 0, 0, 0]
  var embeddedTarget = try #require(tpmFixture())
  var embedded = StateReader(embeddedBytes)
  let embeddedState = embeddedTarget.restoreState(from: &embedded)
  #expect(embeddedState)
  #expect(!embedded.finished)
}

/// TPM2_ClockSet advances only the powered Clock under owner or platform
/// authorization. It cannot move Clock backwards, cannot use another
/// hierarchy, cannot pass the architecture's no-wrap boundary and does not
/// rewrite uptime since _TPM_Init.
@Test func tpmClockSetAdvancesOnlyClockWithProvisioningAuthorization() throws {
  let clock = TPMClock()
  var tpm = try #require(tpmFixture(clock: clock))
  _ = tpm.execute(startupClear())
  clock.advance(nanoseconds: 2_000_000_000)
  let before = tpm.execute(command(0x8001, 0x181, []))
  #expect(word(before, 10, 8) == 2_000)
  #expect(word(before, 18, 8) == 2_000)

  let set = tpm.execute(provisionedCommand(
    0x128, authHandle: 0x4000_000c, password: [9, 8, 7], parameters: be(5_000, 8)))
  #expect(word(set, 6, 4) == 0)
  let moved = tpm.execute(command(0x8001, 0x181, []))
  #expect(word(moved, 10, 8) == 2_000)
  #expect(word(moved, 18, 8) == 5_000)

  clock.advance(nanoseconds: 1_000_000_000)
  let progressed = tpm.execute(command(0x8001, 0x181, []))
  #expect(word(progressed, 10, 8) == 3_000)
  #expect(word(progressed, 18, 8) == 6_000)

  let backwards = tpm.execute(provisionedCommand(
    0x128, authHandle: 0x4000_000c, password: [9, 8, 7], parameters: be(5_999, 8)))
  #expect(word(backwards, 6, 4) == 0x1c4)
  let beyondWrap = tpm.execute(provisionedCommand(
    0x128, authHandle: 0x4000_000c, password: [9, 8, 7],
    parameters: be(0xffff_0000_0000_0001, 8)))
  #expect(word(beyondWrap, 6, 4) == 0x1c4)
  let wrongPassword = tpm.execute(provisionedCommand(
    0x128, authHandle: 0x4000_000c, password: [0], parameters: be(7_000, 8)))
  #expect(word(wrongPassword, 6, 4) == 0x9a2)
  let wrongHandle = tpm.execute(provisionedCommand(
    0x128, authHandle: 0x4000_000b, password: [], parameters: be(7_000, 8)))
  #expect(word(wrongHandle, 6, 4) == 0x18b)
  let unchanged = tpm.execute(command(0x8001, 0x181, []))
  #expect(word(unchanged, 18, 8) == 6_000)

  let owner = tpm.execute(provisionedCommand(
    0x128, authHandle: 0x4000_0001, password: [], parameters: be(7_000, 8)))
  #expect(word(owner, 6, 4) == 0)
  #expect(word(tpm.execute(command(0x8001, 0x181, [])), 18, 8) == 7_000)
}

/// TPM2_ClockRateAdjust's signed fine/medium/coarse values are cumulative,
/// exact and atomic at the accuracy boundary. The same step in opposite
/// directions cancels; an adjustment that would cross ±15 percent changes
/// nothing rather than clamping to a different rate.
@Test func tpmClockRateAdjustScalesClockAndTimeExactly() throws {
  let clock = TPMClock()
  var tpm = try #require(tpmFixture(clock: clock))
  _ = tpm.execute(startupClear())
  func adjust(_ value: Int8, password: [UInt8] = [9, 8, 7]) -> [UInt8] {
    tpm.execute(provisionedCommand(
      0x130, authHandle: 0x4000_000c, password: password,
      parameters: [UInt8(bitPattern: value)]))
  }

  #expect(word(adjust(3), 6, 4) == 0)
  clock.advance(nanoseconds: 1_000_000_000)
  #expect(word(tpm.execute(command(0x8001, 0x181, [])), 10, 8) == 1_010)
  #expect(word(adjust(-2), 6, 4) == 0)
  clock.advance(nanoseconds: 1_000_000_000)
  let net = tpm.execute(command(0x8001, 0x181, []))
  #expect(word(net, 10, 8) == 2_019)
  #expect(word(net, 18, 8) == 2_019)

  #expect(word(adjust(4), 6, 4) == 0x1c4)
  #expect(word(adjust(0, password: [0]), 6, 4) == 0x9a2)
  #expect(word(adjust(0), 6, 4) == 0)

  var fastest = try #require(tpmFixture(clock: clock))
  _ = fastest.execute(startupClear())
  func fastestAdjust(_ value: Int8) -> [UInt8] {
    fastest.execute(provisionedCommand(
      0x130, authHandle: 0x4000_000c, password: [9, 8, 7],
      parameters: [UInt8(bitPattern: value)]))
  }
  for _ in 0..<15 { #expect(word(fastestAdjust(3), 6, 4) == 0) }
  #expect(word(fastestAdjust(1), 6, 4) == 0x1c4)
  clock.advance(nanoseconds: 1_000_000_000)
  #expect(word(fastest.execute(command(0x8001, 0x181, [])), 10, 8) == 1_150)
  for _ in 0..<15 { #expect(word(fastestAdjust(-3), 6, 4) == 0) }
  clock.advance(nanoseconds: 1_000_000_000)
  #expect(word(fastest.execute(command(0x8001, 0x181, [])), 10, 8) == 2_150)
}

/// A rate change begins at the command boundary. It is not retroactive over
/// host time that elapsed before the guest proved authorization to adjust it.
@Test func tpmClockRateAdjustIsNotRetroactive() throws {
  let clock = TPMClock()
  var tpm = try #require(tpmFixture(clock: clock))
  _ = tpm.execute(startupClear())
  clock.advance(nanoseconds: 1_000_000_000)
  #expect(word(tpm.execute(provisionedCommand(
    0x130, authHandle: 0x4000_000c, password: [9, 8, 7], parameters: [3])), 6, 4) == 0)
  clock.advance(nanoseconds: 1_000_000_000)
  let reading = tpm.execute(command(0x8001, 0x181, []))
  #expect(word(reading, 10, 8) == 2_010)
  #expect(word(reading, 18, 8) == 2_010)
}

/// The rate correction is live TPM state across snapshot/migration but not
/// evidence the architecture requires to survive the machine's power/reset
/// boundary.
@Test func tpmClockRateSurvivesSnapshotButNotMachineReset() throws {
  let sourceClock = TPMClock()
  var source = try #require(tpmFixture(clock: sourceClock))
  _ = source.execute(startupClear())
  _ = source.execute(provisionedCommand(
    0x130, authHandle: 0x4000_000c, password: [9, 8, 7], parameters: [3]))
  var writer = StateWriter()
  source.encodeState(into: &writer)

  let destinationClock = TPMClock()
  var restored = try #require(tpmFixture(clock: destinationClock))
  var reader = StateReader(writer.bytes)
  #expect(restored.restoreState(from: &reader) && reader.finished)
  #expect(word(restored.execute(startupClear()), 6, 4) == 0x100)
  destinationClock.advance(nanoseconds: 1_000_000_000)
  #expect(word(restored.execute(command(0x8001, 0x181, [])), 10, 8) == 1_010)

  restored.machineReset()
  #expect(word(restored.execute(startupClear()), 6, 4) == 0)
  destinationClock.advance(nanoseconds: 1_000_000_000)
  #expect(word(restored.execute(command(0x8001, 0x181, [])), 10, 8) == 1_000)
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
  var tpm = try #require(tpmFixture(firmwareVersion: 0x0102_0304_0506_0708))
  _ = tpm.execute(startupClear())
  func capability(_ cap: UInt32, _ property: UInt32, _ count: UInt32) -> [UInt8] {
    tpm.execute(command(0x8001, 0x17a, be(UInt64(cap), 4) + be(UInt64(property), 4) + be(UInt64(count), 4)))
  }

  let algorithms = capability(0, 0, 8)
  #expect(word(algorithms, 6, 4) == 0)
  #expect(word(algorithms, 15, 4) == 8)
  #expect(word(algorithms, 19, 2) == 0x0001 && word(algorithms, 21, 4) == 9)
  #expect(word(algorithms, 25, 2) == 0x000b && word(algorithms, 27, 4) == 4)
  #expect(word(algorithms, 43, 2) == 0x0014 && word(algorithms, 45, 4) == 257)
  #expect(word(algorithms, 61, 2) == 0x0023 && word(algorithms, 63, 4) == 9)

  let fixedReply = capability(6, 0x100, 64)
  #expect(word(fixedReply, 6, 4) == 0)
  #expect(fixedReply[10] == 0 && word(fixedReply, 11, 4) == 6)
  let fixedCount = Int(word(fixedReply, 15, 4))
  #expect(fixedCount == 51)
  var fixed: [UInt64: UInt64] = [:]
  for i in 0..<fixedCount {
    fixed[word(fixedReply, 19 + i * 8, 4)] = word(fixedReply, 23 + i * 8, 4)
  }
  #expect(fixed[0x100] == 0x322e_3000)
  #expect(fixed[0x10b] == 0x0102_0304)
  #expect(fixed[0x10c] == 0x0506_0708)
  #expect(fixed[0x10d] == UInt64(VirtualTPM.nvBufferLimit))
  #expect(fixed[0x10e] == 4)
  #expect(fixed[0x110] == 0)
  #expect(fixed[0x111] == 0)
  #expect(fixed[0x112] == 24)
  #expect(fixed[0x113] == 3)
  #expect(fixed[0x115] == nil)
  #expect(fixed[0x116] == 8)
  #expect(fixed[0x117] == 2048)
  #expect(fixed[0x119] == 1)
  #expect(fixed[0x11e] == UInt64(VirtualTPM.commandLimit))
  #expect(fixed[0x11f] == UInt64(VirtualTPM.commandLimit))
  #expect(fixed[0x120] == 32)
  #expect(fixed[0x129] == 34)
  #expect(fixed[0x12a] == 34)
  #expect(fixed[0x12b] == 0)
  #expect(fixed[0x12c] == UInt64(VirtualTPM.nvBufferLimit))

  let pcrReply = capability(5, 0, 1)
  #expect(pcrReply[10] == 0 && word(pcrReply, 15, 4) == 1)
  #expect(Array(pcrReply[19..<25]) == [0, 11, 3, 0xff, 0xff, 0xff])
  let unpaginatedPcrReply = capability(5, 0, 0)
  #expect(unpaginatedPcrReply[10] == 0 && word(unpaginatedPcrReply, 15, 4) == 1)
  #expect(word(capability(5, 1, 1), 6, 4) == 0x2c4)

  let commandReply = capability(2, 0, 36)
  let commandCount = Int(word(commandReply, 15, 4))
  #expect(commandCount == 36)
  #expect(word(commandReply, 19, 4) == 0x0240_0128)
  #expect(word(commandReply, 23, 4) == 0x0240_0129)
  #expect(word(commandReply, 27, 4) == 0x0200_0130)
  let commands = Set((0..<commandCount).map { word(commandReply, 19 + $0 * 4, 4) & 0xffff })
  #expect(commands == [0x128, 0x129, 0x130, 0x132, 0x134, 0x135, 0x136, 0x137, 0x138, 0x139, 0x13a, 0x13c, 0x13d, 0x13e, 0x143, 0x144, 0x145, 0x148, 0x14c, 0x14e, 0x14f, 0x158, 0x15c, 0x165, 0x169, 0x173, 0x17a, 0x17b, 0x17c, 0x17d, 0x17e, 0x181, 0x182, 0x184, 0x185, 0x186])
}

/// TPM_CAP_HANDLES enumerates exactly the VM image's preprovisioned NV
/// indexes and live transient sequence objects in handle order, paginates by
/// the architectural property/count contract and reports empty handle
/// families as empty lists.
@Test func tpmCapabilityHandlesEnumerateExactlyTheHandleInventory() throws {
  let first = try #require(
    VirtualTPMNVIndex(index: 0x0100_0020, attributes: 0x0004_0000, data: [1], authorization: []))
  let second = try #require(
    VirtualTPMNVIndex(index: 0x0100_0010, attributes: 0x0004_0000, data: [2], authorization: []))
  var tpm = try #require(tpmFixture(indexes: [first, second]))
  _ = tpm.execute(startupClear())
  func capability(_ property: UInt32, _ count: UInt32) -> [UInt8] {
    tpm.execute(command(
      0x8001, 0x17a, be(1, 4) + be(UInt64(property), 4) + be(UInt64(count), 4)))
  }

  let pcrs = capability(0, 24)
  #expect(word(pcrs, 15, 4) == 24)
  #expect(word(pcrs, 19, 4) == 0)
  #expect(word(pcrs, 19 + 23 * 4, 4) == 23)
  #expect(word(capability(24, 8), 15, 4) == 0)

  let permanent = capability(0x4000_0000, 8)
  #expect(word(permanent, 15, 4) == 7)
  #expect((0..<7).map { word(permanent, 19 + $0 * 4, 4) } == [
    0x4000_0001, 0x4000_0007, 0x4000_0009, 0x4000_000a,
    0x4000_000b, 0x4000_000c, 0x4000_000d,
  ])
  #expect(word(capability(0xff00_0000, 8), 6, 4) == 0x2cb)

  let both = capability(0x0100_0000, 8)
  #expect(word(both, 6, 4) == 0)
  #expect(both[10] == 0 && word(both, 11, 4) == 1)
  #expect(word(both, 15, 4) == 2)
  #expect(word(both, 19, 4) == 0x0100_0010)
  #expect(word(both, 23, 4) == 0x0100_0020)

  let page = capability(0x0100_0000, 1)
  #expect(page[10] == 1 && word(page, 15, 4) == 1)
  #expect(word(page, 19, 4) == 0x0100_0010)
  let rest = capability(0x0100_0011, 8)
  #expect(rest[10] == 0 && word(rest, 15, 4) == 1)
  #expect(word(rest, 19, 4) == 0x0100_0020)
  #expect(word(capability(0x8000_0000, 8), 15, 4) == 0)

  let started = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b))
  #expect(word(started, 6, 4) == 0)
  let sequenceHandle = UInt32(word(started, 10, 4))
  let transient = capability(0x8000_0000, 8)
  #expect(word(transient, 15, 4) == 1)
  #expect(word(transient, 19, 4) == UInt64(sequenceHandle))
  #expect(word(capability(sequenceHandle + 1, 8), 15, 4) == 0)
}

/// TPM_CAP_PCR_PROPERTIES publishes the exact reset/save matrix of the
/// locality-zero profile, while empty capability families are empty lists
/// rather than unsupported-capability errors.
@Test func tpmCapabilityPcrPropertiesAndEmptyFamiliesUseCanonicalLists() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  func capability(_ cap: UInt32, _ property: UInt32, _ count: UInt32 = 8) -> [UInt8] {
    tpm.execute(command(
      0x8001, 0x17a, be(UInt64(cap), 4) + be(UInt64(property), 4) + be(UInt64(count), 4)))
  }

  let properties = capability(7, 0)
  #expect(word(properties, 6, 4) == 0)
  #expect(properties[10] == 0 && word(properties, 11, 4) == 7)
  #expect(word(properties, 15, 4) == 2)
  #expect(Array(properties[19..<27]) == [0, 0, 0, 0, 3, 0xff, 0xff, 0xff])
  #expect(Array(properties[27..<35]) == [0, 0, 0, 2, 3, 0, 0, 0x81])
  let onlyReset = capability(7, 1)
  #expect(word(onlyReset, 15, 4) == 1)
  #expect(Array(onlyReset[19..<27]) == [0, 0, 0, 2, 3, 0, 0, 0x81])
  #expect(word(capability(7, 3), 15, 4) == 0)

  let policies = capability(9, 0x4000_0000)
  #expect(word(policies, 6, 4) == 0)
  #expect(word(policies, 15, 4) == 4)
  #expect(Array(policies[19..<25]) == [0x40, 0, 0, 1, 0, 0x10])
  #expect(Array(policies[25..<31]) == [0x40, 0, 0, 0x0a, 0, 0x10])
  #expect(Array(policies[31..<37]) == [0x40, 0, 0, 0x0b, 0, 0x10])
  #expect(Array(policies[37..<43]) == [0x40, 0, 0, 0x0c, 0, 0x10])
  #expect(word(capability(9, 0), 6, 4) == 0x2c4)

  for cap in [UInt32(3), 4, 8, 10] {
    let empty = capability(cap, 0)
    #expect(word(empty, 6, 4) == 0)
    #expect(empty[10] == 0 && word(empty, 11, 4) == UInt64(cap))
    #expect(word(empty, 15, 4) == 0)
  }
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

/// The explicit machine reset boundary is the architectural `_TPM_Init`:
/// it advances resetCount, permits Startup(STATE), resumes the PCRs saved by
/// Shutdown(STATE), counts that restart and keeps the powered Clock continuous.
/// TPMS_TIME_INFO.time restarts at the reset boundary itself, so time spent
/// before Startup remains visible rather than being hidden by Startup.
@Test func tpmMachineResetResumesShutdownStateAndCountsTheRestart() throws {
  let clock = TPMClock()
  var tpm = try #require(tpmFixture(clock: clock))
  #expect(word(tpm.execute(startupClear()), 6, 4) == 0)
  let firstClock = tpm.execute(command(0x8001, 0x181, []))
  let firstResetCount = word(firstClock, 26, 4)
  let digest = [UInt8](repeating: 0x5a, count: 32)
  #expect(word(tpm.execute(extendPcrCommand(8, digest: digest)), 6, 4) == 0)
  let readCommand = command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3, 0, 1, 0])
  let measured = tpm.execute(readCommand)
  #expect(word(tpm.execute(command(0x8001, 0x145, [0, 1])), 6, 4) == 0)

  clock.advance(nanoseconds: 100_000_000)
  tpm.machineReset()
  #expect(word(tpm.execute(command(0x8001, 0x181, [])), 6, 4) != 0)
  clock.advance(nanoseconds: 25_000_000)
  #expect(word(tpm.execute(command(0x8001, 0x144, [0, 1])), 6, 4) == 0)
  let resumed = tpm.execute(readCommand)
  #expect(word(resumed, 6, 4) == 0)
  #expect(Array(resumed[30..<62]) == Array(measured[30..<62]))

  let restartedClock = tpm.execute(command(0x8001, 0x181, []))
  #expect(word(restartedClock, 26, 4) == firstResetCount + 1)
  #expect(word(restartedClock, 30, 4) == 1)
  #expect(word(restartedClock, 18, 8) == word(firstClock, 18, 8) + 125)
  #expect(word(restartedClock, 10, 8) == 25)
  #expect(restartedClock[34] == 1)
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
  // A zero-length selection at the end of the index is a valid empty read.
  let empty = largeTpm.execute(readCommand(0x0100_0021, size: 0, offset: 2048))
  #expect(word(empty, 6, 4) == 0)
  #expect(word(empty, 14, 2) == 0)
  #expect(empty.count == 21)
}

private func nvLockCommand(_ code: UInt32, index: UInt32, password: [UInt8] = []) -> [UInt8] {
  command(
    0x8002, code,
    be(UInt64(index), 4) + be(UInt64(index), 4) + passwordArea(password))
}

private func nvWriteCommand(
  index: UInt32, bytes: [UInt8], offset: UInt16 = 0, password: [UInt8] = [],
  authHandle: UInt32? = nil
) -> [UInt8] {
  let authorizing = authHandle ?? index
  return command(
    0x8002, 0x137,
    be(UInt64(authorizing), 4) + be(UInt64(index), 4) + passwordArea(password)
      + be(UInt64(bytes.count), 2) + bytes + be(UInt64(offset), 2))
}

private func nvReadAuthorizedCommand(
  _ authHandle: UInt32, index: UInt32, password: [UInt8], size: UInt16, offset: UInt16 = 0
) -> [UInt8] {
  command(
    0x8002, 0x14e,
    be(UInt64(authHandle), 4) + be(UInt64(index), 4) + passwordArea(password)
      + be(UInt64(size), 2) + be(UInt64(offset), 2))
}

/// TPM2_NV_Write merges zero or more octets. Even the empty merge is a
/// successful write and therefore initializes the index.
@Test func tpmNvWriteAllowsAnEmptyWriteAndMarksWritten() throws {
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_002f,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.authRead,
      data: [1, 2, 3, 4], authorization: []))
  var tpm = try #require(tpmFixture(indexes: [index]))
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_002f, bytes: [], offset: 4)), 6, 4) == 0)
  let read = tpm.execute(command(
    0x8002, 0x14e,
    be(0x0100_002f, 4) + be(0x0100_002f, 4) + passwordArea([]) + [0, 0, 0, 4]))
  #expect(word(read, 6, 4) == 0)
  #expect(word(read, 14, 2) == 0)
}

/// TPM2_NV_WriteLock is an authorized TPM state transition, not host policy:
/// it blocks later writes exactly once, a repeated lock is a no-op, and an
/// until-restart lock reopens only across the reset that Startup(CLEAR)
/// follows.
@Test func tpmNvWriteLockOwnsWritesUntilTheNextReset() throws {
  let attributes = VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.authRead
    | VirtualTPMNVIndex.writeUntilRestart | VirtualTPMNVIndex.written
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0030, attributes: attributes, data: [1, 2, 3, 4], authorization: []))
  var tpm = try #require(tpmFixture(indexes: [index]))
  _ = tpm.execute(startupClear())

  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0030, bytes: [9, 8, 7, 6])), 6, 4) == 0)
  #expect(word(tpm.execute(nvLockCommand(0x138, index: 0x0100_0030)), 6, 4) == 0)
  #expect(word(tpm.execute(nvLockCommand(0x138, index: 0x0100_0030)), 6, 4) == 0)
  // Credential validation is evaluated before the lock state: a bad
  // password is an authorization failure even though the index is already
  // locked. The index is not NO_DA, so this is session-1 TPM_RC_AUTH_FAIL.
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0030, bytes: [0, 0, 0, 0], password: [1])), 6, 4) == 0x98e)
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0030, bytes: [0, 0, 0, 0])), 6, 4) == 0x148)

  let publicReply = tpm.execute(command(0x8001, 0x169, be(0x0100_0030, 4)))
  #expect(word(publicReply, 18, 4) & UInt64(VirtualTPMNVIndex.writeLocked) != 0)

  _ = tpm.execute(command(0x8001, 0x145, [0, 0]))
  // Shutdown is not reset, so the lock survives it.
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0030, bytes: [0, 0, 0, 0])), 6, 4) == 0x148)

  // A locked until-restart index carried into the next machine generation
  // is opened by that generation's Startup(CLEAR), because startup is the
  // reset boundary of this virtual chip.
  let lockedAcrossReset = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0030,
      attributes: attributes | VirtualTPMNVIndex.writeLocked,
      data: [1, 2, 3, 4], authorization: []))
  var restarted = try #require(tpmFixture(indexes: [lockedAcrossReset]))
  _ = restarted.execute(startupClear())
  #expect(word(restarted.execute(nvWriteCommand(index: 0x0100_0030, bytes: [5, 4, 3, 2])), 6, 4) == 0)
}

/// TPM2_NV_ReadLock may lock even an unwritten index. The locked answer is
/// lock evidence rather than unwritten evidence, while Startup(CLEAR) drops
/// only the until-restart lock bit and never fabricates written data.
@Test func tpmNvReadLockHidesUnwrittenStateUntilReset() throws {
  let attributes = VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.authRead
    | VirtualTPMNVIndex.readUntilRestart
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0031, attributes: attributes, data: [1, 2, 3, 4], authorization: []))
  var tpm = try #require(tpmFixture(indexes: [index]))
  _ = tpm.execute(startupClear())

  func readCommand() -> [UInt8] {
    command(
      0x8002, 0x14e,
      be(0x0100_0031, 4) + be(0x0100_0031, 4) + passwordArea([]) + [0, 4, 0, 0])
  }
  #expect(word(tpm.execute(readCommand()), 6, 4) == 0x14a)
  #expect(word(tpm.execute(nvLockCommand(0x14f, index: 0x0100_0031)), 6, 4) == 0)
  #expect(word(tpm.execute(readCommand()), 6, 4) == 0x148)

  let lockedAcrossReset = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0031,
      attributes: attributes | VirtualTPMNVIndex.readLocked,
      data: [1, 2, 3, 4], authorization: []))
  var restarted = try #require(tpmFixture(indexes: [lockedAcrossReset]))
  _ = restarted.execute(startupClear())
  #expect(word(restarted.execute(readCommand()), 6, 4) == 0x14a)
}

/// Lock commands require the index authority they claim. A wrong password
/// leaves the public attributes unchanged and an index without the matching
/// lock attribute cannot be locked even by its correct authorization.
@Test func tpmNvLockRequiresExactAuthorityAndDeclaredBehavior() throws {
  let lockable = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0032,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.writeUntilRestart,
      data: [0, 0, 0, 0], authorization: [1, 2, 3]))
  let plain = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0033,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.written,
      data: [0, 0, 0, 0], authorization: []))
  var tpm = try #require(tpmFixture(indexes: [lockable, plain]))
  _ = tpm.execute(startupClear())

  #expect(word(tpm.execute(nvLockCommand(0x138, index: 0x0100_0032, password: [3, 2, 1])), 6, 4) == 0x98e)
  var publicReply = tpm.execute(command(0x8001, 0x169, be(0x0100_0032, 4)))
  #expect(word(publicReply, 18, 4) & UInt64(VirtualTPMNVIndex.writeLocked) == 0)
  #expect(word(tpm.execute(nvLockCommand(0x138, index: 0x0100_0032, password: [1, 2, 3])), 6, 4) == 0)

  #expect(word(tpm.execute(nvLockCommand(0x138, index: 0x0100_0033)), 6, 4) != 0)
  publicReply = tpm.execute(command(0x8001, 0x169, be(0x0100_0033, 4)))
  #expect(word(publicReply, 18, 4) & UInt64(VirtualTPMNVIndex.writeLocked) == 0)

  // A NO_DA index reports the same bad credential without DA side effects,
  // while an index whose AUTHWRITE bit is absent has no authValue available
  // for this operation at all. Both answers name session one.
  let noDAIndex = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0038,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.writeUntilRestart
        | VirtualTPMNVIndex.noDA,
      data: [0, 0, 0, 0], authorization: [1]))
  var noDATpm = try #require(tpmFixture(indexes: [noDAIndex]))
  _ = noDATpm.execute(startupClear())
  #expect(word(noDATpm.execute(nvLockCommand(0x138, index: 0x0100_0038, password: [2])), 6, 4) == 0x9a2)

  let unavailable = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0039,
      attributes: VirtualTPMNVIndex.writeUntilRestart,
      data: [0, 0, 0, 0], authorization: [1]))
  var unavailableTpm = try #require(tpmFixture(indexes: [unavailable]))
  _ = unavailableTpm.execute(startupClear())
  #expect(word(unavailableTpm.execute(nvLockCommand(0x138, index: 0x0100_0039, password: [1])), 6, 4) == 0x12f)
}

/// A write-define lock is persistent in tvmm's profile because runtime
/// undefine is deliberately absent: unlike an until-restart lock, Startup(CLEAR)
/// does not reopen it.
@Test func tpmNvWriteDefineLockSurvivesStartupClear() throws {
  let attributes = VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.writeDefine
    | VirtualTPMNVIndex.written | VirtualTPMNVIndex.writeLocked
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0036, attributes: attributes, data: [1, 2, 3, 4], authorization: []))
  var tpm = try #require(tpmFixture(indexes: [index]))
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0036, bytes: [0, 0, 0, 0])), 6, 4) == 0x148)
  let publicReply = tpm.execute(command(0x8001, 0x169, be(0x0100_0036, 4)))
  #expect(word(publicReply, 18, 4) & UInt64(VirtualTPMNVIndex.writeLocked) != 0)

  // Even TPMA_NV_WRITEDEFINE cannot strand an index that has never been
  // written: Startup(CLEAR) removes the lock in that case.
  let unwrittenAttributes = VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.writeDefine
    | VirtualTPMNVIndex.writeLocked
  let unwritten = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0037, attributes: unwrittenAttributes, data: [1, 2, 3, 4], authorization: []))
  var restarted = try #require(tpmFixture(indexes: [unwritten]))
  _ = restarted.execute(startupClear())
  #expect(word(restarted.execute(nvWriteCommand(index: 0x0100_0037, bytes: [0, 0, 0, 0])), 6, 4) == 0)
}

/// Startup(CLEAR) is also the non-volatile clear-at-restart boundary:
/// contents marked clear-at-restart become unwritten while their storage is
/// preserved underneath, and an ordinary index keeps its guest-visible bytes.
@Test func tpmStartupClearAppliesNonVolatileRestartSemantics() throws {
  let clearing = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0034,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.authRead
        | VirtualTPMNVIndex.clearAtRestart | VirtualTPMNVIndex.written,
      data: [9, 9, 9, 9], authorization: []))
  let persistent = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0035,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.authRead
        | VirtualTPMNVIndex.written,
      data: [7, 7, 7, 7], authorization: []))
  var tpm = try #require(tpmFixture(indexes: [clearing, persistent]))
  _ = tpm.execute(startupClear())

  func readCommand(_ index: UInt32) -> [UInt8] {
    command(
      0x8002, 0x14e,
      be(UInt64(index), 4) + be(UInt64(index), 4) + passwordArea([]) + [0, 4, 0, 0])
  }
  #expect(word(tpm.execute(readCommand(0x0100_0034)), 6, 4) == 0x14a)
  let persistentReply = tpm.execute(readCommand(0x0100_0035))
  #expect(word(persistentReply, 6, 4) == 0)
  #expect(Array(persistentReply[16..<20]) == [7, 7, 7, 7])
}

private func hex(_ bytes: [UInt8]) -> String {
  bytes.map { String(format: "%02x", $0) }.joined()
}

private func sequenceStartCommand(auth: [UInt8], algorithm: UInt16) -> [UInt8] {
  command(0x8001, 0x186, be(UInt64(auth.count), 2) + auth + be(UInt64(algorithm), 2))
}

private func sequenceUpdateCommand(_ handle: UInt32, password: [UInt8], bytes: [UInt8]) -> [UInt8] {
  command(
    0x8002, 0x15c,
    be(UInt64(handle), 4) + passwordArea(password) + be(UInt64(bytes.count), 2) + bytes)
}

private func sequenceCompleteCommand(
  _ handle: UInt32, password: [UInt8], bytes: [UInt8], hierarchy: UInt32
) -> [UInt8] {
  command(
    0x8002, 0x13e,
    be(UInt64(handle), 4) + passwordArea(password) + be(UInt64(bytes.count), 2) + bytes
      + be(UInt64(hierarchy), 4))
}

private func eventSequenceCompleteCommand(
  _ pcr: UInt32, _ handle: UInt32, bytes: [UInt8], sequencePassword: [UInt8] = []
) -> [UInt8] {
  func session(_ password: [UInt8]) -> [UInt8] {
    [64, 0, 0, 9, 0, 0, 0] + be(UInt64(password.count), 2) + password
  }
  let pcrSession = session([])
  let sequenceSession = session(sequencePassword)
  return command(
    0x8002, 0x185,
    be(UInt64(pcr), 4) + be(UInt64(handle), 4)
      + be(UInt64(pcrSession.count + sequenceSession.count), 4) + pcrSession + sequenceSession
      + be(UInt64(bytes.count), 2) + bytes)
}

/// TPM2_HashSequenceStart, TPM2_SequenceUpdate and TPM2_SequenceComplete
/// hash exactly the concatenation of their buffers: split and one-shot
/// measurement of the same bytes are the same digest, and a NULL hierarchy
/// completes with the architectural empty ticket.
@Test func tpmHashSequenceDigestsExactlyTheConcatenatedMessage() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let message = Array("the quick brown fox".utf8)

  let started = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b))
  #expect(word(started, 6, 4) == 0)
  let handle = UInt32(word(started, 10, 4))
  #expect(handle == 0x8000_0000)

  let updated = tpm.execute(sequenceUpdateCommand(handle, password: [], bytes: Array(message[0..<9])))
  #expect(word(updated, 6, 4) == 0)
  let completed = tpm.execute(
    sequenceCompleteCommand(handle, password: [], bytes: Array(message[9...]), hierarchy: 0x4000_0007))
  #expect(word(completed, 6, 4) == 0)
  #expect(word(completed, 10, 4) == UInt64(2 + 32 + 2 + 4 + 2))
  #expect(word(completed, 14, 2) == 32)
  #expect(hex(Array(completed[16..<48])) == hex(TPM2SHA256.hash(message)))
  // TPMT_TK_HASHCHECK for TPM_RH_NULL: hashcheck tag, null hierarchy, empty digest.
  #expect(word(completed, 48, 2) == 0x8024)
  #expect(word(completed, 50, 4) == 0x4000_0007)
  #expect(word(completed, 54, 2) == 0)

  // A completed sequence is gone: neither update nor a second completion
  // finds the handle again.
  #expect(word(tpm.execute(sequenceUpdateCommand(handle, password: [], bytes: [1])), 6, 4) != 0)
  #expect(word(tpm.execute(sequenceCompleteCommand(handle, password: [], bytes: [], hierarchy: 0x4000_0007)), 6, 4) != 0)
}

/// A one-shot hash sequence over the same bytes as TPM2_Hash produces the
/// same digest, and a hierarchy ticket binds the same proof construction.
@Test func tpmSequenceTicketMatchesOneShotHashTicket() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let message = Array("measured boot bytes".utf8)

  let oneShot = tpm.execute(
    command(0x8001, 0x17d, be(UInt64(message.count), 2) + message + [0, 0x0b] + be(0x4000_0001, 4)))
  #expect(word(oneShot, 6, 4) == 0)

  let started = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b))
  let handle = UInt32(word(started, 10, 4))
  _ = tpm.execute(sequenceUpdateCommand(handle, password: [], bytes: message))
  let completed = tpm.execute(
    sequenceCompleteCommand(handle, password: [], bytes: [], hierarchy: 0x4000_0001))
  #expect(word(completed, 6, 4) == 0)
  // Digest and ticket bytes are identical to the one-shot answer for the
  // same input and hierarchy.
  #expect(Array(completed[14..<48]) == Array(oneShot[10..<44]))
  #expect(Array(completed[48..<88]) == Array(oneShot[44...]))
}

/// Sign-safety evidence is first-buffer exact rather than a property of the
/// concatenated message: a first SequenceUpdate shorter than four bytes makes
/// the completion ticket the architectural NULL ticket even when the whole
/// message never opens with TPM_GENERATED_VALUE, while a first buffer of at
/// least four safe bytes receives hierarchy evidence.
@Test func tpmSequenceTicketsUseTheFirstBufferExactly() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let message = Array("safe measurement bytes".utf8)

  let started = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b))
  let shortHandle = UInt32(word(started, 10, 4))
  _ = tpm.execute(sequenceUpdateCommand(shortHandle, password: [], bytes: Array(message[0..<2])))
  let shortFirst = tpm.execute(
    sequenceCompleteCommand(shortHandle, password: [], bytes: Array(message[2...]), hierarchy: 0x4000_0001))
  #expect(word(shortFirst, 6, 4) == 0)
  #expect(word(shortFirst, 50, 4) == 0x4000_0007)
  #expect(word(shortFirst, 54, 2) == 0)

  let second = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b))
  let safeHandle = UInt32(word(second, 10, 4))
  _ = tpm.execute(sequenceUpdateCommand(safeHandle, password: [], bytes: Array(message[0..<4])))
  let safeFirst = tpm.execute(
    sequenceCompleteCommand(safeHandle, password: [], bytes: Array(message[4...]), hierarchy: 0x4000_0001))
  #expect(word(safeFirst, 6, 4) == 0)
  #expect(word(safeFirst, 50, 4) == 0x4000_0001)
  #expect(word(safeFirst, 54, 2) == 32)
  #expect(Array(safeFirst[16..<48]) == Array(shortFirst[16..<48]))
}

/// TPM_ALG_NULL starts an event sequence even when its authValue is not
/// empty. That value authorizes updates and completion exactly; it never
/// turns the object into an HMAC sequence, because HMAC sequences require a
/// keyed-hash object outside this machine profile.
@Test func tpmEventSequenceUsesItsAuthValueExactly() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let authorization = Array("event authorization".utf8)
  let message = Array("authorized event bytes".utf8)

  let started = tpm.execute(sequenceStartCommand(auth: authorization, algorithm: 0x0010))
  #expect(word(started, 6, 4) == 0)
  let handle = UInt32(word(started, 10, 4))

  // Authorization is the sequence's authValue: the empty password and a
  // wrong password are both refused before any byte enters the message.
  #expect(word(tpm.execute(sequenceUpdateCommand(handle, password: [], bytes: message)), 6, 4) == 0x9a2)
  #expect(word(tpm.execute(sequenceUpdateCommand(handle, password: [1], bytes: message)), 6, 4) == 0x9a2)
  #expect(word(tpm.execute(sequenceUpdateCommand(handle, password: authorization, bytes: Array(message[0..<11]))), 6, 4) == 0)

  // It is still an event sequence: SequenceComplete is the wrong mode, and
  // EventSequenceComplete rejects the wrong object authorization without
  // consuming the sequence.
  #expect(word(tpm.execute(sequenceCompleteCommand(handle, password: authorization, bytes: [], hierarchy: 0x4000_0007)), 6, 4) == 0x89 + 0x100)
  #expect(word(tpm.execute(eventSequenceCompleteCommand(8, handle, bytes: Array(message[11...]), sequencePassword: [])), 6, 4) == 0xaa2)
  let completed = tpm.execute(
    eventSequenceCompleteCommand(8, handle, bytes: Array(message[11...]), sequencePassword: authorization))
  #expect(word(completed, 6, 4) == 0)
  #expect(Array(completed[20..<52]) == TPM2SHA256.hash(message))
  // Two password authorizations produce two architectural response session
  // triplets after the parameter area.
  #expect(completed.count == 62)
  #expect(word(completed, 2, 4) == 62)
  #expect(Array(completed[52..<62]) == [0, 0, 1, 0, 0, 0, 0, 1, 0, 0])
}

/// An event sequence finishes only through TPM2_EventSequenceComplete: the
/// digest extends the named PCR exactly as TPM2_PCR_Event does, the answer
/// is the bank's digest list, and TPM2_SequenceComplete is the wrong mode
/// for it.
@Test func tpmEventSequenceExtendsTheNamedPCRWithItsDigest() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let message = Array("event bytes".utf8)

  let started = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x0010))
  #expect(word(started, 6, 4) == 0)
  let handle = UInt32(word(started, 10, 4))
  #expect(word(tpm.execute(sequenceUpdateCommand(handle, password: [], bytes: message)), 6, 4) == 0)

  // SequenceComplete refuses an event sequence without consuming it.
  // TPM_RC_MODE(0x89) with the first-handle parameter notation.
  #expect(word(tpm.execute(sequenceCompleteCommand(handle, password: [], bytes: [], hierarchy: 0x4000_0007)), 6, 4) == 0x89 + 0x100)

  let digest = TPM2SHA256.hash(message)
  let expectedPcr = TPM2SHA256.hash([UInt8](repeating: 0, count: 32) + digest)
  let completed = tpm.execute(eventSequenceCompleteCommand(8, handle, bytes: []))
  #expect(word(completed, 6, 4) == 0)
  #expect(word(completed, 10, 4) == 4 + 2 + 32)
  #expect(word(completed, 14, 4) == 1)
  #expect(word(completed, 18, 2) == 0x000b)
  #expect(Array(completed[20..<52]) == digest)

  // PCR 8 holds exactly the extension of the sequence digest.
  let read = tpm.execute(command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3, 0, 1, 0]))
  #expect(word(read, 6, 4) == 0)
  #expect(Array(read[30..<62]) == expectedPcr)

  // EventSequenceComplete on a plain hash sequence is equally the wrong mode.
  let plain = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b))
  let plainHandle = UInt32(word(plain, 10, 4))
  #expect(word(tpm.execute(eventSequenceCompleteCommand(8, plainHandle, bytes: [])), 6, 4) == 0x89 + 0x200)
}

/// TPM2_PCR_Event semantics carry over to TPM_RH_NULL: the null handle
/// measures the event bytes without extending any PCR.
@Test func tpmEventSequenceNullHandleMeasuresWithoutExtending() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let message = Array("measured but not extended".utf8)

  let started = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x0010))
  let handle = UInt32(word(started, 10, 4))
  _ = tpm.execute(sequenceUpdateCommand(handle, password: [], bytes: message))
  let completed = tpm.execute(eventSequenceCompleteCommand(0x4000_0007, handle, bytes: []))
  #expect(word(completed, 6, 4) == 0)
  #expect(Array(completed[20..<52]) == TPM2SHA256.hash(message))

  let read = tpm.execute(command(0x8001, 0x17e, [0, 0, 0, 1, 0, 11, 3, 0, 1, 0]))
  #expect(Array(read[30..<62]) == [UInt8](repeating: 0, count: 32))
}

/// The transient object inventory is bounded and explicit: a fifth sequence
/// is TPM_RC_OBJECT_MEMORY, and TPM2_FlushContext returns the slot exactly,
/// with the handle handed out again in order.
@Test func tpmSequenceInventoryIsBoundedAndFlushable() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  var handles: [UInt32] = []
  for slot in 0..<4 {
    let started = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b))
    #expect(word(started, 6, 4) == 0)
    handles.append(UInt32(word(started, 10, 4)))
    #expect(handles[slot] == 0x8000_0000 + UInt32(slot))
  }
  #expect(word(tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b)), 6, 4) == 0x902)

  // Flushing a live sequence succeeds emptily; flushing it again or a
  // non-sequence handle is the handle error.
  let flush = tpm.execute(command(0x8001, 0x165, be(UInt64(handles[1]), 4)))
  #expect(flush.count == 10 && word(flush, 6, 4) == 0)
  #expect(word(tpm.execute(command(0x8001, 0x165, be(UInt64(handles[1]), 4))), 6, 4) != 0)
  #expect(word(tpm.execute(command(0x8001, 0x165, be(0x0100_0001, 4))), 6, 4) != 0)

  let restarted = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b))
  #expect(word(restarted, 6, 4) == 0)
  #expect(UInt32(word(restarted, 10, 4)) == handles[1])
}

/// Shutdown and the machine reset boundary both end every live sequence:
/// the handle the guest held is a plain handle error afterwards, never a
/// silently continued measurement.
@Test func tpmSequencesEndAtShutdownAndReset() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  let started = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b))
  let handle = UInt32(word(started, 10, 4))
  _ = tpm.execute(sequenceUpdateCommand(handle, password: [], bytes: [1, 2, 3]))

  #expect(word(tpm.execute(command(0x8001, 0x145, [0, 1])), 6, 4) == 0)
  #expect(word(tpm.execute(sequenceUpdateCommand(handle, password: [], bytes: [4])), 6, 4) != 0)

  let restarted = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b))
  let second = UInt32(word(restarted, 10, 4))
  tpm.machineReset()
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(sequenceUpdateCommand(second, password: [], bytes: [4])), 6, 4) != 0)
}

/// A snapshot carries a paused measurement whole: the restored TPM
/// continues the same sequence object to exactly the digest of the whole
/// message, and the encode/decode round trip validates exactly.
@Test func tpmSequenceStateCrossesSnapshotsWhole() throws {
  var source = try #require(tpmFixture())
  _ = source.execute(startupClear())
  let message = Array("a measurement interrupted by migration".utf8)

  let started = source.execute(sequenceStartCommand(auth: [7, 7], algorithm: 0x000b))
  let handle = UInt32(word(started, 10, 4))
  _ = source.execute(sequenceUpdateCommand(handle, password: [7, 7], bytes: Array(message[0..<11])))

  var writer = StateWriter()
  source.encodeState(into: &writer)
  var restored = try #require(tpmFixture())
  var reader = StateReader(writer.bytes)
  #expect(restored.restoreState(from: &reader) && reader.finished)

  let completed = restored.execute(
    sequenceCompleteCommand(handle, password: [7, 7], bytes: Array(message[11...]), hierarchy: 0x4000_0007))
  #expect(word(completed, 6, 4) == 0)
  #expect(hex(Array(completed[16..<48])) == hex(TPM2SHA256.hash(message)))

  // A record truncated inside the sequence section is refused whole rather
  // than partially installed.
  var shortReader = StateReader(Array(writer.bytes.dropLast(3)))
  var refused = try #require(tpmFixture())
  let refusedOutcome = refused.restoreState(from: &shortReader)
  #expect(!refusedOutcome)
}

/// TPM2_ReadClock answers at its architectural command code; the
/// ECC_Parameters code it once mistakenly shared is an unsupported command.
@Test func tpmReadClockAnswersAtTheArchitecturalCommandCode() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(command(0x8001, 0x178, [])), 6, 4) == 0x143)
  let read = tpm.execute(command(0x8001, 0x181, []))
  #expect(word(read, 6, 4) == 0)
  #expect(read.count == 35)
}

/// TPM2_HashSequenceStart validates exactly: algorithms outside the profile
/// are the hash parameter error, trailing or missing bytes are size errors,
/// and sessions are not part of the command.
@Test func tpmHashSequenceStartValidatesExactly() throws {
  var tpm = try #require(tpmFixture())
  _ = tpm.execute(startupClear())
  // TPM_ALG_SHA1 is outside this profile's one-bank inventory.
  #expect(word(tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x0004)), 6, 4) == 0x83 + 0x40 + 0x200)
  // Trailing bytes after the algorithm word.
  let trailing = command(0x8001, 0x186, [0, 0, 0, 0x0b, 0])
  #expect(word(tpm.execute(trailing), 6, 4) != 0)
  // A sessioned start is not the command's shape.
  let sessioned = command(0x8002, 0x186, [0, 0, 0, 0x0b])
  #expect(word(tpm.execute(sessioned), 6, 4) == 0x145)
  // Slot-zero handles come back in order after the whole inventory cycles.
  for _ in 0..<4 {
    _ = tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b))
  }
  #expect(word(tpm.execute(sequenceStartCommand(auth: [], algorithm: 0x000b)), 6, 4) == 0x902)
}

/// TPM2_NV_SetBits joins mask bits into a bit-field index exactly: an
/// unwritten index starts from zero regardless of its undefined storage, set
/// bits in the mask stick, clear mask bits change nothing, ordinary write
/// refuses the index, and reading back shows the union with the written bit set.
@Test func tpmNVSetBitsUnionsExactlyAndRefusesOrdinaryWrite() throws {
  let bitsIndex = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0040,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.authRead
        | (VirtualTPMNVIndex.bits << 4),
      data: [UInt8](repeating: 0xff, count: 8), authorization: []))
  var tpm = try #require(tpmFixture(indexes: [bitsIndex]))
  _ = tpm.execute(startupClear())

  func setBits(_ mask: [UInt8]) -> [UInt8] {
    command(
      0x8002, 0x135,
      be(0x0100_0040, 4) + be(0x0100_0040, 4) + passwordArea([]) + mask)
  }
  #expect(word(tpm.execute(setBits([0, 0, 0, 0, 0, 0, 0, 0x0a])), 6, 4) == 0)
  #expect(word(tpm.execute(setBits([0, 0, 0, 0, 0, 0, 0, 0x05])), 6, 4) == 0)

  let read = tpm.execute(
    command(
      0x8002, 0x14e,
      be(0x0100_0040, 4) + be(0x0100_0040, 4) + passwordArea([]) + [0, 8, 0, 0]))
  #expect(word(read, 6, 4) == 0)
  #expect(Array(read[16..<24]) == [0, 0, 0, 0, 0, 0, 0, 0x0f])

  // TPM2_NV_Write is not a bit field's write path.
  let write = tpm.execute(
    command(
      0x8002, 0x137,
      be(0x0100_0040, 4) + be(0x0100_0040, 4) + passwordArea([])
        + [0, 8, 0, 0, 0, 0, 0, 0, 0, 0] + [0, 0]))
  #expect(word(write, 6, 4) == 0x82)
}

/// TPM2_NV_Extend chains exactly as a PCR does over the index's own storage:
/// an unwritten index starts from a zero digest regardless of its undefined
/// storage, each extension hashes the old contents concatenated with the
/// extend data, and the chain commits to order.
@Test func tpmNVExtendChainsInOrder() throws {
  let extendIndex = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0041,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.authRead
        | (VirtualTPMNVIndex.extend << 4),
      data: [UInt8](repeating: 0xff, count: 32), authorization: []))
  var tpm = try #require(tpmFixture(indexes: [extendIndex]))
  _ = tpm.execute(startupClear())

  func nvExtend(_ bytes: [UInt8]) -> [UInt8] {
    command(
      0x8002, 0x136,
      be(0x0100_0041, 4) + be(0x0100_0041, 4) + passwordArea([])
        + be(UInt64(bytes.count), 2) + bytes)
  }
  #expect(word(tpm.execute(nvExtend([1, 2, 3])), 6, 4) == 0)
  #expect(word(tpm.execute(nvExtend([4, 5])), 6, 4) == 0)

  var expected = TPM2SHA256.hash([UInt8](repeating: 0, count: 32) + [1, 2, 3])
  expected = TPM2SHA256.hash(expected + [4, 5])
  let read = tpm.execute(
    command(
      0x8002, 0x14e,
      be(0x0100_0041, 4) + be(0x0100_0041, 4) + passwordArea([]) + [0, 32, 0, 0]))
  #expect(word(read, 6, 4) == 0)
  #expect(Array(read[16..<48]) == expected)

  // Order is committed: the reversed chain is a different value.
  var reversed = TPM2SHA256.hash([UInt8](repeating: 0, count: 32) + [4, 5])
  reversed = TPM2SHA256.hash(reversed + [1, 2, 3])
  #expect(reversed != expected)

  // An ordinary write and an increment are not an extend index's write path.
  let write = tpm.execute(
    command(
      0x8002, 0x137,
      be(0x0100_0041, 4) + be(0x0100_0041, 4) + passwordArea([])
        + be(32, 2) + [UInt8](repeating: 1, count: 32) + [0, 0]))
  #expect(word(write, 6, 4) == 0x82)
  #expect(word(tpm.execute(command(
    0x8002, 0x134,
    be(0x0100_0041, 4) + be(0x0100_0041, 4) + passwordArea([]))), 6, 4) == 0x282)
}

/// Persistent attestation keys are machine-image objects: their public area
/// is readable, its SHA-256 Name is derived rather than supplied, persistent
/// handle enumeration is exact and malformed provisioning facts refuse
/// composition before a guest can observe a half-key.
@Test func tpmAttestationKeyReadPublicAndEnumerationAreExact() throws {
  let key = TPMAttestationKey()
  var tpm = try #require(tpmFixture(attestationKeys: [key]))
  _ = tpm.execute(startupClear())

  let reply = tpm.execute(command(0x8001, 0x173, be(UInt64(key.handle), 4)))
  #expect(word(reply, 6, 4) == 0)
  #expect(reply.count == 10 + 2 + key.publicArea.count + 36 + 36)
  #expect(word(reply, 10, 2) == UInt64(key.publicArea.count))
  let publicEnd = 12 + key.publicArea.count
  #expect(Array(reply[12..<publicEnd]) == key.publicArea)
  #expect(word(reply, publicEnd, 2) == 34)
  #expect(word(reply, publicEnd + 2, 2) == 0x000b)
  #expect(Array(reply[(publicEnd + 4)..<(publicEnd + 36)]) == TPM2SHA256.hash(key.publicArea))
  #expect(Array(reply[(publicEnd + 36)..<(publicEnd + 72)]) == key.qualifiedName)

  let handles = tpm.execute(
    command(0x8001, 0x17a, be(1, 4) + be(0x8100_0000, 4) + be(4, 4)))
  #expect(word(handles, 6, 4) == 0)
  #expect(word(handles, 15, 4) == 1)
  #expect(word(handles, 19, 4) == UInt64(key.handle))
  #expect(word(tpm.execute(command(0x8001, 0x173, be(0x8100_0002, 4))), 6, 4) == 0x18b)

  #expect(tpmFixture(attestationKeys: [TPMAttestationKey(handle: 0x8000_0000)]) == nil)
  #expect(tpmFixture(attestationKeys: [key, key]) == nil)
  #expect(tpmFixture(attestationKeys: [TPMAttestationKey(scheme: nil)]) == nil)
  #expect(
    tpmFixture(attestationKeys: [
      TPMAttestationKey(publicArea: rsaAttestationPublicArea(nullScheme: true))
    ]) == nil)
  #expect(
    tpmFixture(attestationKeys: [TPMAttestationKey(publicArea: [0, 4, 0, 0x0b, 0, 0, 0, 0])])
      == nil)
  // An ECC object cannot carry an RSA default scheme even when its provider
  // would answer the selector: object family and evidence family must agree.
  #expect(
    tpmFixture(attestationKeys: [TPMAttestationKey(publicArea: eccAttestationPublicArea())])
      == nil)
  var truncatedPublicArea = rsaAttestationPublicArea()
  truncatedPublicArea.removeLast()
  #expect(tpmFixture(attestationKeys: [TPMAttestationKey(publicArea: truncatedPublicArea)]) == nil)

  var reservedAttribute = rsaAttestationPublicArea()
  reservedAttribute[7] |= 1
  #expect(tpmFixture(attestationKeys: [TPMAttestationKey(publicArea: reservedAttribute)]) == nil)
  var x509Signer = rsaAttestationPublicArea()
  x509Signer[5] |= 8
  #expect(tpmFixture(attestationKeys: [TPMAttestationKey(publicArea: x509Signer)]) != nil)
  var restrictedNull = rsaAttestationPublicArea(nullScheme: true)
  restrictedNull[5] |= 1
  #expect(
    tpmFixture(attestationKeys: [
      TPMAttestationKey(publicArea: restrictedNull, scheme: nil)
    ]) == nil)
  var restrictedConcrete = rsaAttestationPublicArea()
  restrictedConcrete[5] |= 1
  #expect(tpmFixture(attestationKeys: [TPMAttestationKey(publicArea: restrictedConcrete)]) != nil)
  var decryptingSigner = rsaAttestationPublicArea()
  decryptingSigner[5] |= 2
  #expect(tpmFixture(attestationKeys: [TPMAttestationKey(publicArea: decryptingSigner)]) == nil)
  var decryptingRestrictedSigner = rsaAttestationPublicArea(nullScheme: true)
  decryptingRestrictedSigner[5] |= 3
  #expect(
    tpmFixture(attestationKeys: [
      TPMAttestationKey(publicArea: decryptingRestrictedSigner, scheme: nil)
    ]) == nil)
}

/// TPM2_Certify signs the certified object's exact Name and qualified Name
/// in the canonical TPMS_ATTEST envelope. Both object authorizations are
/// independent password sessions in handle order, and both response session
/// triplets follow the evidence exactly.
@Test func tpmCertifyProducesCanonicalObjectAttestation() throws {
  let signerName: [UInt8] = [0, 34, 0, 0x0b] + (0..<32).map { UInt8(0x40 + $0) }
  let objectName: [UInt8] = [0, 34, 0, 0x0b] + (0..<32).map { UInt8(0x80 + $0) }
  let signer = TPMAttestationKey(qualifiedName: signerName)
  let object = TPMAttestationKey(
    handle: 0x8100_0002, authorization: [1], qualifiedName: objectName)
  let clock = TPMClock()
  var tpm = try #require(
    tpmFixture(clock: clock, attestationKeys: [signer, object], firmwareVersion: 0x0102_0304))
  _ = tpm.execute(startupClear())
  clock.advance(nanoseconds: 3_000_000)

  let reply = tpm.execute(certifyCommand())
  #expect(word(reply, 6, 4) == 0)
  #expect(reply.count == 433)
  #expect(word(reply, 10, 4) == 409)
  #expect(word(reply, 14, 2) == 145)
  let attest = Array(reply[16..<161])
  #expect(word(attest, 0, 4) == 0xff54_4347)
  #expect(word(attest, 4, 2) == 0x8017)
  #expect(Array(attest[6..<42]) == signer.qualifiedName)
  #expect(word(attest, 42, 2) == 4)
  #expect(Array(attest[44..<48]) == [1, 2, 3, 4])
  #expect(word(attest, 48, 8) == 3)
  #expect(word(attest, 56, 4) == 1)
  #expect(word(attest, 60, 4) == 0)
  #expect(attest[64] == 1)
  #expect(word(attest, 65, 8) == 0x0102_0304)
  let expectedName = be(34, 2) + be(0x000b, 2) + TPM2SHA256.hash(object.publicArea)
  #expect(Array(attest[73..<109]) == expectedName)
  #expect(Array(attest[109..<145]) == object.qualifiedName)
  #expect(Array(reply[161..<423]) == signer.signature)
  #expect(Array(reply[423...]) == [0, 0, 1, 0, 0, 0, 0, 1, 0, 0])
  #expect(signer.signed.count == 1)
  #expect(signer.signed[0].attestation == attest)
  #expect(object.signed.isEmpty)
}

/// TPM_RH_NULL is a valid signing handle for the unsigned forms of Quote,
/// Certify and GetTime: the attestation remains complete, qualifiedSigner is
/// the four-octet Name of TPM_RH_NULL and TPMT_SIGNATURE is exactly
/// TPM_ALG_NULL. The null
/// handle's authValue is empty, its input scheme must be explicit, and its
/// common counter/firmware evidence receives the same owner-hierarchy privacy
/// mask the architecture specifies for unsigned evidence.
@Test func tpmNullSignerProducesUnsignedAttestationEvidence() throws {
  let object = TPMAttestationKey(
    handle: 0x8100_0002, authorization: [1],
    qualifiedName: [0, 34, 0, 0x0b] + [UInt8](repeating: 0x80, count: 32))
  var tpm = try #require(
    tpmFixture(
      entropy: TPMEntropy(Array(0..<64)), attestationKeys: [object], firmwareVersion: 0x0102_0304))
  _ = tpm.execute(startupClear())

  let quote = tpm.execute(
    quoteCommand(
      handle: 0x4000_0007, password: [], scheme: [0, 0x14, 0, 0x0b]))
  #expect(word(quote, 6, 4) == 0)
  #expect(quote.count == 137)
  #expect(word(quote, 14, 2) == 114)
  let quoteAttest = Array(quote[16..<130])
  #expect(Array(quoteAttest[6..<12]) == [0, 4, 0x40, 0, 0, 7])
  #expect(Array(quote[130..<132]) == [0, 0x10])
  #expect(word(tpm.execute(quoteCommand(handle: 0x4000_0007, password: [1])), 6, 4) == 0x9a2)
  #expect(word(tpm.execute(quoteCommand(handle: 0x4000_0007, password: [], scheme: [0, 0x10])), 6, 4) == 0x2d2)

  let certified = tpm.execute(
    certifyCommand(signer: 0x4000_0007, signerPassword: [], scheme: [0, 0x14, 0, 0x0b]))
  #expect(word(certified, 6, 4) == 0)
  #expect(certified.count == 143)
  #expect(word(certified, 14, 2) == 115)
  #expect(Array(certified[131..<133]) == [0, 0x10])
  #expect(object.signed.isEmpty)

  let time = tpm.execute(
    getTimeCommand(signer: 0x4000_0007, signerPassword: [], scheme: [0, 0x14, 0, 0x0b]))
  #expect(word(time, 6, 4) == 0)
  #expect(time.count == 104)
  #expect(word(time, 14, 2) == 76)
  let attest = Array(time[16..<92])
  #expect(Array(attest[6..<12]) == [0, 4, 0x40, 0, 0, 7])
  // The first entropy fixture bytes mint shProof. For the null handle Name
  // the first little-endian obfuscation words mask firmwareVersion,
  // resetCount and restartCount exactly; the time-specific copies remain
  // plaintext architectural evidence.
  #expect(word(attest, 26, 4) == 4_033_678_699)
  #expect(word(attest, 30, 4) == 2_061_383_869)
  #expect(word(attest, 35, 8) == 0x1165_366f_eb81_a8dd)
  #expect(word(attest, 59, 4) == 1)
  #expect(word(attest, 63, 4) == 0)
  #expect(word(attest, 68, 8) == 0x0102_0304)
  #expect(Array(time[92..<94]) == [0, 0x10])
}

/// TPM2_NV_GlobalWriteLock locks exactly the indexes marked TPMA_NV_GLOBALLOCK
/// under owner or platform provisioning authorization. The lock is visible to
/// the ordinary write path immediately, leaves other indexes writable and
/// follows the per-index restart persistence rules.
@Test func tpmNvGlobalWriteLockLocksOnlyMarkedIndexes() throws {
  let locked = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0044,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.globalLock,
      data: [0, 0, 0, 0], authorization: []))
  let plain = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0045, attributes: VirtualTPMNVIndex.authWrite,
      data: [0, 0, 0, 0], authorization: []))
  var tpm = try #require(tpmFixture(indexes: [locked, plain]))
  _ = tpm.execute(startupClear())

  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0044, bytes: [1])), 6, 4) == 0)
  let lock = provisionedCommand(
    0x132, authHandle: 0x4000_000c, password: [9, 8, 7], parameters: [])
  #expect(word(tpm.execute(lock), 6, 4) == 0)
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0044, bytes: [2])), 6, 4) == 0x148)
  #expect(
    word(
      tpm.execute(
        provisionedCommand(0x132, authHandle: 0x4000_0001, password: [], parameters: [])), 6, 4)
      == 0)
  #expect(
    word(
      tpm.execute(
        provisionedCommand(0x132, authHandle: 0x4000_0001, password: [1], parameters: [])), 6, 4)
      == 0x9a2)
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0045, bytes: [3])), 6, 4) == 0)
  #expect(
    word(
      tpm.execute(
        provisionedCommand(0x132, authHandle: 0x0100_0044, password: [], parameters: [])), 6, 4)
      == 0x18b)
  #expect(
    word(
      tpm.execute(
        provisionedCommand(0x132, authHandle: 0x4000_000c, password: [], parameters: [])), 6, 4)
      == 0x9a2)

  // Without WRITEDEFINE the lock is restart-visible rather than permanent:
  // Startup(CLEAR) reopens the index even though its written data remains.
  tpm.machineReset()
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0044, bytes: [4])), 6, 4) == 0)
}

/// Owner authorization is a first-class TPMI_RH_NV_AUTH source when the
/// index publishes ownerRead/ownerWrite. It uses the current rotated owner
/// credential exactly like platform authorization uses the platform one.
@Test func tpmNvOwnerAuthorizationUsesCurrentOwnerCredential() throws {
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0043,
      attributes: VirtualTPMNVIndex.ownerWrite | VirtualTPMNVIndex.ownerRead | VirtualTPMNVIndex.noDA,
      data: [0, 0, 0, 0], authorization: [9]))
  var tpm = try #require(tpmFixture(indexes: [index]))
  _ = tpm.execute(startupClear())

  #expect(
    word(tpm.execute(nvWriteCommand(index: 0x0100_0043, bytes: [1, 2], authHandle: 0x4000_0001)), 6, 4)
      == 0)
  let rotate = provisionedCommand(
    0x129, authHandle: 0x4000_0001, password: [], parameters: be(1, 2) + [7])
  #expect(word(tpm.execute(rotate), 6, 4) == 0)
  #expect(
    word(tpm.execute(nvWriteCommand(index: 0x0100_0043, bytes: [3], authHandle: 0x4000_0001)), 6, 4)
      == 0x9a2)
  #expect(
    word(
      tpm.execute(
        nvWriteCommand(index: 0x0100_0043, bytes: [3], password: [7], authHandle: 0x4000_0001)),
      6, 4) == 0)
  let read = tpm.execute(
    nvReadAuthorizedCommand(0x4000_0001, index: 0x0100_0043, password: [7], size: 4))
  #expect(word(read, 6, 4) == 0)
  #expect(word(read, 14, 2) == 4)
  #expect(Array(read[16..<20]) == [3, 2, 0, 0])
}

/// TPM2_NV_Certify attests the exact selected byte range with the NV index
/// Name, offset and counted contents in TPM_ST_ATTEST_NV. Its two independent
/// password sessions remain in handle order even though nvIndex itself has
/// no authorization slot.
@Test func tpmNVCertifyProducesCanonicalRangeAttestation() throws {
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0041,
      attributes: VirtualTPMNVIndex.authRead | VirtualTPMNVIndex.written | VirtualTPMNVIndex.noDA,
      data: [1, 2, 3, 4], authorization: [3]))
  let key = TPMAttestationKey()
  let clock = TPMClock()
  var tpm = try #require(
    tpmFixture(clock: clock, indexes: [index], attestationKeys: [key], firmwareVersion: 0x0102_0304))
  _ = tpm.execute(startupClear())
  clock.advance(nanoseconds: 3_000_000)

  let reply = tpm.execute(nvCertifyCommand())
  #expect(word(reply, 6, 4) == 0)
  #expect(reply.count == 403)
  #expect(word(reply, 10, 4) == 379)
  #expect(word(reply, 14, 2) == 115)
  let attest = Array(reply[16..<131])
  #expect(word(attest, 0, 4) == 0xff54_4347)
  #expect(word(attest, 4, 2) == 0x8014)
  #expect(Array(attest[6..<42]) == key.qualifiedName)
  #expect(word(attest, 42, 2) == 4)
  #expect(Array(attest[44..<48]) == [1, 2, 3, 4])
  #expect(word(attest, 48, 8) == 3)
  #expect(word(attest, 56, 4) == 1)
  #expect(word(attest, 60, 4) == 0)
  #expect(attest[64] == 1)
  #expect(word(attest, 65, 8) == 0x0102_0304)
  let expectedName = be(34, 2) + be(0x000b, 2) + TPM2SHA256.hash(index.publicArea())
  #expect(Array(attest[73..<109]) == expectedName)
  #expect(word(attest, 109, 2) == 1)
  #expect(word(attest, 111, 2) == 2)
  #expect(Array(attest[113..<115]) == [2, 3])
  #expect(Array(reply[131..<393]) == key.signature)
  #expect(Array(reply[393...]) == [0, 0, 1, 0, 0, 0, 0, 1, 0, 0])
  #expect(key.signed.count == 1)
  #expect(key.signed[0].attestation == attest)
}

/// The zero-size/zero-offset form is not an empty range: it is the separate
/// TPM_ST_ATTEST_NV_DIGEST evidence over the whole index, hashed with the
/// effective signing scheme's hash arm. Range, initialization and credential
/// failures are write-nothing and sign-nothing.
@Test func tpmNVCertifyDigestFormAndValidationAreExact() throws {
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0041,
      attributes: VirtualTPMNVIndex.authRead | VirtualTPMNVIndex.written | VirtualTPMNVIndex.noDA,
      data: [1, 2, 3, 4], authorization: [3]))
  let key = TPMAttestationKey()
  var tpm = try #require(tpmFixture(indexes: [index], attestationKeys: [key]))
  _ = tpm.execute(startupClear())

  let reply = tpm.execute(nvCertifyCommand(size: 0, offset: 0))
  #expect(word(reply, 6, 4) == 0)
  #expect(reply.count == 431)
  #expect(word(reply, 14, 2) == 143)
  let attest = Array(reply[16..<159])
  #expect(word(attest, 4, 2) == 0x801c)
  #expect(word(attest, 109, 2) == 32)
  #expect(Array(attest[111..<143]) == TPM2SHA256.hash([1, 2, 3, 4]))
  #expect(key.signed.count == 1)

  #expect(word(tpm.execute(nvCertifyCommand(size: 3, offset: 3)), 6, 4) == 0x146)
  #expect(word(tpm.execute(nvCertifyCommand(index: 0x0100_0042)), 6, 4) == 0x38b)
  #expect(word(tpm.execute(nvCertifyCommand(signer: 0x8100_0002)), 6, 4) == 0x18b)
  #expect(word(tpm.execute(nvCertifyCommand(signerPassword: [])), 6, 4) == 0x98e)
  #expect(word(tpm.execute(nvCertifyCommand(nvPassword: [])), 6, 4) == 0xaa2)
  #expect(key.signed.count == 1)

  let unwritten = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0042, attributes: VirtualTPMNVIndex.authRead | VirtualTPMNVIndex.noDA,
      data: [0], authorization: []))
  var unwrittenTpm = try #require(tpmFixture(indexes: [unwritten], attestationKeys: [key]))
  _ = unwrittenTpm.execute(startupClear())
  #expect(
    word(
      unwrittenTpm.execute(
        nvCertifyCommand(authHandle: 0x0100_0042, index: 0x0100_0042, nvPassword: [])), 6, 4)
      == 0x14a)
}

/// TPM2_GetTime produces the TPM_ST_ATTEST_TIME form exactly: the common
/// attestation clock evidence first, then uptime and a second plaintext
/// TPMS_CLOCK_INFO in TPMS_TIME_INFO, then plaintext firmwareVersion. Both
/// password sessions and both response triplets remain in handle order.
@Test func tpmGetTimeProducesCanonicalTimeAttestation() throws {
  let key = TPMAttestationKey()
  let clock = TPMClock()
  var tpm = try #require(
    tpmFixture(clock: clock, attestationKeys: [key], firmwareVersion: 0x0102_0304))
  _ = tpm.execute(startupClear())
  clock.advance(nanoseconds: 3_000_000)

  let reply = tpm.execute(getTimeCommand())
  #expect(word(reply, 6, 4) == 0)
  #expect(reply.count == 394)
  #expect(word(reply, 10, 4) == 370)
  #expect(word(reply, 14, 2) == 106)
  let attest = Array(reply[16..<122])
  #expect(word(attest, 0, 4) == 0xff54_4347)
  #expect(word(attest, 4, 2) == 0x8019)
  #expect(Array(attest[6..<42]) == key.qualifiedName)
  #expect(word(attest, 42, 2) == 4)
  #expect(Array(attest[44..<48]) == [1, 2, 3, 4])
  #expect(word(attest, 48, 8) == 3)
  #expect(word(attest, 56, 4) == 1)
  #expect(word(attest, 60, 4) == 0)
  #expect(attest[64] == 1)
  #expect(word(attest, 65, 8) == 0x0102_0304)
  #expect(word(attest, 73, 8) == 3)
  #expect(word(attest, 81, 8) == 3)
  #expect(word(attest, 89, 4) == 1)
  #expect(word(attest, 93, 4) == 0)
  #expect(attest[97] == 1)
  #expect(word(attest, 98, 8) == 0x0102_0304)
  #expect(Array(reply[122..<384]) == key.signature)
  #expect(Array(reply[384...]) == [0, 0, 1, 0, 0, 0, 0, 1, 0, 0])
  #expect(key.signed.count == 1)
  #expect(key.signed[0].attestation == attest)
}

/// GetTime's endorsement-hierarchy privacy authorization uses the current
/// rotated permanent credential, not its initial empty value. Handle and
/// signer validation still happen before any signing operation.
@Test func tpmGetTimeUsesCurrentEndorsementAuthorizationBeforeSigning() throws {
  let key = TPMAttestationKey()
  var tpm = try #require(tpmFixture(attestationKeys: [key]))
  _ = tpm.execute(startupClear())

  #expect(word(tpm.execute(getTimeCommand()), 6, 4) == 0)
  #expect(key.signed.count == 1)
  let rotate = provisionedCommand(
    0x129, authHandle: 0x4000_000b, password: [], parameters: be(1, 2) + [7])
  #expect(word(tpm.execute(rotate), 6, 4) == 0)
  #expect(word(tpm.execute(getTimeCommand()), 6, 4) == 0x9a2)
  #expect(word(tpm.execute(getTimeCommand(privacyPassword: [7])), 6, 4) == 0)
  #expect(key.signed.count == 2)

  #expect(word(tpm.execute(getTimeCommand(privacyHandle: 0x4000_0001, privacyPassword: [7])), 6, 4) == 0x18b)
  #expect(word(tpm.execute(getTimeCommand(signer: 0x8100_0002, privacyPassword: [7])), 6, 4) == 0x28b)
  #expect(word(tpm.execute(getTimeCommand(privacyPassword: [7], signerPassword: [])), 6, 4) == 0xa8e)
  #expect(word(tpm.execute(getTimeCommand(privacyPassword: [7], scheme: [0, 0x14, 0, 0x0c])), 6, 4) == 0x2d2)
  #expect(key.signed.count == 2)
}

/// Certify refuses before signing when either object credential is wrong,
/// either handle is unknown or the requested evidence scheme is inadmissible.
/// Session numbering remains architectural: the signing object's bad
/// authorization is session two, distinct from the certified object's.
@Test func tpmCertifyAuthorizationAndValidationHappenBeforeSigning() throws {
  let signer = TPMAttestationKey()
  let object = TPMAttestationKey(
    handle: 0x8100_0002, authorization: [1],
    qualifiedName: [0, 34, 0, 0x0b] + [UInt8](repeating: 0x80, count: 32))
  var tpm = try #require(tpmFixture(attestationKeys: [signer, object]))
  _ = tpm.execute(startupClear())

  #expect(word(tpm.execute(certifyCommand()), 6, 4) == 0)
  #expect(signer.signed.count == 1)
  #expect(word(tpm.execute(certifyCommand(objectPassword: [])), 6, 4) == 0x98e)
  #expect(word(tpm.execute(certifyCommand(signerPassword: [])), 6, 4) == 0xa8e)
  #expect(word(tpm.execute(certifyCommand(object: 0x8100_0003)), 6, 4) == 0x18b)
  #expect(word(tpm.execute(certifyCommand(signer: 0x8100_0003)), 6, 4) == 0x28b)
  #expect(word(tpm.execute(certifyCommand(scheme: [0, 0x14, 0, 0x0c])), 6, 4) == 0x2d2)
  #expect(signer.signed.count == 1)

  let malformed = TPMAttestationKey(signature: [0, 0x14, 0, 0x0b, 0, 2, 1])
  var malformedTpm = try #require(tpmFixture(attestationKeys: [malformed, object]))
  _ = malformedTpm.execute(startupClear())
  #expect(word(malformedTpm.execute(certifyCommand()), 6, 4) == 0x101)
  #expect(malformed.signed.count == 1)
}

/// The production key-provider adapter keeps provisioning facts immutable and
/// delegates only the private-key operation to its Sendable signing closure.
@Test func tpmAttestationKeyProviderAdaptsTheMachineOwnersSigner() throws {
  let scheme = try #require(VirtualTPMSignatureScheme(algorithm: 0x0014, hash: 0x000b))
  let signature = rsaAttestationSignature()
  let provider = VirtualTPMAttestationKeyProvider(
    handle: 0x8100_0001, hierarchy: .endorsement, authorization: [],
    publicArea: rsaAttestationPublicArea(),
    qualifiedName: [0, 34, 0, 0x0b] + [UInt8](repeating: 5, count: 32),
    defaultScheme: scheme, supportedSchemes: [scheme]
  ) { _, requested in
    requested == scheme ? signature : nil
  }
  #expect(provider.supports(scheme))
  #expect(provider.signAttestation([1, 2, 3], scheme: scheme) == signature)
  var tpm = try #require(tpmFixture(attestationKeys: [provider]))
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(quoteCommand(password: [], scheme: [0, 0x10])), 6, 4) == 0)
}

/// TPM2_Quote produces the complete TPMS_ATTEST evidence at the command
/// boundary: exact challenge bytes, integrated clock/counter/safe evidence,
/// machine firmware version, canonical PCR selection and the digest of the
/// selected PCR contents. The signer receives exactly those attestation
/// bytes, and the password-session trailer is the architectural empty nonce,
/// continueSession response attribute and empty authorization.
@Test func tpmQuoteProducesCanonicalAttestationEvidence() throws {
  let key = TPMAttestationKey(authorization: [])
  let clock = TPMClock()
  var tpm = try #require(
    tpmFixture(clock: clock, attestationKeys: [key], firmwareVersion: 0x0102_0304_0506_0708))
  _ = tpm.execute(startupClear())
  let extensionDigest = Array(0..<32).map(UInt8.init)
  _ = tpm.execute(extendPcrCommand(8, digest: extensionDigest))
  clock.advance(nanoseconds: 2_000_000)

  let qualifying = (0..<32).map { UInt8(0xa0 + $0) }
  let canonical = quoteCommand(password: [], qualifying: qualifying)
  #expect(canonical.count == 74)
  let reply = tpm.execute(canonical)
  #expect(word(reply, 6, 4) == 0)
  #expect(reply.count == 427)
  #expect(word(reply, 10, 4) == 408)
  #expect(Array(reply[(reply.count - 5)...]) == [0, 0, 1, 0, 0])
  #expect(word(reply, 14, 2) == 144)
  let attest = Array(reply[16..<160])
  #expect(word(attest, 0, 4) == 0xff54_4347)
  #expect(word(attest, 4, 2) == 0x8018)
  #expect(Array(attest[6..<42]) == key.qualifiedName)
  #expect(word(attest, 42, 2) == 32)
  #expect(Array(attest[44..<76]) == qualifying)
  #expect(word(attest, 76, 8) == 2)
  #expect(word(attest, 84, 4) == 1)
  #expect(word(attest, 88, 4) == 0)
  #expect(attest[92] == 1)
  #expect(word(attest, 93, 8) == 0x0102_0304_0506_0708)
  #expect(Array(attest[101..<110]) == [0, 0, 0, 1, 0, 0x0b, 2, 0, 0x1f])
  #expect(word(attest, 110, 2) == 32)
  let pcr8 = TPM2SHA256.hash([UInt8](repeating: 0, count: 32) + extensionDigest)
  let expectedPcrDigest = TPM2SHA256.hash(
    pcr8 + [UInt8](repeating: 0, count: 32 * 4))
  #expect(Array(attest[112..<144]) == expectedPcrDigest)
  #expect(Array(reply[160..<422]) == key.signature)
  #expect(key.signed.count == 1)
  #expect(key.signed[0].attestation == attest)
}

/// Owner-hierarchy attestation keys do not expose plaintext reset,
/// restart or firmware evidence: those fields are additively masked with
/// KDFa(SHA-256, shProof, "OBFUSCATE", qualifiedName, empty, 128). The
/// deterministic entropy fixture makes the first owner proof bytes 0...31,
/// yielding the exact masks asserted here for the fixture qualified name.
/// Endorsement and platform keys are identity hierarchies and keep plaintext
/// evidence without consuming entropy.
@Test func tpmQuoteObfuscatesOnlyOwnerHierarchyCounterEvidence() throws {
  let entropy = TPMEntropy(Array(0..<64))
  let ownerKey = TPMAttestationKey(hierarchy: .owner, authorization: [])
  var ownerTpm = try #require(
    tpmFixture(
      entropy: entropy, attestationKeys: [ownerKey], firmwareVersion: 0x0102_0304_0506_0708))
  _ = ownerTpm.execute(startupClear())
  let reply = ownerTpm.execute(quoteCommand(password: []))
  #expect(word(reply, 6, 4) == 0)
  let attest = Array(reply[16..<160])
  #expect(word(attest, 84, 4) == 0x9e3e_0c69)
  #expect(word(attest, 88, 4) == 0xdfab_22e5)
  #expect(word(attest, 93, 8) == 0x15d6_efde_c337_a625)
  #expect(entropy.calls == [32])

  for hierarchy in [VirtualTPMAttestationKeyHierarchy.endorsement, .platform] {
    let identityEntropy = TPMEntropy(Array(0..<64))
    let key = TPMAttestationKey(hierarchy: hierarchy, authorization: [])
    var tpm = try #require(
      tpmFixture(
        entropy: identityEntropy, attestationKeys: [key], firmwareVersion: 0x0102_0304_0506_0708))
    _ = tpm.execute(startupClear())
    let identityReply = tpm.execute(quoteCommand(password: []))
    #expect(word(identityReply, 6, 4) == 0)
    let identityAttest = Array(identityReply[16..<160])
    #expect(word(identityAttest, 84, 4) == 1)
    #expect(word(identityAttest, 88, 4) == 0)
    #expect(word(identityAttest, 93, 8) == 0x0102_0304_0506_0708)
    #expect(identityEntropy.calls.isEmpty)
  }

  let failingEntropy = TPMEntropy([])
  let failingKey = TPMAttestationKey(hierarchy: .owner, authorization: [])
  var failingTpm = try #require(
    tpmFixture(entropy: failingEntropy, attestationKeys: [failingKey]))
  _ = failingTpm.execute(startupClear())
  #expect(word(failingTpm.execute(quoteCommand(password: [])), 6, 4) == 0x101)
  #expect(failingKey.signed.isEmpty)
}

/// TPML_PCR_SELECTION is a list, not a single canonical entry. Entries are
/// digested in input order; duplicate SHA-256 bank entries therefore duplicate
/// their PCR bytes in the quote digest. An implemented hash with no allocated
/// PCR bank is architectural input too: its selection is attested with all
/// bits filtered clear and contributes nothing.
@Test func tpmQuoteFiltersAndOrdersMultiplePcrSelections() throws {
  let key = TPMAttestationKey(authorization: [])
  var tpm = try #require(tpmFixture(attestationKeys: [key]))
  _ = tpm.execute(startupClear())

  let mixedSelection = be(2, 4) + [0, 0x0b, 2, 0, 0x1f] + [0, 0x0c, 3, 0xff, 0xff, 0xff]
  let mixedReply = tpm.execute(quoteCommand(password: [], selection: mixedSelection))
  #expect(word(mixedReply, 6, 4) == 0)
  #expect(word(mixedReply, 14, 2) == 150)
  let mixedAttest = Array(mixedReply[16..<166])
  #expect(
    Array(mixedAttest[101..<116]) == be(2, 4) + [0, 0x0b, 2, 0, 0x1f]
      + [0, 0x0c, 3, 0, 0, 0])
  #expect(word(mixedAttest, 116, 2) == 32)
  #expect(
    Array(mixedAttest[118..<150]) == TPM2SHA256.hash([UInt8](repeating: 0, count: 32 * 5)))

  let duplicateSelection = be(2, 4) + [0, 0x0b, 2, 0, 0x1f] + [0, 0x0b, 2, 0, 0x1f]
  let duplicateReply = tpm.execute(quoteCommand(password: [], selection: duplicateSelection))
  #expect(word(duplicateReply, 6, 4) == 0)
  #expect(word(duplicateReply, 14, 2) == 149)
  let duplicateAttest = Array(duplicateReply[16..<165])
  #expect(Array(duplicateAttest[101..<115]) == duplicateSelection)
  #expect(word(duplicateAttest, 115, 2) == 32)
  #expect(
    Array(duplicateAttest[117..<149]) == TPM2SHA256.hash([UInt8](repeating: 0, count: 32 * 10)))

  let tooMany = be(4, 4)
    + [0, 0x0b, 2, 0, 0x1f] + [0, 0x0b, 2, 0, 0x1f]
    + [0, 0x0b, 2, 0, 0x1f] + [0, 0x0b, 2, 0, 0x1f]
  #expect(word(tpm.execute(quoteCommand(password: [], selection: tooMany)), 6, 4) == 0x3c4)
  #expect(word(tpm.execute(quoteCommand(password: [], selection: be(1, 4) + [0, 4, 2, 0, 0x1f])), 6, 4) == 0x3c3)
}

/// Quote authorization and validation reject before signing: the exact
/// object credential is required with architectural trailing-zero removal,
/// unsupported schemes are parameter errors, unknown objects are handle
/// errors and malformed signer output is a TPM failure rather than evidence.
@Test func tpmQuoteAuthorizationAndValidationHappenBeforeSigning() throws {
  let key = TPMAttestationKey()
  let alternate = try #require(VirtualTPMSignatureScheme(algorithm: 0x0014, hash: 0x000c))
  key.supported.append(alternate)
  var tpm = try #require(tpmFixture(attestationKeys: [key]))
  _ = tpm.execute(startupClear())

  #expect(word(tpm.execute(quoteCommand(password: [5, 6, 0, 0])), 6, 4) == 0)
  #expect(key.signed.count == 1)
  #expect(word(tpm.execute(quoteCommand(password: [5, 7])), 6, 4) == 0x98e)
  #expect(key.signed.count == 1)
  #expect(word(tpm.execute(quoteCommand(handle: 0x8100_0002)), 6, 4) == 0x18b)
  // Even a provider-supported RSA scheme is refused when the object's
  // non-NULL public-area scheme names a different exact default.
  #expect(word(tpm.execute(quoteCommand(scheme: [0, 0x14, 0, 0x0c])), 6, 4) == 0x2d2)
  #expect(word(tpm.execute(quoteCommand(scheme: [0, 0x18, 0, 0x0b])), 6, 4) == 0x2d2)
  #expect(word(tpm.execute(quoteCommand(selection: [0, 0, 0, 1, 0, 4, 2, 0, 0x1f])), 6, 4) == 0x3c3)
  #expect(key.signed.count == 1)

  let malformed = TPMAttestationKey(signature: [0, 0x14, 0, 0x0b, 0, 4, 1])
  var malformedTpm = try #require(tpmFixture(attestationKeys: [malformed]))
  _ = malformedTpm.execute(startupClear())
  #expect(word(malformedTpm.execute(quoteCommand()), 6, 4) == 0x101)

  var wrongModulusSize = rsaAttestationSignature()
  wrongModulusSize[5] = 0xff
  wrongModulusSize.removeLast()
  let wrongSize = TPMAttestationKey(signature: wrongModulusSize)
  var wrongSizeTpm = try #require(tpmFixture(attestationKeys: [wrongSize]))
  _ = wrongSizeTpm.execute(startupClear())
  #expect(word(wrongSizeTpm.execute(quoteCommand()), 6, 4) == 0x101)
}

/// A NULL signature scheme selects the provisioned object's default scheme
/// and is marshalled without a hash arm; the signed evidence and signature
/// still use the effective RSASSA/SHA-256 scheme exactly.
@Test func tpmQuoteNullSchemeUsesTheObjectsDefaultScheme() throws {
  let key = TPMAttestationKey()
  var tpm = try #require(tpmFixture(attestationKeys: [key]))
  _ = tpm.execute(startupClear())
  let reply = tpm.execute(quoteCommand(scheme: [0, 0x10]))
  #expect(word(reply, 6, 4) == 0)
  #expect(key.signed.count == 1)
  #expect(key.signed[0].scheme == VirtualTPMSignatureScheme(algorithm: 0x0014, hash: 0x000b))
  #expect(Array(reply[160..<422]) == key.signature)
}

/// The PCR digest in a quote uses the hash arm of the effective signing
/// scheme even though the PCR bank itself remains SHA-256. SHA-384 and
/// SHA-512 therefore change the TPM2B_DIGEST length and exact digest bytes.
@Test func tpmQuotePcrDigestFollowsTheSignatureSchemeHash() throws {
  for (hashSelector, digestBytes) in [(UInt16(0x000c), 48), (UInt16(0x000d), 64)] {
    let scheme = try #require(VirtualTPMSignatureScheme(algorithm: 0x0014, hash: hashSelector))
    let key = TPMAttestationKey(
      publicArea: rsaAttestationPublicArea(nullScheme: true),
      scheme: nil, signature: rsaAttestationSignature(hash: hashSelector))
    key.supported = [scheme]
    var tpm = try #require(tpmFixture(attestationKeys: [key]))
    _ = tpm.execute(startupClear())

    let reply = tpm.execute(quoteCommand(scheme: [0, 0x14] + be(UInt64(hashSelector), 2)))
    #expect(word(reply, 6, 4) == 0)
    #expect(word(reply, 14, 2) == UInt64(112 + digestBytes))
    let attest = Array(reply[16..<(16 + 112 + digestBytes)])
    #expect(word(attest, 110, 2) == UInt64(digestBytes))
    let concatenatedPcrs = [UInt8](repeating: 0, count: 32 * 5)
    let expected = hashSelector == 0x000c
      ? TPM2SHA512Family.hash384(concatenatedPcrs)
      : TPM2SHA512Family.hash512(concatenatedPcrs)
    #expect(Array(attest[112..<(112 + digestBytes)]) == expected)
    #expect(key.signed.count == 1)
    #expect(key.signed[0].attestation == attest)
  }
}

/// RSA-PSS is a distinct admitted evidence scheme rather than an alias for
/// RSASSA: Quote carries its exact selector and hash arm through scheme
/// selection, signer custody and modulus-sized signature validation.
@Test func tpmQuoteRsaPssUsesItsExactSignatureScheme() throws {
  let scheme = try #require(VirtualTPMSignatureScheme(algorithm: 0x0016, hash: 0x000b))
  let key = TPMAttestationKey(
    publicArea: rsaAttestationPublicArea(nullScheme: true), scheme: nil,
    signature: rsaAttestationSignature(algorithm: 0x0016))
  key.supported = [scheme]
  var tpm = try #require(tpmFixture(attestationKeys: [key]))
  _ = tpm.execute(startupClear())
  let reply = tpm.execute(quoteCommand(scheme: [0, 0x16, 0, 0x0b]))
  #expect(word(reply, 6, 4) == 0)
  try #require(key.signed.count == 1)
  #expect(key.signed[0].scheme == scheme)
  #expect(Array(reply[(reply.count - 5 - key.signature.count)..<(reply.count - 5)]) == key.signature)
}

/// ECC keys quote with ECDSA evidence: the complete signature has the two
/// nonempty scalar TPM2B fields of TPMT_SIGNATURE, and the object family is
/// enforced rather than inferred from whatever bytes the provider returns.
@Test func tpmQuoteEccKeyUsesCompleteEcdsaSignature() throws {
  let scheme = try #require(VirtualTPMSignatureScheme(algorithm: 0x0018, hash: 0x000b))
  let signature = [0, 0x18, 0, 0x0b] + be(32, 2) + [UInt8](repeating: 7, count: 32)
    + be(32, 2) + [UInt8](repeating: 8, count: 32)
  let key = TPMAttestationKey(
    publicArea: eccAttestationPublicArea(), scheme: scheme, signature: signature)
  var tpm = try #require(tpmFixture(attestationKeys: [key]))
  _ = tpm.execute(startupClear())
  let reply = tpm.execute(quoteCommand(scheme: [0, 0x10]))
  #expect(word(reply, 6, 4) == 0)
  #expect(key.signed.count == 1)
  #expect(key.signed[0].scheme == scheme)
  #expect(Array(reply[(reply.count - 5 - signature.count)..<(reply.count - 5)]) == signature)
}


/// Attestation objects are machine shape rather than guest state: snapshots
/// carry their public inventory and firmware evidence only so a record taken
/// with one provisioned object cannot be resumed as another signing object.
@Test func tpmAttestationKeyInventoryIsMachineShapeInSnapshots() throws {
  let key = TPMAttestationKey(authorization: [])
  var source = try #require(tpmFixture(attestationKeys: [key], firmwareVersion: 0x0102_0304))
  _ = source.execute(startupClear())
  var writer = StateWriter()
  source.encodeState(into: &writer)

  var matching = try #require(tpmFixture(attestationKeys: [key], firmwareVersion: 0x0102_0304))
  var matchingReader = StateReader(writer.bytes)
  #expect(matching.restoreState(from: &matchingReader) && matchingReader.finished)

  let otherName: [UInt8] = [0, 34, 0, 0x0b] + (0..<32).map { UInt8(0x60 + $0) }
  let other = TPMAttestationKey(authorization: [], qualifiedName: otherName)
  var foreign = try #require(tpmFixture(attestationKeys: [other], firmwareVersion: 0x0102_0304))
  var foreignReader = StateReader(writer.bytes)
  let foreignOutcome = foreign.restoreState(from: &foreignReader)
  #expect(!foreignOutcome)

  let ownerCopy = TPMAttestationKey(hierarchy: .owner, authorization: [])
  var wrongHierarchy = try #require(
    tpmFixture(attestationKeys: [ownerCopy], firmwareVersion: 0x0102_0304))
  var hierarchyReader = StateReader(writer.bytes)
  let hierarchyOutcome = wrongHierarchy.restoreState(from: &hierarchyReader)
  #expect(!hierarchyOutcome)

  var wrongFirmware = try #require(tpmFixture(attestationKeys: [key], firmwareVersion: 0x0102_0305))
  var firmwareReader = StateReader(writer.bytes)
  let firmwareOutcome = wrongFirmware.restoreState(from: &firmwareReader)
  #expect(!firmwareOutcome)
}

/// TPM_RH_NULL can quote without any provisioned key, so nonzero firmware
/// evidence is machine shape even in the zero-key inventory. The all-zero
/// legacy form remains the pre-attestation stopped-state record exactly.
@Test func tpmFirmwareEvidenceIsMachineShapeWithoutAttestationKeys() throws {
  var source = try #require(tpmFixture(firmwareVersion: 0x0102_0304))
  _ = source.execute(startupClear())
  var writer = StateWriter()
  source.encodeState(into: &writer)

  var matching = try #require(tpmFixture(firmwareVersion: 0x0102_0304))
  var matchingReader = StateReader(writer.bytes)
  #expect(matching.restoreState(from: &matchingReader) && matchingReader.finished)

  var zeroTarget = try #require(tpmFixture())
  var zeroTargetReader = StateReader(writer.bytes)
  let zeroTargetOutcome = zeroTarget.restoreState(from: &zeroTargetReader)
  #expect(!zeroTargetOutcome)

  var legacySource = try #require(tpmFixture())
  _ = legacySource.execute(startupClear())
  var legacyWriter = StateWriter()
  legacySource.encodeState(into: &legacyWriter)

  var legacyTarget = try #require(tpmFixture())
  var legacyReader = StateReader(legacyWriter.bytes)
  #expect(legacyTarget.restoreState(from: &legacyReader) && legacyReader.finished)

  var nonzeroTarget = try #require(tpmFixture(firmwareVersion: 0x0102_0304))
  var nonzeroReader = StateReader(legacyWriter.bytes)
  let nonzeroOutcome = nonzeroTarget.restoreState(from: &nonzeroReader)
  #expect(!nonzeroOutcome)
}

private func dictionaryAttackParametersCommand(
  maxTries: UInt32, recoveryTime: UInt32, lockoutRecovery: UInt32, password: [UInt8] = []
) -> [UInt8] {
  provisionedCommand(
    0x13a, authHandle: 0x4000_000a, password: password,
    parameters: be(UInt64(maxTries), 4) + be(UInt64(recoveryTime), 4)
      + be(UInt64(lockoutRecovery), 4))
}

private func dictionaryAttackLockResetCommand(password: [UInt8] = []) -> [UInt8] {
  provisionedCommand(0x139, authHandle: 0x4000_000a, password: password, parameters: [])
}

/// Ordinary DA protection counts NV authValue failures, locks even the
/// correct authValue at maxTries, and self-heals one count per powered
/// recovery interval rather than on successful authorization.
@Test func tpmDictionaryAttackCountsLocksAndSelfHealsNVAuthorization() throws {
  let clock = TPMClock()
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0060,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.authRead
        | VirtualTPMNVIndex.written,
      data: [0, 0, 0, 0], authorization: [1]))
  var tpm = try #require(tpmFixture(clock: clock, indexes: [index]))
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(dictionaryAttackParametersCommand(maxTries: 2, recoveryTime: 2, lockoutRecovery: 2)), 6, 4) == 0)

  func variableProperties() -> [UInt64: UInt64] {
    let reply = tpm.execute(command(
      0x8001, 0x17a, be(6, 4) + be(0x20e, 4) + be(5, 4)))
    #expect(word(reply, 6, 4) == 0)
    let count = Int(word(reply, 15, 4))
    #expect(count == 5)
    var values: [UInt64: UInt64] = [:]
    for entry in 0..<count {
      values[word(reply, 19 + entry * 8, 4)] = word(reply, 23 + entry * 8, 4)
    }
    return values
  }

  #expect(variableProperties() == [0x20e: 0, 0x20f: 2, 0x210: 2, 0x211: 2, 0x212: 0])
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0060, bytes: [9], password: [2])), 6, 4) == 0x98e)
  #expect(variableProperties()[0x20e] == 1)
  // DA recovery is powered time, not the owner-adjustable evidence Clock.
  #expect(word(tpm.execute(provisionedCommand(
    0x128, authHandle: 0x4000_000c, password: [9, 8, 7], parameters: be(100_000, 8))), 6, 4) == 0)
  #expect(variableProperties()[0x20e] == 1)
  // A successful authorization neither clears nor delays the unexpired
  // failure count; only lockout reset or powered time does.
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0060, bytes: [8], password: [1])), 6, 4) == 0)
  #expect(variableProperties()[0x20e] == 1)
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0060, bytes: [7], password: [2])), 6, 4) == 0x98e)
  #expect(variableProperties()[0x20e] == 2)
  // In lockout the correct authValue is not even compared. The failure is
  // LOCKOUT and failedTries does not keep increasing past maxTries.
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0060, bytes: [6], password: [1])), 6, 4) == 0x1221)
  #expect(variableProperties()[0x20e] == 2)

  clock.advance(nanoseconds: 2_000_000_000)
  #expect(variableProperties()[0x20e] == 1)
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0060, bytes: [5], password: [1])), 6, 4) == 0)
  clock.advance(nanoseconds: 2_000_000_000)
  #expect(variableProperties()[0x20e] == 0)
}

/// DA self-healing measures continuous powered time. An orderly reset keeps
/// the already accumulated recovery interval; power loss discards it and is
/// itself counted as one unexpired failure at Startup.
@Test func tpmDictionaryAttackRecoveryTimeCrossesOrderlyResetOnly() throws {
  let clock = TPMClock()
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0064,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.written,
      data: [0], authorization: [1]))
  var tpm = try #require(tpmFixture(clock: clock, indexes: [index]))
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(dictionaryAttackParametersCommand(maxTries: 3, recoveryTime: 2, lockoutRecovery: 1000)), 6, 4) == 0)
  func failedTries() -> UInt64 {
    let reply = tpm.execute(command(
      0x8001, 0x17a, be(6, 4) + be(0x20e, 4) + be(5, 4)))
    return word(reply, 23, 4)
  }
  func wrongAuthorization() {
    #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0064, bytes: [9], password: [2])), 6, 4) == 0x98e)
  }
  func startup() {
    #expect(word(tpm.execute(startupClear()), 6, 4) == 0)
  }

  wrongAuthorization()
  clock.advance(nanoseconds: 1_000_000_000)
  #expect(word(tpm.execute(command(0x8001, 0x145, [0, 0])), 6, 4) == 0)
  // Time that passes after Shutdown but before the reset is not continuous
  // powered time in the next machine epoch. Only the one second accumulated
  // before Shutdown crosses the orderly boundary.
  clock.advance(nanoseconds: 3_000_000_000)
  tpm.machineReset()
  startup()
  #expect(failedTries() == 1)
  clock.advance(nanoseconds: 999_000_000)
  #expect(failedTries() == 1)
  clock.advance(nanoseconds: 1_000_000)
  #expect(failedTries() == 0)

  wrongAuthorization()
  clock.advance(nanoseconds: 1_000_000_000)
  tpm.machineReset()
  startup()
  #expect(failedTries() == 2)
  clock.advance(nanoseconds: 1_000_000_000)
  #expect(failedTries() == 2)
  clock.advance(nanoseconds: 1_000_000_000)
  #expect(failedTries() == 1)
}

/// A DA failure after Shutdown has an anchor later than the powered time
/// carried into the next epoch. That future offset is part of the reference
/// arithmetic, not a reason to clamp the anchor at reset: healing resumes
/// exactly where the continuous-power interval would have reached zero.
@Test func tpmDictionaryAttackFailureAfterShutdownKeepsExactOrderlyAnchor() throws {
  let clock = TPMClock()
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0065,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.written,
      data: [0], authorization: [1]))
  var tpm = try #require(tpmFixture(clock: clock, indexes: [index]))
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(dictionaryAttackParametersCommand(maxTries: 3, recoveryTime: 2, lockoutRecovery: 1000)), 6, 4) == 0)
  func failedTries() -> UInt64 {
    let reply = tpm.execute(command(
      0x8001, 0x17a, be(6, 4) + be(0x20e, 4) + be(5, 4)))
    return word(reply, 23, 4)
  }

  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0065, bytes: [9], password: [2])), 6, 4) == 0x98e)
  clock.advance(nanoseconds: 1_000_000_000)
  #expect(word(tpm.execute(command(0x8001, 0x145, [0, 0])), 6, 4) == 0)
  clock.advance(nanoseconds: 500_000_000)
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0065, bytes: [8], password: [2])), 6, 4) == 0x98e)
  tpm.machineReset()
  #expect(word(tpm.execute(startupClear()), 6, 4) == 0)
  #expect(failedTries() == 2)
  clock.advance(nanoseconds: 2_400_000_000)
  #expect(failedTries() == 2)
  clock.advance(nanoseconds: 100_000_000)
  #expect(failedTries() == 1)
}

/// TPM_RH_LOCKOUT has its own recovery throttle: one bad lockoutAuth disables
/// it for lockoutRecovery, a correct value is LOCKOUT inside that interval,
/// and lockout reset then clears ordinary DA state when the interval expires.
@Test func tpmDictionaryAttackLockoutAuthIsThrottledAndRecovered() throws {
  let clock = TPMClock()
  var tpm = try #require(tpmFixture(clock: clock))
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(dictionaryAttackParametersCommand(maxTries: 3, recoveryTime: 1000, lockoutRecovery: 1)), 6, 4) == 0)

  // TPM_RH_LOCKOUT is the one DA-protected permanent entity wherever it
  // authorizes a command, not only in the two dictionary-attack controls.
  #expect(word(tpm.execute(provisionedCommand(
    0x129, authHandle: 0x4000_000a, password: [1], parameters: be(1, 2) + [7])), 6, 4) == 0x98e)
  #expect(word(tpm.execute(dictionaryAttackLockResetCommand()), 6, 4) == 0x1221)
  clock.advance(nanoseconds: 999_000_000)
  #expect(word(tpm.execute(dictionaryAttackLockResetCommand()), 6, 4) == 0x1221)
  clock.advance(nanoseconds: 1_000_000)
  #expect(word(tpm.execute(dictionaryAttackLockResetCommand()), 6, 4) == 0)

  #expect(word(tpm.execute(dictionaryAttackLockResetCommand(password: [1])), 6, 4) == 0x98e)
  clock.advance(nanoseconds: 1_000_000_000)
  #expect(word(tpm.execute(dictionaryAttackLockResetCommand()), 6, 4) == 0)

  // A zero lockoutRecovery disables timed self-healing of lockoutAuth. The
  // architectural reset plus Startup boundary is what makes it usable again.
  #expect(word(tpm.execute(dictionaryAttackParametersCommand(maxTries: 3, recoveryTime: 1000, lockoutRecovery: 0)), 6, 4) == 0)
  #expect(word(tpm.execute(dictionaryAttackLockResetCommand(password: [1])), 6, 4) == 0x98e)
  clock.advance(nanoseconds: 2_000_000_000)
  #expect(word(tpm.execute(dictionaryAttackLockResetCommand()), 6, 4) == 0x1221)
  tpm.machineReset()
  #expect(word(tpm.execute(startupClear()), 6, 4) == 0)
  #expect(word(tpm.execute(dictionaryAttackLockResetCommand()), 6, 4) == 0)
}

/// Startup accounts for power loss exactly once: the manufacturing state is
/// orderly, reset without Shutdown adds one unexpired failure and an
/// unchanged orderly Shutdown does not. This synchronous device commits an
/// authorization failure atomically, so the probe itself is the count. A
/// synchronous persistent NV write after Shutdown does not disturb orderly
/// evidence; volatile PCR mutation does.
@Test func tpmDictionaryAttackStartupAccountsForNonOrderlyPowerLoss() throws {
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0063,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.authRead
        | VirtualTPMNVIndex.written,
      data: [0, 0, 0, 0], authorization: [1]))
  var tpm = try #require(tpmFixture(indexes: [index]))
  func startup() {
    #expect(word(tpm.execute(startupClear()), 6, 4) == 0)
  }
  func failedTries() -> UInt64 {
    let reply = tpm.execute(command(
      0x8001, 0x17a, be(6, 4) + be(0x20e, 4) + be(5, 4)))
    return word(reply, 23, 4)
  }
  func shutdownClear() {
    #expect(word(tpm.execute(command(0x8001, 0x145, [0, 0])), 6, 4) == 0)
  }
  func powerCycle() {
    tpm.machineReset()
    startup()
  }

  startup()
  #expect(word(tpm.execute(dictionaryAttackParametersCommand(maxTries: 10, recoveryTime: 1000, lockoutRecovery: 1000)), 6, 4) == 0)
  #expect(failedTries() == 0)
  powerCycle()
  #expect(failedTries() == 1)

  shutdownClear()
  powerCycle()
  #expect(failedTries() == 1)

  shutdownClear()
  // This synchronous device commits a failed authorization atomically, so a
  // later power cycle cannot launder it. The wrong password is therefore an
  // immediate AUTH_FAIL even when it follows Shutdown.
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0063, bytes: [9], password: [2])), 6, 4) == 0x98e)
  powerCycle()
  #expect(failedTries() == 2)

  shutdownClear()
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0063, bytes: [8], password: [1])), 6, 4) == 0)
  powerCycle()
  #expect(failedTries() == 2)

  shutdownClear()
  #expect(word(tpm.execute(extendPcrCommand(8, digest: [UInt8](repeating: 7, count: 32))), 6, 4) == 0)
  powerCycle()
  #expect(failedTries() == 3)
}

/// DAStartup accounts for a power failure before startup-time powered time
/// may heal it. At maxTries that ordering matters: the count is already
/// saturated, Startup cannot increment it, and one completed recovery
/// interval then lowers it rather than being cancelled by a later increment.
@Test func tpmDictionaryAttackPowerFailureAccountingPrecedesStartupSelfHeal() throws {
  let clock = TPMClock()
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0062,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.written,
      data: [0], authorization: [1]))
  var tpm = try #require(tpmFixture(clock: clock, indexes: [index]))
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(dictionaryAttackParametersCommand(maxTries: 2, recoveryTime: 1, lockoutRecovery: 1000)), 6, 4) == 0)
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0062, bytes: [9], password: [2])), 6, 4) == 0x98e)
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0062, bytes: [8], password: [2])), 6, 4) == 0x98e)

  tpm.machineReset()
  clock.advance(nanoseconds: 1_000_000_000)
  // Pre-Startup commands are in the dark interval: this one fails without
  // consuming the completed powered interval whose healing must follow
  // Startup's power-failure accounting rather than precede it.
  #expect(word(tpm.execute(command(
    0x8001, 0x17a, be(6, 4) + be(0x20e, 4) + be(5, 4))), 6, 4) == 0x100)
  #expect(word(tpm.execute(startupClear()), 6, 4) == 0)
  let reply = tpm.execute(command(
    0x8001, 0x17a, be(6, 4) + be(0x20e, 4) + be(5, 4)))
  #expect(word(reply, 23, 4) == 1)
}

/// maxTries zero is an immediate lockout of DA-protected entities, while
/// recoveryTime zero disables ordinary failure accounting rather than
/// making every wrong password lock the chip.
@Test func tpmDictionaryAttackParametersZeroValuesHaveArchitecturalMeanings() throws {
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0061,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.authRead
        | VirtualTPMNVIndex.written,
      data: [0, 0, 0, 0], authorization: [1]))
  var tpm = try #require(tpmFixture(indexes: [index]))
  _ = tpm.execute(startupClear())

  #expect(word(tpm.execute(dictionaryAttackParametersCommand(maxTries: 0, recoveryTime: 0, lockoutRecovery: 1000)), 6, 4) == 0)
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0061, bytes: [1], password: [1])), 6, 4) == 0x1221)
  #expect(word(tpm.execute(dictionaryAttackParametersCommand(maxTries: 3, recoveryTime: 0, lockoutRecovery: 1000)), 6, 4) == 0)
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0061, bytes: [2], password: [2])), 6, 4) == 0x98e)
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0061, bytes: [3], password: [2])), 6, 4) == 0x98e)
  #expect(word(tpm.execute(nvWriteCommand(index: 0x0100_0061, bytes: [4], password: [1])), 6, 4) == 0)
}

/// Persistent attestation objects are DA-protected when TPMA_OBJECT.noDA is
/// clear. Setting noDA keeps the same wrong password a BAD_AUTH without DA
/// side effects, exactly as it does for a NO_DA NV index.
@Test func tpmDictionaryAttackAppliesToAttestationObjectsUnlessNoDA() throws {
  let key = TPMAttestationKey()
  var tpm = try #require(tpmFixture(attestationKeys: [key]))
  _ = tpm.execute(startupClear())
  #expect(word(tpm.execute(dictionaryAttackParametersCommand(maxTries: 1, recoveryTime: 1000, lockoutRecovery: 1000)), 6, 4) == 0)
  #expect(word(tpm.execute(quoteCommand(password: [5, 7])), 6, 4) == 0x98e)
  #expect(word(tpm.execute(quoteCommand()), 6, 4) == 0x1221)

  var noDAArea = rsaAttestationPublicArea()
  noDAArea[6] |= 0x04
  let noDAKey = TPMAttestationKey(publicArea: noDAArea)
  var noDATpm = try #require(tpmFixture(attestationKeys: [noDAKey]))
  _ = noDATpm.execute(startupClear())
  #expect(word(noDATpm.execute(quoteCommand(password: [5, 7])), 6, 4) == 0x9a2)
  #expect(word(noDATpm.execute(quoteCommand(password: [5, 7])), 6, 4) == 0x9a2)
  #expect(word(noDATpm.execute(quoteCommand()), 6, 4) == 0)
}

/// DA counters, parameters, recovery enablement and their logical-time
/// anchors are stopped-machine state. Migration carries the count without
/// crediting the time the machine was stopped.
@Test func tpmDictionaryAttackStateCrossesSnapshotsWithoutStoppedTimeCredit() throws {
  let clock = TPMClock()
  let index = try #require(
    VirtualTPMNVIndex(
      index: 0x0100_0062,
      attributes: VirtualTPMNVIndex.authWrite | VirtualTPMNVIndex.authRead
        | VirtualTPMNVIndex.written,
      data: [0, 0, 0, 0], authorization: [1]))
  var source = try #require(tpmFixture(clock: clock, indexes: [index]))
  _ = source.execute(startupClear())
  #expect(word(source.execute(dictionaryAttackParametersCommand(maxTries: 3, recoveryTime: 4, lockoutRecovery: 5)), 6, 4) == 0)
  #expect(word(source.execute(nvWriteCommand(index: 0x0100_0062, bytes: [9], password: [2])), 6, 4) == 0x98e)
  var writer = StateWriter()
  source.encodeState(into: &writer)
  // The host clock may move arbitrarily while the stopped state is in
  // transit. Neither Clock nor the DA timers derive time from that gap.
  clock.advance(nanoseconds: 10_000_000_000)

  var restored = try #require(tpmFixture(clock: clock, indexes: [index]))
  var reader = StateReader(writer.bytes)
  #expect(restored.restoreState(from: &reader) && reader.finished)
  func counter() -> UInt64 {
    let reply = restored.execute(command(
      0x8001, 0x17a, be(6, 4) + be(0x20e, 4) + be(5, 4)))
    return word(reply, 23, 4)
  }
  #expect(counter() == 1)
  clock.advance(nanoseconds: 4_000_000_000)
  #expect(counter() == 0)

  // Records written before DA protection existed end where TVA2 now begins.
  // They remain admissible with manufacturing parameters, but missing
  // orderly-shutdown evidence is conservatively non-orderly. The extension
  // marker prevents an enclosing FIFO record's next byte from being mistaken
  // for this optional core-state suffix.
  var legacySource = try #require(tpmFixture(clock: clock, indexes: [index]))
  _ = legacySource.execute(startupClear())
  var legacyWriter = StateWriter()
  legacySource.encodeState(into: &legacyWriter)
  legacyWriter.bytes.removeLast(56)
  var legacyTarget = try #require(tpmFixture(clock: clock, indexes: [index]))
  var legacyReader = StateReader(legacyWriter.bytes)
  #expect(legacyTarget.restoreState(from: &legacyReader) && legacyReader.finished)
  let legacyRunningReply = legacyTarget.execute(command(
    0x8001, 0x17a, be(6, 4) + be(0x20e, 4) + be(5, 4)))
  #expect(word(legacyRunningReply, 23, 4) == 0)
  legacyTarget.machineReset()
  #expect(word(legacyTarget.execute(startupClear()), 6, 4) == 0)
  let legacyReply = legacyTarget.execute(command(
    0x8001, 0x17a, be(6, 4) + be(0x20e, 4) + be(5, 4)))
  #expect(word(legacyReply, 23, 4) == 1)
  #expect(word(legacyReply, 31, 4) == 3)
  #expect(word(legacyReply, 39, 4) == 1000)
  #expect(word(legacyReply, 47, 4) == 1000)
}
