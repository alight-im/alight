// The assigned runtime-entry identifiers of TVISA.md section 12.2. The
// loader resolves only known entries (IMAGE-WIRE TLD1 runtime table);
// identifiers not listed here are reserved and fail structural validation.
// Assignment is by TVISA version and never renumbered: this predicate only
// grows with newer trains, it never renames.

/// True when `identifier` is an assigned runtime entry of TVISA.md section
/// 12.2's table. Development entries 0xF000–0xFFFF are assigned; that they
/// are rejected in pipeline builds is a producer-side rule
/// (`TVISA-VFY-0041`), not a property of the identifier space, and the
/// loader learns it through the image's train and profile admission, not
/// here.
func knownRuntimeIdentifier(_ identifier: UInt16) -> Bool {
  switch identifier {
  // heap, reference counting, weak references, exclusivity
  case 0x0001...0x0012,
    // coroutine and async frames
    0x0020...0x0021,
    // unwinding
    0x0030...0x0033,
    // setjmp/longjmp
    0x0040...0x0041,
    // memory operations
    0x0050...0x0053,
    // 128-bit integer division and remainder
    0x0060...0x0065,
    // binary128 arithmetic
    0x0070...0x0082,
    // binary128 conversions
    0x0088...0x0097,
    // 16-byte atomics, engine bridge, stack overflow report
    0x00A0, 0x00A8, 0x00B0,
    // strict binary128 arithmetic mirrors at id + 0x0100
    0x0170...0x0182,
    // development entries
    0xF000...0xFFFF:
    return true
  default:
    break
  }
  // Mathematics: 0x0800 + 4·k + t and its approximate form at 0x0880, with
  // k the instruction index 0...24 and t the type index 0...2; t = 3 is
  // reserved (TVISA.md section 12.4 item 1).
  // Unroll the exact and approximate bases: this predicate is part of the
  // kernel loader's record admission path and cannot allocate even a constant
  // two-element Swift array.
  if identifier >= 0x0800 {
    let offset = identifier - 0x0800
    if offset <= 4 * 24 + 2 && offset % 4 != 3 { return true }
  }
  if identifier >= 0x0880 {
    let offset = identifier - 0x0880
    if offset <= 4 * 24 + 2 && offset % 4 != 3 { return true }
  }
  return false
}
