import TarwinBoot
import TarwinSecurity
import XCTest
@testable import TarwinAttest

private func keyInline32(_ byte: UInt8) -> InlineArray<32, UInt8> {
  InlineArray<32, UInt8>(repeating: byte)
}

private func keyTestSHA256(_ input: [UInt8]) -> [UInt8] {
  var output = [UInt8](repeating: 0, count: 32)
  input.withUnsafeBytes { input in
    output.withUnsafeMutableBytes { sha256(input, into: $0) }
  }
  return output
}

/// Independent RFC 2104 HMAC-SHA-256 used only by the test element. The
/// production bridge is therefore checked through the mailbox wire and not
/// by calling back into the keyring's own implementation.
private func keyTestHMAC(key: [UInt8], message: [UInt8]) -> [UInt8] {
  var innerPad = [UInt8](repeating: 0x36, count: 64)
  var outerPad = [UInt8](repeating: 0x5c, count: 64)
  for index in 0..<min(key.count, 64) {
    innerPad[index] ^= key[index]
    outerPad[index] ^= key[index]
  }
  return keyTestSHA256(outerPad + keyTestSHA256(innerPad + message))
}

private struct HeldSecureElementKey {
  var policies: [[UInt8]]
  var bytes: [UInt8]
}

/// A synchronous interface-version-1 secure element with key slots. The
/// production adapter is exercised through the real mailbox wire encoding,
/// never by calling into this model or inspecting its state as part of the
/// operation.
private final class SecureElementKeyModelRegisters: SecureElementRegisters {
  private static let identity: UInt32 = 0x4543_4944
  private static let ready: UInt32 = 2

  private var status: UInt32 = 0
  private var length: UInt32 = 0
  private var buffer = [UInt8](repeating: 0, count: 256)
  private(set) var chain: [UInt8]
  private let identifier: [UInt8]
  private var slots: [HeldSecureElementKey?]
  private var lockedSlots: [Bool]
  let slotBytes: UInt32 = 64
  var storageFailing = false
  var lockFailing = false
  var lockTransportFailing = false
  var eraseTransportFailing = false
  var sealTransportFailing = false
  var corruptUnsealAnswer = false
  var refuseDeriveKey = false
  /// When set, the first derivation commands complete and every command at
  /// or after this count refuses. This lets composition tests prove cleanup
  /// of a successfully installed first half when a later half cannot be
  /// provisioned.
  var refuseDeriveKeyAfterSuccesses: Int? = nil
  private(set) var commands: [SecureElementCommand] = []
  private(set) var deriveKeyLabels: [[UInt8]] = []

  init(chainByte: UInt8, slotCount: Int = 2, identifierByte: UInt8 = 0x42) {
    chain = [UInt8](repeating: chainByte, count: 32)
    identifier = [UInt8](repeating: identifierByte, count: 32)
    slots = [HeldSecureElementKey?](repeating: nil, count: slotCount)
    lockedSlots = [Bool](repeating: false, count: slotCount)
  }

  func isLocked(slot: Int) -> Bool { lockedSlots[slot] }
  func isOccupied(slot: Int) -> Bool { slots[slot] != nil }
  func heldPolicies(slot: Int) -> [[UInt8]]? { slots[slot]?.policies }
  func heldBytes(slot: Int) -> [UInt8]? { slots[slot]?.bytes }

  private func word(in bytes: [UInt8], at index: Int) -> UInt32 {
    UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8
      | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
  }

  private func writeWord(_ value: UInt32, into bytes: inout [UInt8], at index: Int) {
    for byte in 0..<4 {
      bytes[index + byte] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
    }
  }

  private func answer(_ answerStatus: SecureElementStatus, body: [UInt8] = []) {
    buffer = [UInt8](repeating: 0, count: buffer.count)
    writeWord(answerStatus.rawValue, into: &buffer, at: 0)
    for index in 0..<body.count { buffer[4 + index] = body[index] }
    length = UInt32(4 + body.count)
    status = Self.ready
  }

  private func submit() {
    let message = Array(buffer[..<Int(length)])
    guard message.count >= 4 else {
      answer(.malformed)
      return
    }
    guard let command = SecureElementCommand(rawValue: word(in: message, at: 0)) else {
      answer(.unknownCommand)
      return
    }
    commands.append(command)
    let operands = Array(message.dropFirst(4))
    switch command {
    case .describe:
      guard operands.isEmpty else {
        answer(.malformed)
        return
      }
      var body: [UInt8] = []
      for value in [UInt32(1), 2, UInt32(slots.count), slotBytes, UInt32(buffer.count)] {
        var wordBytes = [UInt8](repeating: 0, count: 4)
        writeWord(value, into: &wordBytes, at: 0)
        body += wordBytes
      }
      answer(.done, body: body)
    case .seal:
      guard operands.count >= 8 else {
        answer(.malformed)
        return
      }
      let slotNumber = word(in: operands, at: 0)
      let policyCount = word(in: operands, at: 4)
      guard (1...2).contains(Int(policyCount)) else {
        answer(.malformed)
        return
      }
      let policyBytes = Int(policyCount) * 32
      let countAt = 8 + policyBytes
      guard operands.count >= countAt + 4 else {
        answer(.malformed)
        return
      }
      let secretCount = Int(word(in: operands, at: countAt))
      guard operands.count - countAt - 4 == secretCount, secretCount >= 1 else {
        answer(.malformed)
        return
      }
      guard slotNumber < UInt32(slots.count) else {
        answer(.outOfRange)
        return
      }
      let slot = Int(slotNumber)
      guard secretCount <= Int(slotBytes) else {
        answer(.tooLarge)
        return
      }
      guard slots[slot] == nil else {
        answer(.occupied)
        return
      }
      guard !sealTransportFailing else {
        status = 0
        length = 0
        return
      }
      guard !storageFailing else {
        answer(.storageFailure)
        return
      }
      var policies: [[UInt8]] = []
      for policy in 0..<Int(policyCount) {
        let start = 8 + policy * 32
        policies.append(Array(operands[start..<(start + 32)]))
      }
      slots[slot] = HeldSecureElementKey(
        policies: policies, bytes: Array(operands[(countAt + 4)...]))
      answer(.done)
    case .unseal:
      guard operands.count == 4 else {
        answer(.malformed)
        return
      }
      let slotNumber = word(in: operands, at: 0)
      guard slotNumber < UInt32(slots.count) else {
        answer(.outOfRange)
        return
      }
      let slot = Int(slotNumber)
      guard !lockedSlots[slot] else {
        answer(.locked)
        return
      }
      guard let held = slots[slot] else {
        answer(.empty)
        return
      }
      guard held.policies.contains(chain) else {
        answer(.policyMismatch)
        return
      }
      let bytes = corruptUnsealAnswer ? Array(held.bytes.dropLast()) : held.bytes
      answer(.done, body: bytes)
    case .lockSlot:
      guard operands.count == 4 else {
        answer(.malformed)
        return
      }
      let slotNumber = word(in: operands, at: 0)
      guard slotNumber < UInt32(slots.count) else {
        answer(.outOfRange)
        return
      }
      guard !lockFailing else {
        answer(.storageFailure)
        return
      }
      guard !lockTransportFailing else {
        status = 0
        length = 0
        return
      }
      lockedSlots[Int(slotNumber)] = true
      answer(.done)
    case .erase:
      guard operands.count == 4 else {
        answer(.malformed)
        return
      }
      let slotNumber = word(in: operands, at: 0)
      guard slotNumber < UInt32(slots.count) else {
        answer(.outOfRange)
        return
      }
      guard !storageFailing else {
        answer(.storageFailure)
        return
      }
      guard !eraseTransportFailing else {
        status = 0
        length = 0
        return
      }
      let slot = Int(slotNumber)
      guard slots[slot] != nil else {
        answer(.empty)
        return
      }
      slots[slot] = nil
      answer(.done)
    case .deriveKey:
      guard operands.count <= 64 else {
        answer(.malformed)
        return
      }
      if refuseDeriveKey
        || (refuseDeriveKeyAfterSuccesses.map { deriveKeyLabels.count >= $0 } ?? false)
      {
        answer(.locked)
        return
      }
      deriveKeyLabels.append(operands)
      answer(
        .done,
        body: keyTestHMAC(
          key: identifier, message: Array("Tarwin DICE key 1".utf8) + operands))
    default:
      answer(.unknownCommand)
    }
  }

  func load(_ offset: UInt32) -> UInt32 {
    switch offset {
    case 0x00: return Self.identity
    case 0x04: return status
    case 0x0c: return length
    case 0x100...:
      return word(in: buffer, at: Int(offset - 0x100))
    default: return 0
    }
  }

  func store(_ offset: UInt32, _ value: UInt32) {
    switch offset {
    case 0x08:
      if value == 1 { submit() }
      if value == 2 {
        status = 0
        length = 0
      }
    case 0x0c:
      length = value
    case 0x100...:
      writeWord(value, into: &buffer, at: Int(offset - 0x100))
    default:
      break
    }
  }

  func pause() {}
}

private func withSecureElementKeyring(
  capacity: Int,
  _ body: (inout KernelKeyring, UnsafeMutableBufferPointer<KeyringSlot>) throws -> Void
) rethrows {
  var slots = [KeyringSlot](repeating: KeyringSlot(), count: capacity + 1)
  try slots.withUnsafeMutableBufferPointer { storage in
    var keyring = KernelKeyring(storage: storage)!
    try body(&keyring, storage)
  }
}

private func withSecureElementKeyringAndObjects(
  keyringCapacity: Int,
  objectCapacity: Int,
  _ body: (inout KernelKeyring, inout KernelKeyObjectTable) throws -> Void
) rethrows {
  var slots = [KeyringSlot](repeating: KeyringSlot(), count: keyringCapacity + 1)
  var references = [SpeculationSafeReferenceSlot](
    repeating: SpeculationSafeReferenceSlot(), count: objectCapacity + 1)
  var objectRows = [KernelKeyObjectSlot](
    repeating: KernelKeyObjectSlot(), count: objectCapacity + 1)
  var owners = [KernelKeyObjectBackendOwner](
    repeating: KernelKeyObjectBackendOwner(), count: keyringCapacity + 1)
  try slots.withUnsafeMutableBufferPointer { keyringStorage in
    try references.withUnsafeMutableBufferPointer { referenceStorage in
      try objectRows.withUnsafeMutableBufferPointer { objectStorage in
        try owners.withUnsafeMutableBufferPointer { ownerStorage in
          var keyring = KernelKeyring(storage: keyringStorage)!
          var objects = KernelKeyObjectTable(
            referenceStorage: referenceStorage, objectStorage: objectStorage,
            backendOwnerStorage: ownerStorage, keyringCapacity: keyringCapacity)!
          try body(&keyring, &objects)
        }
      }
    }
  }
}

private func withSecureElementScratchPair<Result>(
  _ body: (UnsafeMutableRawBufferPointer, UnsafeMutableRawBufferPointer) throws -> Result
) rethrows -> Result {
  let mailboxScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
  let keyScratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
  mailboxScratch.initializeMemory(as: UInt8.self, repeating: 0xcd)
  keyScratch.initializeMemory(as: UInt8.self, repeating: 0xcd)
  defer {
    mailboxScratch.initializeMemory(as: UInt8.self, repeating: 0)
    keyScratch.initializeMemory(as: UInt8.self, repeating: 0)
    mailboxScratch.deallocate()
    keyScratch.deallocate()
  }
  return try body(mailboxScratch, keyScratch)
}

private func secureElementMailbox(
  _ registers: SecureElementKeyModelRegisters, scratch: UnsafeMutableRawBufferPointer
) -> SecureElementMailbox<SecureElementKeyModelRegisters>? {
  SecureElementMailbox(registers: registers, scratch: scratch, pollLimit: 8)
}

private func installSecureElementTestKey(
  _ keyring: inout KernelKeyring, _ bytes: [UInt8], _ keyClass: KeyringKeyClass
) -> UInt64? {
  var copy = bytes
  return copy.withUnsafeMutableBytes { keyring.install(material: $0, as: keyClass) }
}

private func measurementForKeyObjectTests() -> BootMeasurements {
  func measurement(_ seed: UInt64) -> Measurement256 {
    Measurement256(w0: seed, w1: seed + 1, w2: seed + 2, w3: seed + 3)
  }
  return BootMeasurements(
    bootSet: measurement(10), bootConfiguration: measurement(20),
    earlyProcesses: measurement(30), systemSnapshot: measurement(40),
    softRebootBootSet: measurement(50))
}

final class SecureElementKeyTests: XCTestCase {
  func testCanonicalMeasurementPolicyWriterIsExactAndWriteNothing() {
    let current = keyInline32(0x11)
    let next = keyInline32(0x22)
    var one = [UInt8](repeating: 0xa5, count: 32)
    XCTAssertTrue(
      one.withUnsafeMutableBytes {
        writeSecureElementKeyPolicy(currentChain: current, softRebootChain: nil, into: $0)
      })
    XCTAssertEqual(one, [UInt8](repeating: 0x11, count: 32))

    var two = [UInt8](repeating: 0xa5, count: 64)
    XCTAssertTrue(
      two.withUnsafeMutableBytes {
        writeSecureElementKeyPolicy(currentChain: current, softRebootChain: next, into: $0)
      })
    XCTAssertEqual(Array(two[..<32]), [UInt8](repeating: 0x11, count: 32))
    XCTAssertEqual(Array(two[32...]), [UInt8](repeating: 0x22, count: 32))

    var duplicate = [UInt8](repeating: 0xa5, count: 64)
    XCTAssertFalse(
      duplicate.withUnsafeMutableBytes {
        writeSecureElementKeyPolicy(currentChain: current, softRebootChain: current, into: $0)
      })
    XCTAssertEqual(duplicate, [UInt8](repeating: 0xa5, count: 64))
    var wrongSize = [UInt8](repeating: 0xa5, count: 63)
    XCTAssertFalse(
      wrongSize.withUnsafeMutableBytes {
        writeSecureElementKeyPolicy(currentChain: current, softRebootChain: next, into: $0)
      })
    XCTAssertEqual(wrongSize, [UInt8](repeating: 0xa5, count: 63))

    two.withUnsafeBytes { policies in
      XCTAssertTrue(secureElementKeyPolicyShapeValid(policies))
      XCTAssertTrue(
        secureElementKeyPolicyShapeValid(UnsafeRawBufferPointer(rebasing: policies[0..<32])))
    }
  }

