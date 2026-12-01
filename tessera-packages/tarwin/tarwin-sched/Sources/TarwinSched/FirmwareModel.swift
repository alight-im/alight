/// Firmware source of one CPU's maximum capacity evidence. ACPI systems use
/// CPPC performance values; device-tree systems use capacity-per-frequency
/// properties and the CPU's maximum operating frequency.
public enum CPUFirmwareCapacitySource: UInt8, Equatable, Sendable {
  case acpiCPPC
  case deviceTree
  /// Work capacity already in invariant platform units, without a
  /// frequency conversion or a separate sustainable rating.
  case invariantCapacity
}

/// A 192-bit unsigned integer in little-endian 64-bit limbs. Dynamic-power
/// evidence is a product of several firmware integers; exact wide arithmetic
/// avoids floating point and machine-dependent intermediate scales.
private struct FirmwareWideValue: Equatable {
  var high: UInt64 = 0
  var middle: UInt64 = 0
  var low: UInt64 = 0

  @_semantics("tarwin.context.any")
  init() {}

  @_semantics("tarwin.context.any")
  init(_ value: UInt64) { low = value }
}

@_semantics("tarwin.context.any")
private func compareWide(_ a: FirmwareWideValue, _ b: FirmwareWideValue) -> Int {
  if a.high != b.high { return a.high < b.high ? -1 : 1 }
  if a.middle != b.middle { return a.middle < b.middle ? -1 : 1 }
  if a.low != b.low { return a.low < b.low ? -1 : 1 }
  return 0
}

/// Multiply a 192-bit value by a 64-bit integer, failing if the product does
/// not fit 192 bits. Each limb multiplication is the standard base-2^64
/// carry recurrence; compiler-runtime multiplication beyond UInt64 is never
/// required.
@_semantics("tarwin.context.any")
private func wideMultiplied(
  _ value: FirmwareWideValue, by multiplier: UInt64
) -> FirmwareWideValue? {
  var result = FirmwareWideValue()
  var carry: UInt64 = 0
  @_semantics("tarwin.context.any")
  func limb(_ x: UInt64) -> UInt64? {
    let product = x.multipliedFullWidth(by: multiplier)
    let (sum, carried) = product.low.addingReportingOverflow(carry)
    let (nextCarry, overflow) = product.high.addingReportingOverflow(carried ? 1 : 0)
    guard !overflow else { return nil }
    carry = nextCarry
    return sum
  }
  guard let low = limb(value.low), let middle = limb(value.middle),
    let high = limb(value.high), carry == 0
  else { return nil }
  result.low = low
  result.middle = middle
  result.high = high
  return result
}

/// Reconstruct the 32-bit floor quotient of a 192-bit division. The caller's
/// output representation is UInt32, so a larger true quotient is already
/// unrepresentable; the saturating reconstruction is exact in every case that
/// can succeed and fails closed in the rest. Thirty-two native-width multiply
/// and compare steps replace a full bit-by-bit long division in boot firmware
/// conversion.
@_semantics("tarwin.context.any")
private func wideQuotientAtMostUInt32(
  dividend: FirmwareWideValue, divisor: FirmwareWideValue
) -> (quotient: UInt32, exact: Bool)? {
  guard compareWide(divisor, FirmwareWideValue()) != 0 else { return nil }
  var quotient = UInt64(0)
  var bit = UInt64(1) << 31
  while bit != 0 {
    let candidate = quotient | bit
    if let product = wideMultiplied(divisor, by: candidate),
      compareWide(product, dividend) <= 0
    { quotient = candidate }
    bit >>= 1
  }
  guard let exactProduct = wideMultiplied(divisor, by: quotient) else { return nil }
  return (UInt32(quotient), compareWide(exactProduct, dividend) == 0)
}

/// Exact floor of `performance * 1e9 / maximum`, where the result is known
/// to be at most one billion. Reconstructing the 30 quotient bits avoids a
/// full 192-bit long division for every CPU; each candidate multiplication is
/// one native UInt64 full-width multiply and the running time stays linear in
/// the machine's CPU count with a small constant.
@_semantics("tarwin.context.any")
private func scaledCapacityPpb(_ performance: UInt64, maximum: UInt64) -> UInt32? {
  guard maximum != 0, performance <= maximum else { return nil }
  let numerator = performance.multipliedFullWidth(by: 1_000_000_000)
  var quotient: UInt64 = 0
  var bit = UInt64(1) << 29
  while bit != 0 {
    let candidate = quotient | bit
    let product = maximum.multipliedFullWidth(by: candidate)
    if product.high < numerator.high
      || (product.high == numerator.high && product.low <= numerator.low)
    { quotient = candidate }
    bit >>= 1
  }
  return UInt32(quotient)
}

