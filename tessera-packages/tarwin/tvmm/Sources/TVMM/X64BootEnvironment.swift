// Tarwin.md §6.6 gives an x64 kernel its entry state: 64-bit long mode,
// paging on with an identity map of the loaded images and the boot
// information block, interrupts disabled. A direct boot has no firmware to
// build that environment, so tvmm composes it: a descriptor table and
// four-level page tables in one machine-owned guest extent, and the 24-word
// x64 system state (§23.3 register set 3) that points the boot vCPU at them.
//
// The map is exact. Only the bytes of the named extents translate, each to
// itself; an address in no extent has no translation, so a kernel that
// strays outside what it was handed faults instead of reading whatever a
// rounded-out large page happened to cover. A 2 MiB page is used only where
// an aligned 2 MiB block lies wholly inside one extent.

/// The x64 system state in the kernel's register-set-3 order: CR0, CR3, CR4,
/// EFER; GDTR base and limit, IDTR base and limit; then CS, DS, ES, FS, GS,
/// SS, TR and LDTR as a descriptor word (selector in bits 0-15, attributes in
/// 16-31, limit in 32-63) and a base each.
public struct TvmmX64SystemState: Equatable, Sendable {
  public static let wordCount = 24
  public let words: [UInt64]

  public init?(words: [UInt64]) {
    guard words.count == Self.wordCount else { return nil }
    self.words = words
  }
}

/// One composed entry environment: the bytes of the table extent, from its
/// base, and the system state that uses them.
public struct TvmmX64BootEnvironment {
  public let tableBytes: [UInt8]
  public let system: TvmmX64SystemState

  static let page: UInt64 = 4096
  static let largePage: UInt64 = 2 << 20
  static let present: UInt64 = 1
  static let writable: UInt64 = 2
  static let large: UInt64 = 1 << 7
  /// Selectors of the descriptor table's two segments.
  static let codeSelector: UInt64 = 0x08
  static let dataSelector: UInt64 = 0x10

  /// Page-aligned, nonempty, sorted and merged; nil when any extent cannot
  /// be identity-mapped by four-level tables (it must lie in the lower
  /// canonical half).
  private static func merged(_ extents: [GuestAperture]) -> [GuestAperture]? {
    for extent in extents {
      guard machineApertureValid(extent), extent.gapLength == 0,
        extent.base + extent.length <= 1 << 47
      else { return nil }
    }
    var result: [GuestAperture] = []
    for extent in extents.sorted(by: { $0.base < $1.base }) {
      if let last = result.last, extent.base <= last.base + last.length {
        let end = max(last.base + last.length, extent.base + extent.length)
        result[result.count - 1] = GuestAperture(base: last.base, length: end - last.base)
      } else {
        result.append(extent)
      }
    }
    return result
  }

  /// Compose the environment inside `tables`, identity-mapping `identity`
  /// and the table extent itself. Nil when an extent is malformed or the
  /// tables do not fit; nothing is produced in that case. With
  /// `vectorState` the processor is entered as UEFI firmware leaves it for
  /// an image it starts: SSE usable (CR4.OSFXSR and OSXMMEXCPT), which the
  /// Tarwin kernel's first instructions rely on as they do after tarboot.
  public static func compose(
    tables: GuestAperture, identity: [GuestAperture], vectorState: Bool = false
  ) -> TvmmX64BootEnvironment? {
    // The descriptor-table page and the root table are always needed.
    guard machineApertureValid(tables), tables.length >= 2 * page,
      let ranges = merged(identity + [tables])
    else { return nil }

    let capacity = tables.length / page
    var used: UInt64 = 2
    var bytes = [UInt8](repeating: 0, count: Int(2 * page))
    // The ranges are walked in ascending order, so each level only ever
    // needs the table it used last: an address prefix once left never
    // returns.
    var current: [(prefix: UInt64, table: UInt64)?] = [nil, nil, nil]

    func store(_ value: UInt64, tablePage: UInt64, index: UInt64) {
      let offset = Int(tablePage * page + index * 8)
      for byte in 0..<8 { bytes[offset + byte] = UInt8(truncatingIfNeeded: value >> (8 * byte)) }
    }
    /// The table one level below `parent` for `address`, allocated on first
    /// use. Level 0 is the directory-pointer table, 2 the page table.
    func child(level: Int, parent: UInt64, address: UInt64) -> UInt64? {
      let shift = UInt64(39 - 9 * level)
      let prefix = address >> shift
      if let last = current[level], last.prefix == prefix { return last.table }
      guard used < capacity else { return nil }
      let table = used
      used += 1
      bytes.append(contentsOf: repeatElement(0, count: Int(page)))
      current[level] = (prefix, table)
      store(
        tables.base + table * page | present | writable, tablePage: parent,
        index: prefix & 511)
      return table
    }

    for range in ranges {
      var address = range.base
      let end = range.base + range.length
      while address < end {
        guard let pointers = child(level: 0, parent: 1, address: address),
          let directory = child(level: 1, parent: pointers, address: address)
        else { return nil }
        if address % largePage == 0 && end - address >= largePage {
          store(
            address | present | writable | large, tablePage: directory,
            index: address >> 21 & 511)
          address += largePage
        } else {
          guard let table = child(level: 2, parent: directory, address: address)
          else { return nil }
          store(address | present | writable, tablePage: table, index: address >> 12 & 511)
          address += page
        }
      }
    }

    // Null, 64-bit code, data. The cached segment state below is what
    // loading these selectors would produce, so a kernel that reloads a
    // segment register before installing its own table keeps running.
    store(0x00af_9b00_0000_ffff, tablePage: 0, index: 1)
    store(0x00cf_9300_0000_ffff, tablePage: 0, index: 2)

    func segment(_ selector: UInt64, _ attributes: UInt64, _ limit: UInt64) -> UInt64 {
      selector | attributes << 16 | limit << 32
    }
    var words = [UInt64](repeating: 0, count: TvmmX64SystemState.wordCount)
    words[0] = 1 << 31 | 1 << 16 | 1 << 5 | 1 << 4 | 1 << 1 | 1  // PG WP NE ET MP PE
    words[1] = tables.base + page
    words[2] = 1 << 5 | (vectorState ? 1 << 9 | 1 << 10 : 0)  // PAE; OSFXSR, OSXMMEXCPT
    words[3] = 1 << 8 | 1 << 10  // LME, LMA
    words[4] = tables.base
    words[5] = 3 * 8 - 1
    // No interrupt table: interrupts are disabled at entry and an exception
    // before the kernel installs its own stops the machine.
    // Present, long, execute/read, page-granular: VT-x refuses an entry whose
    // limit has high bits set without the granularity bit.
    words[8] = segment(codeSelector, 0xa9b, 0xffff_ffff)
    for index in 1...5 { words[8 + index * 2] = segment(dataSelector, 0xc93, 0xffff_ffff) }
    words[8 + 6 * 2] = segment(0, 0x8b, 0x67)  // the busy task segment entry requires
    guard let system = TvmmX64SystemState(words: words) else { return nil }
    return TvmmX64BootEnvironment(tableBytes: bytes, system: system)
  }
}
