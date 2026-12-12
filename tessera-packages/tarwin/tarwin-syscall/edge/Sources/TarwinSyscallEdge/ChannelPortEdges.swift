import TarwinSyscallExact

/// Exact wire edges of the channel, service and completion-port calls. These
/// validators describe only operands carried by the trap: message dimensions,
/// array alignment, copied fixed records and user-memory extents. Handle
/// existence, type, rights, queue occupancy, ring ownership, cancellation
/// state and backend object bounds remain production-kernel evidence.

private enum WireSpan {
  case valid(Range<UInt64>)
  case refused(UserSpanRefusal)
}

private func wireSpan(
  address: UInt64, byteCount: UInt64, alignment: UInt64 = 1,
  userRange: Range<UInt64>
) -> WireSpan {
  switch assessUserByteSpan(
    address: address, byteCount: byteCount, userRange: userRange, alignment: alignment)
  {
  case .valid:
    return .valid(address..<(address + byteCount))
  case .zeroLengthNoAccess:
    return .valid(0..<0)
  case .refused(let refusal):
    return .refused(refusal)
  }
}

// Invariant: `bytes` has at least eight bytes at `offset`; every caller
// proves its fixed record size before decoding. This is little-endian wire
// encoding, never Swift object layout.
private func ipcWireUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    unsafe value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

public enum ChannelWriteWireIssue: Equatable, Sendable {
  case tooManyHandles(UInt64)
  case invalidHandleSpan(UserSpanRefusal)
  case payloadTooLong(UInt64)
  case invalidPayloadSpan(UserSpanRefusal)
}

public enum ChannelWriteWireAssessment: Equatable, Sendable {
  case valid(payloadByteCount: UInt64, handleCount: UInt64)
  case refused(ChannelWriteWireIssue)
}

/// Channel.write carries one byte-granular payload span and one aligned
/// array of whole u64 handle names. The 64-handle bound is proved before
/// multiplication, and either zero-length span performs no user access. The
/// payload limit is the one-message wire maximum; copy-on-write eligibility
/// is an implementation transfer decision, not a different wire shape.
public func assessChannelWriteWire(
  payloadAddress: UInt64, payloadByteCount: UInt64,
  handlesAddress: UInt64, handleCount: UInt64,
  userRange: Range<UInt64>
) -> ChannelWriteWireAssessment {
  guard handleCount <= 64 else { return .refused(.tooManyHandles(handleCount)) }
  switch wireSpan(
    address: handlesAddress, byteCount: handleCount * 8, alignment: 8, userRange: userRange)
  {
  case .valid: break
  case .refused(let refusal): return .refused(.invalidHandleSpan(refusal))
  }
  guard payloadByteCount <= 65_536 else { return .refused(.payloadTooLong(payloadByteCount)) }
  switch wireSpan(
    address: payloadAddress, byteCount: payloadByteCount, userRange: userRange)
  {
  case .valid:
    return .valid(payloadByteCount: payloadByteCount, handleCount: handleCount)
  case .refused(let refusal):
    return .refused(.invalidPayloadSpan(refusal))
  }
}

public enum ChannelReadWireIssue: Equatable, Sendable {
  case invalidPayloadSpan(UserSpanRefusal)
  case invalidHandleSpan(UserSpanRefusal)
  case overlappingOutput
}

public enum ChannelReadWireAssessment: Equatable, Sendable {
  case valid(payloadCapacity: UInt64, handleCapacity: UInt64)
  case refused(ChannelReadWireIssue)
}

/// Channel.read output capacities are not message sizes: capacities above
/// one legal message are clamped by the kernel, while zero capacity performs
/// no access. After clamping, the handle output is an aligned u64 array and
/// the two writable spans must be disjoint so message bytes cannot overwrite
/// handle names or vice versa.
public func assessChannelReadWire(
  payloadAddress: UInt64, payloadCapacityWord: UInt64,
  handlesAddress: UInt64, handleCapacityWord: UInt64,
  userRange: Range<UInt64>
) -> ChannelReadWireAssessment {
  let payloadCapacity = min(payloadCapacityWord, 65_536)
  let handleCapacity = min(handleCapacityWord, 64)
  let payload: Range<UInt64>
  switch wireSpan(
    address: payloadAddress, byteCount: payloadCapacity, userRange: userRange)
  {
  case .valid(let span): payload = span
  case .refused(let refusal): return .refused(.invalidPayloadSpan(refusal))
  }
  let handles: Range<UInt64>
  switch wireSpan(
    address: handlesAddress, byteCount: handleCapacity * 8, alignment: 8, userRange: userRange)
  {
  case .valid(let span): handles = span
  case .refused(let refusal): return .refused(.invalidHandleSpan(refusal))
  }
  guard !payload.overlaps(handles) else { return .refused(.overlappingOutput) }
  return .valid(payloadCapacity: payloadCapacity, handleCapacity: handleCapacity)
}

