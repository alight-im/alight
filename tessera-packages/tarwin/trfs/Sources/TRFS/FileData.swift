/// Positional file data I/O over the snapshot volume's authenticated page
/// operations. The caller supplies one private 4 KiB merge page. It must be
/// disjoint from the volume scratch page, the source bytes and the destination;
/// kernel composition owns that exclusion and the mapping locks around writes.
///
/// A range write is one transaction: every page, mapping and the length
/// become visible through one anchor flip, and a backend failure publishes
/// none of the range. A scatter/gather write is one range.
/// LibTessera File.allocate option bits. They are modes despite their flag
/// encoding: TRFS rejects a request that combines punch-hole and zero-range.
public enum TrfsAllocateOptions {
  /// Logically remove the bytes of a range. In v1 removal is canonical zero publication.
  public static let punchHole: UInt32 = 1 << 0
  /// Write logical zeros over a range while preserving the same allocation semantics as punch-hole.
  public static let zeroRange: UInt32 = 1 << 1
  /// Every mode bit understood by this implementation.
  public static let mask: UInt32 = punchHole | zeroRange
}

/// Stateless positional byte-range operations over authenticated TRFS file pages.
///
/// These functions are the composition point used by File objects. They keep
/// partial-page merging in caller-owned storage, make append an atomic EOF
/// reservation under the mount lock and publish each mutation as one anchor
/// transaction rather than as independent page operations.
public enum TrfsFileData {
  // Invariant: merge and I/O buffers are pinned, disjoint and live; checked bounds confine every slice.
  private static func disjoint(
    _ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer
  ) -> Bool {
    guard let ab = a.baseAddress, let bb = b.baseAddress else { return unsafe a.isEmpty || b.isEmpty }
    let x = UInt64(UInt(bitPattern: ab)), y = UInt64(UInt(bitPattern: bb))
    if x <= y { return y - x >= UInt64(a.count) }
    return x - y >= UInt64(b.count)
  }

  /// Whether input bytes are disjoint from the private merge page, the
  /// write-boundary shape the namespace revalidates when its fill closure
  /// copies from caller memory rather than from one already pinned buffer.
  static func disjointForWrite(
    _ bytes: UnsafeRawBufferPointer, _ mergePage: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe disjoint(bytes, .init(mergePage))
  }

