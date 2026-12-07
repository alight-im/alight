@testable import TarwinBoot
import Testing

private func diceTestBytes(_ value: InlineArray<32, UInt8>) -> [UInt8] {
  (0..<32).map { value[$0] }
}

private func diceTestHash(_ input: [UInt8]) -> [UInt8] {
  input.withUnsafeBytes { bytes in
    guard let digest = bootMeasurementSHA256(bytes) else { return [] }
    return (0..<32).map { digest[$0] }
  }
}

private func diceTestChain(_ chain: [UInt8], extendedBy input: [UInt8]) -> [UInt8] {
  diceTestHash(chain + diceTestHash(input))
}

final class DiceRuntimeRegisters: SecureElementRegisters {
  private var status: UInt32 = 0
  private var length: UInt32 = 0
  private var buffer = [UInt8](repeating: 0, count: 256)
  private(set) var chain = [UInt8](repeating: 0, count: 32)
  private(set) var derivations: UInt32 = 0
  private(set) var commands: [UInt32] = []
  private(set) var inputs: [[UInt8]] = []
  private(set) var counters = [UInt64](repeating: 0, count: 4)
  var reportedCounters: UInt32 = 4
  var refuseDerive = false
  var corruptState = false
  var locked = false

  private func word(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    UInt32(bytes[at]) | UInt32(bytes[at + 1]) << 8 | UInt32(bytes[at + 2]) << 16
      | UInt32(bytes[at + 3]) << 24
  }

  private func put(_ value: UInt32, _ at: Int) {
    for byte in 0..<4 {
      buffer[at + byte] = UInt8(truncatingIfNeeded: value >> UInt32(byte * 8))
    }
  }

  private func answer(_ answerStatus: UInt32, body: [UInt8]) {
    buffer = [UInt8](repeating: 0, count: buffer.count)
    put(answerStatus, 0)
    for index in 0..<body.count { buffer[4 + index] = body[index] }
    length = UInt32(4 + body.count)
    status = 2
  }

  private func submit() {
    let message = Array(buffer[..<Int(length)])
    let command = word(message, 0)
    commands.append(command)
    let operands = Array(message.dropFirst(4))
    func littleEndian32(_ value: UInt32) -> [UInt8] {
      (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32(8 * $0)) }
    }
    func counterAnswer(_ value: UInt64) -> [UInt8] {
      (0..<8).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) }
    }
    switch command {
    case 1:
      answer(
        0,
        body: littleEndian32(1) + littleEndian32(reportedCounters)
          + littleEndian32(2) + littleEndian32(64) + littleEndian32(UInt32(buffer.count)))
    case 2:
      guard !refuseDerive else { answer(11, body: []); return }
      guard operands.count >= 1, operands.count <= 128, !locked else { answer(4, body: []); return }
      inputs.append(operands)
      chain = diceTestChain(chain, extendedBy: operands)
      derivations += 1
      answer(0, body: [])
    case 4:
      var stateChain = chain
      if corruptState { stateChain[0] ^= 1 }
      var count = [UInt8](repeating: 0, count: 4)
      for byte in 0..<4 {
        count[byte] = UInt8(truncatingIfNeeded: derivations >> UInt32(byte * 8))
      }
      answer(0, body: stateChain + count + [locked ? 1 : 0, 0, 0, 0])
    case 7:
      let index = Int(word(message, 4))
      guard index >= 0, index < counters.count else { answer(3, body: []); return }
      answer(0, body: counterAnswer(counters[index]))
    case 8:
      let index = Int(word(message, 4))
      let value = UInt64(word(message, 8)) | UInt64(word(message, 12)) << 32
      guard index >= 0, index < counters.count else { answer(3, body: []); return }
      guard value >= counters[index] else { answer(5, body: []); return }
      counters[index] = value
      answer(0, body: counterAnswer(value))
    case 9:
      let index = Int(word(message, 4))
      guard index >= 0, index < counters.count, counters[index] < UInt64.max else {
        answer(3, body: []); return
      }
      counters[index] += 1
      answer(0, body: counterAnswer(counters[index]))
    default:
      answer(1, body: [])
    }
  }

  func load(_ offset: UInt32) -> UInt32 {
    switch offset {
    case 0: return 0x4543_4944
    case 4: return status
    case 0x0c: return length
    case 0x100...: return word(buffer, Int(offset - 0x100))
    default: return 0
    }
  }

  func store(_ offset: UInt32, _ value: UInt32) {
    switch offset {
    case 8:
      if value == 1 { submit() }
      if value == 2 { status = 0; length = 0 }
    case 0x0c: length = value
    case 0x100...: put(value, Int(offset - 0x100))
    default: break
    }
  }

  func pause() {}
}

private func diceLogPrefix() -> [UInt8] {
  let spec = Array("Spec ID Event03".utf8) + [0] + [0, 0, 0, 0, 0, 2, 0, 2, 1, 0, 0, 0, 11, 0, 32, 0, 0]
  var prefix = [UInt8](repeating: 0, count: 32)
  prefix[4] = 3
  prefix[28] = UInt8(spec.count)
  return prefix + spec
}

