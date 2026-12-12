import TarwinSyscallExact

/// Exact wire edges of the train-private device end of a Stream. These
/// validators cover only the fixed records, scalar vocabularies and user
/// spans carried by the trap. Stream-end identity, rights, ring state,
/// Memory object size and authority, format negotiation, completion-port
/// capacity and device semantics remain stream implementation evidence.
///
/// The device-end provider copies its fixed records as little-endian
/// eight-byte words. Consequently these records and the variable Memory
/// handle-name vector use Appendix A.3 word alignment; they are not the
/// byte-granular public client spans of LibTessera's Stream calls.

public enum DeviceStreamWireShape {
  public static let descriptorByteCount: UInt64 = 96
  public static let packetByteCount: UInt64 = 32
  public static let eventByteCount: UInt64 = 112
  public static let minimumBufferCount: UInt32 = 2
  public static let maximumBufferCount: UInt32 = 32
  public static let maximumBufferSize: UInt64 = 64 * 1024 * 1024
}

// Invariant: `bytes` has at least eight bytes at `offset`; fixed record
// length is proved before decoding. This is the little-endian syscall wire
// encoding, never Swift object layout.
private func deviceStreamWireUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    unsafe value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

private func deviceStreamWordSpanRefusal(
  address: UInt64, byteCount: UInt64, userRange: Range<UInt64>
) -> UserSpanRefusal? {
  switch assessSyscallTailBlock(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid:
    return nil
  case .zeroLengthNoAccess:
    // Every fixed record here is nonempty. The case is unreachable through
    // this helper's constants; map it rather than inventing a second kind.
    return .emptyUserRange
  case .refused(let refusal):
    return refusal
  }
}

public struct DeviceStreamDescriptorWireFacts: Equatable, Sendable {
  public var deviceClass: UInt32
  public var deviceId: UInt64
  public var bufferCount: UInt32
  public var bufferSize: UInt32
  public var flags: UInt32
  public var isOutput: Bool

  public init(
    deviceClass: UInt32, deviceId: UInt64, bufferCount: UInt32, bufferSize: UInt32,
    flags: UInt32, isOutput: Bool
  ) {
    self.deviceClass = deviceClass
    self.deviceId = deviceId
    self.bufferCount = bufferCount
    self.bufferSize = bufferSize
    self.flags = flags
    self.isOutput = isOutput
  }
}

public enum DeviceStreamDescriptorWireIssue: Equatable, Sendable {
  case invalidDescriptorSpan(UserSpanRefusal)
  case descriptorCopyFailed
  case unknownDeviceClass(UInt32)
  case invalidBufferCount(UInt32)
  case zeroBufferSize
  case bufferSizeTooLarge(UInt64)
  case unknownFlags(UInt32)
  case nonzeroReservedWord
}

public enum DeviceStreamDescriptorWireAssessment: Equatable, Sendable {
  case valid(DeviceStreamDescriptorWireFacts)
  case refused(DeviceStreamDescriptorWireIssue)
}

