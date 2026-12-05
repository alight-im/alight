import TarwinBoot
import TarwinKernelRandom
import XCTest

@testable import TarwinRandomCore

private struct ScriptedHardwareEntropy: HardwareEntropyWords {
  var script: [HardwareEntropyWord]
  var index = 0

  mutating func draw() -> HardwareEntropyWord {
    guard index < script.count else { return .failed }
    defer { index += 1 }
    return script[index]
  }
}

private func entropyBytes(_ words: [UInt64]) -> [UInt8] {
  words.flatMap { word in
    (0..<8).map { UInt8(truncatingIfNeeded: word >> UInt64($0 * 8)) }
  }
}

private final class EntropyPart {
  var samples: [[UInt8]]
  var entropyFails = false
  var commands = 0

  init(samples: [[UInt8]]) { self.samples = samples }

  func answer(to message: [UInt8]) -> [UInt8] {
    commands += 1
    func word(_ value: UInt32) -> [UInt8] {
      (0..<4).map { UInt8(truncatingIfNeeded: value >> UInt32(8 * $0)) }
    }
    guard message.count == 8,
      message[0] == UInt8(truncatingIfNeeded: SecureElementCommand.random.rawValue),
      message[1] == 0, message[2] == 0, message[3] == 0,
      message[4] == 32, message[5] == 0, message[6] == 0, message[7] == 0,
      !entropyFails, !samples.isEmpty
    else { return word(SecureElementStatus.noEntropy.rawValue) }
    return word(SecureElementStatus.done.rawValue) + samples.removeFirst()
  }
}

private struct EntropyRegisters: SecureElementRegisters {
  let part: EntropyPart
  var buffer = [UInt8](repeating: 0, count: 256)
  var length = 0
  var answerReady = false

  private static func assemble(_ bytes: [UInt8], at offset: Int) -> UInt32 {
    guard offset + 4 <= bytes.count else { return .max }
    return UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
      | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
  }

  mutating func load(_ offset: UInt32) -> UInt32 {
    switch offset {
    case SecureElementRegister.identity: return SecureElementRegister.identityValue
    case SecureElementRegister.status: return answerReady ? 2 : 0
    case SecureElementRegister.length: return UInt32(length)
    default:
      let at = Int(offset) - Int(SecureElementRegister.buffer)
      guard at >= 0 else { return .max }
      return Self.assemble(buffer, at: at)
    }
  }

  mutating func store(_ offset: UInt32, _ value: UInt32) {
    switch offset {
    case SecureElementRegister.control:
      if value & 2 != 0 {
        buffer = [UInt8](repeating: 0, count: buffer.count)
        length = 0
        answerReady = false
      }
      if value & 1 != 0 {
        let response = part.answer(to: Array(buffer[0..<min(length, buffer.count)]))
        buffer = [UInt8](repeating: 0, count: buffer.count)
        buffer.replaceSubrange(0..<response.count, with: response)
        length = response.count
        answerReady = true
      }
    case SecureElementRegister.length:
      length = Int(value)
    default:
      let at = Int(offset) - Int(SecureElementRegister.buffer)
      guard at >= 0, at + 4 <= buffer.count else { return }
      for byte in 0..<4 {
        buffer[at + byte] = UInt8(truncatingIfNeeded: value >> UInt32(8 * byte))
      }
    }
  }

  mutating func pause() {}
}

final class HardwareEntropyTests: XCTestCase {
  func testSample32IsFourCheckedWordsInLittleEndianOrder() {
    var source = ScriptedHardwareEntropy(script: [
      .word(0x0706_0504_0302_0100), .word(0x0f0e_0d0c_0b0a_0908),
      .word(0x1716_1514_1312_1110), .word(0x1f1e_1d1c_1b1a_1918),
    ])
    var health = HardwareEntropyHealth()
    var output = [UInt8](repeating: 0xa5, count: 32)
    let outcome = output.withUnsafeMutableBytes {
      fillHardwareEntropySample32(into: $0, from: &source, health: &health, draws: 4)
    }
    XCTAssertEqual(outcome, .filled)
    XCTAssertEqual(output, [UInt8](0..<32))
    XCTAssertEqual(source.index, 4)
    XCTAssertFalse(health.failed)
  }

  func testStarvationIsBoundedAndZeroesTheWholeSample() {
    var source = ScriptedHardwareEntropy(script: [.busy, .busy, .word(1), .word(2), .word(3), .word(4)])
    var health = HardwareEntropyHealth()
    var output = [UInt8](repeating: 0xa5, count: 32)
    let starved = output.withUnsafeMutableBytes {
      fillHardwareEntropySample32(into: $0, from: &source, health: &health, draws: 2)
    }
    XCTAssertEqual(starved, .starved)
    XCTAssertEqual(output, [UInt8](repeating: 0, count: 32))
    XCTAssertEqual(source.index, 2)

    let filled = output.withUnsafeMutableBytes {
      fillHardwareEntropySample32(into: $0, from: &source, health: &health, draws: 4)
    }
    XCTAssertEqual(filled, .filled)
    XCTAssertEqual(output, entropyBytes([1, 2, 3, 4]))
  }