  func testProvisionedStorageKeyRoundTripsThroughMailboxIntoKeyringExactlyOnce() throws {
    try withSecureElementKeyring(capacity: 4) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x5a)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())
        let current = keyInline32(0x5a)
        var policy = [UInt8](repeating: 0, count: 32)
        XCTAssertTrue(
          policy.withUnsafeMutableBytes {
            writeSecureElementKeyPolicy(currentChain: current, softRebootChain: nil, into: $0)
          })

        let keyBytes = [UInt8](1...64)
        let expectedReference = installSecureElementTestKey(&keyring, keyBytes, .storagePair)
        XCTAssertNotNil(expectedReference)
        var provisioned = keyBytes
        let sealResult = policy.withUnsafeBytes { policyBytes in
          provisioned.withUnsafeMutableBytes { secret in
            sealSecureElementKey(
              secureElement: &element, description: description, slot: 0,
              keyClass: .storagePair, policies: policyBytes, secret: secret)
          }
        }
        XCTAssertEqual(sealResult, .sealed)
        XCTAssertEqual(provisioned, [UInt8](repeating: 0, count: 64))
        XCTAssertTrue(registers.isOccupied(slot: 0))

        var refusedProvision = [UInt8](repeating: 0x77, count: 32)
        let occupiedResult = policy.withUnsafeBytes { policyBytes in
          refusedProvision.withUnsafeMutableBytes { secret in
            sealSecureElementKey(
              secureElement: &element, description: description, slot: 0,
              keyClass: .authentication, policies: policyBytes, secret: secret)
          }
        }
        XCTAssertEqual(occupiedResult, .refused(.occupied))
        XCTAssertEqual(refusedProvision, [UInt8](repeating: 0, count: 32))

        let unsealed = unsealSecureElementKeyIntoKeyring(
          secureElement: &element, description: description, slot: 0,
          keyClass: .storagePair, keyring: &keyring, scratch: keyScratch)
        guard case .installed(let reference) = unsealed else {
          XCTFail("measurement-sealed storage key did not install: \(unsealed)")
          return
        }
        XCTAssertTrue(registers.isLocked(slot: 0))
        XCTAssertEqual(Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<64])), [UInt8](repeating: 0, count: 64))
        XCTAssertTrue(keyring.usable(reference))

        func pair(_ key: UInt64) -> [UInt8]? {
          keyring.withStoragePair(key) { tweak, data in
            Array(tweak) + Array(data)
          }
        }
        XCTAssertEqual(pair(reference), pair(try XCTUnwrap(expectedReference)))

        let second = unsealSecureElementKeyIntoKeyring(
          secureElement: &element, description: description, slot: 0,
          keyClass: .storagePair, keyring: &keyring, scratch: keyScratch)
        XCTAssertEqual(second, .refused(.locked))

        let object = KernelKey(
          unsealedBootKey: 7, reference: reference,
          sealedTo: measurementForKeyObjectTests())!
        XCTAssertEqual(object.operate { keyring.keyClass(of: $0) }, .storagePair)
      }
    }
  }

  func testUnsealRefusesAWrongMeasurementChainBeforeKeyringOrLock() throws {
    try withSecureElementKeyring(capacity: 2) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let sealedChain = keyInline32(0x31)
        let registers = SecureElementKeyModelRegisters(chainByte: 0x32)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())
        var policy = [UInt8](repeating: 0, count: 32)
        XCTAssertTrue(
          policy.withUnsafeMutableBytes {
            writeSecureElementKeyPolicy(
              currentChain: sealedChain, softRebootChain: nil, into: $0)
          })
        var secret = [UInt8](repeating: 9, count: 32)
        XCTAssertEqual(
          policy.withUnsafeBytes { policies in
            secret.withUnsafeMutableBytes { bytes in
              sealSecureElementKey(
                secureElement: &element, description: description, slot: 0,
                keyClass: .authentication, policies: policies, secret: bytes)
            }
          }, .sealed)

        let result = unsealSecureElementKeyIntoKeyring(
          secureElement: &element, description: description, slot: 0,
          keyClass: .authentication, keyring: &keyring, scratch: keyScratch)
        XCTAssertEqual(result, .refused(.policyMismatch))
        XCTAssertFalse(registers.isLocked(slot: 0))
        XCTAssertEqual(keyring.liveCount, 0)
        XCTAssertEqual(registers.commands, [.describe, .seal, .unseal])
      }
    }
  }

  func testMalformedSecretAndLockFailureInstallNothingAndEraseScratch() throws {
    try withSecureElementKeyring(capacity: 2) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x44)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())
        let chain = keyInline32(0x44)
        var policy = [UInt8](repeating: 0, count: 32)
        XCTAssertTrue(
          policy.withUnsafeMutableBytes {
            writeSecureElementKeyPolicy(currentChain: chain, softRebootChain: nil, into: $0)
          })
        var secret = [UInt8](repeating: 6, count: 32)
        XCTAssertEqual(
          policy.withUnsafeBytes { policies in
            secret.withUnsafeMutableBytes { bytes in
              sealSecureElementKey(
                secureElement: &element, description: description, slot: 0,
                keyClass: .authentication, policies: policies, secret: bytes)
            }
          }, .sealed)

        registers.corruptUnsealAnswer = true
        let malformed = unsealSecureElementKeyIntoKeyring(
          secureElement: &element, description: description, slot: 0,
          keyClass: .authentication, keyring: &keyring, scratch: keyScratch)
        XCTAssertEqual(malformed, .malformedSecret)
        XCTAssertEqual(keyring.liveCount, 0)
        XCTAssertEqual(Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<32])), [UInt8](repeating: 0, count: 32))

        registers.corruptUnsealAnswer = false
        registers.lockFailing = true
        let lockFailure = unsealSecureElementKeyIntoKeyring(
          secureElement: &element, description: description, slot: 0,
          keyClass: .authentication, keyring: &keyring, scratch: keyScratch)
        XCTAssertEqual(lockFailure, .lockFailed)
        XCTAssertEqual(keyring.liveCount, 0)
        XCTAssertEqual(Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<32])), [UInt8](repeating: 0, count: 32))

        registers.lockFailing = false
        registers.lockTransportFailing = true
        let lockTransport = unsealSecureElementKeyIntoKeyring(
          secureElement: &element, description: description, slot: 0,
          keyClass: .authentication, keyring: &keyring, scratch: keyScratch)
        XCTAssertEqual(lockTransport, .transportFailure)
        XCTAssertTrue(element.stopped)
        XCTAssertEqual(keyring.liveCount, 0)
        XCTAssertEqual(Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<32])), [UInt8](repeating: 0, count: 32))
      }
    }
  }

  func testKeyringRefusalAfterUnsealStillLeavesSlotLockedAndNoClearCopy() throws {
    try withSecureElementKeyring(capacity: 1) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let occupant = installSecureElementTestKey(
          &keyring, [UInt8](repeating: 3, count: 32), .authentication)
        XCTAssertNotNil(occupant)
        let registers = SecureElementKeyModelRegisters(chainByte: 0x77)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())
        let chain = keyInline32(0x77)
        var policy = [UInt8](repeating: 0, count: 32)
        XCTAssertTrue(
          policy.withUnsafeMutableBytes {
            writeSecureElementKeyPolicy(currentChain: chain, softRebootChain: nil, into: $0)
          })
        var secret = [UInt8](repeating: 8, count: 32)
        XCTAssertEqual(
          policy.withUnsafeBytes { policies in
            secret.withUnsafeMutableBytes { bytes in
              sealSecureElementKey(
                secureElement: &element, description: description, slot: 0,
                keyClass: .authentication, policies: policies, secret: bytes)
            }
          }, .sealed)

        let result = unsealSecureElementKeyIntoKeyring(
          secureElement: &element, description: description, slot: 0,
          keyClass: .authentication, keyring: &keyring, scratch: keyScratch)
        XCTAssertEqual(result, .keyringRefused)
        XCTAssertTrue(registers.isLocked(slot: 0))
        XCTAssertEqual(keyring.liveCount, 1)
        XCTAssertEqual(Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<32])), [UInt8](repeating: 0, count: 32))
      }
    }
  }

  func testSealAdmissionRejectsOverlappingPolicyAndSecretWithoutErasing() throws {
    try withSecureElementScratchPair { mailboxScratch, keyScratch in
      let registers = SecureElementKeyModelRegisters(chainByte: 0x20)
      var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
      let description = try XCTUnwrap(element.describe())
      var bytes = [UInt8](repeating: 0xab, count: 64)
      let result = bytes.withUnsafeMutableBytes { storage in
        let policies = UnsafeRawBufferPointer(rebasing: storage[0..<32])
        let secret = UnsafeMutableRawBufferPointer(rebasing: storage[16..<48])
        return sealSecureElementKey(
          secureElement: &element, description: description, slot: 0,
          keyClass: .authentication, policies: policies, secret: secret)
      }
      XCTAssertEqual(result, .invalidRequest)
      XCTAssertEqual(bytes, [UInt8](repeating: 0xab, count: 64))
      XCTAssertFalse(registers.isOccupied(slot: 0))

      var equalPair = [UInt8](repeating: 4, count: 64)
      let policy = [UInt8](repeating: 0x20, count: 32)
      let equalResult = policy.withUnsafeBytes { policies in
        equalPair.withUnsafeMutableBytes { secret in
          sealSecureElementKey(
            secureElement: &element, description: description, slot: 0,
            keyClass: .storagePair, policies: policies, secret: secret)
        }
      }
      XCTAssertEqual(equalResult, .invalidRequest)
      XCTAssertEqual(equalPair, [UInt8](repeating: 4, count: 64))
    }
  }

  func testHardwareRootLabelBindsClassHalfLengthAndExactContextDigest() {
    let context = Array("volume/purpose/context".utf8) + [0, 1, 2, 3]
    var label = [UInt8](repeating: 0xa5, count: secureElementRootKeyLabelBytes)
    let written = context.withUnsafeBytes { contextBytes in
      label.withUnsafeMutableBytes {
        writeSecureElementRootKeyLabel(
          keyClass: .storagePair, half: 1, context: contextBytes, into: $0)
      }
    }
    XCTAssertTrue(written)
    XCTAssertEqual(Array(label[0..<18]), Array("Tarwin root key v1".utf8))
    XCTAssertEqual(label[18], KeyringKeyClass.storagePair.rawValue)
    XCTAssertEqual(label[19], 1)
    XCTAssertEqual(Array(label[20..<24]), [0, 0, 0, 0])
    XCTAssertEqual(Array(label[24..<32]), [UInt8(context.count), 0, 0, 0, 0, 0, 0, 0])
    XCTAssertEqual(Array(label[32..<64]), keyTestSHA256(context))

    var wrongHalf = [UInt8](repeating: 0xa5, count: secureElementRootKeyLabelBytes)
    XCTAssertFalse(
      context.withUnsafeBytes { contextBytes in
        wrongHalf.withUnsafeMutableBytes {
          writeSecureElementRootKeyLabel(
            keyClass: .authentication, half: 1, context: contextBytes, into: $0)
        }
      })
    XCTAssertEqual(wrongHalf, [UInt8](repeating: 0xa5, count: secureElementRootKeyLabelBytes))

    var aliased = [UInt8](repeating: 0x5a, count: 80)
    let aliasedWrite = aliased.withUnsafeMutableBytes { storage in
      writeSecureElementRootKeyLabel(
        keyClass: .authentication, half: 0,
        context: UnsafeRawBufferPointer(rebasing: storage[0..<32]),
        into: UnsafeMutableRawBufferPointer(rebasing: storage[16..<80]))
    }
    XCTAssertFalse(aliasedWrite)
    XCTAssertEqual(aliased, [UInt8](repeating: 0x5a, count: 80))
  }

  func testHardwareRootSigningKeyInstallsThroughRealMailboxAndMatchesIndependentDerivation() throws {
    try withSecureElementKeyring(capacity: 4) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x61, identifierByte: 0x29)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let context = Array("root signing context".utf8)
        let reference = context.withUnsafeBytes { contextBytes in
          installSecureElementRootKey(
            secureElement: &element, keyring: &keyring, keyClass: .signing,
            context: contextBytes, scratch: keyScratch)
        }
        let key = try XCTUnwrap(reference)
        XCTAssertEqual(registers.deriveKeyLabels.count, 1)
        var expectedLabel = [UInt8](repeating: 0, count: secureElementRootKeyLabelBytes)
        XCTAssertTrue(
          context.withUnsafeBytes { contextBytes in
            expectedLabel.withUnsafeMutableBytes {
              writeSecureElementRootKeyLabel(
                keyClass: .signing, half: 0, context: contextBytes, into: $0)
            }
          })
        XCTAssertEqual(registers.deriveKeyLabels[0], expectedLabel)

        let expectedMaterial = keyTestHMAC(
          key: [UInt8](repeating: 0x29, count: 32),
          message: Array("Tarwin DICE key 1".utf8) + expectedLabel)
        let expectedReference = try XCTUnwrap(
          installSecureElementTestKey(&keyring, expectedMaterial, .signing))
        var producedPublic = [UInt8](repeating: 0, count: 32)
        var expectedPublic = [UInt8](repeating: 0, count: 32)
        XCTAssertTrue(
          producedPublic.withUnsafeMutableBytes { keyring.copyPublicKey(of: key, into: $0) })
        XCTAssertTrue(
          expectedPublic.withUnsafeMutableBytes {
            keyring.copyPublicKey(of: expectedReference, into: $0)
          })
        XCTAssertEqual(producedPublic, expectedPublic)
        XCTAssertEqual(Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<32])), [UInt8](repeating: 0, count: 32))
      }
    }
  }

  func testHardwareRootKeyObjectPrevalidatesIDAndRemainsUsableAsDerivationParent() throws {
    try withSecureElementKeyring(capacity: 4) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x68, identifierByte: 0x31)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let contextStorage = UnsafeMutableRawBufferPointer.allocate(byteCount: 28, alignment: 1)
        let contextBytes = Array("hardware root object context".utf8)
        for index in 0..<28 { contextStorage[index] = contextBytes[index] }
        defer {
          contextStorage.initializeMemory(as: UInt8.self, repeating: 0)
          contextStorage.deallocate()
        }
        let context = UnsafeRawBufferPointer(contextStorage)
        let invalid = installSecureElementRootKeyObject(
          secureElement: &element, keyring: &keyring, keyClass: .derivation,
          context: context, scratch: keyScratch, objectID: 0)
        XCTAssertTrue(invalid == nil)
        XCTAssertEqual(registers.deriveKeyLabels.count, 0)
        XCTAssertEqual(
          Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<32])),
          [UInt8](repeating: 0xcd, count: 32))

        guard
          let root = installSecureElementRootKeyObject(
            secureElement: &element, keyring: &keyring, keyClass: .derivation,
            context: context, scratch: keyScratch, objectID: 881)
        else {
          XCTFail("hardware-root object composition rejected a successful derivation")
          return
        }
        XCTAssertEqual(root.id, 881)
        XCTAssertEqual(root.state, .ready)
        var backend: UInt64 = 0
        XCTAssertNotNil(root.operate { reference in
          backend = reference
          return reference
        })
        XCTAssertTrue(keyring.usable(backend))

        let identity = try XCTUnwrap(
          FilesystemVolumeIdentity(
            partitionLow: 91, partitionHigh: 19, firstSector: 0,
            sectorCount: 128, keyEpoch: 1))
        guard
          let volume = deriveFilesystemVolumeKey(
            parent: root, identity: identity, objectID: 882,
            contextStorage: keyScratch, keyring: &keyring)
        else {
          XCTFail("hardware-root object could not parent canonical volume derivation")
          return
        }
        XCTAssertEqual(volume.objectID, 882)
      }
    }
  }

  func testHardwareRootKeyObjectTableCompositionPrevalidatesAndInstallsParent() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 4, objectCapacity: 1) { keyring, objects in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x69, identifierByte: 0x32)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let contextBytes = Array("hardware root table context".utf8)

        try contextBytes.withUnsafeBytes { context in
          let exportable = installSecureElementRootKeyObject(
            secureElement: &element, keyring: &keyring, objects: &objects,
            keyClass: .derivation, context: context, scratch: keyScratch,
            maximumTypeRights: KernelKeyRights.derive | KernelKeyRights.exportWrapped)
          XCTAssertEqual(exportable, .malformedCustodyRequest)
          XCTAssertEqual(registers.deriveKeyLabels.count, 0)
          XCTAssertEqual(
            Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<32])),
            [UInt8](repeating: 0xcd, count: 32))

          let installed = installSecureElementRootKeyObject(
            secureElement: &element, keyring: &keyring, objects: &objects,
            keyClass: .derivation, context: context, scratch: keyScratch,
            maximumTypeRights: KernelKeyRights.derive)
          guard case .installed(objectReference: let rootObject) = installed else {
            XCTFail("hardware-root table composition rejected derivation: \(installed)")
            return
          }
          XCTAssertEqual(registers.deriveKeyLabels.count, 1)
          let snapshot = try XCTUnwrap(objects.snapshot(of: rootObject, keyring: keyring))
          XCTAssertEqual(snapshot.kind, .hardwareRoot)
          XCTAssertEqual(snapshot.keyClass, .derivation)
          XCTAssertEqual(snapshot.maximumTypeRights, KernelKeyRights.derive)
          XCTAssertNil(snapshot.bootMeasurements)
          XCTAssertEqual(snapshot.backendState, .ready)
          XCTAssertEqual(
            objects.admission(
              objectReference: rootObject, rights: KernelKeyRights.derive,
              use: .derive, keyring: keyring), .admitted)

          let full = installSecureElementRootKeyObject(
            secureElement: &element, keyring: &keyring, objects: &objects,
            keyClass: .derivation, context: context, scratch: keyScratch,
            maximumTypeRights: KernelKeyRights.derive)
          XCTAssertEqual(full, .objectTableFull)
          XCTAssertEqual(registers.deriveKeyLabels.count, 1)

          let retirement = objects.retire(rootObject, keyring: &keyring)
          XCTAssertEqual(retirement?.complete, true)
          XCTAssertEqual(keyring.liveCount, 0)
          for seed in 0..<4 {
            XCTAssertNotNil(
              installSecureElementTestKey(
                &keyring, [UInt8](repeating: UInt8(seed + 1), count: 32), .derivation))
          }
          let keyringFull = installSecureElementRootKeyObject(
            secureElement: &element, keyring: &keyring, objects: &objects,
            keyClass: .derivation, context: context, scratch: keyScratch,
            maximumTypeRights: KernelKeyRights.derive)
          XCTAssertEqual(keyringFull, .keyringFull)
          XCTAssertEqual(registers.deriveKeyLabels.count, 1)
        }
      }
    }
  }

  func testSecureElementFilesystemVolumeKeyDerivesIndependentHalvesAndErasesTransferStorage() throws {
    try withSecureElementKeyring(capacity: 4) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x72, identifierByte: 0x35)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let identity = try XCTUnwrap(
          FilesystemVolumeIdentity(
            partitionLow: 11, partitionHigh: 22, firstSector: 4096,
            sectorCount: 8192, keyEpoch: 3))
        let contextCapacity = filesystemVolumeKeyContextByteCount()
        let contextStorage = UnsafeMutableRawBufferPointer.allocate(
          byteCount: contextCapacity, alignment: 8)
        contextStorage.initializeMemory(as: UInt8.self, repeating: 0xcc)
        defer {
          contextStorage.initializeMemory(as: UInt8.self, repeating: 0)
          contextStorage.deallocate()
        }
        let reference = deriveSecureElementFilesystemVolumeKey(
          secureElement: &element, keyring: &keyring, identity: identity,
          contextStorage: contextStorage, keyScratch: keyScratch)
        let key = try XCTUnwrap(reference)
        XCTAssertTrue(keyring.usable(key))
        XCTAssertEqual(registers.deriveKeyLabels.count, 2)
        XCTAssertEqual(registers.deriveKeyLabels[0][18], KeyringKeyClass.storagePair.rawValue)
        XCTAssertEqual(registers.deriveKeyLabels[0][19], 0)
        XCTAssertEqual(registers.deriveKeyLabels[1][18], KeyringKeyClass.storagePair.rawValue)
        XCTAssertEqual(registers.deriveKeyLabels[1][19], 1)

        var expectedContext = [UInt8](repeating: 0, count: contextCapacity)
        let contextCount = try XCTUnwrap(
          expectedContext.withUnsafeMutableBytes {
            writeFilesystemVolumeKeyContext(identity, into: $0)
          })
        var firstLabel = [UInt8](repeating: 0, count: secureElementRootKeyLabelBytes)
        var secondLabel = [UInt8](repeating: 0, count: secureElementRootKeyLabelBytes)
        Array(expectedContext[0..<contextCount]).withUnsafeBytes { context in
          firstLabel.withUnsafeMutableBytes { label in
            XCTAssertTrue(
              writeSecureElementRootKeyLabel(
                keyClass: .storagePair, half: 0, context: context, into: label))
          }
          secondLabel.withUnsafeMutableBytes { label in
            XCTAssertTrue(
              writeSecureElementRootKeyLabel(
                keyClass: .storagePair, half: 1, context: context, into: label))
          }
        }
        XCTAssertEqual(registers.deriveKeyLabels[0], firstLabel)
        XCTAssertEqual(registers.deriveKeyLabels[1], secondLabel)
        let first = keyTestHMAC(
          key: [UInt8](repeating: 0x35, count: 32),
          message: Array("Tarwin DICE key 1".utf8) + firstLabel)
        let second = keyTestHMAC(
          key: [UInt8](repeating: 0x35, count: 32),
          message: Array("Tarwin DICE key 1".utf8) + secondLabel)
        let expectedMaterial = first + second
        let pair = keyring.withStoragePair(key) { tweak, data in Array(tweak) + Array(data) }
        XCTAssertEqual(pair, expectedMaterial)
        XCTAssertEqual(
          Array(UnsafeRawBufferPointer(rebasing: contextStorage[0..<contextCount])),
          [UInt8](repeating: 0, count: contextCount))
        XCTAssertEqual(Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<64])), [UInt8](repeating: 0, count: 64))
      }
    }
  }

  func testSecureElementFilesystemVolumeKeyObjectIsMountBoundAndPrevalidatesObjectID() throws {
    try withSecureElementKeyring(capacity: 4) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x72, identifierByte: 0x35)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let identity = try XCTUnwrap(
          FilesystemVolumeIdentity(
            partitionLow: 71, partitionHigh: 17, firstSector: 128,
            sectorCount: 256, keyEpoch: 9))
        let contextCapacity = filesystemVolumeKeyContextByteCount()
        let contextStorage = UnsafeMutableRawBufferPointer.allocate(
          byteCount: contextCapacity, alignment: 8)
        contextStorage.initializeMemory(as: UInt8.self, repeating: 0xcc)
        defer {
          contextStorage.initializeMemory(as: UInt8.self, repeating: 0)
          contextStorage.deallocate()
        }

        let commandCount = registers.commands.count
        XCTAssertTrue(
          deriveSecureElementFilesystemVolumeKeyObject(
            secureElement: &element, keyring: &keyring, identity: identity,
            objectID: 0, contextStorage: contextStorage, keyScratch: keyScratch) == nil)
        XCTAssertEqual(keyring.liveCount, 0)
        XCTAssertEqual(registers.commands.count, commandCount)

        guard
          let volumeKey = deriveSecureElementFilesystemVolumeKeyObject(
            secureElement: &element, keyring: &keyring, identity: identity,
            objectID: 701, contextStorage: contextStorage, keyScratch: keyScratch)
        else {
          XCTFail("secure-element volume key object rejected")
          return
        }
        XCTAssertEqual(volumeKey.objectID, 701)
        var reference: UInt64 = 0
        XCTAssertNotNil(
          volumeKey.operate(forMount: identity) { backend in
            reference = backend
            return backend
          })
        XCTAssertNotEqual(reference, 0)
        XCTAssertTrue(keyring.usable(reference))

        var input = [UInt8](repeating: 0, count: filesystemVolumeDataUnitBytes)
        for index in 0..<input.count {
          input[index] = UInt8(truncatingIfNeeded: index &* 17 &+ 3)
        }
        var ciphertext = [UInt8](repeating: 0xa5, count: input.count)
        var roundTrip = [UInt8](repeating: 0xa5, count: input.count)
        let capability = KernelKeyObjectCapability(
          reference: reference, rights: KernelKeyRights.storage)
        let encrypted = input.withUnsafeBytes { inputBytes in
          ciphertext.withUnsafeMutableBytes { outputBytes in
            volumeKey.storageCrypt(
              keyring: keyring, input: inputBytes, capability: capability,
              mountIdentity: identity, partitionRelativeSector: 3,
              into: outputBytes, decrypt: false)
          }
        }
        XCTAssertTrue(encrypted)
        let decrypted = ciphertext.withUnsafeBytes { inputBytes in
          roundTrip.withUnsafeMutableBytes { outputBytes in
            volumeKey.storageCrypt(
              keyring: keyring, input: inputBytes, capability: capability,
              mountIdentity: identity, partitionRelativeSector: 3,
              into: outputBytes, decrypt: true)
          }
        }
        XCTAssertTrue(decrypted)
        XCTAssertEqual(roundTrip, input)

        let wrongEpoch = try XCTUnwrap(
          FilesystemVolumeIdentity(
            partitionLow: 71, partitionHigh: 17, firstSector: 128,
            sectorCount: 256, keyEpoch: 10))
        XCTAssertNil(volumeKey.operate(forMount: wrongEpoch) { $0 })
        var refusedOutput = [UInt8](repeating: 0x5c, count: input.count)
        let wrongMountRefused = input.withUnsafeBytes { inputBytes in
          refusedOutput.withUnsafeMutableBytes { outputBytes in
            volumeKey.storageCrypt(
              keyring: keyring, input: inputBytes, capability: capability,
              mountIdentity: wrongEpoch, partitionRelativeSector: 3,
              into: outputBytes, decrypt: false)
          }
        }
        XCTAssertFalse(wrongMountRefused)
        XCTAssertEqual(refusedOutput, [UInt8](repeating: 0x5c, count: input.count))
        XCTAssertEqual(keyring.liveCount, 1)
      }
    }
  }


  func testSecureElementFilesystemVolumeObjectTableCompositionPrevalidatesAndBindsMount() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 1, objectCapacity: 1) { keyring, objects in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x73, identifierByte: 0x36)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let identity = try XCTUnwrap(
          FilesystemVolumeIdentity(
            partitionLow: 31, partitionHigh: 13, firstSector: 64,
            sectorCount: 512, keyEpoch: 4))
        let contextCapacity = filesystemVolumeKeyContextByteCount()
        let contextStorage = UnsafeMutableRawBufferPointer.allocate(
          byteCount: contextCapacity, alignment: 8)
        contextStorage.initializeMemory(as: UInt8.self, repeating: 0xcc)
        defer {
          contextStorage.initializeMemory(as: UInt8.self, repeating: 0)
          contextStorage.deallocate()
        }

        let exportable = deriveSecureElementFilesystemVolumeKeyObject(
          secureElement: &element, keyring: &keyring, objects: &objects,
          identity: identity,
          maximumTypeRights: KernelKeyRights.storage | KernelKeyRights.exportWrapped,
          contextStorage: contextStorage, keyScratch: keyScratch)
        XCTAssertEqual(exportable, .malformedCustodyRequest)
        XCTAssertEqual(registers.commands, [])

        let installed = deriveSecureElementFilesystemVolumeKeyObject(
          secureElement: &element, keyring: &keyring, objects: &objects,
          identity: identity, maximumTypeRights: KernelKeyRights.storage,
          contextStorage: contextStorage, keyScratch: keyScratch)
        guard case .installed(objectReference: let volumeObject) = installed else {
          XCTFail("secure-element volume object composition refused derivation: \(installed)")
          return
        }
        XCTAssertEqual(registers.commands, [.deriveKey, .deriveKey])
        XCTAssertEqual(keyring.liveCount, 1)
        XCTAssertEqual(objects.liveCount, 1)
        let snapshot = try XCTUnwrap(objects.snapshot(of: volumeObject, keyring: keyring))
        XCTAssertEqual(snapshot.kind, .filesystem)
        XCTAssertEqual(snapshot.keyClass, .storagePair)
        XCTAssertEqual(snapshot.maximumTypeRights, KernelKeyRights.storage)
        XCTAssertEqual(snapshot.volumeIdentity, identity)
        XCTAssertEqual(snapshot.backendState, .ready)
        XCTAssertEqual(
          objects.admission(
            objectReference: volumeObject, rights: KernelKeyRights.storage,
            use: .storageXTS, keyring: keyring), .admitted)
        XCTAssertTrue(keyScratch[0..<64].allSatisfy { $0 == 0 })

        let commandCount = registers.commands.count
        let objectFull = deriveSecureElementFilesystemVolumeKeyObject(
          secureElement: &element, keyring: &keyring, objects: &objects,
          identity: identity, maximumTypeRights: KernelKeyRights.storage,
          contextStorage: contextStorage, keyScratch: keyScratch)
        XCTAssertEqual(objectFull, .objectTableFull)
        XCTAssertEqual(registers.commands.count, commandCount)

        XCTAssertEqual(objects.retire(volumeObject, keyring: &keyring)?.complete, true)
        XCTAssertNotNil(
          installSecureElementTestKey(
            &keyring, [UInt8](repeating: 0x19, count: 32), .derivation))
        let keyringFull = deriveSecureElementFilesystemVolumeKeyObject(
          secureElement: &element, keyring: &keyring, objects: &objects,
          identity: identity, maximumTypeRights: KernelKeyRights.storage,
          contextStorage: contextStorage, keyScratch: keyScratch)
        XCTAssertEqual(keyringFull, .keyringFull)
        XCTAssertEqual(registers.commands.count, commandCount)
      }
    }
  }

  func testHardwareRootFailureInstallsNothingAndBackingOverlapIsEraseNothing() throws {
    try withSecureElementKeyring(capacity: 4) { keyring, backing in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x63)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let context = Array("failure context".utf8)
        registers.refuseDeriveKey = true
        let refused = context.withUnsafeBytes { contextBytes in
          installSecureElementRootKey(
            secureElement: &element, keyring: &keyring, keyClass: .authentication,
            context: contextBytes, scratch: keyScratch)
        }
        XCTAssertNil(refused)
        XCTAssertEqual(keyring.liveCount, 0)
        XCTAssertEqual(Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<32])), [UInt8](repeating: 0, count: 32))

        let backingBytes = UnsafeMutableRawBufferPointer(
          start: UnsafeMutableRawPointer(backing.baseAddress!), count: 64)
        let before = Array(UnsafeRawBufferPointer(backingBytes))
        let overlapped = context.withUnsafeBytes { contextBytes in
          installSecureElementRootKey(
            secureElement: &element, keyring: &keyring, keyClass: .authentication,
            context: contextBytes, scratch: backingBytes)
        }
        XCTAssertNil(overlapped)
        XCTAssertEqual(Array(UnsafeRawBufferPointer(backingBytes)), before)

        var aliasedStorage = [UInt8](repeating: 0x91, count: 80)
        let aliased = aliasedStorage.withUnsafeMutableBytes { storage in
          installSecureElementRootKey(
            secureElement: &element, keyring: &keyring, keyClass: .authentication,
            context: UnsafeRawBufferPointer(rebasing: storage[0..<32]),
            scratch: UnsafeMutableRawBufferPointer(rebasing: storage[16..<80]))
        }
        XCTAssertNil(aliased)
        XCTAssertEqual(aliasedStorage, [UInt8](repeating: 0x91, count: 80))
        XCTAssertEqual(registers.commands, [.deriveKey])
      }
    }
  }

  private func provisionAndInstallOneKey(
    keyring: inout KernelKeyring,
    element: inout SecureElementMailbox<SecureElementKeyModelRegisters>,
    description: SecureElementDescription,
    scratch: UnsafeMutableRawBufferPointer,
    chainByte: UInt8,
    slot: UInt32 = 0
  ) -> UInt64? {
    let chain = keyInline32(chainByte)
    var policy = [UInt8](repeating: 0, count: 32)
    guard
      policy.withUnsafeMutableBytes({
        writeSecureElementKeyPolicy(currentChain: chain, softRebootChain: nil, into: $0)
      })
    else { return nil }
    var secret = [UInt8](repeating: chainByte, count: 32)
    guard
      policy.withUnsafeBytes({ policies in
        secret.withUnsafeMutableBytes { bytes in
          sealSecureElementKey(
            secureElement: &element, description: description, slot: slot,
            keyClass: .authentication, policies: policies, secret: bytes)
        }
      }) == .sealed
    else { return nil }
    let result = unsealSecureElementKeyIntoKeyring(
      secureElement: &element, description: description, slot: slot,
      keyClass: .authentication, keyring: &keyring, scratch: scratch)
    guard case .installed(let reference) = result else { return nil }
    return reference
  }

  func testSecureElementKeyDestructionErasesBothCopiesAndRepeatsIdempotently() throws {
    try withSecureElementKeyring(capacity: 3) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x84)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())
        let reference = try XCTUnwrap(
          provisionAndInstallOneKey(
            keyring: &keyring, element: &element,
            description: description, scratch: keyScratch, chainByte: 0x84))
        XCTAssertTrue(registers.isOccupied(slot: 0))
        XCTAssertTrue(keyring.usable(reference))

        let first = try XCTUnwrap(
          destroySecureElementKey(
            secureElement: &element, description: description, slot: 0,
            keyring: &keyring, reference: reference))
        XCTAssertEqual(first.slotOutcome, .erased)
        XCTAssertTrue(first.keyringCopyDestroyed)
        XCTAssertTrue(first.complete)
        XCTAssertFalse(registers.isOccupied(slot: 0))
        XCTAssertFalse(keyring.usable(reference))
        XCTAssertEqual(keyring.liveCount, 0)

        // Repeating with the original reference is also idempotent: its
        // generation no longer names a live key, which is positive
        // already-destroyed evidence for the exact kernel copy.
        let retry = try XCTUnwrap(
          destroySecureElementKey(
            secureElement: &element, description: description, slot: 0,
            keyring: &keyring, reference: reference))
        XCTAssertEqual(retry.slotOutcome, .alreadyEmpty)
        XCTAssertFalse(retry.keyringCopyDestroyed)
        XCTAssertTrue(retry.complete)
        XCTAssertEqual(
          registers.commands,
          [.describe, .seal, .unseal, .lockSlot, .erase, .erase])
      }
    }
  }

  func testInvalidSecureElementEraseGeometryDoesNotDestroyKeyringReference() throws {
    try withSecureElementKeyring(capacity: 2) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, _ in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x85)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())
        let reference = try XCTUnwrap(
          installSecureElementTestKey(
            &keyring, [UInt8](repeating: 5, count: 32), .authentication))
        let report = destroySecureElementKey(
          secureElement: &element, description: description, slot: description.slots,
          keyring: &keyring, reference: reference)
        XCTAssertNil(report)
        XCTAssertTrue(keyring.usable(reference))

        var unsupported = description
        unsupported.interfaceVersion = 2
        let unsupportedReport = destroySecureElementKey(
          secureElement: &element, description: unsupported, slot: 0,
          keyring: &keyring, reference: reference)
        XCTAssertNil(unsupportedReport)
        XCTAssertTrue(keyring.usable(reference))
        XCTAssertEqual(registers.commands, [.describe])
      }
    }
  }

  func testSecureElementEraseFailureStillDestroysKernelCopyAndRetryCompletes() throws {
    try withSecureElementKeyring(capacity: 3) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x86)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())
        let reference = try XCTUnwrap(
          provisionAndInstallOneKey(
            keyring: &keyring, element: &element,
            description: description, scratch: keyScratch, chainByte: 0x86))

        registers.storageFailing = true
        let failed = try XCTUnwrap(
          destroySecureElementKey(
            secureElement: &element, description: description, slot: 0,
            keyring: &keyring, reference: reference))
        XCTAssertEqual(failed.slotOutcome, .refused(.storageFailure))
        XCTAssertTrue(failed.keyringCopyDestroyed)
        XCTAssertFalse(failed.complete)
        XCTAssertTrue(registers.isOccupied(slot: 0))
        XCTAssertFalse(keyring.usable(reference))

        registers.storageFailing = false
        let retry = try XCTUnwrap(
          destroySecureElementKey(
            secureElement: &element, description: description, slot: 0,
            keyring: &keyring, reference: 0))
        XCTAssertEqual(retry.slotOutcome, .erased)
        XCTAssertFalse(retry.keyringCopyDestroyed)
        XCTAssertTrue(retry.complete)
        XCTAssertFalse(registers.isOccupied(slot: 0))
      }
    }
  }

  func testSecureElementEraseTransportFailureStillDestroysKernelCopy() throws {
    try withSecureElementKeyring(capacity: 3) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x87)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())
        let reference = try XCTUnwrap(
          provisionAndInstallOneKey(
            keyring: &keyring, element: &element,
            description: description, scratch: keyScratch, chainByte: 0x87))
        registers.eraseTransportFailing = true
        let report = try XCTUnwrap(
          destroySecureElementKey(
            secureElement: &element, description: description, slot: 0,
            keyring: &keyring, reference: reference))
        XCTAssertEqual(report.slotOutcome, .indeterminate)
        XCTAssertTrue(report.keyringCopyDestroyed)
        XCTAssertFalse(report.complete)
        XCTAssertTrue(element.stopped)
        XCTAssertTrue(registers.isOccupied(slot: 0))
        XCTAssertFalse(keyring.usable(reference))
      }
    }
  }

  func testSecureElementDeviceSigningInstallsCanonicalPairAndSigns() throws {
    try withSecureElementKeyring(capacity: 3) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x91)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let pair = try XCTUnwrap(
          installSecureElementDeviceSigningKeys(
            secureElement: &element, keyring: &keyring, scratch: keyScratch))
        XCTAssertTrue(keyring.usableDeviceSigningPair(pair))
        XCTAssertEqual(keyring.liveCount, 2)
        XCTAssertEqual(registers.commands, [.deriveKey, .deriveKey])
        XCTAssertEqual(registers.deriveKeyLabels.count, 2)
        XCTAssertNotEqual(registers.deriveKeyLabels[0], registers.deriveKeyLabels[1])

        let context = Array("Tarwin device signing v1".utf8)
        var classicalLabel = [UInt8](repeating: 0, count: secureElementRootKeyLabelBytes)
        var postQuantumLabel = [UInt8](repeating: 0, count: secureElementRootKeyLabelBytes)
        context.withUnsafeBytes { contextBytes in
          classicalLabel.withUnsafeMutableBytes { output in
            XCTAssertTrue(
              writeSecureElementRootKeyLabel(
                keyClass: .signing, half: 0, context: contextBytes, into: output))
          }
          postQuantumLabel.withUnsafeMutableBytes { output in
            XCTAssertTrue(
              writeSecureElementRootKeyLabel(
                keyClass: .postQuantumSigning, half: 0, context: contextBytes, into: output))
          }
        }
        XCTAssertEqual(registers.deriveKeyLabels[0], classicalLabel)
        XCTAssertEqual(registers.deriveKeyLabels[1], postQuantumLabel)

        var publicKey = [UInt8](repeating: 0, count: devicePublicKeyByteCount)
        var signature = [UInt8](repeating: 0, count: deviceSignatureByteCount)
        var signingWork = [Int32](repeating: 0, count: mldsa65SeedSigningWorkCount)
        var verifyWork = [Int32](repeating: 0, count: mldsa65VerificationWorkCount)
        let message = Array("boot-local device signing evidence".utf8)
        let random = [UInt8](repeating: 0x53, count: 32)
        publicKey.withUnsafeMutableBytes { publicKeyBytes in
          signingWork.withUnsafeMutableBufferPointer { work in
            XCTAssertTrue(
              keyring.copyDevicePublicKey(
                classical: pair.classical, postQuantum: pair.postQuantum,
                into: publicKeyBytes, work: work))
          }
        }
        message.withUnsafeBytes { messageBytes in
          random.withUnsafeBytes { randomBytes in
            signature.withUnsafeMutableBytes { signatureBytes in
              signingWork.withUnsafeMutableBufferPointer { work in
                XCTAssertTrue(
                  keyring.signAsDevice(
                    messageBytes, classical: pair.classical,
                    postQuantum: pair.postQuantum, random: randomBytes,
                    into: signatureBytes, work: work))
              }
            }
          }
        }
        publicKey.withUnsafeBytes { publicKeyBytes in
          signature.withUnsafeBytes { signatureBytes in
            message.withUnsafeBytes { messageBytes in
              verifyWork.withUnsafeMutableBufferPointer { work in
                XCTAssertTrue(
                  deviceSignatureValid(
                    publicKey: publicKeyBytes, message: messageBytes,
                    signature: signatureBytes, work: work))
              }
            }
          }
        }
        XCTAssertTrue(keyScratch[0..<32].allSatisfy { $0 == 0 })
      }
    }
  }

  func testSecureElementDeviceSigningPartialFailureDestroysFirstHalf() throws {
    try withSecureElementKeyring(capacity: 3) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x92)
        registers.refuseDeriveKeyAfterSuccesses = 1
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        XCTAssertNil(
          installSecureElementDeviceSigningKeys(
            secureElement: &element, keyring: &keyring, scratch: keyScratch))
        XCTAssertEqual(registers.deriveKeyLabels.count, 1)
        XCTAssertEqual(keyring.liveCount, 0)
        XCTAssertTrue(keyScratch[0..<32].allSatisfy { $0 == 0 })
      }
    }
  }

  func testSecureElementDeviceSigningObjectsPreflightAndInstallBothHalves() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 2, objectCapacity: 1) { keyring, objects in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x94)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let objectFull = installSecureElementDeviceSigningKeyObjects(
          secureElement: &element, keyring: &keyring, objects: &objects,
          scratch: keyScratch)
        XCTAssertEqual(objectFull, .objectTableFull)
        XCTAssertEqual(registers.commands, [])
      }
    }

    try withSecureElementKeyringAndObjects(keyringCapacity: 1, objectCapacity: 2) { keyring, objects in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x95)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let keyringFull = installSecureElementDeviceSigningKeyObjects(
          secureElement: &element, keyring: &keyring, objects: &objects,
          scratch: keyScratch)
        XCTAssertEqual(keyringFull, .keyringFull)
        XCTAssertEqual(registers.commands, [])
      }
    }

    try withSecureElementKeyringAndObjects(keyringCapacity: 2, objectCapacity: 2) { keyring, objects in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x96)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let installed = installSecureElementDeviceSigningKeyObjects(
          secureElement: &element, keyring: &keyring, objects: &objects,
          scratch: keyScratch)
        guard case .installed(
          classicalObjectReference: let classicalObject,
          postQuantumObjectReference: let postQuantumObject) = installed
        else {
          XCTFail("device-signing object composition refused installation: \(installed)")
          return
        }
        XCTAssertEqual(registers.commands, [.deriveKey, .deriveKey])
        XCTAssertEqual(keyring.liveCount, 2)
        XCTAssertEqual(objects.liveCount, 2)
        for (object, keyClass) in [
          (classicalObject, KeyringKeyClass.signing),
          (postQuantumObject, KeyringKeyClass.postQuantumSigning),
        ] {
          let snapshot = try XCTUnwrap(objects.snapshot(of: object, keyring: keyring))
          XCTAssertEqual(snapshot.kind, .hardwareRoot)
          XCTAssertEqual(snapshot.keyClass, keyClass)
          XCTAssertEqual(
            snapshot.maximumTypeRights, KernelKeyRights.sign | KernelKeyRights.publicKey)
          XCTAssertEqual(snapshot.backendState, .ready)
        }
        XCTAssertTrue(keyScratch[0..<32].allSatisfy { $0 == 0 })
      }
    }
  }

  func testSecureElementDeviceSigningObjectPartialFailureLeavesNoCustody() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 2, objectCapacity: 2) { keyring, objects in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x97)
        registers.refuseDeriveKeyAfterSuccesses = 1
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let result = installSecureElementDeviceSigningKeyObjects(
          secureElement: &element, keyring: &keyring, objects: &objects,
          scratch: keyScratch)
        XCTAssertEqual(result, .keyInstallFailed)
        XCTAssertEqual(registers.commands, [.deriveKey, .deriveKey])
        XCTAssertEqual(registers.deriveKeyLabels.count, 1)
        XCTAssertEqual(keyring.liveCount, 0)
        XCTAssertEqual(objects.liveCount, 0)
        XCTAssertTrue(keyScratch[0..<32].allSatisfy { $0 == 0 })
      }
    }
  }

  func testSecureElementDeviceSigningRejectsShortScratchBeforeHardwareCommand() throws {
    try withSecureElementKeyring(capacity: 1) { keyring, _ in
      try withSecureElementScratchPair { mailboxScratch, _ in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x93)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        var short = [UInt8](repeating: 0xcc, count: KeyringKeyClass.signing.byteCount - 1)
        short.withUnsafeMutableBytes { scratch in
          XCTAssertNil(
            installSecureElementDeviceSigningKeys(
              secureElement: &element, keyring: &keyring, scratch: scratch))
        }
        XCTAssertTrue(registers.commands.isEmpty)
        XCTAssertEqual(keyring.liveCount, 0)
      }
    }
  }
}

