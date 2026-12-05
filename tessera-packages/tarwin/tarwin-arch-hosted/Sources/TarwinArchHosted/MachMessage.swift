#if os(macOS)
import Darwin
import Foundation

private let machNullPort: mach_port_t = 0

/// A simple Mach message received through `HostMachTransport`.
///
/// The payload has been copied out of the receive buffer. A send-once reply
/// right carried by the message is owned by `reply`; dropping the message
/// without using it releases that right exactly once. Descriptor-bearing
/// messages are outside this simple transport and are rejected before their
/// payload is trusted.
public struct HostMachMessage: Sendable {
  /// The sender-supplied message identifier.
  public let id: Int32
  /// Bytes following the Mach header.
  public let payload: [UInt8]
  /// The receive right through which the message arrived.
  public let destination: UInt32
  /// The owned send-once right the sender supplied for its reply, if any.
  public let reply: HostSendOnceRight?
  /// The sender's audited process identity when requested.
  public let senderPID: Int32?
  /// The receiving port's sequence number when audit trailers are requested.
  public let sequenceNumber: UInt32?
}

/// Exclusive ownership of a send-once right received in a Mach message.
///
/// A successful send moves the right into the message. A failed send, a
/// cancellation or destruction without a send deallocates it. Every path is
/// exactly once, including concurrent attempts.
public final class HostSendOnceRight: @unchecked Sendable {
  private let lock = NSLock()
  private var name: mach_port_t

  /// Adopts one send-once right. The caller relinquishes its ownership.
  public init(adopting rawName: UInt32) throws {
    guard rawName != machNullPort, rawName != mach_port_t.max else {
      throw HostError("send-once adoption", code: KERN_INVALID_ARGUMENT)
    }
    name = rawName
  }

  /// Whether the right has already been sent or cancelled.
  public var isSpent: Bool {
    lock.lock()
    defer { lock.unlock() }
    return name == machNullPort
  }

  /// Releases the right without answering. Idempotent.
  public func cancel() {
    guard let right = take() else { return }
    _ = mach_port_deallocate(mach_task_self_, right)
  }

  /// Sends one simple message with this right as its destination.
  ///
  /// Local validation happens before the right is spent. Once the Mach send
  /// is attempted this object never retains a second ownership path: success
  /// moves the right into the message and failure deallocates it.
  public func sendSimple(
    payload: UnsafeRawBufferPointer, id: Int32, timeoutMilliseconds: UInt32? = nil
  ) throws {
    try HostMachTransport.validateSendPayload(payload.count)
    guard let right = take() else { throw HostError("send-once reply", code: ESRCH) }
    let status = HostMachTransport.sendRawSimple(
      payload: payload, id: id, destination: right,
      destinationDisposition: MACH_MSG_TYPE_MOVE_SEND_ONCE,
      timeoutMilliseconds: timeoutMilliseconds)
    guard status == KERN_SUCCESS else { throw HostError("send-once reply", code: status) }
  }

  private func take() -> mach_port_t? {
    lock.lock()
    defer { lock.unlock() }
    guard name != machNullPort else { return nil }
    let right = name
    name = machNullPort
    return right
  }

  deinit { cancel() }
}

/// Exclusive ownership of one Mach port set.
///
/// Member receive rights remain owned by their callers. Inserting reserves
/// the right's sole port-set membership for this set; removing extracts it.
public final class HostPortSet: @unchecked Sendable {
  /// The owned port-set name, valid for the lifetime of this object.
  public let rawName: UInt32

  /// Allocates an empty port set.
  public init() throws {
    var name: mach_port_t = 0
    let result = mach_port_allocate(mach_task_self_, MACH_PORT_RIGHT_PORT_SET, &name)
    guard result == KERN_SUCCESS else { throw HostError("port set", code: result) }
    rawName = name
  }

  /// Inserts a borrowed receive right. The right's owner must keep it alive.
  public func insert(_ port: borrowing HostPort) throws {
    guard port.kind == .receive else { throw HostError("port set insert", code: KERN_INVALID_RIGHT) }
    let result = mach_port_insert_member(mach_task_self_, port.rawName, rawName)
    guard result == KERN_SUCCESS else { throw HostError("port set insert", code: result) }
  }

  /// Removes a borrowed receive right from this set.
  public func remove(_ port: borrowing HostPort) throws {
    guard port.kind == .receive else { throw HostError("port set remove", code: KERN_INVALID_RIGHT) }
    let result = mach_port_extract_member(mach_task_self_, port.rawName, rawName)
    guard result == KERN_SUCCESS else { throw HostError("port set remove", code: result) }
  }

