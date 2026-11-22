// A frame with a stack buffer, compiled with the stack protector on (the
// rest of the probe's own code is not: `probe_main` is live across the
// guard's installation).  Writing `count` bytes into the 64-byte buffer
// overruns it when `count` is larger.

@inline(never)
private func fill(_ bytes: UnsafeMutablePointer<UInt8>, _ count: Int) {
  for index in 0..<count { bytes[index] = UInt8(truncatingIfNeeded: index &+ 0x41) }
}

@_cdecl("probe_protected_frame")
public func protectedFrame(_ count: UInt64) -> UInt64 {
  withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { buffer in
    fill(buffer.baseAddress.unsafelyUnwrapped, Int(truncatingIfNeeded: count))
    return UInt64(buffer[0])
  }
}
