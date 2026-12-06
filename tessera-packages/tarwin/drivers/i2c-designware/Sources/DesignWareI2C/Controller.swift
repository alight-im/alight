// The DesignWare I2C controller as a bus master: one transaction at a time,
// each a write, a repeated start and a read as `I2CBus` defines it. The
// controller takes commands through a FIFO and gives what it read through
// another; the driver keeps the first fed and the second drained, sleeping
// on the controller's interrupt in between, and every wait is bounded.

import I2CBus
import TarwinDeviceKit

/// What the master needs of the driver's process besides the registers.
public protocol DesignWareI2CWaiter: Sendable {
  /// Waits for one delivery of the controller's interrupt, at most
  /// `microseconds`. True when it was delivered: the kernel has masked it
  /// until `interruptHandled`. Without an interrupt it is `pause`.
  func awaitInterrupt(microseconds: UInt32) -> Bool
  /// The controller has been served since the last delivery.
  func interruptHandled()
  func pause(microseconds: UInt32)
  /// Monotonic time.
  func nanoseconds() -> UInt64
}

/// How one controller is set up.
public struct DesignWareI2CConfiguration: Equatable, Sendable {
  public var timing: DesignWareI2CTiming
  /// Whether the controller's interrupt is bound. Without one the master
  /// polls.
  public var interruptDriven: Bool
  /// The block sits in Intel's wrapper, whose reset lines hold it until
  /// they are released.
  public var lpssWrapper: Bool

  public init(timing: DesignWareI2CTiming, interruptDriven: Bool, lpssWrapper: Bool = false) {
    self.timing = timing
    self.interruptDriven = interruptDriven
    self.lpssWrapper = lpssWrapper
  }
}

public struct DesignWareI2CCounters: Equatable, Sendable {
  public var transactions: UInt64 = 0
  public var addressRefusals: UInt64 = 0
  public var dataRefusals: UInt64 = 0
  public var busLosses: UInt64 = 0
  public var timeouts: UInt64 = 0
  public var busRecoveries: UInt64 = 0
  public var otherFailures: UInt64 = 0
}

public struct DesignWareI2CMaster: Sendable {
  struct Rate: Equatable {
    let speed: I2CSpeed
    let counts: DesignWareSCLCounts
    /// The fastest the bus can be with these counts.
    let hertz: UInt32
  }
  struct Selection: Equatable {
    let target: I2CTarget
    let rate: Rate
  }

  private let backend: any MmioRegisterBackend
  private let waiter: any DesignWareI2CWaiter
  private let configuration: DesignWareI2CConfiguration
  public private(set) var transmitDepth = 1
  public private(set) var receiveDepth = 1
  /// The fastest class the controller was built for and has timing for.
  /// High speed appears here only when the parameter register proves the
  /// mode; admission of a high-speed transaction separately requires the
  /// exact fast-mode timing of its master-code prefix.
  public private(set) var fastestSpeed = I2CSpeed.standard
  /// Whether the controller can clock a device off a data line it holds.
  public private(set) var recoversBus = false
  public private(set) var counters = DesignWareI2CCounters()
  private var classCounts: [I2CSpeed: DesignWareSCLCounts] = [:]
  private var fastSpikeLength: UInt32 = 0
  private var highSpeedSpikeLength: UInt32 = 0
  /// What the controller is enabled for; nil while it is disabled.
  private var selection: Selection?

  /// The longest wait for the controller to finish something that takes it
  /// a few bit times: going idle, an abort, clocking a stuck device free.
  private static let settleNanoseconds: UInt64 = 10_000_000
  /// What a transaction may take beyond twice its length on the wire: the
  /// time devices may hold the clock.
  private static let stretchNanoseconds: UInt64 = 50_000_000
  /// How long a device may hold a line before the controller gives up, on
  /// controllers that watch for it.
  private static let stuckNanoseconds: UInt64 = 35_000_000

  /// Identifies the controller, takes it out of reset, disables it and
  /// works out its timing. `deviceNotResponding` when the block is not this
  /// controller, `unsupported` when there is no legal timing for it.
  public init(
    backend: any MmioRegisterBackend, waiter: any DesignWareI2CWaiter,
    configuration: DesignWareI2CConfiguration
  ) throws(DriverError) {
    let needed = configuration.lpssWrapper ? Register.lpssByteCount : Register.byteCount
    guard backend.byteCount >= needed else {
      throw .invalidRequest("register range is shorter than the controller's block")
    }
    guard configuration.timing.busHertz > 0 else {
      throw .invalidRequest("bus rate is zero")
    }
    self.backend = backend
    self.waiter = waiter
    self.configuration = configuration
    try setUp()
  }

