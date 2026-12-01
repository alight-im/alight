/// Trusted platform description of one accelerator's device-local aperture.
/// The device and CPU windows use the same physical-address coordinates. The
/// CPU window is the resizable-BAR portion and must be a subrange of the
/// device aperture. Driver input never supplies these limits.
public struct GpuMemoryAperture: Equatable {
  public let deviceBase: UInt64, deviceBytes: UInt64
  public let cpuBase: UInt64, cpuBytes: UInt64, pageBytes: UInt64

  public init?(
    deviceBase: UInt64, deviceBytes: UInt64, cpuBase: UInt64 = 0, cpuBytes: UInt64 = 0,
    pageBytes: UInt64
  ) {
    guard pageBytes != 0, (pageBytes & (pageBytes - 1)) == 0,
      deviceBase % pageBytes == 0, deviceBytes != 0, deviceBytes % pageBytes == 0,
      deviceBytes - 1 <= UInt64.max - deviceBase
    else { return nil }
    if cpuBytes != 0 {
      guard cpuBase % pageBytes == 0, cpuBytes % pageBytes == 0,
        cpuBase >= deviceBase, cpuBase - deviceBase <= deviceBytes,
        cpuBytes <= deviceBytes - (cpuBase - deviceBase)
      else { return nil }
    }
    self.deviceBase = deviceBase
    self.deviceBytes = deviceBytes
    self.cpuBase = cpuBase
    self.cpuBytes = cpuBytes
    self.pageBytes = pageBytes
  }

  public func containsDevice(base: UInt64, bytes: UInt64) -> Bool {
    bytes != 0 && base % pageBytes == 0 && bytes % pageBytes == 0 && base >= deviceBase
      && base - deviceBase <= deviceBytes && bytes <= deviceBytes - (base - deviceBase)
  }

  public func containsCpu(base: UInt64, bytes: UInt64) -> Bool {
    cpuBytes != 0 && containsDevice(base: base, bytes: bytes) && base >= cpuBase
      && base - cpuBase <= cpuBytes && bytes <= cpuBytes - (base - cpuBase)
  }
}

public struct DeviceMemoryRecord: Equatable {
  public var base: UInt64, bytes: UInt64, cpuVisible: Bool

  public init() {
    base = 0
    bytes = 0
    cpuVisible = false
  }
}

/// Validator for the physical memory objects a driver creates over one BAR
/// aperture. Fixed storage belongs to the device slot. The table accepts only
/// aligned, bounded, non-overlapping ranges; a CPU-visible object must also
/// fit in the resizable-BAR window. Registrations are serialized by the slot
/// lock and disappear wholesale with that slot.
public struct DeviceMemoryTable: ~Copyable {
  public let aperture: GpuMemoryAperture
  private let records: UnsafeMutableBufferPointer<DeviceMemoryRecord>
  public private(set) var count: Int = 0

  public init?(storage: UnsafeMutableBufferPointer<DeviceMemoryRecord>, aperture: GpuMemoryAperture) {
    guard !storage.isEmpty else { return nil }
    for record in storage where record != DeviceMemoryRecord() { return nil }
    self.records = storage
    self.aperture = aperture
  }

  public func contains(base: UInt64, bytes: UInt64) -> Bool {
    guard let position = lowerBound(base), position < count else { return false }
    return records[position].base == base && records[position].bytes == bytes
  }

  public mutating func register(base: UInt64, bytes: UInt64, cpuVisible: Bool) -> Bool {
    guard count < records.count, aperture.containsDevice(base: base, bytes: bytes),
      !cpuVisible || aperture.containsCpu(base: base, bytes: bytes),
      let position = lowerBound(base)
    else { return false }
    if position < count, overlaps(records[position].base, records[position].bytes, base, bytes) {
      return false
    }
    if position != 0,
      overlaps(records[position - 1].base, records[position - 1].bytes, base, bytes)
    {
      return false
    }
    var index = count
    while index > position {
      records[index] = records[index - 1]
      index -= 1
    }
    records[position].base = base
    records[position].bytes = bytes
    records[position].cpuVisible = cpuVisible
    count += 1
    return true
  }

  /// Exact removal by the physical memory object's terminal destruction
  /// path. Partial or resized driver descriptions never match.
  public mutating func unregister(base: UInt64, bytes: UInt64) -> Bool {
    guard let position = lowerBound(base), position < count,
      records[position].base == base, records[position].bytes == bytes
    else { return false }
    var index = position
    while index + 1 < count {
      records[index] = records[index + 1]
      index += 1
    }
    records[count - 1] = DeviceMemoryRecord()
    count -= 1
    return true
  }

  private func lowerBound(_ base: UInt64) -> Int? {
    if count > records.count { return nil }
    var low = 0, high = count
    while low < high {
      let middle = low + (high - low) / 2
      if records[middle].base < base { low = middle + 1 } else { high = middle }
    }
    return low
  }

  private func overlaps(_ firstBase: UInt64, _ firstBytes: UInt64, _ secondBase: UInt64,
    _ secondBytes: UInt64
  ) -> Bool {
    // Compare half-open ranges by distance rather than end addition: an
    // aperture may legitimately end at the top of the physical address space.
    if firstBase <= secondBase { return secondBase - firstBase < firstBytes }
    return firstBase - secondBase < secondBytes
  }
}
