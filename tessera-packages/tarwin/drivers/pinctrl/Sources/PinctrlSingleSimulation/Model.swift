// A Swift model of a `pinctrl-single` register block (DeviceKit.md section
// 20.3): registers that keep what is written, with what firmware left in
// them, a count of every access, power that can be lost and a controller
// that can go. It is also the oracle: `findings` records what hardware
// would not forgive (an access of the wrong width or outside the block).

import Synchronization
import TarwinDeviceKit

public final class SimulatedPinctrlSingle: MmioRegisterBackend {
  struct State {
    var registers: [UInt32]
    var reads = 0
    var writes = 0
    var removed = false
    var findings: [String] = []
    /// The registers written, in order.
    var written: [UInt64] = []
  }
  private let state: Mutex<State>
  private let width: MmioAccessWidth
  public let byteCount: UInt64

  /// `registers` registers of `width` bits, all holding `reset`.
  public init(registers: Int, width: Int, reset: UInt32 = 0) {
    self.width = width == 8 ? .u8 : width == 16 ? .u16 : .u32
    byteCount = UInt64(registers) * self.width.rawValue
    state = Mutex(State(registers: [UInt32](repeating: reset, count: registers)))
  }

  private var all: UInt32 { width == .u32 ? .max : (1 << UInt32(width.rawValue * 8)) - 1 }

  // MARK: The test's side

  /// What the register at `offset` holds.
  public func register(_ offset: UInt64) -> UInt32 {
    state.withLock { $0.registers[Int(offset / width.rawValue)] }
  }
  /// Firmware's doing before the driver.
  public func preset(_ offset: UInt64, _ value: UInt32) {
    state.withLock { $0.registers[Int(offset / width.rawValue)] = value & all }
  }
  /// The controller lost power: every register is back at `reset`.
  public func losePower(reset: UInt32 = 0) {
    state.withLock { state in
      for index in state.registers.indices { state.registers[index] = reset & all }
    }
  }
  public func remove() { state.withLock { $0.removed = true } }
  public var reads: Int { state.withLock { $0.reads } }
  public var writes: Int { state.withLock { $0.writes } }
  public var accesses: Int { state.withLock { $0.reads + $0.writes } }
  public var written: [UInt64] { state.withLock { $0.written } }
  public var findings: [String] { state.withLock { $0.findings } }

  // MARK: The driver's side

  private func index(
    _ state: inout State, _ offset: UInt64, _ width: MmioAccessWidth, _ what: String
  ) -> Result<Int, DriverError> {
    guard !state.removed else { return .failure(.deviceRemoved) }
    guard width == self.width, offset % width.rawValue == 0, offset < byteCount else {
      state.findings.append("\(what) of \(width.rawValue) bytes at \(offset)")
      return .failure(.hardware(0, "no such register"))
    }
    return .success(Int(offset / width.rawValue))
  }

  public func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    state.withLock { state in
      index(&state, offset, width, "read").map {
        state.reads += 1
        return UInt64(state.registers[$0])
      }
    }
  }

  public func store(
    offset: UInt64, width: MmioAccessWidth, value: UInt64, ordering: MmioOrdering
  ) -> Result<Void, DriverError> {
    state.withLock { state in
      index(&state, offset, width, "write").map {
        state.writes += 1
        state.written.append(offset)
        state.registers[$0] = UInt32(truncatingIfNeeded: value) & all
      }
    }
  }
}
