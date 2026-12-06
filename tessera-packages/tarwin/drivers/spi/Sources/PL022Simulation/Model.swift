// A Swift register-level model of the ARM PL022 (DeviceKit.md section
// 20.3), including the peripheral end of the serial wire. The transfer
// engine follows QEMU's independent PL022 model: the transmit engine is
// exact rather than line-speed, but stalls when the receive FIFO is full,
// loopback mode returns the controller's own frame, FIFO depth is eight,
// and status/interrupt bits are derived from FIFO occupancy.

import Synchronization
import TarwinDeviceKit

/// The peripheral attached to the controller's one chip select. Every
/// frame clocked out produces the frame clocked in at the same time.
public protocol PL022Peripheral: Sendable {
  func transfer(_ frame: UInt16, bits: UInt8) -> UInt16
}

/// A peripheral that returns zeroes while recording what it was clocked.
public final class PL022RecordingPeripheral: PL022Peripheral {
  private let state = Mutex<[UInt16]>([])
  public let answer: UInt16
  public init(answer: UInt16 = 0) { self.answer = answer }
  public func transfer(_ frame: UInt16, bits: UInt8) -> UInt16 {
    state.withLock { $0.append(frame) }
    return answer & UInt16((1 << UInt32(bits)) - 1)
  }
  public var received: [UInt16] { state.withLock { $0 } }
  public func clear() { state.withLock { $0.removeAll() } }
}

/// A scripted peripheral: answers are consumed in order, with the final
/// answer repeated when the script runs out.
public final class PL022ScriptedPeripheral: PL022Peripheral {
  struct State: Sendable {
    var answers: [UInt16]
    var received: [UInt16] = []
  }
  private let state: Mutex<State>
  public init(answers: [UInt16]) { state = Mutex(State(answers: answers)) }
  public func transfer(_ frame: UInt16, bits: UInt8) -> UInt16 {
    state.withLock { state in
      state.received.append(frame)
      let answer = state.answers.count > 1 ? state.answers.removeFirst() : state.answers.first ?? 0
      return answer & UInt16((1 << UInt32(bits)) - 1)
    }
  }
  public var received: [UInt16] { state.withLock { $0.received } }
}

public final class SimulatedPL022: MmioRegisterBackend {
  struct State: Sendable {
    var cr0: UInt32 = 0
    var cr1: UInt32 = 0
    var cpsr: UInt32 = 0
    var im: UInt32 = 0
    var isBits: UInt32 = 0x08
    var sr: UInt32 = 0x03
    var tx: [UInt16] = []
    var rx: [UInt16] = []
    var removed = false
    var findings: [String] = []
    var accesses = 0
    var writes: [(offset: UInt64, value: UInt32)] = []
  }

  private let state: Mutex<State>
  private let peripheralBox: Mutex<any PL022Peripheral>
  public let byteCount: UInt64 = 0x1000

  /// The PrimeCell identity bytes, word-indexed as QEMU exposes them.
  private static let identity: [UInt32] = [0x22, 0x10, 0x04, 0x00, 0x0d, 0xf0, 0x05, 0xb1]

  public init(peripheral: any PL022Peripheral = PL022RecordingPeripheral()) {
    state = Mutex(State())
    peripheralBox = Mutex(peripheral)
  }

  public var peripheral: any PL022Peripheral {
    get { peripheralBox.withLock { $0 } }
    set { peripheralBox.withLock { $0 = newValue } }
  }
  public var findings: [String] { state.withLock { $0.findings } }
  public var accesses: Int { state.withLock { $0.accesses } }
  public var writes: [(offset: UInt64, value: UInt32)] { state.withLock { $0.writes } }
  public var interruptAsserted: Bool { state.withLock { $0.isBits & $0.im != 0 } }
  public var control0: UInt32 { state.withLock { $0.cr0 } }
  public var control1: UInt32 { state.withLock { $0.cr1 } }
  public var prescaler: UInt32 { state.withLock { $0.cpsr } }
  public func remove() { state.withLock { $0.removed = true } }