/// Capacity evidence decoded from firmware for one logical CPU. CPPC nominal
/// performance must not exceed highest performance. Device-tree evidence is
/// the exact product of `capacity-dmips-mhz` and the CPU's maximum OPP
/// frequency; it has no separate nominal rating.
public struct CPUFirmwareCapacity: Equatable, Sendable {
  public let source: CPUFirmwareCapacitySource
  fileprivate let maximumPerformance: UInt64
  fileprivate let nominalPerformance: UInt64

  @_semantics("tarwin.context.any")
  private init(
    source: CPUFirmwareCapacitySource,
    maximumPerformance: UInt64,
    nominalPerformance: UInt64
  ) {
    self.source = source
    self.maximumPerformance = maximumPerformance
    self.nominalPerformance = nominalPerformance
  }

  @_semantics("tarwin.context.any")
  public static func acpiCPPC(highestPerformance: UInt32, nominalPerformance: UInt32) -> Self? {
    guard highestPerformance != 0, nominalPerformance != 0,
      nominalPerformance <= highestPerformance
    else { return nil }
    return Self(
      source: .acpiCPPC, maximumPerformance: UInt64(highestPerformance),
      nominalPerformance: UInt64(nominalPerformance))
  }

  /// `capacityDmipsMHz` is the device-tree per-frequency capacity property;
  /// `maximumFrequencyHz` is the maximum operating frequency used by the
  /// binding to turn it into invariant work capacity. Zero in either input is
  /// contradictory firmware and rejects the evidence.
  @_semantics("tarwin.context.any")
  public static func deviceTreeCapacity(
    capacityDmipsMHz: UInt32, maximumFrequencyHz: UInt64
  ) -> Self? {
    guard capacityDmipsMHz != 0, maximumFrequencyHz != 0 else { return nil }
    let capacity = UInt64(capacityDmipsMHz).multipliedFullWidth(by: maximumFrequencyHz)
    // A product above UInt64 is far outside every representable CPU frequency
    // and capacity scale; reject it rather than truncating the evidence.
    guard capacity.high == 0 else { return nil }
    return Self(
      source: .deviceTree, maximumPerformance: capacity.low, nominalPerformance: capacity.low)
  }

  /// Capacity already measured as invariant work per unit time. The value
  /// is both the maximum and the nominal evidence: a platform that uses
  /// this form has no separate sustainable rating to distinguish.
  @_semantics("tarwin.context.any")
  public static func invariantCapacity(_ capacity: UInt32) -> Self? {
    guard capacity != 0 else { return nil }
    return Self(
      source: .invariantCapacity, maximumPerformance: UInt64(capacity),
      nominalPerformance: UInt64(capacity))
  }
}

/// Normalized capacity of one CPU. `capacityPpb` is parts per billion of the
/// fastest maximum-performance CPU in the machine; `nominalCapacityPpb` is
/// the same conversion of the firmware's sustainable/nominal rating when one
/// exists. Ratios are rounded down: placement may under-use a fraction of a
/// quantized unit, but must never believe a CPU is faster than it is.
public struct CPUCapacityModel: Equatable, Sendable {
  public internal(set) var capacityPpb: UInt32 = 0
  public internal(set) var nominalCapacityPpb: UInt32 = 0

  @_semantics("tarwin.context.any")
  public init() {}
}

/// One firmware power/performance operating state. `performance` is the
/// decoder's per-CPU work unit (ACPI processor-table performance or the
/// device-tree energy model's performance value); only ratios within one CPU
/// are meaningful. `frequencyHz` is the real operating frequency used for the
/// thermal ceiling. `powerMicrowatts` is total CPU power at that state.
public struct CPUFirmwarePowerState: Equatable, Sendable {
  public let performance: UInt32
  public let frequencyHz: UInt64
  public let powerMicrowatts: UInt32

