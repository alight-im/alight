/// Positional file data I/O over the snapshot volume's authenticated page
/// operations. The caller supplies one private 4 KiB merge page. It must be
/// disjoint from the volume scratch page, the source bytes and the destination;
/// kernel composition owns that exclusion and the mapping locks around writes.
///
/// A range write is not one namespace transaction. Every page is still
/// atomically visible through its own anchor flip; a backend failure stops the
/// range rather than publishing a torn page or inventing a byte count.
/// LibTessera File.allocate option bits. They are modes despite their flag
/// encoding: TRFS rejects a request that combines punch-hole and zero-range.
public enum TrfsAllocateOptions {
  public static let punchHole: UInt32 = 1 << 0
  public static let zeroRange: UInt32 = 1 << 1
  public static let mask: UInt32 = punchHole | zeroRange
}

public enum TrfsFileData {
  private static func disjoint(
    _ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer
  ) -> Bool {
    guard let ab = a.baseAddress, let bb = b.baseAddress else { return a.isEmpty || b.isEmpty }
    let x = UInt64(UInt(bitPattern: ab)), y = UInt64(UInt(bitPattern: bb))
    if x <= y { return y - x >= UInt64(a.count) }
    return x - y >= UInt64(b.count)
  }

  /// Write bytes at an exact position, growing sparsely when the position is
  /// beyond EOF. Partial leading/trailing pages are read-modify-write merges;
  /// full interior pages go directly to the copy-on-write page publisher.
  /// Returns the byte count only when the whole requested range completed.
  public static func write<M: TrfsMedia>(
    volume: inout TrfsVolume<M>, file: UInt64, offset: UInt64,
    bytes: UnsafeRawBufferPointer, mergePage: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard mergePage.count == 4096, mergePage.baseAddress != nil,
      disjoint(bytes, .init(mergePage)), let root = volume.snapshot,
      let size = volume.length(file, in: root)
    else { return nil }
    if bytes.isEmpty { return 0 }
    // Publication-failure classification belongs to this attempted mutation,
    // even if a read-modify-write merge fails before its first copy-on-write page.
    volume.beginMutation()
    // UInt64.max is File.write's append position. The mount owner serializes
    // this whole call, so reading EOF here is the atomic append reservation;
    // no independent file-position state exists or is needed.
    let start = offset == .max ? size : offset
    guard UInt64(bytes.count) <= UInt64.max - start else { return nil }
    var done = 0
    while done < bytes.count {
      let position = start + UInt64(done)
      let index = position / 4096
      let interior = Int(position % 4096)
      let count = min(4096 - interior, bytes.count - done)
      let input = UnsafeRawBufferPointer(rebasing: bytes[done..<(done + count)])
      if interior == 0 && count == 4096 {
        guard volume.writePage(file, index: index, bytes: input) else { return nil }
      } else {
        guard let current = volume.snapshot,
          volume.readPage(file, index: index, in: current, into: mergePage) != nil
        else { return nil }
        UnsafeMutableRawBufferPointer(rebasing: mergePage[interior..<(interior + count)])
          .copyMemory(from: input)
        let pageStart = index * 4096
        let validInFile = pageStart >= size ? 0 : Int(min(UInt64(4096), size - pageStart))
        // Publish exactly the live file prefix plus the bytes this write
        // covers, never the rest of a partial EOF page. Publishing all 4096
        // bytes for an interior write would make writeFrame raise EOF to the
        // page boundary even though the caller never wrote those bytes.
        let publishCount = max(interior + count, validInFile)
        guard volume.writePage(
          file, index: index,
          bytes: UnsafeRawBufferPointer(rebasing: mergePage[..<publishCount]))
        else { return nil }
      }
      done += count
    }
    return done
  }

  /// Scatter/gather write. The caller supplies the buffer-list storage and
  /// every buffer pin; the list itself is kernel-readable memory validated by
  /// the syscall/object layer before this composition runs. Buffers are one
  /// concatenated positional range, with UInt64.max still meaning append.
  public static func write<M: TrfsMedia>(
    volume: inout TrfsVolume<M>, file: UInt64, offset: UInt64,
    buffers: UnsafeBufferPointer<UnsafeRawBufferPointer>, mergePage: UnsafeMutableRawBufferPointer
  ) -> Int? {
    var total = 0
    for bytes in buffers {
      let position: UInt64
      if offset == .max {
        position = .max
      } else {
        guard UInt64(total) <= UInt64.max - offset else { return nil }
        position = offset + UInt64(total)
      }
      guard let n = write(
        volume: &volume, file: file, offset: position, bytes: bytes, mergePage: mergePage),
        n == bytes.count, n <= Int.max - total
      else { return nil }
      total += n
    }
    return total
  }