/// Decode and validate the immutable snapshot of one device-end ring
/// descriptor. The class is sensor, audio input, audio output, camera or
/// haptic (0...4); the real-ring geometry is 2...32 buffers with a nonzero
/// size at or below the fixed 64 MiB stream ceiling; only low-latency,
/// wakeup and exclusive (bits 0...2) are defined; and the reserved half-word
/// after flags is zero. The eight class-defined format words are opaque at
/// this boundary.
public func assessDeviceStreamDescriptorWire(
  address: UInt64, copied: UnsafeRawBufferPointer?, userRange: Range<UInt64>
) -> DeviceStreamDescriptorWireAssessment {
  if let refusal = deviceStreamWordSpanRefusal(
    address: address, byteCount: DeviceStreamWireShape.descriptorByteCount, userRange: userRange)
  {
    return .refused(.invalidDescriptorSpan(refusal))
  }
  guard let copied = unsafe copied,
    copied.count == Int(DeviceStreamWireShape.descriptorByteCount)
  else {
    return .refused(.descriptorCopyFailed)
  }
  let first = unsafe deviceStreamWireUInt64(copied, at: 0)
  let deviceId = unsafe deviceStreamWireUInt64(copied, at: 8)
  let geometry = unsafe deviceStreamWireUInt64(copied, at: 16)
  let flagWord = unsafe deviceStreamWireUInt64(copied, at: 24)
  let deviceClass = UInt32(truncatingIfNeeded: first)
  guard deviceClass <= 4 else { return .refused(.unknownDeviceClass(deviceClass)) }
  let count64 = geometry & 0xffff_ffff
  guard count64 >= UInt64(DeviceStreamWireShape.minimumBufferCount),
    count64 <= UInt64(DeviceStreamWireShape.maximumBufferCount)
  else {
    return .refused(.invalidBufferCount(UInt32(truncatingIfNeeded: count64)))
  }
  let flags64 = flagWord & 0xffff_ffff
  let unknownFlags = UInt32(truncatingIfNeeded: flags64) & ~UInt32(7)
  guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
  guard flagWord >> 32 == 0 else { return .refused(.nonzeroReservedWord) }
  let size = geometry >> 32
  guard size != 0 else { return .refused(.zeroBufferSize) }
  guard size <= DeviceStreamWireShape.maximumBufferSize else {
    return .refused(.bufferSizeTooLarge(size))
  }
  let count = UInt32(truncatingIfNeeded: count64)
  return .valid(
    DeviceStreamDescriptorWireFacts(
      deviceClass: deviceClass, deviceId: deviceId, bufferCount: count,
      bufferSize: UInt32(truncatingIfNeeded: size), flags: UInt32(truncatingIfNeeded: flags64),
      isOutput: deviceClass == 2 || deviceClass == 4))
}

public enum DeviceStreamBuffersWireIssue: Equatable, Sendable {
  case invalidBufferSpan(UserSpanRefusal)
  case bufferCopyFailed
}

public enum DeviceStreamBuffersWireAssessment: Equatable, Sendable {
  case valid(byteCount: UInt64)
  case refused(DeviceStreamBuffersWireIssue)
}

/// Validate the aligned Memory handle-name vector selected by an already
/// valid descriptor. The handle values themselves are opaque input here:
/// existence, Memory type, rights, size suitability and duplication behavior
/// are object and memory-owner evidence.
public func assessDeviceStreamBuffersWire(
  address: UInt64, bufferCount: UInt32, copiedWords: UnsafeBufferPointer<UInt64>?,
  userRange: Range<UInt64>
) -> DeviceStreamBuffersWireAssessment {
  let byteCount = UInt64(bufferCount) * 8
  if let refusal = deviceStreamWordSpanRefusal(
    address: address, byteCount: byteCount, userRange: userRange)
  {
    return .refused(.invalidBufferSpan(refusal))
  }
  guard let copiedWords = unsafe copiedWords, copiedWords.count == Int(bufferCount) else {
    return .refused(.bufferCopyFailed)
  }
  return .valid(byteCount: byteCount)
}

public enum DeviceStreamCreateWireIssue: Equatable, Sendable {
  case descriptor(DeviceStreamDescriptorWireIssue)
  case buffers(DeviceStreamBuffersWireIssue)
}

public enum DeviceStreamCreateWireAssessment: Equatable, Sendable {
  case valid(DeviceStreamDescriptorWireFacts)
  case refused(DeviceStreamCreateWireIssue)
}

/// `Stream.create` validates and copies its descriptor before it looks at
/// the Memory handle-name vector. An invalid descriptor therefore hides all
/// buffer-vector input shape, exactly as in the production provider.
public func assessDeviceStreamCreateWire(
  descriptorAddress: UInt64, descriptorCopied: UnsafeRawBufferPointer?,
  buffersAddress: UInt64, bufferNamesCopied: UnsafeBufferPointer<UInt64>?,
  userRange: Range<UInt64>
) -> DeviceStreamCreateWireAssessment {
  switch unsafe assessDeviceStreamDescriptorWire(
    address: descriptorAddress, copied: descriptorCopied, userRange: userRange)
  {
  case .refused(let issue):
    return .refused(.descriptor(issue))
  case .valid(let facts):
    switch unsafe assessDeviceStreamBuffersWire(
      address: buffersAddress, bufferCount: facts.bufferCount,
      copiedWords: bufferNamesCopied, userRange: userRange)
    {
    case .valid:
      return .valid(facts)
    case .refused(let issue):
      return .refused(.buffers(issue))
    }
  }
}