  @_semantics("tarwin.context.any")
  public init?(performance: UInt32, frequencyHz: UInt64, powerMicrowatts: UInt32) {
    guard performance != 0, frequencyHz != 0, powerMicrowatts != 0 else { return nil }
    self.performance = performance
    self.frequencyHz = frequencyHz
    self.powerMicrowatts = powerMicrowatts
  }

  /// Build a state from the device-tree dynamic power model. The coefficient
  /// is in µW/MHz/V², voltage in microvolts and frequency in hertz. Power is
  /// the exact rational `coefficient * V² * f`, rounded upward so the kernel
  /// never understates consumption; unrepresentable power rejects the state.
  @_semantics("tarwin.context.any")
  public static func deviceTreeDynamicPower(
    performance: UInt32, frequencyHz: UInt64, voltageMicrovolts: UInt32,
    dynamicPowerCoefficient: UInt32
  ) -> Self? {
    guard let power = deviceTreeDynamicPowerMicrowatts(
      dynamicPowerCoefficient: dynamicPowerCoefficient,
      voltageMicrovolts: voltageMicrovolts, frequencyHz: frequencyHz)
    else { return nil }
    return Self(
      performance: performance, frequencyHz: frequencyHz, powerMicrowatts: power)
  }
}

/// Exact device-tree dynamic power in microwatts, rounded upward. In the
/// binding's units the rational value is
/// `coefficient * voltageMicrovolts^2 * frequencyHz / 10^18`.
@_semantics("tarwin.context.any")
public func deviceTreeDynamicPowerMicrowatts(
  dynamicPowerCoefficient: UInt32, voltageMicrovolts: UInt32, frequencyHz: UInt64
) -> UInt32? {
  guard dynamicPowerCoefficient != 0, voltageMicrovolts != 0, frequencyHz != 0
  else { return nil }

  // 10^18 = 2^18 * 5^18. Cancel those factors into coefficient, voltage
  // (used twice) and frequency before multiplication. Round firmware values
  // usually cancel the denominator completely, while exactness is preserved
  // for awkward values because every division is exact.
  var coefficient = UInt64(dynamicPowerCoefficient)
  let voltage = UInt64(voltageMicrovolts)
  var frequency = frequencyHz
  var remainingTwos = 18
  var remainingFives = 18
  @_semantics("tarwin.context.any")
  func consumeFactors(_ value: inout UInt64) {
    while remainingTwos != 0, value % 2 == 0 {
      value /= 2
      remainingTwos -= 1
    }
    while remainingFives != 0, value % 5 == 0 {
      value /= 5
      remainingFives -= 1
    }
  }
  consumeFactors(&coefficient)
  // The voltage factor occurs twice because the model uses V². Each
  // occurrence must offer its factors independently; consuming the already
  // reduced first copy twice would miss factors available to the second.
  var voltageFirst = voltage
  var voltageSecond = voltage
  consumeFactors(&voltageFirst)
  consumeFactors(&voltageSecond)
  consumeFactors(&frequency)

  var denominator = UInt64(1)
  for _ in 0..<remainingTwos { denominator *= 2 }
  for _ in 0..<remainingFives { denominator *= 5 }

  let voltageSquared = voltageFirst.multipliedFullWidth(by: voltageSecond)
  // Each voltage factor has only its original 32 significant bits before
  // cancellation, so their product fits UInt64 exactly.
  guard voltageSquared.high == 0 else { return nil }
  var product = FirmwareWideValue()
  product.low = voltageSquared.low
  guard let withCoefficient = wideMultiplied(product, by: coefficient),
    let numerator = wideMultiplied(withCoefficient, by: frequency)
  else { return nil }

  if denominator == 1 {
    guard numerator.high == 0, numerator.middle == 0,
      numerator.low != 0, numerator.low <= UInt64(UInt32.max)
    else { return nil }
    return UInt32(numerator.low)
  }
  guard let divided = wideQuotientAtMostUInt32(
    dividend: numerator, divisor: FirmwareWideValue(denominator))
  else { return nil }
  if divided.exact {
    guard divided.quotient != 0 else { return nil }
    return divided.quotient
  }
  guard divided.quotient < UInt32.max else { return nil }
  return divided.quotient + 1
}