public struct ChannelCallWireFacts: Equatable, Sendable {
  public var requestByteCount: UInt64
  public var requestHandleCount: UInt32
  public var responseByteCapacity: UInt64
  public var responseHandleCapacity: UInt32

  public init(
    requestByteCount: UInt64, requestHandleCount: UInt32,
    responseByteCapacity: UInt64, responseHandleCapacity: UInt32
  ) {
    self.requestByteCount = requestByteCount
    self.requestHandleCount = requestHandleCount
    self.responseByteCapacity = responseByteCapacity
    self.responseHandleCapacity = responseHandleCapacity
  }
}

public enum ChannelCallWireIssue: Equatable, Sendable {
  case requestTooShort(UInt64)
  case requestTooLong(UInt64)
  case tooManyRequestHandles(UInt64)
  case responseCapacityNotInt(UInt64)
  case responseHandleCapacityNotUInt32(UInt64)
  case invalidRequestSpan(UserSpanRefusal)
  case invalidRequestHandleSpan(UserSpanRefusal)
  case invalidResponseSpan(UserSpanRefusal)
  case invalidResponseHandleSpan(UserSpanRefusal)
}

public enum ChannelCallWireAssessment: Equatable, Sendable {
  case valid(ChannelCallWireFacts)
  case refused(ChannelCallWireIssue)
}

/// Channel.call's request is a complete wire message and must therefore be
/// at least the 24-byte header. Response operands are capacities rather than
/// message sizes: they may be zero, but must be kernel-indexable widths.
/// Nonempty handle arrays are aligned u64 arrays. Deadline, port and key are
/// opaque scalar operands at this layer; handle authority is separate.
public func assessChannelCallWire(
  requestAddress: UInt64, requestByteCount: UInt64,
  requestHandlesAddress: UInt64, requestHandleCount: UInt64,
  responseAddress: UInt64, responseByteCapacity: UInt64,
  responseHandlesAddress: UInt64, responseHandleCapacity: UInt64,
  userRange: Range<UInt64>
) -> ChannelCallWireAssessment {
  guard requestByteCount >= 24 else { return .refused(.requestTooShort(requestByteCount)) }
  guard requestByteCount <= 65_536 else { return .refused(.requestTooLong(requestByteCount)) }
  guard requestHandleCount <= 64 else { return .refused(.tooManyRequestHandles(requestHandleCount)) }
  guard responseByteCapacity <= UInt64(Int.max) else {
    return .refused(.responseCapacityNotInt(responseByteCapacity))
  }
  guard responseHandleCapacity <= UInt64(UInt32.max) else {
    return .refused(.responseHandleCapacityNotUInt32(responseHandleCapacity))
  }
  switch wireSpan(
    address: requestAddress, byteCount: requestByteCount, userRange: userRange)
  {
  case .valid: break
  case .refused(let refusal): return .refused(.invalidRequestSpan(refusal))
  }
  switch wireSpan(
    address: requestHandlesAddress, byteCount: requestHandleCount * 8,
    alignment: 8, userRange: userRange)
  {
  case .valid: break
  case .refused(let refusal): return .refused(.invalidRequestHandleSpan(refusal))
  }
  switch wireSpan(
    address: responseAddress, byteCount: responseByteCapacity, userRange: userRange)
  {
  case .valid: break
  case .refused(let refusal): return .refused(.invalidResponseSpan(refusal))
  }
  switch wireSpan(
    address: responseHandlesAddress, byteCount: responseHandleCapacity * 8,
    alignment: 8, userRange: userRange)
  {
  case .valid: break
  case .refused(let refusal): return .refused(.invalidResponseHandleSpan(refusal))
  }
  return .valid(
    ChannelCallWireFacts(
      requestByteCount: requestByteCount,
      requestHandleCount: UInt32(requestHandleCount),
      responseByteCapacity: responseByteCapacity,
      responseHandleCapacity: UInt32(responseHandleCapacity)))
}

