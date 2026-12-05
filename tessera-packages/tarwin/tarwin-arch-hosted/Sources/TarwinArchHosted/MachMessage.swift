#if os(macOS)
import Darwin
import Foundation
#elseif os(Linux)
import Foundation
import Glibc
#endif

/// One port right carried beside the inline bytes of a complex Mach message.
///
/// The transfer forms are deliberately non-destructive on the sender: copying
/// a send right, or making a send/send-once right from a receive right. The
/// sender's owner must stay alive until the send returns. Receiving transfers
/// the new right to exactly one `HostMachReceivedPort` owner.
public struct HostMachPortDescriptor: Sendable {
  /// The non-destructive Mach port transfer forms this transport sends.
  public enum Transfer: UInt32, Sendable {
    case copySend = 19
    case makeSend = 20
    case makeSendOnce = 21
  }

  /// The borrowed port name used while the message is being sent.
  public let name: UInt32
  /// How Mach transfers the right to the receiver.
  public let transfer: Transfer

  private init(name: UInt32, transfer: Transfer) {
    self.name = name
    self.transfer = transfer
  }

  /// Copies a borrowed send right into the message.
  public static func copyingSend(_ port: borrowing HostPort) throws -> HostMachPortDescriptor {
    guard port.kind == .send else { throw HostError("mach port descriptor", code: EINVAL) }
    return HostMachPortDescriptor(name: port.rawName, transfer: .copySend)
  }

  /// Copies a borrowed memory-entry send right into the message.
  public static func copyingSend(memory: borrowing HostMemory) -> HostMachPortDescriptor {
    HostMachPortDescriptor(name: memory.rawName, transfer: .copySend)
  }

  /// Makes a send right from a borrowed receive right and carries it in the message.
  public static func makingSend(_ receive: borrowing HostPort) throws -> HostMachPortDescriptor {
    guard receive.kind == .receive else { throw HostError("mach port descriptor", code: EINVAL) }
    return HostMachPortDescriptor(name: receive.rawName, transfer: .makeSend)
  }

  /// Makes a send-once right from a borrowed receive right and carries it in the message.
  public static func makingSendOnce(_ receive: borrowing HostPort) throws -> HostMachPortDescriptor {
    guard receive.kind == .receive else { throw HostError("mach port descriptor", code: EINVAL) }
    return HostMachPortDescriptor(name: receive.rawName, transfer: .makeSendOnce)
  }
}

/// Exclusive ownership of one port right received in a complex Mach message.
///
/// Dropping the owner releases the right. Adoption moves the right into the
/// returned owner exactly once; after adoption or `close` this object is spent.
public final class HostMachReceivedPort: @unchecked Sendable {
  /// The right kind Mach delivered to this task.
  public enum Kind: Sendable { case receive, send, sendOnce }

  private let lock = NSLock()
  private var name: UInt32
  /// The right kind Mach delivered to this task.
  public let kind: Kind

  fileprivate init(adopting rawName: UInt32, kind: Kind) {
    name = rawName
    self.kind = kind
  }

  /// Whether the right has been adopted or closed.
  public var isSpent: Bool {
    lock.lock()
    defer { lock.unlock() }
    return name == 0
  }

  /// The borrowed name while this object still owns it, or nil once spent.
  public var rawNameIfUnadopted: UInt32? {
    lock.lock()
    defer { lock.unlock() }
    return name == 0 ? nil : name
  }

  /// Releases the right without adopting it. Idempotent.
  public func close() {
    guard let right = take() else { return }
    release(right)
  }

  /// Moves the right into a `HostPort` owner of the same kind.
  public func adoptPort() throws -> HostPort {
    guard let right = take() else { throw HostError("mach port adoption", code: ESRCH) }
    let portKind: HostPort.Kind
    switch kind {
    case .receive: portKind = .receive
    case .send: portKind = .send
    case .sendOnce: portKind = .sendOnce
    }
    return HostPort(adopting: right, kind: portKind)
  }

  private func take() -> UInt32? {
    lock.lock()
    defer { lock.unlock() }
    guard name != 0 else { return nil }
    let right = name
    name = 0
    return right
  }

