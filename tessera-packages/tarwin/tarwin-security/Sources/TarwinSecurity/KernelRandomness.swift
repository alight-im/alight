// Kernel randomness (Tarwin §25.7, decision SE-074). One entropy pool per
// machine feeds every consumer of random bytes: sealed-storage nonces,
// hybrid-signature randomness, stack-protector canaries, key generation and
// the boot-time address-space randomization of section 7.6. The pool is an
// HMAC-DRBG over SHA-256 in the shape of NIST SP 800-90A revision 1: a
// 32-byte key and a 32-byte chaining value, reseeded by mixing new entropy
// into the running state so that absorbing can only ever add entropy and
// never destroy it. Output is produced only after enough entropy has been
// absorbed; before that every draw is refused and writes nothing.
//
// The pool is a value type with no allocation and no platform dependency.
// The kernel keeps the one instance behind its own serialization; the boot
// machinery absorbs the hardware entropy sources of section 5 before the
// first draw, and keeps absorbing as later interrupt-time entropy arrives.

/// The entropy threshold below which no output is produced. Two hundred
/// fifty-six bits match the security strength of every consumer: the
/// 256-bit sealing and wrapping keys, the Ed25519 scalar space and the
/// ML-DSA-65 signing randomness.
public let kernelRandomnessSeedThresholdBytes = 32

/// The most bytes one draw may ask for. Sixty-four KiB is the SP 800-90A
/// per-request maximum of 2^19 bits for HMAC-DRBG; larger requests are
/// refused exactly, because an unbounded request must never turn one draw
/// into unbounded work.
public let kernelRandomnessMaximumRequestBytes = 65_536

/// The machine's entropy pool: an HMAC-DRBG over SHA-256 with absorbed
/// entropy accounting. All output carries full backtracking resistance:
/// every draw rewrites the key and chaining value afterwards, so
/// compromising the state after a draw reveals nothing about bytes drawn
/// before it.
public struct KernelEntropyPool {
  /// The DRBG key, the secret half of the state.
  private var key = InlineArray<32, UInt8>(repeating: 0)
  /// The DRBG chaining value; 0x01 bytes as in SP 800-90A instantiation.
  private var chaining = InlineArray<32, UInt8>(repeating: 1)
  /// Entropy bytes absorbed so far, saturated at the threshold. The count
  /// is a conservative lower bound: absorbing counts input length, not
  /// estimated entropy, so a byte is only ever counted once.
  private var absorbed: Int = 0
  /// Draws served since the last nonempty absorb.
  public private(set) var drawsSinceReseed: UInt64 = 0

  public init() {}

  /// Whether the pool has absorbed enough entropy to serve output.
  public var seeded: Bool {
    absorbed >= kernelRandomnessSeedThresholdBytes
  }

  /// The keyed state rewrite of SP 800-90A: key becomes HMAC of the
  /// chaining value, the step byte and any new input under the old key,
  /// then the chaining value becomes HMAC of itself under the new key,
  /// twice when new input is present. Mixing keyed by the old state means
  /// new input can never weaken entropy already absorbed.
  private mutating func rewrite(step: UInt8, input: UnsafeRawBufferPointer) {
    var stepByte = step
    var mac = withUnsafeBytes(of: &key) { HMACSHA256(key: $0) }
    withUnsafeBytes(of: &chaining) { mac.update($0) }
    withUnsafeBytes(of: &stepByte) { mac.update($0) }
    mac.update(input)
    withUnsafeMutableBytes(of: &key) { mac.finalize(into: $0) }
    mac = withUnsafeBytes(of: &key) { HMACSHA256(key: $0) }
    withUnsafeBytes(of: &chaining) { mac.update($0) }
    withUnsafeMutableBytes(of: &chaining) { mac.finalize(into: $0) }
  }

  /// Absorb `entropy` into the pool. Any byte string may be absorbed at any
  /// time, before or after seeding; mixing can only add entropy. A nonempty
  /// input counts toward the seed threshold and restarts the reseed draw
  /// counter. Absorbing is a state rewrite only: it produces no output and
  /// cannot fail.
  public mutating func absorb(_ entropy: UnsafeRawBufferPointer) {
    rewrite(step: 0x00, input: entropy)
    if !entropy.isEmpty {
      rewrite(step: 0x01, input: entropy)
      if absorbed < kernelRandomnessSeedThresholdBytes {
        absorbed = min(absorbed + entropy.count, kernelRandomnessSeedThresholdBytes)
      }
      drawsSinceReseed = 0
    }
  }

  /// Fill `output` with random bytes. True on success. False — writing
  /// nothing — when the pool has not yet absorbed the seed threshold or
  /// when `output` is longer than `kernelRandomnessMaximumRequestBytes`:
  /// the platform never serves weak randomness and never serves one request
  /// beyond the DRBG's per-request bound. An empty output succeeds
  /// trivially in any state, consuming nothing, because no byte is output.
  public mutating func draw(into output: UnsafeMutableRawBufferPointer) -> Bool {
    if output.isEmpty { return true }
    guard seeded, output.count <= kernelRandomnessMaximumRequestBytes else { return false }
    var written = 0
    while written < output.count {
      var mac = withUnsafeBytes(of: &key) { HMACSHA256(key: $0) }
      withUnsafeBytes(of: &chaining) { mac.update($0) }
      withUnsafeMutableBytes(of: &chaining) { mac.finalize(into: $0) }
      let take = min(32, output.count - written)
      withUnsafeBytes(of: &chaining) { chain in
        for index in 0..<take {
          output[written + index] = chain[index]
        }
      }
      written += take
    }
    // Backtracking resistance: the state is rewritten after every draw, so
    // the state that produced this output no longer exists.
    rewrite(step: 0x00, input: UnsafeRawBufferPointer(start: nil, count: 0))
    drawsSinceReseed += 1
    return true
  }

  /// Overwrite the entire pool state and return it to the unseeded
  /// condition. The kernel's teardown paths call this so a machine that is
  /// going down leaves no live DRBG state behind.
  public mutating func erase() {
    withUnsafeMutableBytes(of: &key) { eraseSecretBytes($0) }
    withUnsafeMutableBytes(of: &chaining) { eraseSecretBytes($0) }
    absorbed = 0
    drawsSinceReseed = 0
  }
}
