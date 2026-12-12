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

/// Architecture encodings and fixed-cost transfers of an AVIC backing page.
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

  /// Write one aligned 32-bit APIC register in a backing page. A partial
  /// store is machine-memory corruption, never publication of the register.
  public static func write32(
    page: UInt64, offset: UInt32, value: UInt32,
    _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    guard page != 0, page & 4095 == 0, offset < 0x400, offset & 0xf == 0
    else { return false }
    return write(page + UInt64(offset), 4, UInt64(value))
  }

  /// Publish one architectural interrupt bitmap in the sixteen-byte-strided
  /// local-APIC layout. Every word is written or the bitmap is not considered
  /// published; the caller treats false as machine-memory corruption and does
  /// not enter the guest.
  public static func publishBitmap(
    page: UInt64, base: UInt32, vectors: VectorSet,
    _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    var pair = 0
    while pair < 4 {
      let lanes: UInt64
      switch pair {
      case 0: lanes = vectors.a
      case 1: lanes = vectors.b
      case 2: lanes = vectors.c
      default: lanes = vectors.d
      }
      var half = 0
      while half < 2 {
        let index = UInt32(pair * 2 + half)
        let value = UInt32(truncatingIfNeeded: lanes >> UInt64(half * 32))
        guard write32(page: page, offset: base + index * 16, value: value, write)
        else { return false }
        half += 1
      }
      pair += 1
    }
    return true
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

  /// Publish the software APIC state hardware may consume during one entry.
  /// The in-kernel APIC remains routing, arbitration, startup and timer
  /// authority; these bytes are the register image hardware reads and the
  /// image accelerated value-only writes start from. EOI is write-only and
  /// the read-only priority registers are hardware derived, so neither is
  /// published here. Timer counts are synchronization bytes only: the timer
  /// model's arithmetic is not replaced by the backing page.
  public static func publish(
    state: X64ApicState, page: UInt64, apicIdentifier: UInt32,
    _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    func word(_ index: Int, at offset: UInt32) -> Bool {
      guard state.words[index] >> 32 == 0 else { return false }
      return write32(
        page: page, offset: offset, value: UInt32(state.words[index]), write)
    }

    guard write32(
      page: page, offset: 0x20, value: (apicIdentifier & 0xff) << 24, write),
      write32(page: page, offset: 0x30, value: 0x14 | 6 << 16, write),
      word(1, at: 0x80), word(2, at: 0xd0), word(3, at: 0xe0),
      word(4, at: 0xf0), word(5, at: 0x280),
      write32(
        page: page, offset: interruptCommandLowOffset,
        value: UInt32(truncatingIfNeeded: state.words[7]), write),
      write32(
        page: page, offset: interruptCommandHighOffset,
        value: UInt32(truncatingIfNeeded: state.words[7] >> 32), write),
      word(8, at: 0x320), word(9, at: 0x2f0), word(10, at: 0x330),
      word(11, at: 0x340), word(12, at: 0x350), word(13, at: 0x360),
      word(14, at: 0x370), word(15, at: 0x3e0), word(16, at: 0x380),
      word(17, at: 0x390)
    else { return false }

    func bitmap(_ firstWord: Int, base: UInt32) -> Bool {
      var vectors = VectorSet()
      vectors.a = state.words[firstWord]
      vectors.b = state.words[firstWord + 1]
      vectors.c = state.words[firstWord + 2]
      vectors.d = state.words[firstWord + 3]
      return publishBitmap(page: page, base: base, vectors: vectors, write)
    }
    return bitmap(20, base: interruptRequestBase) && bitmap(24, base: 0x100)
      && bitmap(28, base: 0x180)
  }
}


/// AVIC logical and physical APIC ID table composition. The logical table is
/// one pinned 4 KiB machine page of 32-bit entries and the physical table one
/// pinned 4 KiB machine page of 64-bit entries. Hardware uses the logical
/// table only for xAPIC logical destinations: the entry index is the logical
/// bit position, and the entry carries the guest physical APIC identifier of
/// the processor claiming that bit. The physical table is indexed by guest
/// physical APIC identifier and carries the backing page plus the host APIC
/// identifier of the processor the vCPU is running on. Every transfer is one
/// exactly-aligned store or load of the architecture's entry width: a partial
/// transfer is machine-memory corruption, never publication, because hardware
/// can consume a half-written entry only as a doorbell sent to the wrong
/// processor or a multicast lost entirely. Publication never allocates; the
/// caller names the exact table index.
public enum X64AvicTables {
  /// Bytes of one pinned table page.
  public static let tableBytes: UInt64 = 4096
  public static let logicalEntryBytes: UInt64 = 4
  public static let physicalEntryBytes: UInt64 = 8
  /// Entries of each encoding that fit the pinned page this composition uses.
  public static let logicalEntryCapacity: UInt32 = 1024
  public static let physicalEntryCapacity: UInt32 = 512
  /// The largest physical-table index representable in the one-page table.
  /// x2AVIC-extended machines can architecturally address a larger multi-page
  /// table; this composition does not admit that form.
  public static let onePageMaximumPhysicalIndex: UInt32 = physicalEntryCapacity - 1

