// The ARM PrimeCell PL022 synchronous serial port as an SPI controller.
// The driver speaks Motorola-format SPI in host mode. TI synchronous and
// Microwire frame formats are not SPI's bus contract and are not claimed.

import SPIBus
import Synchronization
import TarwinDeviceKit

/// The PL022 register block size, including its PrimeCell identity space.
public enum PL022Layout: RegisterLayout {
  public static let byteCount: UInt64 = 0x1000
}

enum PL022Register: UInt64 {
  case cr0 = 0x00
  case cr1 = 0x04
  case dr = 0x08
  case sr = 0x0c
  case cpsr = 0x10
  case imsc = 0x14
  case icr = 0x20
}

/// The hardware clock division selected for one target.
public struct PL022ClockSelection: Equatable, Sendable {
  public let prescaler: UInt8
  public let scaler: UInt8
  public let hertz: UInt32

  public init(prescaler: UInt8, scaler: UInt8, hertz: UInt32) {
    self.prescaler = prescaler
    self.scaler = scaler
    self.hertz = hertz
  }

  /// Chooses the fastest PL022 clock not above `maximumHertz`. The hardware
  /// rate is `input / (prescaler * (scaler + 1))`, with an even prescaler
  /// of 2...254 and a scaler byte of 0...255.
  public init?(inputHertz: UInt32, maximumHertz: UInt32) {
    guard inputHertz > 0, maximumHertz > 0 else { return nil }
    var best: PL022ClockSelection?
    var prescaler = 2
    while prescaler <= 254 {
      let divisorBase = UInt64(inputHertz)
      let denominator = UInt64(prescaler) * UInt64(maximumHertz)
      let needed = (divisorBase + denominator - 1) / denominator
      guard needed <= 256 else {
        prescaler += 2
        continue
      }
      let scaler = max(1, needed) - 1
      let actualWide = UInt64(inputHertz) / (UInt64(prescaler) * (scaler + 1))
      if actualWide != 0, actualWide <= UInt64(maximumHertz) {
        let candidate = PL022ClockSelection(
          prescaler: UInt8(prescaler), scaler: UInt8(scaler), hertz: UInt32(actualWide))
        if best.map({ candidate.hertz > $0.hertz }) ?? true { best = candidate }
      }
      prescaler += 2
    }
    guard let best else { return nil }
    self = best
  }
}

/// One PL022 as the `SPI` family's controller implementation. Transactions
/// are serialized; register access is exactly the width the PrimeCell
/// defines and every wait is bounded.
public final class PL022Bus: SPIController {
  public enum Phase: Sendable { case running, suspended, leaving, stopped, removed }

  struct State: Sendable {
    var phase = Phase.running
    var transfers: UInt64 = 0
    var frames: UInt64 = 0
  }

  private let registers: any MmioRegisterBackend
  private let inputHertz: UInt32
  private let state: Mutex<State>
  /// Polls without progress before the controller is declared broken. A
  /// real PL022 finishes a 16-bit frame in at most sixteen clock periods;
  /// this is deliberately generous without being unbounded.
  private let stallLimit = 1_000_000

  /// The controller's one chip-select output. Board-level multiplexers are
  /// separate devices and are not invented here.
  public static let chipSelect: UInt16 = 0

  public init?(registers: any MmioRegisterBackend, inputHertz: UInt32) {
    guard inputHertz > 0, registers.byteCount >= PL022Layout.byteCount else { return nil }
    self.registers = registers
    self.inputHertz = inputHertz
    state = Mutex(State())
  }

  private func load(_ register: PL022Register) -> Result<UInt64, DriverError> {
    registers.load(offset: register.rawValue, width: .u32, ordering: .ordered)
  }

  private func store(_ register: PL022Register, _ value: UInt64) -> Result<Void, DriverError> {
    registers.store(
      offset: register.rawValue, width: .u32, value: value, ordering: .ordered)
  }

  private func validate(
    _ target: SPITarget, outgoing: [UInt16], additionalReadFrames: Int
  ) -> Result<Int, DriverError> {
    guard target.chipSelect == Self.chipSelect else {
      return .failure(.unsupported("the PL022 has only chip select zero"))
    }
    guard target.chipSelectPolarity == .activeLow else {
      return .failure(.unsupported("the PL022 drives chip select active low"))
    }
    guard additionalReadFrames >= 0 else {
      return .failure(.invalidRequest("negative read frame count"))
    }
    let total = outgoing.count + additionalReadFrames
    guard total > 0 else { return .failure(.invalidRequest("empty SPI transaction")) }
    guard total <= SPILimits.framesPerTransfer else {
      return .failure(.invalidRequest("SPI transaction is too long"))
    }
    guard outgoing.allSatisfy({ $0 & ~target.frameMask == 0 }) else {
      return .failure(.invalidRequest("outgoing frame does not fit the target width"))
    }
    guard PL022ClockSelection(inputHertz: inputHertz, maximumHertz: target.hertz) != nil else {
      return .failure(.unsupported("the PL022 cannot clock the target slowly enough"))
    }
    return .success(total)
  }

