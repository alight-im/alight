import TarwinSyscallExact

/// Exact wire edges of the Launcher service's train-private `Launch.next`
/// and `Launch.complete` calls. These validators cover only the scalar trap
/// facts, the caller-declared output extent and the kernel-written request
/// record shape. The Launch resource's identity, table capacity, queue
/// state, handle type and rights, parent lifetime, port delivery and every
/// handle move remain launch implementation evidence.

public enum LaunchServiceWireShape {
  public static let headerByteCount: UInt64 = 128
  public static let entryByteCount: UInt64 = 16
  public static let maximumEntryCount: UInt64 = 259
  public static let maximumByteCount: UInt64 =
    headerByteCount + maximumEntryCount * entryByteCount
}

public enum LaunchNextWireIssue: Equatable, Sendable {
  case capacityBelowMaximum(UInt64)
  case invalidOutputSpan(UserSpanRefusal)
}

public enum LaunchNextWireAssessment: Equatable, Sendable {
  case valid(capacity: UInt64)
  case refused(LaunchNextWireIssue)
}

/// `Launch.next` must be given room for the largest request before queue
/// state is examined. The provider validates the whole caller-declared
/// output capacity, not merely the fixed maximum or the request eventually
/// written. The provider's span proof is of the operand exactly as declared;
/// the kernel then writes only the result bytes it reports. A short capacity
/// is malformed even when no launch is waiting. The launch handle itself is
/// resource evidence and is deliberately not interpreted here.
public func assessLaunchNextWire(
  outputAddress: UInt64, capacity: UInt64, userRange: Range<UInt64>
) -> LaunchNextWireAssessment {
  guard capacity >= LaunchServiceWireShape.maximumByteCount else {
    return .refused(.capacityBelowMaximum(capacity))
  }
  switch assessUserByteSpan(
    address: outputAddress, byteCount: capacity, userRange: userRange)
  {
  case .valid:
    return .valid(capacity: capacity)
  case .zeroLengthNoAccess:
    // Unreachable after the nonzero maximum-capacity proof; keep the
    // exhaustive mapping explicit rather than inventing a second span kind.
    return .refused(.invalidOutputSpan(.emptyUserRange))
  case .refused(let refusal):
    return .refused(.invalidOutputSpan(refusal))
  }
}

public enum LaunchCompleteWireIssue: Equatable, Sendable {
  case statusNotUInt32(UInt64)
  case successWithZeroId
  case failureWithProcessHandle(UInt64)
  case failureWithChannelHandle(UInt64)
}

public enum LaunchCompleteWireAssessment: Equatable, Sendable {
  case validSuccess(id: UInt64, process: UInt64, channel: UInt64)
  case validFailure(id: UInt64, error: UInt32)
  case refused(LaunchCompleteWireIssue)
}

/// Validate the register-carried shape of `Launch.complete`. Every error
/// status is UInt32-width. A failure carries no handles; id zero is then the
/// fail-every-taken-request form. A success must name a nonzero request id;
/// whether its process and channel handle names exist, have the required
/// types and carry Transfer is object evidence rather than wire shape.
public func assessLaunchCompleteWire(
  id: UInt64, statusWord: UInt64, process: UInt64, channel: UInt64
) -> LaunchCompleteWireAssessment {
  guard let error = UInt32(exactly: statusWord) else {
    return .refused(.statusNotUInt32(statusWord))
  }
  if error != 0 {
    guard process == 0 else { return .refused(.failureWithProcessHandle(process)) }
    guard channel == 0 else { return .refused(.failureWithChannelHandle(channel)) }
    return .validFailure(id: id, error: error)
  }
  guard id != 0 else { return .refused(.successWithZeroId) }
  return .validSuccess(id: id, process: process, channel: channel)
}

// Invariant: `bytes` has at least eight bytes at `offset`; the fixed header
// and exact-length checks establish that before decoding. This is the
// little-endian syscall wire encoding, never Swift object layout.
private func launchWireUInt64(_ bytes: UnsafeRawBufferPointer, at offset: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<8 {
    unsafe value |= UInt64(bytes[offset + index]) << UInt64(index * 8)
  }
  return value
}

/// Scalar facts of one kernel-written launch request. `flags` is the low
/// half of the packed flags/count word and `entryCount` the high half. The
/// name bytes and startup entries borrow the output record; this value type
/// carries only their scalar dimensions.
public struct LaunchRequestWireFacts: Equatable, Sendable {
  public var id: UInt64
  public var parentProcess: UInt64
  public var parentJob: UInt64
  public var flags: UInt32
  public var entryCount: UInt32
  public var stackSize: UInt64
  public var nameByteCount: UInt64