  /// Compose one logical-table entry. Bits 7...0 are the guest physical APIC
  /// identifier claiming the logical bit the entry's index encodes, and bit
  /// 31 is the valid bit. The logical identifier itself is not stored in the
  /// entry: hardware derives it from the index. Reserved bits 8...30 are
  /// never set; hardware treats nonzero reserved table bytes as malformed
  /// virtual-machine state.
  public static func logicalEntry(guestPhysicalApicID: UInt32, valid: Bool) -> UInt32? {
    guard guestPhysicalApicID <= 0xff else { return nil }
    return guestPhysicalApicID | (valid ? UInt32(1) << 31 : 0)
  }

  /// The guest physical target a logical-table entry carries, or nil when
  /// reserved bytes are nonzero. An all-zero entry is the exact invalid
  /// encoding, not corruption.
  public static func logicalTarget(entry: UInt32) -> (id: UInt32, valid: Bool)? {
    guard entry & ~UInt32(0x8000_00ff) == 0 else { return nil }
    return (entry & 0xff, entry & (1 << 31) != 0)
  }

  /// The logical-table index an xAPIC logical destination register values
  /// names, or nil when the register cannot name exactly one logical bit.
  /// `ldr` is the architectural register, whose logical identifier is its
  /// top byte. In flat mode the identifier must be one nonzero power of two.
  /// In cluster mode bits 7...4 are the cluster and bits 3...0 one member
  /// bit; cluster fifteen is the broadcast cluster rather than an individual
  /// table entry. The index is bit position in flat mode and
  /// cluster × 4 + bit position in cluster mode, the order hardware uses when
  /// it translates a logical destination into the table entry carrying the
  /// guest physical target.
  public static func logicalIndex(ldr: UInt32, flat: Bool) -> UInt32? {
    guard ldr & 0x00ff_ffff == 0 else { return nil }
    let logical = ldr >> 24
    if flat {
      guard logical != 0, logical & (logical - 1) == 0 else { return nil }
      return UInt32(logical.trailingZeroBitCount)
    }
    let cluster = logical >> 4
    let member = logical & 0x0f
    guard cluster < 0x0f, member != 0, member & (member - 1) == 0
    else { return nil }
    return cluster * 4 + UInt32(member.trailingZeroBitCount)
  }

  /// The logical-table index selected by an architectural xAPIC destination
  /// format register. Only the defined flat (`0xf`) and cluster (`0x0`)
  /// models produce membership; every reserved format produces none rather
  /// than being aliased to cluster routing.
  public static func logicalIndex(ldr: UInt32, destinationFormat: UInt32) -> UInt32? {
    switch destinationFormat >> 28 {
    case 0xf: return logicalIndex(ldr: ldr, flat: true)
    case 0: return logicalIndex(ldr: ldr, flat: false)
    default: return nil
    }
  }

  /// Publish one exactly-four-byte logical-table entry. False means no part
  /// of the entry is known to be published and the caller does not enter the
  /// guest on that evidence.
  public static func publishLogicalEntry(
    table: UInt64, index: UInt32, entry: UInt32,
    _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    guard table != 0, table & 4095 == 0, index < logicalEntryCapacity
    else { return false }
    return write(table + UInt64(index) * logicalEntryBytes, 4, UInt64(entry))
  }

  /// Read back one exactly-four-byte logical-table entry. A load that cannot
  /// be exactly satisfied, or an index outside the table, is backing evidence
  /// corruption and fails closed as nil.
  public static func logicalEntry(
    table: UInt64, index: UInt32,
    _ read: (UInt64, Int) -> UInt64?
  ) -> UInt32? {
    guard table != 0, table & 4095 == 0, index < logicalEntryCapacity,
      let value = read(table + UInt64(index) * logicalEntryBytes, 4), value >> 32 == 0
    else { return nil }
    return UInt32(value)
  }

