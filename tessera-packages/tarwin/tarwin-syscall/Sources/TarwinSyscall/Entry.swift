/// Return whether a system-call instruction address is inside the verified
/// executable LibTessera mapping.
///
/// The architecture entry provider supplies the address of the entry
/// instruction itself, not its return PC. VM supplies the verified executable
/// mapping, which must be only the executable LibTessera span rather than the
/// containing image or data. A valid origin uses a two- or four-byte entry
/// instruction whose full width lies in `[start, end)`.
///
/// - Parameters:
///   - instruction: Address of the trap or syscall instruction.
///   - width: Width of that instruction in bytes.
///   - start: Inclusive base of the executable LibTessera mapping.
///   - end: Exclusive end of the executable LibTessera mapping.
public func syscallOriginAllowed(
  _ instruction: UInt64, _ width: UInt64, _ start: UInt64, _ end: UInt64
) -> Bool {
  if width != 2 && width != 4 { return false }
  if start >= end || instruction < start || instruction >= end { return false }
  return width <= end - instruction
}

/// Return the byte count of the user-memory argument tail block.
///
/// Appendix A.3 stores direct argument words in registers and places the
/// remaining words in an aligned user-memory block. `registerCount` is trusted
/// architecture metadata and `slots` is the trusted call signature, never user
/// input. When the signature fits entirely in registers the result is zero;
/// otherwise the final direct register carries the tail-block address, so the
/// block contains `slots - registerCount + 1` eight-byte words.
public func syscallTailBytes(_ slots: UInt32, _ registerCount: UInt32) -> UInt64 {
  if slots <= registerCount { return 0 }
  return (UInt64(slots) - UInt64(registerCount) + 1) * 8
}

/// Return whether an argument tail block is aligned and wholly inside the
/// caller's user address range.
///
/// Tail blocks are arrays of eight-byte argument slots, unlike arbitrary byte
/// buffers. Both the base address and byte count must be eight-byte aligned,
/// the base must lie in `[first, end)`, and the full extent must finish at or
/// before `end` without overflow. A zero-length block is not a valid tail
/// block because a call that fits in registers must not present one.
public func syscallTailInRange(_ address: UInt64, _ bytes: UInt64, _ first: UInt64, _ end: UInt64)
  -> Bool
{
  if bytes == 0 || (bytes & 7) != 0 { return false }
  if (address & 7) != 0 || address < first || address >= end { return false }
  return bytes <= end - address
}

/// Pack an error code and subsystem identifier into a system-call status
/// word.
///
/// Status zero is success and is represented specially so a successful call
/// never acquires a nonzero subsystem watermark. For a nonzero error code the
/// low 32 bits carry `code` and bits 32...47 carry `subsystem`; the remaining
/// high bits are zero.
public func syscallStatus(_ code: UInt32, _ subsystem: UInt16) -> UInt64 {
  if code == 0 { return 0 }
  return UInt64(code) | (UInt64(subsystem) << 32)
}

/// Return whether a byte-granular user buffer is wholly inside the caller's
/// user address range.
///
/// Arbitrary user buffers are byte granular, unlike syscall argument blocks.
/// A zero-length buffer performs no access, so its address need not be valid.
/// For a nonempty buffer the range itself must be well formed, the base must
/// lie in `[first, end)`, and the full extent must finish at or before `end`
/// without overflow.
public func userBufferInRange(_ address: UInt64, _ bytes: UInt64, _ first: UInt64, _ end: UInt64)
  -> Bool
{
  if bytes == 0 { return true }
  guard first < end, address >= first, address < end else { return false }
  return bytes <= end - address
}