  public init(
    id: UInt64, parentProcess: UInt64, parentJob: UInt64, flags: UInt32,
    entryCount: UInt32, stackSize: UInt64, nameByteCount: UInt64
  ) {
    self.id = id
    self.parentProcess = parentProcess
    self.parentJob = parentJob
    self.flags = flags
    self.entryCount = entryCount
    self.stackSize = stackSize
    self.nameByteCount = nameByteCount
  }
}

public enum LaunchRequestWireIssue: Equatable, Sendable {
  case shortHeader(actual: Int)
  case tooManyEntries(UInt64)
  case byteCountMismatch(expected: UInt64, actual: UInt64)
  case nameTooLong(UInt64)
  case malformedUTF8Name
  case nonzeroNamePadding(offset: Int)
  case nonzeroReserved(offset: Int)
}

public enum LaunchRequestWireAssessment: Equatable, Sendable {
  case valid(LaunchRequestWireFacts)
  case refused(LaunchRequestWireIssue)
}

/// Validate the strict zero-copy shape of the bytes `Launch.next` reports.
/// The record must contain the 128-byte header and exactly the entry count
/// packed into its high count half; trailing bytes are not part of that
/// request. Counts above 259 cannot represent one launch because the fixed
/// executable/job/arguments prefix and the bounded parent vector together
/// occupy at most that many entries. The process name is at most 64 bytes
/// and is validated as UTF-8 in the immutable output bytes. The unused bytes
/// of the fixed 64-byte name field and the final sixteen reserved bytes are
/// zero in the kernel-written record. Tag ordering, handle values and whether
/// the entries match one submission are validated by the separate output
/// contract rather than this strict record shape.
public func assessLaunchRequestWire(
  _ bytes: UnsafeRawBufferPointer
) -> LaunchRequestWireAssessment {
  guard bytes.count >= Int(LaunchServiceWireShape.headerByteCount) else {
    return .refused(.shortHeader(actual: bytes.count))
  }
  let packed = unsafe launchWireUInt64(bytes, at: 24)
  let count = packed >> 32
  guard count <= LaunchServiceWireShape.maximumEntryCount else {
    return .refused(.tooManyEntries(count))
  }
  let expected = LaunchServiceWireShape.headerByteCount
    + count * LaunchServiceWireShape.entryByteCount
  guard UInt64(bytes.count) == expected else {
    return .refused(.byteCountMismatch(expected: expected, actual: UInt64(bytes.count)))
  }
  let nameCount = unsafe launchWireUInt64(bytes, at: 40)
  guard nameCount <= 64 else { return .refused(.nameTooLong(nameCount)) }
  let nameEnd = 48 + Int(nameCount)
  let name = unsafe UnsafeRawBufferPointer(rebasing: bytes[48..<nameEnd])
  guard unsafe utf8WireValid(name) else { return .refused(.malformedUTF8Name) }
  for offset in nameEnd..<112 {
    if unsafe bytes[offset] != 0 { return .refused(.nonzeroNamePadding(offset: offset)) }
  }
  for offset in 112..<Int(LaunchServiceWireShape.headerByteCount) {
    if unsafe bytes[offset] != 0 { return .refused(.nonzeroReserved(offset: offset)) }
  }
  return .valid(
    LaunchRequestWireFacts(
      id: unsafe launchWireUInt64(bytes, at: 0),
      parentProcess: unsafe launchWireUInt64(bytes, at: 8),
      parentJob: unsafe launchWireUInt64(bytes, at: 16),
      flags: UInt32(truncatingIfNeeded: packed),
      entryCount: UInt32(count),
      stackSize: unsafe launchWireUInt64(bytes, at: 32),
      nameByteCount: nameCount))
}

public struct LaunchRequestEntryWireFacts: Equatable, Sendable {
  public var tag: UInt32
  public var rights: UInt32
  public var handle: UInt64

  public init(tag: UInt32, rights: UInt32, handle: UInt64) {
    self.tag = tag
    self.rights = rights
    self.handle = handle
  }
}