  /// Publish one xAPIC logical membership. `ldr` and `flat` are the exact
  /// software-APIC register evidence; `guestPhysicalApicID` is the physical
  /// identifier hardware must look up in the physical table when the logical
  /// bit matches. An unencodable logical destination publishes nothing: it
  /// is a guest configuration that matches no logical bit, never a reason to
  /// truncate the identifier into another processor's membership.
  public static func publishLogical(
    table: UInt64, ldr: UInt32, flat: Bool, guestPhysicalApicID: UInt32, valid: Bool,
    _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    guard let index = logicalIndex(ldr: ldr, flat: flat),
      let composed = logicalEntry(guestPhysicalApicID: guestPhysicalApicID, valid: valid)
    else { return false }
    return publishLogicalEntry(table: table, index: index, entry: composed, write)
  }

  /// Publish membership under an architectural destination-format register.
  /// A reserved format is the no-membership encoding and publishes nothing.
  public static func publishLogical(
    table: UInt64, ldr: UInt32, destinationFormat: UInt32, guestPhysicalApicID: UInt32,
    valid: Bool, _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    guard let index = logicalIndex(ldr: ldr, destinationFormat: destinationFormat),
      let composed = logicalEntry(guestPhysicalApicID: guestPhysicalApicID, valid: valid)
    else { return false }
    return publishLogicalEntry(table: table, index: index, entry: composed, write)
  }

  /// Clear one logical-table entry to the all-zero invalid encoding. Teardown
  /// uses the index occupied before an LDR or DFR change; writing the new
  /// index alone would leave the old logical bit pointing at the vCPU.
  public static func invalidateLogical(
    table: UInt64, index: UInt32,
    _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    publishLogicalEntry(table: table, index: index, entry: 0, write)
  }

  /// Publish one exactly-eight-byte physical-table entry. False means no
  /// part of the entry is known to be published and the caller does not enter
  /// the guest on that evidence.
  public static func publishPhysicalEntry(
    table: UInt64, index: UInt32, entry: UInt64,
    _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    guard table != 0, table & 4095 == 0, index < physicalEntryCapacity
    else { return false }
    return write(table + UInt64(index) * physicalEntryBytes, 8, entry)
  }

  /// Read back one exactly-eight-byte physical-table entry. A load that
  /// cannot be exactly satisfied, or an index outside the one-page table, is
  /// backing evidence corruption and fails closed as nil.
  public static func physicalEntry(
    table: UInt64, index: UInt32,
    _ read: (UInt64, Int) -> UInt64?
  ) -> UInt64? {
    guard table != 0, table & 4095 == 0, index < physicalEntryCapacity
    else { return nil }
    return read(table + UInt64(index) * physicalEntryBytes, 8)
  }

  /// Publish one vCPU's physical-table entry from its composed backing-page
  /// evidence. The entry names the pinned backing page and the host APIC
  /// identifier of the processor the vCPU is about to run on; callers
  /// republish on migration because a stale host identifier rings the wrong
  /// doorbell, which is why publication is a fixed-cost transfer rather than
  /// machine-setup state.
  public static func publishPhysical(
    table: UInt64, index: UInt32, entry: SVMAvicPhysicalEntry,
    _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    publishPhysicalEntry(table: table, index: index, entry: entry.raw, write)
  }

  /// Mark one vCPU's physical-table entry not-running in place, preserving
  /// its backing page and host identifier. Senders then take the
  /// incomplete-IPI exit and the kernel wakes the target instead of hardware
  /// ringing a doorbell on a processor the vCPU no longer occupies. The
  /// update reads the entry back first: what is written is the machine's
  /// current entry with exactly the running bit cleared, never a remembered
  /// composition that could republish a stale backing page or host
  /// identifier over another owner's newer publication.
  public static func deschedulePhysical(
    table: UInt64, index: UInt32,
    _ read: (UInt64, Int) -> UInt64?,
    _ write: (UInt64, Int, UInt64) -> Bool
  ) -> Bool {
    guard let current = physicalEntry(table: table, index: index, read)
    else { return false }
    // An invalid or already-descheduled entry carries no running evidence to
    // clear; rewriting it would only risk publication ordering, so the exact
    // no-op is reported as the completed deschedule it already is.
    if current & (UInt64(1) << 62) == 0 { return true }
    return publishPhysicalEntry(
      table: table, index: index, entry: current & ~(UInt64(1) << 62), write)
  }
}
