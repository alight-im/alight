// A Swift model of the DesignWare I2C controller at the level of its
// registers (DeviceKit.md section 20.3): the command and receive FIFOs,
// the bus engine that works through them at the speed the timing registers
// give, aborts, the interrupt line, and the ways a bus goes wrong. It is
// also the oracle: `findings` records what the hardware would have
// punished silently or not at all (a register written while the controller
// was enabled, a command into a full FIFO, a bus clocked faster than a
// device on it takes).

import Synchronization
import TarwinDeviceKit

public struct SimulatedDesignWareI2CConfiguration: Sendable {
  public var transmitDepth = 32
  public var receiveDepth = 32
  public var inputClockHertz: UInt32 = 100_000_000
  /// Whether the controller was built with its parameter register.
  public var hasParameters = true
  /// Whether it was built for more than standard mode.
  public var fastCapable = true
  /// Whether it was built for the I2C high-speed mode. High-speed hardware
  /// is also fast-mode hardware; the parameter register reports only the
  /// highest mode.
  public var highSpeedCapable = false
  /// The high-speed spike-filter length the block reports.
  public var highSpeedSpikeLength: UInt32 = 5
  /// Whether it can clock a device off a held data line.
  public var busClear = false
  /// Whether it holds the clock when it runs out of commands (it does in
  /// every integration with a stop bit in the command). Otherwise running
  /// out of commands ends the transaction.
  public var holdsOnEmpty = true
  public var version: UInt32 = 0x3230_312a
  public var spikeLength: UInt32 = 5
  /// Counts firmware left in the standard, fast and high-speed registers.
  public var presetStandard: (high: UInt32, low: UInt32) = (0, 0)
  public var presetFast: (high: UInt32, low: UInt32) = (0, 0)
  public var presetHighSpeed: (high: UInt32, low: UInt32) = (0, 0)
  /// The block sits in Intel's wrapper and is held in reset until the
  /// wrapper's reset register releases it.
  public var lpssWrapper = false
  /// How long one register access takes.
  public var accessNanoseconds: UInt64 = 100

  public init() {}
}

public final class SimulatedDesignWareI2C: MmioRegisterBackend {
  struct Attached {
    let address: UInt16
    let tenBit: Bool
    let hertz: UInt32
    let target: any SimulatedI2CTarget
  }

  struct State {
    var configuration: SimulatedDesignWareI2CConfiguration
    var control: UInt32 = 0x7f
    var target: UInt32 = 0x55
    var standard: (high: UInt32, low: UInt32)
    var fast: (high: UInt32, low: UInt32)
    var highSpeed: (high: UInt32, low: UInt32)
    var mask: UInt32 = 0x8ff
    var latched: UInt32 = 0
    var receiveThreshold: UInt32 = 0
    var transmitThreshold: UInt32 = 0
    var enableBit = false
    var enabled = false
    var abortRequested = false
    var recoveryRequested = false
    var notRecovered = false
    var dataHold: UInt32 = 1
    var abortSource: UInt32 = 0
    var flushing = false
    var transmit: [UInt32] = []
    var receive: [UInt8] = []
    var lpssResets: UInt32 = 0
    var clockStuckTimeout: UInt32 = 0xffff_ffff
    var dataStuckTimeout: UInt32 = 0xffff_ffff

    var targets: [Attached] = []
    var active: (index: Int, reading: Bool)?
    /// Whether the current high-speed transaction has already carried its
    /// fast-mode master-code prefix. A stop or abort ends that transaction
    /// and requires the next one to carry the prefix again.
    var highSpeedMasterCodeSent = false
    var budget: UInt64 = 0
    var nanoseconds: UInt64 = 0
    var clockHeld = false
    /// How many clocks free the data line; nil when nothing holds it.
    var dataHeld: Int?
    var dataHeldSince: UInt64?
    var loseArbitration = false
    var removed = false
    var findings: [String] = []
    var accesses = 0
    var bytesOnWire = 0
    var highSpeedMasterCodes = 0