private func withSecureElementInventory(
  capacity: Int,
  _ body: (inout SecureElementKeyInventory) throws -> Void
) rethrows {
  var entries = [SecureElementKeyBinding](repeating: SecureElementKeyBinding(), count: capacity + 1)
  try entries.withUnsafeMutableBufferPointer { storage in
    var inventory = SecureElementKeyInventory(storage: storage)!
    try body(&inventory)
  }
}

final class SecureElementKeyInventoryTests: XCTestCase {
  func testInventoryRecordsBindsAndRetiresGenerationCheckedAssociations() throws {
    try withSecureElementKeyring(capacity: 2) { keyring, _ in
      try withSecureElementInventory(capacity: 2) { inventory in
        XCTAssertEqual(inventory.capacity, 2)
        try withSecureElementScratchPair { mailboxScratch, _ in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x88)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let binding = try XCTUnwrap(
            inventory.record(description: description, slot: 0))
          XCTAssertEqual(inventory.liveCount, 1)
          XCTAssertEqual(
            inventory.binding(binding),
            SecureElementKeyBindingSnapshot(slot: 0, keyringReference: 0))
          XCTAssertNil(inventory.record(description: description, slot: 0))
          XCTAssertNil(inventory.record(description: description, slot: description.slots))

          let key = try XCTUnwrap(
            installSecureElementTestKey(
              &keyring, [UInt8](repeating: 8, count: 32), .authentication))
          XCTAssertFalse(inventory.bindKeyringCopy(binding, keyring: keyring, keyringReference: 0))
          XCTAssertTrue(inventory.bindKeyringCopy(binding, keyring: keyring, keyringReference: key))
          XCTAssertFalse(inventory.bindKeyringCopy(binding, keyring: keyring, keyringReference: key))
          XCTAssertEqual(
            inventory.binding(binding),
            SecureElementKeyBindingSnapshot(slot: 0, keyringReference: key))

          XCTAssertTrue(inventory.retire(binding))
          XCTAssertNil(inventory.binding(binding))
          XCTAssertFalse(inventory.retire(binding))
          let rebound = try XCTUnwrap(inventory.record(description: description, slot: 0))
          XCTAssertNotEqual(rebound, binding)
          XCTAssertEqual(inventory.liveCount, 1)
        }
      }
    }
  }

  func testInventoryDestructionErasesEveryBindingAndRepeatsAsEmpty() throws {
    try withSecureElementKeyring(capacity: 4) { keyring, _ in
      try withSecureElementInventory(capacity: 3) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x89)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let firstKey = try XCTUnwrap(
            provisionAndInstallOneInventoryKey(
              keyring: &keyring, element: &element,
              description: description, scratch: keyScratch, chainByte: 0x89, slot: 0))
          let secondKey = try XCTUnwrap(
            provisionAndInstallOneInventoryKey(
              keyring: &keyring, element: &element,
              description: description, scratch: keyScratch, chainByte: 0x89, slot: 1))
          let firstBinding = try XCTUnwrap(
            inventory.record(description: description, slot: 0))
          let secondBinding = try XCTUnwrap(
            inventory.record(description: description, slot: 1))
          XCTAssertTrue(
            inventory.bindKeyringCopy(
              firstBinding, keyring: keyring, keyringReference: firstKey))
          XCTAssertTrue(
            inventory.bindKeyringCopy(
              secondBinding, keyring: keyring, keyringReference: secondKey))

          let report = destroySecureElementKeyInventory(
            secureElement: &element, description: description,
            keyring: &keyring, inventory: &inventory)
          XCTAssertEqual(report.bindingsPresent, 2)
          XCTAssertEqual(report.slotsErased, 2)
          XCTAssertEqual(report.keyringCopiesDestroyed, 2)
          XCTAssertEqual(report.bindingsRetired, 2)
          XCTAssertEqual(report.incomplete, 0)
          XCTAssertEqual(report.invalid, 0)
          XCTAssertTrue(report.complete)
          XCTAssertEqual(inventory.liveCount, 0)
          XCTAssertFalse(registers.isOccupied(slot: 0))
          XCTAssertFalse(registers.isOccupied(slot: 1))
          XCTAssertFalse(keyring.usable(firstKey))
          XCTAssertFalse(keyring.usable(secondKey))
          XCTAssertEqual(registers.commands.filter { $0 == .erase }.count, 2)

          let retry = destroySecureElementKeyInventory(
            secureElement: &element, description: description,
            keyring: &keyring, inventory: &inventory)
          XCTAssertEqual(retry.bindingsPresent, 0)
          XCTAssertTrue(retry.complete)
          XCTAssertEqual(registers.commands.filter { $0 == .erase }.count, 2)
        }
      }
    }
  }

  func testInventoryEraseFailureDestroysAllKernelCopiesAndRetryCompletesEverySlot() throws {
    try withSecureElementKeyring(capacity: 4) { keyring, _ in
      try withSecureElementInventory(capacity: 3) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x8a)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let firstKey = try XCTUnwrap(
            provisionAndInstallOneInventoryKey(
              keyring: &keyring, element: &element,
              description: description, scratch: keyScratch, chainByte: 0x8a, slot: 0))
          let secondKey = try XCTUnwrap(
            provisionAndInstallOneInventoryKey(
              keyring: &keyring, element: &element,
              description: description, scratch: keyScratch, chainByte: 0x8a, slot: 1))
          let firstBinding = try XCTUnwrap(
            inventory.record(description: description, slot: 0))
          let secondBinding = try XCTUnwrap(
            inventory.record(description: description, slot: 1))
          XCTAssertTrue(
            inventory.bindKeyringCopy(
              firstBinding, keyring: keyring, keyringReference: firstKey))
          XCTAssertTrue(
            inventory.bindKeyringCopy(
              secondBinding, keyring: keyring, keyringReference: secondKey))

          registers.storageFailing = true
          let failed = destroySecureElementKeyInventory(
            secureElement: &element, description: description,
            keyring: &keyring, inventory: &inventory)
          XCTAssertEqual(failed.bindingsPresent, 2)
          XCTAssertEqual(failed.keyringCopiesDestroyed, 2)
          XCTAssertEqual(failed.incomplete, 2)
          XCTAssertEqual(failed.bindingsRetired, 0)
          XCTAssertFalse(failed.complete)
          XCTAssertEqual(inventory.liveCount, 2)
          XCTAssertTrue(registers.isOccupied(slot: 0))
          XCTAssertTrue(registers.isOccupied(slot: 1))
          XCTAssertFalse(keyring.usable(firstKey))
          XCTAssertFalse(keyring.usable(secondKey))

          registers.storageFailing = false
          let retry = destroySecureElementKeyInventory(
            secureElement: &element, description: description,
            keyring: &keyring, inventory: &inventory)
          XCTAssertEqual(retry.bindingsPresent, 2)
          XCTAssertEqual(retry.slotsErased, 2)
          XCTAssertEqual(retry.keyringCopiesDestroyed, 0)
          XCTAssertEqual(retry.bindingsRetired, 2)
          XCTAssertTrue(retry.complete)
          XCTAssertEqual(inventory.liveCount, 0)
          XCTAssertFalse(registers.isOccupied(slot: 0))
          XCTAssertFalse(registers.isOccupied(slot: 1))
        }
      }
    }
  }

  func testInventoryUnsealBindsCopyAsOneCustodyBoundary() throws {
    try withSecureElementKeyring(capacity: 2) { keyring, _ in
      try withSecureElementInventory(capacity: 2) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x8d)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let chain = keyInline32(0x8d)
          var policy = [UInt8](repeating: 0, count: 32)
          XCTAssertTrue(
            policy.withUnsafeMutableBytes {
              writeSecureElementKeyPolicy(currentChain: chain, softRebootChain: nil, into: $0)
            })
          var secret = [UInt8](repeating: 0x8d, count: 32)
          XCTAssertEqual(
            policy.withUnsafeBytes { policies in
              secret.withUnsafeMutableBytes { bytes in
                sealSecureElementKey(
                  secureElement: &element, description: description, slot: 0,
                  keyClass: .authentication, policies: policies, secret: bytes)
              }
            }, .sealed)
          let binding = try XCTUnwrap(inventory.record(description: description, slot: 0))

          let result = unsealSecureElementKeyIntoKeyringAndInventory(
            secureElement: &element, description: description, slot: 0,
            keyClass: .authentication, keyring: &keyring, scratch: keyScratch,
            inventory: &inventory, bindingReference: binding)
          guard case .installed(let key) = result else {
            XCTFail("inventory-composed unseal did not install: \(result)")
            return
          }
          XCTAssertTrue(keyring.usable(key))
          XCTAssertEqual(
            inventory.binding(binding),
            SecureElementKeyBindingSnapshot(slot: 0, keyringReference: key))

          let erase = destroySecureElementKeyInventory(
            secureElement: &element, description: description,
            keyring: &keyring, inventory: &inventory)
          XCTAssertTrue(erase.complete)
          XCTAssertEqual(erase.keyringCopiesDestroyed, 1)
          XCTAssertFalse(keyring.usable(key))
          XCTAssertFalse(registers.isOccupied(slot: 0))
        }
      }
    }
  }

  func testInventoryComposedUnsealRefusesWrongBindingBeforeMailboxAndPreservesKeyringRefusal() throws {
    try withSecureElementKeyring(capacity: 1) { keyring, _ in
      try withSecureElementInventory(capacity: 2) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x8e)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let binding = try XCTUnwrap(inventory.record(description: description, slot: 0))
          let wrongSlot = unsealSecureElementKeyIntoKeyringAndInventory(
            secureElement: &element, description: description, slot: 1,
            keyClass: .authentication, keyring: &keyring, scratch: keyScratch,
            inventory: &inventory, bindingReference: binding)
          XCTAssertEqual(wrongSlot, .invalidBinding)
          XCTAssertFalse(registers.commands.contains(.unseal))

          let occupant = try XCTUnwrap(
            installSecureElementTestKey(
              &keyring, [UInt8](repeating: 14, count: 32), .authentication))
          let chain = keyInline32(0x8e)
          var policy = [UInt8](repeating: 0, count: 32)
          XCTAssertTrue(
            policy.withUnsafeMutableBytes {
              writeSecureElementKeyPolicy(currentChain: chain, softRebootChain: nil, into: $0)
            })
          var secret = [UInt8](repeating: 0x8e, count: 32)
          XCTAssertEqual(
            policy.withUnsafeBytes { policies in
              secret.withUnsafeMutableBytes { bytes in
                sealSecureElementKey(
                  secureElement: &element, description: description, slot: 0,
                  keyClass: .authentication, policies: policies, secret: bytes)
              }
            }, .sealed)
          let full = unsealSecureElementKeyIntoKeyringAndInventory(
            secureElement: &element, description: description, slot: 0,
            keyClass: .authentication, keyring: &keyring, scratch: keyScratch,
            inventory: &inventory, bindingReference: binding)
          XCTAssertEqual(full, .unsealIncomplete(.keyringRefused))
          XCTAssertEqual(
            inventory.binding(binding),
            SecureElementKeyBindingSnapshot(slot: 0, keyringReference: 0))
          XCTAssertEqual(keyring.liveCount, 1)
          XCTAssertTrue(keyring.usable(occupant))
          XCTAssertTrue(registers.isOccupied(slot: 0))
        }
      }
    }
  }

  func testInventoryInvalidGeometryLeavesBothCopiesAndAssociationUntouched() throws {
    try withSecureElementKeyring(capacity: 2) { keyring, _ in
      try withSecureElementInventory(capacity: 2) { inventory in
        try withSecureElementScratchPair { mailboxScratch, _ in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x8b)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let key = try XCTUnwrap(
            installSecureElementTestKey(
              &keyring, [UInt8](repeating: 11, count: 32), .authentication))
          let binding = try XCTUnwrap(
            inventory.record(description: description, slot: 1))
          XCTAssertTrue(
            inventory.bindKeyringCopy(binding, keyring: keyring, keyringReference: key))
          var reduced = description
          reduced.slots = 1
          let report = destroySecureElementKeyInventory(
            secureElement: &element, description: reduced,
            keyring: &keyring, inventory: &inventory)
          XCTAssertEqual(report.bindingsPresent, 1)
          XCTAssertEqual(report.invalid, 1)
          XCTAssertEqual(report.incomplete, 0)
          XCTAssertEqual(report.bindingsRetired, 0)
          XCTAssertFalse(report.complete)
          XCTAssertEqual(inventory.liveCount, 1)
          XCTAssertEqual(
            inventory.binding(binding),
            SecureElementKeyBindingSnapshot(slot: 1, keyringReference: key))
          XCTAssertTrue(keyring.usable(key))
          XCTAssertFalse(registers.commands.contains(.erase))
        }
      }
    }
  }

  private func provisionAndInstallOneInventoryKey(
    keyring: inout KernelKeyring,
    element: inout SecureElementMailbox<SecureElementKeyModelRegisters>,
    description: SecureElementDescription,
    scratch: UnsafeMutableRawBufferPointer,
    chainByte: UInt8,
    slot: UInt32
  ) -> UInt64? {
    let chain = keyInline32(chainByte)
    var policy = [UInt8](repeating: 0, count: 32)
    guard
      policy.withUnsafeMutableBytes({
        writeSecureElementKeyPolicy(currentChain: chain, softRebootChain: nil, into: $0)
      })
    else { return nil }
    var secret = [UInt8](repeating: chainByte + UInt8(truncatingIfNeeded: slot), count: 32)
    guard
      policy.withUnsafeBytes({ policies in
        secret.withUnsafeMutableBytes { bytes in
          sealSecureElementKey(
            secureElement: &element, description: description, slot: slot,
            keyClass: .authentication, policies: policies, secret: bytes)
        }
      }) == .sealed
    else { return nil }
    let result = unsealSecureElementKeyIntoKeyring(
      secureElement: &element, description: description, slot: slot,
      keyClass: .authentication, keyring: &keyring, scratch: scratch)
    guard case .installed(let reference) = result else { return nil }
    return reference
  }
}