  /// Receives one simple message through any member of the set.
  public func receiveSimple(
    maximumPayloadBytes: Int, timeoutMilliseconds: UInt32? = nil, auditSender: Bool = false
  ) throws -> HostMachMessage {
    try HostMachTransport.receiveSimple(
      rawPort: rawName, maximumPayloadBytes: maximumPayloadBytes,
      timeoutMilliseconds: timeoutMilliseconds, auditSender: auditSender)
  }

  deinit {
    _ = mach_port_mod_refs(mach_task_self_, rawName, MACH_PORT_RIGHT_PORT_SET, -1)
  }
}

/// Mach simple-message transport used by hosted user-mode gates and task hosts.
///
/// The transport never silently accepts a complex message: port and memory
/// descriptors have ownership consequences, so a message carrying them is
/// destroyed as invalid rather than exposing bytes without their rights. The
/// simple path itself copies no more than the message being sent or received,
/// whatever the number of ports or registrations in the process.
public enum HostMachTransport {
  private static let headerBytes = MemoryLayout<mach_msg_header_t>.size
  /// Mach's user ABI rounds a message trailer address to `natural_t`, which
  /// is a 32-bit word in the 64-bit user ABI.
  private static let trailerAlignment = 4

  /// Sends a simple message to an owned send right.
  public static func sendSimple(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    timeoutMilliseconds: UInt32? = nil
  ) throws {
    guard destination.kind == .send else { throw HostError("mach message destination", code: KERN_INVALID_RIGHT) }
    try validateSendPayload(payload.count)
    let status = sendRawSimple(
      payload: payload, id: id, destination: destination.rawName,
      destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
      timeoutMilliseconds: timeoutMilliseconds)
    guard status == KERN_SUCCESS else { throw HostError("mach message send", code: status) }
  }

  /// Sends a simple message carrying a send-once right made from `replyOn`.
  public static func sendSimple(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, timeoutMilliseconds: UInt32? = nil
  ) throws {
    guard destination.kind == .send, replyPort.kind == .receive else {
      throw HostError("mach message send port", code: KERN_INVALID_RIGHT)
    }
    try validateSendPayload(payload.count)
    let status = sendRawSimple(
      payload: payload, id: id, destination: destination.rawName,
      destinationDisposition: MACH_MSG_TYPE_COPY_SEND, reply: replyPort.rawName,
      timeoutMilliseconds: timeoutMilliseconds)
    guard status == KERN_SUCCESS else { throw HostError("mach message send", code: status) }
  }

  /// Sends a request and waits for its response in one `mach_msg` call.
  ///
  /// Correlating the response is the caller's protocol: the returned message
  /// carries its identifier and bytes exactly as received. A timeout is in
  /// Mach milliseconds and applies to both halves of the combined call.
  public static func callSimple(
    requestPayload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, maximumReplyPayloadBytes: Int,
    timeoutMilliseconds: UInt32? = nil
  ) throws -> HostMachMessage {
    guard destination.kind == .send, replyPort.kind == .receive else {
      throw HostError("mach message call port", code: KERN_INVALID_RIGHT)
    }
    try validateSendPayload(requestPayload.count)
    try validatePayload(maximumReplyPayloadBytes)
    return try withPacket(
      payloadBytes: max(requestPayload.count, maximumReplyPayloadBytes),
      trailerBytes: MemoryLayout<mach_msg_trailer_t>.size) { packet in
      let size = prepareSimple(
        packet, id: id, payload: requestPayload, destination: destination.rawName,
        destinationDisposition: MACH_MSG_TYPE_COPY_SEND, reply: replyPort.rawName)
      var options = MACH_SEND_MSG | MACH_RCV_MSG
      if timeoutMilliseconds != nil { options |= MACH_SEND_TIMEOUT | MACH_RCV_TIMEOUT }
      let result = mach_msg(
        header(packet), options, size, UInt32(packet.count), replyPort.rawName,
        mach_msg_timeout_t(timeoutMilliseconds ?? 0), machNullPort)
      guard result == KERN_SUCCESS else { throw HostError("mach message call", code: result) }
      return try parseReceived(
        packet, audit: false, maximumPayloadBytes: maximumReplyPayloadBytes)
    }
  }

  /// Receives one simple message through a borrowed receive right.
  public static func receiveSimple(
    on port: borrowing HostPort, maximumPayloadBytes: Int,
    timeoutMilliseconds: UInt32? = nil, auditSender: Bool = false
  ) throws -> HostMachMessage {
    guard port.kind == .receive else { throw HostError("mach message receive port", code: KERN_INVALID_RIGHT) }
    return try receiveSimple(
      rawPort: port.rawName, maximumPayloadBytes: maximumPayloadBytes,
      timeoutMilliseconds: timeoutMilliseconds, auditSender: auditSender)
  }

