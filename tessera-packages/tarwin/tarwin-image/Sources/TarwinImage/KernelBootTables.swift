// The kernel's first translation tables (Tarwin §7.5, §13.14).
//
// tarboot enters the kernel at its physical placement with relative
// relocations already applied for the randomized virtual base. Before any
// relocated pointer can be followed, the kernel maps its own image at that
// base with the protections of `KernelImageMap`. This builder writes those
// tables into storage inside the image; it is architecture neutral, and the
// composition supplies the entry encodings from the architecture package.

/// Shape of one architecture's table walk.
public struct KernelTableFormat: Equatable, Sendable {
  /// log2 of the translation granule.
  public let pageShift: UInt64
  /// Address bits resolved per level.
  public let indexBits: UInt64
  /// Number of levels, root included.
  public let levels: Int
  /// Largest level, counted from the leaf (0 is one page), at which a leaf
  /// may be installed.
  public let largestLeafLevel: Int

  public init?(pageShift: UInt64, indexBits: UInt64, levels: Int, largestLeafLevel: Int) {
    guard pageShift >= 12, pageShift <= 16, indexBits == pageShift - 3,
      levels >= 2, levels <= 5, largestLeafLevel >= 0, largestLeafLevel < levels - 1,
      pageShift + indexBits * UInt64(levels) <= 64
    else { return nil }
    self.pageShift = pageShift
    self.indexBits = indexBits
    self.levels = levels
    self.largestLeafLevel = largestLeafLevel
  }

  public var pageBytes: UInt64 { 1 << pageShift }
  public var entriesPerTable: Int { 1 << Int(indexBits) }

  /// Bytes translated by one entry at `level` from the leaf.
  public func span(_ level: Int) -> UInt64 { 1 << (pageShift + indexBits * UInt64(level)) }

  /// Index of `address` in the table at `level` from the leaf.
  public func index(_ address: UInt64, level: Int) -> Int {
    Int((address >> (pageShift + indexBits * UInt64(level))) & ((1 << indexBits) - 1))
  }
}

/// Entry encodings of one architecture. Every function is pure.
public protocol KernelTableEncoding {
  var format: KernelTableFormat { get }
  /// A next-level table entry; zero refuses.
  func table(_ physical: UInt64) -> UInt64
  /// A leaf at `level` from the leaf level; zero refuses.
  func leaf(_ physical: UInt64, level: Int, protection: KernelImageProtection) -> UInt64
  /// Physical address of the table a nonzero entry points to, or nil when
  /// the entry is a leaf.
  func child(_ entry: UInt64, level: Int) -> UInt64?
}

/// Translation tables built in a fixed pool of zeroed table pages.
///
/// The pool is addressed through `storage` while its tables record
/// `physical` addresses, so the same builder runs before translation is on
/// and under any later mapping of the pool. Nothing is ever remapped: an
/// occupied slot, a refused encoding or an exhausted pool fails the
/// operation, and the caller must not activate a root after a failure.
public struct KernelBootTables<Encoding: KernelTableEncoding>: ~Copyable {
  public let encoding: Encoding
  private let storage: UnsafeMutablePointer<UInt64>
  private let physical: UInt64
  private let pageCount: Int
  public private(set) var usedPages = 0

  /// `storage` must be page aligned at `physical`, exclusively owned and a
  /// whole number of pages; it is zeroed here.
  @unsafe public init?(
    encoding: Encoding, storage: UnsafeMutableRawBufferPointer, physical: UInt64
  ) {
    let page = encoding.format.pageBytes
    guard let base = storage.baseAddress, physical != 0, physical & (page - 1) == 0,
      UInt64(storage.count) >= page, UInt64(storage.count) & (page - 1) == 0,
      UInt(bitPattern: base) & 7 == 0, physical <= UInt64.max - UInt64(storage.count)
    else { return nil }
    self.encoding = encoding
    self.storage = base.bindMemory(to: UInt64.self, capacity: storage.count / 8)
    self.physical = physical
    pageCount = storage.count / Int(page)
    for i in 0..<storage.count / 8 { self.storage[i] = 0 }
  }

  private func words(_ table: UInt64) -> UnsafeMutablePointer<UInt64>? {
    let page = encoding.format.pageBytes
    guard table >= physical, table & (page - 1) == 0,
      (table - physical) >> encoding.format.pageShift < UInt64(usedPages)
    else { return nil }
    return storage + Int((table - physical) / 8)
  }

  /// A fresh empty table page, usable as a root.
  public mutating func allocateTable() -> UInt64? {
    guard usedPages < pageCount else { return nil }
    let address = physical + UInt64(usedPages) << encoding.format.pageShift
    usedPages += 1
    return address
  }