final class SecureElementKeyBenchmarkTests: XCTestCase {
  /// Exactly-once slot transfer is indexed lookup plus fixed cryptographic
  /// custody work. In particular it does not scan the keyring, so a nearly
  /// full keyring does not make boot-time key admission proportionally
  /// slower. The loose ratio absorbs host scheduling noise while catching a
  /// linear scan at this scale difference.
  func testUnsealTransferCostDoesNotGrowWithKeyringOccupancy() throws {
    func measure(liveKeys: Int) throws -> UInt64 {
      var slots = [KeyringSlot](repeating: KeyringSlot(), count: liveKeys + 8)
      return try slots.withUnsafeMutableBufferPointer { storage in
        var keyring = KernelKeyring(storage: storage)!
        for index in 0..<liveKeys {
          var material = [UInt8](repeating: UInt8(truncatingIfNeeded: index), count: 32)
          XCTAssertNotNil(
            material.withUnsafeMutableBytes {
              keyring.install(material: $0, as: .authentication)
            })
        }
        return try withSecureElementScratchPair { mailboxScratch, keyScratch in
          var samples: [UInt64] = []
          for round in 0..<8 {
            let registers = SecureElementKeyModelRegisters(chainByte: UInt8(0x40 + round))
            var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
            let description = try XCTUnwrap(element.describe())
            let chain = keyInline32(UInt8(0x40 + round))
            var policy = [UInt8](repeating: 0, count: 32)
            XCTAssertTrue(
              policy.withUnsafeMutableBytes {
                writeSecureElementKeyPolicy(currentChain: chain, softRebootChain: nil, into: $0)
              })
            var secret = [UInt8](repeating: UInt8(round + 1), count: 32)
            XCTAssertEqual(
              policy.withUnsafeBytes { policies in
                secret.withUnsafeMutableBytes { bytes in
                  sealSecureElementKey(
                    secureElement: &element, description: description, slot: 0,
                    keyClass: .authentication, policies: policies, secret: bytes)
                }
              }, .sealed)
            // Measure one complete transfer. The installed key is destroyed
            // afterwards so occupancy stays liveKeys rather than influencing
            // the next sample.
            let start = DispatchTime.now().uptimeNanoseconds
            let result = unsealSecureElementKeyIntoKeyring(
              secureElement: &element, description: description, slot: 0,
              keyClass: .authentication, keyring: &keyring, scratch: keyScratch)
            let cost = DispatchTime.now().uptimeNanoseconds - start
            guard case .installed(let reference) = result else {
              XCTFail("benchmark transfer did not install: \(result)")
              continue
            }
            XCTAssertTrue(keyring.destroy(reference))
            samples.append(cost)
          }
          return samples.min() ?? .max
        }
      }
    }

    let emptyCost = try measure(liveKeys: 8)
    let occupiedCost = try measure(liveKeys: 1024)
    XCTAssertLessThan(
      occupiedCost, max(emptyCost * 8, 2_000_000),
      "1024 live keys must not slow one indexed secure-element key transfer")
  }

