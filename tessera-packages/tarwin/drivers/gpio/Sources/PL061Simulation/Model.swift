// A Swift model of the PL061 at the level of its registers (DeviceKit.md
// section 20.3), with the pins' other side: what is wired to a line drives
// it, and sees what the controller drives. It is also the oracle:
// `findings` records what hardware would not forgive (a register that does
// not exist, a line driven from both sides).

import Synchronization
import TarwinDeviceKit

public final class SimulatedPL061: MmioRegisterBackend {
  struct State {
    var data: UInt8 = 0
    var direction: UInt8 = 0
    var sense: UInt8 = 0
    var both: UInt8 = 0
    var event: UInt8 = 0
    var enable: UInt8 = 0
    var latched: UInt8 = 0
    var function: UInt8 = 0
    /// What the outside drives: which lines, and to what.
    var driven: UInt8 = 0
    var external: UInt8 = 0
    var removed = false
    var latchesLevels = false
    var findings: [String] = []
    var accesses = 0
    /// Every level a line the controller drives has had, in order.
    var history: [Int: [Bool]] = [:]

    /// The level on every pin. A line nobody drives reads low.
    var pins: UInt8 { data & direction | external & driven & ~direction }
    var raw: UInt8 {
      let level = ~(pins ^ event)
      return latchesLevels ? latched : latched & ~sense | level & sense
    }
  }
  private let state: Mutex<State>
  public let byteCount: UInt64 = 0x1000

  /// With `latchesLevels` the controller keeps a level it saw as pending
  /// until it is cleared, as QEMU's does; without, a level is pending for
  /// as long as it holds, as the part's manual has it.
  public init(latchesLevels: Bool = false) {
    var initial = State()
    initial.latchesLevels = latchesLevels
    state = Mutex(initial)
  }

  /// Firmware's doing before the driver: a line driven at a level.
  public init(drivenByFirmware lines: UInt8, levels: UInt8) {
    var initial = State()
    initial.direction = lines
    initial.data = levels & lines
    for line in 0..<8 where lines & 1 << UInt8(line) != 0 {
      initial.history[line] = [levels & 1 << UInt8(line) != 0]
    }
    state = Mutex(initial)
  }

  // MARK: The test's side

  private static func changed(_ state: inout State, from before: UInt8) {
    let after = state.pins
    let rose = ~before & after
    let fell = before & ~after
    let edges = (rose | fell) & state.both | rose & state.event & ~state.both
      | fell & ~state.event & ~state.both
    state.latched |= edges & ~state.sense
    if state.latchesLevels { state.latched |= ~(after ^ state.event) & state.sense }
    for line in 0..<8 where state.direction & 1 << UInt8(line) != 0 {
      let level = after & 1 << UInt8(line) != 0
      if state.history[line]?.last != level { state.history[line, default: []].append(level) }
    }
  }

  /// What is wired to `line` drives it high or low, or lets go (nil).
  public func drive(line: Int, high: Bool?) {
    state.withLock { state in
      let bit: UInt8 = 1 << UInt8(line)
      let before = state.pins
      if let high {
        if state.direction & bit != 0, (state.data & bit != 0) != high {
          state.findings.append("line \(line) driven from both sides")
        }
        state.driven |= bit
        state.external = high ? state.external | bit : state.external & ~bit
      } else {
        state.driven &= ~bit
      }
      Self.changed(&state, from: before)
    }
  }

  /// The level on the pin.
  public func level(line: Int) -> Bool { state.withLock { $0.pins & 1 << UInt8(line) != 0 } }
  /// Whether the controller drives the line.
  public func isOutput(line: Int) -> Bool {
    state.withLock { $0.direction & 1 << UInt8(line) != 0 }
  }
  /// The levels the controller has driven the line to, changes only.
  public func history(line: Int) -> [Bool] { state.withLock { $0.history[line] ?? [] } }
  public var interruptAsserted: Bool {
    state.withLock { !$0.removed && $0.raw & $0.enable != 0 }
  }
  /// The lines whose interrupt is enabled.
  public var enabledLines: UInt8 { state.withLock { $0.enable } }
  public var findings: [String] { state.withLock { $0.findings } }
  public var accesses: Int { state.withLock { $0.accesses } }
  public func remove() { state.withLock { $0.removed = true } }
  /// The controller lost power: every register is at its reset value. What
  /// the outside drives is still driven.
  public func powerCycle() {
    state.withLock { state in
      var fresh = State()
      fresh.latchesLevels = state.latchesLevels
      fresh.driven = state.driven
      fresh.external = state.external
      fresh.findings = state.findings
      fresh.accesses = state.accesses
      fresh.history = state.history
      state = fresh
    }
  }

  // MARK: Registers

  private static let identity: [UInt8] = [0x61, 0x10, 0x04, 0x00, 0x0d, 0xf0, 0x05, 0xb1]

  public func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      state.accesses += 1
      guard width == .u32 || width == .u8, offset % 4 == 0, offset < byteCount else {
        state.findings.append("load of \(width) at \(offset)")
        return .failure(.invalidRequest("no such register"))
      }
      let value: UInt8
      switch offset {
      case 0..<0x400: value = state.pins & UInt8(offset >> 2)
      case 0x400: value = state.direction
      case 0x404: value = state.sense
      case 0x408: value = state.both
      case 0x40c: value = state.event
      case 0x410: value = state.enable
      case 0x414: value = state.raw
      case 0x418: value = state.raw & state.enable
      case 0x420: value = state.function
      case 0xfe0...0xffc: value = Self.identity[Int(offset - 0xfe0) / 4]
      default:
        state.findings.append("load of the register at \(offset), which is not one")
        value = 0
      }
      return .success(UInt64(value))
    }
  }

  public func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      state.accesses += 1
      guard width == .u32 || width == .u8, offset % 4 == 0, offset < byteCount else {
        state.findings.append("store of \(width) at \(offset)")
        return .failure(.invalidRequest("no such register"))
      }
      let value = UInt8(truncatingIfNeeded: value)
      let before = state.pins
      switch offset {
      case 0..<0x400:
        // Only lines the controller drives take a level: what is written
        // to an input is dropped, not kept for when it becomes an output.
        let mask = UInt8(offset >> 2) & state.direction
        state.data = state.data & ~mask | value & mask
      case 0x400: state.direction = value
      case 0x404: state.sense = value
      case 0x408: state.both = value
      case 0x40c: state.event = value
      case 0x410: state.enable = value
      case 0x41c: state.latched &= ~value
      case 0x420: state.function = value
      default: state.findings.append("store to the register at \(offset), which is not one")
      }
      let conflict = state.direction & state.driven & (state.data ^ state.external)
      if conflict != 0, offset <= 0x400 {
        state.findings.append("lines \(String(conflict, radix: 2)) driven from both sides")
      }
      Self.changed(&state, from: before)
      return .success(())
    }
  }
}