  // MARK: Registers

  private func read(_ offset: UInt64) throws(DriverError) -> UInt32 {
    UInt32(truncatingIfNeeded: try backend.load(offset: offset, width: .u32, ordering: .ordered).get())
  }

  private func write(_ offset: UInt64, _ value: UInt32) throws(DriverError) {
    try backend.store(offset: offset, width: .u32, value: UInt64(value), ordering: .ordered).get()
  }

  /// Polls `done` until it holds or `nanoseconds` pass.
  private func settle(
    _ nanoseconds: UInt64, _ done: () throws(DriverError) -> Bool
  ) throws(DriverError) -> Bool {
    let deadline = waiter.nanoseconds() &+ nanoseconds
    while true {
      if try done() { return true }
      guard waiter.nanoseconds() < deadline else { return false }
      waiter.pause(microseconds: 25)
    }
  }

  // MARK: Setting up

  private var baseControl: UInt32 {
    Control.master | Control.slaveDisable | Control.restartEnable
      | (recoversBus ? Control.busClear : 0)
  }

  private mutating func disable() throws(DriverError) {
    selection = nil
    try write(Register.interruptMask, 0)
    try write(Register.enable, 0)
    guard
      try settle(Self.settleNanoseconds, { () throws(DriverError) in
        try read(Register.enableStatus) & Enable.enable == 0
      })
    else { throw .deviceNotResponding }
  }

  private mutating func setUp() throws(DriverError) {
    if configuration.lpssWrapper {
      try write(Register.lpssResets, 0)
      try write(Register.lpssResets, 7)
    }
    guard try read(Register.type) == Component.type else { throw .deviceNotResponding }
    try disable()

    let timing = configuration.timing
    let parameters = try read(Register.parameters)
    var builtFor = I2CSpeed.fast
    if parameters != 0 {
      receiveDepth = Int(parameters >> 8 & 0xff) + 1
      transmitDepth = Int(parameters >> 16 & 0xff) + 1
      switch parameters >> 2 & 3 {
      case 1: builtFor = .standard
      case 3: builtFor = .highSpeed
      default: builtFor = .fastPlus
      }
    } else {
      // Built without the parameter register. A threshold cannot be set
      // beyond its FIFO, so the largest one that holds is the depth.
      try write(Register.receiveThreshold, 0xff)
      try write(Register.transmitThreshold, 0xff)
      receiveDepth = Int(try read(Register.receiveThreshold) & 0xff) + 1
      transmitDepth = Int(try read(Register.transmitThreshold) & 0xff) + 1
    }
    try write(Register.receiveThreshold, UInt32(max(receiveDepth / 2, 1) - 1))
    try write(Register.transmitThreshold, UInt32(transmitDepth / 2))

    // High-speed mode is a hardware parameter. Firmware counts never widen
    // the controller: an HSCN object for a part built without high-speed
    // mode is contradictory evidence, not permission to try reserved bits.
    if timing.counts[.highSpeed] != nil, builtFor != .highSpeed {
      throw .invalidRequest("firmware gives high-speed timing to a controller without high-speed mode")
    }
    fastSpikeLength = try read(Register.fastSpikeLength) & 0xff
    highSpeedSpikeLength =
      builtFor == .highSpeed ? try read(Register.highSpeedSpikeLength) & 0xff : fastSpikeLength
    classCounts = [:]
    for speed in I2CSpeed.allCases where speed <= builtFor {
      if let given = timing.counts[speed] {
        guard given.high > 0, given.low > 0 else {
          throw .invalidRequest("firmware gives an SCL count of zero")
        }
        classCounts[speed] = given
      } else if let clock = timing.inputClockHertz {
        classCounts[speed] = SCLTiming.counts(
          clock: clock, hertz: speed.hertz, speed: speed,
          spikeLength: speed == .highSpeed ? highSpeedSpikeLength : fastSpikeLength)
      } else if speed != .fastPlus {
        // What firmware programmed before it handed the machine over.
        // Fast-mode Plus uses the fast-mode registers, so it has no
        // independent preset to reuse.
        let highRegister: UInt64
        let lowRegister: UInt64
        switch speed {
        case .standard:
          highRegister = Register.standardHigh
          lowRegister = Register.standardLow
        case .fast, .fastPlus:
          highRegister = Register.fastHigh
          lowRegister = Register.fastLow
        case .highSpeed:
          highRegister = Register.highSpeedHigh
          lowRegister = Register.highSpeedLow
        }
        let high = try read(highRegister)
        let low = try read(lowRegister)
        if high > 0, low > 0, high <= 0xffff, low <= 0xffff {
          classCounts[speed] = DesignWareSCLCounts(high: UInt16(high), low: UInt16(low))
        }
      }
    }
    guard let fastest = classCounts.keys.max() else {
      throw .unsupported("firmware gives neither the controller's clock nor its SCL timing")
    }
    fastestSpeed = fastest

    if let hold = timing.dataHold, try read(Register.version) >= Component.dataHoldVersion {
      try write(Register.dataHold, hold)
    }
    // The controller can free a held data line only when it was built to,
    // which shows in whether the control bit holds, and only a known clock
    // says how long "held" is.
    recoversBus = false
    if let clock = timing.inputClockHertz {
      try write(Register.control, baseControl | Control.busClear | Control.standardSpeed)
      if try read(Register.control) & Control.busClear != 0 {
        recoversBus = true
        let cycles = min(UInt64(clock) * Self.stuckNanoseconds / 1_000_000_000, 0xffff_ffff)
        try write(Register.dataStuckTimeout, UInt32(cycles))
        try write(Register.clockStuckTimeout, UInt32(cycles))
      }
    }
  }

