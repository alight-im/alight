// DMA geometry and retirement for the provider's user-space composition.
//
// These are value rules only. The trusted platform object behind
// `AdrenoPlatform` owns the Memory objects, pins, IOMMU domain and slot
// revocation; nothing here reaches a kernel registry or device object.

/// Device address intervals use a base and length, never a wrapping end.
public struct DeviceRange: Equatable, Sendable {
  public let base: UInt64
  public let length: UInt64

  public func valid() -> Bool {
    if length == 0 { return false }
    return length - 1 <= 0xffff_ffff_ffff_ffff - base
  }

  public func contains(_ child: DeviceRange) -> Bool {
    if !valid() || !child.valid() || child.base < base { return false }
    let offset = child.base - base
    return offset < length && child.length <= length - offset
  }

  public func overlaps(_ other: DeviceRange) -> Bool {
    if !valid() || !other.valid() { return false }
    if base <= other.base { return other.base - base < length }
    return base - other.base < other.length
  }

  public init(base: UInt64, length: UInt64) {
    self.base = base
    self.length = length
  }
}

public func deviceAligned(_ value: UInt64, _ alignment: UInt64) -> Bool {
  if alignment == 0 { return false }
  let mask = alignment - 1
  return (alignment & mask) == 0 && (value & mask) == 0
}

public enum DmaAccess: Equatable, Sendable {
  case deviceRead
  case deviceWrite
  case both
}

public struct DmaSpan: Equatable, Sendable {
  public let offset: UInt64
  public let bytes: UInt64
  public let access: DmaAccess

  public init(offset: UInt64, bytes: UInt64, access: DmaAccess) {
    self.offset = offset
    self.bytes = bytes
    self.access = access
  }
}

public enum DmaAddress: Equatable, Sendable {
  case unavailable
  case selected(UInt64)
}

/// Chooses one aligned address in `aperture` without biasing the tail of
/// the random word's rejection space. Retrying with another random word is
/// the caller's policy; overlap with any occupied range makes the candidate
/// unavailable rather than moving it.
func chooseDmaAddress(
  _ aperture: DeviceRange, _ bytes: UInt64, _ pageSize: UInt64, _ randomWord: UInt64,
  _ occupied: [DeviceRange]
) -> DmaAddress {
  chooseDmaAddress(aperture, bytes, pageSize, randomWord, occupied.count) { occupied[$0] }
}

func chooseDmaAddress(
  _ aperture: DeviceRange, _ bytes: UInt64, _ pageSize: UInt64, _ randomWord: UInt64,
  _ count: Int, _ occupied: (Int) -> DeviceRange
) -> DmaAddress {
  if !aperture.valid() || bytes == 0 || bytes > aperture.length { return .unavailable }
  if !deviceAligned(aperture.base, pageSize) || !deviceAligned(bytes, pageSize) {
    return .unavailable
  }
  let last = (aperture.length - bytes) / pageSize
  // last cannot be UInt64.max: bytes consumes at least one page.
  let choices = last + 1
  // Drop the biased tail rather than favor low IOVAs.
  let excess = (UInt64(0) &- choices) % choices
  if randomWord < excess { return .unavailable }
  let address = aperture.base + (randomWord % choices) * pageSize
  let candidate = DeviceRange(base: address, length: bytes)
  for i in 0..<count {
    let range = occupied(i)
    if !range.valid() || range.overlaps(candidate) { return .unavailable }
  }
  return .selected(address)
}

// Trusted composition supplies synchronous IOMMU operations. A timeout
// leaves both pages and address quarantined. No driver callback can free them.
public enum DmaRetirePhase: Equatable, Sendable {
  case mapped
  case detached
  case ioFlushed
  case deviceFlushed
  case writesDrained
  case released
}

public struct DmaRetirement: Equatable, Sendable {
  public let domain: UInt64
  public let pin: UInt64
  public let base: UInt64
  public let bytes: UInt64
  public internal(set) var phase: DmaRetirePhase

  public mutating func retire(
    _ detach: (UInt64, UInt64, UInt64) -> Bool, _ invalidateIo: (UInt64, UInt64, UInt64) -> Bool,
    _ invalidateAtcs: (UInt64, UInt64, UInt64) -> Bool,
    _ drainWrites: (UInt64, UInt64, UInt64) -> Bool, _ releasePin: (UInt64) -> Bool
  ) -> Bool {
    if phase == .mapped {
      if !detach(domain, base, bytes) { return false }
      phase = .detached
    }
    if phase == .detached {
      if !invalidateIo(domain, base, bytes) { return false }
      phase = .ioFlushed
    }
    if phase == .ioFlushed {
      if !invalidateAtcs(domain, base, bytes) { return false }
      phase = .deviceFlushed
    }
    if phase == .deviceFlushed {
      guard drainWrites(domain, base, bytes) else { return false }
      phase = .writesDrained
    }
    if phase == .writesDrained {
      guard releasePin(pin) else { return false }
      phase = .released
    }
    return phase == .released
  }

  public init(domain: UInt64, pin: UInt64, base: UInt64, bytes: UInt64, phase: DmaRetirePhase) {
    self.domain = domain
    self.pin = pin
    self.base = base
    self.bytes = bytes
    self.phase = phase
  }
}
