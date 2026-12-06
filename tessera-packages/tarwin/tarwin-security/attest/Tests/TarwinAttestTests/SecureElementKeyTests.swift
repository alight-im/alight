import TarwinBoot
import TarwinSecurity
import XCTest
@testable import TarwinAttest

private func keyInline32(_ byte: UInt8) -> InlineArray<32, UInt8> {
  InlineArray<32, UInt8>(repeating: byte)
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
  private var slots: [HeldSecureElementKey?]
  private var lockedSlots: [Bool]
  let slotBytes: UInt32 = 64
  var storageFailing = false
  var lockFailing = false
  var lockTransportFailing = false
  var corruptUnsealAnswer = false
  private(set) var commands: [SecureElementCommand] = []

  init(chainByte: UInt8, slotCount: Int = 2) {
    chain = [UInt8](repeating: chainByte, count: 32)
    slots = [HeldSecureElementKey?](repeating: nil, count: slotCount)
    lockedSlots = [Bool](repeating: false, count: slotCount)
  }

  func isLocked(slot: Int) -> Bool { lockedSlots[slot] }
  func isOccupied(slot: Int) -> Bool { slots[slot] != nil }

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
}
