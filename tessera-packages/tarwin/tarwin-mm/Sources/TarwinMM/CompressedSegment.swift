import KCore

public enum CompressedCodec: UInt8, Equatable, Sendable {
  case lz4Reclaim = 0
  case zstdLevel1Background = 1
}

public struct CompressedSlot: IntrusiveNode {
  public var listLink = IntrusiveLink()
  fileprivate var serial: UInt64 = 0
  fileprivate var offset = 0, size = 0
  fileprivate var tagged = false
  fileprivate var codec = CompressedCodec.lz4Reclaim
  fileprivate var references: UInt32 = 0
  fileprivate var accessAge: UInt8 = 0
  public init() {}
}

/// A kernel-private backing reference, not a user handle. Never reuse a
/// segment identity, even when reinitializing the same physical frame.
/// Equality is the deduplication key for footprint accounting: clone-shared
/// blocks count once per process no matter how many entries reference them.
public struct CompressedPage: Equatable {
  /// Segment, serial and slot are module-internal index key material. They
  /// are deliberately not public handle interface: callers treat the value as
  /// opaque while owner lookup hashes the exact identity inside TarwinMM.
  let segment, serial: UInt64
  let slot: Int
  public let storedBytes: UInt64
}

private struct SegmentBytes: ByteBuffer {
  let bytes: UnsafeMutableBufferPointer<UInt8>
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
}

/// One wired base page of raw LZ4 blocks. The caller exclusively owns the
/// segment lock, backing page and at most 64 metadata slots. Frame, tags
/// and codec scratch must be pinned and disjoint from each other and storage.
public struct CompressedSegment: ~Copyable {
  private let id: UInt64
  private let storage: UnsafeMutableBufferPointer<UInt8>
  private let slots: UnsafeMutableBufferPointer<CompressedSlot>
  private var free: IntrusiveList<CompressedSlot>
  public private(set) var usedBytes = 0
  private var serial: UInt64 = 0

  public init?(identity: UInt64, storage: UnsafeMutableBufferPointer<UInt8>,
    slots: UnsafeMutableBufferPointer<CompressedSlot>) {
    guard identity != 0, storage.count == 4096 || storage.count == 16384,
      (1...64).contains(slots.count) else { return nil }
    for i in slots.indices { slots[i] = CompressedSlot() }
    guard var list = IntrusiveList(nodes: slots) else { return nil }
    for i in slots.indices.reversed() {
      guard list.prepend(i) else { return nil }
    }
    id = identity
    self.storage = storage
    self.slots = slots
    free = consume list
  }

  private mutating func finishStore(_ result: BlockSize, tagged: Bool, codec: CompressedCodec)
    -> CompressedPage?
  {
    guard result.ok, let i = free.popFirst() else { return nil }
    serial += 1
    slots[i].serial = serial
    slots[i].offset = usedBytes
    slots[i].size = Int(result.count)
    slots[i].tagged = tagged
    slots[i].codec = codec
    slots[i].references = 1
    slots[i].accessAge = 255
    usedBytes += Int(result.count)
    return CompressedPage(segment: id, serial: serial, slot: i, storedBytes: result.count)
  }

  /// The source is frozen under its object lock. Do not recycle its frame
  /// before installing the returned reference and draining all translations.
  /// This is the reclaim-path LZ4 form.
  public mutating func store<S: ByteSource, H: MatchTable>(
    _ frame: S, tagged: Bool, table: inout H
  ) -> CompressedPage? {
    guard frame.byteCount() == frameBytes(UInt64(storage.count), tagged: tagged),
      usedBytes < storage.count, serial != .max, free.first != nil else { return nil }
    // Do not publish a block that costs as much as its resident data page.
    let capacity = min(storage.count - usedBytes, storage.count - 1)
    var tail = SegmentBytes(bytes: .init(start: storage.baseAddress! + usedBytes, count: capacity))
    let result = compressPage(frame, output: &tail, table: &table)
    return finishStore(result, tagged: tagged, codec: .lz4Reclaim)
  }