/// Decode one entry of an already validated launch-request record. Nil means
/// the record is not shape-valid or `index` is outside the packed entry
/// count; the function does not scan beyond the exact record.
public func launchRequestEntryWire(
  _ bytes: UnsafeRawBufferPointer, index: UInt32
) -> LaunchRequestEntryWireFacts? {
  guard case .valid(let facts) = unsafe assessLaunchRequestWire(bytes),
    index < facts.entryCount
  else { return nil }
  let offset = Int(LaunchServiceWireShape.headerByteCount)
    + Int(index) * Int(LaunchServiceWireShape.entryByteCount)
  let first = unsafe launchWireUInt64(bytes, at: offset)
  return LaunchRequestEntryWireFacts(
    tag: UInt32(truncatingIfNeeded: first),
    rights: UInt32(truncatingIfNeeded: first >> 32),
    handle: unsafe launchWireUInt64(bytes, at: offset + 8))
}


public enum LaunchRequestEntrySequenceIssue: Equatable, Sendable {
  case malformedRecord(LaunchRequestWireIssue)
  case noEntries
  case missingExecutable(tag: UInt32)
  case nonzeroFixedRights(index: UInt32, tag: UInt32, rights: UInt32)
  case misorderedKernelTag(index: UInt32, tag: UInt32)
  case invalidParentTag(index: UInt32, tag: UInt32)
  case zeroHandle(index: UInt32)
  case duplicateTag(index: UInt32, firstIndex: UInt32, tag: UInt32)
  case duplicateHandle(index: UInt32, firstIndex: UInt32, handle: UInt64)
}

public enum LaunchRequestEntrySequenceAssessment: Equatable, Sendable {
  case valid(fixedCount: UInt32, parentCount: UInt32)
  case refused(LaunchRequestEntrySequenceIssue)
}

// Invariant: `bytes` is a whole-valid launch request and `index` is below its
// packed count; the strict record validation establishes every read extent.
private func launchEntryAt(
  _ bytes: UnsafeRawBufferPointer, index: UInt32
) -> (tag: UInt32, rights: UInt32, handle: UInt64) {
  let offset = Int(LaunchServiceWireShape.headerByteCount)
    + Int(index) * Int(LaunchServiceWireShape.entryByteCount)
  let first = unsafe launchWireUInt64(bytes, at: offset)
  let handle = unsafe launchWireUInt64(bytes, at: offset + 8)
  return (
    UInt32(truncatingIfNeeded: first),
    UInt32(truncatingIfNeeded: first >> 32),
    handle)
}

/// Validate the kernel-owned order of a launch request's entries. The first
/// is always the executable tag 14. A job tag 13 and then an arguments tag 8
/// follow only as the optional fixed prefix; every later entry is one the
/// parent may supply (standard streams 9...11 or application tags at 4096).
/// The kernel-owned fixed entries carry a zero rights mask; rights narrowing
/// is parent-entry input. Startup tags and installed handle names are unique,
/// and handle names are nonzero. Every handle was a separate live name in the
/// Launcher's table when the publication was formed. This is the output
/// contract of one well-formed kernel publication, distinct from the
/// byte-record shape a strict client view can locally check.
public func assessLaunchRequestEntrySequence(
  _ bytes: UnsafeRawBufferPointer
) -> LaunchRequestEntrySequenceAssessment {
  switch unsafe assessLaunchRequestWire(bytes) {
  case .valid(let facts):
    return unsafe assessValidLaunchRequestEntrySequence(bytes, facts: facts)
  case .refused(let issue):
    return .refused(.malformedRecord(issue))
  }
}

