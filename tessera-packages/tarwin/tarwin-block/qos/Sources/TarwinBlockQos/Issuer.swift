import TarwinBlock
import TarwinBlockWire

/// One atomic report of the thread state QoS enforcement needs. The two
/// values must come from one read of the machine's state — one critical
/// section, one per-CPU snapshot or another serialization the composition
/// already has — never from two independent reads. A class and a ceiling
/// that never coexisted can otherwise admit work more urgently than either
/// moment allowed: a donation can arrive or a job ceiling can fall between
/// the reads, and submission happens after both.
public struct BlockQosThreadReport: Equatable {
  /// The effective QoS class of the running thread on the
  /// `BlockThreadClass` scale, boosts of priority inheritance and wait
  /// donation included: work a boosted thread does then is the waiter's,
  /// and the I/O it issues is the waiter's I/O (ST-058).
  public let effectiveClass: UInt8
  /// The I/O ceiling of the running thread's job (section 11.1, `ioRank`),
  /// on the same scale. A job inherits its parent's ceiling as its own
  /// ceiling, so this one number is the whole tree's answer.
  public let ioCeiling: UInt8

  public init(effectiveClass: UInt8, ioCeiling: UInt8) {
    self.effectiveClass = effectiveClass
    self.ioCeiling = ioCeiling
  }
}

/// What a device owner needs from the kernel composition to answer section
/// 20.2's "the issuing thread's QoS" for the thread running the current
/// submission. The composition implements this over its scheduler and job
/// tree; the enforcement here never sees either, so the block layer carries
/// no dependency on them (the same separation as the scheduler's events).
///
/// The report is read on the spot, at submission: a thread's effective
/// class changes with every donation it receives or loses (section 12.5),
/// and the command must carry the class the work is done at, not a class
/// cached when the submitter first opened the device.
///
/// Reporting is explicitly mutable. Reading the current effective class is
/// not necessarily a pure field load in the scheduler: it can first fold
/// elapsed execution, inheritance or wake accounting into the running
/// thread's slot. Mutable access is the truthful boundary for such a
/// composition and lets Embedded Swift borrow inline machine slots in place;
/// a nonmutating protocol would force a safe move-only adapter either to
/// drop that accounting or to reproduce it through unsafe interior mutation.
public protocol BlockQosThreading: ~Copyable {
  /// The running thread and its job ceiling as one snapshot. Nil where no
  /// thread exists — the boot path before the scheduler runs, or a context
  /// the machine does not attribute to a thread. A composition that can
  /// name a thread can name its job, so the snapshot never separates the
  /// two answers.
  mutating func threadReport() -> BlockQosThreadReport?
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
  public static func issuerClass<T: BlockQosThreading & ~Copyable>(_ threading: inout T) -> IoQos? {
    guard let report = threading.threadReport() else { return nil }
    return IoQos(threadQos: report.effectiveClass, ioCeiling: report.ioCeiling)
  }
}
