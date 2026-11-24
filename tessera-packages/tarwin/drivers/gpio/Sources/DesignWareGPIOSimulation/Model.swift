// A Swift model of the DesignWare APB GPIO at the level of its registers
// (DeviceKit.md section 20.3), with the pins' other side: what is wired to
// a line drives it, and sees what the controller drives. It is also the
// oracle: `findings` records what hardware would not forgive (a register
// that does not exist, a line driven from both sides, an interrupt enabled
// on a line the controller drives).

import Synchronization
import TarwinDeviceKit

public final class SimulatedDesignWareGPIO: MmioRegisterBackend {
  public enum Layout: Sendable { case standard, relocated }

  struct State {
    var widths: [Int]
    var layout: Layout
    var detectsBothEdges: Bool
    var data = [UInt32](repeating: 0, count: 4)
    var direction = [UInt32](repeating: 0, count: 4)
    var source = [UInt32](repeating: 0, count: 4)
    var enable: UInt32 = 0
    var mask: UInt32 = 0
    var edge: UInt32 = 0
    var polarity: UInt32 = 0
    var both: UInt32 = 0
    var debounce: UInt32 = 0
    var synchronized: UInt32 = 0
    var latched: UInt32 = 0
    /// What the outside drives: which lines, and to what.
    var driven = [UInt32](repeating: 0, count: 4)
    var external = [UInt32](repeating: 0, count: 4)
    var removed = false
    var findings: [String] = []
    var accesses = 0
    /// What the outside does when the count of accesses reaches a number.
    var scheduled: [(access: Int, line: Int, high: Bool?)] = []
    /// Every level a line the controller drives has had, in order.
    var history: [Int: [Bool]] = [:]

    func lines(_ port: Int) -> UInt32 {
      widths[port] >= 32 ? ~0 : (1 << UInt32(widths[port])) - 1
    }
    /// The level on every pin of a port. A line nobody drives reads low.
    func pins(_ port: Int) -> UInt32 {
      (data[port] & direction[port] | external[port] & driven[port] & ~direction[port])
        & lines(port)
    }
    var raw: UInt32 {
      (latched & edge | ~(pins(0) ^ polarity) & ~edge) & enable
    }
    var status: UInt32 { raw & ~mask }
  }
  private let state: Mutex<State>
  public let byteCount: UInt64

  /// `widths` are the lines of ports A to D. With `detectsBothEdges` the
  /// part has the both-edges register and says so in its configuration
  /// register; without, it has neither.
  public init(
    widths: [Int] = [32], layout: Layout = .standard, detectsBothEdges: Bool = false
  ) {
    let all = widths + [Int](repeating: 0, count: 4 - widths.count)
    state = Mutex(
      State(widths: all, layout: layout, detectsBothEdges: detectsBothEdges && layout == .standard))
    byteCount = layout == .standard ? 0x80 : 0x60
  }

  // MARK: The test's side

  private static func changed(_ state: inout State, from before: [UInt32]) {
    let after = state.pins(0)
    let rose = ~before[0] & after
    let fell = before[0] & ~after
    let edges = (rose | fell) & state.both | rose & state.polarity & ~state.both
      | fell & ~state.polarity & ~state.both
    state.latched |= edges & state.edge & state.enable
    for port in 0..<4 {
      let levels = state.pins(port)
      for pin in 0..<state.widths[port] where state.direction[port] & 1 << UInt32(pin) != 0 {
        let level = levels & 1 << UInt32(pin) != 0
        let line = port * 32 + pin
        if state.history[line]?.last != level { state.history[line, default: []].append(level) }
      }
    }
  }

  private static func drive(_ state: inout State, line: Int, high: Bool?) {
    let port = line >> 5
    let bit: UInt32 = 1 << UInt32(line & 31)
    let before = (0..<4).map { state.pins($0) }
    if let high {
      if state.direction[port] & bit != 0, (state.data[port] & bit != 0) != high {
        state.findings.append("line \(line) driven from both sides")
      }
      state.driven[port] |= bit
      state.external[port] = high ? state.external[port] | bit : state.external[port] & ~bit
    } else {
      state.driven[port] &= ~bit
    }
    changed(&state, from: before)
  }