  /// Disables the controller: the state it is left in when nobody uses it.
  public mutating func quiesce() -> Result<Void, DriverError> {
    do throws(DriverError) {
      try disable()
      return .success(())
    } catch { return .failure(error) }
  }

  /// Sets the controller up again after it may have lost power.
  public mutating func restore() -> Result<Void, DriverError> {
    do throws(DriverError) {
      try setUp()
      return .success(())
    } catch { return .failure(error) }
  }

  /// The delivery of an interrupt nobody was waiting for: nothing is in
  /// flight, so every cause is masked and cleared.
  public mutating func quietInterrupt() {
    try? write(Register.interruptMask, 0)
    _ = try? read(Register.clearInterrupts)
  }

  // MARK: A transaction

  private func rate(for target: I2CTarget) throws(DriverError) -> Rate {
    let wanted = min(target.hertz, configuration.timing.busHertz)
    guard let allowed = I2CSpeed(atMost: wanted) else {
      // Below standard mode only an exact rate will do.
      guard let clock = configuration.timing.inputClockHertz,
        let counts = SCLTiming.counts(
          clock: clock, hertz: wanted, speed: .standard, spikeLength: fastSpikeLength)
      else { throw .unsupported("no SCL timing for a bus of \(wanted) Hz") }
      return Rate(speed: .standard, counts: counts, hertz: wanted)
    }
    for speed in I2CSpeed.allCases.reversed() where speed <= allowed {
      guard let counts = classCounts[speed] else { continue }
      // A high-speed transaction starts with its master code at the
      // fast-mode timing. Without exact fast counts a high-speed data
      // phase cannot be admitted, however good its own counts are.
      if speed == .highSpeed, classCounts[.fast] == nil { continue }
      return Rate(speed: speed, counts: counts, hertz: speed.hertz)
    }
    if I2CSpeed(atMost: wanted) == .highSpeed,
      classCounts[.highSpeed] != nil, classCounts[.fast] == nil
    {
      throw .unsupported("no fast-mode timing for the high-speed master code")
    }
    throw .unsupported("no SCL timing for a bus of \(wanted) Hz")
  }

