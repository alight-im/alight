/// Only bounds into the original immutable snapshot. Structural validity is
/// not evidence of either signature or authority to execute.
public struct HybridEnvelope {
  public let chain: Range<Int>
  public let ed25519: Range<Int>
  public let mldsa65: Range<Int>

  public init?(_ bytes: UnsafeRawBufferPointer, descriptor: Range<Int>) {
    let p = descriptor.lowerBound
    guard p >= 0, descriptor.upperBound <= bytes.count, descriptor.count >= 3382 else { return nil }
    let r = ELFReader(bytes: bytes)
    guard r.u32(p) == 0x3147_5354 else { return nil }
    let n = Int(r.u32(p + 4))
    guard n > 0, descriptor.count == 8 + n + 64 + 3309 else { return nil }
    chain = p + 8..<p + 8 + n
    ed25519 = chain.upperBound..<chain.upperBound + 64
    mldsa65 = ed25519.upperBound..<descriptor.upperBound
  }
}