public enum DeviceStreamNextWireAssessment: Equatable, Sendable {
  case validOutput
  case noOutputAccessRequired
  case refusedInvalidOutputSpan(UserSpanRefusal)
}

/// `Stream.next` writes its fixed 112-byte event only when stream state has
/// supplied one. When no event is available the output address is never
/// dereferenced, so even address zero carries no malformed-wire fact. When
/// an event is available the output is the provider's aligned fixed word
/// record. Whether a nominally in-range copy faults, whether the event is a
/// slot/state/flush/reconfiguration record and whether it is restored after
/// a failed copy remain implementation evidence.
public func assessDeviceStreamNextWire(
  outputAddress: UInt64, eventWillBeWritten: Bool, userRange: Range<UInt64>
) -> DeviceStreamNextWireAssessment {
  guard eventWillBeWritten else { return .noOutputAccessRequired }
  if let refusal = deviceStreamWordSpanRefusal(
    address: outputAddress, byteCount: DeviceStreamWireShape.eventByteCount, userRange: userRange)
  {
    return .refusedInvalidOutputSpan(refusal)
  }
  return .validOutput
}

public struct DeviceStreamPacketWireFacts: Equatable, Sendable {
  public var timestamp: UInt64
  public var length: UInt32
  public var flags: UInt32
  public var sequence: UInt64

  public init(timestamp: UInt64, length: UInt32, flags: UInt32, sequence: UInt64) {
    self.timestamp = timestamp
    self.length = length
    self.flags = flags
    self.sequence = sequence
  }
}

public enum DeviceStreamPacketWireIssue: Equatable, Sendable {
  case invalidPacketSpan(UserSpanRefusal)
  case packetCopyFailed
  case unknownFlags(UInt32)
  case nonzeroReservedWord
}

public enum DeviceStreamPacketWireAssessment: Equatable, Sendable {
  case valid(DeviceStreamPacketWireFacts)
  case refused(DeviceStreamPacketWireIssue)
}

/// Validate one immutable fixed StreamPacket snapshot. Timestamp, length and
/// sequence are opaque stream data; metadata flags are the four defined
/// discontinuity, end-of-stream, keyframe and silence bits; the final word
/// is reserved zero.
public func assessDeviceStreamPacketWire(
  address: UInt64, copied: UnsafeRawBufferPointer?, userRange: Range<UInt64>
) -> DeviceStreamPacketWireAssessment {
  if let refusal = deviceStreamWordSpanRefusal(
    address: address, byteCount: DeviceStreamWireShape.packetByteCount, userRange: userRange)
  {
    return .refused(.invalidPacketSpan(refusal))
  }
  guard let copied = unsafe copied,
    copied.count == Int(DeviceStreamWireShape.packetByteCount)
  else {
    return .refused(.packetCopyFailed)
  }
  let timestamp = unsafe deviceStreamWireUInt64(copied, at: 0)
  let lengthAndFlags = unsafe deviceStreamWireUInt64(copied, at: 8)
  let sequence = unsafe deviceStreamWireUInt64(copied, at: 16)
  let reserved = unsafe deviceStreamWireUInt64(copied, at: 24)
  let flags64 = lengthAndFlags >> 32
  let unknownFlags = UInt32(truncatingIfNeeded: flags64) & ~UInt32(0xf)
  guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
  guard reserved == 0 else { return .refused(.nonzeroReservedWord) }
  return .valid(
    DeviceStreamPacketWireFacts(
      timestamp: timestamp, length: UInt32(truncatingIfNeeded: lengthAndFlags),
      flags: UInt32(truncatingIfNeeded: flags64), sequence: sequence))
}

public enum DeviceStreamCompletionStatus: UInt32, Equatable, Sendable {
  case delivered = 0
  case overrun = 73
  case underrun = 74
}

public enum DeviceStreamCompleteWireIssue: Equatable, Sendable {
  case unknownStatus(UInt64)
  case packet(DeviceStreamPacketWireIssue)
}