public struct PortRingWireFacts: Equatable, Sendable {
  public var memory: UInt64
  public var offset: UInt64
  public var length: UInt64
  public var entryCount: UInt32
  public var stride: UInt32

  public init(memory: UInt64, offset: UInt64, length: UInt64, entryCount: UInt32, stride: UInt32) {
    self.memory = memory
    self.offset = offset
    self.length = length
    self.entryCount = entryCount
    self.stride = stride
  }
}

public enum PortCreateWireIssue: Equatable, Sendable {
  case invalidDescriptorSpan(UserSpanRefusal)
  case descriptorCopyFailed
  case zeroMemoryHandle
  case nonzeroFlags(UInt64)
  case countNotUInt32(UInt64)
  case strideNotUInt32(UInt64)
  case misalignedOffset
  case invalidEntryCount(UInt64)
  case invalidRecordStride(UInt64)
  case lengthMismatch(expected: UInt64, actual: UInt64)
  case wrappingExtent
}

public enum PortCreateWireAssessment: Equatable, Sendable {
  case plain
  case ring(PortRingWireFacts)
  case refused(PortCreateWireIssue)
}

/// Port.create's zero word is the plain v1 port. Every nonzero word names
/// the train-private 48-byte ring descriptor, eight-byte aligned in user
/// memory. `copied` is the immutable kernel snapshot of that record. The
/// descriptor extent is exact: 4 KiB of ring records plus a submission and
/// completion array of `entryCount` 64-byte records each.
public func assessPortCreateWire(
  descriptorWord: UInt64, copied: UnsafeRawBufferPointer?, userRange: Range<UInt64>
) -> PortCreateWireAssessment {
  guard descriptorWord != 0 else { return .plain }
  switch wireSpan(address: descriptorWord, byteCount: 48, alignment: 8, userRange: userRange) {
  case .valid: break
  case .refused(let refusal): return .refused(.invalidDescriptorSpan(refusal))
  }
  guard let copied = unsafe copied, copied.count == 48 else {
    return .refused(.descriptorCopyFailed)
  }
  let memory = unsafe ipcWireUInt64(copied, at: 0)
  let offset = unsafe ipcWireUInt64(copied, at: 8)
  let length = unsafe ipcWireUInt64(copied, at: 16)
  let count = unsafe ipcWireUInt64(copied, at: 24)
  let stride = unsafe ipcWireUInt64(copied, at: 32)
  let flags = unsafe ipcWireUInt64(copied, at: 40)
  guard memory != 0 else { return .refused(.zeroMemoryHandle) }
  guard flags == 0 else { return .refused(.nonzeroFlags(flags)) }
  guard count <= UInt64(UInt32.max) else { return .refused(.countNotUInt32(count)) }
  guard stride <= UInt64(UInt32.max) else { return .refused(.strideNotUInt32(stride)) }
  guard offset & 4095 == 0 else { return .refused(.misalignedOffset) }
  guard count >= 64, count <= 65_536, count & (count - 1) == 0 else {
    return .refused(.invalidEntryCount(count))
  }
  guard stride == 64 else { return .refused(.invalidRecordStride(stride)) }
  let expected = 4096 + 2 * count * stride
  guard length == expected else { return .refused(.lengthMismatch(expected: expected, actual: length)) }
  guard offset <= UInt64.max - length else { return .refused(.wrappingExtent) }
  return .ring(
    PortRingWireFacts(
      memory: memory, offset: offset, length: length,
      entryCount: UInt32(count), stride: UInt32(stride)))
}

public struct PortPostWireFacts: Equatable, Sendable {
  public var key: UInt64
  public var errorWord: UInt64
  public var detail: UInt64
  public var flags: UInt32
  public var result0: UInt64
  public var result1: UInt64
  public var aux: UInt64

  public init(
    key: UInt64, errorWord: UInt64, detail: UInt64, flags: UInt32,
    result0: UInt64, result1: UInt64, aux: UInt64
  ) {
    self.key = key
    self.errorWord = errorWord
    self.detail = detail
    self.flags = flags
    self.result0 = result0
    self.result1 = result1
    self.aux = aux
  }
}