  static func receiveSimple(
    rawPort: UInt32, maximumPayloadBytes: Int,
    timeoutMilliseconds: UInt32?, auditSender: Bool
  ) throws -> HostMachMessage {
    try validatePayload(maximumPayloadBytes)
    let trailerBytes = auditSender
      ? MemoryLayout<mach_msg_audit_trailer_t>.size : MemoryLayout<mach_msg_trailer_t>.size
    return try withPacket(payloadBytes: maximumPayloadBytes, trailerBytes: trailerBytes) { packet in
      var options = MACH_RCV_MSG
      if timeoutMilliseconds != nil { options |= MACH_RCV_TIMEOUT }
      if auditSender { options |= Int32(MACH_RCV_TRAILER_AUDIT) << 24 }
      let result = mach_msg(
        header(packet), options, 0, UInt32(packet.count), rawPort,
        mach_msg_timeout_t(timeoutMilliseconds ?? 0), machNullPort)
      guard result == KERN_SUCCESS else { throw HostError("mach message receive", code: result) }
      return try parseReceived(
        packet, audit: auditSender, maximumPayloadBytes: maximumPayloadBytes)
    }
  }

  fileprivate static func validatePayload(_ bytes: Int) throws {
    guard bytes >= 0, bytes <= Int(UInt32.max) - headerBytes else {
      throw HostError("mach message size", code: EOVERFLOW)
    }
  }

  fileprivate static func validateSendPayload(_ bytes: Int) throws {
    try validatePayload(bytes)
    guard (headerBytes + bytes) & (trailerAlignment - 1) == 0 else {
      throw HostError("mach message alignment", code: EINVAL)
    }
  }

  fileprivate static func sendRawSimple(
    payload: UnsafeRawBufferPointer, id: Int32, destination: mach_port_t,
    destinationDisposition: Int32, reply: mach_port_t = machNullPort,
    timeoutMilliseconds: UInt32?
  ) -> mach_msg_return_t {
    withPacket(payloadBytes: payload.count, trailerBytes: 0) { packet in
      let size = prepareSimple(
        packet, id: id, payload: payload, destination: destination,
        destinationDisposition: destinationDisposition, reply: reply)
      var options = MACH_SEND_MSG
      if timeoutMilliseconds != nil { options |= MACH_SEND_TIMEOUT }
      let result = mach_msg(
        header(packet), options, size, 0, machNullPort,
        mach_msg_timeout_t(timeoutMilliseconds ?? 0), machNullPort)
      if result != KERN_SUCCESS, destinationDisposition == MACH_MSG_TYPE_MOVE_SEND_ONCE {
        mach_msg_destroy(header(packet))
      }
      return result
    }
  }

  private static func withPacket<T>(
    payloadBytes: Int, trailerBytes: Int,
    _ body: (UnsafeMutableRawBufferPointer) throws -> T
  ) rethrows -> T {
    let contentBytes = headerBytes + payloadBytes
    let rounded = (contentBytes + trailerAlignment - 1) & ~(trailerAlignment - 1)
    let total = rounded + trailerBytes
    let raw = UnsafeMutableRawPointer.allocate(byteCount: total, alignment: 16)
    defer { raw.deallocate() }
    return try body(UnsafeMutableRawBufferPointer(start: raw, count: total))
  }

  private static func header(
    _ packet: UnsafeMutableRawBufferPointer
  ) -> UnsafeMutablePointer<mach_msg_header_t> {
    packet.baseAddress!.assumingMemoryBound(to: mach_msg_header_t.self)
  }

  private static func prepareSimple(
    _ packet: UnsafeMutableRawBufferPointer, id: Int32, payload: UnsafeRawBufferPointer,
    destination: mach_port_t, destinationDisposition: Int32, reply: mach_port_t
  ) -> mach_msg_size_t {
    var bits = UInt32(destinationDisposition)
    if reply != machNullPort { bits |= UInt32(MACH_MSG_TYPE_MAKE_SEND_ONCE) << 8 }
    let size = headerBytes + payload.count
    header(packet).pointee = mach_msg_header_t(
      msgh_bits: bits, msgh_size: UInt32(size), msgh_remote_port: destination,
      msgh_local_port: reply, msgh_voucher_port: machNullPort, msgh_id: id)
    if payload.count > 0, let source = payload.baseAddress {
      packet.baseAddress!.advanced(by: headerBytes).copyMemory(from: source, byteCount: payload.count)
    }
    return UInt32(size)
  }

