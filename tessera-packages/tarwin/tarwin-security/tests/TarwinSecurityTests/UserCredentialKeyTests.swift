import XCTest

@testable import TarwinSecurity
import TarwinSecurityService

private final class UserKeyringFixture {
  let storage: UnsafeMutableBufferPointer<KeyringSlot>
  var keyring: KernelKeyring

  init(capacity: Int = 8) {
    storage = .allocate(capacity: capacity + 1)
    keyring = KernelKeyring(storage: storage)!
  }

  deinit { storage.deallocate() }
}

private func stretching(
  _ credential: [UInt8], _ salt: [UInt8], _ iterations: UInt32
) -> [UInt8]? {
  var output = [UInt8](repeating: 0, count: userCredentialKeyBytes)
  let done = credential.withUnsafeBytes { credential in
    salt.withUnsafeBytes { salt in
      output.withUnsafeMutableBytes {
        userCredentialStretch(
          credential: credential, salt: salt, iterations: iterations, into: $0)
      }
    }
  }
  return done ? output : nil
}

final class UserCredentialStretchTests: XCTestCase {
  /// The stretch matches independently derived PBKDF2-HMAC-SHA-256 output
  /// for the one-block case: a fixed credential, the 16 identity bytes as
  /// salt and the minimum iteration count.
  func testStretchMatchesIndependentDerivation() {
    let salt = [UInt8](0..<16)
    let key = stretching(Array("correct horse battery staple".utf8), salt, 1000)
    XCTAssertEqual(
      key?.map { String(format: "%02x", $0) }.joined(),
      "a69b179e3add3c1e0aaf227a0eb3aa2aa8645ab86fecf6ca00c17512697c719e")
  }

  /// A second independent vector with a binary credential.
  func testStretchMatchesIndependentDerivationWithBinaryCredential() {
    let key = stretching([UInt8](repeating: 0, count: 32), [UInt8](0..<16), 1000)
    XCTAssertEqual(
      key?.map { String(format: "%02x", $0) }.joined(),
      "c5b301b1fd61bced63f00642a2304ec674519fbd7cd83c4bc83dafe1743f9855")
  }

  func testStretchDependsOnCredentialSaltAndIterations() {
    let salt = [UInt8](0..<16)
    let base = stretching([1, 2, 3], salt, 1000)
    XCTAssertNotEqual(base, stretching([1, 2, 4], salt, 1000))
    XCTAssertNotEqual(base, stretching([1, 2, 3], [UInt8](1..<17), 1000))
    XCTAssertNotEqual(base, stretching([1, 2, 3], salt, 1001))
  }

  func testStretchRefusesBadInputsWithoutWriting() {
    var output = [UInt8](repeating: 0xcc, count: userCredentialKeyBytes)
    let refused = [UInt8]().withUnsafeBytes { empty in
      output.withUnsafeMutableBytes {
        userCredentialStretch(
          credential: empty, salt: empty, iterations: 1000, into: $0)
      }
    }
    XCTAssertFalse(refused)
    XCTAssertEqual(output, [UInt8](repeating: 0xcc, count: userCredentialKeyBytes))
  }

  func testStretchRefusesWrongSaltLengthAndOutOfBoundsIterations() {
    XCTAssertNil(stretching([1], [1, 2, 3], 1000))
    XCTAssertNil(stretching([1], [UInt8](0..<16), userCredentialMinimumIterations - 1))
    XCTAssertNil(stretching([1], [UInt8](0..<16), userCredentialMaximumIterations + 1))
    XCTAssertNotNil(stretching([1], [UInt8](0..<16), userCredentialMinimumIterations))
  }
}

private func enroll(
  _ key: UInt64, _ credential: [UInt8], _ salt: [UInt8], _ iterations: UInt32,
  _ keyring: inout KernelKeyring, byteCount: Int
) -> [UInt8]? {
  var record = [UInt8](repeating: 0, count: byteCount)
  let done = credential.withUnsafeBytes { credential in
    salt.withUnsafeBytes { salt in
      record.withUnsafeMutableBytes {
        TarwinSecurityService.enrollUserKey(
          key, credential: credential, salt: salt, iterations: iterations,
          keyring: &keyring, into: $0)
      }
    }
  }
  return done ? record : nil
}