  /// Hardware-root derivation and keyring admission are fixed-shape indexed
  /// operations. A full keyring must not turn installation into a scan.
  func testHardwareRootInstallCostDoesNotGrowWithKeyringOccupancy() throws {
    func measure(liveKeys: Int) throws -> UInt64 {
      var slots = [KeyringSlot](repeating: KeyringSlot(), count: liveKeys + 8)
      return try slots.withUnsafeMutableBufferPointer { storage in
        var keyring = KernelKeyring(storage: storage)!
        for index in 0..<liveKeys {
          var material = [UInt8](repeating: UInt8(truncatingIfNeeded: index), count: 32)
          XCTAssertNotNil(
            material.withUnsafeMutableBytes {
              keyring.install(material: $0, as: .authentication)
            })
        }
        return try withSecureElementScratchPair { mailboxScratch, keyScratch in
          var samples: [UInt64] = []
          for _ in 0..<8 {
            let registers = SecureElementKeyModelRegisters(chainByte: 0x51)
            var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
            let context = Array("benchmark hardware-root context".utf8)
            let start = DispatchTime.now().uptimeNanoseconds
            let reference = context.withUnsafeBytes { contextBytes in
              installSecureElementRootKey(
                secureElement: &element, keyring: &keyring, keyClass: .authentication,
                context: contextBytes, scratch: keyScratch)
            }
            let cost = DispatchTime.now().uptimeNanoseconds - start
            let installed = try XCTUnwrap(reference)
            XCTAssertTrue(keyring.destroy(installed))
            samples.append(cost)
          }
          return samples.min() ?? .max
        }
      }
    }

    let emptyCost = try measure(liveKeys: 8)
    let occupiedCost = try measure(liveKeys: 1024)
    XCTAssertLessThan(
      occupiedCost, max(emptyCost * 8, 2_000_000),
      "1024 live keys must not slow indexed hardware-root key installation")
  }