  private func release(_ right: UInt32) {
    #if os(macOS)
    if kind == .receive {
      _ = mach_port_mod_refs(mach_task_self_, right, MACH_PORT_RIGHT_RECEIVE, -1)
    } else {
      _ = mach_port_deallocate(mach_task_self_, right)
    }
    #endif
  }

  deinit { close() }
}

#if os(macOS)
extension HostMachReceivedPort {
  /// Moves a received send right into a memory-entry owner.
  ///
  /// Mach does not mark memory-entry send rights as a different port type at
  /// this boundary. The byte count and maximum access are therefore protocol
  /// metadata carried by the message payload and must describe this object.
  public func adoptMemoryEntry(bytes: UInt64, maximumAccess: HostMemoryAccess) throws -> HostMemory {
    guard kind == .send else { throw HostError("memory entry adoption", code: EINVAL) }
    guard validMemoryRange(address: 0, bytes: bytes, requireAddressAlignment: false),
      maximumAccess.isValid, !maximumAccess.isEmpty
    else { throw HostError("memory entry adoption", code: EINVAL) }
    guard let right = take() else { throw HostError("memory entry adoption", code: ESRCH) }
    do {
      return try HostMemory(adoptingEntry: right, bytes: bytes, maximumAccess: maximumAccess)
    } catch {
      release(right)
      throw error
    }
  }
}
#elseif os(Linux)
extension HostMachReceivedPort {
  /// Mach memory entries do not exist on Linux; adoption fails closed.
  public func adoptMemoryEntry(bytes: UInt64, maximumAccess: HostMemoryAccess) throws -> HostMemory {
    throw HostError("memory entry adoption unsupported", code: ENOSYS)
  }
}
#endif

#if os(macOS)
private let machNullPort: mach_port_t = 0

/// A Mach message received through `HostMachTransport`.
///
/// The inline payload has been copied out of the receive buffer. A send-once
/// reply right carried by the message is owned by `reply`; dropping the
/// message without using it releases that right exactly once. Port rights
/// carried by a complex message are owned in descriptor order by `ports`.
public struct HostMachMessage: Sendable {
  /// The sender-supplied message identifier.
  public let id: Int32
  /// Inline bytes following any descriptors in the Mach message body.
  public let payload: [UInt8]
  /// The receive right through which the message arrived.
  public let destination: UInt32
  /// The owned send-once right the sender supplied for its reply, if any.
  public let reply: HostSendOnceRight?
  /// The sender's audited process identity when requested.
  public let senderPID: Int32?
  /// The receiving port's sequence number when audit trailers are requested.
  public let sequenceNumber: UInt32?
  /// Owned port rights carried by a complex message, in descriptor order.
  public let ports: [HostMachReceivedPort]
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
    let status = HostMachTransport.sendRaw(
      payload: payload, portDescriptors: [], bodyBytes: payload.count, id: id,
      destination: right, destinationDisposition: MACH_MSG_TYPE_MOVE_SEND_ONCE,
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

  /// Receives one message carrying up to `maximumPortDescriptors` port rights.
  public func receiveComplex(
    maximumPayloadBytes: Int, maximumPortDescriptors: Int,
    timeoutMilliseconds: UInt32? = nil, auditSender: Bool = false
  ) throws -> HostMachMessage {
    try HostMachTransport.receiveComplex(
      rawPort: rawName, maximumPayloadBytes: maximumPayloadBytes,
      maximumPortDescriptors: maximumPortDescriptors,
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
    let status = sendRaw(
      payload: payload, portDescriptors: [], bodyBytes: payload.count, id: id,
      destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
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
    let status = sendRaw(
      payload: payload, portDescriptors: [], bodyBytes: payload.count, id: id,
      destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
      reply: replyPort.rawName, timeoutMilliseconds: timeoutMilliseconds)
    guard status == KERN_SUCCESS else { throw HostError("mach message send", code: status) }
  }

  /// Sends a complex message carrying port rights beside its inline bytes.
  ///
  /// Only port descriptors are part of this transport. Out-of-line memory is
  /// copied by the kernel rather than transferred as memory-entry authority,
  /// so memory entries themselves travel as send-right descriptors.
  public static func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    portDescriptors: [HostMachPortDescriptor], timeoutMilliseconds: UInt32? = nil
  ) throws {
    guard destination.kind == .send else { throw HostError("mach message destination", code: KERN_INVALID_RIGHT) }
    let bodyBytes = try validatedSendBodyBytes(
      payloadBytes: payload.count, descriptorCount: portDescriptors.count)
    let status = sendRaw(
      payload: payload, portDescriptors: portDescriptors, bodyBytes: bodyBytes, id: id,
      destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
      timeoutMilliseconds: timeoutMilliseconds)
    guard status == KERN_SUCCESS else { throw HostError("mach message send", code: status) }
  }

  /// Sends a complex message carrying port rights and a send-once reply right.
  public static func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, portDescriptors: [HostMachPortDescriptor],
    timeoutMilliseconds: UInt32? = nil
  ) throws {
    guard destination.kind == .send, replyPort.kind == .receive else {
      throw HostError("mach message send port", code: KERN_INVALID_RIGHT)
    }
    let bodyBytes = try validatedSendBodyBytes(
      payloadBytes: payload.count, descriptorCount: portDescriptors.count)
    let status = sendRaw(
      payload: payload, portDescriptors: portDescriptors, bodyBytes: bodyBytes, id: id,
      destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
      reply: replyPort.rawName, timeoutMilliseconds: timeoutMilliseconds)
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
      let size = prepareMessage(
        packet, id: id, payload: requestPayload, portDescriptors: [],
        destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
        reply: replyPort.rawName)
      var options = MACH_SEND_MSG | MACH_RCV_MSG
      if timeoutMilliseconds != nil { options |= MACH_SEND_TIMEOUT | MACH_RCV_TIMEOUT }
      let result = mach_msg(
        header(packet), options, size, UInt32(packet.count), replyPort.rawName,
        mach_msg_timeout_t(timeoutMilliseconds ?? 0), machNullPort)
      guard result == KERN_SUCCESS else { throw HostError("mach message call", code: result) }
      return try parseReceived(
        packet, audit: false, maximumPayloadBytes: maximumReplyPayloadBytes,
        maximumPortDescriptors: nil)
    }
  }