private func unlock(
  _ record: [UInt8], _ credential: [UInt8], _ keyring: inout KernelKeyring
) -> UInt64? {
  record.withUnsafeBytes { record in
    credential.withUnsafeBytes { credential in
      TarwinSecurityService.unlockUserKey(record, credential: credential, keyring: &keyring)
    }
  }
}

final class UserKeyEnrollmentTests: XCTestCase {
  private func makeKeyring() -> UserKeyringFixture { UserKeyringFixture() }

  private func installKey(_ fixture: UserKeyringFixture) -> UInt64 {
    var bytes = [UInt8](0..<32)
    return bytes.withUnsafeMutableBytes {
      fixture.keyring.install(material: $0, as: .authentication)
    }!
  }

  /// The whole per-user key lifetime of section 25.7: the key is enrolled
  /// against a credential, leaves the keyring at rest, and comes back
  /// usable only through the same credential.
  func testEnrolledKeyRoundTripsThroughTheCredential() {
    let fixture = makeKeyring()
    let key = installKey(fixture)
    let salt = [UInt8](0..<16)
    let count = userKeyEnrollmentByteCount(.authentication)
    guard let record = enroll(key, [9, 8, 7], salt, 1000, &fixture.keyring, byteCount: count)
    else { return XCTFail("enrollment refused") }
    // The wrapped bytes of a live key are never all zero.
    XCTAssertTrue(record[28...].contains { $0 != 0 })
    guard let unlocked = unlock(record, [9, 8, 7], &fixture.keyring)
    else { return XCTFail("unlock refused") }
    XCTAssertTrue(fixture.keyring.usable(unlocked))
    var tag = [UInt8](repeating: 0, count: 32)
    let tagged = [UInt8](repeating: 1, count: 7).withUnsafeBytes { message in
      tag.withUnsafeMutableBytes { fixture.keyring.authenticate(message, with: unlocked, into: $0) }
    }
    XCTAssertTrue(tagged)
  }

  /// A wrong credential produces a wrong wrapping key; the unwrap failure
  /// leaves no usable key, exactly as section 25.7's never-exported rule
  /// requires.
  func testWrongCredentialUnlocksNothing() {
    let fixture = makeKeyring()
    let key = installKey(fixture)
    let count = userKeyEnrollmentByteCount(.authentication)
    guard let record = enroll(key, [9, 8, 7], [UInt8](0..<16), 1000, &fixture.keyring, byteCount: count)
    else { return XCTFail("enrollment refused") }
    XCTAssertNil(unlock(record, [9, 8, 6], &fixture.keyring))
    XCTAssertNil(unlock(record, [], &fixture.keyring))
  }

  /// A record whose bytes changed after enrollment does not open: not the
  /// wrapped key, not the salt, not the iteration count.
  func testTamperedRecordUnlocksNothing() {
    let fixture = makeKeyring()
    let key = installKey(fixture)
    let count = userKeyEnrollmentByteCount(.authentication)
    guard let record = enroll(key, [9, 8, 7], [UInt8](0..<16), 1000, &fixture.keyring, byteCount: count)
    else { return XCTFail("enrollment refused") }
    for offset in [4, 12, count - 1] {
      var changed = record
      changed[offset] ^= 1
      XCTAssertNil(unlock(changed, [9, 8, 7], &fixture.keyring), "offset \(offset)")
    }
  }

  func testEnrollmentRefusesOutOfBoundsIterationCount() {
    let fixture = makeKeyring()
    let key = installKey(fixture)
    let count = userKeyEnrollmentByteCount(.authentication)
    XCTAssertNil(
      enroll(key, [1], [UInt8](0..<16), 10, &fixture.keyring, byteCount: count))
  }

