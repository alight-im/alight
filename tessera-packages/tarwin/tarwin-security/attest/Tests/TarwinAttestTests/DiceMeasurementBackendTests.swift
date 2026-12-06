import KCore
import TarwinBoot
import TarwinSecurity
import XCTest
@testable import TarwinAttest

private func diceInline32(_ byte: UInt8) -> InlineArray<32, UInt8> {
  InlineArray<32, UInt8>(repeating: byte)
}

private func diceBytes(_ value: InlineArray<32, UInt8>) -> [UInt8] {
  (0..<32).map { value[$0] }
}

private func diceSHA256(_ input: [UInt8]) -> [UInt8] {
  var output = [UInt8](repeating: 0, count: 32)
  input.withUnsafeBytes { input in
    output.withUnsafeMutableBytes { sha256(input, into: $0) }
  }
  return output
}

private func diceModelChainExtended(_ chain: [UInt8], by input: [UInt8]) -> [UInt8] {
  diceSHA256(chain + diceSHA256(input))
}

/// Independent RFC 2104 HMAC-SHA-256 for the test secure element's key
/// derivation, so the bridge is checked through the mailbox rather than by
/// reusing the production keyring implementation.
private func diceModelHMAC(key: [UInt8], message: [UInt8]) -> [UInt8] {
  var innerPad = [UInt8](repeating: 0x36, count: 64)
  var outerPad = [UInt8](repeating: 0x5c, count: 64)
  for index in 0..<min(key.count, 64) {
    innerPad[index] ^= key[index]
    outerPad[index] ^= key[index]
  }
  return diceSHA256(outerPad + diceSHA256(innerPad + message))
}

private struct DiceHostBytes: ByteBuffer {
  var bytes: [UInt8]

  init(count: Int) { bytes = [UInt8](repeating: 0, count: count) }

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
}

/// A synchronous interface-version-1 secure element behind the mailbox
/// registers. It implements only derive and readState; the exact wire shape
/// matters because the backend must use the real mailbox driver, not a test
/// side channel.
private final class DiceModelRegisters: SecureElementRegisters {
  private static let identity: UInt32 = 0x4543_4944
  private static let ready: UInt32 = 2

  private var status: UInt32 = 0
  private var length: UInt32 = 0
  private var buffer = [UInt8](repeating: 0, count: 256)
  private(set) var chain: [UInt8]
  private(set) var identifier: [UInt8]
  private(set) var derivations: UInt32 = 0
  var locked = false
  var refuseDerive = false
  var refuseDeriveKey = false
  var corruptStateAnswer = false
  private(set) var derivationInputs: [[UInt8]] = []
  private(set) var commands: [UInt32] = []

  init(chainByte: UInt8 = 0, identifierByte: UInt8 = 0x42) {
    chain = [UInt8](repeating: chainByte, count: 32)
    identifier = [UInt8](repeating: identifierByte, count: 32)
  }

  private func word(in bytes: [UInt8], at index: Int) -> UInt32 {
    UInt32(bytes[index]) | UInt32(bytes[index + 1]) << 8
      | UInt32(bytes[index + 2]) << 16 | UInt32(bytes[index + 3]) << 24
  }

  private func writeWord(_ value: UInt32, into bytes: inout [UInt8], at index: Int) {
    for byte in 0..<4 {
      bytes[index + byte] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
    }
  }

  private func answer(_ answerStatus: UInt32, body: [UInt8]) {
    buffer = [UInt8](repeating: 0, count: buffer.count)
    writeWord(answerStatus, into: &buffer, at: 0)
    for index in 0..<body.count { buffer[4 + index] = body[index] }
    length = UInt32(4 + body.count)
    status = Self.ready
  }