  /// What is wired to `line` (port times 32, plus the pin) drives it high
  /// or low, or lets go (nil).
  public func drive(line: Int, high: Bool?) {
    state.withLock { Self.drive(&$0, line: line, high: high) }
  }

  /// The same, at the moment the driver has made `accesses` more register
  /// accesses and before the one after: what moves between two accesses.
  public func drive(line: Int, high: Bool?, afterAccesses accesses: Int) {
    state.withLock { $0.scheduled.append(($0.accesses + accesses, line, high)) }
  }

  /// Firmware's doing before the driver: a line driven at a level.
  public func firmwareDrives(line: Int, high: Bool) {
    state.withLock { state in
      let port = line >> 5
      let bit: UInt32 = 1 << UInt32(line & 31)
      state.direction[port] |= bit
      state.data[port] = high ? state.data[port] | bit : state.data[port] & ~bit
      state.history[line] = [high]
    }
  }

  /// Firmware's doing before the driver: interrupts left enabled and open.
  public func firmwareEnablesInterrupts(_ lines: UInt32, debounce: UInt32 = 0) {
    state.withLock { state in
      state.enable = lines
      state.edge = lines
      state.polarity = lines
      state.debounce = debounce
    }
  }

  /// The level on the pin.
  public func level(line: Int) -> Bool {
    state.withLock { $0.pins(line >> 5) & 1 << UInt32(line & 31) != 0 }
  }
  /// Whether the controller drives the line.
  public func isOutput(line: Int) -> Bool {
    state.withLock { $0.direction[line >> 5] & 1 << UInt32(line & 31) != 0 }
  }
  /// The levels the controller has driven the line to, changes only.
  public func history(line: Int) -> [Bool] { state.withLock { $0.history[line] ?? [] } }
  /// The controller's one interrupt line.
  public var interruptAsserted: Bool { state.withLock { !$0.removed && $0.status != 0 } }
  /// The interrupt line of one pin of port A, on a controller built with
  /// one for each.
  public func interruptAsserted(pin: Int) -> Bool {
    state.withLock { !$0.removed && $0.status & 1 << UInt32(pin) != 0 }
  }
  /// The lines whose interrupt is on and not masked.
  public var openLines: UInt32 { state.withLock { $0.enable & ~$0.mask } }
  public var debounce: UInt32 { state.withLock { $0.debounce } }
  public var findings: [String] { state.withLock { $0.findings } }
  public var accesses: Int { state.withLock { $0.accesses } }
  public func remove() { state.withLock { $0.removed = true } }
  /// The controller lost power: every register is at its reset value. What
  /// the outside drives is still driven.
  public func powerCycle() {
    state.withLock { state in
      var fresh = State(
        widths: state.widths, layout: state.layout, detectsBothEdges: state.detectsBothEdges)
      fresh.driven = state.driven
      fresh.external = state.external
      fresh.findings = state.findings
      fresh.accesses = state.accesses
      fresh.history = state.history
      state = fresh
    }
  }

  // MARK: Registers

  private enum Register {
    case data(Int), direction(Int), source(Int), pins(Int)
    case enable, mask, edge, polarity, status, raw, debounce, clear, synchronized
    case identity, both, version, configuration2, configuration1
  }

  private static func register(_ offset: UInt64, _ state: State) -> Register? {
    switch offset {
    case 0..<0x30:
      let port = Int(offset / 0x0c)
      switch offset % 0x0c {
      case 0: return .data(port)
      case 4: return .direction(port)
      default: return .source(port)
      }
    case 0x30: return .enable
    case 0x48: return .debounce
    case 0x50, 0x54, 0x58, 0x5c: return .pins(Int(offset - 0x50) / 4)
    default: break
    }
    switch state.layout {
    case .standard:
      switch offset {
      case 0x34: return .mask
      case 0x38: return .edge
      case 0x3c: return .polarity
      case 0x40: return .status
      case 0x44: return .raw
      case 0x4c: return .clear
      case 0x60: return .synchronized
      case 0x64: return .identity
      case 0x68: return state.detectsBothEdges ? .both : nil
      case 0x6c: return .version
      case 0x70: return .configuration2
      case 0x74: return .configuration1
      default: return nil
      }
    case .relocated:
      switch offset {
      case 0x34: return .edge
      case 0x38: return .polarity
      case 0x3c: return .status
      case 0x40: return .clear
      case 0x44: return .mask
      default: return nil
      }
    }
  }