/// Static energy summary of one CPU. `energyMicrowattsPerReferenceCPU` is
/// the least power needed to sustain one machine-reference CPU's worth of
/// work across the CPU's valid states, and `efficientCapacityPpb` is the
/// machine-reference capacity of that state. The maximum capacity remains
/// `capacityPpb`.
public struct CPUStaticEnergyModel: Equatable, Sendable {
  public let capacityPpb: UInt32
  public let efficientCapacityPpb: UInt32
  public let energyMicrowattsPerReferenceCPU: UInt32

  @_semantics("tarwin.context.any")
  public init(
    capacityPpb: UInt32, efficientCapacityPpb: UInt32,
    energyMicrowattsPerReferenceCPU: UInt32
  ) {
    self.capacityPpb = capacityPpb
    self.efficientCapacityPpb = efficientCapacityPpb
    self.energyMicrowattsPerReferenceCPU = energyMicrowattsPerReferenceCPU
  }
}

/// Build the machine-wide normalized capacity model from decoded firmware
/// properties. ACPI and device-tree evidence have incompatible units, so a
/// mixed machine is contradictory firmware and fails closed rather than
/// inventing a conversion. Failure writes nothing. Building is a linear
/// boot-time operation in the number of CPUs.
// Invariant: `inputs` is checked non-empty before element zero is read; other
// elements are reached by iteration or by the buffer's own indices, and
// `outputs.count >= inputs.count` is checked before any output is written.
@_semantics("tarwin.context.any")
public func buildCPUCapacityModels(
  _ inputs: UnsafeBufferPointer<CPUFirmwareCapacity>,
  into outputs: UnsafeMutableBufferPointer<CPUCapacityModel>
) -> Bool {
  guard !inputs.isEmpty, outputs.count >= inputs.count else { return false }
  let source = unsafe inputs[0].source
  for unsafe input in unsafe inputs where input.source != source { return false }
  var maximum = UInt64(0)
  for unsafe input in unsafe inputs { maximum = max(maximum, input.maximumPerformance) }
  guard maximum != 0 else { return false }

  // Validate every quantization before writing the first output. A tiny CPU
  // whose capacity rounds to zero cannot participate in demand placement.
  for unsafe input in unsafe inputs {
    guard let capacity = scaledCapacityPpb(input.maximumPerformance, maximum: maximum),
      let nominal = scaledCapacityPpb(input.nominalPerformance, maximum: maximum),
      capacity != 0, nominal != 0
    else { return false }
  }
  for index in inputs.indices {
    let input = unsafe inputs[index]
    guard let capacity = scaledCapacityPpb(input.maximumPerformance, maximum: maximum),
      let nominal = scaledCapacityPpb(input.nominalPerformance, maximum: maximum)
    else { return false }
    unsafe outputs[index].capacityPpb = capacity
    unsafe outputs[index].nominalCapacityPpb = nominal
  }
  return true
}

private struct FirmwareOperatingPoint {
  let point: FrequencyPoint
  let machineReferenceCapacityPpb: UInt32
}

@_semantics("tarwin.context.any")
private func firmwareFrequencyPoint(
  _ state: CPUFirmwarePowerState, cpuCapacityPpb: UInt32, maximumPerformance: UInt32
) -> FirmwareOperatingPoint? {
  // Both products fit UInt64 because every factor is a UInt32. Frequency
  // capacity is a fraction of this frequency domain's maximum, matching the
  // governor's ppb demand scale; the machine-reference capacity is retained
  // only long enough to price energy per unit of invariant work.
  let performance = UInt64(state.performance)
  let maximum = UInt64(maximumPerformance)
  let domainCapacity = performance * 1_000_000_000 / maximum
  let machineCapacity = UInt64(cpuCapacityPpb) * performance / maximum
  guard domainCapacity != 0, domainCapacity <= 1_000_000_000,
    machineCapacity != 0, machineCapacity <= 1_000_000_000
  else { return nil }
  // Energy per reference work is power divided by capacity as a fraction of
  // the machine-reference CPU. Round the integer cost upward so the model
  // never understates the energy of a candidate state.
  let numerator = UInt64(state.powerMicrowatts) * 1_000_000_000
  let energy = numerator / machineCapacity + (numerator % machineCapacity == 0 ? 0 : 1)
  guard energy <= UInt64(UInt32.max) else { return nil }
  return FirmwareOperatingPoint(
    point: FrequencyPoint(
      hz: state.frequencyHz, capacity: UInt32(domainCapacity), energy: UInt32(energy)),
    machineReferenceCapacityPpb: UInt32(machineCapacity))
}