  func testEnrollmentRefusesOverlappingSaltBeforeWriting() {
    let fixture = makeKeyring()
    let key = installKey(fixture)
    let count = userKeyEnrollmentByteCount(.authentication)
    var backing = [UInt8](repeating: 0x5a, count: count + 8)
    for index in 0..<userCredentialSaltBytes { backing[index] = UInt8(index) }
    let before = backing
    let result = backing.withUnsafeMutableBytes { whole in
      let salt = UnsafeRawBufferPointer(rebasing: whole[0..<userCredentialSaltBytes])
      let output = UnsafeMutableRawBufferPointer(rebasing: whole[8..<(8 + count)])
      return [9, 8, 7].withUnsafeBytes { credential in
        TarwinSecurityService.enrollUserKey(
          key, credential: credential, salt: salt, iterations: 1000,
          keyring: &fixture.keyring, into: output)
      }
    }
    XCTAssertFalse(result)
    XCTAssertEqual(backing, before)
  }

  func testEnrollmentRefusesOverlappingCredentialBeforeWriting() {
    let fixture = makeKeyring()
    let key = installKey(fixture)
    let count = userKeyEnrollmentByteCount(.authentication)
    var backing = [UInt8](repeating: 0x5a, count: count + 8)
    for index in 0..<16 { backing[index] = UInt8(index + 1) }
    let before = backing
    let salt = [UInt8](0..<16)
    let result = backing.withUnsafeMutableBytes { whole in
      let credential = UnsafeRawBufferPointer(rebasing: whole[0..<16])
      let output = UnsafeMutableRawBufferPointer(rebasing: whole[8..<(8 + count)])
      return salt.withUnsafeBytes { salt in
        TarwinSecurityService.enrollUserKey(
          key, credential: credential, salt: salt, iterations: 1000,
          keyring: &fixture.keyring, into: output)
      }
    }
    XCTAssertFalse(result)
    XCTAssertEqual(backing, before)
  }

  func testEnrollmentRefusesOutputOverlappingKeyringStorageBeforeWriting() {
    let fixture = makeKeyring()
    let key = installKey(fixture)
    let count = userKeyEnrollmentByteCount(.authentication)
    let backingBytes = fixture.storage.count * MemoryLayout<KeyringSlot>.stride
    let backing = UnsafeMutableRawBufferPointer(
      start: UnsafeMutableRawPointer(fixture.storage.baseAddress!), count: backingBytes)
    let output = UnsafeMutableRawBufferPointer(rebasing: backing[0..<count])
    let before = Array(UnsafeRawBufferPointer(output))
    let credential = [9, 8, 7]
    let salt = [UInt8](0..<16)
    let result = credential.withUnsafeBytes { credential in
      salt.withUnsafeBytes { salt in
        TarwinSecurityService.enrollUserKey(
          key, credential: credential, salt: salt, iterations: 1000,
          keyring: &fixture.keyring, into: output)
      }
    }
    XCTAssertFalse(result)
    XCTAssertEqual(Array(UnsafeRawBufferPointer(output)), before)
  }

  func testEnrollmentAdmitsEndToStartSaltAndOutput() {
    let fixture = makeKeyring()
    let key = installKey(fixture)
    let count = userKeyEnrollmentByteCount(.authentication)
    var backing = [UInt8](repeating: 0, count: userCredentialSaltBytes + count)
    for index in 0..<userCredentialSaltBytes { backing[index] = UInt8(index) }
    let result = backing.withUnsafeMutableBytes { whole in
      let salt = UnsafeRawBufferPointer(rebasing: whole[0..<userCredentialSaltBytes])
      let output = UnsafeMutableRawBufferPointer(
        rebasing: whole[userCredentialSaltBytes..<(userCredentialSaltBytes + count)])
      return [9, 8, 7].withUnsafeBytes { credential in
        TarwinSecurityService.enrollUserKey(
          key, credential: credential, salt: salt, iterations: 1000,
          keyring: &fixture.keyring, into: output)
      }
    }
    XCTAssertTrue(result)
  }

