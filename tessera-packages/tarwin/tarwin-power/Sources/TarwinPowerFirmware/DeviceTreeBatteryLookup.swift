import KCore
import TarwinBoot

// Exact lookup arithmetic over the battery binding's voltage/capacity and
// temperature/resistance tables. The decoder preserves the immutable cells;
// these operations are the interpolation the binding says the tables are
// for. They do not compensate a terminal voltage for load or charging
// current, choose the battery temperature sensor, or convert the resulting
// percentage into energy: those measurements and power-page policy remain
// machine composition.

// Linear interpolation with the integer division semantics of the fixed
// point power-supply helper: exact endpoints, otherwise truncation toward
// zero. Coordinates here originate in 32-bit firmware cells, so the product
// of a coordinate difference and an endpoint difference is at most
// (2^32 - 1)^2 and fits exactly in UInt64. Keeping sign outside that exact
// magnitude division gives full-cell-range arithmetic without a 128-bit
// integer runtime operation in embedded code.
private func batteryInterpolate(
  x0: Int64, y0: Int64, x1: Int64, y1: Int64, x: Int64
) -> Int64 {
  if y0 == y1 || x == x0 { return y0 }
  if x1 == x0 || x == x1 { return y1 }
  let dy = y1 - y0
  let dx = x1 - x0
  let dxPositive = dx < 0 ? -dx : dx
  let xDistance = x - x0
  let xMagnitude = xDistance < 0 ? -xDistance : xDistance
  let dyMagnitude = dy < 0 ? -dy : dy
  let quotient = UInt64(dyMagnitude) * UInt64(xMagnitude) / UInt64(dxPositive)
  let signedQuotient = Int64(quotient)
  let negative = (dy < 0) != (dx < 0)
  return y0 + (negative ? -signedQuotient : signedQuotient)
}

extension DeviceTreeBatteryOcvTable {
  /// Whether the exact table is strictly descending in open-circuit
  /// voltage, the ordering the capacity lookup requires. Equal voltages are
  /// ambiguous evidence rather than one interpolation segment.
  public func voltagesAreStrictlyDescending<Tree: ByteSource>(_ tree: Tree) -> Bool {
    guard pairs > 1 else { return pairs == 1 }
    var previous = pair(tree, at: 0)
    var index: UInt32 = 1
    while index < pairs {
      guard let current = pair(tree, at: index), let last = previous,
        last.microvolt > current.microvolt
      else { return false }
      previous = current
      index += 1
    }
    return true
  }

  /// Look up capacity for an open-circuit voltage in this exact table.
  ///
  /// The table must be strictly descending in voltage. Voltages above the
  /// first row report that row's capacity and voltages below the last row
  /// report the last row's capacity; between rows the result is integer
  /// linear interpolation truncated toward zero, matching the power-supply
  /// fixed-point interpolation arithmetic. Nil means the table is not a
  /// usable descending lookup table. The result is exact table evidence, not
  /// state-of-charge policy: composition decides when a terminal voltage is
  /// sufficiently close to open-circuit voltage and how temperature selects
  /// the table.
  public func capacityPercent<Tree: ByteSource>(
    forOpenCircuitMicrovolt voltage: UInt32, in tree: Tree
  ) -> UInt32? {
    guard pairs != 0, voltagesAreStrictlyDescending(tree),
      let first = pair(tree, at: 0), let last = pair(tree, at: pairs - 1)
    else { return nil }
    if voltage >= first.microvolt { return first.capacityPercent }
    if voltage <= last.microvolt { return last.capacityPercent }
    guard pairs > 1 else { return first.capacityPercent }

    var lowerIndex: UInt32 = 1
    while lowerIndex < pairs {
      guard let lower = pair(tree, at: lowerIndex) else { return nil }
      if voltage > lower.microvolt {
        guard let upper = pair(tree, at: lowerIndex - 1) else { return nil }
        let interpolated = batteryInterpolate(
          x0: Int64(lower.microvolt), y0: Int64(lower.capacityPercent),
          x1: Int64(upper.microvolt), y1: Int64(upper.capacityPercent),
          x: Int64(voltage))
        return UInt32(truncatingIfNeeded: interpolated)
      }
      lowerIndex += 1
    }
    return last.capacityPercent
  }
}

extension DeviceTreeBattery {
  /// Whether the exact resistance table is strictly descending in signed
  /// Celsius temperature, the ordering the resistance lookup requires.
  public func resistanceTemperaturesAreStrictlyDescending<Tree: ByteSource>(
    _ tree: Tree
  ) -> Bool {
    guard resistanceTemperaturePairs > 1 else { return resistanceTemperaturePairs == 1 }
    var previous = resistanceTemperaturePair(tree, at: 0)
    var index: UInt32 = 1
    while index < resistanceTemperaturePairs {
      guard let current = resistanceTemperaturePair(tree, at: index), let last = previous,
        last.celsius > current.celsius
      else { return false }
      previous = current
      index += 1
    }
    return true
  }

