import TarwinBoot
import TarwinRandomCore

/// The secure element's hardware entropy source at its native 32-byte
/// command granularity. The mailbox owner lends the mailbox for the lifetime
/// of this value and serializes it with every other command user; this value
/// never copies or retains mailbox state. A part whose entropy command or
/// transport fails is treated as a failed hardware source, not as a source
/// that may silently become trustworthy again.
public struct SecureElementHardwareEntropy<R: SecureElementRegisters> {
  private let mailbox: UnsafeMutablePointer<SecureElementMailbox<R>>
  private var failed = false

  /// The caller keeps `mailbox` pinned and alive until the last use. The
  /// init performs no device access.
  @unsafe public init(mailbox: UnsafeMutablePointer<SecureElementMailbox<R>>) {
    self.mailbox = mailbox
  }

  /// Fill exactly 32 bytes from the element's entropy source and apply the
  /// continuous hardware health test to the sample as four little-endian
  /// 64-bit words. Nil means the caller supplied storage of the wrong size
  /// and no command was issued. Otherwise the output is the complete sample
  /// on `.filled` and zero on failure; command storage is erased on every
  /// path. There is no retry loop here: the mailbox command itself is the
  /// part's bounded entropy operation, and its `noEntropy`, malformed or
  /// transport failure closes the source.
  public mutating func fillSample32(
    into output: UnsafeMutableRawBufferPointer,
    health: inout HardwareEntropyHealth
  ) -> HardwareEntropyFill? {
    guard output.count == 32 else { return nil }
    guard !failed, !health.failed, !mailbox.pointee.stopped else {
      volatileZeroBytes(output)
      return .failed
    }

    var sample = InlineArray<32, UInt8>(repeating: 0)
    var outcome = HardwareEntropyFill.filled
    if !mailbox.pointee.entropy32(into: &sample) {
      failed = true
      health.fail()
      outcome = .failed
    }

    if outcome == .filled {
      withUnsafeBytes(of: &sample) { bytes in
        for wordIndex in 0..<4 {
          var word: UInt64 = 0
          for byte in 0..<8 {
            word |= UInt64(bytes[wordIndex * 8 + byte]) << UInt64(byte * 8)
          }
          if !health.admit(word) { outcome = .failed }
        }
      }
    }

    if outcome == .filled {
      withUnsafeBytes(of: &sample) { bytes in
        for index in 0..<32 { output[index] = bytes[index] }
      }
    } else {
      volatileZeroBytes(output)
    }
    withUnsafeMutableBytes(of: &sample) { volatileZeroBytes($0) }
    return outcome
  }
}
