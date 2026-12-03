/// Bucket choice for the fixed-slot hash indexes of the IPC tables.
///
/// Every table keeps its chains in caller-supplied storage of any size, so a
/// key has to be reduced to `0..<slots`. A remainder costs one 64-bit
/// division for each chain touched, and a synchronous call touches more than a
/// dozen chains on its way in and out (Tarwin §16.4.4 allows 0.6 µs for the
/// whole round trip). The reduction below takes the high half of a 64×64
/// multiplication instead: it maps a well-mixed key uniformly onto any slot
/// count without dividing.

/// Split-mix a boot-unique identifier. Identifiers come from allocators that
/// hand out dense, low-entropy values; the reduction below reads the high
/// bits, so they must depend on every input bit.
@inlinable
public func mixedIdentifier(_ key: UInt64) -> UInt64 {
  var x = key &+ 0x9e37_79b9_7f4a_7c15
  x = (x ^ (x >> 30)) &* 0xbf58_476d_1ce4_e5b9
  x = (x ^ (x >> 27)) &* 0x94d0_49bb_1331_11eb
  return x ^ (x >> 31)
}

/// Map an already mixed 64-bit value onto `0..<slots`. `slots` must be
/// positive; the result is always in range.
@inlinable
public func reducedBucket(_ mixed: UInt64, slots: Int) -> Int {
  Int(truncatingIfNeeded: mixed.multipliedFullWidth(by: UInt64(truncatingIfNeeded: slots)).high)
}

/// The bucket of one identifier in a table of `slots` fixed slots.
@inlinable
public func fixedBucket(_ key: UInt64, slots: Int) -> Int {
  reducedBucket(mixedIdentifier(key), slots: slots)
}
