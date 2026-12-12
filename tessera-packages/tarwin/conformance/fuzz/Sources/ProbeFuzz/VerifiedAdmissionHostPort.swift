// Host link composition for the verified-admission fuzz target. The verified
// probe product contains the native helper entries, whose architecture port
// owns `tarwin_probe_current_frame` in a kernel. This host fuzzer never enters
// a native probe image; as in the verified package's own host tests, the empty
// answer proves no hit is running while satisfying that one port symbol.
@_cdecl("tarwin_probe_current_frame")
func probeFuzzCurrentFrame() -> UnsafeMutableRawPointer? { nil }