  /// Background-compaction zstd level 1 form. It is selected only when the
  /// resulting frame fits below one resident page; otherwise the caller keeps
  /// the older LZ4 block.
  public mutating func storeZstd<S: ByteSource, H: MatchTable>(
    _ frame: S, tagged: Bool, table: inout H
  ) -> CompressedPage? {
    guard frame.byteCount() == frameBytes(UInt64(storage.count), tagged: tagged),
      usedBytes < storage.count, serial != .max, free.first != nil else { return nil }
    let capacity = min(storage.count - usedBytes, storage.count - 1)
    var tail = SegmentBytes(bytes: .init(start: storage.baseAddress! + usedBytes, count: capacity))
    let result = zstdLevel1Compress(frame, output: &tail, table: &table)
    return finishStore(result, tagged: tagged, codec: .zstdLevel1Background)
  }

  public func codec(_ ref: CompressedPage) -> CompressedCodec? {
    slot(ref)?.codec
  }

  public func references(_ ref: CompressedPage) -> UInt32? {
    guard let s = slot(ref), s.references != 0 else { return nil }
    return s.references
  }

  /// Copy the immutable compressed frame bytes out of the segment, for swap
  /// write-out. The block stays owned by its referencers; compaction may move
  /// the bytes later, so callers copy them before dropping the object lock.
  public func copyStoredBytes(_ ref: CompressedPage, into output: UnsafeMutableBufferPointer<UInt8>)
    -> Bool
  {
    guard let s = slot(ref), s.references != 0, output.count == s.size else { return false }
    for i in 0..<s.size { output[i] = storage[s.offset + i] }
    return true
  }

  /// Background recompression of one live reclaim-path block. The old block
  /// remains the only published copy until the zstd block is complete; any
  /// failure leaves it intact and cold. Scratch is the full logical frame plus
  /// tags. Recompression is pool maintenance, not use of the page: the zstd
  /// replacement inherits the source block's access age so a long-unused page
  /// remains eligible for swap selection without another aging epoch.
  public mutating func recompressZstd<D: ByteBuffer, H: MatchTable>(
    _ ref: CompressedPage, scratch: inout D, table: inout H
  ) -> CompressedPage? {
    guard let old = slot(ref), old.codec == .lz4Reclaim,
      scratch.byteCount() == frameBytes(UInt64(storage.count), tagged: old.tagged)
    else { return nil }
    let age = old.accessAge
    guard restore(ref, into: &scratch, tagged: old.tagged, recordsAccess: false),
      let replacement = storeZstd(scratch, tagged: old.tagged, table: &table)
    else { return nil }
    if discard(ref) {
      slots[replacement.slot].accessAge = age
      return replacement
    }
    _ = discard(replacement)
    return nil
  }

  private func slot(_ ref: CompressedPage) -> CompressedSlot? {
    guard ref.segment == id, slots.indices.contains(ref.slot),
      slots[ref.slot].serial == ref.serial else { return nil }
    return slots[ref.slot]
  }

  /// Restore into an unpublished exclusive frame (plus packed allocation tags
  /// for tagged pages). Keep the old reference on any failure, including a
  /// failed PTE installation after this method returns.
  public func restore<D: ByteBuffer>(_ ref: CompressedPage, into frame: inout D, tagged: Bool) -> Bool {
    restore(ref, into: &frame, tagged: tagged, recordsAccess: true)
  }

  /// Compressed-block restore implementation. Fault-driven decompression
  /// records use; pool maintenance passes `recordsAccess: false` because
  /// copying bytes between compressed representations must not change the
  /// page's long-unused evidence.
  private func restore<D: ByteBuffer>(
    _ ref: CompressedPage, into frame: inout D, tagged: Bool, recordsAccess: Bool
  ) -> Bool {
    guard let s = slot(ref), s.tagged == tagged else { return false }
    let logical = frameBytes(UInt64(storage.count), tagged: tagged)
    guard frame.byteCount() == logical else { return false }
    let source = SegmentBytes(bytes: .init(start: storage.baseAddress! + s.offset, count: s.size))
    let restored: Bool
    if s.codec == .lz4Reclaim {
      restored = decompressPage(source, stored: UInt64(s.size), output: &frame, logical: logical)
    } else {
      restored = zstdDecompress(source, stored: UInt64(s.size), output: &frame, logical: logical)
    }
    // A successful fault restore is use of the data: the block turns hot for
    // the background compactor even when other referencers keep it compressed.
    if restored && recordsAccess { slots[ref.slot].accessAge = 255 }
    return restored
  }

  /// §13.6 long-unused tracking for the background compactor: the same
  /// saturating-halving aging as resident frames. The aging scan runs on the
  /// reclamation epoch; swap write-out is not use and never refreshes age.
  public borrowing func ageCompressedBlocks() {
    for i in slots.indices where slots[i].references != 0 {
      slots[i].accessAge >>= 1
    }
  }