    var inReset: Bool { configuration.lpssWrapper && lpssResets & 3 != 3 }
    var speedMode: UInt32 { control >> 1 & 3 }
    var usesHighSpeed: Bool { speedMode == 3 }
    var counts: (high: UInt32, low: UInt32) {
      switch speedMode {
      case 1: standard
      case 3: highSpeed
      default: fast
      }
    }
    var spikeLength: UInt32 { usesHighSpeed ? configuration.highSpeedSpikeLength : configuration.spikeLength }
    /// SCL's high and low periods in cycles of the input clock: the
    /// controller adds the spike filter and its own latency to the high
    /// count, and one cycle to the low count.
    var highCycles: UInt64 { UInt64(counts.high) + UInt64(spikeLength) + 7 }
    var lowCycles: UInt64 { UInt64(counts.low) + 1 }
    var bitNanoseconds: UInt64 {
      max((highCycles + lowCycles) * 1_000_000_000 / UInt64(configuration.inputClockHertz), 1)
    }
    /// One bit at the fast-mode counts, used by the high-speed master-code
    /// prefix even while the data phase uses the high-speed counts.
    var fastBitNanoseconds: UInt64 {
      let high = UInt64(fast.high) + UInt64(configuration.spikeLength) + 7
      let low = UInt64(fast.low) + 1
      return max((high + low) * 1_000_000_000 / UInt64(configuration.inputClockHertz), 1)
    }
  }

  private let state: Mutex<State>
  public let byteCount: UInt64

  public init(_ configuration: SimulatedDesignWareI2CConfiguration = .init()) {
    byteCount = configuration.lpssWrapper ? 0x1000 : 0x100
    state = Mutex(
      State(
        configuration: configuration, standard: configuration.presetStandard,
        fast: configuration.presetFast, highSpeed: configuration.presetHighSpeed))
  }

  // MARK: The test's side

  /// Puts `target` on the bus. `hertz` is the fastest clock it takes.
  public func attach(
    _ target: any SimulatedI2CTarget, address: UInt16, tenBit: Bool = false, hertz: UInt32
  ) {
    state.withLock {
      $0.targets.append(Attached(address: address, tenBit: tenBit, hertz: hertz, target: target))
    }
  }

  public func advance(nanoseconds: UInt64) {
    state.withLock { Self.advance(&$0, nanoseconds) }
  }

  public var nanoseconds: UInt64 { state.withLock { $0.nanoseconds } }
  public var interruptAsserted: Bool {
    state.withLock { !$0.removed && !$0.inReset && Self.raw($0) & $0.mask != 0 }
  }
  public var findings: [String] { state.withLock { $0.findings } }
  /// Register loads and stores so far.
  public var accesses: Int { state.withLock { $0.accesses } }
  /// Address and data bytes clocked so far, including each high-speed
  /// transaction's master-code byte.
  public var bytesOnWire: Int { state.withLock { $0.bytesOnWire } }
  /// High-speed master-code prefixes clocked so far.
  public var highSpeedMasterCodes: Int { state.withLock { $0.highSpeedMasterCodes } }
  /// The speed mode field of the control register.
  public var controlSpeedMode: UInt32 { state.withLock { $0.speedMode } }
  public var enabled: Bool { state.withLock { $0.enabled } }
  /// The SCL rate the timing registers in use give.
  public var clockHertz: UInt64 {
    state.withLock { UInt64($0.configuration.inputClockHertz) / ($0.highCycles + $0.lowCycles) }
  }
  public var dataHold: UInt32 { state.withLock { $0.dataHold } }

  /// A device holds the clock low: nothing moves on the bus.
  public func holdClock(_ held: Bool) { state.withLock { $0.clockHeld = held } }
  /// A device holds the data line low until it has been clocked `clocks`
  /// times; nil for one that never lets go.
  public func holdData(freedAfter clocks: Int?) {
    state.withLock {
      $0.dataHeld = clocks ?? Int.max
      $0.dataHeldSince = nil
    }
  }
  public func releaseData() { state.withLock { $0.dataHeld = nil } }
  /// Another master wins the bus during the next byte.
  public func loseArbitrationOnce() { state.withLock { $0.loseArbitration = true } }
  /// The controller is gone: every access fails.
  public func remove() { state.withLock { $0.removed = true } }
  /// The controller lost power: every register is at its reset value.
  public func powerCycle() {
    state.withLock { state in
      var fresh = State(
        configuration: state.configuration, standard: (0, 0), fast: (0, 0), highSpeed: (0, 0))
      fresh.targets = state.targets
      fresh.nanoseconds = state.nanoseconds
      fresh.findings = state.findings
      fresh.accesses = state.accesses
      fresh.bytesOnWire = state.bytesOnWire
      fresh.highSpeedMasterCodes = state.highSpeedMasterCodes
      if let active = state.active { state.targets[active.index].target.stop() }
      state = fresh
    }
  }

  // MARK: The bus

  private static func raw(_ state: State) -> UInt32 {
    var raw = state.latched
    if state.transmit.count <= Int(state.transmitThreshold) { raw |= 1 << 4 }
    if state.receive.count > Int(state.receiveThreshold) { raw |= 1 << 2 }
    return raw
  }