  /// Leaves the controller enabled for `target` at `rate`. Its address and
  /// timing registers take a value only while it is disabled.
  private mutating func select(_ target: I2CTarget, _ rate: Rate) throws(DriverError) {
    let wanted = Selection(target: target, rate: rate)
    guard selection != wanted else { return }
    try disable()
    let speedControl: UInt32
    switch rate.speed {
    case .standard:
      speedControl = Control.standardSpeed
      try write(Register.standardHigh, UInt32(rate.counts.high))
      try write(Register.standardLow, UInt32(rate.counts.low))
    case .fast, .fastPlus:
      speedControl = Control.fastSpeed
      try write(Register.fastHigh, UInt32(rate.counts.high))
      try write(Register.fastLow, UInt32(rate.counts.low))
    case .highSpeed:
      speedControl = Control.highSpeed
      guard let preamble = classCounts[.fast] else {
        throw .unsupported("no fast-mode timing for the high-speed master code")
      }
      // The controller emits the high-speed master code with the fast-mode
      // counts, then uses the high-speed counts after the repeated start.
      try write(Register.fastHigh, UInt32(preamble.high))
      try write(Register.fastLow, UInt32(preamble.low))
      try write(Register.highSpeedHigh, UInt32(rate.counts.high))
      try write(Register.highSpeedLow, UInt32(rate.counts.low))
    }
    try write(
      Register.control,
      baseControl | speedControl | (target.tenBit ? Control.tenBitMaster : 0))
    try write(Register.target, UInt32(target.address) | (target.tenBit ? Target.tenBit : 0))
    try write(Register.enable, Enable.enable)
    _ = try read(Register.clearInterrupts)
    selection = wanted
  }

  /// One transaction, as `I2CDeviceEndpoint.transfer` defines it.
  public mutating func transfer(
    to target: I2CTarget, write bytes: [UInt8], readLength: Int
  ) -> Result<[UInt8], DriverError> {
    guard !bytes.isEmpty || readLength > 0, bytes.count <= I2CLimits.writeBytes,
      readLength >= 0, readLength <= I2CLimits.readBytes
    else { return .failure(.invalidRequest("transaction is empty or too long")) }
    do throws(DriverError) {
      let rate = try rate(for: target)
      try select(target, rate)
      var delivered = false
      let answer: [UInt8]
      do throws(DriverError) {
        answer = try run(bytes, readLength, rate, &delivered)
      } catch {
        finish(&delivered)
        throw error
      }
      finish(&delivered)
      counters.transactions &+= 1
      return .success(answer)
    } catch {
      switch error {
      case .deviceNotResponding, .deviceRemoved, .hardware: break
      default: counters.otherFailures &+= 1
      }
      return .failure(error)
    }
  }

  /// Leaves the controller with nothing to interrupt for, then lets the
  /// kernel unmask.
  private func finish(_ delivered: inout Bool) {
    try? write(Register.interruptMask, 0)
    _ = try? read(Register.clearInterrupts)
    if delivered {
      waiter.interruptHandled()
      delivered = false
    }
  }