  /// Coldest reclaim-path block eligible for zstd recompression. zstd blocks
  /// already carry the background codec and never recompress again.
  public borrowing func recompressCandidate(coldThreshold: UInt8) -> CompressedPage? {
    recompressCandidate(coldThreshold: coldThreshold, excluding: 0)
  }

  /// Coldest reclaim-path block eligible for zstd recompression, excluding
  /// slots already tried by the caller. As with swap selection, the fixed
  /// 64-slot scan is bounded independent of object and memory history.
  public borrowing func recompressCandidate(
    coldThreshold: UInt8, excluding visited: UInt64
  ) -> CompressedPage? {
    var best: (slot: Int, age: UInt8)? = nil
    for i in slots.indices
    where slots[i].references != 0 && slots[i].codec == .lz4Reclaim
      && slots[i].accessAge <= coldThreshold
      && visited & (UInt64(1) << UInt64(i)) == 0
    {
      if best == nil || slots[i].accessAge < best!.age { best = (i, slots[i].accessAge) }
    }
    guard let found = best else { return nil }
    return CompressedPage(
      segment: id, serial: slots[found.slot].serial, slot: found.slot,
      storedBytes: UInt64(slots[found.slot].size))
  }

  /// Coldest privately held compressed block eligible for encrypted swap.
  /// The segment has at most 64 fixed slots, so this scan is bounded metadata
  /// work independent of object count, page count and memory size.
  public borrowing func swapCandidate(coldThreshold: UInt8) -> CompressedPage? {
    swapCandidate(coldThreshold: coldThreshold, excluding: 0)
  }

  /// Coldest privately held compressed block eligible for encrypted swap,
  /// excluding slots already tried by the caller. The segment has at most 64
  /// fixed slots, so this scan and the caller's retry loop are bounded
  /// metadata work independent of object count, page count and memory size.
  public borrowing func swapCandidate(
    coldThreshold: UInt8, excluding visited: UInt64
  ) -> CompressedPage? {
    var best: (slot: Int, age: UInt8)? = nil
    for i in slots.indices
    where slots[i].references == 1 && slots[i].accessAge <= coldThreshold
      && visited & (UInt64(1) << UInt64(i)) == 0
    {
      if best == nil || slots[i].accessAge < best!.age { best = (i, slots[i].accessAge) }
    }
    guard let found = best else { return nil }
    return CompressedPage(
      segment: id, serial: slots[found.slot].serial, slot: found.slot,
      storedBytes: UInt64(slots[found.slot].size))
  }

  /// Access age of one live block, for object-space candidate scans that
  /// order compressed blocks by coldness.
  public borrowing func accessAge(_ ref: CompressedPage) -> UInt8? {
    slot(ref)?.accessAge
  }

  /// Whether one block is a cold reclaim-path block eligible for zstd
  /// recompression. zstd blocks already carry the background codec.
  public borrowing func isZstdRecompressCandidate(
    _ ref: CompressedPage, coldThreshold: UInt8
  ) -> Bool {
    guard let s = slot(ref), s.references != 0 else { return false }
    return s.codec == .lz4Reclaim && s.accessAge <= coldThreshold
  }

  /// Compressed blocks are immutable, so object clones may share one block.
  /// Retention is explicit and bounded; the final discard reclaims storage.
  public mutating func retain(_ ref: CompressedPage) -> Bool {
    guard let s = slot(ref), s.references != 0, s.references != .max else { return false }
    slots[ref.slot].references += 1
    return true
  }

  /// Drop one reference. Only the final drop moves the tail down in place;
  /// surviving references name slots, not offsets.
  public mutating func discard(_ ref: CompressedPage) -> Bool {
    guard let s = slot(ref), s.references != 0 else { return false }
    slots[ref.slot].references -= 1
    guard slots[ref.slot].references == 0 else { return true }
    guard free.prepend(ref.slot) else { return false }
    for src in (s.offset + s.size)..<usedBytes { storage[src - s.size] = storage[src] }
    let end = usedBytes - s.size
    for i in end..<usedBytes { storage[i] = 0 }
    for i in slots.indices where slots[i].serial != 0 && slots[i].offset > s.offset {
      slots[i].offset -= s.size
    }
    slots[ref.slot].serial = 0
    usedBytes = end
    return true
  }
}
