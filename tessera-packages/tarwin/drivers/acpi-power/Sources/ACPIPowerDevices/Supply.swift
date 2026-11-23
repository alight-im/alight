// What the machine's power sources amount to together: the figures the
// power service publishes as `PowerInfo` (LibTessera.md section 18.1), from
// the readings of every battery and adapter. Pure arithmetic.

public struct PowerSupplySummary: Equatable, Sendable {
  /// Charge held by all batteries, of what they hold when full; nil when
  /// the machine has no battery that says.
  public let batteryPercent: UInt32?
  public let state: BatteryChargeState
  /// A battery is at the level where state must be saved now.
  public let critical: Bool
  /// External power is connected; nil when nothing says either way.
  public let externalPower: Bool?
  public let secondsToEmpty: UInt64?
  public let secondsToFull: UInt64?
  /// Power leaving the batteries; zero while none discharges.
  public let drawMilliwatts: UInt64?

  public init(batteries: [BatteryReading], chargers: [ChargerReading]) {
    let present = batteries.filter(\.present)
    critical = present.contains(where: \.critical)

    // Weighted by capacity where every battery gives its energy, so a
    // small battery does not count as much as a large one.
    var held: UInt64 = 0
    var capacity: UInt64 = 0
    var percents: UInt64 = 0
    var weighted = !present.isEmpty
    var counted = 0
    for battery in present {
      if let percent = battery.percent {
        percents += UInt64(percent)
        counted += 1
      }
      if let remaining = battery.remainingMilliwattHours,
        let full = battery.fullMilliwattHours ?? battery.designMilliwattHours, full > 0
      {
        held += min(remaining, full)
        capacity += full
      } else {
        weighted = false
      }
    }
    if weighted, capacity > 0 {
      batteryPercent = UInt32((held * 100 + capacity / 2) / capacity)
    } else if counted > 0, counted == present.count {
      batteryPercent = UInt32(percents / UInt64(counted))
    } else {
      batteryPercent = nil
    }

    let states = present.map(\.state)
    if states.contains(.discharging) {
      state = .discharging
    } else if states.contains(.charging) {
      state = .charging
    } else if !states.isEmpty, states.allSatisfy({ $0 == .full }) {
      state = .full
    } else if states.contains(.notCharging) || states.contains(.full) {
      state = .notCharging
    } else {
      state = .unknown
    }

    if chargers.contains(where: { $0.online == true }) {
      externalPower = true
    } else if !chargers.isEmpty, chargers.allSatisfy({ $0.online == false }) {
      externalPower = false
    } else if chargers.isEmpty, state == .charging {
      // Nothing describes the adapter, and a battery is being charged.
      externalPower = true
    } else {
      externalPower = nil
    }

    // Batteries drain one after another or together; either way the
    // machine runs until the last is empty, and charges until the last is
    // full.
    func longest(_ time: (BatteryReading) -> UInt64?) -> UInt64? {
      present.compactMap(time).max()
    }
    secondsToEmpty = state == .discharging ? longest(\.secondsToEmpty) : nil
    secondsToFull = state == .charging ? longest(\.secondsToFull) : nil

    let draining = present.filter { $0.state == .discharging }
    if draining.contains(where: { $0.milliwatts == nil }) {
      drawMilliwatts = nil
    } else {
      drawMilliwatts = draining.reduce(0) { $0 + ($1.milliwatts ?? 0) }
    }
  }
}
