import Darwin
import TarwinHostedGate

/// One calling thread's reply port for gate calls.
///
/// The kernel answers every request it accepted exactly once, on the
/// send-once right the request carried. When a call's receive fails after
/// its request was sent — a timeout, an interruption or a malformed arrival
/// — that answer is still owed and can arrive at any later time. On the wire
/// a late answer is indistinguishable from the next call's reply, so the
/// port it is owed to can never serve another call. This owner retires such
/// a port: destroying the receive right turns the late answer into dead-name
/// noise, and the next call allocates a fresh port. A failure of the send
/// phase owes no answer — the request never left — and keeps the port, so a
/// call refused because the gate itself is gone does not cost an allocation.
///
/// The owner is one thread's: the veneer of a gate stub keeps one per thread
/// and never shares it, so it carries no lock.
public final class GateReplyPort {
  /// The receive right the next call answers on. A caller that builds the
  /// request itself reads this; `call` uses it directly.
  public private(set) var port: mach_port_t

  public init() throws {
    var name: mach_port_t = 0
    let result = mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &name)
    guard result == KERN_SUCCESS else { throw GateTransportError.mach(result) }
    port = name
  }

  deinit {
    if port != 0 {
      _ = mach_port_mod_refs(mach_task_self_, port, MACH_PORT_RIGHT_RECEIVE, -1)
    }
  }

  /// Whether a failure of `mach_msg` still owes the port an answer. The
  /// mach_msg return encoding keeps the receive phase in bit 14 of every
  /// combined send-and-receive failure: a send-phase failure means the
  /// request never entered the gate, while any receive-phase failure — and
  /// any malformed or destroyed arrival, which cannot prove the kernel's
  /// answer is not still owed — leaves one outstanding.
  public static func replyOutstanding(after failure: GateTransportError) -> Bool {
    switch failure {
    case .mach(let code):
      return code & 0x4000 != 0
    case .invalidMessage:
      return true
    case .spentReply:
      return false
    }
  }

  /// Runs one gate call on the thread's port. A call whose answer may still
  /// be owed retires the port before returning the failure, so the failure's
  /// late answer can never be mistaken for the next call's reply; the port
  /// is reallocated lazily on the next call, keeping a failed call free of
  /// allocation that may itself fail.
  public func call(
    _ request: GateRequest, on gate: mach_port_t, timeout: mach_msg_timeout_t? = nil
  ) -> Result<GateReply, GateTransportError> {
    if port == 0 {
      var name: mach_port_t = 0
      let allocated = mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_RECEIVE, &name)
      guard allocated == KERN_SUCCESS else { return .failure(.mach(allocated)) }
      port = name
    }
    switch GateClient.call(request, on: gate, replyPort: port, timeout: timeout) {
    case .success(let reply):
      return .success(reply)
    case .failure(let failure):
      if Self.replyOutstanding(after: failure) {
        _ = mach_port_mod_refs(mach_task_self_, port, MACH_PORT_RIGHT_RECEIVE, -1)
        port = 0
      }
      return .failure(failure)
    }
  }
}
