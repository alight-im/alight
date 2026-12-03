import Synchronization

/// Where a CPU's performance request is written (Tarwin §26.4 rule 1, the
/// step "caps cluster frequencies"): a field of a register in one of the
/// address spaces firmware describes registers in. The shape is ACPI's
/// Generic Register Descriptor, which `_PCT` and `_CPC` use; a register a
/// devicetree platform gives (a firmware fast channel) is stated the same
/// way. What an address means under functional fixed hardware (a model
/// specific register, a firmware call's register number) is the
/// architecture port's.
public struct PerformanceRegister: Equatable, Sendable {
  public static var systemMemory: UInt8 { 0 }
  public static var systemIO: UInt8 { 1 }
  public static var platformChannel: UInt8 { 0x0a }
  public static var fixedHardware: UInt8 { 0x7f }

  public let space: UInt8
  /// The field's width in bits and its lowest bit in the register.
  public let bitWidth: UInt8
  public let bitOffset: UInt8
  /// The access size code: 0 unstated, 1 byte, 2 word, 3 double word,
  /// 4 quadword.
  public let accessSize: UInt8
  public let address: UInt64

  public init(space: UInt8, bitWidth: UInt8, bitOffset: UInt8, accessSize: UInt8, address: UInt64) {
    self.space = space
    self.bitWidth = bitWidth
    self.bitOffset = bitOffset
    self.accessSize = accessSize
    self.address = address
  }

  /// The field's bits in place. Nil for a field of no width or one that
  /// does not lie inside 64 bits.
  public var fieldMask: UInt64? {
    let width = UInt64(bitWidth)
    let offset = UInt64(bitOffset)
    guard width != 0, width + offset <= 64 else { return nil }
    let low: UInt64 = width == 64 ? .max : (1 << width) - 1
    return low << offset
  }

  /// `old` with the field replaced by `value`. Nil when the register has
  /// no usable field or `value` does not fit it: a request is never
  /// truncated into a different one.
  public func merging(_ value: UInt64, into old: UInt64) -> UInt64? {
    guard let mask = fieldMask else { return nil }
    let offset = UInt64(bitOffset)
    guard value <= mask >> offset else { return nil }
    return old & ~mask | value << offset
  }

  /// How many bytes one access to the register covers: what the access
  /// size states, or with none stated the smallest power of two that holds
  /// the field. Nil for an unknown code or a field the access does not
  /// cover.
  public var accessBytes: Int? {
    guard fieldMask != nil else { return nil }
    let bits = Int(bitWidth) + Int(bitOffset)
    let bytes: Int
    switch accessSize {
    case 0: bytes = bits <= 8 ? 1 : bits <= 16 ? 2 : bits <= 32 ? 4 : 8
    case 1: bytes = 1
    case 2: bytes = 2
    case 3: bytes = 4
    case 4: bytes = 8
    default: return nil
    }
    return bits <= bytes * 8 ? bytes : nil
  }
}

/// The abstract performance scale of collaborative processor performance
/// control (ACPI 6.5 §8.4.6.1) and how it lies against frequency, for
/// turning the operating points the scheduler knows into the levels the
/// hardware is asked for.
public struct CollaborativePerformanceScale: Equatable, Sendable {
  public let lowestPerformance: UInt32
  public let nominalPerformance: UInt32
  public let highestPerformance: UInt32
  /// The frequency at lowest performance; zero when firmware states none,
  /// and then performance is proportional to frequency.
  public let lowestHz: UInt64
  public let nominalHz: UInt64

  /// Nil unless the levels ascend, nominal performance and frequency are
  /// not zero, and a stated lowest frequency lies below the nominal one
  /// with a lowest performance below the nominal one.
  public init?(
    lowestPerformance: UInt32, nominalPerformance: UInt32, highestPerformance: UInt32,
    lowestHz: UInt64, nominalHz: UInt64
  ) {
    guard nominalPerformance != 0, nominalHz != 0, lowestPerformance <= nominalPerformance,
      nominalPerformance <= highestPerformance
    else { return nil }
    if lowestHz != 0 {
      guard lowestHz < nominalHz, lowestPerformance < nominalPerformance else { return nil }
    }
    self.lowestPerformance = lowestPerformance
    self.nominalPerformance = nominalPerformance
    self.highestPerformance = highestPerformance
    self.lowestHz = lowestHz
    self.nominalHz = nominalHz
  }

  /// The level to ask for so the CPU runs at `hz` and no faster: the
  /// conversion of ACPI 6.5 §8.4.6.1.1.7, rounded down. Nil for a
  /// frequency whose level is below the lowest or above the highest the
  /// hardware has.
  public func performance(hz: UInt64) -> UInt32? {
    let level: UInt64
    if lowestHz == 0 {
      let (product, overflow) = hz.multipliedReportingOverflow(by: UInt64(nominalPerformance))
      guard !overflow else { return nil }
      level = product / nominalHz
    } else {
      guard hz >= lowestHz else { return nil }
      let span = UInt64(nominalPerformance - lowestPerformance)
      let (product, overflow) = (hz - lowestHz).multipliedReportingOverflow(by: span)
      guard !overflow else { return nil }
      let (sum, carried) = (product / (nominalHz - lowestHz))
        .addingReportingOverflow(UInt64(lowestPerformance))
      guard !carried else { return nil }
      level = sum
    }
    guard level >= UInt64(max(lowestPerformance, 1)), level <= UInt64(highestPerformance) else {
      return nil
    }
    return UInt32(level)
  }