  /// The controller lost power: programmable registers and FIFOs reset,
  /// while the test's findings and access accounting survive.
  public func powerCycle() {
    state.withLock { state in
      let findings = state.findings
      let accesses = state.accesses
      let writes = state.writes
      let removed = state.removed
      state = State()
      state.findings = findings
      state.accesses = accesses
      state.writes = writes
      state.removed = removed
    }
  }

  private static func update(_ state: inout State) {
    state.sr = 0
    if state.tx.isEmpty { state.sr |= 0x01 }
    if state.tx.count != 8 { state.sr |= 0x02 }
    if !state.rx.isEmpty { state.sr |= 0x04 }
    if state.rx.count == 8 { state.sr |= 0x08 }
    if !state.tx.isEmpty { state.sr |= 0x10 }
    state.isBits = (state.rx.count >= 4 ? 0x04 : 0) | (state.tx.count <= 4 ? 0x08 : 0)
  }

  private func transferLocked(_ state: inout State) {
    guard state.cr1 & 0x02 != 0 else {
      Self.update(&state)
      return
    }
    let bits = UInt8((state.cr0 & 0x0f) + 1)
    let mask = UInt16((1 << UInt32(bits)) - 1)
    while !state.tx.isEmpty, state.rx.count < 8 {
      let outgoing = state.tx.removeFirst()
      let incoming: UInt16
      if state.cr1 & 0x01 != 0 {
        incoming = outgoing
      } else {
        incoming = peripheralBox.withLock { $0.transfer(outgoing, bits: bits) }
      }
      state.rx.append(incoming & mask)
    }
    Self.update(&state)
  }

  public func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      state.accesses += 1
      guard width == .u32, offset % 4 == 0, offset < byteCount else {
        state.findings.append("load of \(width) at \(offset)")
        return .failure(.invalidRequest("no such PL022 register"))
      }
      if offset >= 0xfe0, offset < 0x1000 {
        let index = Int((offset - 0xfe0) / 4)
        return .success(UInt64(Self.identity[index]))
      }
      switch offset {
      case 0x00: return .success(UInt64(state.cr0))
      case 0x04: return .success(UInt64(state.cr1))
      case 0x08:
        let value = state.rx.isEmpty ? 0 : state.rx.removeFirst()
        transferLocked(&state)
        return .success(UInt64(value))
      case 0x0c: return .success(UInt64(state.sr))
      case 0x10: return .success(UInt64(state.cpsr))
      case 0x14: return .success(UInt64(state.im))
      case 0x18: return .success(UInt64(state.isBits))
      case 0x1c: return .success(UInt64(state.im & state.isBits))
      case 0x24: return .success(0)
      default:
        state.findings.append("load at \(offset)")
        return .success(0)
      }
    }
  }

  public func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      state.accesses += 1
      guard width == .u32, offset % 4 == 0, offset < byteCount else {
        state.findings.append("store of \(width) at \(offset)")
        return .failure(.invalidRequest("no such PL022 register"))
      }
      let narrow = UInt32(truncatingIfNeeded: value)
      state.writes.append((offset, narrow))
      switch offset {
      case 0x00:
        state.cr0 = narrow
      case 0x04:
        state.cr1 = narrow
        if narrow & 0x06 == 0x06 { state.findings.append("peripheral mode selected") }
        transferLocked(&state)
      case 0x08:
        if state.tx.count < 8 {
          let bits = UInt8((state.cr0 & 0x0f) + 1)
          let mask = UInt16((1 << UInt32(bits)) - 1)
          state.tx.append(UInt16(truncatingIfNeeded: value) & mask)
          transferLocked(&state)
        } else {
          state.findings.append("transmit FIFO overwrite")
        }
      case 0x10:
        state.cpsr = narrow & 0xff
      case 0x14:
        state.im = narrow
        Self.update(&state)
      case 0x20:
        state.isBits &= ~(narrow & 0x03)
      case 0x24:
        if narrow != 0 { state.findings.append("DMA requested") }
      default:
        state.findings.append("store at \(offset)")
      }
      return .success(())
    }
  }
}