public enum DeviceStreamCompleteWireAssessment: Equatable, Sendable {
  case valid(status: DeviceStreamCompletionStatus, packet: DeviceStreamPacketWireFacts)
  case refused(DeviceStreamCompleteWireIssue)
}

/// `Stream.complete` judges its closed completion-status vocabulary before
/// touching the packet record. The slot index carries no independent
/// malformed-wire width or range: which slots exist and which one the device
/// holds are ring-state evidence.
public func assessDeviceStreamCompleteWire(
  packetAddress: UInt64, packetCopied: UnsafeRawBufferPointer?, status: UInt64,
  userRange: Range<UInt64>
) -> DeviceStreamCompleteWireAssessment {
  let completionStatus: DeviceStreamCompletionStatus
  switch status {
  case 0: completionStatus = .delivered
  case 73: completionStatus = .overrun
  case 74: completionStatus = .underrun
  default: return .refused(.unknownStatus(status))
  }
  switch unsafe assessDeviceStreamPacketWire(
    address: packetAddress, copied: packetCopied, userRange: userRange)
  {
  case .valid(let packet):
    return .valid(status: completionStatus, packet: packet)
  case .refused(let issue):
    return .refused(.packet(issue))
  }
}

public enum DeviceStreamLostWireIssue: Equatable, Sendable {
  case unknownFlags(UInt64)
  case emptyReport
}

public enum DeviceStreamLostWireAssessment: Equatable, Sendable {
  case valid(count: UInt64, requeue: Bool)
  case refused(DeviceStreamLostWireIssue)
}

/// `Stream.lost` defines only flag bit zero, requeue. A zero count with no
/// requeue is an empty report and malformed; any nonzero count is exact
/// input even when it exceeds live ring population, because accounting for
/// that gap is stream-state evidence.
public func assessDeviceStreamLostWire(count: UInt64, flags: UInt64) -> DeviceStreamLostWireAssessment {
  let unknown = flags & ~UInt64(1)
  guard unknown == 0 else { return .refused(.unknownFlags(unknown)) }
  guard count != 0 || flags != 0 else { return .refused(.emptyReport) }
  return .valid(count: count, requeue: flags & 1 != 0)
}

public enum DeviceStreamConfigureWireIssue: Equatable, Sendable {
  case statusNotUInt32(UInt64)
  case descriptor(DeviceStreamDescriptorWireIssue)
  case buffers(DeviceStreamBuffersWireIssue)
}

public enum DeviceStreamConfigureWireAssessment: Equatable, Sendable {
  case validAcceptance(DeviceStreamDescriptorWireFacts)
  case validRefusal(error: UInt32)
  case refused(DeviceStreamConfigureWireIssue)
}

/// `Stream.configure` first narrows the status to UInt32. A nonzero status
/// is the refusal form: the device is answering the client's negotiation
/// with a LibTessera error code, so the descriptor and buffer addresses are
/// never copied and may be zero. A zero status is acceptance and then has
/// exactly Stream.create's descriptor and ring-vector shape.
public func assessDeviceStreamConfigureWire(
  statusWord: UInt64,
  descriptorAddress: UInt64, descriptorCopied: UnsafeRawBufferPointer?,
  buffersAddress: UInt64, bufferNamesCopied: UnsafeBufferPointer<UInt64>?,
  userRange: Range<UInt64>
) -> DeviceStreamConfigureWireAssessment {
  guard let status = UInt32(exactly: statusWord) else {
    return .refused(.statusNotUInt32(statusWord))
  }
  guard status == 0 else { return .validRefusal(error: status) }
  switch unsafe assessDeviceStreamCreateWire(
    descriptorAddress: descriptorAddress, descriptorCopied: descriptorCopied,
    buffersAddress: buffersAddress, bufferNamesCopied: bufferNamesCopied,
    userRange: userRange)
  {
  case .valid(let facts):
    return .validAcceptance(facts)
  case .refused(.descriptor(let issue)):
    return .refused(.descriptor(issue))
  case .refused(.buffers(let issue)):
    return .refused(.buffers(issue))
  }
}
