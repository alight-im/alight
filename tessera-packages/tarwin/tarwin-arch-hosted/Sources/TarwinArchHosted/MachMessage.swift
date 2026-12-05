#if os(macOS)
import CHostDarwin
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

/// Guard flags carried by a guarded port descriptor.
public struct HostMachPortGuardFlags: OptionSet, Sendable {
  public let rawValue: UInt16
  public init(rawValue: UInt16) { self.rawValue = rawValue }
  /// The receive right is marked immovable in the receiving task.
  public static let immovableReceive = HostMachPortGuardFlags(rawValue: 1)
  /// The sender asserted that the receive right was unguarded. Mach also uses
  /// this bit in flight while a guarded right is being moved; receiving an
  /// immovable right clears it again.
  public static let unguardedOnSend = HostMachPortGuardFlags(rawValue: 2)
}

/// One guarded receive right carried beside the inline bytes of a complex
/// Mach message. Mach supports these descriptors only as destructive receive
/// right moves; ordinary copy-send port transfer remains the non-destructive
/// port descriptor path.
public struct HostMachGuardedPortDescriptor: Sendable {
  /// The borrowed receive-right name used while the message is being sent.
  public let name: UInt32
  /// The guard context unlocking the right in the sender, or zero when the
  /// sender is asserting that the right is unguarded.
  public let context: UInt64
  /// The guard-transfer flags supplied to Mach.
  public let flags: HostMachPortGuardFlags

  private init(name: UInt32, context: UInt64, flags: HostMachPortGuardFlags) {
    self.name = name
    self.context = context
    self.flags = flags
  }

  /// Prepares the destructive move of a receive right. A guarded right may
  /// move only into an immovable guarded receive right in the receiver; an
  /// unguarded right may move either movably or into an immovable receiver.
  static func movingReceive(
    _ receive: borrowing HostPort, immovableReceive: Bool
  ) throws -> HostMachGuardedPortDescriptor {
    guard receive.kind == .receive else {
      throw HostError("mach guarded port descriptor", code: EINVAL)
    }
    var flags: HostMachPortGuardFlags = []
    if immovableReceive { flags.insert(.immovableReceive) }
    if let context = receive.guardContext {
      guard immovableReceive else {
        throw HostError("mach guarded port descriptor", code: EINVAL)
      }
      return HostMachGuardedPortDescriptor(name: receive.rawName, context: context, flags: flags)
    }
    flags.insert(.unguardedOnSend)
    return HostMachGuardedPortDescriptor(name: receive.rawName, context: 0, flags: flags)
  }
}

/// One out-of-line byte range carried beside the inline bytes of a complex
/// Mach message.
///
/// The transfer is non-destructive: Mach copies or copy-on-write references
/// the bytes while the send runs and never deallocates the sender's range
/// through this transport. The caller keeps the range valid until the send
/// returns. Received memory is owned by `HostMachReceivedMemory`.
public struct HostMachOutOfLineDescriptor: Sendable {
  /// The copy forms Mach carries in an out-of-line descriptor.
  public enum Copy: UInt32, Sendable {
    case physical = 0
    case virtual = 1
  }

  /// The borrowed address read while the message is being sent.
  public let address: UInt64
  /// Bytes read from `address`.
  public let bytes: Int
  /// Whether Mach copies or copy-on-write references the bytes.
  public let copy: Copy

  private init(address: UInt64, bytes: Int, copy: Copy) {
    self.address = address
    self.bytes = bytes
    self.copy = copy
  }

  /// Carries a borrowed byte range. Empty ranges belong in the inline
  /// payload: they have no memory ownership to transfer out of line.
  public static func copying(
    _ buffer: UnsafeRawBufferPointer, copy: Copy = .physical
  ) throws -> HostMachOutOfLineDescriptor {
    guard let base = buffer.baseAddress, buffer.count > 0 else {
      throw HostError("out-of-line descriptor", code: EINVAL)
    }
    return try copying(address: UInt64(UInt(bitPattern: base)), bytes: buffer.count, copy: copy)
  }

  /// Carries a borrowed range already named by address and byte count.
  public static func copying(
    address: UInt64, bytes: Int, copy: Copy = .physical
  ) throws -> HostMachOutOfLineDescriptor {
    guard address != 0, bytes > 0, bytes <= Int(UInt32.max) else {
      throw HostError("out-of-line descriptor", code: EINVAL)
    }
    return HostMachOutOfLineDescriptor(address: address, bytes: bytes, copy: copy)
  }
}

/// One descriptor in a complex Mach message, in the order the message
/// carries it.
public enum HostMachDescriptor: Sendable {
  case port(HostMachPortDescriptor)
  case guardedPort(HostMachGuardedPortDescriptor)
  case outOfLine(HostMachOutOfLineDescriptor)
}

/// A kernel notification about a Mach port right.
///
/// `sendOnce` is the notification Mach itself sends to the reply port when a
/// send-once right dies unused. The other forms are the armed notifications
/// whose fields Mach carries: the make-send count for no-senders, the port
/// name for send-possible, dead-name and port-deleted, and the transferred
/// receive right for port-destroyed.
public enum HostMachPortNotification: Equatable, Sendable {
  case noSenders(makeSendCount: UInt32)
  case sendPossible(port: UInt32)
  case deadName(port: UInt32)
  case portDeleted(port: UInt32)
  case portDestroyed
  case sendOnce
}

/// A Mach port notification request.
///
/// No-senders applies to a receive right and carries the make-send count used
/// by Mach's immediate-notification test. Dead-name and send-possible apply
/// to a send or send-once right and must be armed while the right is live.
/// For send-possible, `armWhenPossible` is Mach's sync bit: when set and the
/// destination can already accept a message the notification is sent immediately, otherwise
/// the request is armed for the next queue-space transition. Mach keeps one
/// request slot per send or send-once right, so these two forms replace one
/// another.
public enum HostMachPortNotificationRequest: Sendable {
  case noSenders(makeSendCount: UInt32)
  case sendPossible(armWhenPossible: Bool)
  case deadName
  case portDestroyed
}

/// A subject identity decoded from a Mach audit token through the host's
/// audit-system extraction routines.
///
/// `processID` alone names only the process number at one instant and can be
/// recycled. `processID` with `processVersion` distinguishes executions that
/// reuse one process number, which is the identity a user-mode gate may use
/// when matching a message sender against a task capability.
public struct HostAuditIdentity: Equatable, Sendable {
  /// The audit user identity assigned when the subject's session began.
  public let auditUserID: UInt32
  /// The effective user identity at the audited operation.
  public let effectiveUserID: UInt32
  /// The effective group identity at the audited operation.
  public let effectiveGroupID: UInt32
  /// The real user identity at the audited operation.
  public let realUserID: UInt32
  /// The real group identity at the audited operation.
  public let realGroupID: UInt32
  /// The process number, which may later be recycled.
  public let processID: Int32
  /// The execution generation paired with `processID`.
  public let processVersion: Int32
  /// The audit session containing the subject.
  public let auditSessionID: Int32

