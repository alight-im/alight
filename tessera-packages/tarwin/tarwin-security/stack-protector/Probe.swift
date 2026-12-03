// A kernel frame with a stack buffer. The gate compiles it with the kernel's
// flags and requires the object to compare against the guard, which proves
// those flags produce protected frames rather than declaring that they do.

@inline(never)
private func fillProbe(_ bytes: UnsafeMutablePointer<UInt8>, _ count: Int) {
  for index in 0..<count { bytes[index] = UInt8(truncatingIfNeeded: index) }
}

public func stackProtectorProbe(_ count: Int) -> UInt8 {
  withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 64) { buffer in
    fillProbe(buffer.baseAddress!, count)
    return buffer[count & 63]
  }
}
