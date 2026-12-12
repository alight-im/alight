// §28.5 memory-tag packets for architectures whose stopped memory exposes
// allocation tags. The generic stub owns packet validation and granule
// arithmetic; the machine composition owns translation, tagged-memory
// admission and every architecture tag access. No tag storage is invented
// for an architecture or memory range that the composition does not prove
// is tagged.

/// The AArch64 memory-tag type carried in qMemTags and QMemTags. Type zero
/// is the logical tag already present in a pointer value; only type one is
/// per-granule allocation-tag memory evidence, and Tarwin has no other
/// memory-tag type.
public let debugMemoryTagTypeAllocation: UInt64 = 1

/// The largest tag count one fetch emits. This mirrors the memory-read
/// snapshot bound: the complete reply is assembled before '$', so its cost
/// is fixed and cannot grow with an unbounded debugger length field.
public let debugMemoryTagFetchLimit: UInt64 = 1024

struct DebugMemoryTagSpan {
  let firstGranule: UInt64
  let granules: UInt64
}

/// Compute the granules touched by `[address, address + length)` using the
/// same inclusive-end rule as the architecture memory-tag implementations:
/// a partial first or final granule is still exactly one tagged granule.
/// Zero length touches no granule. Nil means the granule size is not a
/// power-of-two machine quantum or the byte range wraps the address space.
func debugMemoryTagSpan(
  address: UInt64, length: UInt64, granuleBytes: UInt64
) -> DebugMemoryTagSpan? {
  guard granuleBytes != 0, (granuleBytes & (granuleBytes - 1)) == 0 else { return nil }
  if length == 0 {
    return DebugMemoryTagSpan(firstGranule: address & ~(granuleBytes - 1), granules: 0)
  }
  guard length - 1 <= 0xffff_ffff_ffff_ffff - address else { return nil }
  let mask = ~(granuleBytes - 1)
  let first = address & mask
  let last = (address + length - 1) & mask
  return DebugMemoryTagSpan(
    firstGranule: first, granules: (last - first) / granuleBytes + 1)
}

/// Memory tagging is negotiated only when the composition supplies the
/// complete machine interface. A granule quantum without translation or tag
/// accessors is not evidence a debugger may use, and a one-sided access
/// interface would make the wire protocol claim operations the machine
/// cannot perform exactly.
func debugMemoryTaggingAvailable(
  granuleBytes: UInt64,
  maximumTag: UInt8,
  isTagged: ((UInt64) -> Bool)?,
  readTag: ((UInt64) -> UInt8?)?,
  writeTag: ((UInt64, UInt8) -> Bool)?
) -> Bool {
  granuleBytes != 0 && (granuleBytes & (granuleBytes - 1)) == 0 && maximumTag != 0
    && isTagged != nil && readTag != nil && writeTag != nil
}

/// Validate every granule in a memory-tag span before the first tag byte is
/// consumed or changed. Allocation tags exist only where the composition
/// proves the backing memory is tagged; a hole or ordinary untagged memory
/// makes the whole packet an error rather than a partial answer.
func debugMemoryTagSpanTagged(
  _ span: DebugMemoryTagSpan, granuleBytes: UInt64, isTagged: (UInt64) -> Bool
) -> Bool {
  var index: UInt64 = 0
  while index < span.granules {
    if !isTagged(span.firstGranule + index * granuleBytes) { return false }
    index += 1
  }
  return true
}
