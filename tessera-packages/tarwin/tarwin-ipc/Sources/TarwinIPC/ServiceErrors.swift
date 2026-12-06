import TarwinSyscallExact

/// One decoded Tessera service error body. The fields intentionally keep the
/// wire subsystem and flags: Channel.call copies the service's own error into
/// its completion rather than reclassifying it as a kernel error.
public struct ServiceWireError: Equatable {
  public let code: UInt32
  public let subsystem: UInt16
  public let flags: UInt16
  public let detail: UInt64

  public init(code: UInt32, subsystem: UInt16, flags: UInt16, detail: UInt64) {
    self.code = code
    self.subsystem = subsystem
    self.flags = flags
    self.detail = detail
  }

  /// Whether these fields form one exact structured Error on the wire:
  /// a known nonzero code owned by its subsystem, the detail shape that
  /// code defines and exactly the flags the code implies. DeviceKit's
  /// reserved errors are exact when they are owned by DeviceKit, because
  /// that subsystem owns their detail and backend-flag meanings.
  ///
  /// Producers use this before publishing an error reply. A service loop
  /// must never put a malformed generated error on the wire merely because
  /// the 16-byte body physically fits: exactness is part of the contract
  /// the client and the kernel's completion mapping rely on.
  public var isWireExact: Bool {
    let packed = UInt64(code) | UInt64(subsystem) << 32 | UInt64(flags) << 48
    return errorWireExactnessIssue(packed: packed, detail: detail) == nil
  }
}

@inline(__always)
private func littleEndian16(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt16 {
  unsafe UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
}

@inline(__always)
private func littleEndian32(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt32 {
  unsafe UInt32(bytes[offset]) | UInt32(bytes[offset + 1]) << 8
    | UInt32(bytes[offset + 2]) << 16 | UInt32(bytes[offset + 3]) << 24
}

@inline(__always)
private func littleEndian64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 { value |= unsafe UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

/// Decode the service error carried by a well-formed error reply. The kernel
/// is deliberately strict only at the boundary where it copies the error into
/// a completion: RESPONSE and ERROR must both be set, the body must be exactly
/// one 16-byte Error after the 24-byte wire header, and the structured error
/// must satisfy the exact wire contract (known ownership, exact implied flags
/// and the detail shape its code defines). A malformed ERROR-tagged message is
/// not rewritten by the kernel; it remains response payload for client-side
/// wire validation.
public func serviceResponseError(_ bytes: UnsafeRawBufferPointer) -> ServiceWireError? {
  // The strict shape is 24 bytes of MessageHeader plus exactly one 16-byte
  // Error body. serviceResponseTransaction independently rejects a zero
  // transaction and a missing RESPONSE bit.
  guard bytes.count == 40, unsafe serviceResponseTransaction(bytes) != nil else { return nil }
  let messageFlags = unsafe littleEndian32(bytes, at: 16)
  guard messageFlags & 2 != 0 else { return nil }
  let code = unsafe littleEndian32(bytes, at: 24)
  guard code != 0 else { return nil }
  let subsystem = unsafe littleEndian16(bytes, at: 28)
  let flags = unsafe littleEndian16(bytes, at: 30)
  let detail = unsafe littleEndian64(bytes, at: 32)
  let packed = UInt64(code) | UInt64(subsystem) << 32 | UInt64(flags) << 48
  guard errorWireExactnessIssue(packed: packed, detail: detail) == nil else { return nil }
  return ServiceWireError(
    code: code,
    subsystem: subsystem,
    flags: flags,
    detail: detail)
}

/// Fill the error/result fields of a Channel.call completion for a response
/// whose byte and handle copies succeeded. CompletionPort supplies key, kind
/// and timestamp when the operation finishes. A well-formed error reply keeps
/// its service subsystem, flags and detail exactly; ordinary replies report
/// the copied byte and handle counts. Because a nonzero completion error
/// means no result object was added, error replies report zero in both result
/// lanes even if the malformed service message also carried handles.
public func serviceCallCompletion(
  response: UnsafeRawBufferPointer, byteCount: Int, handleCount: Int
) -> PortPacket {
  var packet = PortPacket()
  if let error = unsafe serviceResponseError(response) {
    packet.error = error.code
    packet.subsystem = error.subsystem
    packet.errorFlags = error.flags
    packet.detail = error.detail
    // §5.2: when a completion error is not Ok, result0 is zero and nothing
    // was added. Error replies therefore cannot carry result handles into
    // the caller's table; the transport consumes and drops any that arrive.
  } else {
    packet.result0 = UInt64(byteCount)
    packet.result1 = UInt64(handleCount)
  }
  return packet
}