  private static func tick(_ state: inout State) {
    state.accesses += 1
    while let index = state.scheduled.firstIndex(where: { $0.access < state.accesses }) {
      let event = state.scheduled.remove(at: index)
      drive(&state, line: event.line, high: event.high)
    }
  }

  public func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      Self.tick(&state)
      guard width == .u32, offset % 4 == 0, offset < byteCount else {
        state.findings.append("load of \(width) at \(offset)")
        return .failure(.invalidRequest("no such register"))
      }
      guard let register = Self.register(offset, state) else {
        state.findings.append("load of the register at \(offset), which is not one")
        return .success(0)
      }
      let value: UInt32
      switch register {
      case .data(let port): value = state.data[port]
      case .direction(let port): value = state.direction[port]
      case .source(let port): value = state.source[port]
      case .pins(let port): value = state.pins(port)
      case .enable: value = state.enable
      case .mask: value = state.mask
      case .edge: value = state.edge
      case .polarity: value = state.polarity
      case .status: value = state.status
      case .raw: value = state.raw
      case .debounce: value = state.debounce
      case .synchronized: value = state.synchronized
      case .both: value = state.both
      case .identity: value = 0
      case .version: value = 0x3231_322a
      case .clear: value = 0
      case .configuration2:
        value = state.detectsBothEdges
          ? (0..<4).reduce(0) { $0 | UInt32(max(state.widths[$1], 1) - 1) << UInt32($1 * 5) } : 0
      case .configuration1:
        let ports = UInt32(state.widths.lastIndex { $0 > 0 } ?? 0)
        value = state.detectsBothEdges ? 1 << 21 | 1 << 14 | 1 << 12 | ports << 2 | 2 : 0
      }
      return .success(UInt64(value))
    }
  }

  public func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      Self.tick(&state)
      guard width == .u32, offset % 4 == 0, offset < byteCount else {
        state.findings.append("store of \(width) at \(offset)")
        return .failure(.invalidRequest("no such register"))
      }
      guard let register = Self.register(offset, state) else {
        state.findings.append("store to the register at \(offset), which is not one")
        return .success(())
      }
      let value = UInt32(truncatingIfNeeded: value)
      let before = (0..<4).map { state.pins($0) }
      let portA = state.lines(0)
      switch register {
      case .data(let port), .direction(let port):
        if value & ~state.lines(port) != 0 {
          state.findings.append("store to lines port \(port) does not have")
        }
        if case .data = register {
          state.data[port] = value & state.lines(port)
        } else {
          state.direction[port] = value & state.lines(port)
        }
        let conflict =
          state.direction[port] & state.driven[port] & (state.data[port] ^ state.external[port])
        if conflict != 0 {
          state.findings.append(
            "lines \(String(conflict, radix: 2)) of port \(port) driven from both sides")
        }
        if port == 0, state.direction[0] & state.enable != 0 {
          state.findings.append("an output of port A has its interrupt enabled")
        }
      case .source(let port): state.source[port] = value
      case .enable:
        state.enable = value & portA
        // A line whose detection is off latches nothing and keeps nothing.
        state.latched &= state.enable
        if state.direction[0] & state.enable != 0 {
          state.findings.append("an output of port A has its interrupt enabled")
        }
      case .mask: state.mask = value & portA
      case .edge: state.edge = value & portA
      case .polarity: state.polarity = value & portA
      case .both: state.both = value & portA
      case .debounce: state.debounce = value & portA
      case .synchronized: state.synchronized = value & 1
      case .clear: state.latched &= ~value
      case .pins, .status, .raw, .identity, .version, .configuration1, .configuration2:
        state.findings.append("store to the read-only register at \(offset)")
      }
      Self.changed(&state, from: before)
      return .success(())
    }
  }
}
