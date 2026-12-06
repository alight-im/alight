// SCL timing. The controller counts its input clock: SCL stays high for the
// high count and low for the low count (each plus a few cycles of the
// controller's own). Which counts give a legal bus depends on the input
// clock's rate, which only firmware knows.

import I2CBus

/// The high and low counts of one speed class.
public struct DesignWareSCLCounts: Equatable, Sendable {
  public let high: UInt16
  public let low: UInt16
  public init(high: UInt16, low: UInt16) {
    self.high = high
    self.low = low
  }
}

/// What firmware says about a controller's clock and timing.
public struct DesignWareI2CTiming: Equatable, Sendable {
  /// The rate of the controller's input clock: the `clocks` of a device
  /// tree node, or a fact of the chip.
  public var inputClockHertz: UInt32?
  /// Counts firmware gives outright (the `SSCN`, `FMCN`, `FPCN` and `HSCN`
  /// objects of an ACPI device). They win over counts computed from the
  /// clock. High-speed counts are evidence only together with the
  /// controller's own high-speed capability: they never enable a mode the
  /// hardware parameters say is absent.
  public var counts: [I2CSpeed: DesignWareSCLCounts]
  /// The data hold register's value, when firmware gives one.
  public var dataHold: UInt32?
  /// The fastest the bus may run: a device tree's `clock-frequency`, or the
  /// slowest device firmware puts on the bus.
  public var busHertz: UInt32

  public init(
    inputClockHertz: UInt32? = nil, counts: [I2CSpeed: DesignWareSCLCounts] = [:],
    dataHold: UInt32? = nil, busHertz: UInt32 = I2CSpeed.fast.hertz
  ) {
    self.inputClockHertz = inputClockHertz
    self.counts = counts
    self.dataHold = dataHold
    self.busHertz = busHertz
  }
}

extension I2CSpeed {
  /// The shortest SCL high and low periods of the class, in nanoseconds
  /// (the I2C specification's tHIGH and tLOW).
  var minimumHighNanoseconds: UInt64 {
    switch self {
    case .standard: 4000
    case .fast: 600
    case .fastPlus: 260
    case .highSpeed: 60
    }
  }
  var minimumLowNanoseconds: UInt64 {
    switch self {
    case .standard: 4700
    case .fast: 1300
    case .fastPlus: 500
    case .highSpeed: 160
    }
  }
}

enum SCLTiming {
  /// Counts for a bus of at most `hertz`, in the class `speed`, from an
  /// input clock of `clock` hertz. Both periods are at least the class's
  /// minimum, and a whole cycle is at least `1 / hertz`: the low period
  /// takes what the minimums leave. `spikeLength` is the controller's spike
  /// filter, which sets its smallest counts. Nil when a count does not fit
  /// its 16-bit register.
  static func counts(
    clock: UInt32, hertz: UInt32, speed: I2CSpeed, spikeLength: UInt32
  ) -> DesignWareSCLCounts? {
    guard clock > 0, hertz > 0 else { return nil }
    func cycles(_ nanoseconds: UInt64) -> UInt64 {
      (UInt64(clock) * nanoseconds + 999_999_999) / 1_000_000_000
    }
    let spike = UInt64(spikeLength)
    let high = max(cycles(speed.minimumHighNanoseconds), spike + 5)
    // The low period is the count and one cycle.
    var low = max(cycles(speed.minimumLowNanoseconds), spike + 8) - 1
    let period = (UInt64(clock) + UInt64(hertz) - 1) / UInt64(hertz)
    if high + low + 1 < period { low = period - high - 1 }
    guard high <= 0xffff, low <= 0xffff else { return nil }
    return DesignWareSCLCounts(high: UInt16(high), low: UInt16(low))
  }
}