  /// Sends a complex request carrying port rights and waits for its response.
  public static func callComplex(
    requestPayload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, portDescriptors: [HostMachPortDescriptor],
    maximumReplyPayloadBytes: Int, maximumReplyPortDescriptors: Int,
    timeoutMilliseconds: UInt32? = nil
  ) throws -> HostMachMessage {
    guard destination.kind == .send, replyPort.kind == .receive else {
      throw HostError("mach message call port", code: KERN_INVALID_RIGHT)
    }
    let sendBodyBytes = try validatedSendBodyBytes(
      payloadBytes: requestPayload.count, descriptorCount: portDescriptors.count)
    let receiveBodyBytes = try validatedReceiveBodyBytes(
      payloadBytes: maximumReplyPayloadBytes, descriptorCount: maximumReplyPortDescriptors)
    return try withPacket(
      payloadBytes: max(sendBodyBytes, receiveBodyBytes),
      trailerBytes: MemoryLayout<mach_msg_trailer_t>.size) { packet in
      let size = prepareMessage(
        packet, id: id, payload: requestPayload, portDescriptors: portDescriptors,
        destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
        reply: replyPort.rawName)
      var options = MACH_SEND_MSG | MACH_RCV_MSG
      if timeoutMilliseconds != nil { options |= MACH_SEND_TIMEOUT | MACH_RCV_TIMEOUT }
      let result = mach_msg(
        header(packet), options, size, UInt32(packet.count), replyPort.rawName,
        mach_msg_timeout_t(timeoutMilliseconds ?? 0), machNullPort)
      guard result == KERN_SUCCESS else { throw HostError("mach message call", code: result) }
      return try parseReceived(
        packet, audit: false, maximumPayloadBytes: maximumReplyPayloadBytes,
        maximumPortDescriptors: maximumReplyPortDescriptors)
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
        packet, audit: auditSender, maximumPayloadBytes: maximumPayloadBytes,
        maximumPortDescriptors: nil)
    }
  }

  /// Receives one message through a borrowed receive right, accepting up to
  /// `maximumPortDescriptors` port descriptors. Other descriptor flavors are
  /// destroyed as invalid because their ownership consequences are outside
  /// this transport.
  public static func receiveComplex(
    on port: borrowing HostPort, maximumPayloadBytes: Int, maximumPortDescriptors: Int,
    timeoutMilliseconds: UInt32? = nil, auditSender: Bool = false
  ) throws -> HostMachMessage {
    guard port.kind == .receive else { throw HostError("mach message receive port", code: KERN_INVALID_RIGHT) }
    return try receiveComplex(
      rawPort: port.rawName, maximumPayloadBytes: maximumPayloadBytes,
      maximumPortDescriptors: maximumPortDescriptors,
      timeoutMilliseconds: timeoutMilliseconds, auditSender: auditSender)
  }

  static func receiveComplex(
    rawPort: UInt32, maximumPayloadBytes: Int, maximumPortDescriptors: Int,
    timeoutMilliseconds: UInt32?, auditSender: Bool
  ) throws -> HostMachMessage {
    let bodyBytes = try validatedReceiveBodyBytes(
      payloadBytes: maximumPayloadBytes, descriptorCount: maximumPortDescriptors)
    let trailerBytes = auditSender
      ? MemoryLayout<mach_msg_audit_trailer_t>.size : MemoryLayout<mach_msg_trailer_t>.size
    return try withPacket(payloadBytes: bodyBytes, trailerBytes: trailerBytes) { packet in
      var options = MACH_RCV_MSG
      if timeoutMilliseconds != nil { options |= MACH_RCV_TIMEOUT }
      if auditSender { options |= Int32(MACH_RCV_TRAILER_AUDIT) << 24 }
      let result = mach_msg(
        header(packet), options, 0, UInt32(packet.count), rawPort,
        mach_msg_timeout_t(timeoutMilliseconds ?? 0), machNullPort)
      guard result == KERN_SUCCESS else { throw HostError("mach message receive", code: result) }
      return try parseReceived(
        packet, audit: auditSender, maximumPayloadBytes: maximumPayloadBytes,
        maximumPortDescriptors: maximumPortDescriptors)
    }
  }

  fileprivate static func validatePayload(_ bytes: Int) throws {
    guard bytes >= 0, bytes <= Int(UInt32.max) - headerBytes else {
      throw HostError("mach message size", code: EOVERFLOW)
    }
  }

  fileprivate static func validateSendPayload(_ bytes: Int) throws {
    try validatePayload(bytes)
    // The kernel rejects a message whose total size is not a multiple of
    // its four-byte user word. Mach does not carry a separate payload length,
    // so inventing padding here would make the bytes part of the payload.
    guard (headerBytes + bytes) & 3 == 0 else {
      throw HostError("mach message alignment", code: EINVAL)
    }
  }

  private static func validatedSendBodyBytes(payloadBytes: Int, descriptorCount: Int) throws -> Int {
    try validateSendPayload(payloadBytes)
    guard descriptorCount >= 0 else { throw HostError("mach message descriptors", code: EINVAL) }
    if descriptorCount == 0 { return payloadBytes }
    let countBytes = MemoryLayout<mach_msg_body_t>.size
    let descriptorBytes = MemoryLayout<mach_msg_port_descriptor_t>.size
    let (descriptorTotal, multiplyOverflow) = descriptorCount.multipliedReportingOverflow(by: descriptorBytes)
    let (withCount, countOverflow) = countBytes.addingReportingOverflow(descriptorTotal)
    let (body, bodyOverflow) = payloadBytes.addingReportingOverflow(withCount)
    let (total, totalOverflow) = headerBytes.addingReportingOverflow(body)
    guard !multiplyOverflow, !countOverflow, !bodyOverflow, !totalOverflow,
      total <= Int(UInt32.max)
    else { throw HostError("mach message size", code: EOVERFLOW) }
    return body
  }

  private static func validatedReceiveBodyBytes(payloadBytes: Int, descriptorCount: Int) throws -> Int {
    try validatePayload(payloadBytes)
    guard descriptorCount >= 0 else { throw HostError("mach message descriptors", code: EINVAL) }
    if descriptorCount == 0 { return payloadBytes }
    let countBytes = MemoryLayout<mach_msg_body_t>.size
    // In the 64-bit user ABI the variable-size out-of-line and guarded-port
    // descriptors are the largest descriptor records. Reserving that stride
    // for the caller's maximum leaves enough room to reject any flavor.
    let descriptorStride = max(
      MemoryLayout<mach_msg_ool_descriptor_t>.size,
      MemoryLayout<mach_msg_guarded_port_descriptor_t>.size)
    let (descriptorTotal, multiplyOverflow) = descriptorCount.multipliedReportingOverflow(by: descriptorStride)
    let (withCount, countOverflow) = countBytes.addingReportingOverflow(descriptorTotal)
    let (body, bodyOverflow) = payloadBytes.addingReportingOverflow(withCount)
    let (total, totalOverflow) = headerBytes.addingReportingOverflow(body)
    guard !multiplyOverflow, !countOverflow, !bodyOverflow, !totalOverflow,
      total <= Int(UInt32.max)
    else { throw HostError("mach message size", code: EOVERFLOW) }
    return body
  }

  fileprivate static func sendRaw(
    payload: UnsafeRawBufferPointer, portDescriptors: [HostMachPortDescriptor], bodyBytes: Int,
    id: Int32, destination: mach_port_t, destinationDisposition: Int32,
    reply: mach_port_t = machNullPort, timeoutMilliseconds: UInt32?
  ) -> mach_msg_return_t {
    withPacket(payloadBytes: bodyBytes, trailerBytes: 0) { packet in
      let size = prepareMessage(
        packet, id: id, payload: payload, portDescriptors: portDescriptors,
        destination: destination, destinationDisposition: destinationDisposition, reply: reply)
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

  private static func prepareMessage(
    _ packet: UnsafeMutableRawBufferPointer, id: Int32, payload: UnsafeRawBufferPointer,
    portDescriptors: [HostMachPortDescriptor], destination: mach_port_t,
    destinationDisposition: Int32, reply: mach_port_t
  ) -> mach_msg_size_t {
    var bits = UInt32(destinationDisposition)
    if reply != machNullPort { bits |= UInt32(MACH_MSG_TYPE_MAKE_SEND_ONCE) << 8 }
    if !portDescriptors.isEmpty { bits |= MACH_MSGH_BITS_COMPLEX }

    var offset = headerBytes
    if !portDescriptors.isEmpty {
      packet.storeBytes(of: UInt32(portDescriptors.count), toByteOffset: offset, as: UInt32.self)
      offset += MemoryLayout<mach_msg_body_t>.size
      for transferred in portDescriptors {
        let descriptor = mach_msg_port_descriptor_t(
          name: transferred.name, pad1: 0, pad2: 0,
          disposition: transferred.transfer.rawValue, type: UInt32(MACH_MSG_PORT_DESCRIPTOR))
        packet.storeBytes(of: descriptor, toByteOffset: offset, as: mach_msg_port_descriptor_t.self)
        offset += MemoryLayout<mach_msg_port_descriptor_t>.size
      }
    }

    let size = offset + payload.count
    header(packet).pointee = mach_msg_header_t(
      msgh_bits: bits, msgh_size: UInt32(size), msgh_remote_port: destination,
      msgh_local_port: reply, msgh_voucher_port: machNullPort, msgh_id: id)
    if payload.count > 0, let source = payload.baseAddress {
      packet.baseAddress!.advanced(by: offset).copyMemory(from: source, byteCount: payload.count)
    }
    return UInt32(size)
  }

  private static func parseReceived(
    _ packet: UnsafeMutableRawBufferPointer, audit: Bool, maximumPayloadBytes: Int,
    maximumPortDescriptors: Int?
  ) throws -> HostMachMessage {
    let head = header(packet)
    let message = head.pointee
    let size = Int(message.msgh_size)
    func invalid() -> HostError {
      mach_msg_destroy(head)
      return HostError("mach message invalid", code: EINVAL)
    }
    guard size >= headerBytes, size <= packet.count else { throw invalid() }
    let hasReply = message.msgh_remote_port != machNullPort
    let expectedDisposition = hasReply ? UInt32(MACH_MSG_TYPE_PORT_SEND_ONCE) : 0
    guard message.msgh_bits & 0x1F == expectedDisposition,
      message.msgh_voucher_port == machNullPort,
      !hasReply || message.msgh_remote_port != mach_port_t.max
    else { throw invalid() }

    let isComplex = message.msgh_bits & MACH_MSGH_BITS_COMPLEX != 0
    let countBytes = MemoryLayout<mach_msg_body_t>.size
    let descriptorBytes = MemoryLayout<mach_msg_port_descriptor_t>.size
    var payloadOffset = headerBytes
    var receivedRights: [(name: UInt32, kind: HostMachReceivedPort.Kind)] = []
    if isComplex {
      guard let maximumPortDescriptors, maximumPortDescriptors >= 0,
        size >= payloadOffset + countBytes
      else { throw invalid() }
      let count = UnsafeRawBufferPointer(packet).loadUnaligned(
        fromByteOffset: payloadOffset, as: UInt32.self)
      guard UInt64(count) <= UInt64(maximumPortDescriptors) else { throw invalid() }
      payloadOffset += countBytes
      for _ in 0..<count {
        guard payloadOffset + descriptorBytes <= size else { throw invalid() }
        let descriptor = UnsafeRawBufferPointer(packet).loadUnaligned(
          fromByteOffset: payloadOffset, as: mach_msg_port_descriptor_t.self)
        guard descriptor.type == UInt32(MACH_MSG_PORT_DESCRIPTOR),
          descriptor.name != machNullPort, descriptor.name != mach_port_t.max
        else { throw invalid() }
        let rightKind: HostMachReceivedPort.Kind
        switch descriptor.disposition {
        case UInt32(MACH_MSG_TYPE_PORT_RECEIVE): rightKind = .receive
        case UInt32(MACH_MSG_TYPE_PORT_SEND): rightKind = .send
        case UInt32(MACH_MSG_TYPE_PORT_SEND_ONCE): rightKind = .sendOnce
        default: throw invalid()
        }
        receivedRights.append((name: descriptor.name, kind: rightKind))
        payloadOffset += descriptorBytes
      }
    }
    guard payloadOffset <= size, size - payloadOffset <= maximumPayloadBytes else { throw invalid() }
    let payload = Array(UnsafeRawBufferPointer(rebasing: packet[payloadOffset..<size]))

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
    let ports = receivedRights.map { HostMachReceivedPort(adopting: $0.name, kind: $0.kind) }
    return HostMachMessage(
      id: message.msgh_id, payload: payload, destination: message.msgh_local_port,
      reply: reply, senderPID: senderPID, sequenceNumber: sequenceNumber, ports: ports)
  }
}
#elseif os(Linux)
import Glibc

/// Mach messages are unavailable where Mach is not the host kernel.
public struct HostMachMessage: Sendable {
  public let id: Int32
  public let payload: [UInt8]
  public let destination: UInt32
  public let reply: HostSendOnceRight?
  public let senderPID: Int32?
  public let sequenceNumber: UInt32?
  public let ports: [HostMachReceivedPort]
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
  public func receiveComplex(
    maximumPayloadBytes: Int, maximumPortDescriptors: Int,
    timeoutMilliseconds: UInt32? = nil, auditSender: Bool = false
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
  public static func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    portDescriptors: [HostMachPortDescriptor], timeoutMilliseconds: UInt32? = nil
  ) throws {
    throw HostError("mach message send unsupported", code: ENOSYS)
  }
  public static func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, portDescriptors: [HostMachPortDescriptor],
    timeoutMilliseconds: UInt32? = nil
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
  public static func callComplex(
    requestPayload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, portDescriptors: [HostMachPortDescriptor],
    maximumReplyPayloadBytes: Int, maximumReplyPortDescriptors: Int,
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
  public static func receiveComplex(
    on port: borrowing HostPort, maximumPayloadBytes: Int, maximumPortDescriptors: Int,
    timeoutMilliseconds: UInt32? = nil, auditSender: Bool = false
  ) throws -> HostMachMessage {
    throw HostError("mach message receive unsupported", code: ENOSYS)
  }
}
#endif
