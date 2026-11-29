import KCore

/// Storage for an unpublished 4 KiB Sv48/Sv57 root. No large pages, no
/// replacement or live PTE edits. Never alias or activate a root in build.
private struct RvPrivateRoot: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  let physicalRoot: UInt64
  let sv57: Bool
  private(set) var usedPages: Int

  @unsafe init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64, sv57: Bool) {
    guard let ptr = backing.baseAddress, UInt(bitPattern: ptr) & 7 == 0,
      backing.count >= 4096, backing.count & 4095 == 0,
      physical != 0, physical & 4095 == 0, physical < 1 << 56,
      UInt64(backing.count) <= (1 << 56) - physical
    else { return nil }
    self.words = backing.bindMemory(to: UInt64.self)
    self.words.initialize(repeating: 0)
    self.physicalRoot = physical
    self.sv57 = sv57
    self.usedPages = 1
  }

  private var topLevel: UInt8 { sv57 ? 4 : 3 }

  // Intermediate entries are pointers: V set, R/W/X clear, PPN of the child.
  private func childIndex(_ entry: UInt64) -> UInt64? {
    guard entry & 0xff == 1, entry >> 61 == 0 else { return nil }
    let pa = (entry >> 10) << 12
    guard pa >= physicalRoot + 4096, pa < physicalRoot + UInt64(usedPages) * 4096,
      pa & 4095 == 0
    else { return nil }
    return (pa - physicalRoot) >> 12
  }

  mutating func insert(virtual: UInt64, physical: UInt64, leaf: UInt64) -> Bool {
    guard virtual & 4095 == 0, physical != 0, leaf != 0 else { return false }
    var table: UInt64 = 0
    var level = topLevel
    while level >= 1 {
      let cell = Int(table) * 512 + Int(rvWalkIndex(virtual, levelFromLeaf: level, sv57: sv57))
      let value = words[cell]
      if value != 0 {
        guard let child = childIndex(value), child > table else { return false }
        table = child
      } else {
        guard level <= UInt8(words.count / 512 - usedPages) else { return false }
        table = UInt64(usedPages)
        usedPages += 1
        words[cell] = (((physicalRoot + table * 4096) >> 12) << 10) | 1
      }
      level -= 1
    }
    let entry = Int(table) * 512 + Int(rvWalkIndex(virtual, levelFromLeaf: 0, sv57: sv57))
    guard words[entry] == 0 else { return false }
    words[entry] = leaf
    return true
  }

  // nil = corrupt path, -1 = missing intermediate table.
  func leafCell(_ va: UInt64) -> Int? {
    var table: UInt64 = 0
    var level = topLevel
    while level >= 1 {
      let link = words[Int(table) * 512 + Int(rvWalkIndex(va, levelFromLeaf: level, sv57: sv57))]
      if link == 0 { return -1 }
      guard let child = childIndex(link), child > table else { return nil }
      table = child
      level -= 1
    }
    return Int(table) * 512 + Int(rvWalkIndex(va, levelFromLeaf: 0, sv57: sv57))
  }

  func leafValue(_ va: UInt64) -> UInt64? {
    guard va & 4095 == 0, let cell = leafCell(va), cell >= 0, words[cell] != 0 else { return nil }
    return words[cell]
  }
}

/// A process-private Sv48/Sv57 user root. The caller owns and pins the
/// backing frames and enforces rights. Consume the writer before exposing
/// the root in satp.
public struct RvUserTranslation: ~Copyable {
  private var root: RvPrivateRoot
  public let sv57: Bool
  public var physicalRoot: UInt64 { root.physicalRoot }
  public var usedPages: Int { root.usedPages }

  public consuming func finish() -> RvFinishedUserRoot? {
    guard usedPages > 1 else { return nil }
    return RvFinishedUserRoot(physical: physicalRoot, sv57: sv57)
  }

  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, sv57: Bool = false
  ) {
    guard let root = RvPrivateRoot(backing: backing, physical: physical, sv57: sv57)
    else { return nil }
    self.root = root
    self.sv57 = sv57
  }

  private func userVirtualValid(_ virtual: UInt64) -> Bool {
    let bits: UInt64 = sv57 ? 56 : 47
    return virtual >= UInt64(1) << 32 && virtual < UInt64(1) << bits
  }

  /// Insert one 4 KiB user leaf with the object cache policy encoded in PBMT.
  public mutating func insertCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy
  ) -> Bool {
    guard userVirtualValid(virtual) else { return false }
    let leaf = rvUserPageCached(physical, write: write, execute: execute, cachePolicy: cachePolicy)
    guard leaf != 0 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  public mutating func insert(virtual: UInt64, physical: UInt64, write: Bool, execute: Bool) -> Bool
  {
    insertCached(
      virtual: virtual, physical: physical, write: write, execute: execute, cachePolicy: .writeBack)
  }

  /// Read the published leaf back through the walk, for composition audit.
  public func leaf(_ va: UInt64) -> UInt64? {
    root.leafValue(va)
  }
}

/// Finished descriptors, not a runnable process or an ASID allocation.
public struct RvFinishedUserRoot: ~Copyable {
  public let physical: UInt64
  public let sv57: Bool
  fileprivate init(physical: UInt64, sv57: Bool) {
    self.physical = physical
    self.sv57 = sv57
  }
}