  private mutating func run(
    _ bytes: [UInt8], _ readLength: Int, _ rate: Rate, _ delivered: inout Bool
  ) throws(DriverError) -> [UInt8] {
    let total = bytes.count + readLength
    // Nine bits a byte, the address (up to three bytes with a ten-bit
    // read) and the start and stop conditions; twice that, and the time
    // devices may hold the clock.
    let wire = UInt64(total + 4) * 9 * 1_000_000_000 / UInt64(rate.hertz)
    let deadline = waiter.nanoseconds() &+ 2 * wire &+ Self.stretchNanoseconds
    // When polling: about the time half a FIFO takes on the wire.
    let chunk = UInt64(max(min(transmitDepth, receiveDepth) / 2, 1))
    let poll = UInt32(clamping: max(chunk * 9 * 1_000_000 / UInt64(rate.hertz), 20))

    var sent = 0
    var asked = 0
    var answer: [UInt8] = []
    answer.reserveCapacity(readLength)
    var mask: UInt32 = 0

    while true {
      let raw = try read(Register.rawInterrupts)
      if raw & Interrupt.transmitAbort != 0 { throw try aborted() }
      // What has arrived. The controller reads a byte only for a command
      // it was given, so more than was asked for is not a level.
      let level = Int(try read(Register.receiveLevel))
      guard level <= asked - answer.count else {
        selection = nil
        throw .hardware(0, "controller holds bytes nobody asked for")
      }
      for _ in 0..<level {
        answer.append(UInt8(truncatingIfNeeded: try read(Register.dataCommand)))
      }
      if raw & Interrupt.stopDetected != 0 {
        // The stop was seen before the level was read, so everything the
        // transaction read was in that level.
        guard sent + asked == total, answer.count == readLength else {
          selection = nil
          throw .hardware(0, "controller ended the transaction early")
        }
        return answer
      }

      var waitForRoom = false
      if sent + asked < total {
        let held = Int(try read(Register.transmitLevel))
        var space = max(transmitDepth - held, 0)
        // A read command is given only when its byte has a place to land.
        var room = receiveDepth - (asked - answer.count)
        while space > 0, sent + asked < total {
          var command: UInt32
          if sent < bytes.count {
            command = UInt32(bytes[sent])
            sent += 1
          } else {
            guard room > 0 else { break }
            command = Command.read | (asked == 0 && !bytes.isEmpty ? Command.restart : 0)
            asked += 1
            room -= 1
          }
          if sent + asked == total { command |= Command.stop }
          try write(Register.dataCommand, command)
          space -= 1
        }
        waitForRoom = sent == bytes.count && room == 0
      }

      let now = waiter.nanoseconds()
      guard now < deadline else { throw try timedOut() }
      let remaining = UInt32(clamping: (deadline - now + 999) / 1000)
      if configuration.interruptDriven {
        var wanted = Interrupt.transmitAbort | Interrupt.stopDetected
        if sent + asked < total {
          wanted |= waitForRoom ? Interrupt.receiveFull : Interrupt.transmitEmpty
        }
        if wanted != mask {
          try write(Register.interruptMask, wanted)
          mask = wanted
        }
        if delivered {
          waiter.interruptHandled()
          delivered = false
        }
        delivered = waiter.awaitInterrupt(microseconds: remaining)
      } else {
        waiter.pause(microseconds: min(poll, remaining))
      }
    }
  }

  /// The controller gave the transaction up. It has sent the stop itself
  /// and thrown the queued commands away; reading the clear register lets
  /// it take commands again.
  private mutating func aborted() throws(DriverError) -> DriverError {
    let source = try read(Register.abortSource) & Abort.causes
    _ = try read(Register.clearAbort)
    let idle = try settle(Self.settleNanoseconds) { () throws(DriverError) in
      try read(Register.status) & Status.masterActivity == 0
    }
    if source & Abort.dataStuckLow != 0 {
      counters.timeouts &+= 1
      try recoverBus()
      return .deviceNotResponding
    }
    // Whatever was read before the abort belongs to nobody. Disabling
    // empties both FIFOs.
    let leftover = try read(Register.receiveLevel)
    if !idle || leftover != 0 { try disable() }
    if source & Abort.addressNotAcknowledged != 0 {
      counters.addressRefusals &+= 1
      return .deviceNotResponding
    }
    if source & Abort.dataNotAcknowledged != 0 {
      counters.dataRefusals &+= 1
      return .hardware(source, "device stopped acknowledging")
    }
    if source & Abort.arbitrationLost != 0 {
      counters.busLosses &+= 1
      return .hardware(source, "bus was lost to another master")
    }
    counters.otherFailures &+= 1
    return .hardware(source, "controller aborted the transaction")
  }

  /// A device holds the data line low, usually one that was cut off in the
  /// middle of a byte it was sending. The controller clocks it until it
  /// lets go.
  private mutating func recoverBus() throws(DriverError) {
    counters.busRecoveries &+= 1
    try write(Register.enable, Enable.enable | Enable.dataStuckRecovery)
    _ = try settle(Self.settleNanoseconds) { () throws(DriverError) in
      try read(Register.enable) & Enable.dataStuckRecovery == 0
    }
    try disable()
  }

  /// The transaction ran out of time: a device holds the clock, or the
  /// controller is not being clocked. The controller is told to give up
  /// and is disabled; when it cannot even do that, the next transaction
  /// finds out the same way.
  private mutating func timedOut() throws(DriverError) -> DriverError {
    counters.timeouts &+= 1
    try write(Register.interruptMask, 0)
    try write(Register.enable, Enable.enable | Enable.abort)
    _ = try settle(Self.settleNanoseconds) { () throws(DriverError) in
      try read(Register.enable) & Enable.abort == 0
    }
    _ = try read(Register.clearAbort)
    do throws(DriverError) { try disable() } catch .deviceNotResponding {
    } catch { throw error }
    return .deviceNotResponding
  }
}
