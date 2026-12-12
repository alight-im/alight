import TarwinSyscallExact

/// Exact wire edges of the Endpoint calls of LibTessera section 15. These
/// validators cover facts carried by the trap words and by input copied
/// synchronously at entry: scalar vocabularies, nonempty vector dimensions,
/// fixed address spans, selector-dependent option lengths and UTF-8 shape.
/// Endpoint existence, type, rights, entitlement, protocol/state admission,
/// interface existence, multicast membership, pacing horizon, queue capacity
/// and the bytes of payload buffers remain network implementation evidence.

private func endpointSpanRefusal(
  address: UInt64, byteCount: UInt64, userRange: Range<UInt64>
) -> UserSpanRefusal? {
  switch assessUserByteSpan(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid, .zeroLengthNoAccess:
    return nil
  case .refused(let refusal):
    return refusal
  }
}

public enum EndpointCreateWireIssue: Equatable, Sendable {
  case unknownFamily(UInt64)
  case unknownProtocol(UInt64)
  case unknownOptions(UInt64)
  case dualStackRequiresIPv6
}

public enum EndpointCreateWireAssessment: Equatable, Sendable {
  case valid(family: UInt32, proto: UInt32, options: UInt64)
  case refused(EndpointCreateWireIssue)
}

/// Endpoint.create's closed scalar vocabularies. Family 0 is IPv4 and 1 is
/// IPv6; protocol values 0...3 are TCP, UDP, raw and ICMP. ReuseAddress and
/// DualStack are bits 0 and 1, and DualStack has no meaning on an IPv4
/// endpoint. Entitlement, protocol support and object quota are not wire
/// shape.
public func assessEndpointCreateWire(
  familyWord: UInt64, protocolWord: UInt64, optionsWord: UInt64
) -> EndpointCreateWireAssessment {
  guard familyWord <= 1 else { return .refused(.unknownFamily(familyWord)) }
  guard protocolWord <= 3 else { return .refused(.unknownProtocol(protocolWord)) }
  let unknownOptions = optionsWord & ~UInt64(3)
  guard unknownOptions == 0 else { return .refused(.unknownOptions(unknownOptions)) }
  guard optionsWord & 2 == 0 || familyWord == 1 else {
    return .refused(.dualStackRequiresIPv6)
  }
  return .valid(family: UInt32(familyWord), proto: UInt32(protocolWord), options: optionsWord)
}

public enum EndpointScalarWireIssue: Equatable, Sendable {
  case backlogNotUInt32(UInt64)
  case unknownShutdownHow(UInt64)
}

public enum EndpointScalarWireAssessment: Equatable, Sendable {
  case valid
  case refused(EndpointScalarWireIssue)
}

/// Endpoint.listen's backlog is a UInt32 wire scalar. A zero or small value
/// is not malformed input: the endpoint implementation owns the exact policy
/// for whether it can express a useful pending-connection queue.
public func assessEndpointListenWire(backlogWord: UInt64) -> EndpointScalarWireAssessment {
  backlogWord <= UInt64(UInt32.max) ? .valid : .refused(.backlogNotUInt32(backlogWord))
}

/// Endpoint.shutdown's how selector is read, write or both (0...2).
public func assessEndpointShutdownWire(howWord: UInt64) -> EndpointScalarWireAssessment {
  howWord <= 2 ? .valid : .refused(.unknownShutdownHow(howWord))
}

public enum EndpointAddressWireIssue: Equatable, Sendable {
  case invalidAddressSpan(UserSpanRefusal)
}

public enum EndpointAddressWireAssessment: Equatable, Sendable {
  case valid
  case refused(EndpointAddressWireIssue)
}

/// Bind, connect, sendTo and receiveFrom name one complete 32-byte
/// NetAddress span. The direct syscall copies an input address or requires
/// the whole output span to exist before submission; the contents of the
/// address tuple are network evidence.
public func assessEndpointAddressWire(
  address: UInt64, userRange: Range<UInt64>
) -> EndpointAddressWireAssessment {
  if let refusal = endpointSpanRefusal(address: address, byteCount: 32, userRange: userRange) {
    return .refused(.invalidAddressSpan(refusal))
  }
  return .valid
}

