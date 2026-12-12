import TarwinNetIPv6

/// RFC 9293 initial-sequence keying material in fixed inline storage
/// (decision NET-174). The secret is four independent 32-bit entropy draws;
/// once drawn it lives in this value for the worker generation. HMAC input
/// is streamed in RFC order, so creating a connection never materializes a
/// concatenated tuple.
struct InitialSequenceSecret {
  private var words: (UInt32, UInt32, UInt32, UInt32)?

  init() {}

  /// The generation's key, drawing and retaining it on first use exactly
  /// where the first outbound connection needs it.
  mutating func mac(entropy: () -> (UInt32, UInt32?)) -> HmacSha256 {
    if words == nil {
      words = (entropy().0, entropy().0, entropy().0, entropy().0)
    }
    guard let words else { preconditionFailure() }
    let key = (words.0.bigEndian, words.1.bigEndian, words.2.bigEndian, words.3.bigEndian)
    return withUnsafeBytes(of: key) { HmacSha256(key: PacketBytes($0)) }
  }
}

/// RFC 9293 section 3.4.1: a four-microsecond clock plus keyed PRF output
/// for local address, local port, remote address and remote port, each in
/// network order.
func computeInitialSequence(
  secret: inout InitialSequenceSecret, for path: TcpPath, at now: UInt64,
  entropy: () -> (UInt32, UInt32?)
) -> UInt32 {
  var mac = secret.mac(entropy: entropy)
  mac.update(path.localAddress)
  mac.update(word: path.localPort)
  mac.update(path.remoteAddress)
  mac.update(word: path.remotePort)
  let digest = mac.finish()
  return UInt32(truncatingIfNeeded: now / 4_000) &+ digest.long(at: 0)
}