@available(macOS 26, *)
private func withDiceContinuation<Result>(
  capacity: Int = 512,
  _ body: (inout BootMeasurementLog) -> Result
) -> Result {
  let prefix = diceLogPrefix()
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: capacity, alignment: 8)
  prefix.withUnsafeBytes { source in memory.copyMemory(from: source) }
  func run() -> Result {
    var continuation = BootMeasurementLog(
      base: memory.baseAddress!, capacityBytes: capacity, usedBytes: prefix.count,
      banks: 2, digestListBytes: 38,
      pcr10: InlineArray(repeating: 0), pcr11: InlineArray(repeating: 0),
      pcr12: InlineArray(repeating: 0))
    return body(&continuation)
  }
  let result = run()
  memory.deallocate()
  return result
}

@available(macOS 26, *)
@Test func diceRuntimeMeasurementInputAndPublicChainAreCanonical() {
  let digest = InlineArray<32, UInt8>(repeating: 0x5a)
  var input = InlineArray<65, UInt8>(repeating: 0)
  let written = withUnsafeMutableBytes(of: &input) {
    tarwinDiceKernelMeasurementInput(pcr: 11, eventDigest: digest, into: $0)
  }
  #expect(written)
  let bytes = (0..<65).map { input[$0] }
  #expect(Array(bytes[0..<32]) == Array("Tarwin DICE kernel measurement 1".utf8))
  #expect(bytes[32] == 11)
  #expect(Array(bytes[33...]) == diceTestBytes(digest))

  let before = InlineArray<32, UInt8>(repeating: 0x21)
  let extended = withUnsafeBytes(of: &input) {
    tarwinDiceExtendedMeasurementChain(before: before, input: $0)
  }
  #expect(extended != nil)
  if let extended {
    #expect(diceTestBytes(extended) == diceTestChain(Array(repeating: 0x21, count: 32), extendedBy: bytes))
  }
}

@available(macOS 26, *)
@Test func diceRuntimeMeasurementDerivesBeforeAppendingAndTracksRuntimeChain() {
  withDiceContinuation(capacity: 2048) { continuation in
    let registers = DiceRuntimeRegisters()
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 4)
    defer { scratch.deallocate() }
    guard var mailbox = SecureElementMailbox(
      registers: registers, scratch: scratch, pollLimit: 8)
    else { Issue.record("secure-element model absent"); return }
    var image = [UInt8](repeating: 0x37, count: 173)
    let succeeded = image.withUnsafeMutableBytes {
      continuation.measureEarlyProcess(
        UnsafeRawBufferPointer($0), secureElement: &mailbox,
        label: "boot/test-process")
    }
    #expect(succeeded)
    #expect(registers.commands == [4, 2, 4])
    #expect(registers.inputs.count == 1)
    if let input = registers.inputs.first {
      #expect(input.count == 65)
      #expect(Array(input[0..<32]) == Array("Tarwin DICE kernel measurement 1".utf8))
      #expect(input[32] == 10)
    }
    #expect(registers.derivations == 1)
    let prefixCount = diceLogPrefix().count
    let firstUsed = continuation.usedBytes
    #expect(firstUsed > UInt64(prefixCount))

    for round in 0..<15 {
      image[0] = UInt8(round)
      let repeated = image.withUnsafeMutableBytes {
        continuation.measureEarlyProcess(
          UnsafeRawBufferPointer($0), secureElement: &mailbox,
          label: "boot/test-process")
      }
      #expect(repeated)
    }
    #expect(registers.derivations == 16)
    #expect(continuation.usedBytes > firstUsed)
    let runtimeMeasurementStopped = continuation.stopped
    #expect(!runtimeMeasurementStopped)
  }
}

@available(macOS 26, *)
@Test func diceRuntimeMeasurementFailureOrderingPreservesEvidenceContract() {
  for fault in 0...2 {
    withDiceContinuation { continuation in
      let registers = DiceRuntimeRegisters()
      if fault == 0 { registers.refuseDerive = true }
      if fault == 1 { registers.locked = true }
      if fault == 2 { registers.corruptState = true }
      let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 4)
      defer { scratch.deallocate() }
      guard var mailbox = SecureElementMailbox(
        registers: registers, scratch: scratch, pollLimit: 8)
      else { Issue.record("secure-element model absent"); return }
      let root = InlineArray<32, UInt8>(repeating: 0x44)
      let succeeded = continuation.measureSystemSnapshotRoot(
        expected: root, observed: root, secureElement: &mailbox,
        label: "Tarwin system root 1")
      #expect(!succeeded)
      if fault == 1 {
        #expect(registers.inputs.isEmpty)
        #expect(registers.commands == [4])
        let lockedMeasurementStopped = continuation.stopped
        #expect(!lockedMeasurementStopped)
        #expect(continuation.usedBytes == UInt64(diceLogPrefix().count))
      } else {
        let failedMeasurementStopped = continuation.stopped
        #expect(failedMeasurementStopped)
        if fault == 0 {
          #expect(registers.inputs.isEmpty)
          #expect(registers.commands == [4, 2])
          #expect(continuation.usedBytes == UInt64(diceLogPrefix().count))
        } else {
          #expect(registers.inputs.count == 1)
          #expect(registers.commands == [4, 2, 4])
          #expect(continuation.usedBytes > UInt64(diceLogPrefix().count))
        }
      }
    }
  }
}