  private func submit() {
    let message = Array(buffer[..<Int(length)])
    guard message.count >= 4 else {
      answer(2, body: [])
      return
    }
    let command = word(in: message, at: 0)
    commands.append(command)
    let operands = Array(message.dropFirst(4))
    switch command {
    case 2:
      guard !refuseDerive else {
        answer(11, body: [])
        return
      }
      guard operands.count >= 1, operands.count <= 128 else {
        answer(2, body: [])
        return
      }
      guard !locked else {
        answer(4, body: [])
        return
      }
      derivationInputs.append(operands)
      identifier = diceModelHMAC(key: identifier, message: operands)
      chain = diceModelChainExtended(chain, by: operands)
      derivations += 1
      answer(0, body: [])
    case 4:
      var stateChain = chain
      if corruptStateAnswer { stateChain[0] ^= 1 }
      var body = stateChain
      var count = [UInt8](repeating: 0, count: 4)
      writeWord(derivations, into: &count, at: 0)
      var lockedBytes = [UInt8](repeating: 0, count: 4)
      writeWord(locked ? 1 : 0, into: &lockedBytes, at: 0)
      body += count + lockedBytes
      answer(0, body: body)
    case 6:
      guard !refuseDeriveKey else {
        answer(4, body: [])
        return
      }
      guard operands.count <= 64 else {
        answer(2, body: [])
        return
      }
      answer(
        0,
        body: diceModelHMAC(
          key: identifier, message: Array("Tarwin DICE key 1".utf8) + operands))
    default:
      answer(1, body: [])
    }
  }

