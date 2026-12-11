import PL022SPI
import PL022Simulation
import SPIBus
import TarwinDeviceKit
import XCTest

/// A deterministic generator local to these parity tests. The exact stream
/// matters only in that both register implementations are driven through it.
private struct PL022Random: RandomNumberGenerator {
  var state: UInt64

  mutating func next() -> UInt64 {
    state = state &* 6364136223846793005 &+ 1442695040888963407
    return state >> 11
  }
}

/// Test-only register adapter that selects the PrimeCell's loopback mode
/// when the production driver enables host operation. Applying the same
/// adapter to the emulator and to the independent model lets the production
/// transfer engine be compared with nonzero, order-significant input frames
/// even though QEMU's AN385 board wires no peripheral behind the controller.
private struct PL022LoopbackRegisters: MmioRegisterBackend {
  let base: any MmioRegisterBackend
  var byteCount: UInt64 { base.byteCount }

  func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    base.load(offset: offset, width: width, ordering: ordering)
  }

  func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    let forwarded = offset == 0x04 && width == .u32 && value == 2 ? value | 1 : value
    return base.store(offset: offset, width: width, value: forwarded, ordering: ordering)
  }
}

/// The production driver on QEMU's PL022, and the independent Swift model
/// held to the emulator's exact register behavior. QEMU's machine has no
/// peripheral behind the APB controller, so these tests use hardware
/// loopback for meaningful full-duplex data and validate the controller's
/// status and control words after every operation.
final class PL022QEMUTests: XCTestCase {
  private struct Board {
    let registers: any MmioRegisterBackend

    static func emulator() throws -> Board {
      Board(registers: PL022LoopbackRegisters(base: try PL022QEMUBoard()))
    }

    static func model() -> Board {
      Board(registers: PL022LoopbackRegisters(base: SimulatedPL022()))
    }
  }

  private struct Trace: Equatable {
    var steps: [String] = []
  }

  private func target(
    frameBits: UInt8, mode: SPIMode, hertz: UInt32,
    chipSelect: UInt16 = 0, polarity: SPIChipSelectPolarity = .activeLow
  ) -> SPITarget {
    SPITarget(
      chipSelect: chipSelect, frameBits: frameBits, mode: mode, hertz: hertz,
      chipSelectPolarity: polarity)!
  }

  private func register(_ backend: any MmioRegisterBackend, _ offset: UInt64) -> String {
    switch backend.load(offset: offset, width: .u32, ordering: .ordered) {
    case .success(let value): return String(value, radix: 16)
    case .failure(let error): return "error(\(error))"
    }
  }

  private func snapshot(_ backend: any MmioRegisterBackend) -> String {
    // CR0, CR1, SR, CPSR, RIS and MIS. None of these reads is destructive.
    [UInt64(0x00), 0x04, 0x0c, 0x10, 0x18, 0x1c].map { register(backend, $0) }
      .joined(separator: ",")
  }

  private func outcome(_ result: Result<[UInt16], DriverError>) -> String {
    switch result {
    case .success(let frames):
      return "ok[" + frames.map { String($0, radix: 16) }.joined(separator: ",") + "]"
    case .failure(let error):
      return "error(\(error))"
    }
  }

  private func run(_ board: Board, seed: UInt64, steps: Int) throws -> Trace {
    let bus = try XCTUnwrap(PL022Bus(registers: board.registers, inputHertz: 25_000_000))
    var random = PL022Random(state: seed)
    var trace = Trace()
    let widths: [UInt8] = [4, 5, 8, 9, 12, 16]
    let rates: [UInt32] = [100_000, 400_000, 1_000_000, 3_000_000, 6_000_000]

    for step in 0..<steps {
      let frameBits = widths[Int.random(in: 0..<widths.count, using: &random)]
      let mode = SPIMode.allCases.randomElement(using: &random)!
      let hertz = rates[Int.random(in: 0..<rates.count, using: &random)]
      var chipSelect: UInt16 = 0
      var polarity = SPIChipSelectPolarity.activeLow
      if step % 29 == 17 { chipSelect = 1 }
      if step % 31 == 19 { polarity = .activeHigh }
      let target = target(
        frameBits: frameBits, mode: mode, hertz: hertz,
        chipSelect: chipSelect, polarity: polarity)

      var outgoingCount = Int.random(in: 0...6, using: &random)
      var readFrames = Int.random(in: 0...6, using: &random)
      if outgoingCount == 0, readFrames == 0 { readFrames = 1 }
      if step % 37 == 23 { readFrames = -1 }
      if step % 41 == 27 { outgoingCount = SPILimits.framesPerTransfer + 1 }
      var outgoing: [UInt16] = []
      outgoing.reserveCapacity(min(outgoingCount, 16))
      let ordinaryCount = min(outgoingCount, 16)
      for index in 0..<ordinaryCount {
        let mask = target.frameMask
        var frame = UInt16.random(in: 0...mask, using: &random)
        if index == 0, step % 23 == 11 { frame |= mask &+ 1 }
        outgoing.append(frame)
      }
      if outgoingCount > ordinaryCount {
        outgoing += [UInt16](repeating: 0, count: outgoingCount - ordinaryCount)
      }

      let result = bus.transfer(
        to: target, outgoing: outgoing, additionalReadFrames: readFrames)
      trace.steps.append(
        "\(step):\(frameBits):\(mode.rawValue):\(hertz):\(chipSelect):\(polarity.rawValue):"
          + "\(outgoingCount):\(readFrames) \(outcome(result)) r[\(snapshot(board.registers))]")
    }
    return trace
  }

  func testLoopbackReturnsEveryOutgoingFrameInOrderOnTheEmulator() throws {
    let board = try Board.emulator()
    let bus = try XCTUnwrap(PL022Bus(registers: board.registers, inputHertz: 25_000_000))
    let target = target(frameBits: 12, mode: .mode1, hertz: 1_000_000)
    let answer = try bus.transfer(
      to: target, outgoing: [0xabc, 0x123, 0x000], additionalReadFrames: 2
    ).get()
    XCTAssertEqual(answer, [0xabc, 0x123, 0x000, 0x000, 0x000])
  }

  func testModelAndEmulatorShowTheSameDriverTheSameThings() throws {
    let emulator = try Board.emulator()
    let model = Board.model()
    for seed: UInt64 in [1, 0x9e37_79b9, 0xfeed_f00d] {
      let emulated = try run(emulator, seed: seed, steps: 240)
      let modelled = try run(model, seed: seed, steps: 240)
      XCTAssertEqual(emulated.steps.count, modelled.steps.count)
      for (index, pair) in zip(emulated.steps, modelled.steps).enumerated()
      where pair.0 != pair.1 {
        return XCTFail(
          "seed \(seed) step \(index): emulator \"\(pair.0)\", model \"\(pair.1)\"; after "
            + emulated.steps[max(0, index - 4)..<index].joined(separator: " | "))
      }
    }
  }
}
