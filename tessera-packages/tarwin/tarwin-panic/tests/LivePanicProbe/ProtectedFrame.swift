// A frame with a stack buffer, compiled with the stack protector on as
// kernel frames are. Writing `count` bytes into the 64-byte buffer overruns
// it when `count` is larger; the guard check before the return then calls
// `__stack_chk_fail`.

@inline(never)
private func fill(_ bytes: UnsafeMutablePointer<UInt8>, _ count: Int) {
  for index in 0..<count { bytes[index] = UInt8(truncatingIfNeeded: index &+ 0x41) }
}

@inline(never)
public func protectedFrame(_ count: Int) -> UInt8 {
  withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { buffer in
    fill(buffer.baseAddress.unsafelyUnwrapped, count)
    return buffer[0]
  }
}
