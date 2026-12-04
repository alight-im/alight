import TarwinBlock
import TarwinBlockWire

/// Section 20.2 enforcement for work submitted through a kernel-mediated
/// client boundary (the completion-port path of `PortBlockQueue`): the
/// class a client's command is stamped at. The class is the kernel's
/// decision, derived from the authenticated submitting thread and its job —
/// never a byte the client wrote. A client that could stamp its own class
/// would stamp everything UserInteractive, and the bypass, throttle and
/// latency target of the section would mean nothing; the class is a
/// capability the job's ceiling bounds, enforced where the command is made.
///
/// The rule, where the specification is silent (ST-087): the stamped class
/// is the submitting thread's class under its job's I/O ceiling, further
/// lowered to any class the client itself asked for. Asking lower is the
/// one degree of freedom a client keeps, and it is a real one: a file-system
/// server or a virtual machine monitor is one thread doing the I/O of many
/// tenants at many importances, and without per-request lowering every
/// tenant's I/O would run at the server's class — defeating the Background
/// throttle — or the server would have to spend a thread per class.
/// Asking higher changes nothing: the answer never exceeds the
/// authenticated class, so neither the client nor a tenant behind it can
/// reach a lane its job's ceiling does not already allow.
public enum BlockQosEnforcement {
  /// The class the kernel puts on a command submitted by a thread of
  /// `effectiveClass` in a job of `ioCeiling` (the `BlockThreadClass`
  /// scale) when the client asked for `requested` — nil when it expressed
  /// no preference. The result never exceeds
  /// `IoQos(threadQos:ioCeiling:)` of the same reports: enforcement is
  /// monotone in the authenticated class, so a correct-by-construction
  /// caller can compose it with donation, boosting and ceiling changes
  /// without re-auditing the ordering.
  public static func stampedClass(
    requested: IoQos?, effectiveClass: UInt8, ioCeiling: UInt8
  ) -> IoQos {
    let authenticated = IoQos(threadQos: effectiveClass, ioCeiling: ioCeiling)
    guard let requested else { return authenticated }
    return blockClassLower(requested, authenticated)
  }

  /// The same stamping for a client boundary that carries the submitting
  /// thread's report through `BlockQosThreading`. Nil where no thread
  /// exists: a threadless kernel path is not an authenticated client
  /// boundary and stamps nothing. Only the kernel's own block client has a
  /// volume-link fallback class.
  public static func stampedClass<T: BlockQosThreading & ~Copyable>(
    requested: IoQos?, threading: borrowing T
  ) -> IoQos? {
    guard let report = threading.threadReport() else { return nil }
    return stampedClass(
      requested: requested, effectiveClass: report.effectiveClass, ioCeiling: report.ioCeiling)
  }
}