  func testEnrollmentSetupFailureWritesNothing() {
    let fixture = UserKeyringFixture(capacity: 1)
    let key = installKey(fixture)
    let count = userKeyEnrollmentByteCount(.authentication)
    var output = [UInt8](repeating: 0xa5, count: count)
    let result = [9, 8, 7].withUnsafeBytes { credential in
      [UInt8](0..<16).withUnsafeBytes { salt in
        output.withUnsafeMutableBytes { output in
          TarwinSecurityService.enrollUserKey(
            key, credential: credential, salt: salt, iterations: 1000,
            keyring: &fixture.keyring, into: output)
        }
      }
    }
    XCTAssertFalse(result)
    XCTAssertEqual(output, [UInt8](repeating: 0xa5, count: count))
  }

  func testFactsRejectsMalformedRecordsWithoutStretching() {
    let fixture = makeKeyring()
    let key = installKey(fixture)
    let count = userKeyEnrollmentByteCount(.authentication)
    guard let record = enroll(key, [9, 8, 7], [UInt8](0..<16), 1000, &fixture.keyring, byteCount: count)
    else { return XCTFail("enrollment refused") }
    let facts = record.withUnsafeBytes { userKeyEnrollmentFacts($0) }
    XCTAssertNotNil(facts)
    var badMagic = record
    badMagic[0] = 0
    XCTAssertNil(badMagic.withUnsafeBytes { userKeyEnrollmentFacts($0) })
    var badClass = record
    badClass[8] = 200
    XCTAssertNil(badClass.withUnsafeBytes { userKeyEnrollmentFacts($0) })
    var truncated = record
    truncated.removeLast()
    XCTAssertNil(truncated.withUnsafeBytes { userKeyEnrollmentFacts($0) })
  }

  /// Enrollment and unlock consume no permanent keyring slots: the
  /// credential key is destroyed on every path, so repeated unlocks do not
  /// fill the keyring.
  func testRepeatedUnlocksDoNotExhaustTheKeyring() {
    let fixture = UserKeyringFixture(capacity: 4)
    let key = installKey(fixture)
    let count = userKeyEnrollmentByteCount(.authentication)
    guard let record = enroll(key, [9, 8, 7], [UInt8](0..<16), 1000, &fixture.keyring, byteCount: count)
    else { return XCTFail("enrollment refused") }
    for _ in 0..<10 {
      guard let unlocked = unlock(record, [9, 8, 7], &fixture.keyring)
      else { return XCTFail("unlock refused") }
      XCTAssertTrue(fixture.keyring.destroy(unlocked))
    }
  }

  /// Unlock cost is the stretch plus constant keyring work: it does not
  /// grow as the keyring fills with other keys.
  func testUnlockCostDoesNotGrowWithKeyringOccupancy() {
    let fixture = UserKeyringFixture(capacity: 64)
    let key = installKey(fixture)
    let count = userKeyEnrollmentByteCount(.authentication)
    guard let record = enroll(key, [9, 8, 7], [UInt8](0..<16), 1000, &fixture.keyring, byteCount: count)
    else { return XCTFail("enrollment refused") }
    func measureUnlocks() -> Double {
      let start = Date()
      for _ in 0..<3 {
        guard let unlocked = unlock(record, [9, 8, 7], &fixture.keyring)
        else { XCTFail("unlock refused"); break }
        XCTAssertTrue(fixture.keyring.destroy(unlocked))
      }
      return Date().timeIntervalSince(start)
    }
    let emptyTime = measureUnlocks()
    // Fill most of the keyring with unrelated live keys.
    var filler: [UInt64] = []
    while fixture.keyring.liveCount < 60 {
      var bytes = [UInt8](repeating: 0, count: 32)
      bytes[0] = UInt8(fixture.keyring.liveCount % 250 + 1)
      guard
        let reference = bytes.withUnsafeMutableBytes({
          fixture.keyring.install(material: $0, as: .authentication)
        })
      else { break }
      filler.append(reference)
    }
    let fullTime = measureUnlocks()
    // The stretch dominates both measurements; the full-keyring path must
    // not be worse than a small constant factor of the empty one.
    print("user-key unlock x3: \(emptyTime) s empty keyring, \(fullTime) s at 60 keys")
    XCTAssertLessThan(fullTime, emptyTime * 4 + 0.001)
  }
}