  public init(
    auditUserID: UInt32, effectiveUserID: UInt32, effectiveGroupID: UInt32,
    realUserID: UInt32, realGroupID: UInt32,
    processID: Int32, processVersion: Int32, auditSessionID: Int32
  ) {
    self.auditUserID = auditUserID
    self.effectiveUserID = effectiveUserID
    self.effectiveGroupID = effectiveGroupID
    self.realUserID = realUserID
    self.realGroupID = realGroupID
    self.processID = processID
    self.processVersion = processVersion
    self.auditSessionID = auditSessionID
  }
}

#if os(macOS)
/// Exclusive ownership of one out-of-line memory range received in a Mach
/// message.
///
/// The kernel allocated or referenced the range for this task when it
/// received the message. Dropping the owner or closing it deallocates exactly
/// that range exactly once. `withBytes` holds the ownership lock for the
/// duration of its closure, so the bytes cannot be closed underneath it; the
/// closure must not call `close` on the same owner.
public final class HostMachReceivedMemory: @unchecked Sendable {
  private let lock = NSLock()
  private var address: mach_vm_address_t
  /// Bytes in the received range.
  public let bytes: Int
  /// The copy form the sender supplied.
  public let copy: HostMachOutOfLineDescriptor.Copy

  fileprivate init(adopting address: mach_vm_address_t, bytes: Int, copy: HostMachOutOfLineDescriptor.Copy) {
    self.address = address
    self.bytes = bytes
    self.copy = copy
  }

  /// Whether the range has been closed or destroyed.
  public var isSpent: Bool {
    lock.lock()
    defer { lock.unlock() }
    return address == 0
  }

  /// Reads the bytes while this owner keeps them mapped.
  public func withBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) throws -> R {
    lock.lock()
    defer { lock.unlock() }
    guard address != 0, let pointer = UnsafeRawPointer(bitPattern: UInt(address)) else {
      throw HostError("out-of-line memory", code: ESRCH)
    }
    return try body(UnsafeRawBufferPointer(start: pointer, count: bytes))
  }

  /// Copies the received bytes out of the owned mapping.
  public func copyBytes() throws -> [UInt8] {
    try withBytes { Array($0) }
  }

  /// Deallocates the received range without copying it. Idempotent.
  public func close() {
    lock.lock()
    let range = address
    address = 0
    lock.unlock()
    guard range != 0 else { return }
    _ = mach_vm_deallocate(mach_task_self_, range, mach_vm_size_t(bytes))
  }

  deinit { close() }
}
#elseif os(Linux)
/// Mach out-of-line memory does not exist on Linux.
public final class HostMachReceivedMemory: @unchecked Sendable {
  public let bytes: Int = 0
  public let copy: HostMachOutOfLineDescriptor.Copy = .physical
  public var isSpent: Bool { true }
  public func withBytes<R>(_ body: (UnsafeRawBufferPointer) throws -> R) throws -> R {
    throw HostError("out-of-line memory unsupported", code: ENOSYS)
  }
  public func copyBytes() throws -> [UInt8] {
    throw HostError("out-of-line memory unsupported", code: ENOSYS)
  }
  public func close() {}
}
#endif

/// One descriptor received in a complex Mach message, in message order.
public enum HostMachReceivedDescriptor: Sendable {
  case port(HostMachReceivedPort)
  case guardedPort(HostMachReceivedPort)
  case outOfLine(HostMachReceivedMemory)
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
  /// The guard context Mach supplied for a guarded receive right.
  public let guardContext: UInt64?
  /// The guard flags Mach supplied with a guarded port descriptor.
  public let guardFlags: HostMachPortGuardFlags?

