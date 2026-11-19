/// Transfer the 64-byte seed into the TBIB fields and clear the source.
///
/// The caller must independently establish the seed's freshness, entropy and
/// provenance. `seed` is exclusive and disjoint from `info`; it may be
/// unaligned. A wrong-sized buffer leaves both arguments unchanged. This
/// clears the source buffer but does not erase copies made by the caller.
@unsafe public func transferBootEntropy(_ info: inout BootInfo, seed: UnsafeMutableRawBufferPointer) -> Bool {
  guard seed.count == 64,
    withUnsafeMutableBytes(of: &info, { disjointBootBuffers(UnsafeRawBufferPointer(seed), destination: $0) })
  else { return false }
  func word(_ start: Int) -> UInt64 {
    var value: UInt64 = 0
    for i in 0..<8 { value |= UInt64(seed[start + i]) << UInt64(i * 8) }
    return value
  }
  info.entropy0 = word(0)
  info.entropy1 = word(8)
  info.entropy2 = word(16)
  info.entropy3 = word(24)
  info.entropy4 = word(32)
  info.entropy5 = word(40)
  info.entropy6 = word(48)
  info.entropy7 = word(56)
  for i in seed.indices { seed[i] = 0 }
  return true
}
