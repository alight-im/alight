// Smart Battery command samples as the content of the `Battery` and
// `Charger` families.
//
// The Smart Battery specifications already give the operating state,
// capacity unit and decimal scaling. This translation keeps those units in
// their native form for ratios and converts them for the family's uniform
// energy, power and current fields only where the specification defines the
// conversion. Arithmetic that cannot be represented exactly is unknown, not
// clamped into a plausible measurement.

import EmbeddedController

/// Floors `value * multiplier / divisor` with the full-width product as
/// the intermediate. Nil means the final integer result cannot fit UInt64.
private func multipliedQuotient(_ value: UInt64, _ multiplier: UInt64, _ divisor: UInt64) -> UInt64? {
  precondition(divisor != 0)
  let product = value.multipliedFullWidth(by: multiplier)
  // dividingFullWidth requires the quotient to fit 64 bits. A high half at
  // least the divisor is exactly the overflow precondition.
  guard product.high < divisor else { return nil }
  return divisor.dividingFullWidth((high: product.high, low: product.low)).quotient
}

/// `numerator / denominator` as a half-up percentage, capped at 100. The
/// full-width product keeps large but representable Smart Battery scaling
/// exact; values at or above the denominator cap before any rounding.
private func cappedPercent(numerator: UInt64, denominator: UInt64) -> UInt64? {
  guard denominator != 0 else { return nil }
  if numerator >= denominator { return 100 }
  let product = numerator.multipliedFullWidth(by: 100)
  var high = product.high
  let low = product.low.addingReportingOverflow(denominator / 2)
  if low.overflow { high += 1 }
  let quotient = denominator.dividingFullWidth((high: high, low: low.partialValue)).quotient
  return min(100, quotient)
}

/// Milliwatt-hours represented by a charge capacity at `millivolts`. The
/// decomposition is exact integer floor arithmetic, matching the control-
/// method battery conversion while admitting Smart Battery's wider scaled
/// words.
private func energyFromCharge(_ milliampereHours: UInt64, millivolts: UInt64) -> UInt64? {
  if milliampereHours == 0 { return 0 }
  guard millivolts != 0 else { return nil }
  return multipliedQuotient(milliampereHours, millivolts, 1000)
}

/// Seconds represented by a capacity and rate in the same unit, rounded
/// down exactly as integer division rounds the control-method battery
/// calculation.
private func seconds(capacity: UInt64, rate: UInt64) -> UInt64? {
  guard rate != 0 else { return nil }
  return multipliedQuotient(capacity, 3600, rate)
}

/// Seconds represented by a raw power-mode capacity count and the raw
/// current and voltage words. With capacity in ten-milliwatt-hour units and
/// current and voltage in their decimal-scaled units, the common current /
/// capacity scale cancels and the exact hour ratio is
/// `capacity * 10 / (current * voltage / 1000)`. The numerator therefore
/// has the factor 36,000,000 for seconds. The denominator is formed at full
/// width because the voltage scale can make it wider than UInt64 even though
/// every raw word is only sixteen bits.
private func powerModeSeconds(
  capacity: UInt16, current: UInt16, voltage: UInt16, voltageScale: SmartBatteryDecimalScale
) -> UInt64? {
  guard current != 0, voltage != 0 else { return nil }
  // Both raw words are at most UInt16.max, so this product cannot overflow
  // before the decimal voltage scale is applied.
  let unscaled = UInt64(current) * UInt64(voltage)
  let denominator = unscaled.multipliedFullWidth(by: voltageScale.multiplier)
  let numerator = UInt64(capacity) * 36_000_000
  // The numerator itself always fits UInt64 for a UInt16 capacity count. A
  // denominator wider than UInt64 is therefore certainly larger than it and
  // the exact integer floor is zero; otherwise divide the low half normally.
  guard denominator.high == 0 else { return 0 }
  guard denominator.low != 0 else { return nil }
  return numerator / denominator.low
}

extension ChargerReading {
  /// A smart charger's AC-presence bit as the `Charger` family online
  /// reading. Charging levels, regulation faults and battery presence are
  /// charger-operation evidence, but this family reading has no fields for
  /// them and they do not alter the exact meaning of AC presence.
  public init(smartBatteryChargerStatus status: SmartBatteryChargerStatus) {
    self.init(online: status.acPowerPresent)
  }
}