  func load(_ offset: UInt32) -> UInt32 {
    switch offset {
    case 0x00: return Self.identity
    case 0x04: return status
    case 0x0c: return length
    case 0x100...:
      let at = Int(offset - 0x100)
      return word(in: buffer, at: at)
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

private func diceMeasurement256(_ seed: UInt64) -> Measurement256 {
  Measurement256(w0: seed, w1: seed &+ 1, w2: seed &+ 2, w3: seed &+ 3)
}

private func diceBootMeasurements() -> BootMeasurements {
  BootMeasurements(
    bootSet: diceMeasurement256(10), bootConfiguration: diceMeasurement256(20),
    earlyProcesses: diceMeasurement256(30), systemSnapshot: diceMeasurement256(40),
    softRebootBootSet: diceMeasurement256(50))
}

private func diceSecurity() -> BootSecurityState {
  BootSecurityState(
    secureBoot: true, debugImage: false, developerMode: false,
    installationKind: .certified, softReboot: false)
}

private func diceState(earlyProcessCount: Int = 1) -> TarwinAttestationState? {
  let handoff = TarbootMeasurementHandoff(
    pcrs: AttestationPCRState(), bootSetDigest: diceInline32(1),
    bootConfigurationDigest: diceInline32(2), developerModeMeasured: false)
  return TarwinAttestationState(
    handoff: handoff, bootSecurity: diceSecurity(), earlyProcessCount: earlyProcessCount)
}

private func diceMailbox(
  _ registers: DiceModelRegisters, scratch: UnsafeMutableRawBufferPointer
) -> SecureElementMailbox<DiceModelRegisters>? {
  SecureElementMailbox(registers: registers, scratch: scratch, pollLimit: 8)
}

final class DiceMeasurementBackendTests: XCTestCase {
  private func scratch(_ body: (UnsafeMutableRawBufferPointer) throws -> Void) rethrows {
    let bytes = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 8)
    defer { bytes.deallocate() }
    try body(bytes)
  }

  func testKernelMeasurementInputIsDomainSeparatedAndExactlyEncoded() throws {
    let digest = diceInline32(0x42)
    var output = [UInt8](repeating: 0, count: diceKernelMeasurementInputBytes)
    let written = output.withUnsafeMutableBytes {
      diceKernelMeasurementInput(pcr: .systemSnapshot, eventDigest: digest, into: $0)
    }
    XCTAssertTrue(written)
    XCTAssertEqual(Array(output[..<32]), Array("Tarwin DICE kernel measurement 1".utf8))
    XCTAssertEqual(output[32], 11)
    XCTAssertEqual(Array(output[33...]), diceBytes(digest))

    var wrongSize = [UInt8](repeating: 0xee, count: diceKernelMeasurementInputBytes - 1)
    XCTAssertFalse(
      wrongSize.withUnsafeMutableBytes {
        diceKernelMeasurementInput(pcr: .systemSnapshot, eventDigest: digest, into: $0)
      })
    XCTAssertEqual(wrongSize, [UInt8](repeating: 0xee, count: wrongSize.count))
    var bootRegisterInput = [UInt8](repeating: 0xee, count: diceKernelMeasurementInputBytes)
    XCTAssertFalse(
      bootRegisterInput.withUnsafeMutableBytes {
        diceKernelMeasurementInput(pcr: .bootSet, eventDigest: digest, into: $0)
      })
    XCTAssertEqual(bootRegisterInput, [UInt8](repeating: 0xee, count: bootRegisterInput.count))
  }

  func testMeasurementChainExtensionIsThePublicSecureElementRule() throws {
    let before = diceInline32(3)
    let input = [UInt8](1...64)
    let expected = diceModelChainExtended(Array(repeating: 3, count: 32), by: input)
    let extended = input.withUnsafeBytes {
      diceExtendedMeasurementChain(before: before, input: $0)
    }
    XCTAssertEqual(diceBytes(try XCTUnwrap(extended)), expected)

    let tooLong = [UInt8](repeating: 1, count: 129)
    XCTAssertNil(
      tooLong.withUnsafeBytes { diceExtendedMeasurementChain(before: before, input: $0) })
    let empty = [UInt8]()
    XCTAssertNil(
      empty.withUnsafeBytes { diceExtendedMeasurementChain(before: before, input: $0) })
  }

  func testBackendCommitsEarlyProcessThroughRealMailboxAndRecordsSameEvent() throws {
    try scratch { scratch in
      let registers = DiceModelRegisters(chainByte: 0xa5)
      var element = try XCTUnwrap(diceMailbox(registers, scratch: scratch))
      var state = try XCTUnwrap(diceState())
      var eventLog = DiceHostBytes(count: 128)
      var measurementLog = MeasurementLog(used: 0, stopped: false)
      let image = diceInline32(5)

      XCTAssertTrue(
        state.measureEarlyProcess(imageDigest: image) { transition in
          commitEarlyProcessTransitionToSecureElement(
            transition, processEvent: "tessera.init", secureElement: &element,
            measurementLog: &measurementLog, eventLog: &eventLog)
        })
      XCTAssertEqual(state.earlyProcessesMeasured, 1)
      XCTAssertEqual(registers.derivations, 1)
      XCTAssertEqual(registers.commands, [4, 2, 4])

      let input = try XCTUnwrap(registers.derivationInputs.first)
      XCTAssertEqual(input.count, diceKernelMeasurementInputBytes)
      XCTAssertEqual(Array(input[..<32]), Array("Tarwin DICE kernel measurement 1".utf8))
      XCTAssertEqual(input[32], 10)
      XCTAssertEqual(Array(input[33...]), diceBytes(image))
      XCTAssertEqual(
        registers.chain, diceModelChainExtended([UInt8](repeating: 0xa5, count: 32), by: input))

      let used = Int(measurementLog.used)
      let record = Array(eventLog.bytes[..<used])
      XCTAssertEqual(Array(record[0..<4]), [10, 0, 0, 0])
      XCTAssertEqual(Array(record[4..<8]), [13, 0, 0, 0])
      XCTAssertEqual(Array(record[14..<46]), diceBytes(image))
      XCTAssertEqual(Array(record[50..<used]), Array("tessera.init".utf8))
    }
  }

  func testDerivationFailureIsUncertainAndStopsTheLogWithoutAnEvent() throws {
    try scratch { scratch in
      let registers = DiceModelRegisters()
      registers.refuseDerive = true
      var element = try XCTUnwrap(diceMailbox(registers, scratch: scratch))
      var state = try XCTUnwrap(diceState())
      var eventLog = DiceHostBytes(count: 128)
      var measurementLog = MeasurementLog(used: 0, stopped: false)

      XCTAssertFalse(
        state.measureEarlyProcess(imageDigest: diceInline32(5)) { transition in
          commitEarlyProcessTransitionToSecureElement(
            transition, processEvent: "tessera.init", secureElement: &element,
            measurementLog: &measurementLog, eventLog: &eventLog)
        })
      XCTAssertEqual(registers.derivations, 0)
      XCTAssertTrue(measurementLog.stopped)
      XCTAssertEqual(measurementLog.used, 0)
      XCTAssertEqual(state.readiness, .measurementFailed)
    }
  }

  func testLockedDerivationIsRefusedBeforeAnyMeasurementOrLogStop() throws {
    try scratch { scratch in
      let registers = DiceModelRegisters()
      registers.locked = true
      var element = try XCTUnwrap(diceMailbox(registers, scratch: scratch))
      var eventLog = DiceHostBytes(count: 128)
      var measurementLog = MeasurementLog(used: 0, stopped: false)
      let transition = PCRTransition(
        pcr: .earlyProcesses, eventDigest: diceInline32(5),
        before: diceInline32(0), after: diceInline32(1))

      XCTAssertFalse(
        commitEarlyProcessTransitionToSecureElement(
          transition, processEvent: "tessera.init", secureElement: &element,
          measurementLog: &measurementLog, eventLog: &eventLog))
      XCTAssertEqual(registers.commands, [4])
      XCTAssertEqual(registers.derivations, 0)
      XCTAssertFalse(measurementLog.stopped)
      XCTAssertEqual(measurementLog.used, 0)
    }
  }

  func testLogFailureAfterDerivationLeavesNoSafeContinuation() throws {
    try scratch { scratch in
      let registers = DiceModelRegisters()
      var element = try XCTUnwrap(diceMailbox(registers, scratch: scratch))
      var state = try XCTUnwrap(diceState())
      var eventLog = DiceHostBytes(count: 8)
      var measurementLog = MeasurementLog(used: 0, stopped: false)

      XCTAssertFalse(
        state.measureEarlyProcess(imageDigest: diceInline32(5)) { transition in
          commitEarlyProcessTransitionToSecureElement(
            transition, processEvent: "tessera.init", secureElement: &element,
            measurementLog: &measurementLog, eventLog: &eventLog)
        })
      XCTAssertEqual(registers.derivations, 1)
      XCTAssertTrue(measurementLog.stopped)
      XCTAssertEqual(state.readiness, .measurementFailed)
      XCTAssertNil(state.attestationMeasurements)
    }
  }

  func testStateReadbackMismatchIsTerminalAfterTheMeasurementIsVisibleInTheLog() throws {
    try scratch { scratch in
      let registers = DiceModelRegisters()
      registers.corruptStateAnswer = true
      var element = try XCTUnwrap(diceMailbox(registers, scratch: scratch))
      var state = try XCTUnwrap(diceState())
      var eventLog = DiceHostBytes(count: 128)
      var measurementLog = MeasurementLog(used: 0, stopped: false)

      XCTAssertFalse(
        state.measureEarlyProcess(imageDigest: diceInline32(5)) { transition in
          commitEarlyProcessTransitionToSecureElement(
            transition, processEvent: "tessera.init", secureElement: &element,
            measurementLog: &measurementLog, eventLog: &eventLog)
        })
      XCTAssertEqual(registers.derivations, 1)
      XCTAssertGreaterThan(measurementLog.used, 0)
      XCTAssertEqual(state.readiness, .measurementFailed)
    }
  }

  func testSnapshotAndSoftRebootAdaptersUseFixedEventsAndRejectWrongPCR() throws {
    try scratch { scratch in
      let registers = DiceModelRegisters()
      var element = try XCTUnwrap(diceMailbox(registers, scratch: scratch))
      let state = try XCTUnwrap(diceState())
      var eventLog = DiceHostBytes(count: 256)
      var measurementLog = MeasurementLog(used: 0, stopped: false)
      let early = try XCTUnwrap(state.earlyProcessTransition(imageDigest: diceInline32(5)))

      XCTAssertFalse(
        commitSystemSnapshotTransitionToSecureElement(
          early, secureElement: &element, measurementLog: &measurementLog, eventLog: &eventLog))
      let bootSet = PCRTransition(
        pcr: .bootSet, eventDigest: diceInline32(4),
        before: diceInline32(0), after: diceInline32(1))
      XCTAssertFalse(
        commitPCRTransitionToSecureElement(
          bootSet, event: "Tarwin boot set", secureElement: &element,
          measurementLog: &measurementLog, eventLog: &eventLog))
      XCTAssertEqual(registers.commands, [])

      let snapshot = PCRTransition(
        pcr: .systemSnapshot, eventDigest: diceInline32(6),
        before: diceInline32(0), after: diceInline32(1))
      XCTAssertTrue(
        commitSystemSnapshotTransitionToSecureElement(
          snapshot, secureElement: &element, measurementLog: &measurementLog, eventLog: &eventLog))
      let reboot = PCRTransition(
        pcr: .softRebootBootSet, eventDigest: diceInline32(7),
        before: diceInline32(0), after: diceInline32(1))
      XCTAssertTrue(
        commitSoftRebootTransitionToSecureElement(
          reboot, secureElement: &element, measurementLog: &measurementLog, eventLog: &eventLog))
      XCTAssertEqual(registers.derivations, 2)

      let firstEnd = 50 + "Tarwin system snapshot".utf8.count
      let secondEnd = firstEnd + 50 + "Tarwin soft reboot boot set".utf8.count
      XCTAssertEqual(Int(measurementLog.used), secondEnd)
      XCTAssertEqual(Array(eventLog.bytes[0..<4]), [11, 0, 0, 0])
      XCTAssertEqual(
        Array(eventLog.bytes[50..<firstEnd]), Array("Tarwin system snapshot".utf8))
      XCTAssertEqual(Array(eventLog.bytes[firstEnd..<(firstEnd + 4)]), [12, 0, 0, 0])
      XCTAssertEqual(
        Array(eventLog.bytes[(firstEnd + 50)..<secondEnd]),
        Array("Tarwin soft reboot boot set".utf8))
    }
  }

  func testSecureElementDiceKeyInstallsCanonicalLayerSeedThroughRealMailbox() throws {
    try scratch { scratch in
      let registers = DiceModelRegisters(identifierByte: 0x60)
      var element = try XCTUnwrap(diceMailbox(registers, scratch: scratch))
      let backing = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: 3)
      defer { backing.deallocate() }
      var keyring = KernelKeyring(storage: backing)!

      let key = try XCTUnwrap(
        installSecureElementDiceLayerKey(secureElement: &element, keyring: &keyring))
      XCTAssertEqual(registers.commands, [6])
      XCTAssertEqual(keyring.keyClass(of: key), .signing)

      var produced = [UInt8](repeating: 0, count: 32)
      XCTAssertTrue(
        produced.withUnsafeMutableBytes { keyring.copyPublicKey(of: key, into: $0) })
      var expected = [UInt8](repeating: 0, count: 32)
      XCTAssertTrue(
        registers.identifier.withUnsafeBytes { cdi in
          expected.withUnsafeMutableBytes { diceLayerPublicKey(cdi: cdi, into: $0) }
        })
      XCTAssertEqual(produced, expected)
      XCTAssertTrue(keyring.destroy(key))
    }
  }

  func testSecureElementQuoteCompositionProducesVerifiableEvidenceAndDestroysKey() throws {
    try scratch { scratch in
      let registers = DiceModelRegisters(identifierByte: 0x70)
      var element = try XCTUnwrap(diceMailbox(registers, scratch: scratch))
      let backing = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: 4)
      defer { backing.deallocate() }
      var keyring = KernelKeyring(storage: backing)!
      let measurements = diceBootMeasurements()

      // A device identity layer certifies the secure element's leaf key for
      // all five measurements. The leaf seed itself is obtained only through
      // the mailbox bridge.
      let leafKey = try XCTUnwrap(
        installSecureElementDiceLayerKey(secureElement: &element, keyring: &keyring))
      var leafPublic = [UInt8](repeating: 0, count: 32)
      XCTAssertTrue(
        leafPublic.withUnsafeMutableBytes { keyring.copyPublicKey(of: leafKey, into: $0) })
      XCTAssertTrue(keyring.destroy(leafKey))

      let rootCDI = [UInt8](repeating: 9, count: 32)
      var rootPublic = [UInt8](repeating: 0, count: 32)
      XCTAssertTrue(
        rootCDI.withUnsafeBytes { cdi in
          rootPublic.withUnsafeMutableBytes { diceLayerPublicKey(cdi: cdi, into: $0) }
        })
      var certificate = [UInt8](repeating: 0, count: diceLayerCertificateBytes)
      XCTAssertTrue(
        rootCDI.withUnsafeBytes { issuer in
          leafPublic.withUnsafeBytes { subject in
            certificate.withUnsafeMutableBytes {
              issueDiceLayerCertificate(
                issuerCDI: issuer, layer: 0, first: 0, count: 5,
                measurements: measurements, subjectPublicKey: subject, into: $0)
            }
          }
        })

      let transcript = Array("canonical transcript bytes".utf8)
      let evidenceBytes = try XCTUnwrap(diceEvidenceByteCount(layers: 1))
      var evidence = [UInt8](repeating: 0, count: evidenceBytes)
      let liveBefore = keyring.liveCount
      let written = certificate.withUnsafeBytes { certificates in
        transcript.withUnsafeBytes { transcript in
          evidence.withUnsafeMutableBytes {
            writeSecureElementDiceEvidence(
              secureElement: &element, keyring: &keyring,
              certificates: certificates, transcript: transcript, into: $0)
          }
        }
      }
      XCTAssertEqual(written, evidenceBytes)
      XCTAssertEqual(keyring.liveCount, liveBefore)
      XCTAssertEqual(registers.commands, [6, 6])
      XCTAssertTrue(
        evidence.withUnsafeBytes { evidenceBytes in
          transcript.withUnsafeBytes { transcript in
            rootPublic.withUnsafeBytes { root in
              validDiceEvidence(
                evidenceBytes, transcript: transcript, measurements: measurements,
                rootPublicKey: root)
            }
          }
        })
    }
  }

