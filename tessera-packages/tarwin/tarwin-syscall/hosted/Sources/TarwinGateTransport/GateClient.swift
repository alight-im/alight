import Darwin
import TarwinHostedGate

public enum GateClient {
  /// Send one gate request without waiting for its reply. The request carries
  /// a freshly made send-once right to `replyPort`, exactly as the combined
  /// call does. A successful send owes that port one answer; a send-phase
  /// failure owes none. This is the edge an event-loop client uses when the
  /// kernel may legitimately complete the system call later.
  public static func send(
    _ request: GateRequest, on gate: mach_port_t, replyPort: mach_port_t,
    timeout: mach_msg_timeout_t? = nil
  ) -> Result<Void, GateTransportError> {
    GateMachPacket.withPacket { bytes in
      GateMachPacket.prepare(
        bytes, id: GateRequest.messageID, size: GateRequest.byteCount,
        destination: gate, disposition: MACH_MSG_TYPE_COPY_SEND, reply: replyPort)
      _ = request.encode(into: GateMachPacket.payload(bytes, size: GateRequest.byteCount))
      let header = GateMachPacket.header(bytes)
      var options = MACH_SEND_MSG
      if timeout != nil { options |= MACH_SEND_TIMEOUT }
      let result = mach_msg(
        header, options, header.pointee.msgh_size, 0, 0, timeout ?? 0, 0)
      guard result == KERN_SUCCESS else { return .failure(.mach(result)) }
      return .success(())
    }
  }

  /// Receive and validate one gate reply on a port an earlier successful
  /// `send` named. The receive is deliberately independent of submission so a
  /// caller can turn the port into one event of its own run loop. The late-
  /// answer ownership rule is unchanged: after a receive failure the port must
  /// be retired through `GateReplyPort`'s rule.
  public static func receive(
    on replyPort: mach_port_t, timeout: mach_msg_timeout_t? = nil
  ) -> Result<GateReply, GateTransportError> {
    GateMachPacket.withPacket { bytes in
      let header = GateMachPacket.header(bytes)
      var options = MACH_RCV_MSG
      if timeout != nil { options |= MACH_RCV_TIMEOUT }
      let result = mach_msg(
        header, options, 0, UInt32(bytes.count), replyPort, timeout ?? 0, 0)
      guard result == KERN_SUCCESS else { return .failure(.mach(result)) }
      return reply(from: bytes, header: header)
    }
  }

  /// Uses the calling thread's exclusive receive port and a stack buffer.
  /// When the receive fails after the request was sent, the kernel's answer
  /// is still owed to that port: it must never serve a subsequent call.
  /// `GateReplyPort` is the per-thread owner that enforces the rule.
  public static func call(
    _ request: GateRequest, on gate: mach_port_t, replyPort: mach_port_t,
    timeout: mach_msg_timeout_t? = nil
  ) -> Result<GateReply, GateTransportError> {
    GateMachPacket.withPacket { bytes in
      GateMachPacket.prepare(
        bytes, id: GateRequest.messageID, size: GateRequest.byteCount,
        destination: gate, disposition: MACH_MSG_TYPE_COPY_SEND, reply: replyPort)
      _ = request.encode(into: GateMachPacket.payload(bytes, size: GateRequest.byteCount))
      let header = GateMachPacket.header(bytes)
      var options = MACH_SEND_MSG | MACH_RCV_MSG
      if timeout != nil { options |= MACH_SEND_TIMEOUT | MACH_RCV_TIMEOUT }
      let result = mach_msg(
        header, options, header.pointee.msgh_size, UInt32(bytes.count), replyPort, timeout ?? 0, 0)
      guard result == KERN_SUCCESS else { return .failure(.mach(result)) }
      return reply(from: bytes, header: header)
    }
  }

  private static func reply(
    from bytes: UnsafeMutableRawBufferPointer,
    header: UnsafeMutablePointer<mach_msg_header_t>
  ) -> Result<GateReply, GateTransportError> {
    guard GateMachPacket.matches(
      header.pointee, id: GateReply.messageID, size: GateReply.byteCount, replyDisposition: 0),
      let reply = GateReply(decoding: UnsafeRawBufferPointer(
        GateMachPacket.payload(bytes, size: GateReply.byteCount)))
    else {
      mach_msg_destroy(header)
      return .failure(.invalidMessage)
    }
    return .success(reply)
  }
}