extension BatteryReading {
  /// One present smart battery's identity and present-state samples as a
  /// `Battery` family reading.
  ///
  /// Smart Battery's mode bit decides whether capacities are charge or
  /// energy. Charge capacities are converted to energy at the battery's
  /// design voltage so the family sees the same stable units as a control-
  /// method battery. Power and current use the measured present voltage;
  /// neither falls back to design voltage because a smart battery's voltage
  /// command is itself present-state evidence. Time ratios cancel the common
  /// capacity/current decimal scale before conversion; power mode applies
  /// measured voltage rationally and rounds once to whole seconds.
  public init(
    smartBatteryIdentity identity: SmartBatteryIdentitySample,
    state smartState: SmartBatteryStateSample
  ) {
    present = true
    critical = smartState.status.terminateDischarge
    // Smart Battery battery-status evidence has no charge-limiting bit.
    // False is the family reading's neutral value, as it is for an unknown
    // control-method battery, not evidence that limiting is absent.
    chargeLimiting = false
    cycleCount = UInt32(identity.cycleCount)

    if smartState.status.fullyCharged {
      state = .full
    } else if smartState.status.discharging {
      state = .discharging
    } else {
      state = .charging
    }

    percent = smartState.relativeStateOfCharge <= 100
      ? UInt32(smartState.relativeStateOfCharge) : nil

    let remainingNative = identity.scaledCapacity(smartState.remainingCapacity)
    let fullNative = identity.scaledCapacity(identity.fullChargeCapacity)
    let designNative = identity.scaledCapacity(identity.designCapacity)

    // Full and design capacity carry the same mode-selected unit and
    // decimal scale, so their health ratio is exact before either scaling
    // multiplication. This keeps the ratio representable even when the
    // scaled capacities themselves cannot fit the family's UInt64 energy
    // fields.
    healthPercent = cappedPercent(
      numerator: UInt64(identity.fullChargeCapacity),
      denominator: UInt64(identity.designCapacity)
    ).map(UInt32.init)

    let designMillivolts64 = identity.scaledVoltage(identity.designVoltage)
    func energy(_ scaledCapacity: UInt64?) -> UInt64? {
      guard let scaledCapacity else { return nil }
      if identity.mode.capacityInPowerUnits { return scaledCapacity }
      guard let designMillivolts64 else { return nil }
      return energyFromCharge(scaledCapacity, millivolts: designMillivolts64)
    }

    remainingMilliwattHours = energy(remainingNative)
    fullMilliwattHours = energy(fullNative)
    designMilliwattHours = energy(designNative)

    let presentMillivolts64 = identity.scaledVoltage(smartState.voltage)
    if let presentMillivolts64, presentMillivolts64 <= UInt64(UInt32.max) {
      millivolts = UInt32(presentMillivolts64)
    } else {
      millivolts = nil
    }

    milliamperes = identity.scaledCurrentMagnitude(smartState.currentMagnitude)
    if let milliamperes, let presentMillivolts64, presentMillivolts64 != 0 {
      milliwatts = multipliedQuotient(milliamperes, presentMillivolts64, 1000)
    } else {
      milliwatts = nil
    }

    // Capacity and rate units cancel. In charge mode the common decimal
    // current/capacity scale cancels exactly as well, so the raw words give
    // the same ratio even when their scaled representations overflow the
    // family's measurement fields. Power mode makes the same cancellation
    // before applying the voltage conversion; neither time depends on
    // whether the display measurement fits a family field.
    if identity.mode.capacityInPowerUnits {
      if state == .discharging {
        secondsToEmpty = powerModeSeconds(
          capacity: smartState.remainingCapacity, current: smartState.currentMagnitude,
          voltage: smartState.voltage, voltageScale: identity.voltageScale)
      } else {
        secondsToEmpty = nil
      }
      if state == .charging {
        secondsToFull = powerModeSeconds(
          capacity: identity.fullChargeCapacity > smartState.remainingCapacity
            ? identity.fullChargeCapacity - smartState.remainingCapacity : 0,
          current: smartState.currentMagnitude, voltage: smartState.voltage,
          voltageScale: identity.voltageScale)
      } else {
        secondsToFull = nil
      }
    } else {
      let rawRate = UInt64(smartState.currentMagnitude)
      if state == .discharging {
        secondsToEmpty = seconds(
          capacity: UInt64(smartState.remainingCapacity), rate: rawRate)
      } else {
        secondsToEmpty = nil
      }
      if state == .charging {
        let rawRemaining = UInt64(smartState.remainingCapacity)
        let rawFull = UInt64(identity.fullChargeCapacity)
        secondsToFull = seconds(
          capacity: rawFull > rawRemaining ? rawFull - rawRemaining : 0,
          rate: rawRate)
      } else {
        secondsToFull = nil
      }
    }
  }
}
