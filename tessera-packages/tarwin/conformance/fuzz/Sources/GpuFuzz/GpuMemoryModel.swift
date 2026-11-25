import TarwinGPU

/// The harness's own account of the GPU memory state of one process: which
/// ranges of the reservation region are held, which objects the device
/// aperture has, which allocations are charged and bound, and which
/// translations a GPU address space holds. Every rule here is written from
/// Tarwin.md sections 13.9, 22.1 and Appendix A.2 and from the contract each
/// operation documents; none of it asks the package.
struct GpuMemoryModel {
  // Appendix A.2, written out rather than read from the package.
  static let regionLow: UInt64 = 1 << 46
  static let regionHigh: UInt64 = (1 << 47) - (1 << 36)
  static let positions: UInt64 = 1 << 24

  struct Range: Equatable {
    var base: UInt64
    var bytes: UInt64
  }

  struct DeviceObject {
    var base: UInt64
    var bytes: UInt64
    var cpuVisible: Bool
    var allocation: Int?
    var cpuMappings = 0
  }

  enum Charge { case fresh, charged, retired }

  struct Allocation {
    let id: UInt64
    let bytes: UInt64
    let deviceLocal: Bool
    var charge: Charge
    var boundBase: UInt64?
  }

  struct Translation {
    var value: GpuTranslation
    var allocation: Int
  }

  let page: UInt64
  let granule: UInt64
  let spaceBase: UInt64
  let spaceBytes: UInt64
  let sharedVirtual: Bool
  let spaceDevice: UInt64
  let tableDevice: UInt64
  let translationRoom: Int
  let reservationRoom: Int
  let deviceRoom: Int
  let apertureBase: UInt64
  let apertureBytes: UInt64
  let cpuBase: UInt64
  let cpuBytes: UInt64

  var reservations: [Range] = []
  var released: [GpuAddressReservation] = []
  var objects: [DeviceObject] = []
  var allocations: [Allocation] = []
  var translations: [Translation] = []
  var disconnected = false

  // MARK: Reservations

  /// The distance between drawn positions for a reservation of `bytes`: all
  /// 2^24 positions, a granule multiple apart, each with room for `bytes`
  /// below the end of the region. nil when they cannot be a granule apart.
  func step(bytes: UInt64) -> UInt64? {
    let size = Self.regionHigh - Self.regionLow
    guard bytes != 0, bytes <= size else { return nil }
    let widest = (size - bytes) / (Self.positions - 1)
    guard widest >= granule else { return nil }
    return widest - widest % granule
  }

  /// Free ranges of the region, ascending.
  func freeRanges() -> [(low: UInt64, high: UInt64)] {
    var out: [(low: UInt64, high: UInt64)] = []
    var cursor = Self.regionLow
    for held in reservations.sorted(by: { $0.base < $1.base }) {
      if held.base > cursor { out.append((cursor, held.base)) }
      cursor = held.base + held.bytes
    }
    if cursor < Self.regionHigh { out.append((cursor, Self.regionHigh)) }
    return out
  }

  /// Section 13.9: the first free range at or above the drawn position and,
  /// when nothing is free from there to the end of the region, the first
  /// free range of the region.
  func placement(bytes: UInt64, from start: UInt64) -> UInt64? {
    let free = freeRanges()
    for range in free where range.high > start {
      let low = max(range.low, start)
      if range.high - low >= bytes { return low }
    }
    for range in free where range.high - range.low >= bytes { return range.low }
    return nil
  }

  enum Reserve: Equatable {
    case refused(String)
    case placed(UInt64)
  }

  func reserve(bytes: UInt64, word: UInt64) -> Reserve {
    guard bytes != 0 else { return .refused("empty") }
    guard bytes % granule == 0 else { return .refused("unaligned") }
    guard let step = step(bytes: bytes) else { return .refused("entropy") }
    guard reservations.count < reservationRoom else { return .refused("full") }
    let start = Self.regionLow + (word & (Self.positions - 1)) * step
    guard let base = placement(bytes: bytes, from: start) else { return .refused("no-room") }
    return .placed(base)
  }

  // MARK: Ranges

  static func overlap(_ a: UInt64, _ aBytes: UInt64, _ b: UInt64, _ bBytes: UInt64) -> Bool {
    // Both ranges are nonempty and do not wrap.
    a <= b ? b - a < aBytes : a - b < bBytes
  }