public enum EndpointAcceptPeerWireAssessment: Equatable, Sendable {
  case validOutput
  case validOmitted
  case refused(EndpointAddressWireIssue)
}

/// Endpoint.accept's peer output is optional. Zero is the ABI's omitted
/// pointer and performs no access; a nonzero pointer must name the complete
/// 32-byte NetAddress record. Whether the implementation writes it is an
/// operation outcome, but it may never write outside this span.
public func assessEndpointAcceptPeerWire(
  peerAddress: UInt64, userRange: Range<UInt64>
) -> EndpointAcceptPeerWireAssessment {
  guard peerAddress != 0 else { return .validOmitted }
  switch assessEndpointAddressWire(address: peerAddress, userRange: userRange) {
  case .valid: return .validOutput
  case .refused(let issue): return .refused(issue)
  }
}

public enum EndpointVectorOperation: Equatable, Sendable {
  case send
  case receive
  case sendTo
  case receiveFrom
  case sendMany
  case receiveMany

  public var sends: Bool {
    switch self {
    case .send, .sendTo, .sendMany: return true
    case .receive, .receiveFrom, .receiveMany: return false
    }
  }

  /// Buffer vectors are 16-byte (address, length) entries. Datagram batch
  /// records are the fixed 56-byte wire record. Neither array is naturally
  /// aligned by the wire contract; records are copied as bytes.
  public var entryByteCount: UInt64 {
    switch self {
    case .send, .receive, .sendTo, .receiveFrom: return 16
    case .sendMany, .receiveMany: return 56
    }
  }
}

public enum EndpointVectorWireIssue: Equatable, Sendable {
  case emptyVector
  case tooManyEntries(UInt64)
  case invalidVectorSpan(UserSpanRefusal)
  case unknownFlags(UInt64)
}

public enum EndpointVectorWireAssessment: Equatable, Sendable {
  case valid(entryCount: UInt64, byteCount: UInt64, flags: UInt64)
  case refused(EndpointVectorWireIssue)
}

/// Validate the vector dimensions and flag vocabulary of one endpoint data
/// operation. The entry cap is the 1024-entry malformed-wire bound of the
/// generic EndpointIo entry provider, proved before multiplication. A zero
/// count is malformed rather than a no-access span: LibTessera's send and
/// receive operations are defined over a nonempty vector or batch. Send
/// operations admit Push, More and TransmitTime (bits 0...2); receive
/// operations admit Peek and WaitAll (bits 0...1). The first-buffer shape of
/// a timed send, protocol admissibility and every payload buffer named by a
/// copied entry remain network implementation evidence.
public func assessEndpointVectorWire(
  operation: EndpointVectorOperation,
  vectorAddress: UInt64, countWord: UInt64, flagsWord: UInt64,
  userRange: Range<UInt64>
) -> EndpointVectorWireAssessment {
  guard countWord != 0 else { return .refused(.emptyVector) }
  guard countWord <= 1024 else { return .refused(.tooManyEntries(countWord)) }
  let byteCount = countWord * operation.entryByteCount
  if let refusal = endpointSpanRefusal(
    address: vectorAddress, byteCount: byteCount, userRange: userRange)
  {
    return .refused(.invalidVectorSpan(refusal))
  }
  let allowedFlags = operation.sends ? UInt64(7) : UInt64(3)
  let unknownFlags = flagsWord & ~allowedFlags
  guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
  return .valid(entryCount: countWord, byteCount: byteCount, flags: flagsWord)
}

public enum EndpointOptionValueShape: Equatable, Sendable {
  /// Exactly one little-endian UInt32.
  case u32
  /// A 32-byte NetAddress followed by one little-endian interface UInt32.
  case multicastMembership
  /// Wire-format UTF-8; zero bytes clear the interface binding.
  case interfaceName
}

/// The version-1 selector-dependent value shape. Selectors 10 and 11 are
/// multicast membership, selector 18 is the interface name and every other
/// selector in 0...21 is exactly one UInt32.
public func endpointSetOptionValueShape(_ selector: UInt64) -> EndpointOptionValueShape? {
  guard selector <= 21 else { return nil }
  if selector == 10 || selector == 11 { return .multicastMembership }
  if selector == 18 { return .interfaceName }
  return .u32
}