  private static func advance(_ state: inout State, _ nanoseconds: UInt64) {
    state.nanoseconds += nanoseconds
    state.budget += nanoseconds
    while step(&state) {}
  }

  private static func endTransaction(_ state: inout State) {
    state.highSpeedMasterCodeSent = false
    if let active = state.active {
      state.targets[active.index].target.stop()
      state.active = nil
      state.latched |= 1 << 9
    }
  }

  private static func abort(_ state: inout State, _ source: UInt32) {
    state.highSpeedMasterCodeSent = false
    state.abortSource |= source | UInt32(min(state.transmit.count, 0x1ff)) << 23
    state.transmit = []
    state.latched |= 1 << 6
    state.flushing = true
  }

  /// One thing the controller does next, when the time for it has passed.
  private static func step(_ state: inout State) -> Bool {
    guard !state.inReset else {
      state.budget = 0
      return false
    }
    guard state.enableBit else {
      if state.enabled {
        // A controller that cannot finish its byte cannot stop.
        if state.clockHeld, state.active != nil { return false }
        endTransaction(&state)
        state.transmit = []
        state.receive = []
        state.abortRequested = false
        state.recoveryRequested = false
        state.enabled = false
      }
      state.budget = 0
      return false
    }
    state.enabled = true
    let bit = state.bitNanoseconds
    if state.recoveryRequested {
      guard state.budget >= 9 * bit else { return false }
      state.budget -= 9 * bit
      if let needed = state.dataHeld, needed > 9 {
        state.notRecovered = true
      } else {
        state.dataHeld = nil
        state.notRecovered = false
      }
      state.dataHeldSince = nil
      state.recoveryRequested = false
      return true
    }
    if state.clockHeld {
      state.budget = 0
      return false
    }
    if state.abortRequested {
      endTransaction(&state)
      abort(&state, 1 << 16)
      state.abortRequested = false
      return true
    }
    guard let entry = state.transmit.first else {
      if state.active != nil, !state.configuration.holdsOnEmpty {
        endTransaction(&state)
        return true
      }
      state.budget = 0
      return false
    }
    if state.dataHeld != nil, state.active == nil {
      // A start cannot be made on a held data line.
      state.budget = 0
      guard state.configuration.busClear, state.control & 1 << 11 != 0 else { return false }
      let since = state.dataHeldSince ?? state.nanoseconds
      state.dataHeldSince = since
      let limit =
        UInt64(state.dataStuckTimeout) * 1_000_000_000
        / UInt64(state.configuration.inputClockHertz)
      guard state.nanoseconds - since >= limit else { return false }
      state.dataHeldSince = nil
      abort(&state, 1 << 17)
      return true
    }

    let reading = entry & 1 << 8 != 0
    let tenBit = state.control & 1 << 4 != 0 || state.target & 1 << 12 != 0
    let addressing =
      state.active == nil || state.active?.reading != reading || entry & 1 << 10 != 0
    let addressBytes = !addressing ? 0 : tenBit ? (reading ? 3 : 2) : 1
    let masterCode = addressing && state.usesHighSpeed && !state.highSpeedMasterCodeSent
    // In high-speed mode the controller first clocks the master-code byte
    // with fast-mode timing and starts the addressed device again. The data
    // byte and any further repeated starts then use high-speed timing.
    let cost =
      masterCode
      ? 10 * state.fastBitNanoseconds + UInt64(addressBytes + 1) * 9 * bit + bit
      : UInt64(addressBytes + 1) * 9 * bit + (addressing ? bit : 0)
    guard state.budget >= cost else { return false }
    state.budget -= cost
    state.transmit.removeFirst()
    state.bytesOnWire += addressBytes + 1 + (masterCode ? 1 : 0)
    if masterCode {
      state.highSpeedMasterCodeSent = true
      state.highSpeedMasterCodes += 1
    }

    if state.loseArbitration {
      state.loseArbitration = false
      if let active = state.active { state.targets[active.index].target.stop() }
      state.active = nil
      abort(&state, 1 << 12)
      return true
    }
    if addressing {
      if state.active != nil, state.control & 1 << 5 == 0 {
        state.findings.append("direction changed with restarts disabled")
      }
      if state.active == nil { state.latched |= 1 << 10 }
      let address = UInt16(state.target & 0x3ff)
      let index = state.targets.firstIndex { $0.address == address && $0.tenBit == tenBit }
      if let index {
        let rated = state.targets[index].hertz
        let (high, low): (UInt64, UInt64) =
          rated >= 3_400_000
          ? (60, 160)
          : rated >= 1_000_000 ? (260, 500) : rated >= 400_000 ? (600, 1300) : (4000, 4700)
        let clock = UInt64(state.configuration.inputClockHertz)
        if state.highCycles * 1_000_000_000 < high * clock
          || state.lowCycles * 1_000_000_000 < low * clock
        {
          state.findings.append(
            "SCL high for \(state.highCycles) cycles and low for \(state.lowCycles): "
              + "shorter than a \(rated) Hz device takes")
        }
        if (state.highCycles + state.lowCycles) * UInt64(rated) < clock {
          state.findings.append("bus clocked faster than the \(rated) Hz its device takes")
        }
      }
      guard let index, state.targets[index].target.start(reading: reading) else {
        endTransaction(&state)
        state.latched |= 1 << 9
        abort(&state, tenBit ? 1 << 1 : 1 << 0)
        return true
      }
      state.active = (index, reading)
    }
    guard let active = state.active else { return true }
    if reading {
      let byte = state.targets[active.index].target.read()
      if state.receive.count >= state.configuration.receiveDepth {
        state.latched |= 1 << 1
        state.findings.append("byte read with the receive FIFO full")
      } else {
        state.receive.append(byte)
      }
    } else if !state.targets[active.index].target.write(UInt8(truncatingIfNeeded: entry)) {
      endTransaction(&state)
      abort(&state, 1 << 3)
      return true
    }
    if entry & 1 << 9 != 0 { endTransaction(&state) }
    return true
  }

