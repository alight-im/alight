import KCore

/// Storage for an unpublished 4 KiB x64 root. No large pages, no replacement
/// or live PTE edits. Never alias or activate a root in build. Table pages
/// are consumed linearly out of the caller-owned contiguous backing exactly
/// like the arm64 root builder.
private struct X64PrivateRoot: ~Copyable {
  private let words: UnsafeMutableBufferPointer<UInt64>
  let physicalRoot: UInt64
  let la57: Bool
  private(set) var usedPages: Int

  @unsafe init?(backing: UnsafeMutableRawBufferPointer, physical: UInt64, la57: Bool) {
    guard let ptr = backing.baseAddress, UInt(bitPattern: ptr) & 7 == 0,
      backing.count >= 4096, backing.count & 4095 == 0,
      physical != 0, physical & 4095 == 0, physical < 1 << 52,
      UInt64(backing.count) <= (1 << 52) - physical
    else { return nil }
    self.words = backing.bindMemory(to: UInt64.self)
    self.words.initialize(repeating: 0)
    self.physicalRoot = physical
    self.la57 = la57
    self.usedPages = 1
  }

  private var topLevel: UInt8 { la57 ? 4 : 3 }

  private func childIndex(_ descriptor: UInt64) -> UInt64? {
    guard descriptor & 4095 == 7, descriptor >= physicalRoot + 7 else { return nil }
    let child = (descriptor - 7 - physicalRoot) >> 12
    guard child < UInt64(usedPages) else { return nil }
    return child
  }

  mutating func insert(virtual: UInt64, physical: UInt64, leaf: UInt64) -> Bool {
    guard virtual & 4095 == 0, physical != 0, leaf != 0 else { return false }
    var table: UInt64 = 0
    var level = topLevel
    while level >= 1 {
      let cell = Int(table) * 512 + Int(x64WalkIndex(virtual, levelFromLeaf: level, la57: la57))
      let value = words[cell]
      if value != 0 {
        guard let child = childIndex(value), child > table else { return false }
        table = child
      } else {
        guard level <= UInt8(words.count / 512 - usedPages) else { return false }
        table = UInt64(usedPages)
        usedPages += 1
        words[cell] = physicalRoot + table * 4096 + 7
      }
      level -= 1
    }
    let entry = Int(table) * 512 + Int(x64WalkIndex(virtual, levelFromLeaf: 0, la57: la57))
    guard words[entry] == 0 else { return false }
    words[entry] = leaf
    return true
  }

  // nil = corrupt path, -1 = missing intermediate table.
  func leafCell(_ va: UInt64) -> Int? {
    var table: UInt64 = 0
    var level = topLevel
    while level >= 1 {
      let link = words[Int(table) * 512 + Int(x64WalkIndex(va, levelFromLeaf: level, la57: la57))]
      if link == 0 { return -1 }
      guard let child = childIndex(link), child > table else { return nil }
      table = child
      level -= 1
    }
    return Int(table) * 512 + Int(x64WalkIndex(va, levelFromLeaf: 0, la57: la57))
  }

  func leafValue(_ va: UInt64) -> UInt64? {
    guard va & 4095 == 0, let cell = leafCell(va), cell >= 0, words[cell] != 0 else { return nil }
    return words[cell]
  }
}

/// A process-private x64 user root for four- or five-level paging. The caller
/// owns and pins the backing frames and enforces rights, including aliases in
/// other mappings. Consume the writer before exposing the root in CR3.
public struct X64UserTranslation: ~Copyable {
  private var root: X64PrivateRoot
  public let la57: Bool
  public let paBits: UInt8
  public var physicalRoot: UInt64 { root.physicalRoot }
  public var usedPages: Int { root.usedPages }

  public consuming func finish() -> X64FinishedUserRoot? {
    guard usedPages > 1 else { return nil }
    return X64FinishedUserRoot(physical: physicalRoot, la57: la57)
  }

  @unsafe public init?(
    backing: UnsafeMutableRawBufferPointer, physical: UInt64, paBits: UInt8, la57: Bool = false
  ) {
    guard paBits >= 32, paBits <= 52,
      let root = X64PrivateRoot(backing: backing, physical: physical, la57: la57)
    else { return nil }
    self.root = root
    self.la57 = la57
    self.paBits = paBits
  }

  private func userVirtualValid(_ virtual: UInt64) -> Bool {
    let bits: UInt64 = la57 ? 56 : 47
    return virtual >= UInt64(1) << 32 && virtual < UInt64(1) << bits
  }

  /// Insert one 4 KiB user leaf with the object cache policy encoded through
  /// the PAT index. The policy comes from the fault resolution, never from a
  /// mapping-time snapshot.
  public mutating func insertCached(
    virtual: UInt64, physical: UInt64, write: Bool, execute: Bool, cachePolicy: MemoryCachePolicy
  ) -> Bool {
    guard userVirtualValid(virtual) else { return false }
    let leaf = x64UserPageCached(
      physical, paBits: paBits, write: write, execute: execute, cachePolicy: cachePolicy)
    guard leaf != 0 else { return false }
    return root.insert(virtual: virtual, physical: physical, leaf: leaf)
  }

  public mutating func insert(virtual: UInt64, physical: UInt64, write: Bool, execute: Bool) -> Bool
  {
    insertCached(
      virtual: virtual, physical: physical, write: write, execute: execute, cachePolicy: .writeBack)
  }

  /// Read the published leaf back through the walk, for composition audit.
  /// nil when the address is unmapped or the path is corrupt.
  public func leaf(_ va: UInt64) -> UInt64? {
    root.leafValue(va)
  }
}

/// Finished descriptors, not a runnable process or a PCID allocation.
public struct X64FinishedUserRoot: ~Copyable {
  public let physical: UInt64
  public let la57: Bool
  fileprivate init(physical: UInt64, la57: Bool) {
    self.physical = physical
    self.la57 = la57
  }
}
