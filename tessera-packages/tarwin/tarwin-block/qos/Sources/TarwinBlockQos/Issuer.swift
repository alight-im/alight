import TarwinBlock
import TarwinBlockWire

/// What a device owner needs from the kernel composition to answer section
/// 20.2's "the issuing thread's QoS" for the thread running the current
/// submission. The composition implements this over its scheduler and job
/// tree; the enforcement here never sees either, so the block layer carries
/// no dependency on them (the same separation as the scheduler's events).
///
/// Both reports are read on the spot, at submission: a thread's effective
/// class changes with every donation it receives or loses (section 12.5),
/// and the command must carry the class the work is done at, not a class
/// cached when the submitter first opened the device.
public protocol BlockQosThreading {
  /// The effective QoS class of the thread running this call, on the
  /// `BlockThreadClass` scale, boosts of priority inheritance and wait
  /// donation included: work a boosted thread does then is the waiter's,
  /// and the I/O it issues is the waiter's I/O (ST-058). Nil where no
  /// thread exists — the boot path before the scheduler runs, or a context
  /// the machine does not attribute to a thread.
  func effectiveClass() -> UInt8?
  /// The I/O ceiling of the running thread's job (section 11.1, `ioRank`),
  /// on the same scale. A job inherits its parent's ceiling as its own
  /// ceiling, so this one number is the whole tree's answer. The value is
  /// required whenever `effectiveClass` is non-nil; a composition that can
  /// name a thread can name its job.
  func ioCeiling() -> UInt8
}

/// The section 20.2 issuer resolution for the kernel's own block client:
/// what `TrfsBlockLink.issuer()` reports. Pure in the threading report, so
/// the device owner's answer is a function of the machine's state at the
/// moment of submission and nothing else.
public enum BlockQosIssuer {
  /// The class a command made now is issued for, or nil where no thread
  /// exists and the command carries the class its volume link was made
  /// with. The thread's effective class is lowered to its job's I/O
  /// ceiling — enforcement means the ceiling is applied here, at the one
  /// place the class is chosen, not audited afterwards: no path from a
  /// thread of a capped job to a command above the ceiling exists,
  /// whatever the thread's own class or boosts.
  public static func issuerClass<T: BlockQosThreading>(_ threading: T) -> IoQos? {
    guard let effective = threading.effectiveClass() else { return nil }
    return IoQos(threadQos: effective, ioCeiling: threading.ioCeiling())
  }
}