  /// Combined destruction is one bounded mailbox command plus the keyring's
  /// indexed generation-checked destroy. It must not scan either key storage,
  /// because device erase latency is part of the section 30.3 recovery
  /// security contract.
  func testSecureElementKeyDestructionCostDoesNotGrowWithKeyringOccupancy() throws {
    func measure(liveKeys: Int) throws -> UInt64 {
      var slots = [KeyringSlot](repeating: KeyringSlot(), count: liveKeys + 8)
      return try slots.withUnsafeMutableBufferPointer { storage in
        var keyring = KernelKeyring(storage: storage)!
        for index in 0..<liveKeys {
          var material = [UInt8](repeating: UInt8(truncatingIfNeeded: index), count: 32)
          XCTAssertNotNil(
            material.withUnsafeMutableBytes {
              keyring.install(material: $0, as: .authentication)
            })
        }
        return try withSecureElementScratchPair { mailboxScratch, _ in
          var samples: [UInt64] = []
          for round in 0..<8 {
            let chainByte = UInt8(0x60 + round)
            let registers = SecureElementKeyModelRegisters(chainByte: chainByte)
            var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
            let description = try XCTUnwrap(element.describe())
            let chain = keyInline32(chainByte)
            var policy = [UInt8](repeating: 0, count: 32)
            XCTAssertTrue(
              policy.withUnsafeMutableBytes {
                writeSecureElementKeyPolicy(currentChain: chain, softRebootChain: nil, into: $0)
              })
            var secret = [UInt8](repeating: chainByte, count: 32)
            XCTAssertEqual(
              policy.withUnsafeBytes { policies in
                secret.withUnsafeMutableBytes { bytes in
                  sealSecureElementKey(
                    secureElement: &element, description: description, slot: 0,
                    keyClass: .authentication, policies: policies, secret: bytes)
                }
              }, .sealed)
            var kernelCopy = [UInt8](repeating: chainByte, count: 32)
            let reference = try XCTUnwrap(
              kernelCopy.withUnsafeMutableBytes {
                keyring.install(material: $0, as: .authentication)
              })
            let start = DispatchTime.now().uptimeNanoseconds
            let report = destroySecureElementKey(
              secureElement: &element, description: description, slot: 0,
              keyring: &keyring, reference: reference)
            let cost = DispatchTime.now().uptimeNanoseconds - start
            XCTAssertEqual(report?.slotOutcome, .erased)
            XCTAssertEqual(report?.complete, true)
            samples.append(cost)
          }
          return samples.min() ?? .max
        }
      }
    }

    let emptyCost = try measure(liveKeys: 8)
    let occupiedCost = try measure(liveKeys: 1024)
    XCTAssertLessThan(
      occupiedCost, max(emptyCost * 8, 2_000_000),
      "1024 live keys must not slow indexed secure-element key destruction")
  }

  /// Inventory references are indexed like keyring references. Erase itself
  /// is necessarily linear in the number of keys because every non-volatile
  /// copy needs its own hardware command, but looking up or validating one
  /// association must not scan the inventory.
  func testSecureElementInventoryLookupCostDoesNotGrowWithOccupancy() throws {
    func measure(liveBindings: Int) throws -> UInt64 {
      var entries = [SecureElementKeyBinding](
        repeating: SecureElementKeyBinding(), count: liveBindings + 8)
      return try entries.withUnsafeMutableBufferPointer { storage in
        var inventory = SecureElementKeyInventory(storage: storage)!
        return try withSecureElementScratchPair { mailboxScratch, _ in
          let registers = SecureElementKeyModelRegisters(
            chainByte: 0x8c, slotCount: liveBindings + 8)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          var last: UInt64 = 0
          for slot in 0..<liveBindings {
            last = try XCTUnwrap(
              inventory.record(description: description, slot: UInt32(slot)))
          }
          var samples: [UInt64] = []
          for _ in 0..<8 {
            var found = 0
            let start = DispatchTime.now().uptimeNanoseconds
            for _ in 0..<512 {
              if inventory.binding(last) != nil { found += 1 }
            }
            let cost = DispatchTime.now().uptimeNanoseconds - start
            XCTAssertEqual(found, 512)
            samples.append(cost)
          }
          return samples.min() ?? .max
        }
      }
    }

    let emptyCost = try measure(liveBindings: 8)
    let occupiedCost = try measure(liveBindings: 1024)
    XCTAssertLessThan(
      occupiedCost, max(emptyCost * 8, 2_000_000),
      "1024 live bindings must not slow indexed secure-element inventory lookup")
  }
}

final class SecureElementKeyProvisioningTests: XCTestCase {
  private func fill(_ bytes: [UInt8], into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard output.count == bytes.count else { return false }
    for index in 0..<bytes.count { output[index] = bytes[index] }
    return true
  }

