// §23.4 AMD AVIC backing-page composition. AVIC hardware owns the 4 KiB
// backing page while a vCPU is entered: device/IPI posting can commit IRR
// bits there without a #VMEXIT, and a trap-style unaccelerated write leaves
// its completed 32-bit value there. The software local-APIC model remains
// the machine's routing and delivery authority, so the run path imports
// exactly those hardware-committed facts at the exits where they become
// visible. No write is re-executed from scratch once hardware has committed
// it: doing so could double an interrupt or an IPI.

/// The machine's mapping from vCPU index to that CPU's pinned AVIC backing
/// page physical address. The pages are kernel-private, nonzero, naturally
/// aligned and distinct. Storage is supplied by the machine object and lives
/// as long as the map; the map allocates nothing.
public struct X64AvicBackingMap: @unchecked Sendable {
  private let pages: UnsafePointer<UInt64>
  public let count: Int

  @unsafe public init?(storage: UnsafeBufferPointer<UInt64>) {
    guard storage.count > 0, storage.count <= X64ApicBus.cpuLimit,
      let base = storage.baseAddress
    else { return nil }
    var index = 0
    while index < storage.count {
      let page = base[index]
      guard page != 0, page & 4095 == 0 else { return nil }
      var earlier = 0
      while earlier < index {
        guard base[earlier] != page else { return nil }
        earlier += 1
      }
      index += 1
    }
    pages = base
    count = storage.count
  }

  /// The backing page of one vCPU, or nil outside the machine.
  public func page(_ cpu: Int) -> UInt64? {
    guard cpu >= 0, cpu < count else { return nil }
    return pages[cpu]
  }
}

/// Architecture encodings and fixed-shape imports of an AVIC backing page.
/// `read` is the processor/memory-owner boundary for a little-endian load
/// of exactly `width` bytes at a machine physical address; it is a closure
/// rather than a pointer because the backing page is pinned machine memory,
/// not guest memory. Every import is fixed-cost: the APIC register page has
/// eight IRR words and vector bits are enumerated in architectural order.
public enum X64AvicBacking {
  public static let pageBytes: UInt64 = 4096
  public static let endOfInterruptOffset: UInt32 = 0xb0
  public static let interruptCommandLowOffset: UInt32 = 0x300
  public static let interruptCommandHighOffset: UInt32 = 0x310
  public static let interruptRequestBase: UInt32 = 0x200

  /// Read one aligned 32-bit APIC register from a backing page. Reads that
  /// cannot be exactly satisfied or that carry bits outside the register's
  /// width fail closed as backing-page corruption.
  public static func read32(
    page: UInt64, offset: UInt32,
    _ read: (UInt64, Int) -> UInt64?
  ) -> UInt32? {
    guard page != 0, page & 4095 == 0, offset < 0x400, offset & 0xf == 0,
      let value = read(page + UInt64(offset), 4), value >> 32 == 0
    else { return nil }
    return UInt32(value)
  }

  /// Import the IRR bitmap hardware committed in the backing page. The APIC
  /// layout has one 32-bit word every sixteen bytes from 0x200 through
  /// 0x270; word zero holds vectors 0...31. Bit zero of each 32-bit lane is
  /// the numerically lowest vector in that lane on the little-endian page.
  public static func interruptRequests(
    page: UInt64,
    _ read: (UInt64, Int) -> UInt64?
  ) -> VectorSet? {
    var vectors = VectorSet()
    var wordIndex: UInt32 = 0
    while wordIndex < 8 {
      guard let word = read32(
        page: page, offset: interruptRequestBase + wordIndex * 16, read)
      else { return nil }
      var bit: UInt32 = 0
      while bit < 32 {
        if word >> bit & 1 != 0 {
          vectors.change(UInt64(wordIndex * 32 + bit), true)
        }
        bit += 1
      }
      wordIndex += 1
    }
    return vectors
  }

  /// True for an unaccelerated access whose architectural write is already
  /// complete in the backing page when the trap exit is taken. This is the
  /// APIC register set AMD traps rather than faulting for software emulation:
  /// ID, EOI, RRR, LDR, DFR, SPIV, ESR, ICR, every LVT entry, TMICT and TDCR.
  /// A read reported for one of these offsets is contradictory hardware
  /// evidence and is rejected by the run path.
  public static func trapsCompletedWrite(offset: UInt32) -> Bool {
    switch offset {
    case 0x20, 0xb0, 0xc0, 0xd0, 0xe0, 0xf0, 0x280, 0x300,
      0x320, 0x330, 0x340, 0x350, 0x360, 0x370, 0x380, 0x3e0:
      return true
    default:
      return false
    }
  }

  /// The low ICR write is the only write in the trapped pair that sends.
  /// Its destination half is separately stored at 0x310 and is read back as
  /// part of the completed architectural command; the command register's
  /// write side is still applied exactly once by the software APIC.
  public static func interruptCommand(
    page: UInt64, wide: Bool,
    _ read: (UInt64, Int) -> UInt64?
  ) -> UInt64? {
    guard let low = read32(page: page, offset: interruptCommandLowOffset, read),
      let high = read32(page: page, offset: interruptCommandHighOffset, read)
    else { return nil }
    // The backing word holds an x2APIC destination whole; in xAPIC layout
    // the destination is its top byte. In both cases the command encoding
    // used by the routing model carries it in bits 32...63.
    let destination = wide ? UInt64(high) << 32 : UInt64(high & 0xff00_0000) << 32
    return destination | UInt64(low)
  }
}