  fileprivate init(
    adopting rawName: UInt32, kind: Kind,
    guardContext: UInt64? = nil, guardFlags: HostMachPortGuardFlags? = nil
  ) {
    name = rawName
    self.kind = kind
    self.guardContext = guardContext
    self.guardFlags = guardFlags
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
    let receivedGuardContext = guardFlags?.contains(.immovableReceive) == true ? guardContext : nil
    return HostPort(adopting: right, kind: portKind, guardContext: receivedGuardContext)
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
      let receivedGuardContext = guardFlags?.contains(.immovableReceive) == true ? guardContext : nil
      releaseHostReceiveRight(right, guardContext: receivedGuardContext)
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

private func hostAuditIdentity(_ raw: th_audit_identity) -> HostAuditIdentity {
  HostAuditIdentity(
    auditUserID: raw.audit_user_id,
    effectiveUserID: raw.effective_user_id,
    effectiveGroupID: raw.effective_group_id,
    realUserID: raw.real_user_id,
    realGroupID: raw.real_group_id,
    processID: raw.process_id,
    processVersion: raw.process_version,
    auditSessionID: raw.audit_session_id)
}

extension HostAuditIdentity {
  /// Reads the audited identity of the task named by a borrowed send right.
  public init(task port: borrowing HostPort) throws {
    guard port.kind == .send else {
      throw HostError("task audit identity", code: KERN_INVALID_RIGHT)
    }
    var raw = th_audit_identity()
    let result = th_task_audit_identity(port.rawName, &raw)
    guard result == KERN_SUCCESS else {
      throw HostError("task audit identity", code: result)
    }
    self = hostAuditIdentity(raw)
  }
}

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
  /// The sender's audited process number when requested. Prefer
  /// `senderAuditIdentity` when matching a live execution: process numbers
  /// can be recycled.
  public let senderPID: Int32?
  /// The sender's complete audited identity when requested.
  public let senderAuditIdentity: HostAuditIdentity?
  /// The receiving port's sequence number when audit trailers are requested.
  public let sequenceNumber: UInt32?
  /// Owned port rights carried by a complex message, in the order their
  /// port descriptors appear.
  public let ports: [HostMachReceivedPort]
  /// Owned out-of-line memory carried by a complex message, in the order
  /// its memory descriptors appear.
  public let outOfLineMemory: [HostMachReceivedMemory]
  /// Every owned descriptor the complex message carried, in message order.
  public let descriptors: [HostMachReceivedDescriptor]
  /// The decoded kernel port notification, when this message is one.
  public let notification: HostMachPortNotification?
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
      payload: payload, descriptors: [], bodyBytes: payload.count, id: id,
      destination: right, destinationDisposition: MACH_MSG_TYPE_MOVE_SEND_ONCE,
      timeoutMilliseconds: timeoutMilliseconds)
    guard status == KERN_SUCCESS else { throw HostError("send-once reply", code: status) }
  }

  /// Sends one complex reply carrying port rights beside its inline bytes.
  ///
  /// Validation happens before the send-once right is spent. Once the Mach
  /// send is attempted, success moves the right into the reply and failure
  /// destroys it, exactly as a simple answer does.
  public func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32,
    portDescriptors: [HostMachPortDescriptor], timeoutMilliseconds: UInt32? = nil
  ) throws {
    try sendComplex(payload: payload, id: id,
      descriptors: portDescriptors.map(HostMachDescriptor.port), timeoutMilliseconds: timeoutMilliseconds)
  }

  /// Sends one complex reply carrying port rights and out-of-line memory in
  /// descriptor order beside its inline bytes.
  public func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32,
    descriptors: [HostMachDescriptor], timeoutMilliseconds: UInt32? = nil
  ) throws {
    let bodyBytes = try HostMachTransport.validatedSendBodyBytes(
      payloadBytes: payload.count, descriptors: descriptors)
    guard let right = take() else { throw HostError("send-once reply", code: ESRCH) }
    let status = HostMachTransport.sendRaw(
      payload: payload, descriptors: descriptors, bodyBytes: bodyBytes, id: id,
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
    maximumOutOfLineDescriptors: Int = 0,
    timeoutMilliseconds: UInt32? = nil, auditSender: Bool = false,
    acceptGuardedPortDescriptors: Bool = false
  ) throws -> HostMachMessage {
    try HostMachTransport.receiveComplex(
      rawPort: rawName, maximumPayloadBytes: maximumPayloadBytes,
      maximumPortDescriptors: maximumPortDescriptors,
      maximumOutOfLineDescriptors: maximumOutOfLineDescriptors,
      timeoutMilliseconds: timeoutMilliseconds, auditSender: auditSender,
      acceptGuardedPortDescriptors: acceptGuardedPortDescriptors)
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
    timeoutMilliseconds: UInt32? = nil, armSendPossibleNotification: Bool = false
  ) throws {
    guard destination.kind == .send else { throw HostError("mach message destination", code: KERN_INVALID_RIGHT) }
    try validateSendPayload(payload.count)
    let status = sendRaw(
      payload: payload, descriptors: [], bodyBytes: payload.count, id: id,
      destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
      timeoutMilliseconds: timeoutMilliseconds,
      armSendPossibleNotification: armSendPossibleNotification)
    guard status == KERN_SUCCESS else { throw HostError("mach message send", code: status) }
  }

  /// Sends a simple message carrying a send-once right made from `replyOn`.
  public static func sendSimple(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, timeoutMilliseconds: UInt32? = nil,
    armSendPossibleNotification: Bool = false
  ) throws {
    guard destination.kind == .send, replyPort.kind == .receive else {
      throw HostError("mach message send port", code: KERN_INVALID_RIGHT)
    }
    try validateSendPayload(payload.count)
    let status = sendRaw(
      payload: payload, descriptors: [], bodyBytes: payload.count, id: id,
      destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
      reply: replyPort.rawName, timeoutMilliseconds: timeoutMilliseconds,
      armSendPossibleNotification: armSendPossibleNotification)
    guard status == KERN_SUCCESS else { throw HostError("mach message send", code: status) }
  }

  /// Sends a complex message carrying port rights beside its inline bytes.
  public static func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    portDescriptors: [HostMachPortDescriptor], timeoutMilliseconds: UInt32? = nil,
    armSendPossibleNotification: Bool = false
  ) throws {
    try sendComplex(payload: payload, id: id, to: destination,
      descriptors: portDescriptors.map(HostMachDescriptor.port), timeoutMilliseconds: timeoutMilliseconds,
      armSendPossibleNotification: armSendPossibleNotification)
  }

  /// Sends a complex message carrying port rights and out-of-line memory in
  /// descriptor order beside its inline bytes.
  public static func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    descriptors: [HostMachDescriptor], timeoutMilliseconds: UInt32? = nil,
    armSendPossibleNotification: Bool = false
  ) throws {
    guard destination.kind == .send else { throw HostError("mach message destination", code: KERN_INVALID_RIGHT) }
    let bodyBytes = try validatedSendBodyBytes(payloadBytes: payload.count, descriptors: descriptors)
    let status = sendRaw(
      payload: payload, descriptors: descriptors, bodyBytes: bodyBytes, id: id,
      destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
      timeoutMilliseconds: timeoutMilliseconds,
      armSendPossibleNotification: armSendPossibleNotification)
    guard status == KERN_SUCCESS else { throw HostError("mach message send", code: status) }
  }

  /// Sends a complex message carrying port rights and a send-once reply right.
  public static func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, portDescriptors: [HostMachPortDescriptor],
    timeoutMilliseconds: UInt32? = nil, armSendPossibleNotification: Bool = false
  ) throws {
    try sendComplex(payload: payload, id: id, to: destination, replyOn: replyPort,
      descriptors: portDescriptors.map(HostMachDescriptor.port), timeoutMilliseconds: timeoutMilliseconds,
      armSendPossibleNotification: armSendPossibleNotification)
  }

  /// Sends a complex message carrying descriptors in order and a send-once
  /// reply right.
  public static func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, descriptors: [HostMachDescriptor],
    timeoutMilliseconds: UInt32? = nil, armSendPossibleNotification: Bool = false
  ) throws {
    guard destination.kind == .send, replyPort.kind == .receive else {
      throw HostError("mach message send port", code: KERN_INVALID_RIGHT)
    }
    let bodyBytes = try validatedSendBodyBytes(payloadBytes: payload.count, descriptors: descriptors)
    let status = sendRaw(
      payload: payload, descriptors: descriptors, bodyBytes: bodyBytes, id: id,
      destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
      reply: replyPort.rawName, timeoutMilliseconds: timeoutMilliseconds,
      armSendPossibleNotification: armSendPossibleNotification)
    guard status == KERN_SUCCESS else { throw HostError("mach message send", code: status) }
  }

  /// Sends a receive right away in a guarded port descriptor. The move is
  /// destructive once local validation has passed: success gives the receive
  /// right to the message's receiver, while Mach consumes the moved right
  /// atomically even when the send itself fails. The caller never retains a
  /// second ownership path.
  ///
  /// A right created with `HostPort.guardedReceive` may move only with
  /// `immovableReceive`; Mach's valid flag encodings do not offer a movable
  /// transfer of a guarded receive right. An unguarded right may move plainly
  /// or become an immovable guarded receive right in the receiver.
  public static func sendMovingReceive(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    receive: consuming HostPort, immovableReceive: Bool = false,
    timeoutMilliseconds: UInt32? = nil, armSendPossibleNotification: Bool = false
  ) throws {
    guard destination.kind == .send, receive.kind == .receive else {
      throw HostError("mach guarded receive move", code: KERN_INVALID_RIGHT)
    }
    let descriptor = try HostMachGuardedPortDescriptor.movingReceive(
      receive, immovableReceive: immovableReceive)
    let bodyBytes = try validatedSendBodyBytes(
      payloadBytes: payload.count, descriptors: [.guardedPort(descriptor)])
    _ = receive.moveOwnership()
    let status = sendRaw(
      payload: payload, descriptors: [.guardedPort(descriptor)], bodyBytes: bodyBytes, id: id,
      destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
      timeoutMilliseconds: timeoutMilliseconds,
      armSendPossibleNotification: armSendPossibleNotification)
    guard status == KERN_SUCCESS else {
      throw HostError("mach guarded receive move", code: status)
    }
  }

  /// Sends a request and waits for its response in one `mach_msg` call.
  ///
  /// Correlating the response is the caller's protocol: the returned message
  /// carries its identifier and bytes exactly as received. A timeout is in
  /// Mach milliseconds and applies to both halves of the combined call.
  public static func callSimple(
    requestPayload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, maximumReplyPayloadBytes: Int,
    timeoutMilliseconds: UInt32? = nil, armSendPossibleNotification: Bool = false
  ) throws -> HostMachMessage {
    guard destination.kind == .send, replyPort.kind == .receive else {
      throw HostError("mach message call port", code: KERN_INVALID_RIGHT)
    }
    try validateSendPayload(requestPayload.count)
    try validatePayload(maximumReplyPayloadBytes)
    return try withPacket(
      payloadBytes: max(requestPayload.count, maximumReplyPayloadBytes),
      trailerBytes: MemoryLayout<mach_msg_security_trailer_t>.size) { packet in
      let size = prepareMessage(
        packet, id: id, payload: requestPayload, descriptors: [],
        destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
        reply: replyPort.rawName)
      var options = MACH_SEND_MSG | MACH_RCV_MSG
      if timeoutMilliseconds != nil { options |= MACH_SEND_TIMEOUT | MACH_RCV_TIMEOUT }
      if armSendPossibleNotification { options |= MACH_SEND_NOTIFY }
      let result = mach_msg(
        header(packet), options, size, UInt32(packet.count), replyPort.rawName,
        mach_msg_timeout_t(timeoutMilliseconds ?? 0), machNullPort)
      guard result == KERN_SUCCESS else { throw HostError("mach message call", code: result) }
      return try parseReceived(
        packet, audit: false, maximumPayloadBytes: maximumReplyPayloadBytes,
        maximumPortDescriptors: nil, maximumOutOfLineDescriptors: nil)
    }
  }

  /// Sends a complex request carrying port rights and waits for its response.
  public static func callComplex(
    requestPayload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, portDescriptors: [HostMachPortDescriptor],
    maximumReplyPayloadBytes: Int, maximumReplyPortDescriptors: Int,
    timeoutMilliseconds: UInt32? = nil, acceptGuardedPortDescriptors: Bool = false,
    armSendPossibleNotification: Bool = false
  ) throws -> HostMachMessage {
    try callComplex(
      requestPayload: requestPayload, id: id, to: destination, replyOn: replyPort,
      descriptors: portDescriptors.map(HostMachDescriptor.port),
      maximumReplyPayloadBytes: maximumReplyPayloadBytes,
      maximumReplyPortDescriptors: maximumReplyPortDescriptors,
      timeoutMilliseconds: timeoutMilliseconds,
      acceptGuardedPortDescriptors: acceptGuardedPortDescriptors,
      armSendPossibleNotification: armSendPossibleNotification)
  }

  /// Sends a complex request carrying descriptors in order and waits for its
  /// response, accepting the caller's chosen descriptor flavors in reply.
  public static func callComplex(
    requestPayload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, descriptors: [HostMachDescriptor],
    maximumReplyPayloadBytes: Int, maximumReplyPortDescriptors: Int,
    maximumReplyOutOfLineDescriptors: Int = 0,
    timeoutMilliseconds: UInt32? = nil, acceptGuardedPortDescriptors: Bool = false,
    armSendPossibleNotification: Bool = false
  ) throws -> HostMachMessage {
    guard destination.kind == .send, replyPort.kind == .receive else {
      throw HostError("mach message call port", code: KERN_INVALID_RIGHT)
    }
    let sendBodyBytes = try validatedSendBodyBytes(
      payloadBytes: requestPayload.count, descriptors: descriptors)
    let receiveBodyBytes = try validatedReceiveBodyBytes(
      payloadBytes: maximumReplyPayloadBytes, portDescriptorCount: maximumReplyPortDescriptors,
      outOfLineDescriptorCount: maximumReplyOutOfLineDescriptors)
    return try withPacket(
      payloadBytes: max(sendBodyBytes, receiveBodyBytes),
      trailerBytes: MemoryLayout<mach_msg_security_trailer_t>.size) { packet in
      let size = prepareMessage(
        packet, id: id, payload: requestPayload, descriptors: descriptors,
        destination: destination.rawName, destinationDisposition: MACH_MSG_TYPE_COPY_SEND,
        reply: replyPort.rawName)
      var options = MACH_SEND_MSG | MACH_RCV_MSG
      if timeoutMilliseconds != nil { options |= MACH_SEND_TIMEOUT | MACH_RCV_TIMEOUT }
      if armSendPossibleNotification { options |= MACH_SEND_NOTIFY }
      if acceptGuardedPortDescriptors { options |= Int32(th_mach_receive_guarded_option()) }
      let result = mach_msg(
        header(packet), options, size, UInt32(packet.count), replyPort.rawName,
        mach_msg_timeout_t(timeoutMilliseconds ?? 0), machNullPort)
      guard result == KERN_SUCCESS else { throw HostError("mach message call", code: result) }
      return try parseReceived(
        packet, audit: false, maximumPayloadBytes: maximumReplyPayloadBytes,
        maximumPortDescriptors: maximumReplyPortDescriptors,
        maximumOutOfLineDescriptors: maximumReplyOutOfLineDescriptors,
        acceptGuardedPortDescriptors: acceptGuardedPortDescriptors)
    }
  }

  /// Arms or replaces a port notification request.
  ///
  /// The notification port is a borrowed receive right. Each successful
  /// request moves a freshly made send-once right into the kernel request.
  /// For no-senders, dead-name and send-possible, any replaced request's
  /// send-once right is deallocated here, exactly once. A queued notification
  /// already sent from the replaced right remains a valid message, as it does
  /// in Mach. Mach does not replace an armed port-destroyed request: a second
  /// request for the same receive right fails until the first is delivered.
  public static func requestNotification(
    _ request: HostMachPortNotificationRequest, for port: borrowing HostPort,
    notifyOn notificationPort: borrowing HostPort
  ) throws {
    guard notificationPort.kind == .receive else {
      throw HostError("mach notification port", code: KERN_INVALID_RIGHT)
    }
    let id: Int32
    let sync: mach_port_mscount_t
    switch request {
    case .noSenders(let makeSendCount):
      guard port.kind == .receive else {
        throw HostError("mach no-senders notification", code: KERN_INVALID_RIGHT)
      }
      id = Int32(MACH_NOTIFY_NO_SENDERS)
      sync = makeSendCount
    case .sendPossible(let armWhenPossible):
      guard port.kind == .send || port.kind == .sendOnce else {
        throw HostError("mach send-possible notification", code: KERN_INVALID_RIGHT)
      }
      id = Int32(MACH_NOTIFY_SEND_POSSIBLE)
      sync = armWhenPossible ? 1 : 0
    case .deadName:
      guard port.kind == .send || port.kind == .sendOnce else {
        throw HostError("mach dead-name notification", code: KERN_INVALID_RIGHT)
      }
      id = Int32(MACH_NOTIFY_DEAD_NAME)
      sync = 0
    case .portDestroyed:
      guard port.kind == .receive else {
        throw HostError("mach port-destroyed notification", code: KERN_INVALID_RIGHT)
      }
      id = Int32(MACH_NOTIFY_PORT_DESTROYED)
      sync = 0
    }
    try requestNotificationRaw(
      id: id, sync: sync, name: port.rawName,
      notify: notificationPort.rawName, notifyType: MACH_MSG_TYPE_MAKE_SEND_ONCE)
  }

  /// Cancels a receive right's no-senders request. Cancellation is exact even
  /// when no request is armed; a replaced send-once right is released here.
  public static func cancelNoSendersNotification(for port: borrowing HostPort) throws {
    guard port.kind == .receive else {
      throw HostError("mach no-senders notification", code: KERN_INVALID_RIGHT)
    }
    try requestNotificationRaw(
      id: Int32(MACH_NOTIFY_NO_SENDERS), sync: 0, name: port.rawName,
      notify: machNullPort, notifyType: MACH_MSG_TYPE_PORT_SEND_ONCE)
  }

  /// Cancels the dead-name or send-possible request held by a send or
  /// send-once right. Mach stores those requests in one slot per right.
  public static func cancelSendRightNotification(for port: borrowing HostPort) throws {
    guard port.kind == .send || port.kind == .sendOnce else {
      throw HostError("mach send-right notification", code: KERN_INVALID_RIGHT)
    }
    try requestNotificationRaw(
      id: Int32(MACH_NOTIFY_DEAD_NAME), sync: 0, name: port.rawName,
      notify: machNullPort, notifyType: MACH_MSG_TYPE_PORT_SEND_ONCE)
  }

  private static func requestNotificationRaw(
    id: Int32, sync: mach_port_mscount_t, name: mach_port_t,
    notify: mach_port_t, notifyType: Int32
  ) throws {
    var previous: mach_port_t = machNullPort
    let result = mach_port_request_notification(
      mach_task_self_, name, id, sync, notify,
      mach_msg_type_name_t(notifyType), &previous)
    guard result == KERN_SUCCESS else { throw HostError("mach notification request", code: result) }
    if previous != machNullPort {
      _ = mach_port_deallocate(mach_task_self_, previous)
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
      ? MemoryLayout<mach_msg_audit_trailer_t>.size : MemoryLayout<mach_msg_security_trailer_t>.size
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
        maximumPortDescriptors: nil, maximumOutOfLineDescriptors: nil)
    }
  }

  /// Receives one message through a borrowed receive right, accepting up to
  /// `maximumPortDescriptors` port descriptors. Other descriptor flavors are
  /// destroyed as invalid because their ownership consequences are outside
  /// this transport.
  public static func receiveComplex(
    on port: borrowing HostPort, maximumPayloadBytes: Int, maximumPortDescriptors: Int,
    maximumOutOfLineDescriptors: Int = 0,
    timeoutMilliseconds: UInt32? = nil, auditSender: Bool = false,
    acceptGuardedPortDescriptors: Bool = false
  ) throws -> HostMachMessage {
    guard port.kind == .receive else { throw HostError("mach message receive port", code: KERN_INVALID_RIGHT) }
    return try receiveComplex(
      rawPort: port.rawName, maximumPayloadBytes: maximumPayloadBytes,
      maximumPortDescriptors: maximumPortDescriptors,
      maximumOutOfLineDescriptors: maximumOutOfLineDescriptors,
      timeoutMilliseconds: timeoutMilliseconds, auditSender: auditSender,
      acceptGuardedPortDescriptors: acceptGuardedPortDescriptors)
  }

  static func receiveComplex(
    rawPort: UInt32, maximumPayloadBytes: Int, maximumPortDescriptors: Int,
    maximumOutOfLineDescriptors: Int,
    timeoutMilliseconds: UInt32?, auditSender: Bool,
    acceptGuardedPortDescriptors: Bool
  ) throws -> HostMachMessage {
    let bodyBytes = try validatedReceiveBodyBytes(
      payloadBytes: maximumPayloadBytes, portDescriptorCount: maximumPortDescriptors,
      outOfLineDescriptorCount: maximumOutOfLineDescriptors)
    let trailerBytes = auditSender
      ? MemoryLayout<mach_msg_audit_trailer_t>.size : MemoryLayout<mach_msg_security_trailer_t>.size
    return try withPacket(payloadBytes: bodyBytes, trailerBytes: trailerBytes) { packet in
      var options = MACH_RCV_MSG
      if timeoutMilliseconds != nil { options |= MACH_RCV_TIMEOUT }
      if auditSender { options |= Int32(MACH_RCV_TRAILER_AUDIT) << 24 }
      if acceptGuardedPortDescriptors { options |= Int32(th_mach_receive_guarded_option()) }
      let result = mach_msg(
        header(packet), options, 0, UInt32(packet.count), rawPort,
        mach_msg_timeout_t(timeoutMilliseconds ?? 0), machNullPort)
      guard result == KERN_SUCCESS else { throw HostError("mach message receive", code: result) }
      return try parseReceived(
        packet, audit: auditSender, maximumPayloadBytes: maximumPayloadBytes,
        maximumPortDescriptors: maximumPortDescriptors,
        maximumOutOfLineDescriptors: maximumOutOfLineDescriptors,
        acceptGuardedPortDescriptors: acceptGuardedPortDescriptors)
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

  fileprivate static func validatedSendBodyBytes(
    payloadBytes: Int, descriptors: [HostMachDescriptor]
  ) throws -> Int {
    try validateSendPayload(payloadBytes)
    if descriptors.isEmpty { return payloadBytes }
    guard descriptors.count <= Int(UInt32.max) else {
      throw HostError("mach message descriptors", code: EOVERFLOW)
    }
    var descriptorTotal = 0
    for descriptor in descriptors {
      let bytes: Int
      switch descriptor {
      case .port: bytes = th_mach_port_descriptor_bytes()
      case .guardedPort: bytes = th_mach_guarded_port_descriptor_bytes()
      case .outOfLine: bytes = th_mach_ool_descriptor_bytes()
      }
      let (next, overflow) = descriptorTotal.addingReportingOverflow(bytes)
      guard !overflow else { throw HostError("mach message size", code: EOVERFLOW) }
      descriptorTotal = next
    }
    let countBytes = MemoryLayout<mach_msg_body_t>.size
    let (withCount, countOverflow) = countBytes.addingReportingOverflow(descriptorTotal)
    let (body, bodyOverflow) = payloadBytes.addingReportingOverflow(withCount)
    let (total, totalOverflow) = headerBytes.addingReportingOverflow(body)
    guard !countOverflow, !bodyOverflow, !totalOverflow,
      total <= Int(UInt32.max)
    else { throw HostError("mach message size", code: EOVERFLOW) }
    return body
  }

  private static func validatedReceiveBodyBytes(
    payloadBytes: Int, portDescriptorCount: Int, outOfLineDescriptorCount: Int
  ) throws -> Int {
    try validatePayload(payloadBytes)
    guard portDescriptorCount >= 0, outOfLineDescriptorCount >= 0 else {
      throw HostError("mach message descriptors", code: EINVAL)
    }
    if portDescriptorCount == 0, outOfLineDescriptorCount == 0 { return payloadBytes }
    let countBytes = MemoryLayout<mach_msg_body_t>.size
    // Descriptors have variable strides in the 64-bit user ABI. Reserving
    // the largest stride for each admitted port position leaves enough room
    // to inspect and reject an unsupported flavor rather than truncating it.
    let rejectedStride = max(
      th_mach_port_descriptor_bytes(), th_mach_ool_descriptor_bytes(),
      th_mach_guarded_port_descriptor_bytes())
    let (portTotal, portOverflow) = portDescriptorCount.multipliedReportingOverflow(by: rejectedStride)
    let (memoryTotal, memoryOverflow) = outOfLineDescriptorCount.multipliedReportingOverflow(
      by: th_mach_ool_descriptor_bytes())
    let (descriptorTotal, descriptorOverflow) = portTotal.addingReportingOverflow(memoryTotal)
    let (withCount, countOverflow) = countBytes.addingReportingOverflow(descriptorTotal)
    let (body, bodyOverflow) = payloadBytes.addingReportingOverflow(withCount)
    let (total, totalOverflow) = headerBytes.addingReportingOverflow(body)
    guard !portOverflow, !memoryOverflow, !descriptorOverflow, !countOverflow,
      !bodyOverflow, !totalOverflow, total <= Int(UInt32.max)
    else { throw HostError("mach message size", code: EOVERFLOW) }
    return body
  }

  fileprivate static func sendRaw(
    payload: UnsafeRawBufferPointer, descriptors: [HostMachDescriptor], bodyBytes: Int,
    id: Int32, destination: mach_port_t, destinationDisposition: Int32,
    reply: mach_port_t = machNullPort, timeoutMilliseconds: UInt32?,
    armSendPossibleNotification: Bool = false
  ) -> mach_msg_return_t {
    withPacket(payloadBytes: bodyBytes, trailerBytes: 0) { packet in
      let size = prepareMessage(
        packet, id: id, payload: payload, descriptors: descriptors,
        destination: destination, destinationDisposition: destinationDisposition, reply: reply)
      var options = MACH_SEND_MSG
      if timeoutMilliseconds != nil { options |= MACH_SEND_TIMEOUT }
      if armSendPossibleNotification { options |= MACH_SEND_NOTIFY }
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
    descriptors: [HostMachDescriptor], destination: mach_port_t,
    destinationDisposition: Int32, reply: mach_port_t
  ) -> mach_msg_size_t {
    var bits = UInt32(destinationDisposition)
    if reply != machNullPort { bits |= UInt32(MACH_MSG_TYPE_MAKE_SEND_ONCE) << 8 }
    if !descriptors.isEmpty { bits |= MACH_MSGH_BITS_COMPLEX }

    var offset = headerBytes
    if !descriptors.isEmpty {
      packet.storeBytes(of: UInt32(descriptors.count), toByteOffset: offset, as: UInt32.self)
      offset += MemoryLayout<mach_msg_body_t>.size
      for transferred in descriptors {
        switch transferred {
        case .port(let port):
          let descriptor = mach_msg_port_descriptor_t(
            name: port.name, pad1: 0, pad2: 0,
            disposition: port.transfer.rawValue, type: UInt32(MACH_MSG_PORT_DESCRIPTOR))
          packet.storeBytes(of: descriptor, toByteOffset: offset, as: mach_msg_port_descriptor_t.self)
          offset += th_mach_port_descriptor_bytes()
        case .guardedPort(let guarded):
          var descriptor = th_mach_guarded_port_descriptor()
          descriptor.context = guarded.context
          descriptor.name = guarded.name
          descriptor.flags = guarded.flags.rawValue
          descriptor.disposition = UInt8(MACH_MSG_TYPE_MOVE_RECEIVE)
          descriptor.type = UInt8(MACH_MSG_GUARDED_PORT_DESCRIPTOR)
          th_mach_write_guarded_port_descriptor(packet.baseAddress!.advanced(by: offset), &descriptor)
          offset += th_mach_guarded_port_descriptor_bytes()
        case .outOfLine(let memory):
          var descriptor = th_mach_ool_descriptor()
          descriptor.address = memory.address
          descriptor.size = UInt64(memory.bytes)
          descriptor.deallocate = 0
          descriptor.copy = UInt8(memory.copy.rawValue)
          th_mach_write_ool_descriptor(packet.baseAddress!.advanced(by: offset), &descriptor)
          offset += th_mach_ool_descriptor_bytes()
        }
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

  private enum ReceivedDescriptorRecord {
    case port(name: UInt32, kind: HostMachReceivedPort.Kind)
    case guardedPort(name: UInt32, context: UInt64, flags: HostMachPortGuardFlags)
    case memory(address: mach_vm_address_t, bytes: Int, copy: HostMachOutOfLineDescriptor.Copy)
  }

  private static func parseReceived(
    _ packet: UnsafeMutableRawBufferPointer, audit: Bool, maximumPayloadBytes: Int,
    maximumPortDescriptors: Int?, maximumOutOfLineDescriptors: Int?,
    acceptGuardedPortDescriptors: Bool = false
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
    let portDescriptorBytes = th_mach_port_descriptor_bytes()
    let guardedPortDescriptorBytes = th_mach_guarded_port_descriptor_bytes()
    let memoryDescriptorBytes = th_mach_ool_descriptor_bytes()
    var payloadOffset = headerBytes
    var receivedRecords: [ReceivedDescriptorRecord] = []
    if isComplex {
      guard let maximumPortDescriptors, let maximumOutOfLineDescriptors,
        maximumPortDescriptors >= 0, maximumOutOfLineDescriptors >= 0,
        size >= payloadOffset + countBytes
      else { throw invalid() }
      let count = UnsafeRawBufferPointer(packet).loadUnaligned(
        fromByteOffset: payloadOffset, as: UInt32.self)
      guard UInt64(count) <= UInt64(maximumPortDescriptors) + UInt64(maximumOutOfLineDescriptors)
      else { throw invalid() }
      payloadOffset += countBytes
      var portCount = 0
      var memoryCount = 0
      for _ in 0..<count {
        guard payloadOffset + MemoryLayout<mach_msg_type_descriptor_t>.size <= size else { throw invalid() }
        let type = UInt32(th_mach_descriptor_type(packet.baseAddress!.advanced(by: payloadOffset)))
        switch type {
        case UInt32(MACH_MSG_PORT_DESCRIPTOR):
          guard portCount < maximumPortDescriptors,
            payloadOffset + portDescriptorBytes <= size
          else { throw invalid() }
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
          receivedRecords.append(.port(name: descriptor.name, kind: rightKind))
          portCount += 1
          payloadOffset += portDescriptorBytes
        case UInt32(MACH_MSG_GUARDED_PORT_DESCRIPTOR):
          guard acceptGuardedPortDescriptors, portCount < maximumPortDescriptors,
            payloadOffset + guardedPortDescriptorBytes <= size
          else { throw invalid() }
          var descriptor = th_mach_guarded_port_descriptor()
          th_mach_read_guarded_port_descriptor(packet.baseAddress!.advanced(by: payloadOffset), &descriptor)
          guard UInt32(descriptor.type) == UInt32(MACH_MSG_GUARDED_PORT_DESCRIPTOR),
            descriptor.disposition == UInt8(MACH_MSG_TYPE_PORT_RECEIVE),
            descriptor.name != machNullPort, descriptor.name != mach_port_t.max,
            descriptor.flags != 0, descriptor.flags & ~UInt16(0x3) == 0
          else { throw invalid() }
          receivedRecords.append(.guardedPort(
            name: descriptor.name, context: descriptor.context,
            flags: HostMachPortGuardFlags(rawValue: descriptor.flags)))
          portCount += 1
          payloadOffset += guardedPortDescriptorBytes
        case UInt32(MACH_MSG_OOL_DESCRIPTOR):
          guard memoryCount < maximumOutOfLineDescriptors,
            payloadOffset + memoryDescriptorBytes <= size
          else { throw invalid() }
          var descriptor = th_mach_ool_descriptor()
          th_mach_read_ool_descriptor(packet.baseAddress!.advanced(by: payloadOffset), &descriptor)
          guard UInt32(descriptor.type) == UInt32(MACH_MSG_OOL_DESCRIPTOR),
            descriptor.address != 0, descriptor.size > 0, descriptor.size <= UInt64(Int.max),
            let copy = HostMachOutOfLineDescriptor.Copy(rawValue: UInt32(descriptor.copy))
          else { throw invalid() }
          receivedRecords.append(.memory(
            address: mach_vm_address_t(descriptor.address), bytes: Int(descriptor.size), copy: copy))
          memoryCount += 1
          payloadOffset += memoryDescriptorBytes
        default:
          throw invalid()
        }
      }
    }
    guard payloadOffset <= size, size - payloadOffset <= maximumPayloadBytes else { throw invalid() }
    let payload = Array(UnsafeRawBufferPointer(rebasing: packet[payloadOffset..<size]))

    var senderPID: Int32?
    var senderAuditIdentity: HostAuditIdentity?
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
      var token = trailer.msgh_audit
      var rawIdentity = th_audit_identity()
      th_mach_audit_identity(&token, &rawIdentity)
      let identity = hostAuditIdentity(rawIdentity)
      senderPID = identity.processID
      senderAuditIdentity = identity
      sequenceNumber = trailer.msgh_seqno
    }

    let notification: HostMachPortNotification?
    func notificationField() -> UInt32 {
      payload.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 8, as: UInt32.self) }
    }
    // These identifiers are kernel notification identifiers, but Mach does
    // not reserve them to the kernel. A user message with one of them and a
    // payload that is not the notification's own shape is still an ordinary
    // message; destroying it as malformed would lose both its bytes and its
    // rights.
    switch message.msgh_id {
    case Int32(MACH_NOTIFY_NO_SENDERS) where payload.count == 12:
      notification = .noSenders(makeSendCount: notificationField())
    case Int32(MACH_NOTIFY_SEND_POSSIBLE) where payload.count == 12:
      notification = .sendPossible(port: notificationField())
    case Int32(MACH_NOTIFY_DEAD_NAME) where payload.count == 12:
      notification = .deadName(port: notificationField())
    case Int32(MACH_NOTIFY_PORT_DELETED) where payload.count == 12:
      notification = .portDeleted(port: notificationField())
    case Int32(MACH_NOTIFY_PORT_DESTROYED) where payload.isEmpty:
      notification = .portDestroyed
    case Int32(MACH_NOTIFY_SEND_ONCE) where payload.isEmpty:
      notification = .sendOnce
    default:
      notification = nil
    }

    var reply: HostSendOnceRight?
    if hasReply {
      do { reply = try HostSendOnceRight(adopting: message.msgh_remote_port) }
      catch {
        mach_msg_destroy(head)
        throw error
      }
    }
    var ports: [HostMachReceivedPort] = []
    var memory: [HostMachReceivedMemory] = []
    var descriptors: [HostMachReceivedDescriptor] = []
    for record in receivedRecords {
      switch record {
      case .port(let name, let kind):
        let port = HostMachReceivedPort(adopting: name, kind: kind)
        ports.append(port)
        descriptors.append(.port(port))
      case .guardedPort(let name, let context, let flags):
        let port = HostMachReceivedPort(
          adopting: name, kind: .receive, guardContext: context, guardFlags: flags)
        ports.append(port)
        descriptors.append(.guardedPort(port))
      case .memory(let address, let bytes, let copy):
        let range = HostMachReceivedMemory(adopting: address, bytes: bytes, copy: copy)
        memory.append(range)
        descriptors.append(.outOfLine(range))
      }
    }
    return HostMachMessage(
      id: message.msgh_id, payload: payload, destination: message.msgh_local_port,
      reply: reply, senderPID: senderPID, senderAuditIdentity: senderAuditIdentity,
      sequenceNumber: sequenceNumber, ports: ports,
      outOfLineMemory: memory, descriptors: descriptors, notification: notification)
  }
}
#elseif os(Linux)
import Glibc

extension HostAuditIdentity {
  /// Mach task audit identities do not exist on Linux; lookup fails closed.
  public init(task port: borrowing HostPort) throws {
    throw HostError("task audit identity unsupported", code: ENOSYS)
  }
}

/// Mach messages are unavailable where Mach is not the host kernel.
public struct HostMachMessage: Sendable {
  public let id: Int32
  public let payload: [UInt8]
  public let destination: UInt32
  public let reply: HostSendOnceRight?
  public let senderPID: Int32?
  public let senderAuditIdentity: HostAuditIdentity?
  public let sequenceNumber: UInt32?
  public let ports: [HostMachReceivedPort]
  public let outOfLineMemory: [HostMachReceivedMemory]
  public let descriptors: [HostMachReceivedDescriptor]
  public let notification: HostMachPortNotification?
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
  public func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32,
    portDescriptors: [HostMachPortDescriptor], timeoutMilliseconds: UInt32? = nil
  ) throws {
    throw HostError("send-once reply unsupported", code: ENOSYS)
  }
  public func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32,
    descriptors: [HostMachDescriptor], timeoutMilliseconds: UInt32? = nil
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
    maximumOutOfLineDescriptors: Int = 0,
    timeoutMilliseconds: UInt32? = nil, auditSender: Bool = false,
    acceptGuardedPortDescriptors: Bool = false
  ) throws -> HostMachMessage {
    throw HostError("mach message receive unsupported", code: ENOSYS)
  }
}