  private static func parseReceived(
    _ packet: UnsafeMutableRawBufferPointer, audit: Bool, maximumPayloadBytes: Int
  ) throws -> HostMachMessage {
    let head = header(packet)
    let message = head.pointee
    let size = Int(message.msgh_size)
    func invalid() -> HostError {
      mach_msg_destroy(head)
      return HostError("mach message invalid", code: EINVAL)
    }
    guard size >= headerBytes, size <= packet.count,
      size - headerBytes <= maximumPayloadBytes
    else { throw invalid() }
    let hasReply = message.msgh_remote_port != machNullPort
    let expectedDisposition = hasReply ? UInt32(MACH_MSG_TYPE_PORT_SEND_ONCE) : 0
    guard message.msgh_bits & MACH_MSGH_BITS_COMPLEX == 0,
      message.msgh_bits & 0x1F == expectedDisposition,
      message.msgh_voucher_port == machNullPort,
      !hasReply || message.msgh_remote_port != mach_port_t.max
    else { throw invalid() }

    let payload = Array(UnsafeRawBufferPointer(rebasing: packet[headerBytes..<size]))
    var senderPID: Int32?
    var sequenceNumber: UInt32?
    if audit {
      let trailerOffset = (size + trailerAlignment - 1) & ~(trailerAlignment - 1)
      guard trailerOffset + MemoryLayout<mach_msg_audit_trailer_t>.size <= packet.count else {
        throw invalid()
      }
      let trailer = UnsafeRawBufferPointer(packet).loadUnaligned(
        fromByteOffset: trailerOffset, as: mach_msg_audit_trailer_t.self)
      guard trailer.msgh_trailer_type == MACH_MSG_TRAILER_FORMAT_0,
        trailer.msgh_trailer_size >= MemoryLayout<mach_msg_audit_trailer_t>.size
      else { throw invalid() }
      senderPID = Int32(bitPattern: trailer.msgh_audit.val.5)
      sequenceNumber = trailer.msgh_seqno
    }

    var reply: HostSendOnceRight?
    if hasReply {
      do { reply = try HostSendOnceRight(adopting: message.msgh_remote_port) }
      catch {
        mach_msg_destroy(head)
        throw error
      }
    }
    return HostMachMessage(
      id: message.msgh_id, payload: payload, destination: message.msgh_local_port,
      reply: reply, senderPID: senderPID, sequenceNumber: sequenceNumber)
  }
}
#elseif os(Linux)
import Glibc

/// Mach simple messages are unavailable where Mach is not the host kernel.
public struct HostMachMessage: Sendable {
  public let id: Int32
  public let payload: [UInt8]
  public let destination: UInt32
  public let reply: HostSendOnceRight?
  public let senderPID: Int32?
  public let sequenceNumber: UInt32?
}

/// Mach send-once rights do not exist on Linux; adoption fails closed.
public final class HostSendOnceRight: @unchecked Sendable {
  public init(adopting rawName: UInt32) throws {
    throw HostError("send-once adoption unsupported", code: ENOSYS)
  }
  public var isSpent: Bool { true }
  public func cancel() {}
  public func sendSimple(
    payload: UnsafeRawBufferPointer, id: Int32, timeoutMilliseconds: UInt32? = nil
  ) throws {
    throw HostError("send-once reply unsupported", code: ENOSYS)
  }
}

/// Mach port sets do not exist on Linux; construction fails closed.
public final class HostPortSet: @unchecked Sendable {
  public var rawName: UInt32 { 0 }
  public init() throws {
    throw HostError("port set unsupported", code: ENOSYS)
  }
  public func insert(_ port: borrowing HostPort) throws {
    throw HostError("port set insert unsupported", code: ENOSYS)
  }
  public func remove(_ port: borrowing HostPort) throws {
    throw HostError("port set remove unsupported", code: ENOSYS)
  }
  public func receiveSimple(
    maximumPayloadBytes: Int, timeoutMilliseconds: UInt32? = nil, auditSender: Bool = false
  ) throws -> HostMachMessage {
    throw HostError("mach message receive unsupported", code: ENOSYS)
  }
}

/// Mach simple-message transport fails closed on Linux rather than imitating
/// kernel port ownership with file descriptors.
public enum HostMachTransport {
  public static func sendSimple(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    timeoutMilliseconds: UInt32? = nil
  ) throws {
    throw HostError("mach message send unsupported", code: ENOSYS)
  }
  public static func sendSimple(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, timeoutMilliseconds: UInt32? = nil
  ) throws {
    throw HostError("mach message send unsupported", code: ENOSYS)
  }
  public static func callSimple(
    requestPayload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, maximumReplyPayloadBytes: Int,
    timeoutMilliseconds: UInt32? = nil
  ) throws -> HostMachMessage {
    throw HostError("mach message call unsupported", code: ENOSYS)
  }
  public static func receiveSimple(
    on port: borrowing HostPort, maximumPayloadBytes: Int,
    timeoutMilliseconds: UInt32? = nil, auditSender: Bool = false
  ) throws -> HostMachMessage {
    throw HostError("mach message receive unsupported", code: ENOSYS)
  }
}
#endif