public enum PortPostWireIssue: Equatable, Sendable {
  case invalidPacketSpan(UserSpanRefusal)
  case packetCopyFailed
}

public enum PortPostWireAssessment: Equatable, Sendable {
  case valid(PortPostWireFacts)
  case refused(PortPostWireIssue)
}

/// Port.post copies one fixed 64-byte completion-shaped packet. The kernel
/// forces the user completion kind and the timestamp, so the low half of the
/// kind/flags word and the final timestamp word are ignored input rather
/// than semantic evidence; every other lane is copied exactly.
public func assessPortPostWire(
  packetAddress: UInt64, copied: UnsafeRawBufferPointer?, userRange: Range<UInt64>
) -> PortPostWireAssessment {
  switch wireSpan(address: packetAddress, byteCount: 64, alignment: 8, userRange: userRange) {
  case .valid: break
  case .refused(let refusal): return .refused(.invalidPacketSpan(refusal))
  }
  guard let copied = unsafe copied, copied.count == 64 else {
    return .refused(.packetCopyFailed)
  }
  return .valid(
    PortPostWireFacts(
      key: unsafe ipcWireUInt64(copied, at: 0),
      errorWord: unsafe ipcWireUInt64(copied, at: 8),
      detail: unsafe ipcWireUInt64(copied, at: 16),
      flags: UInt32(unsafe ipcWireUInt64(copied, at: 24) >> 32),
      result0: unsafe ipcWireUInt64(copied, at: 32),
      result1: unsafe ipcWireUInt64(copied, at: 40),
      aux: unsafe ipcWireUInt64(copied, at: 48)))
}

public enum ServiceReceiveWireIssue: Equatable, Sendable {
  case byteCapacityTooLong(UInt64)
  case tooManyHandles(UInt64)
  case invalidRequestSpan(UserSpanRefusal)
  case invalidHandleSpan(UserSpanRefusal)
}

public enum ServiceReceiveWireAssessment: Equatable, Sendable {
  case valid(byteCapacity: UInt64, handleCapacity: UInt64)
  case refused(ServiceReceiveWireIssue)
}

/// Service.receive output capacities are wire capacities, not a promise that
/// a message of that size exists. They are capped at one channel message and
/// unlike Channel.call's input request they are not required to reach the
/// 24-byte header: a smaller buffer is a valid offer that can produce the
/// object-level BufferTooSmall outcome. Nonempty handle arrays are aligned.
public func assessServiceReceiveWire(
  requestAddress: UInt64, byteCapacity: UInt64,
  requestHandlesAddress: UInt64, handleCapacity: UInt64,
  userRange: Range<UInt64>
) -> ServiceReceiveWireAssessment {
  guard byteCapacity <= 65_536 else { return .refused(.byteCapacityTooLong(byteCapacity)) }
  guard handleCapacity <= 64 else { return .refused(.tooManyHandles(handleCapacity)) }
  switch wireSpan(address: requestAddress, byteCount: byteCapacity, userRange: userRange) {
  case .valid: break
  case .refused(let refusal): return .refused(.invalidRequestSpan(refusal))
  }
  switch wireSpan(
    address: requestHandlesAddress, byteCount: handleCapacity * 8,
    alignment: 8, userRange: userRange)
  {
  case .valid:
    return .valid(byteCapacity: byteCapacity, handleCapacity: handleCapacity)
  case .refused(let refusal):
    return .refused(.invalidHandleSpan(refusal))
  }
}

public let serviceReplyWaitFlag: UInt64 = 1 << 63

public struct ServiceReplyWireFacts: Equatable, Sendable {
  public var waitsForRequest: Bool
  public var responseByteCount: UInt64
  public var responseHandleCount: UInt64
  public var requestByteCapacity: UInt64
  public var requestHandleCapacity: UInt64

  public init(
    waitsForRequest: Bool, responseByteCount: UInt64, responseHandleCount: UInt64,
    requestByteCapacity: UInt64, requestHandleCapacity: UInt64
  ) {
    self.waitsForRequest = waitsForRequest
    self.responseByteCount = responseByteCount
    self.responseHandleCount = responseHandleCount
    self.requestByteCapacity = requestByteCapacity
    self.requestHandleCapacity = requestHandleCapacity
  }
}

