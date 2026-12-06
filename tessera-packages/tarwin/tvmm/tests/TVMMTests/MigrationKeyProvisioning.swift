import Testing

@testable import TVMM

private func migrationHexBytes(_ text: String) -> [UInt8] {
  var digits: [UInt8] = []
  for character in text.utf8 {
    let value: UInt8
    switch character {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): value = character - UInt8(ascii: "0")
    case UInt8(ascii: "a")...UInt8(ascii: "f"): value = character - UInt8(ascii: "a") + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): value = character - UInt8(ascii: "A") + 10
    default: continue
    }
    digits.append(value)
  }
  var bytes: [UInt8] = []
  var index = 0
  while index + 1 < digits.count {
    bytes.append(digits[index] << 4 | digits[index + 1])
    index += 2
  }
  return bytes
}

private func migrationBytes32(seed: UInt8) -> [UInt8] {
  (0..<32).map { seed &+ UInt8($0 * 7) }
}

private func migrationAttempt(epoch: UInt64 = 77, nonceSeed: UInt8 = 90) -> MigrationAttemptContext {
  let context = MigrationAttemptContext(
    epoch: epoch,
    machineIdentity: migrationBytes32(seed: 10),
    sourceHostIdentity: migrationBytes32(seed: 30),
    destinationHostIdentity: migrationBytes32(seed: 60),
    attemptNonce: migrationBytes32(seed: nonceSeed))
  return try! #require(context)
}

private func migrationExporter(seed: UInt8 = 3) -> MigrationChannelExporter {
  try! #require(MigrationChannelExporter(migrationBytes32(seed: seed)))
}

private func expectProvisioningFailure<Success>(
  _ result: Result<Success, MigrationKeyProvisioningError>,
  _ expected: MigrationKeyProvisioningError
) {
  switch result {
  case .success: Issue.record("provisioning succeeded where refusal was required")
  case .failure(let error): #expect(error == expected)
  }
}

@Test func hkdfMatchesRFC5869TestCase1() throws {
  let input = [UInt8](repeating: 0x0b, count: 22)
  let salt = migrationHexBytes("000102030405060708090a0b0c")
  let info = migrationHexBytes("f0f1f2f3f4f5f6f7f8f9")
  let pseudoRandomKey = MigrationHKDF.extract(salt: salt, inputKeyMaterial: input)
  #expect(
    pseudoRandomKey
      == migrationHexBytes(
        "077709362c2e32df0ddc3f0dc47bba63"
          + "90b6c73bb50f9c3122ec844ad7c2b3e5"))
  let output = try #require(
    MigrationHKDF.expand(pseudoRandomKey: pseudoRandomKey, info: info, length: 42))
  #expect(
    output
      == migrationHexBytes(
        "3cb25f25faacd57a90434f64d0362f2a"
          + "2d2d0a90cf1a5a4c5db02d56ecc4c5bf"
          + "34007208d5b887185865"))
}

@Test func provisionedKeysAreBoundToExactAttemptTranscript() throws {
  let exporter = migrationExporter()
  let firstContext = migrationAttempt()
  let secondContext = migrationAttempt(nonceSeed: 91)
  let first = try #require(provisionMigrationKeys(exporter: exporter, context: firstContext))
  let second = try #require(provisionMigrationKeys(exporter: exporter, context: secondContext))

  let payload = Array("exact migration evidence".utf8)
  let envelope = try #require(
    MigrationAuthentication.seal(
      key: first.authentication, stream: .memory, direction: .sourceToDestination,
      epoch: firstContext.epoch, sequence: 1, payload: payload))
  #expect(
    (try? MigrationAuthentication.openExact(
      key: first.authentication, stream: .memory, direction: .sourceToDestination,
      bytes: envelope).get()) != nil)
  switch MigrationAuthentication.openExact(
    key: second.authentication, stream: .memory, direction: .sourceToDestination,
    bytes: envelope)
  {
  case .success:
    Issue.record("a key from another attempt opened the first attempt's envelope")
  case .failure(let error):
    #expect(error == .authenticationFailed)
  }
  #expect(first.transcriptDigest != second.transcriptDigest)
  #expect(first.transcriptDigest == TPM2SHA256.hash(firstContext.canonicalBytes()))
}

@Test func provisioningLedgerAdmitsEachTranscriptExactlyOnce() throws {
  var ledger = try #require(MigrationKeyProvisioningLedger(capacity: 2))
  let exporter = migrationExporter()
  let firstContext = migrationAttempt()
  let secondContext = migrationAttempt(nonceSeed: 91)
  let thirdContext = migrationAttempt(nonceSeed: 92)

  switch ledger.provision(exporter: exporter, context: firstContext) {
  case .success: break
  case .failure(let error): Issue.record("first provision refused: \(error)")
  }
  #expect(ledger.isProvisioned(firstContext))
  expectProvisioningFailure(
    ledger.provision(exporter: exporter, context: firstContext), .duplicateAttempt)
  switch ledger.provision(exporter: exporter, context: secondContext) {
  case .success: break
  case .failure(let error): Issue.record("second provision refused: \(error)")
  }
  expectProvisioningFailure(
    ledger.provision(exporter: exporter, context: thirdContext), .ledgerFull)
  #expect(ledger.usedCount == 2)
  #expect(!ledger.isProvisioned(thirdContext))
}

@Test func malformedAttemptTranscriptsHaveNoProvisioningMeaning() {
  #expect(
    MigrationAttemptContext(
      epoch: 0, machineIdentity: migrationBytes32(seed: 1),
      sourceHostIdentity: migrationBytes32(seed: 2),
      destinationHostIdentity: migrationBytes32(seed: 3),
      attemptNonce: migrationBytes32(seed: 4)) == nil)
  #expect(
    MigrationAttemptContext(
      epoch: 1, machineIdentity: [UInt8](repeating: 0, count: 32),
      sourceHostIdentity: migrationBytes32(seed: 2),
      destinationHostIdentity: migrationBytes32(seed: 3),
      attemptNonce: migrationBytes32(seed: 4)) == nil)
  let same = migrationBytes32(seed: 8)
  #expect(
    MigrationAttemptContext(
      epoch: 1, machineIdentity: migrationBytes32(seed: 1),
      sourceHostIdentity: same, destinationHostIdentity: same,
      attemptNonce: migrationBytes32(seed: 4)) == nil)
  #expect(
    MigrationAttemptContext(
      epoch: 1, machineIdentity: migrationBytes32(seed: 1),
      sourceHostIdentity: migrationBytes32(seed: 2),
      destinationHostIdentity: migrationBytes32(seed: 3),
      attemptNonce: Array(migrationBytes32(seed: 4).dropLast())) == nil)
}
