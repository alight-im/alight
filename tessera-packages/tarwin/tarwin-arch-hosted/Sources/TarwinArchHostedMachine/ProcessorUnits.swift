import KCore

extension HostedExtendedUnit {
  /// The longest vector the hosted unit can have, in bits; zero for a unit
  /// whose state has one size.
  public var maximumVectorBits: UInt16 {
    switch self {
    case .sve: return 256
    case .sme: return 1024
    case .amx: return 0
    }
  }

  /// Size of the unit's register state in 64-bit words at a vector length:
  /// thirty-two vectors for SVE, a square array for SME. `wordCount` is
  /// the size at the longest.
  public func wordCount(vectorBits: UInt16) -> Int {
    let words = Int(vectorBits) / 64
    switch self {
    case .sve: return 32 * words
    case .sme: return words * words
    case .amx: return wordCount
    }
  }
}

/// The lazy vector units one CPU has (section 5.1, "used when present"),
/// and how long its vectors are. The cores of a heterogeneous machine
/// differ in both, and a feature counts as present only when every core
/// has it: `common(with:)` is that intersection, which the kernel takes
/// over the CPUs it brings up and then offers on each of them.
public struct HostedProcessorUnits: Equatable, Sendable {
  /// `HostedExtendedUnit.bit` of each unit the CPU has.
  public let units: UInt8
  /// The CPU's vector length for SVE and SME, in bits; zero without the unit.
  public let sveBits: UInt16
  public let smeBits: UInt16

  /// Every unit at its longest vector.
  public static var full: HostedProcessorUnits {
    HostedProcessorUnits(
      units: HostedExtendedUnit.allCases.reduce(0) { $0 | $1.bit },
      sveBits: HostedExtendedUnit.sve.maximumVectorBits,
      smeBits: HostedExtendedUnit.sme.maximumVectorBits)
  }

  /// No lazy unit at all.
  public static var none: HostedProcessorUnits { HostedProcessorUnits(units: 0, sveBits: 0, smeBits: 0) }

  private init(units: UInt8, sveBits: UInt16, smeBits: UInt16) {
    self.units = units
    self.sveBits = sveBits
    self.smeBits = smeBits
  }

  /// The units in `units`, with SVE and SME vectors of the given lengths.
  /// Nil for a length that is not a multiple of 128 bits between 128 and
  /// the unit's longest; the length of a unit that is not among `units`
  /// is ignored.
  public init?(units: [HostedExtendedUnit], sveBits: UInt16 = 0, smeBits: UInt16 = 0) {
    let mask = units.reduce(UInt8(0)) { $0 | $1.bit }
    func valid(_ bits: UInt16, _ unit: HostedExtendedUnit) -> Bool {
      mask & unit.bit == 0 || (bits >= 128 && bits % 128 == 0 && bits <= unit.maximumVectorBits)
    }
    guard valid(sveBits, .sve), valid(smeBits, .sme) else { return nil }
    self.init(
      units: mask, sveBits: mask & HostedExtendedUnit.sve.bit != 0 ? sveBits : 0,
      smeBits: mask & HostedExtendedUnit.sme.bit != 0 ? smeBits : 0)
  }

  public func has(_ unit: HostedExtendedUnit) -> Bool { units & unit.bit != 0 }

  /// The vector length of a unit, in bits; zero for a unit the CPU lacks
  /// or one without a vector length.
  public func vectorBits(of unit: HostedExtendedUnit) -> UInt16 {
    switch unit {
    case .sve: return sveBits
    case .sme: return smeBits
    case .amx: return 0
    }
  }

  /// What both CPUs have: the units of both, at the shorter vector.
  public func common(with other: HostedProcessorUnits) -> HostedProcessorUnits {
    HostedProcessorUnits(
      units: units & other.units, sveBits: min(sveBits, other.sveBits),
      smeBits: min(smeBits, other.smeBits))
  }

  /// Whether a CPU with these units can do everything one with `other`
  /// can: it has each of its units, with vectors at least as long.
  public func covers(_ other: HostedProcessorUnits) -> Bool {
    other.units & ~units == 0 && other.sveBits <= sveBits && other.smeBits <= smeBits
  }

  /// Whether a thread that has used `used` at the lengths in `bits`
  /// (indexed by unit) can be loaded.
  func holds(units used: UInt8, bits: [UInt16]) -> Bool {
    guard used & ~units == 0 else { return false }
    for unit in HostedExtendedUnit.allCases where used & unit.bit != 0 {
      if bits[Int(unit.rawValue)] > vectorBits(of: unit) { return false }
    }
    return true
  }
}

extension HostedMachine {
  /// Says which lazy vector units `cpus` have, as the cores of one cluster
  /// of a heterogeneous machine do. It is what the hardware is, so it can
  /// only be said of CPUs that are offline: false, changing nothing, when
  /// one of them is online or outside the machine. A CPU never described
  /// has every unit at its longest vector.
  @discardableResult
  public func installProcessorUnits(_ units: HostedProcessorUnits, cpus range: Range<Int>) -> Bool {
    guard range.lowerBound >= 0, range.upperBound <= cpuCount else { return false }
    // Held together, in index order, so no CPU of the range comes online
    // between the check and the change.
    for index in range { cpus[index].monitor.lock() }
    defer { for index in range { cpus[index].monitor.unlock() } }
    for index in range where cpus[index].online { return false }
    for index in range { cpus[index].processorUnits = units }
    return true
  }

  /// The units the calling CPU has, as its identification registers say:
  /// a CPU can only be asked about itself. Nil off the machine.
  public var processorUnits: HostedProcessorUnits? { current()?.frames.hardwareUnits }

  /// The units the calling CPU lets user code use. A CPU comes online
  /// offering everything it has.
  public var offeredExtendedUnits: HostedProcessorUnits? { current()?.frames.offeredUnits }

  /// Sets what the calling CPU lets user code use: a unit outside it is an
  /// undefined instruction there, and a first use gets vectors of the
  /// offered length. This is the control a kernel sets on every CPU to
  /// what all of them have. False, changing nothing, off the machine, for
  /// more than the CPU has, or while a thread's frame is loaded.
  @discardableResult
  public func offerExtendedUnits(_ units: HostedProcessorUnits) -> Bool {
    guard let cpu = current(), cpu.frames.loaded == nil, cpu.frames.hardwareUnits.covers(units)
    else { return false }
    cpu.frames.offeredUnits = units
    return true
  }

  /// Uses of a unit the calling CPU does not offer: each was an undefined
  /// instruction.
  public var undefinedExtendedUnitUseCount: UInt64 { current()?.frames.undefinedUnitUses ?? 0 }

  /// The vector length a thread has a unit at, in bits; nil when the
  /// thread has no frame or has not used the unit.
  public func vectorBits(of unit: HostedExtendedUnit, thread: UInt64) -> UInt16? {
    frameTable.monitor.withLock {
      guard let frame = frameTable.frames[thread], frame.usedUnits & unit.bit != 0 else { return nil }
      return frame.unitBits[Int(unit.rawValue)]
    }
  }
}
