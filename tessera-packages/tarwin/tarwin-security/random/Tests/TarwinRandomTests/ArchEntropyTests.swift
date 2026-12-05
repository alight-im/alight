import TarwinArchAarch64
import TarwinArchEntropy
import TarwinArchRv64
import TarwinArchX64
import TarwinRandomCore
import XCTest

private final class EntropyScriptState<Element> {
  var elements: [Element]
  var draws = 0

  init(_ elements: [Element]) { self.elements = elements }

  func next(or fallback: Element) -> Element {
    draws += 1
    guard !elements.isEmpty else { return fallback }
    return elements.removeFirst()
  }
}

private struct ScriptedArmEntropy: ArmEntropyWords {
  let state: EntropyScriptState<ArmEntropyWord>

  mutating func draw() -> ArmEntropyWord {
    state.next(or: .failed)
  }
}

private struct ScriptedRvEntropy: RvEntropySamples {
  let state: EntropyScriptState<RvHardwareEntropyRead>

  mutating func draw() -> RvHardwareEntropyRead {
    state.next(or: .dead)
  }
}

private struct ScriptedX64Entropy: X64EntropyWords {
  let state: EntropyScriptState<X64EntropyWord>

  mutating func draw() -> X64EntropyWord {
    state.next(or: .failed)
  }
}

private final class TRNGFirmwareState {
  var random64Calls = 0
}

private struct AcceptedTRNGFirmware: ArmEntropyFirmware {
  let state = TRNGFirmwareState()

  mutating func call(_ function: ArmTRNGFunctionID, _ argument: UInt64) -> ArmSMCCCResults {
    switch function {
    case .version:
      return ArmSMCCCResults(x0: 1 << 16, x1: 0, x2: 0, x3: 0)
    case .features:
      return ArmSMCCCResults(x0: 0, x1: 0, x2: 0, x3: 0)
    case .random64:
      guard argument == armTRNGMaximumBits else {
        return ArmSMCCCResults(x0: UInt64(bitPattern: -2), x1: 0, x2: 0, x3: 0)
      }
      state.random64Calls += 1
      return ArmSMCCCResults(
        x0: 0,
        x1: 0x3333_3333_3333_3333,
        x2: 0x2222_2222_2222_2222,
        x3: 0x1111_1111_1111_1111)
    case .uuid:
      return ArmSMCCCResults(x0: UInt64(bitPattern: -1), x1: 0, x2: 0, x3: 0)
    }
  }
}

final class ArchEntropyTests: XCTestCase {
  func testAarch64AdapterPreservesTheThreeAttemptOutcomes() {
    let state = EntropyScriptState<ArmEntropyWord>([.word(0x1234), .busy, .failed, .word(0xffff)])
    var adapter = Aarch64EntropyAdapter(source: ScriptedArmEntropy(state: state))

    XCTAssertEqual(adapter.draw(), .word(0x1234))
    XCTAssertEqual(adapter.draw(), .busy)
    XCTAssertEqual(adapter.draw(), .failed)
    XCTAssertEqual(state.draws, 3)
  }

  func testAarch64FirmwareSourceFeedsCanonicalCollectionWithoutDuplicatingPolicy() {
    let firmware = AcceptedTRNGFirmware()
    guard var adapter = Aarch64EntropyAdapter(firmware: firmware) else {
      return XCTFail("TRNG version 1 firmware with RND64 was refused")
    }
    var health = HardwareEntropyHealth()
    var output = [UInt8](repeating: 0, count: 32)

    XCTAssertEqual(
      output.withUnsafeMutableBytes {
        fillHardwareEntropySample32(into: $0, from: &adapter, health: &health, draws: 4)
      }, .filled)

    let expected = [
      UInt64(0x1111_1111_1111_1111), UInt64(0x2222_2222_2222_2222),
      UInt64(0x3333_3333_3333_3333), UInt64(0x1111_1111_1111_1111),
    ].flatMap { word in
      (0..<8).map { UInt8(truncatingIfNeeded: word >> UInt64($0 * 8)) }
    }
    XCTAssertEqual(output, expected)
    XCTAssertEqual(firmware.state.random64Calls, 2, "one firmware reply supplied three words and the fourth began the next reply")
  }

  func testX64AdapterPreservesTheThreeAttemptOutcomes() {
    let state = EntropyScriptState<X64EntropyWord>([.word(0x1234), .busy, .failed, .word(0xffff)])
    var adapter = X64EntropyAdapter(source: ScriptedX64Entropy(state: state))

    XCTAssertEqual(adapter.draw(), .word(0x1234))
    XCTAssertEqual(adapter.draw(), .busy)
    XCTAssertEqual(adapter.draw(), .failed)
    XCTAssertEqual(state.draws, 3)
  }

  func testX64RDSEEDMapsUnderflowToTransientBusy() {
    let state = EntropyScriptState<X64EntropyWord>([.busy, .word(0xfeed_face_cafe_beef)])
    var adapter = X64EntropyAdapter(source: ScriptedX64Entropy(state: state))

    XCTAssertEqual(adapter.draw(), .busy)
    XCTAssertEqual(adapter.draw(), .word(0xfeed_face_cafe_beef))
    XCTAssertEqual(state.draws, 2)
  }

  func testRv64AssemblesFourSamplesAcrossTransientBusyInLittleEndianOrder() {
    let state = EntropyScriptState<RvHardwareEntropyRead>([
      .entropy(0x3322), .waiting, .entropy(0x7766), .entropy(0xbbaa), .entropy(0xffee),
    ])
    var adapter = Rv64EntropyAdapter(source: ScriptedRvEntropy(state: state))

    XCTAssertEqual(adapter.draw(), .busy)
    XCTAssertEqual(adapter.draw(), .word(0xffee_bbaa_7766_3322))
    XCTAssertEqual(state.draws, 5, "one word draw is bounded at four seed-CSR polls")
  }

  func testRv64TerminalEvidenceLatchesFailureAndEmitsNoPartialWord() {
    let state = EntropyScriptState<RvHardwareEntropyRead>([
      .entropy(0x1111), .entropy(0x2222), .dead, .entropy(0x3333), .entropy(0x4444),
    ])
    var adapter = Rv64EntropyAdapter(source: ScriptedRvEntropy(state: state))

    XCTAssertEqual(adapter.draw(), .failed)
    XCTAssertEqual(adapter.draw(), .failed)
    XCTAssertEqual(state.draws, 3, "the terminal state is not retried as transient")
  }

  func testRv64MalformedEvidenceIsTerminalBeforeCollection() {
    let state = EntropyScriptState<RvHardwareEntropyRead>([.malformed(1 << 32)])
    var adapter = Rv64EntropyAdapter(source: ScriptedRvEntropy(state: state))
    var health = HardwareEntropyHealth()
    var output = [UInt8](repeating: 0xa5, count: 32)

    XCTAssertEqual(
      output.withUnsafeMutableBytes {
        fillHardwareEntropySample32(into: $0, from: &adapter, health: &health, draws: 4)
      }, .failed)
    XCTAssertEqual(output, [UInt8](repeating: 0, count: 32))
    XCTAssertEqual(state.draws, 1)
  }
}