  /// Look up the internal-resistance percentage at `celsius`.
  ///
  /// The resistance table must be strictly descending in temperature.
  /// Temperatures outside the table clamp to the nearest endpoint exactly as
  /// the open-circuit-voltage lookup does, and interior results use the same
  /// truncating integer linear interpolation. Nil means the table is absent
  /// or is not a usable descending lookup table. Applying the percentage to
  /// `factoryInternalResistanceMicroohms`, including its rounding and range
  /// policy, remains composition because the binding states the lookup but
  /// no system-wide compensation policy.
  public func resistancePercent<Tree: ByteSource>(
    atCelsius celsius: Int32, in tree: Tree
  ) -> UInt32? {
    guard resistanceTemperaturePairs != 0, resistanceTemperaturesAreStrictlyDescending(tree),
      let first = resistanceTemperaturePair(tree, at: 0),
      let last = resistanceTemperaturePair(tree, at: resistanceTemperaturePairs - 1)
    else { return nil }
    if celsius >= first.celsius { return first.resistancePercent }
    if celsius <= last.celsius { return last.resistancePercent }
    guard resistanceTemperaturePairs > 1 else { return first.resistancePercent }

    var lowerIndex: UInt32 = 1
    while lowerIndex < resistanceTemperaturePairs {
      guard let lower = resistanceTemperaturePair(tree, at: lowerIndex) else { return nil }
      if celsius > lower.celsius {
        guard let upper = resistanceTemperaturePair(tree, at: lowerIndex - 1) else { return nil }
        let interpolated = batteryInterpolate(
          x0: Int64(lower.celsius), y0: Int64(lower.resistancePercent),
          x1: Int64(upper.celsius), y1: Int64(upper.resistancePercent),
          x: Int64(celsius))
        return UInt32(truncatingIfNeeded: interpolated)
      }
      lowerIndex += 1
    }
    return last.resistancePercent
  }

  /// Select the capacity table whose published Celsius entry is nearest to
  /// `celsius`. `tables` is the decoder's machine-wide flattened output; the
  /// battery row jumps directly to its first table and follows the exact
  /// same-node chain, so the operation never scans unrelated batteries. Rows
  /// carrying a different node identity or an index outside the validated
  /// selector end the chain rather than being trusted; an exact distance tie
  /// selects the first candidate in firmware row order. Nil means the battery
  /// has no Celsius selector, its chain is not present and exact, or no
  /// candidate belongs to it.
  public func nearestOcvTable<Tree: ByteSource>(
    atCelsius celsius: Int32,
    tables: UnsafeBufferPointer<DeviceTreeBatteryOcvTable>, in tree: Tree
  ) -> DeviceTreeBatteryOcvTable? {
    guard ocvCapacityCelsiusOffset != nil, firstOcvTable != UInt32.max else { return nil }
    var rowIndex = firstOcvTable
    var remaining = ocvTableCount
    var best: DeviceTreeBatteryOcvTable?
    var bestDistance = Int64.max
    while remaining != 0 {
      guard rowIndex != UInt32.max, Int(rowIndex) < tables.count else { return nil }
      let table = tables[Int(rowIndex)]
      guard table.batteryNameOffset == nodeNameOffset,
        table.batteryNameLength == nodeNameLength,
        table.index < ocvCapacityCelsiusCount
      else { return nil }
      if let tableCelsius = ocvCapacityCelsius(tree, at: table.index) {
        let difference = Int64(tableCelsius) - Int64(celsius)
        let distance = difference < 0 ? -difference : difference
        if distance < bestDistance {
          bestDistance = distance
          best = table
        }
      }
      rowIndex = table.nextOcvTable
      remaining -= 1
    }
    guard rowIndex == UInt32.max else { return nil }
    return best
  }

  /// Select the nearest-temperature capacity table from the battery's
  /// candidate rows and interpolate `voltage` through it. This is the exact
  /// composition of `nearestOcvTable` and `capacityPercent`; either a missing
  /// temperature association or a table that is not strictly descending in
  /// voltage is no answer rather than estimated evidence.
  public func capacityPercent<Tree: ByteSource>(
    atOpenCircuitMicrovolt voltage: UInt32, celsius: Int32,
    tables: UnsafeBufferPointer<DeviceTreeBatteryOcvTable>, in tree: Tree
  ) -> UInt32? {
    guard let table = nearestOcvTable(atCelsius: celsius, tables: tables, in: tree)
    else { return nil }
    return table.capacityPercent(forOpenCircuitMicrovolt: voltage, in: tree)
  }

  /// Select the exact voltage-drop-rate table for `index` in the battery's
  /// same-node chain.
  ///
  /// The binding defines `volt-drop-N-microvolt` as the table measured at
  /// `volt-drop-temperatures-millicelsius` entry N and with entries
  /// corresponding one-for-one to `volt-drop-soc-bp`. This operation validates
  /// those exact associations and follows only the battery's own chain; it
  /// deliberately does not interpolate temperatures or implement a vendor's
  /// correction arithmetic, neither of which the binding defines. Nil means
  /// the selector entry, chain or exact cardinality correspondence is absent.
  public func voltageDropTable<Tree: ByteSource>(
    atTableIndex index: UInt32,
    tables: UnsafeBufferPointer<DeviceTreeBatteryVoltageDropTable>, in tree: Tree
  ) -> DeviceTreeBatteryVoltageDropTable? {
    guard voltageDropTemperatureMillicelsius(tree, at: index) != nil,
      firstVoltageDropTable != UInt32.max
    else { return nil }
    var rowIndex = firstVoltageDropTable
    var remaining = voltageDropTableCount
    var found: DeviceTreeBatteryVoltageDropTable?
    while remaining != 0 {
      guard rowIndex != UInt32.max, Int(rowIndex) < tables.count else { return nil }
      let table = tables[Int(rowIndex)]
      guard table.batteryNameOffset == nodeNameOffset,
        table.batteryNameLength == nodeNameLength,
        table.entries == voltageDropSocCount
      else { return nil }
      if table.index == index {
        guard found == nil else { return nil }
        found = table
      }
      rowIndex = table.nextVoltageDropTable
      remaining -= 1
    }
    guard rowIndex == UInt32.max else { return nil }
    return found
  }
}