private func assessValidLaunchRequestEntrySequence(
  _ bytes: UnsafeRawBufferPointer, facts: LaunchRequestWireFacts
) -> LaunchRequestEntrySequenceAssessment {
  guard facts.entryCount != 0 else { return .refused(.noEntries) }
  let first = unsafe launchEntryAt(bytes, index: 0)
  guard first.tag == 14 else { return .refused(.missingExecutable(tag: first.tag)) }
  guard first.handle != 0 else { return .refused(.zeroHandle(index: 0)) }
  guard first.rights == 0 else {
    return .refused(.nonzeroFixedRights(index: 0, tag: first.tag, rights: first.rights))
  }

  func rejectInvalidOrRepeatedEntry(
    index: UInt32, tag: UInt32, handle: UInt64
  ) -> LaunchRequestEntrySequenceIssue? {
    if handle == 0 { return .zeroHandle(index: index) }
    var previous: UInt32 = 0
    while previous < index {
      let prior = unsafe launchEntryAt(bytes, index: previous)
      if prior.tag == tag {
        return .duplicateTag(index: index, firstIndex: previous, tag: tag)
      }
      if prior.handle == handle {
        return .duplicateHandle(index: index, firstIndex: previous, handle: handle)
      }
      previous += 1
    }
    return nil
  }

  var index: UInt32 = 1
  if index < facts.entryCount {
    let entry = unsafe launchEntryAt(bytes, index: index)
    if entry.tag == 13 {
      guard entry.rights == 0 else {
        return .refused(.nonzeroFixedRights(index: index, tag: entry.tag, rights: entry.rights))
      }
      if let issue = rejectInvalidOrRepeatedEntry(index: index, tag: entry.tag, handle: entry.handle) {
        return .refused(issue)
      }
      index += 1
    }
  }
  if index < facts.entryCount {
    let entry = unsafe launchEntryAt(bytes, index: index)
    if entry.tag == 8 {
      guard entry.rights == 0 else {
        return .refused(.nonzeroFixedRights(index: index, tag: entry.tag, rights: entry.rights))
      }
      if let issue = rejectInvalidOrRepeatedEntry(index: index, tag: entry.tag, handle: entry.handle) {
        return .refused(issue)
      }
      index += 1
    }
  }
  let fixedCount = index
  while index < facts.entryCount {
    let entry = unsafe launchEntryAt(bytes, index: index)
    guard parentMaySupplyStartupTag(entry.tag) else {
      if entry.tag == 8 || entry.tag == 13 || entry.tag == 14 {
        return .refused(.misorderedKernelTag(index: index, tag: entry.tag))
      }
      return .refused(.invalidParentTag(index: index, tag: entry.tag))
    }
    if let issue = rejectInvalidOrRepeatedEntry(index: index, tag: entry.tag, handle: entry.handle) {
      return .refused(issue)
    }
    index += 1
  }
  return .valid(fixedCount: fixedCount, parentCount: facts.entryCount - fixedCount)
}


public struct LaunchRequestPublicationFacts: Equatable, Sendable {
  public var header: LaunchRequestWireFacts
  public var fixedEntryCount: UInt32
  public var parentEntryCount: UInt32

  public init(
    header: LaunchRequestWireFacts, fixedEntryCount: UInt32, parentEntryCount: UInt32
  ) {
    self.header = header
    self.fixedEntryCount = fixedEntryCount
    self.parentEntryCount = parentEntryCount
  }
}

public enum LaunchRequestPublicationIssue: Equatable, Sendable {
  case malformedRecord(LaunchRequestWireIssue)
  case zeroId
  case zeroParentProcess
  case zeroParentJob
  case unknownFlags(UInt32)
  case entrySequence(LaunchRequestEntrySequenceIssue)
}

public enum LaunchRequestPublicationAssessment: Equatable, Sendable {
  case valid(LaunchRequestPublicationFacts)
  case refused(LaunchRequestPublicationIssue)
}

/// Validate the kernel-publication invariants of one `Launch.next` record
/// beyond the strict client view. Request ids and kernel object identifiers
/// are nonzero, and launch flags are exactly the wire's suspended,
/// inherit-QoS and confined bits 0...2. Entry ordering is delegated
/// to the fixed-prefix/parent-entry oracle. This is evidence about what a
/// correct kernel may publish; it is not an input preflight a client must
/// repeat before reading the strict view.
public func assessLaunchRequestPublicationWire(
  _ bytes: UnsafeRawBufferPointer
) -> LaunchRequestPublicationAssessment {
  let facts: LaunchRequestWireFacts
  switch unsafe assessLaunchRequestWire(bytes) {
  case .valid(let valid): facts = valid
  case .refused(let issue): return .refused(.malformedRecord(issue))
  }
  guard facts.id != 0 else { return .refused(.zeroId) }
  guard facts.parentProcess != 0 else { return .refused(.zeroParentProcess) }
  guard facts.parentJob != 0 else { return .refused(.zeroParentJob) }
  let unknownFlags = facts.flags & ~UInt32(7)
  guard unknownFlags == 0 else { return .refused(.unknownFlags(unknownFlags)) }
  switch unsafe assessValidLaunchRequestEntrySequence(bytes, facts: facts) {
  case .valid(let fixedCount, let parentCount):
    return .valid(
      LaunchRequestPublicationFacts(
        header: facts, fixedEntryCount: fixedCount, parentEntryCount: parentCount))
  case .refused(let issue):
    return .refused(.entrySequence(issue))
  }
}