public enum EndpointSetOptionWireIssue: Equatable, Sendable {
  case unknownOption(UInt64)
  case lengthNotUInt32(UInt64)
  case wrongValueLength(selector: UInt64, shape: EndpointOptionValueShape, length: UInt64)
  case invalidValueSpan(UserSpanRefusal)
  case valueCopyFailed
  case malformedUTF8InterfaceName
}

public enum EndpointSetOptionWireAssessment: Equatable, Sendable {
  case valid(selector: UInt32, shape: EndpointOptionValueShape, length: UInt64)
  case refused(EndpointSetOptionWireIssue)
}

/// Endpoint.setOption is synchronous, so its value bytes are immutable input
/// at the trap edge. The oracle therefore validates the exact selector-shaped
/// length and, for the interface-name selector, RFC 3629 UTF-8. It does not
/// interpret the bytes further: interface existence, multicast reachability,
/// numeric ranges owned by socket policy and protocol admissibility remain
/// network implementation evidence. `copied` is the immutable kernel snapshot
/// of exactly the declared span; nil models a copy failure. A zero-length
/// interface name performs no access and needs no copied bytes.
public func assessEndpointSetOptionWire(
  optionWord: UInt64, valueAddress: UInt64, lengthWord: UInt64,
  copied: UnsafeRawBufferPointer?, userRange: Range<UInt64>
) -> EndpointSetOptionWireAssessment {
  guard let shape = endpointSetOptionValueShape(optionWord) else {
    return .refused(.unknownOption(optionWord))
  }
  guard lengthWord <= UInt64(UInt32.max) else { return .refused(.lengthNotUInt32(lengthWord)) }
  switch shape {
  case .u32:
    guard lengthWord == 4 else {
      return .refused(.wrongValueLength(selector: optionWord, shape: shape, length: lengthWord))
    }
  case .multicastMembership:
    guard lengthWord == 36 else {
      return .refused(.wrongValueLength(selector: optionWord, shape: shape, length: lengthWord))
    }
  case .interfaceName:
    break
  }
  if let refusal = endpointSpanRefusal(
    address: valueAddress, byteCount: lengthWord, userRange: userRange)
  {
    return .refused(.invalidValueSpan(refusal))
  }
  if lengthWord != 0 {
    guard let copied = unsafe copied, copied.count == Int(lengthWord) else {
      return .refused(.valueCopyFailed)
    }
    let utf8Valid = unsafe utf8WireValid(copied)
    if shape == .interfaceName, !utf8Valid {
      return .refused(.malformedUTF8InterfaceName)
    }
  } else if let copied = unsafe copied, copied.count != 0 {
    return .refused(.valueCopyFailed)
  }
  return .valid(selector: UInt32(optionWord), shape: shape, length: lengthWord)
}

public enum EndpointGetOptionWireIssue: Equatable, Sendable {
  case unknownOption(UInt64)
  case capacityNotUInt32(UInt64)
  case invalidOutputSpan(UserSpanRefusal)
}

public enum EndpointGetOptionWireAssessment: Equatable, Sendable {
  case valid(selector: UInt32, capacity: UInt64)
  case zeroLengthNoAccess(selector: UInt32)
  case refused(EndpointGetOptionWireIssue)
}

/// Endpoint.getOption's output capacity is caller slack, not a malformed
/// fixed width: a short buffer remains the implementation's capacity result
/// so the exact option size can be learned. Zero capacity performs no user
/// access at any address.
public func assessEndpointGetOptionWire(
  optionWord: UInt64, outputAddress: UInt64, capacityWord: UInt64,
  userRange: Range<UInt64>
) -> EndpointGetOptionWireAssessment {
  guard optionWord <= 21 else { return .refused(.unknownOption(optionWord)) }
  guard capacityWord <= UInt64(UInt32.max) else {
    return .refused(.capacityNotUInt32(capacityWord))
  }
  switch assessUserByteSpan(
    address: outputAddress, byteCount: capacityWord, userRange: userRange)
  {
  case .valid:
    return .valid(selector: UInt32(optionWord), capacity: capacityWord)
  case .zeroLengthNoAccess:
    return .zeroLengthNoAccess(selector: UInt32(optionWord))
  case .refused(let refusal):
    return .refused(.invalidOutputSpan(refusal))
  }
}