  func testRepeatedWordAcrossSamplesFailsClosedAndStopsDrawing() {
    var source = ScriptedHardwareEntropy(script: [
      .word(11), .word(22), .word(33), .word(44),
      .word(44), .word(55), .word(66), .word(77),
      .word(88), .word(99), .word(111), .word(222),
    ])
    var health = HardwareEntropyHealth()
    var output = [UInt8](repeating: 0, count: 32)
    XCTAssertEqual(
      output.withUnsafeMutableBytes {
        fillHardwareEntropySample32(into: $0, from: &source, health: &health, draws: 4)
      }, .filled)

    output = [UInt8](repeating: 0xa5, count: 32)
    XCTAssertEqual(
      output.withUnsafeMutableBytes {
        fillHardwareEntropySample32(into: $0, from: &source, health: &health, draws: 4)
      }, .failed)
    XCTAssertTrue(health.failed)
    XCTAssertEqual(output, [UInt8](repeating: 0, count: 32))
    XCTAssertEqual(source.index, 5)

    XCTAssertEqual(
      output.withUnsafeMutableBytes {
        fillHardwareEntropySample32(into: $0, from: &source, health: &health, draws: 4)
      }, .failed, "the latched health failure is terminal rather than a transient draw state")
    XCTAssertEqual(source.index, 5)
  }

  func testWrongSampleSizeDrawsNothing() {
    var source = ScriptedHardwareEntropy(script: [.word(1)])
    var health = HardwareEntropyHealth()
    var output = [UInt8](repeating: 0xa5, count: 31)
    XCTAssertNil(
      output.withUnsafeMutableBytes {
        fillHardwareEntropySample32(into: $0, from: &source, health: &health, draws: 4)
      })
    XCTAssertEqual(source.index, 0)
    XCTAssertEqual(output, [UInt8](repeating: 0xa5, count: 31))
  }

  private func withSecureElementEntropy(
    samples: [[UInt8]], entropyFails: Bool = false,
    _ body: (inout SecureElementHardwareEntropy<EntropyRegisters>, EntropyPart) -> Void
  ) {
    let part = EntropyPart(samples: samples)
    part.entropyFails = entropyFails
    let storage = UnsafeMutableRawBufferPointer.allocate(byteCount: 256, alignment: 4)
    storage.baseAddress?.initializeMemory(as: UInt8.self, repeating: 0, count: 256)
    defer { storage.deallocate() }
    guard var mailbox = SecureElementMailbox(
      registers: EntropyRegisters(part: part), scratch: storage, pollLimit: 2)
    else {
      XCTFail("model secure element refused its mailbox")
      return
    }
    withUnsafeMutablePointer(to: &mailbox) { pointer in
      var entropy = SecureElementHardwareEntropy(mailbox: pointer)
      body(&entropy, part)
    }
  }

  func testSecureElementSuppliesOneCompleteEntropySample() {
    let sample = entropyBytes([0x100, 0x200, 0x300, 0x400])
    withSecureElementEntropy(samples: [sample]) { entropy, part in
      var health = HardwareEntropyHealth()
      var output = [UInt8](repeating: 0, count: 32)
      XCTAssertEqual(
        output.withUnsafeMutableBytes { entropy.fillSample32(into: $0, health: &health) }, .filled)
      XCTAssertEqual(output, sample)
      XCTAssertEqual(part.commands, 1)
    }
  }

  func testSecureElementHealthIsContinuousAcrossSamples() {
    let first = entropyBytes([11, 22, 33, 44])
    let second = entropyBytes([44, 55, 66, 77])
    withSecureElementEntropy(samples: [first, second]) { entropy, part in
      var health = HardwareEntropyHealth()
      var output = [UInt8](repeating: 0, count: 32)
      XCTAssertEqual(
        output.withUnsafeMutableBytes { entropy.fillSample32(into: $0, health: &health) }, .filled)
      output = [UInt8](repeating: 0xa5, count: 32)
      XCTAssertEqual(
        output.withUnsafeMutableBytes { entropy.fillSample32(into: $0, health: &health) }, .failed)
      XCTAssertEqual(output, [UInt8](repeating: 0, count: 32))
      XCTAssertTrue(health.failed)
      XCTAssertEqual(part.commands, 2)
    }
  }

  func testSecureElementEntropyFailureIsLatched() {
    let sample = entropyBytes([1, 2, 3, 4])
    withSecureElementEntropy(samples: [sample], entropyFails: true) { entropy, part in
      var health = HardwareEntropyHealth()
      var output = [UInt8](repeating: 0xa5, count: 32)
      XCTAssertEqual(
        output.withUnsafeMutableBytes { entropy.fillSample32(into: $0, health: &health) }, .failed)
      XCTAssertEqual(output, [UInt8](repeating: 0, count: 32))
      XCTAssertEqual(part.commands, 1)

      part.entropyFails = false
      XCTAssertEqual(
        output.withUnsafeMutableBytes { entropy.fillSample32(into: $0, health: &health) }, .failed)
      XCTAssertEqual(part.commands, 1, "a failed entropy source is not retried as if transient")
    }
  }
}