  /// One control point for each of `frequencies` (ascending, as the
  /// scheduler's operating points are), each changing in
  /// `transitionNanoseconds`. Nil, with `into` in an unspecified state,
  /// when a frequency has no level, two frequencies do not ascend, or
  /// `into` is too small; otherwise the number written.
  public func controlPoints(
    frequencies: UnsafeBufferPointer<UInt64>, transitionNanoseconds: UInt64,
    into points: UnsafeMutableBufferPointer<FrequencyControlPoint>
  ) -> Int? {
    guard frequencies.count <= points.count else { return nil }
    var previous: UInt64 = 0
    for index in frequencies.indices {
      let hz = frequencies[index]
      guard hz > previous, let level = performance(hz: hz) else { return nil }
      previous = hz
      points.initializeElement(
        at: index,
        to: FrequencyControlPoint(
          hz: hz, control: UInt64(level), transitionNanoseconds: transitionNanoseconds))
    }
    return frequencies.count
  }
}

/// One performance register in system memory, mapped: `address` is where
/// the kernel reaches the register's access unit, and `register` says
/// which bits of it are the field.
public struct MappedPerformanceRegister: @unchecked Sendable {
  public let address: UnsafeMutableRawPointer
  public let register: PerformanceRegister

  /// Nil unless the register is in system memory, has a field its access
  /// covers, and `address` is aligned for that access.
  // Invariant: the caller maps `register.accessBytes` bytes of device or
  // shared memory at `address`, writable, for as long as the value or a
  // copy of it is used, and nothing else in the kernel writes them.
  public init?(address: UnsafeMutableRawPointer, register: PerformanceRegister) {
    guard register.space == PerformanceRegister.systemMemory, let bytes = register.accessBytes,
      UInt(bitPattern: address) & UInt(bytes - 1) == 0
    else { return nil }
    self.address = address
    self.register = register
  }

  /// Whether `value` fits the field.
  func admits(_ value: UInt64) -> Bool { register.merging(value, into: 0) != nil }

  /// Put `value` in the field: one load of the access unit when the field
  /// is narrower than it, and one store. Each is a single access of the
  /// register's own width, which is what a device register needs.
  func write(_ value: UInt64) -> Bool {
    guard let bytes = register.accessBytes, let mask = register.fieldMask else { return false }
    let whole: UInt64 = bytes == 8 ? .max : (1 << UInt64(bytes * 8)) - 1
    switch bytes {
    case 1:
      let word = address.assumingMemoryBound(to: Atomic<UInt8>.self)
      let old = mask == whole ? 0 : UInt64(word.pointee.load(ordering: .relaxed))
      guard let new = register.merging(value, into: old) else { return false }
      word.pointee.store(UInt8(truncatingIfNeeded: new), ordering: .relaxed)
    case 2:
      let word = address.assumingMemoryBound(to: Atomic<UInt16>.self)
      let old = mask == whole ? 0 : UInt64(word.pointee.load(ordering: .relaxed))
      guard let new = register.merging(value, into: old) else { return false }
      word.pointee.store(UInt16(truncatingIfNeeded: new), ordering: .relaxed)
    case 4:
      let word = address.assumingMemoryBound(to: Atomic<UInt32>.self)
      let old = mask == whole ? 0 : UInt64(word.pointee.load(ordering: .relaxed))
      guard let new = register.merging(value, into: old) else { return false }
      word.pointee.store(UInt32(truncatingIfNeeded: new), ordering: .relaxed)
    default:
      let word = address.assumingMemoryBound(to: Atomic<UInt64>.self)
      let old = mask == whole ? 0 : word.pointee.load(ordering: .relaxed)
      guard let new = register.merging(value, into: old) else { return false }
      word.pointee.store(new, ordering: .relaxed)
    }
    return true
  }
}

/// The registers one CPU's performance request goes to. Under `_PCT` or a
/// firmware fast channel there is one, `desired`. Under collaborative
/// control there may also be `maximum`, the level the hardware may not
/// exceed whatever it selects by itself; a request writes the same level to
/// both, so a cap holds where the hardware treats the desired level as a
/// hint.
public struct MappedPerformanceTarget: Sendable {
  public let desired: MappedPerformanceRegister?
  public let maximum: MappedPerformanceRegister?

  public init(desired: MappedPerformanceRegister?, maximum: MappedPerformanceRegister? = nil) {
    self.desired = desired
    self.maximum = maximum
  }
}

/// Performance requests through registers in system memory: the desired
/// and maximum performance registers of `_CPC` where firmware puts them in
/// memory, or a firmware fast channel's level word (SCMI performance
/// domains). One target per CPU in caller-pinned memory; CPUs of a domain
/// that shares one register name the same address.
public struct MappedPerformancePort: PerformanceRequestPort, @unchecked Sendable {
  private let targets: UnsafeBufferPointer<MappedPerformanceTarget>

  // Invariant: the caller keeps `targets` allocated and unchanged for as
  // long as the port or a copy of it is used.
  public init(targets: UnsafeBufferPointer<MappedPerformanceTarget>) {
    self.targets = targets
  }

  /// Whether `cpu` has a register a request can be written to.
  public func drives(cpu: Int) -> Bool {
    guard cpu >= 0, cpu < targets.count else { return false }
    return targets[cpu].desired != nil || targets[cpu].maximum != nil
  }

  public func request(_ control: UInt64, cpu: Int) -> Bool {
    guard cpu >= 0, cpu < targets.count else { return false }
    let target = targets[cpu]
    guard target.desired != nil || target.maximum != nil,
      target.desired?.admits(control) ?? true, target.maximum?.admits(control) ?? true
    else { return false }
    // The limit first: lowering takes effect with it, and raising it
    // before the desired level never leaves the desired level above it.
    if let maximum = target.maximum, !maximum.write(control) { return false }
    if let desired = target.desired, !desired.write(control) { return false }
    return true
  }
}