  /// Allocate, punch or zero one byte range without changing EOF. TRFS v1
  /// has no interior extent deletion or space reclamation, so punch-hole and
  /// zero-range both publish canonical zero pages over the live byte range;
  /// preallocation publishes full zero pages only for holes. Existing nonzero
  /// data is never rewritten by preallocation. Allocation holes are grouped
  /// into one anchor transaction per contiguous run, while zeroing an existing
  /// range is page-atomic like other positional writes.
  public static func allocate<M: TrfsMedia>(
    volume: inout TrfsVolume<M>, file: UInt64, offset: UInt64, length: UInt64,
    options: UInt32, mergePage: UnsafeMutableRawBufferPointer
  ) -> Bool {
    guard mergePage.count == 4096, mergePage.baseAddress != nil,
      options & ~TrfsAllocateOptions.mask == 0,
      options & TrfsAllocateOptions.punchHole == 0
        || options & TrfsAllocateOptions.zeroRange == 0,
      length == 0 || length <= UInt64.max - offset,
      let root = volume.snapshot, let size = volume.length(file, in: root)
    else { return false }
    if length == 0 { return true }
    volume.beginMutation()
    let end = offset + length
    if options == 0 {
      let first = offset / 4096
      let last = (end - 1) / 4096
      var index = first
      while index <= last {
        guard let mapped = volume.pageIsMapped(file, index: index, in: root) else { return false }
        if mapped {
          if index == last { break }
          index += 1
          continue
        }
        var count: UInt64 = 1
        while index + count <= last {
          guard let nextMapped = volume.pageIsMapped(file, index: index + count, in: root)
          else { return false }
          if nextMapped { break }
          count += 1
        }
        guard volume.allocateZeroPages(file, first: index, count: count) else { return false }
        if index + count > last { break }
        index += count
      }
      return true
    }

    // Punch-hole and zero-range have no bytes to change beyond EOF. The
    // in-file part is overwritten with zeros while bytes outside the exact
    // caller range keep their previous contents through the private merge page.
    guard offset < size else { return true }
    let zeroEnd = min(end, size)
    var position = offset
    while position < zeroEnd {
      let index = position / 4096
      let interior = Int(position % 4096)
      let count64 = min(UInt64(4096 - interior), zeroEnd - position)
      let count = Int(count64)
      guard volume.readPage(file, index: index, in: root, into: mergePage) != nil else {
        return false
      }
      for i in interior..<(interior + count) { mergePage[i] = 0 }
      let pageStart = index * 4096
      let valid = Int(min(UInt64(4096), size - pageStart))
      guard volume.writePage(
        file, index: index,
        bytes: UnsafeRawBufferPointer(rebasing: mergePage[..<valid]))
      else { return false }
      position += UInt64(count)
    }
    return true
  }

  /// Read a positional range. The result is short at EOF. An integrity or
  /// media failure is an error for the range, never a fabricated short EOF;
  /// the failing page is not copied even partially into the destination.
  public static func read<M: TrfsMedia>(
    volume: borrowing TrfsVolume<M>, file: UInt64, offset: UInt64,
    into bytes: UnsafeMutableRawBufferPointer, mergePage: UnsafeMutableRawBufferPointer,
    in root: TrfsSnapshot
  ) -> Int? {
    guard mergePage.count == 4096, mergePage.baseAddress != nil,
      disjoint(.init(bytes), .init(mergePage)), let size = volume.length(file, in: root)
    else { return nil }
    if bytes.isEmpty || offset >= size { return 0 }
    let available = min(UInt64(bytes.count), size - offset)
    var done = 0
    while UInt64(done) < available {
      let position = offset + UInt64(done)
      let index = position / 4096
      let interior = Int(position % 4096)
      let count = min(4096 - interior, Int(available) - done)
      guard volume.readPage(file, index: index, in: root, into: mergePage) != nil else {
        return nil
      }
      UnsafeMutableRawBufferPointer(rebasing: bytes[done..<(done + count)])
        .copyMemory(
          from: UnsafeRawBufferPointer(rebasing: mergePage[interior..<(interior + count)]))
      done += count
    }
    return done
  }

  /// Scatter/gather read. EOF stops the concatenated range once; zero-length
  /// buffers are legal. A media or integrity failure rejects the operation
  /// rather than being reshaped into end-of-file.
  public static func read<M: TrfsMedia>(
    volume: borrowing TrfsVolume<M>, file: UInt64, offset: UInt64,
    buffers: UnsafeBufferPointer<UnsafeMutableRawBufferPointer>,
    mergePage: UnsafeMutableRawBufferPointer, in root: TrfsSnapshot
  ) -> Int? {
    var total = 0
    for bytes in buffers {
      guard UInt64(total) <= UInt64.max - offset else { return nil }
      let position = offset + UInt64(total)
      guard let n = read(
        volume: volume, file: file, offset: position, into: bytes, mergePage: mergePage,
        in: root), n <= Int.max - total
      else { return nil }
      total += n
      if n < bytes.count { break }
    }
    return total
  }
}