/// Mach simple-message transport fails closed on Linux rather than imitating
/// kernel port ownership with file descriptors.
public enum HostMachTransport {
  public static func sendSimple(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    timeoutMilliseconds: UInt32? = nil, armSendPossibleNotification: Bool = false
  ) throws {
    throw HostError("mach message send unsupported", code: ENOSYS)
  }
  public static func sendSimple(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, timeoutMilliseconds: UInt32? = nil,
    armSendPossibleNotification: Bool = false
  ) throws {
    throw HostError("mach message send unsupported", code: ENOSYS)
  }
  public static func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    portDescriptors: [HostMachPortDescriptor], timeoutMilliseconds: UInt32? = nil,
    armSendPossibleNotification: Bool = false
  ) throws {
    throw HostError("mach message send unsupported", code: ENOSYS)
  }
  public static func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    descriptors: [HostMachDescriptor], timeoutMilliseconds: UInt32? = nil,
    armSendPossibleNotification: Bool = false
  ) throws {
    throw HostError("mach message send unsupported", code: ENOSYS)
  }
  public static func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, portDescriptors: [HostMachPortDescriptor],
    timeoutMilliseconds: UInt32? = nil, armSendPossibleNotification: Bool = false
  ) throws {
    throw HostError("mach message send unsupported", code: ENOSYS)
  }
  public static func sendComplex(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, descriptors: [HostMachDescriptor],
    timeoutMilliseconds: UInt32? = nil, armSendPossibleNotification: Bool = false
  ) throws {
    throw HostError("mach message send unsupported", code: ENOSYS)
  }
  public static func sendMovingReceive(
    payload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    receive: consuming HostPort, immovableReceive: Bool = false,
    timeoutMilliseconds: UInt32? = nil, armSendPossibleNotification: Bool = false
  ) throws {
    throw HostError("mach guarded receive move unsupported", code: ENOSYS)
  }
  public static func callSimple(
    requestPayload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, maximumReplyPayloadBytes: Int,
    timeoutMilliseconds: UInt32? = nil, armSendPossibleNotification: Bool = false
  ) throws -> HostMachMessage {
    throw HostError("mach message call unsupported", code: ENOSYS)
  }
  public static func callComplex(
    requestPayload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, portDescriptors: [HostMachPortDescriptor],
    maximumReplyPayloadBytes: Int, maximumReplyPortDescriptors: Int,
    timeoutMilliseconds: UInt32? = nil, acceptGuardedPortDescriptors: Bool = false,
    armSendPossibleNotification: Bool = false
  ) throws -> HostMachMessage {
    throw HostError("mach message call unsupported", code: ENOSYS)
  }
  public static func callComplex(
    requestPayload: UnsafeRawBufferPointer, id: Int32, to destination: borrowing HostPort,
    replyOn replyPort: borrowing HostPort, descriptors: [HostMachDescriptor],
    maximumReplyPayloadBytes: Int, maximumReplyPortDescriptors: Int,
    maximumReplyOutOfLineDescriptors: Int = 0,
    timeoutMilliseconds: UInt32? = nil, acceptGuardedPortDescriptors: Bool = false,
    armSendPossibleNotification: Bool = false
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
    maximumOutOfLineDescriptors: Int = 0,
    timeoutMilliseconds: UInt32? = nil, auditSender: Bool = false,
    acceptGuardedPortDescriptors: Bool = false
  ) throws -> HostMachMessage {
    throw HostError("mach message receive unsupported", code: ENOSYS)
  }
  /// Mach port notification requests do not exist on Linux.
  public static func requestNotification(
    _ request: HostMachPortNotificationRequest, for port: borrowing HostPort,
    notifyOn notificationPort: borrowing HostPort
  ) throws {
    throw HostError("mach notification request unsupported", code: ENOSYS)
  }
  public static func cancelNoSendersNotification(for port: borrowing HostPort) throws {
    throw HostError("mach notification request unsupported", code: ENOSYS)
  }
  public static func cancelSendRightNotification(for port: borrowing HostPort) throws {
    throw HostError("mach notification request unsupported", code: ENOSYS)
  }
}
#endif