// Invariant: Both indices are inside `states`: `i` comes from its `indices`
// and `j` is bounded by its count.
@_semantics("tarwin.context.any")
private func validFirmwarePowerStates(
  _ states: UnsafeBufferPointer<CPUFirmwarePowerState>
) -> UInt32? {
  guard !states.isEmpty else { return nil }
  var maximum = UInt32(0)
  for i in states.indices {
    maximum = unsafe max(maximum, states[i].performance)
    for j in (i + 1)..<states.count {
      if unsafe states[i].performance == states[j].performance
        || states[i].frequencyHz == states[j].frequencyHz
      { return nil }
    }
  }
  return maximum == 0 ? nil : maximum
}

/// Convert one CPU's firmware power/performance states into scheduler
/// frequency points. Capacity is the fraction of the CPU's maximum operating
/// performance in parts per billion, the scale consumed by the frequency
/// governor. Energy is power per machine-reference CPU of throughput, using
/// the CPU capacity model for heterogeneity. Duplicate performance or
/// frequency values are contradictory firmware and reject the whole model.
/// Failure writes nothing; successful output occupies the first
/// `states.count` elements in the firmware's order. This is a boot-time
/// conversion, not a wake-path scan.
// Invariant: `states` is read by iteration and by its own indices, and
// `outputs.count >= states.count` is checked before any output is written.
@_semantics("tarwin.context.any")
public func buildCPUFrequencyModel(
  cpuCapacityPpb: UInt32,
  states: UnsafeBufferPointer<CPUFirmwarePowerState>,
  into outputs: UnsafeMutableBufferPointer<FrequencyPoint>
) -> Bool {
  guard cpuCapacityPpb != 0, outputs.count >= states.count,
    let maximumPerformance = unsafe validFirmwarePowerStates(states)
  else { return false }
  for unsafe state in unsafe states {
    guard firmwareFrequencyPoint(
      state, cpuCapacityPpb: cpuCapacityPpb, maximumPerformance: maximumPerformance) != nil
    else { return false }
  }
  for index in states.indices {
    guard let point = unsafe firmwareFrequencyPoint(
      states[index], cpuCapacityPpb: cpuCapacityPpb, maximumPerformance: maximumPerformance)
    else { return false }
    unsafe outputs[index] = point.point
  }
  return true
}

/// Summarize the CPU's best energy efficiency for machine-wide placement.
/// Ties choose the higher-capacity state; remaining ties choose the lower
/// frequency, matching selectFrequency's stable least-energy preference.
// Invariant: `states` is read only by iteration over the buffer.
@_semantics("tarwin.context.any")
public func buildCPUStaticEnergyModel(
  cpuCapacityPpb: UInt32,
  states: UnsafeBufferPointer<CPUFirmwarePowerState>
) -> CPUStaticEnergyModel? {
  guard cpuCapacityPpb != 0,
    let maximumPerformance = unsafe validFirmwarePowerStates(states)
  else { return nil }
  var best: FirmwareOperatingPoint?
  for unsafe state in unsafe states {
    guard let point = firmwareFrequencyPoint(
      state, cpuCapacityPpb: cpuCapacityPpb, maximumPerformance: maximumPerformance)
    else { return nil }
    if let old = best {
      if point.point.energy < old.point.energy
        || (point.point.energy == old.point.energy
          && point.machineReferenceCapacityPpb > old.machineReferenceCapacityPpb)
        || (point.point.energy == old.point.energy
          && point.machineReferenceCapacityPpb == old.machineReferenceCapacityPpb
          && point.point.hz < old.point.hz)
      { best = point }
    } else {
      best = point
    }
  }
  guard let result = best else { return nil }
  return CPUStaticEnergyModel(
    capacityPpb: cpuCapacityPpb,
    efficientCapacityPpb: result.machineReferenceCapacityPpb,
    energyMicrowattsPerReferenceCPU: result.point.energy)
}