  /// Leaves the controller deselected and drained after a failure. The
  /// hardware's own state is unknowable after a timeout; this is recovery
  /// of the host-side register file, never a claim that the peripheral saw
  /// a clean transaction.
  /// Drains the architecturally eight-deep receive FIFO. More than eight
  /// non-empty reads without a data read is impossible hardware evidence;
  /// recovery never spins on it.
  private func drain() -> Result<Void, DriverError> {
    for _ in 0..<8 {
      switch load(.sr) {
      case .failure(let error): return .failure(error)
      case .success(let status):
        guard status & 0x04 != 0 else { return .success(()) }
        if case .failure(let error) = load(.dr) { return .failure(error) }
      }
    }
    switch load(.sr) {
    case .failure(let error): return .failure(error)
    case .success(let status):
      return status & 0x04 == 0
        ? .success(()) : .failure(.hardware(0x09, "PL022 receive FIFO will not drain"))
    }
  }

  private func abandon() {
    _ = store(.cr1, 0)
    _ = drain()
  }

  private func perform(
    target: SPITarget, outgoing: [UInt16], additionalReadFrames: Int, total: Int
  ) -> Result<[UInt16], DriverError> {
    guard let clock = PL022ClockSelection(inputHertz: inputHertz, maximumHertz: target.hertz)
    else { return .failure(.unsupported("the PL022 cannot clock the target slowly enough")) }

    // Disable before changing format and clock, drain stale input, then
    // enable. Interrupts and DMA stay off: the family contract is one
    // serialized transfer and the FIFOs are deep enough for bounded polling.
    if case .failure(let error) = store(.cr1, 0) { return .failure(error) }
    if case .failure(let error) = store(.imsc, 0) { return .failure(error) }
    if case .failure(let error) = drain() { return .failure(error) }
    var control = UInt64(target.frameBits - 1)
    if target.mode.clockPolarityHigh { control |= 1 << 6 }
    if target.mode.clockPhaseSecondEdge { control |= 1 << 7 }
    control |= UInt64(clock.scaler) << 8
    for (register, value) in [
      (PL022Register.cpsr, UInt64(clock.prescaler)), (.cr0, control), (.cr1, UInt64(2)),
    ] as [(PL022Register, UInt64)] {
      if case .failure(let error) = store(register, value) {
        abandon()
        return .failure(error)
      }
    }

    var written = 0
    var answer: [UInt16] = []
    answer.reserveCapacity(total)
    var stalls = 0
    while written < total || answer.count < total {
      var progressed = false
      let status: UInt64
      switch load(.sr) {
      case .failure(let error):
        abandon()
        return .failure(error)
      case .success(let value): status = value
      }
      if written < total, status & 0x02 != 0 {
        let frame = written < outgoing.count ? outgoing[written] : 0
        if case .failure(let error) = store(.dr, UInt64(frame)) {
          abandon()
          return .failure(error)
        }
        written += 1
        progressed = true
      }
      if status & 0x04 != 0 {
        switch load(.dr) {
        case .failure(let error):
          abandon()
          return .failure(error)
        case .success(let frame):
          answer.append(UInt16(frame) & target.frameMask)
          progressed = true
        }
      }
      if written == total, answer.count == total { break }
      if !progressed {
        stalls += 1
        guard stalls < stallLimit else {
          abandon()
          return .failure(.deviceNotResponding)
        }
      } else {
        stalls = 0
      }
      // Once everything has been written the hardware still needs the
      // input it produced. The FIFO status is authoritative; nothing here
      // estimates bit timing.
    }
    if case .failure(let error) = store(.cr1, 0) {
      abandon()
      return .failure(error)
    }
    guard answer.count == total else {
      return .failure(.hardware(0x07, "PL022 completed the wrong number of frames"))
    }
    return .success(answer)
  }

  public func transfer(
    to target: SPITarget, outgoing: [UInt16], additionalReadFrames: Int
  ) -> Result<[UInt16], DriverError> {
    switch validate(target, outgoing: outgoing, additionalReadFrames: additionalReadFrames) {
    case .failure(let error): return .failure(error)
    case .success(let total):
      return state.withLock { state in
        switch state.phase {
        case .running: break
        case .suspended: return .failure(.invalidRequest("controller is suspended"))
        case .leaving, .stopped, .removed: return .failure(.deviceRemoved)
        }
        let result = perform(
          target: target, outgoing: outgoing, additionalReadFrames: additionalReadFrames,
          total: total)
        if case .success(let frames) = result {
          state.transfers += 1
          state.frames += UInt64(frames.count)
        }
        if case .failure(.deviceRemoved) = result { state.phase = .removed }
        return result
      }
    }
  }

  var phase: Phase { state.withLock { $0.phase } }

  /// Moves the controller to another lifecycle phase. Suspend and stop
  /// quiesce the serial port only after any serialized transaction in
  /// progress has finished; in-flight work is never reset underneath its
  /// caller.
  public func move(to phase: Phase, from allowed: [Phase], quiesce: Bool) -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase != .removed else { return .failure(.deviceRemoved) }
      guard allowed.contains(state.phase) else {
        return .failure(.invalidRequest("controller is not in a state to do that"))
      }
      if quiesce, case .failure(let error) = store(.cr1, 0) {
        if error == .deviceRemoved { state.phase = .removed }
        return .failure(error)
      }
      state.phase = phase
      return .success(())
    }
  }

  public func resume() -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.phase == .suspended else {
        return .failure(.invalidRequest("controller is not suspended"))
      }
      state.phase = .running
      return .success(())
    }
  }

  func summary() -> String {
    state.withLock { "phase \($0.phase), transfers \($0.transfers), frames \($0.frames)" }
  }
}
