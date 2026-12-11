// Memory-entry geometry shared by the macOS and Linux hosted backing
// implementations. A hosted anonymous memory object is made of whole hosted
// pages even when the caller's request ends inside one: the rounding is part
// of the object contract because anonymous backing is zero-filled page
// backing, not a byte-granular heap allocation.

/// The whole-page allocation size of a positive anonymous memory-entry
/// request, or nil when the request is empty, rounding would overflow the
/// hosted byte count, or the rounded extent cannot be represented by the
/// host's signed byte indexing. The last rule is part of the shared contract
/// rather than a Linux implementation detail, so anonymous entries behave
/// identically on both hosted backing implementations. The returned value is
/// always a nonzero multiple of `hostedPageSize`.
func hostedAnonymousMemorySize(_ size: UInt64) -> UInt64? {
  guard size != 0, size <= UInt64.max - (hostedPageSize - 1) else { return nil }
  let rounded = (size + hostedPageSize - 1) / hostedPageSize * hostedPageSize
  return rounded <= UInt64(Int.max) ? rounded : nil
}