  /// Map `bytes` at `virtual` to `physical` under `root` with the largest
  /// leaves the alignment and the format allow.
  public mutating func map(
    root: UInt64, virtual: UInt64, physical target: UInt64, bytes: UInt64,
    protection: KernelImageProtection
  ) -> Bool {
    let format = encoding.format
    let pageMask = format.pageBytes - 1
    guard bytes != 0, (virtual | target | bytes) & pageMask == 0,
      virtual <= UInt64.max - (bytes - 1), target <= UInt64.max - (bytes - 1)
    else { return false }
    var va = virtual
    var pa = target
    var left = bytes
    while left != 0 {
      var level = format.largestLeafLevel
      while level > 0 {
        let span = format.span(level)
        if (va | pa) & (span - 1) == 0 && left >= span { break }
        level -= 1
      }
      guard install(root: root, virtual: va, physical: pa, level: level, protection: protection)
      else { return false }
      let step = format.span(level)
      va &+= step
      pa &+= step
      left -= step
    }
    return true
  }

  private mutating func install(
    root: UInt64, virtual: UInt64, physical target: UInt64, level: Int,
    protection: KernelImageProtection
  ) -> Bool {
    let format = encoding.format
    var table = root
    var at = format.levels - 1
    while at > level {
      guard let slots = words(table) else { return false }
      let index = format.index(virtual, level: at)
      let entry = slots[index]
      if entry == 0 {
        guard let next = allocateTable() else { return false }
        let encoded = encoding.table(next)
        guard encoded != 0 else { return false }
        slots[index] = encoded
        table = next
      } else {
        guard let next = encoding.child(entry, level: at) else { return false }
        table = next
      }
      at -= 1
    }
    guard let slots = words(table) else { return false }
    let index = format.index(virtual, level: level)
    let encoded = encoding.leaf(target, level: level, protection: protection)
    guard slots[index] == 0, encoded != 0 else { return false }
    slots[index] = encoded
    return true
  }

  /// Map the four segments of the image at their virtual addresses, or, with
  /// `identity`, at their physical addresses (the transition window that
  /// lets the instruction after enabling translation still execute).
  public mutating func mapImage(root: UInt64, _ image: KernelImageMap, identity: Bool) -> Bool {
    for i in 0..<KernelImageMap.mappingCount {
      guard let segment = image.mapping(i) else { return false }
      if segment.bytes == 0 { continue }
      guard
        map(
          root: root, virtual: identity ? segment.physicalAddress : segment.virtualAddress,
          physical: segment.physicalAddress, bytes: segment.bytes,
          protection: segment.protection)
      else { return false }
    }
    return true
  }

  /// Remove the root entry covering `virtual`; used to drop the transition
  /// window once the kernel runs at its virtual base. The caller invalidates
  /// the stale translations.
  public mutating func clearRoot(_ root: UInt64, covering virtual: UInt64) -> Bool {
    guard let slots = words(root) else { return false }
    slots[encoding.format.index(virtual, level: encoding.format.levels - 1)] = 0
    return true
  }

  /// Translate `virtual` under `root` by walking the tables this builder
  /// wrote; the leaf entry and its level, or nil when unmapped.
  public func walk(root: UInt64, virtual: UInt64) -> (entry: UInt64, level: Int)? {
    var table = root
    var at = encoding.format.levels - 1
    while true {
      guard let slots = words(table) else { return nil }
      let entry = slots[encoding.format.index(virtual, level: at)]
      guard entry != 0 else { return nil }
      guard at > 0, let next = encoding.child(entry, level: at) else { return (entry, at) }
      table = next
      at -= 1
    }
  }
}

/// Admit the placement tarboot handed off (Tarwin §7.5, §7.6).
///
/// `boundaries` are the five image boundary addresses as stored in relocated
/// read-only data — code start, code end, read-only end, relocated end and
/// image end — so they prove that relative relocations were applied for
/// `virtualBase`. `runningCodeStart` is the address at which the code start
/// is executing now. The result exists only when the virtual base is one of
/// the kernel's positions, the physical base is where the kernel actually
/// runs, and the boundaries describe a well-formed image.
public func admitKernelPlacement(
  _ architecture: KernelImageArchitecture, virtualBase: UInt64, physicalBase: UInt64,
  runningCodeStart: UInt64,
  boundaries: (
    codeStart: UInt64, codeEnd: UInt64, readOnlyEnd: UInt64, relocatedEnd: UInt64,
    imageEnd: UInt64
  )
) -> KernelImageMap? {
  guard boundaries.codeStart >= virtualBase, boundaries.codeEnd >= virtualBase,
    boundaries.readOnlyEnd >= virtualBase, boundaries.relocatedEnd >= virtualBase,
    boundaries.imageEnd >= virtualBase,
    let extents = KernelImageExtents(
      architecture: architecture, codeStart: boundaries.codeStart - virtualBase,
      codeEnd: boundaries.codeEnd - virtualBase,
      readOnlyEnd: boundaries.readOnlyEnd - virtualBase,
      relocatedEnd: boundaries.relocatedEnd - virtualBase,
      imageEnd: boundaries.imageEnd - virtualBase),
    physicalBase <= UInt64.max - extents.codeStart,
    runningCodeStart == physicalBase + extents.codeStart
  else { return nil }
  return KernelImageMap(extents: extents, virtualBase: virtualBase, physicalBase: physicalBase)
}