  /// Write bytes at an exact position, growing sparsely when the position is
  /// beyond EOF. Partial leading/trailing pages are read-modify-write merges.
  /// Returns the byte count only when the whole requested range was published.
  // Invariant: merge and I/O buffers are pinned, disjoint and live; checked bounds confine every slice.
  public static func write<M: TrfsMedia>(
    volume: inout TrfsVolume<M>, file: UInt64, offset: UInt64,
    bytes: UnsafeRawBufferPointer, mergePage: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard mergePage.count == 4096, unsafe mergePage.baseAddress != nil,
      unsafe disjoint(bytes, .init(mergePage)), let root = volume.snapshot,
      let size = volume.length(file, in: root)
    else { return nil }
    if unsafe bytes.isEmpty { return 0 }
    // Publication-failure classification belongs to this attempted mutation,
    // even if a read-modify-write merge fails before its first copy-on-write page.
    volume.beginMutation()
    // UInt64.max is File.write's append position. The mount owner serializes
    // this whole call, so reading EOF here is the atomic append reservation;
    // no independent file-position state exists or is needed.
    let start = offset == .max ? size : offset
    guard UInt64(bytes.count) <= UInt64.max - start else { return nil }
    guard
      unsafe volume.writeRange(
        file, start: start, count: bytes.count, mergePage: mergePage,
        fill: { offset, page in
          unsafe page.copyMemory(
            from: UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + page.count)]))
          return true
        })
    else { return nil }
    return bytes.count
  }

  /// Scatter/gather write. The caller supplies the buffer-list storage and
  /// every buffer pin; the list itself is kernel-readable memory validated by
  /// the syscall/object layer before this composition runs. Buffers are one
  /// concatenated positional range, with UInt64.max still meaning append.
  // Invariant: merge and I/O buffers are pinned, disjoint and live; checked bounds confine every slice.
  public static func write<M: TrfsMedia>(
    volume: inout TrfsVolume<M>, file: UInt64, offset: UInt64,
    buffers: UnsafeBufferPointer<UnsafeRawBufferPointer>, mergePage: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard mergePage.count == 4096, unsafe mergePage.baseAddress != nil, let root = volume.snapshot,
      let size = volume.length(file, in: root)
    else { return nil }
    var total = 0
    var inputIterator = unsafe buffers.makeIterator()
    while let bytes = unsafe inputIterator.next() {
      guard unsafe disjoint(bytes, .init(mergePage)), bytes.count <= Int.max - total else { return nil }
      total += bytes.count
    }
    if total == 0 { return 0 }
    volume.beginMutation()
    let start = offset == .max ? size : offset
    guard UInt64(total) <= UInt64.max - start else { return nil }
    // `fill` is asked for rising offsets, so one cursor walks the list once.
    var buffer = 0
    var consumed = 0
    guard
      unsafe volume.writeRange(
        file, start: start, count: total, mergePage: mergePage,
        fill: { _, page in
          var filled = 0
          while filled < page.count {
            while unsafe consumed == buffers[buffer].count {
              buffer += 1
              consumed = 0
            }
            let n = unsafe min(page.count - filled, buffers[buffer].count - consumed)
            unsafe UnsafeMutableRawBufferPointer(rebasing: page[filled..<(filled + n)]).copyMemory(
              from: UnsafeRawBufferPointer(rebasing: buffers[buffer][consumed..<(consumed + n)]))
            filled += n
            consumed += n
          }
          return true
        })
    else { return nil }
    return total
  }

  /// Allocate, punch or zero one nonzero byte range without changing EOF.
  /// TRFS v1 has no interior extent deletion or space reclamation, so
  /// punch-hole and zero-range both publish canonical zero pages over the live byte range;
  /// preallocation publishes full zero pages only for holes. Existing nonzero
  /// data is never rewritten by preallocation. Each allocate operation is one
  /// anchor transaction, however many holes or pages it covers.
  // Invariant: merge and I/O buffers are pinned, disjoint and live; checked bounds confine every slice.
  public static func allocate<M: TrfsMedia>(
    volume: inout TrfsVolume<M>, file: UInt64, offset: UInt64, length: UInt64,
    options: UInt32, mergePage: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard mergePage.count == 4096, unsafe mergePage.baseAddress != nil,
      options & ~TrfsAllocateOptions.mask == 0,
      options & TrfsAllocateOptions.punchHole == 0
        || options & TrfsAllocateOptions.zeroRange == 0,
      length != 0, length <= UInt64.max - offset,
      let root = volume.snapshot, let size = volume.length(file, in: root)
    else { return false }
    volume.beginMutation()
    let end = offset + length
    if options == 0 {
      return volume.allocateZeroPageHoles(file, first: offset / 4096, last: (end - 1) / 4096)
    }

    // Punch-hole and zero-range have no bytes to change beyond EOF. The
    // in-file part is one positional range transaction: bytes outside the
    // exact caller range keep their previous contents through the private
    // merge page, and a power cut or backend failure cannot expose a prefix
    // of the zeroed range.
    guard offset < size else { return true }
    let zeroEnd = min(end, size)
    return unsafe volume.zeroRange(
      file, start: offset, count: zeroEnd - offset, mergePage: mergePage)
  }

  /// Read a positional range. The result is short at EOF. An integrity or
  /// media failure is an error for the range, never a fabricated short EOF;
  /// the failing page is not copied even partially into the destination.
  // Invariant: merge and I/O buffers are pinned, disjoint and live; checked bounds confine every slice.
  public static func read<M: TrfsMedia>(
    volume: borrowing TrfsVolume<M>, file: UInt64, offset: UInt64,
    into bytes: UnsafeMutableRawBufferPointer, mergePage: UnsafeMutableRawBufferPointer,
    in root: TrfsSnapshot
  ) -> Int? {
    guard mergePage.count == 4096, unsafe mergePage.baseAddress != nil,
      unsafe disjoint(.init(bytes), .init(mergePage)), let size = volume.length(file, in: root)
    else { return nil }
    if unsafe bytes.isEmpty || offset >= size { return 0 }
    let available = min(UInt64(bytes.count), size - offset)
    var done = 0
    while UInt64(done) < available {
      let position = offset + UInt64(done)
      let index = position / 4096
      let interior = Int(position % 4096)
      let count = min(4096 - interior, Int(available) - done)
      guard unsafe volume.readPage(file, index: index, in: root, into: mergePage) != nil else {
        return nil
      }
      unsafe UnsafeMutableRawBufferPointer(rebasing: bytes[done..<(done + count)])
        .copyMemory(
          from: UnsafeRawBufferPointer(rebasing: mergePage[interior..<(interior + count)]))
      done += count
    }
    return done
  }

  /// Scatter/gather read. EOF stops the concatenated range once; zero-length
  /// buffers are legal. A media or integrity failure rejects the operation
  /// rather than being reshaped into end-of-file.
  // Invariant: merge and I/O buffers are pinned, disjoint and live; checked bounds confine every slice.
  public static func read<M: TrfsMedia>(
    volume: borrowing TrfsVolume<M>, file: UInt64, offset: UInt64,
    buffers: UnsafeBufferPointer<UnsafeMutableRawBufferPointer>,
    mergePage: UnsafeMutableRawBufferPointer, in root: TrfsSnapshot
  ) -> Int? {
    var total = 0
    var outputIterator = unsafe buffers.makeIterator()
    while let bytes = unsafe outputIterator.next() {
      guard UInt64(total) <= UInt64.max - offset else { return nil }
      let position = offset + UInt64(total)
      guard let n = unsafe read(
        volume: volume, file: file, offset: position, into: bytes, mergePage: mergePage,
        in: root), n <= Int.max - total
      else { return nil }
      total += n
      if n < bytes.count { break }
    }
    return total
  }
}
