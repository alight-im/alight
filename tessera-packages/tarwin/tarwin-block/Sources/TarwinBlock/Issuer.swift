import TarwinBlockWire

/// Section 20.2: "Requests are queued by the issuing thread's QoS."
///
/// The class a command carries is the class of the thread that issued it,
/// read when the command is made, lowered to the I/O ceiling of the thread's
/// job (section 11.1, "I/O ceiling: the highest I/O priority"). The thread
/// classes and the I/O ceiling share one scale, the thread QoS numbers of
/// the system-call ABI: 0 `Background`, 1 `Utility`, 2 `Default`,
/// 3 `UserInitiated`, 4 `UserInteractive`, 5 `Deadline`. A larger number is
/// more urgent; a number above 5 is read as 5.
///
/// The caller passes the thread's effective class: a thread that holds a
/// priority-inheritance boost (section 12.5) issues at the boosted class,
/// because the work it does then is the waiter's.
extension IoQos {
  public init(threadQos: UInt8, ioCeiling: UInt8) {
    switch min(threadQos, ioCeiling) {
    case 0: self = .background
    case 1: self = .utility
    case 2: self = .standard
    case 3: self = .initiated
    case 4: self = .interactive
    default: self = .deadline
    }
  }
}
