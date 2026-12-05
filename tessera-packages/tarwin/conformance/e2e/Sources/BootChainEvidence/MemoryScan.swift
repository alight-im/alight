/// Page-granule memory spans the host evaluator asks QEMU to save while it
/// looks for the kernel's boot-record word.
public enum KernelMemoryScan {
  /// The span covering `start ..< start + count`, clipped to memory
  /// `base ..< end` and aligned down to `granule` for the page-at-a-time
  /// stage-word scan. The count may be arbitrarily large and the start may be
  /// a high half kernel address: clipping happens before addition, so neither
  /// can overflow the address arithmetic. Nil when the span cannot hold a
  /// granule-aligned page scan of the memory range.
  public static func range(start: UInt64, count: UInt64, memoryBase base: UInt64,
    memoryEnd end: UInt64, granule: UInt64) -> (offset: UInt64, length: UInt64)?
  {
    guard count > 0, granule > 0, base < end, base % granule == 0, start < end else { return nil }
    let requestedEnd = count > UInt64.max - start ? UInt64.max : start + count
    guard requestedEnd > base else { return nil }
    let clippedStart = max(start, base)
    let clippedEnd = min(requestedEnd, end)
    guard clippedStart < clippedEnd else { return nil }
    let offset = clippedStart - clippedStart % granule
    guard clippedEnd > offset else { return nil }
    return (offset, clippedEnd - offset)
  }
}