  static func inside(
    _ address: UInt64, _ bytes: UInt64, base: UInt64, size: UInt64, page: UInt64
  ) -> String? {
    if bytes == 0 { return "empty" }
    if address % page != 0 || bytes % page != 0 { return "unaligned" }
    if address < base || address - base > size || bytes > size - (address - base) {
      return "outside"
    }
    return nil
  }

  /// Why a translation of `[address, address + bytes)` cannot enter the
  /// space, or nil.
  func insertion(_ address: UInt64, _ bytes: UInt64) -> String? {
    if disconnected { return "disconnected" }
    if let reason = Self.inside(address, bytes, base: spaceBase, size: spaceBytes, page: page) {
      return reason
    }
    if translations.contains(where: {
      Self.overlap($0.value.gpuAddress, $0.value.bytes, address, bytes)
    }) {
      return "overlap"
    }
    if translations.count >= translationRoom { return "full" }
    return nil
  }

  /// Why `[offset, offset + bytes)` is not a range of a charged allocation.
  func allocationRange(_ index: Int, offset: UInt64, bytes: UInt64) -> String? {
    let allocation = allocations[index]
    if allocation.charge != .charged { return "uncharged" }
    if offset > allocation.bytes || bytes > allocation.bytes - offset { return "beyond-allocation" }
    return nil
  }

  /// The translation that covers every byte of `[address, address + bytes)`.
  func covering(_ address: UInt64, _ bytes: UInt64) -> Translation? {
    guard bytes != 0 else { return nil }
    return translations.first {
      address >= $0.value.gpuAddress && bytes <= $0.value.bytes
        && address - $0.value.gpuAddress <= $0.value.bytes - bytes
    }
  }

  func exact(_ address: UInt64, _ bytes: UInt64) -> Int? {
    translations.firstIndex { $0.value.gpuAddress == address && $0.value.bytes == bytes }
  }

  // MARK: Device memory

  func object(at base: UInt64) -> Int? { objects.firstIndex { $0.base == base } }

  func registration(base: UInt64, bytes: UInt64, cpuVisible: Bool) -> String? {
    if let reason = Self.inside(
      base, bytes, base: apertureBase, size: apertureBytes, page: page)
    {
      return reason
    }
    if cpuVisible,
      base < cpuBase || base - cpuBase > cpuBytes || bytes > cpuBytes - (base - cpuBase)
    {
      return "outside-cpu-window"
    }
    if objects.contains(where: { Self.overlap($0.base, $0.bytes, base, bytes) }) {
      return "overlap"
    }
    if objects.count >= deviceRoom { return "full" }
    return nil
  }

  /// Whether allocation `index` is bound to the registered object
  /// `(base, bytes)` of this device's aperture.
  func bound(_ index: Int, base: UInt64, bytes: UInt64) -> Bool {
    guard allocations[index].boundBase == base, allocations[index].bytes == bytes,
      let at = object(at: base)
    else { return false }
    return objects[at].bytes == bytes && objects[at].allocation == index
  }

  func references(_ index: Int) -> Bool {
    translations.contains { $0.allocation == index }
  }
}

/// How the bytes of an input name addresses and lengths: in half pages, so
/// misaligned values are as near as aligned ones, around both ends of a
/// range, with the values arithmetic most often gets wrong.
struct GpuSelectors {
  let page: UInt64

  func address(_ selector: UInt8, base: UInt64, size: UInt64) -> UInt64 {
    let half = Int64(page / 2)
    if selector < 0xe0 {
      return base &+ UInt64(bitPattern: (Int64(selector) - 8) * half)
    }
    if selector < 0xf8 {
      return base &+ size &+ UInt64(bitPattern: (Int64(selector) - 0xec) * half)
    }
    let special: [UInt64] = [
      0, page, 1 << 63, .max, .max - page + 1, .max - 2 * page + 1, 1 << 47, base &- size,
    ]
    return special[Int(selector - 0xf8)]
  }

  func length(_ selector: UInt8, size: UInt64) -> UInt64 {
    if selector < 0xf0 { return UInt64(selector) * (page / 2) }
    let special: [UInt64] = [
      size, size + page, size - page, .max, 1 << 63, .max - page + 1, 1 << 32, 1,
      size / 2, size + page / 2, .max - page, 1 << 62, 2 * size, 3, page - 1, page + 1,
    ]
    return special[Int(selector - 0xf0)]
  }
}
