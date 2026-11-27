import KCore

// Appendix A.1 memory-map entries read from the same physical byte source
// the ACPI tables are read from. The boot layer validates the map's order
// and disjointness before this composition stage; this helper answers only
// ownership evidence: whether one entry of the requested kind covers the
// whole extent exactly.

/// Whether one entry of kind `kind` in the memory map at physical address
/// `mapAddress` covers every byte of `[physical, physical + width)`. The
/// cover must be one entry, not a union, so no boundary inside the extent
/// can change ownership. Malformed or truncated map storage is no cover.
@_semantics("tarwin.context.any")
public func physicalMemoryMapCovers<S: ByteSource>(
  _ bytes: S, mapAddress: UInt64, mapCount: UInt64, kind: UInt32, physical: UInt64,
  width: UInt64
) -> Bool {
  guard width != 0, physical <= UInt64.max - (width - 1),
    mapAddress <= bytes.byteCount(), mapCount <= (bytes.byteCount() - mapAddress) / 32
  else { return false }
  let end = physical + width
  var index: UInt64 = 0
  while index < mapCount {
    let at = mapAddress + index * 32
    let base = little(bytes, at: at, bytes: 8)
    let length = little(bytes, at: at + 8, bytes: 8)
    let entryKind = UInt32(truncatingIfNeeded: little(bytes, at: at + 16, bytes: 4))
    if length != 0, base <= UInt64.max - length {
      let entryEnd = base + length
      if entryKind == kind, physical >= base, end <= entryEnd { return true }
    }
    index += 1
  }
  return false
}
