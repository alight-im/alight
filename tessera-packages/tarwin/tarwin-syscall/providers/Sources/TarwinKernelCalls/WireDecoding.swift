/// LibTessera wire structs are little-endian byte layouts, never Swift tuple
/// or struct layouts. These helpers are internal to the kernel-call providers.
// Invariant: The caller passes an offset with eight bytes of `bytes` at or
// after it.
func wireUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<8 { unsafe value |= UInt64(bytes[offset + i]) << UInt64(i * 8) }
  return value
}

// Invariant: The caller passes an offset with four bytes of `bytes` at or after
// it.
func wireUInt32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  var value: UInt32 = 0
  for i in 0..<4 { unsafe value |= UInt32(bytes[offset + i]) << UInt32(i * 8) }
  return value
}

/// Copy an Appendix A.3 system-call argument tail word by word through the
/// context's fault-recoverable byte input. The dispatcher has already proved
/// the tail's alignment and user-range containment; this performs the copy
/// before `invoke` can inspect or act on the argument words.
// Invariant: `into` is the dispatcher's kernel scratch. A user address is
// never made a pointer here; every byte comes through the context's copy.
@inlinable
func copyTailWordsThroughBytes(
  from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>,
  readBytes: (UInt64, UnsafeMutableRawBufferPointer) -> Bool
) -> Bool {
  for index in destination.indices {
    var bytes = InlineArray<8, UInt8>(repeating: 0)
    let copied = withUnsafeMutableBytes(of: &bytes) { raw in
      unsafe readBytes(address + UInt64(index) * 8, raw)
    }
    guard copied else { return false }
    var word: UInt64 = 0
    for byte in 0..<8 { word |= UInt64(bytes[byte]) << UInt64(byte * 8) }
    unsafe destination[index] = word
  }
  return true
}

/// Validate the tags of a copied parent-supplied StartupEntry list. Tags 1
/// and 2 are minted only by the Launcher, 15...4095 are reserved for Tessera,
/// and zero is not a StartupTag. Validation intentionally does not resolve
/// the handles: authority is checked when the launch boundary moves the exact
/// copied handle values out of the caller's table.
// Invariant: `bytes.count` is a multiple of 16 (the guard below) and `at`
// advances by 16 below it, so the four bytes read at `at` are inside `bytes`.
func validParentStartupEntries(_ bytes: UnsafeRawBufferPointer) -> Bool {
  guard bytes.count % 16 == 0 else { return false }
  var at = 0
  while at < bytes.count {
    let tag = unsafe wireUInt32(bytes, at: at)
    // Fixed startup authorities are minted by the Launcher, not inherited
    // from parent-controlled handles: System/Presence, the container and
    // bundle nodes, the entitlement and launch-info Memory objects, the
    // private parent channel, the job and the executable node. A parent may
    // redirect the three standard byte streams and use the application tag
    // range; accepting any other fixed tag would let the parent counterfeit
    // launcher-owned authority in the child's Startup message.
    guard (tag >= 9 && tag <= 11) || tag >= 4096 else { return false }
    at += 16
  }
  return true
}