  func testSecureElementBridgeFailuresInstallNoLastingKeyAndWriteNothing() throws {
    try scratch { scratch in
      let registers = DiceModelRegisters(identifierByte: 0x71)
      var element = try XCTUnwrap(diceMailbox(registers, scratch: scratch))
      let backing = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: 3)
      defer { backing.deallocate() }
      var keyring = KernelKeyring(storage: backing)!
      let transcript = Array("malformed evidence transcript".utf8)
      var evidence = [UInt8](repeating: 0xA5, count: 128)
      let before = evidence
      let liveBefore = keyring.liveCount

      let malformedWrite = [UInt8]().withUnsafeBytes { certificates in
        transcript.withUnsafeBytes { transcript in
          evidence.withUnsafeMutableBytes {
            writeSecureElementDiceEvidence(
              secureElement: &element, keyring: &keyring,
              certificates: certificates, transcript: transcript, into: $0)
          }
        }
      }
      XCTAssertNil(malformedWrite)
      XCTAssertEqual(evidence, before)
      XCTAssertEqual(keyring.liveCount, liveBefore)
      XCTAssertEqual(registers.commands, [6])

      registers.refuseDeriveKey = true
      let refusedWrite = [UInt8](repeating: 0, count: diceLayerCertificateBytes).withUnsafeBytes {
        certificates in
        transcript.withUnsafeBytes { transcript in
          evidence.withUnsafeMutableBytes {
            writeSecureElementDiceEvidence(
              secureElement: &element, keyring: &keyring,
              certificates: certificates, transcript: transcript, into: $0)
          }
        }
      }
      XCTAssertNil(refusedWrite)
      XCTAssertEqual(evidence, before)
      XCTAssertEqual(keyring.liveCount, liveBefore)
      XCTAssertEqual(registers.commands, [6, 6])
    }
  }
}