  // MARK: Registers

  private static let clearBits: [UInt64: UInt32] = [
    0x44: 1 << 0, 0x48: 1 << 1, 0x4c: 1 << 3, 0x50: 1 << 5, 0x54: 1 << 6, 0x58: 1 << 7,
    0x5c: 1 << 8, 0x60: 1 << 9, 0x64: 1 << 10, 0x68: 1 << 11,
  ]

  private static func clear(_ state: inout State, _ bits: UInt32) {
    state.latched &= ~bits
    if bits & 1 << 6 != 0 {
      state.abortSource = 0
      state.flushing = false
    }
  }

  public func load(
    offset: UInt64, width: MmioAccessWidth, ordering: MmioOrdering
  ) -> Result<UInt64, DriverError> {
    state.withLock { state in
      guard !state.removed else { return .failure(.deviceRemoved) }
      state.accesses += 1
      guard width == .u32, offset % 4 == 0, offset + 4 <= byteCount else {
        state.findings.append("load of \(width) at \(offset)")
        return .failure(.invalidRequest("no such register"))
      }
      Self.advance(&state, state.configuration.accessNanoseconds)
      if offset == 0x204, state.configuration.lpssWrapper { return .success(UInt64(state.lpssResets)) }
      guard !state.inReset else { return .success(0) }
      let configuration = state.configuration
      let value: UInt32
      switch offset {
      case 0x00: value = state.control
      case 0x04: value = state.target
      case 0x10:
        if state.receive.isEmpty {
          state.latched |= 1 << 0
          state.findings.append("data read with the receive FIFO empty")
          value = 0
        } else {
          value = UInt32(state.receive.removeFirst())
        }
      case 0x14: value = state.standard.high
      case 0x18: value = state.standard.low
      case 0x1c: value = state.fast.high
      case 0x20: value = state.fast.low
      case 0x24: value = state.highSpeed.high
      case 0x28: value = state.highSpeed.low
      case 0x2c: value = Self.raw(state) & state.mask
      case 0x30: value = state.mask
      case 0x34: value = Self.raw(state)
      case 0x38: value = state.receiveThreshold
      case 0x3c: value = state.transmitThreshold
      case 0x40:
        Self.clear(&state, 0xfcb | 1 << 6)
        value = 0
      case 0x44...0x68:
        Self.clear(&state, Self.clearBits[offset] ?? 0)
        value = 0
      case 0x6c:
        value =
          (state.enableBit ? 1 : 0) | (state.abortRequested ? 2 : 0)
          | (state.recoveryRequested ? 8 : 0)
      case 0x70:
        var status: UInt32 = state.active != nil ? 1 : 0
        if state.transmit.count < configuration.transmitDepth { status |= 1 << 1 }
        if state.transmit.isEmpty { status |= 1 << 2 }
        if !state.receive.isEmpty { status |= 1 << 3 }
        if state.receive.count >= configuration.receiveDepth { status |= 1 << 4 }
        if state.active != nil || (state.enabled && !state.transmit.isEmpty) { status |= 1 << 5 }
        if state.notRecovered { status |= 1 << 11 }
        value = status
      case 0x74: value = UInt32(state.transmit.count)
      case 0x78: value = UInt32(state.receive.count)
      case 0x7c: value = state.dataHold
      case 0x80: value = state.abortSource
      case 0x9c: value = state.enabled ? 1 : 0
      case 0xa0: value = configuration.spikeLength
      case 0xa4: value = configuration.highSpeedSpikeLength
      case 0xac: value = state.clockStuckTimeout
      case 0xb0: value = state.dataStuckTimeout
      case 0xf4:
        value =
          !configuration.hasParameters
          ? 0
          : 2
            | (configuration.highSpeedCapable ? 3 : configuration.fastCapable ? 2 : 1) << 2
            | UInt32(configuration.receiveDepth - 1) << 8
            | UInt32(configuration.transmitDepth - 1) << 16
      case 0xf8: value = configuration.version
      case 0xfc: value = 0x4457_0140
      default: value = 0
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
      guard width == .u32, offset % 4 == 0, offset + 4 <= byteCount else {
        state.findings.append("store of \(width) at \(offset)")
        return .failure(.invalidRequest("no such register"))
      }
      let value = UInt32(truncatingIfNeeded: value)
      let configuration = state.configuration
      defer { Self.advance(&state, configuration.accessNanoseconds) }
      if offset == 0x204, configuration.lpssWrapper {
        if value & 3 != 3, state.lpssResets & 3 == 3 || !state.inReset {
          // Into reset: the block forgets everything.
          let was = state
          state = State(configuration: configuration, standard: (0, 0), fast: (0, 0), highSpeed: (0, 0))
          state.targets = was.targets
          state.nanoseconds = was.nanoseconds
          state.findings = was.findings
          state.accesses = was.accesses
          state.bytesOnWire = was.bytesOnWire
          state.highSpeedMasterCodes = was.highSpeedMasterCodes
        }
        state.lpssResets = value
        return .success(())
      }
      guard !state.inReset else { return .success(()) }
      func whileDisabled(_ name: String) -> Bool {
        if state.enabled || state.enableBit {
          state.findings.append("\(name) written while the controller was enabled")
          return false
        }
        return true
      }
      switch offset {
      case 0x00:
        if whileDisabled("control") {
          state.control = value & (configuration.busClear ? 0xfff : 0x7ff)
          let speed = value >> 1 & 3
          if !configuration.fastCapable, speed != 1 {
            state.findings.append("speed set beyond what the controller was built for")
          }
          if speed == 3, !configuration.highSpeedCapable {
            state.findings.append("high-speed mode set on a controller built without it")
          }
        }
      case 0x04: if whileDisabled("target address") { state.target = value & 0x1fff }
      case 0x10:
        if !state.enableBit {
          state.findings.append("command given to a disabled controller")
        } else if state.flushing {
          state.findings.append("command given before the abort was cleared")
        } else if state.transmit.count >= configuration.transmitDepth {
          state.latched |= 1 << 3
          state.findings.append("command given with the transmit FIFO full")
        } else {
          state.transmit.append(value & 0x7ff)
        }
      case 0x14: if whileDisabled("standard high count") { state.standard.high = value & 0xffff }
      case 0x18: if whileDisabled("standard low count") { state.standard.low = value & 0xffff }
      case 0x1c: if whileDisabled("fast high count") { state.fast.high = value & 0xffff }
      case 0x20: if whileDisabled("fast low count") { state.fast.low = value & 0xffff }
      case 0x24: if whileDisabled("high-speed high count") { state.highSpeed.high = value & 0xffff }
      case 0x28: if whileDisabled("high-speed low count") { state.highSpeed.low = value & 0xffff }
      case 0x30: state.mask = value & 0x7fff
      case 0x38: state.receiveThreshold = min(value & 0xff, UInt32(configuration.receiveDepth - 1))
      case 0x3c: state.transmitThreshold = min(value & 0xff, UInt32(configuration.transmitDepth - 1))
      case 0x6c:
        let enabling = value & 1 != 0
        if enabling, !state.enableBit {
          let counts = state.counts
          if counts.high < state.spikeLength + 5 || counts.low < state.spikeLength + 7 {
            state.findings.append(
              "enabled with SCL counts \(counts.high)/\(counts.low), below the controller's minimum")
          }
        }
        state.enableBit = enabling
        if value & 2 != 0 {
          if enabling { state.abortRequested = true } else {
            state.findings.append("abort asked of a disabled controller")
          }
        }
        if value & 8 != 0, configuration.busClear, enabling { state.recoveryRequested = true }
      case 0x7c: if whileDisabled("data hold") { state.dataHold = value }
      case 0xac: state.clockStuckTimeout = value
      case 0xb0: state.dataStuckTimeout = value
      default: break
      }
      return .success(())
    }
  }
}