  func testMeasuredKeyProvisioningSealsCanonicalPolicyAndAccountsForDestruction() throws {
    try withSecureElementKeyring(capacity: 2) { keyring, _ in
      try withSecureElementInventory(capacity: 2) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x91)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let material = [UInt8](1...64)
          var draws = 0
          let report = provisionSecureElementMeasuredKey(
            secureElement: &element, description: description, slot: 0,
            keyClass: .storagePair,
            currentChain: keyInline32(0x91), softRebootChain: keyInline32(0x92),
            inventory: &inventory, secretScratch: keyScratch,
            random: { output in
              draws += 1
              return self.fill(material, into: output)
            })

          XCTAssertEqual(report.outcome, .provisioned)
          XCTAssertTrue(report.complete)
          XCTAssertEqual(draws, 1)
          let binding = try XCTUnwrap(report.bindingReference)
          XCTAssertEqual(
            inventory.binding(binding),
            SecureElementKeyBindingSnapshot(slot: 0, keyringReference: 0))
          XCTAssertEqual(registers.heldBytes(slot: 0), material)
          XCTAssertEqual(
            registers.heldPolicies(slot: 0),
            [[UInt8](repeating: 0x91, count: 32), [UInt8](repeating: 0x92, count: 32)])
          XCTAssertEqual(
            Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<64])),
            [UInt8](repeating: 0, count: 64))
          XCTAssertEqual(registers.commands.filter { $0 == .seal }.count, 1)

          let unsealed = unsealSecureElementKeyIntoKeyringAndInventory(
            secureElement: &element, description: description, slot: 0,
            keyClass: .storagePair, keyring: &keyring, scratch: keyScratch,
            inventory: &inventory, bindingReference: binding)
          guard case .installed(let key) = unsealed else {
            XCTFail("provisioned key did not unseal through its inventory binding: \(unsealed)")
            return
          }
          XCTAssertTrue(keyring.usable(key))
          XCTAssertEqual(
            inventory.binding(binding),
            SecureElementKeyBindingSnapshot(slot: 0, keyringReference: key))

          let erased = destroySecureElementKeyInventory(
            secureElement: &element, description: description,
            keyring: &keyring, inventory: &inventory)
          XCTAssertTrue(erased.complete)
          XCTAssertEqual(erased.keyringCopiesDestroyed, 1)
          XCTAssertFalse(keyring.usable(key))
          XCTAssertFalse(registers.isOccupied(slot: 0))
        }
      }
    }
  }

  func testMeasuredKeyObjectCompositionReturnsInventoryBoundReadyKey() throws {
    try withSecureElementKeyring(capacity: 2) { keyring, _ in
      try withSecureElementInventory(capacity: 2) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x93)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let material = [UInt8](repeating: 0x5a, count: 32)
          let report = provisionSecureElementMeasuredKey(
            secureElement: &element, description: description, slot: 0,
            keyClass: .authentication,
            currentChain: keyInline32(0x93), softRebootChain: nil,
            inventory: &inventory, secretScratch: keyScratch,
            random: { output in self.fill(material, into: output) })
          let binding = try XCTUnwrap(report.bindingReference)

          guard
            let key = unsealSecureElementMeasuredKeyObject(
              secureElement: &element, description: description, slot: 0,
              keyClass: .authentication, keyring: &keyring, scratch: keyScratch,
              inventory: &inventory, bindingReference: binding,
              objectID: 771, sealedTo: measurementForKeyObjectTests())
          else {
            XCTFail("measured key object composition rejected a successful unseal")
            return
          }

          XCTAssertEqual(key.id, 771)
          XCTAssertEqual(key.state, .ready)
          var backend: UInt64 = 0
          XCTAssertNotNil(key.operate { reference in
            backend = reference
            return reference
          })
          XCTAssertTrue(keyring.usable(backend))
          XCTAssertEqual(
            inventory.binding(binding),
            SecureElementKeyBindingSnapshot(slot: 0, keyringReference: backend))

          let erased = destroySecureElementKeyInventory(
            secureElement: &element, description: description,
            keyring: &keyring, inventory: &inventory)
          XCTAssertTrue(erased.complete)
          XCTAssertEqual(erased.keyringCopiesDestroyed, 1)
          XCTAssertFalse(keyring.usable(backend))
        }
      }
    }
  }

  func testMeasuredKeyObjectCompositionPrevalidatesObjectAndBindingBeforeMailbox() throws {
    try withSecureElementKeyring(capacity: 2) { keyring, _ in
      try withSecureElementInventory(capacity: 2) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x94)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let material = [UInt8](repeating: 0x31, count: 32)
          let report = provisionSecureElementMeasuredKey(
            secureElement: &element, description: description, slot: 0,
            keyClass: .authentication,
            currentChain: keyInline32(0x94), softRebootChain: nil,
            inventory: &inventory, secretScratch: keyScratch,
            random: { output in self.fill(material, into: output) })
          let binding = try XCTUnwrap(report.bindingReference)
          let measurements = measurementForKeyObjectTests()

          XCTAssertTrue(
            unsealSecureElementMeasuredKeyObject(
              secureElement: &element, description: description, slot: 0,
              keyClass: .authentication, keyring: &keyring, scratch: keyScratch,
              inventory: &inventory, bindingReference: binding,
              objectID: 0, sealedTo: measurements) == nil)
          XCTAssertTrue(
            unsealSecureElementMeasuredKeyObject(
              secureElement: &element, description: description, slot: 0,
              keyClass: .authentication, keyring: &keyring, scratch: keyScratch,
              inventory: &inventory, bindingReference: binding + (UInt64(1) << 32),
              objectID: 772, sealedTo: measurements) == nil)
          XCTAssertEqual(registers.commands.filter { $0 == .unseal }.count, 0)

          guard
            let key = unsealSecureElementMeasuredKeyObject(
              secureElement: &element, description: description, slot: 0,
              keyClass: .authentication, keyring: &keyring, scratch: keyScratch,
              inventory: &inventory, bindingReference: binding,
              objectID: 772, sealedTo: measurements)
          else {
            XCTFail("prevalidation consumed the live inventory binding")
            return
          }
          XCTAssertEqual(registers.commands.filter { $0 == .unseal }.count, 1)
          XCTAssertEqual(key.id, 772)
        }
      }
    }
  }

  func testMeasuredKeyObjectTableCompositionReturnsInventoryBoundObject() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 2, objectCapacity: 2) { keyring, objects in
      try withSecureElementInventory(capacity: 2) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x95)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let material = [UInt8](repeating: 0x63, count: 32)
          let report = provisionSecureElementMeasuredKey(
            secureElement: &element, description: description, slot: 0,
            keyClass: .authentication,
            currentChain: keyInline32(0x95), softRebootChain: nil,
            inventory: &inventory, secretScratch: keyScratch,
            random: { output in self.fill(material, into: output) })
          let binding = try XCTUnwrap(report.bindingReference)
          let measurements = measurementForKeyObjectTests()

          let result = unsealSecureElementMeasuredKeyObject(
            secureElement: &element, description: description, slot: 0,
            keyClass: .authentication, keyring: &keyring, objects: &objects,
            scratch: keyScratch, inventory: &inventory,
            bindingReference: binding,
            maximumTypeRights: KernelKeyRights.authenticate,
            sealedTo: measurements)
          guard case .installed(objectReference: let object) = result else {
            XCTFail("measured key did not enter object-table custody: \(result)")
            return
          }

          let snapshot = try XCTUnwrap(objects.snapshot(of: object, keyring: keyring))
          XCTAssertEqual(snapshot.kind, .sealedBoot)
          XCTAssertEqual(snapshot.keyClass, .authentication)
          XCTAssertEqual(snapshot.maximumTypeRights, KernelKeyRights.authenticate)
          XCTAssertEqual(snapshot.bootMeasurements, measurements)
          XCTAssertEqual(snapshot.backendState, .ready)
          XCTAssertEqual(
            objects.admission(
              objectReference: object, rights: KernelKeyRights.authenticate,
              use: .authenticate, keyring: keyring), .admitted)

          let bound = try XCTUnwrap(inventory.binding(binding))
          XCTAssertNotEqual(bound.keyringReference, 0)
          XCTAssertTrue(keyring.usable(bound.keyringReference))
          XCTAssertEqual(objects.liveCount, 1)
        }
      }
    }
  }

  func testMeasuredKeyObjectTablePreflightsCapacityRightsAndBindingBeforeMailbox() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 2, objectCapacity: 1) { keyring, objects in
      try withSecureElementInventory(capacity: 2) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x96, slotCount: 2)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let firstMaterial = [UInt8](repeating: 0x64, count: 32)
          let secondMaterial = [UInt8](repeating: 0x65, count: 32)
          let first = provisionSecureElementMeasuredKey(
            secureElement: &element, description: description, slot: 0,
            keyClass: .authentication,
            currentChain: keyInline32(0x96), softRebootChain: nil,
            inventory: &inventory, secretScratch: keyScratch,
            random: { output in self.fill(firstMaterial, into: output) })
          let second = provisionSecureElementMeasuredKey(
            secureElement: &element, description: description, slot: 1,
            keyClass: .authentication,
            currentChain: keyInline32(0x96), softRebootChain: nil,
            inventory: &inventory, secretScratch: keyScratch,
            random: { output in self.fill(secondMaterial, into: output) })
          let firstBinding = try XCTUnwrap(first.bindingReference)
          let secondBinding = try XCTUnwrap(second.bindingReference)
          let measurements = measurementForKeyObjectTests()

          let malformed = unsealSecureElementMeasuredKeyObject(
            secureElement: &element, description: description, slot: 0,
            keyClass: .authentication, keyring: &keyring, objects: &objects,
            scratch: keyScratch, inventory: &inventory,
            bindingReference: firstBinding,
            maximumTypeRights: KernelKeyRights.sign,
            sealedTo: measurements)
          XCTAssertEqual(malformed, .malformedCustodyRequest)

          let wrongBinding = unsealSecureElementMeasuredKeyObject(
            secureElement: &element, description: description, slot: 0,
            keyClass: .authentication, keyring: &keyring, objects: &objects,
            scratch: keyScratch, inventory: &inventory,
            bindingReference: firstBinding + (UInt64(1) << 32),
            maximumTypeRights: KernelKeyRights.authenticate,
            sealedTo: measurements)
          XCTAssertEqual(wrongBinding, .invalidBinding)
          XCTAssertEqual(registers.commands.filter { $0 == .unseal }.count, 0)

          let installed = unsealSecureElementMeasuredKeyObject(
            secureElement: &element, description: description, slot: 0,
            keyClass: .authentication, keyring: &keyring, objects: &objects,
            scratch: keyScratch, inventory: &inventory,
            bindingReference: firstBinding,
            maximumTypeRights: KernelKeyRights.authenticate,
            sealedTo: measurements)
          guard case .installed(objectReference: let firstObject) = installed else {
            XCTFail("first measured key did not enter object custody: \(installed)")
            return
          }
          XCTAssertEqual(registers.commands.filter { $0 == .unseal }.count, 1)

          let full = unsealSecureElementMeasuredKeyObject(
            secureElement: &element, description: description, slot: 1,
            keyClass: .authentication, keyring: &keyring, objects: &objects,
            scratch: keyScratch, inventory: &inventory,
            bindingReference: secondBinding,
            maximumTypeRights: KernelKeyRights.authenticate,
            sealedTo: measurements)
          XCTAssertEqual(full, .objectTableFull)
          XCTAssertEqual(registers.commands.filter { $0 == .unseal }.count, 1)
          XCTAssertFalse(registers.isLocked(slot: 1))
          XCTAssertEqual(keyring.liveCount, 1)

          let retirement = objects.retire(firstObject, keyring: &keyring)
          XCTAssertEqual(retirement?.complete, true)
          let afterFreeing = unsealSecureElementMeasuredKeyObject(
            secureElement: &element, description: description, slot: 1,
            keyClass: .authentication, keyring: &keyring, objects: &objects,
            scratch: keyScratch, inventory: &inventory,
            bindingReference: secondBinding,
            maximumTypeRights: KernelKeyRights.authenticate,
            sealedTo: measurements)
          guard case .installed = afterFreeing else {
            XCTFail("freeing the object row did not admit the second key: \(afterFreeing)")
            return
          }
          XCTAssertEqual(registers.commands.filter { $0 == .unseal }.count, 2)
        }
      }
    }
  }


  func testMeasuredStoragePairObjectTableCompositionRequiresAndStoresVolumeIdentity() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 2, objectCapacity: 1) { keyring, objects in
      try withSecureElementInventory(capacity: 1) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x97)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let material = [UInt8](1...64)
          let report = provisionSecureElementMeasuredKey(
            secureElement: &element, description: description, slot: 0,
            keyClass: .storagePair,
            currentChain: keyInline32(0x97), softRebootChain: nil,
            inventory: &inventory, secretScratch: keyScratch,
            random: { output in self.fill(material, into: output) })
          let binding = try XCTUnwrap(report.bindingReference)
          let measurements = measurementForKeyObjectTests()
          let identity = try XCTUnwrap(FilesystemVolumeIdentity(
            partitionLow: 71, partitionHigh: 72, firstSector: 96,
            sectorCount: 384, keyEpoch: 11))

          let missingIdentity = unsealSecureElementMeasuredKeyObject(
            secureElement: &element, description: description, slot: 0,
            keyClass: .storagePair, keyring: &keyring, objects: &objects,
            scratch: keyScratch, inventory: &inventory,
            bindingReference: binding,
            maximumTypeRights: KernelKeyRights.storage,
            sealedTo: measurements)
          XCTAssertEqual(missingIdentity, .malformedCustodyRequest)
          XCTAssertEqual(registers.commands.filter { $0 == .unseal }.count, 0)
          XCTAssertFalse(registers.isLocked(slot: 0))

          let installed = unsealSecureElementMeasuredKeyObject(
            secureElement: &element, description: description, slot: 0,
            keyClass: .storagePair, keyring: &keyring, objects: &objects,
            scratch: keyScratch, inventory: &inventory,
            bindingReference: binding,
            maximumTypeRights: KernelKeyRights.storage,
            sealedTo: measurements, volumeIdentity: identity)
          guard case .installed(objectReference: let object) = installed else {
            XCTFail("measured volume key did not enter object custody: \(installed)")
            return
          }
          XCTAssertEqual(registers.commands.filter { $0 == .unseal }.count, 1)
          let snapshot = try XCTUnwrap(objects.snapshot(of: object, keyring: keyring))
          XCTAssertEqual(snapshot.kind, .sealedBoot)
          XCTAssertEqual(snapshot.keyClass, .storagePair)
          XCTAssertEqual(snapshot.maximumTypeRights, KernelKeyRights.storage)
          XCTAssertEqual(snapshot.bootMeasurements, measurements)
          XCTAssertEqual(snapshot.volumeIdentity, identity)
          XCTAssertEqual(snapshot.backendState, .ready)
          XCTAssertEqual(
            objects.admission(
              objectReference: object, rights: KernelKeyRights.storage,
              use: .storageXTS, keyring: keyring), .admitted)
        }
      }
    }
  }

  func testMeasuredKeyProvisioningRejectsInvalidShapeAndCapacityBeforeEntropy() throws {
    try withSecureElementInventory(capacity: 2) { inventory in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x93)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())
        var draws = 0
        func random(_ output: UnsafeMutableRawBufferPointer) -> Bool {
          draws += 1
          for index in 0..<output.count { output[index] = UInt8(truncatingIfNeeded: index + 1) }
          return true
        }

        let duplicatePolicy = provisionSecureElementMeasuredKey(
          secureElement: &element, description: description, slot: 0,
          keyClass: .authentication,
          currentChain: keyInline32(0x93), softRebootChain: keyInline32(0x93),
          inventory: &inventory, secretScratch: keyScratch, random: random)
        XCTAssertEqual(duplicatePolicy, SecureElementMeasuredKeyProvisionReport(outcome: .invalidRequest))

        let outOfRange = provisionSecureElementMeasuredKey(
          secureElement: &element, description: description, slot: description.slots,
          keyClass: .authentication,
          currentChain: keyInline32(0x93), softRebootChain: nil,
          inventory: &inventory, secretScratch: keyScratch, random: random)
        XCTAssertEqual(outOfRange, SecureElementMeasuredKeyProvisionReport(outcome: .invalidRequest))

        let shortScratch = UnsafeMutableRawBufferPointer(rebasing: keyScratch[0..<31])
        let short = provisionSecureElementMeasuredKey(
          secureElement: &element, description: description, slot: 0,
          keyClass: .authentication,
          currentChain: keyInline32(0x93), softRebootChain: nil,
          inventory: &inventory, secretScratch: shortScratch, random: random)
        XCTAssertEqual(short, SecureElementMeasuredKeyProvisionReport(outcome: .invalidRequest))

        XCTAssertEqual(draws, 0)
        XCTAssertEqual(inventory.liveCount, 0)
        XCTAssertFalse(registers.commands.contains(.seal))

        let existing = try XCTUnwrap(inventory.record(description: description, slot: 0))
        XCTAssertNotNil(existing)
        let duplicateSlot = provisionSecureElementMeasuredKey(
          secureElement: &element, description: description, slot: 0,
          keyClass: .authentication,
          currentChain: keyInline32(0x93), softRebootChain: nil,
          inventory: &inventory, secretScratch: keyScratch, random: random)
        XCTAssertEqual(duplicateSlot, SecureElementMeasuredKeyProvisionReport(outcome: .invalidRequest))
        XCTAssertEqual(draws, 0)
        XCTAssertFalse(registers.commands.contains(.seal))
      }
    }
  }

  func testMeasuredKeyProvisioningInventoryCoverageExhaustionHappensBeforeEntropy() throws {
    try withSecureElementInventory(capacity: 1) { inventory in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x94)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())
        var draws = 0
        let report = provisionSecureElementMeasuredKey(
          secureElement: &element, description: description, slot: 1,
          keyClass: .authentication,
          currentChain: keyInline32(0x94), softRebootChain: nil,
          inventory: &inventory, secretScratch: keyScratch,
          random: { output in
            draws += 1
            for index in 0..<output.count { output[index] = 1 }
            return true
          })
        XCTAssertEqual(report, SecureElementMeasuredKeyProvisionReport(outcome: .inventoryFull))
        XCTAssertEqual(draws, 0)
        XCTAssertEqual(inventory.liveCount, 0)
        XCTAssertFalse(registers.commands.contains(.seal))
      }
    }
  }

  func testMeasuredKeyProvisioningRandomFailureAndUnsuitablePairEraseEverything() throws {
    try withSecureElementInventory(capacity: 2) { inventory in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x95)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())

        let failed = provisionSecureElementMeasuredKey(
          secureElement: &element, description: description, slot: 0,
          keyClass: .authentication,
          currentChain: keyInline32(0x95), softRebootChain: nil,
          inventory: &inventory, secretScratch: keyScratch,
          random: { output in
            for index in 0..<output.count { output[index] = 0x55 }
            return false
          })
        XCTAssertEqual(failed, SecureElementMeasuredKeyProvisionReport(outcome: .randomUnavailable))
        XCTAssertEqual(inventory.liveCount, 0)
        XCTAssertFalse(registers.commands.contains(.seal))
        XCTAssertEqual(
          Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<32])),
          [UInt8](repeating: 0, count: 32))

        let equalHalves = provisionSecureElementMeasuredKey(
          secureElement: &element, description: description, slot: 0,
          keyClass: .storagePair,
          currentChain: keyInline32(0x95), softRebootChain: nil,
          inventory: &inventory, secretScratch: keyScratch,
          random: { output in
            for index in 0..<output.count { output[index] = 0x66 }
            return true
          })
        XCTAssertEqual(equalHalves, SecureElementMeasuredKeyProvisionReport(outcome: .randomUnavailable))
        XCTAssertEqual(inventory.liveCount, 0)
        XCTAssertFalse(registers.commands.contains(.seal))
        XCTAssertEqual(
          Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<64])),
          [UInt8](repeating: 0, count: 64))
      }
    }
  }

  func testMeasuredKeyProvisioningRefusalAndTransportFailureKeepDestructionAssociation() throws {
    try withSecureElementInventory(capacity: 2) { inventory in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x96)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())
        registers.storageFailing = true
        let refused = provisionSecureElementMeasuredKey(
          secureElement: &element, description: description, slot: 0,
          keyClass: .authentication,
          currentChain: keyInline32(0x96), softRebootChain: nil,
          inventory: &inventory, secretScratch: keyScratch,
          random: { self.fill([UInt8](1...32), into: $0) })
        XCTAssertEqual(refused.outcome, .refused(.storageFailure))
        let refusedBinding = try XCTUnwrap(refused.bindingReference)
        XCTAssertEqual(
          inventory.binding(refusedBinding),
          SecureElementKeyBindingSnapshot(slot: 0, keyringReference: 0))

        registers.storageFailing = false
        registers.sealTransportFailing = true
        let transport = provisionSecureElementMeasuredKey(
          secureElement: &element, description: description, slot: 1,
          keyClass: .authentication,
          currentChain: keyInline32(0x96), softRebootChain: nil,
          inventory: &inventory, secretScratch: keyScratch,
          random: { self.fill([UInt8](33...64), into: $0) })
        XCTAssertEqual(transport.outcome, .transportFailure)
        let transportBinding = try XCTUnwrap(transport.bindingReference)
        XCTAssertEqual(
          inventory.binding(transportBinding),
          SecureElementKeyBindingSnapshot(slot: 1, keyringReference: 0))
        XCTAssertEqual(inventory.liveCount, 2)
        XCTAssertTrue(element.stopped)
        XCTAssertEqual(
          Array(UnsafeRawBufferPointer(rebasing: keyScratch[0..<32])),
          [UInt8](repeating: 0, count: 32))
      }
    }
  }

  /// Recording the destruction association is an indexed operation. The
  /// hardware command cost is constant here; what must not happen is for
  /// provisioning one more slot to scan every association already present.
  func testMeasuredKeyProvisioningCostDoesNotGrowWithInventoryPopulation() throws {
    func measure(capacity: Int) throws -> UInt64 {
      var entries = [SecureElementKeyBinding](
        repeating: SecureElementKeyBinding(), count: capacity + 1)
      return try entries.withUnsafeMutableBufferPointer { storage in
        var inventory = SecureElementKeyInventory(storage: storage)!
        return try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(
            chainByte: 0x97, slotCount: capacity)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          // Slots zero through seven are the measured operations. Every
          // later slot already has an association, so the small and large
          // cases differ in population rather than in the operation itself.
          for slot in 8..<capacity {
            XCTAssertNotNil(inventory.record(description: description, slot: UInt32(slot)))
          }
          var samples: [UInt64] = []
          for round in 0..<4 {
            let slot = UInt32(round)
            let start = DispatchTime.now().uptimeNanoseconds
            let report = provisionSecureElementMeasuredKey(
              secureElement: &element, description: description,
              slot: slot, keyClass: .authentication,
              currentChain: keyInline32(0x97), softRebootChain: nil,
              inventory: &inventory, secretScratch: keyScratch,
              random: { self.fill([UInt8](repeating: UInt8(round + 1), count: 32), into: $0) })
            let cost = DispatchTime.now().uptimeNanoseconds - start
            XCTAssertEqual(report.outcome, .provisioned)
            samples.append(cost)
          }
          return samples.min() ?? .max
        }
      }
    }

    let small = try measure(capacity: 32)
    let large = try measure(capacity: 1_024)
    XCTAssertLessThan(
      large, max(small * 8, 2_000_000),
      "provisioning must remain indexed when the destruction inventory is populated")
  }

  private func provisionAndInstallOneInventoryKey(
    keyring: inout KernelKeyring,
    element: inout SecureElementMailbox<SecureElementKeyModelRegisters>,
    description: SecureElementDescription,
    scratch: UnsafeMutableRawBufferPointer,
    chainByte: UInt8,
    slot: UInt32
  ) -> UInt64? {
    let chain = keyInline32(chainByte)
    var policy = [UInt8](repeating: 0, count: 32)
    guard
      policy.withUnsafeMutableBytes({
        writeSecureElementKeyPolicy(currentChain: chain, softRebootChain: nil, into: $0)
      })
    else { return nil }
    var secret = [UInt8](repeating: chainByte + UInt8(truncatingIfNeeded: slot), count: 32)
    guard
      policy.withUnsafeBytes({ policies in
        secret.withUnsafeMutableBytes { bytes in
          sealSecureElementKey(
            secureElement: &element, description: description, slot: slot,
            keyClass: .authentication, policies: policies, secret: bytes)
        }
      }) == .sealed
    else { return nil }
    let result = unsealSecureElementKeyIntoKeyring(
      secureElement: &element, description: description, slot: slot,
      keyClass: .authentication, keyring: &keyring, scratch: scratch)
    guard case .installed(let reference) = result else { return nil }
    return reference
  }

  private func provisionAndInstallOneInventoryObjectKey(
    keyring: inout KernelKeyring,
    objects: inout KernelKeyObjectTable,
    element: inout SecureElementMailbox<SecureElementKeyModelRegisters>,
    description: SecureElementDescription,
    scratch: UnsafeMutableRawBufferPointer,
    inventory: inout SecureElementKeyInventory,
    chainByte: UInt8,
    slot: UInt32
  ) -> (object: UInt64, backend: UInt64, binding: UInt64)? {
    let material = [UInt8](repeating: chainByte + UInt8(truncatingIfNeeded: slot), count: 32)
    let report = provisionSecureElementMeasuredKey(
      secureElement: &element, description: description, slot: slot,
      keyClass: .authentication,
      currentChain: keyInline32(chainByte), softRebootChain: nil,
      inventory: &inventory, secretScratch: scratch,
      random: { output in self.fill(material, into: output) })
    guard let binding = report.bindingReference else { return nil }
    let result = unsealSecureElementMeasuredKeyObject(
      secureElement: &element, description: description, slot: slot,
      keyClass: .authentication, keyring: &keyring, objects: &objects,
      scratch: scratch, inventory: &inventory, bindingReference: binding,
      maximumTypeRights: KernelKeyRights.authenticate,
      sealedTo: measurementForKeyObjectTests())
    guard case .installed(objectReference: let object) = result,
      let bound = inventory.binding(binding), bound.keyringReference != 0
    else { return nil }
    return (object, bound.keyringReference, binding)
  }

  func testObjectKeyDestructionRetiresCustodyAndErasesBothCopies() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 3, objectCapacity: 2) { keyring, objects in
      try withSecureElementInventory(capacity: 2) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x9a)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let installed = try XCTUnwrap(
            provisionAndInstallOneInventoryObjectKey(
              keyring: &keyring, objects: &objects, element: &element,
              description: description, scratch: keyScratch,
              inventory: &inventory, chainByte: 0x9a, slot: 0))
          XCTAssertTrue(registers.isOccupied(slot: 0))
          XCTAssertEqual(
            objects.objectReference(owningBackend: installed.backend, keyring: keyring),
            installed.object)
          XCTAssertNotNil(objects.snapshot(of: installed.object, keyring: keyring))

          let first = try XCTUnwrap(
            destroySecureElementKeyObject(
              secureElement: &element, description: description, slot: 0,
              keyring: &keyring, objects: &objects, reference: installed.backend))
          XCTAssertEqual(first.slotOutcome, .erased)
          XCTAssertTrue(first.keyringCopyDestroyed)
          XCTAssertTrue(first.objectCustodyRetired)
          XCTAssertTrue(first.complete)
          XCTAssertFalse(registers.isOccupied(slot: 0))
          XCTAssertFalse(keyring.usable(installed.backend))
          XCTAssertNil(objects.snapshot(of: installed.object, keyring: keyring))
          XCTAssertNil(
            objects.objectReference(owningBackend: installed.backend, keyring: keyring))
          XCTAssertEqual(objects.liveCount, 0)
          XCTAssertEqual(keyring.liveCount, 0)

          let retry = try XCTUnwrap(
            destroySecureElementKeyObject(
              secureElement: &element, description: description, slot: 0,
              keyring: &keyring, objects: &objects, reference: installed.backend))
          XCTAssertEqual(retry.slotOutcome, .alreadyEmpty)
          XCTAssertFalse(retry.keyringCopyDestroyed)
          XCTAssertFalse(retry.objectCustodyRetired)
          XCTAssertTrue(retry.complete)
        }
      }
    }
  }

  func testObjectKeyDestructionOfRawCopyUsesRawKeyringPath() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 3, objectCapacity: 2) { keyring, objects in
      try withSecureElementScratchPair { mailboxScratch, keyScratch in
        let registers = SecureElementKeyModelRegisters(chainByte: 0x9b)
        var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
        let description = try XCTUnwrap(element.describe())
        let reference = try XCTUnwrap(
          provisionAndInstallOneInventoryKey(
            keyring: &keyring, element: &element,
            description: description, scratch: keyScratch, chainByte: 0x9b, slot: 0))
        XCTAssertNil(objects.objectReference(owningBackend: reference, keyring: keyring))

        let report = try XCTUnwrap(
          destroySecureElementKeyObject(
            secureElement: &element, description: description, slot: 0,
            keyring: &keyring, objects: &objects, reference: reference))
        XCTAssertEqual(report.slotOutcome, .erased)
        XCTAssertTrue(report.keyringCopyDestroyed)
        XCTAssertFalse(report.objectCustodyRetired)
        XCTAssertTrue(report.complete)
        XCTAssertFalse(keyring.usable(reference))
      }
    }
  }

  func testInvalidEraseGeometryRetiresNoObjectCustody() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 2, objectCapacity: 1) { keyring, objects in
      try withSecureElementInventory(capacity: 2) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x9c)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let installed = try XCTUnwrap(
            provisionAndInstallOneInventoryObjectKey(
              keyring: &keyring, objects: &objects, element: &element,
              description: description, scratch: keyScratch,
              inventory: &inventory, chainByte: 0x9c, slot: 0))

          let report = destroySecureElementKeyObject(
            secureElement: &element, description: description, slot: description.slots,
            keyring: &keyring, objects: &objects, reference: installed.backend)
          XCTAssertNil(report)
          XCTAssertTrue(keyring.usable(installed.backend))
          XCTAssertNotNil(objects.snapshot(of: installed.object, keyring: keyring))
          XCTAssertEqual(objects.liveCount, 1)
        }
      }
    }
  }

  func testObjectEraseFailureStillRetiresCustodyAndRetryCompletes() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 3, objectCapacity: 2) { keyring, objects in
      try withSecureElementInventory(capacity: 2) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x9d)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let installed = try XCTUnwrap(
            provisionAndInstallOneInventoryObjectKey(
              keyring: &keyring, objects: &objects, element: &element,
              description: description, scratch: keyScratch,
              inventory: &inventory, chainByte: 0x9d, slot: 0))

          registers.storageFailing = true
          let failed = try XCTUnwrap(
            destroySecureElementKeyObject(
              secureElement: &element, description: description, slot: 0,
              keyring: &keyring, objects: &objects, reference: installed.backend))
          XCTAssertEqual(failed.slotOutcome, .refused(.storageFailure))
          XCTAssertTrue(failed.keyringCopyDestroyed)
          XCTAssertTrue(failed.objectCustodyRetired)
          XCTAssertFalse(failed.complete)
          XCTAssertTrue(registers.isOccupied(slot: 0))
          XCTAssertFalse(keyring.usable(installed.backend))
          XCTAssertNil(objects.snapshot(of: installed.object, keyring: keyring))
          XCTAssertEqual(objects.liveCount, 0)

          registers.storageFailing = false
          let retry = try XCTUnwrap(
            destroySecureElementKeyObject(
              secureElement: &element, description: description, slot: 0,
              keyring: &keyring, objects: &objects, reference: 0))
          XCTAssertEqual(retry.slotOutcome, .erased)
          XCTAssertFalse(retry.keyringCopyDestroyed)
          XCTAssertTrue(retry.complete)
          XCTAssertFalse(registers.isOccupied(slot: 0))
        }
      }
    }
  }

  func testObjectInventoryPassDestroysMixedCustodyAndRepeatsAsEmpty() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 4, objectCapacity: 2) { keyring, objects in
      try withSecureElementInventory(capacity: 3) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x9e, slotCount: 2)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let objectKey = try XCTUnwrap(
            provisionAndInstallOneInventoryObjectKey(
              keyring: &keyring, objects: &objects, element: &element,
              description: description, scratch: keyScratch,
              inventory: &inventory, chainByte: 0x9e, slot: 0))
          let rawKey = try XCTUnwrap(
            provisionAndInstallOneInventoryKey(
              keyring: &keyring, element: &element,
              description: description, scratch: keyScratch, chainByte: 0x9e, slot: 1))
          let rawBinding = try XCTUnwrap(inventory.record(description: description, slot: 1))
          XCTAssertTrue(
            inventory.bindKeyringCopy(rawBinding, keyring: keyring, keyringReference: rawKey))
          XCTAssertEqual(objects.liveCount, 1)

          let report = destroySecureElementKeyObjectInventory(
            secureElement: &element, description: description,
            keyring: &keyring, objects: &objects, inventory: &inventory)
          XCTAssertEqual(report.bindingsPresent, 2)
          XCTAssertEqual(report.slotsErased, 2)
          XCTAssertEqual(report.keyringCopiesDestroyed, 2)
          XCTAssertEqual(report.objectCustodiesRetired, 1)
          XCTAssertEqual(report.bindingsRetired, 2)
          XCTAssertEqual(report.incomplete, 0)
          XCTAssertEqual(report.invalid, 0)
          XCTAssertTrue(report.complete)
          XCTAssertEqual(inventory.liveCount, 0)
          XCTAssertFalse(registers.isOccupied(slot: 0))
          XCTAssertFalse(registers.isOccupied(slot: 1))
          XCTAssertFalse(keyring.usable(objectKey.backend))
          XCTAssertFalse(keyring.usable(rawKey))
          XCTAssertNil(objects.snapshot(of: objectKey.object, keyring: keyring))
          XCTAssertEqual(objects.liveCount, 0)
          XCTAssertEqual(keyring.liveCount, 0)

          let retry = destroySecureElementKeyObjectInventory(
            secureElement: &element, description: description,
            keyring: &keyring, objects: &objects, inventory: &inventory)
          XCTAssertEqual(retry.bindingsPresent, 0)
          XCTAssertTrue(retry.complete)
        }
      }
    }
  }

  func testObjectInventoryEraseFailureRetiresAllKernelCopiesAndRetryCompletes() throws {
    try withSecureElementKeyringAndObjects(keyringCapacity: 4, objectCapacity: 2) { keyring, objects in
      try withSecureElementInventory(capacity: 3) { inventory in
        try withSecureElementScratchPair { mailboxScratch, keyScratch in
          let registers = SecureElementKeyModelRegisters(chainByte: 0x9f, slotCount: 2)
          var element = try XCTUnwrap(secureElementMailbox(registers, scratch: mailboxScratch))
          let description = try XCTUnwrap(element.describe())
          let objectKey = try XCTUnwrap(
            provisionAndInstallOneInventoryObjectKey(
              keyring: &keyring, objects: &objects, element: &element,
              description: description, scratch: keyScratch,
              inventory: &inventory, chainByte: 0x9f, slot: 0))
          let rawKey = try XCTUnwrap(
            provisionAndInstallOneInventoryKey(
              keyring: &keyring, element: &element,
              description: description, scratch: keyScratch, chainByte: 0x9f, slot: 1))
          let rawBinding = try XCTUnwrap(inventory.record(description: description, slot: 1))
          XCTAssertTrue(
            inventory.bindKeyringCopy(rawBinding, keyring: keyring, keyringReference: rawKey))

          registers.storageFailing = true
          let failed = destroySecureElementKeyObjectInventory(
            secureElement: &element, description: description,
            keyring: &keyring, objects: &objects, inventory: &inventory)
          XCTAssertEqual(failed.bindingsPresent, 2)
          XCTAssertEqual(failed.keyringCopiesDestroyed, 2)
          XCTAssertEqual(failed.objectCustodiesRetired, 1)
          XCTAssertEqual(failed.incomplete, 2)
          XCTAssertEqual(failed.bindingsRetired, 0)
          XCTAssertFalse(failed.complete)
          XCTAssertEqual(inventory.liveCount, 2)
          XCTAssertNil(objects.snapshot(of: objectKey.object, keyring: keyring))
          XCTAssertEqual(objects.liveCount, 0)
          XCTAssertFalse(keyring.usable(rawKey))

          registers.storageFailing = false
          let retry = destroySecureElementKeyObjectInventory(
            secureElement: &element, description: description,
            keyring: &keyring, objects: &objects, inventory: &inventory)
          XCTAssertEqual(retry.bindingsPresent, 2)
          XCTAssertEqual(retry.slotsErased, 2)
          XCTAssertEqual(retry.keyringCopiesDestroyed, 0)
          XCTAssertEqual(retry.objectCustodiesRetired, 0)
          XCTAssertEqual(retry.bindingsRetired, 2)
          XCTAssertTrue(retry.complete)
          XCTAssertEqual(inventory.liveCount, 0)
          XCTAssertFalse(registers.isOccupied(slot: 0))
          XCTAssertFalse(registers.isOccupied(slot: 1))
        }
      }
    }
  }
}
