internal import _Volatile

/// Overwrite secret bytes through volatile stores so the compiler cannot
/// prove the last writes dead and eliminate them. The caller owns the range
/// and passes stable kernel memory; this is erasure, not synchronization.
public func volatileZeroBytes(_ bytes: UnsafeMutableRawBufferPointer) {
  guard let base = bytes.baseAddress else { return }
  for offset in 0..<bytes.count {
    VolatileMappedRegister<UInt8>(unsafeBitPattern: UInt(bitPattern: base + offset)).store(0)
  }
}