public enum ServiceReplyWireIssue: Equatable, Sendable {
  case zeroTransaction
  case responseTooShort(UInt64)
  case responseTooLong(UInt64)
  case tooManyResponseHandles(UInt64)
  case requestByteCapacityTooLong(UInt64)
  case tooManyRequestHandles(UInt64)
  case invalidMessageSpan(UserSpanRefusal)
  case invalidHandleSpan(UserSpanRefusal)
}

public enum ServiceReplyWireAssessment: Equatable, Sendable {
  case valid(ServiceReplyWireFacts)
  case refused(ServiceReplyWireIssue)
}

/// Service.reply carries a nonzero transaction and one complete response
/// message. In the combined reply-and-receive form the high bits of the last
/// word are the wait flag and the high halves of the two count words are the
/// capacities of the same buffers for the next request. Validation therefore
/// uses max(reply count, request capacity) for each shared buffer. In the
/// reply-only form the count words are not packed halves.
public func assessServiceReplyWire(
  transaction: UInt64,
  messageAddress: UInt64, byteCountWord: UInt64,
  handlesAddress: UInt64, handleCountWord: UInt64,
  userRange: Range<UInt64>
) -> ServiceReplyWireAssessment {
  guard transaction != 0 else { return .refused(.zeroTransaction) }
  let waits = handleCountWord & serviceReplyWaitFlag != 0
  let requestByteCapacity = waits ? byteCountWord >> 32 : 0
  let requestHandleCapacity = waits ? (handleCountWord & ~serviceReplyWaitFlag) >> 32 : 0
  let responseByteCount = waits ? byteCountWord & 0xffff_ffff : byteCountWord
  let responseHandleCount = waits ? handleCountWord & 0xffff_ffff : handleCountWord
  guard responseByteCount >= 24 else { return .refused(.responseTooShort(responseByteCount)) }
  guard responseByteCount <= 65_536 else { return .refused(.responseTooLong(responseByteCount)) }
  guard responseHandleCount <= 64 else { return .refused(.tooManyResponseHandles(responseHandleCount)) }
  guard requestByteCapacity <= 65_536 else {
    return .refused(.requestByteCapacityTooLong(requestByteCapacity))
  }
  guard requestHandleCapacity <= 64 else {
    return .refused(.tooManyRequestHandles(requestHandleCapacity))
  }
  switch wireSpan(
    address: messageAddress, byteCount: max(responseByteCount, requestByteCapacity),
    userRange: userRange)
  {
  case .valid: break
  case .refused(let refusal): return .refused(.invalidMessageSpan(refusal))
  }
  switch wireSpan(
    address: handlesAddress, byteCount: max(responseHandleCount, requestHandleCapacity) * 8,
    alignment: 8, userRange: userRange)
  {
  case .valid: break
  case .refused(let refusal): return .refused(.invalidHandleSpan(refusal))
  }
  return .valid(
    ServiceReplyWireFacts(
      waitsForRequest: waits,
      responseByteCount: responseByteCount,
      responseHandleCount: responseHandleCount,
      requestByteCapacity: requestByteCapacity,
      requestHandleCapacity: requestHandleCapacity))
}

public enum PortWaitWireIssue: Equatable, Sendable {
  case countNotUInt32(UInt64)
  case zeroCount
  case invalidOutputSpan(UserSpanRefusal)
}

public enum PortWaitWireAssessment: Equatable, Sendable {
  case valid(count: UInt32, byteCount: UInt64)
  case refused(PortWaitWireIssue)
}

/// Port.wait writes an eight-byte-aligned array of whole 64-byte completion
/// records. Its count is a nonzero UInt32; multiplication cannot overflow
/// after that width proof. Unlike byte-granular zero-length output, a zero
/// count is malformed because the call could neither dequeue nor honestly
/// sleep for a completion it has nowhere to publish.
public func assessPortWaitWire(
  outputAddress: UInt64, countWord: UInt64, userRange: Range<UInt64>
) -> PortWaitWireAssessment {
  guard let count = UInt32(exactly: countWord) else { return .refused(.countNotUInt32(countWord)) }
  guard count != 0 else { return .refused(.zeroCount) }
  let byteCount = UInt64(count) * 64
  switch wireSpan(address: outputAddress, byteCount: byteCount, alignment: 8, userRange: userRange) {
  case .valid:
    return .valid(count: count, byteCount: byteCount)
  case .refused(let refusal):
    return .refused(.invalidOutputSpan(refusal))
  }
}
