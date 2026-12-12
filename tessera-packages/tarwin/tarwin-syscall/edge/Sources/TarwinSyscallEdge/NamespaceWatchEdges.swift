import TarwinSyscallExact

/// Exact wire edges of the namespace and watch calls of LibTessera section
/// 13. These validators cover register scalar vocabularies, path and output
/// capacities, and whether user spans are wholly inside the user range. The
/// bytes of a path or attribute record remain implementation input because
/// the namespace operation copies them after the trap edge; object type,
/// per-component Traverse, rights held, volume policy, entitlement and
/// completion-port state are implementation evidence.

private enum NamespaceWireSpan: Equatable, Sendable {
  case valid
  case zeroLengthNoAccess
  case refused(UserSpanRefusal)
}

private func namespaceSpan(
  address: UInt64, byteCount: UInt64, userRange: Range<UInt64>
) -> NamespaceWireSpan {
  switch assessUserByteSpan(address: address, byteCount: byteCount, userRange: userRange) {
  case .valid: return .valid
  case .zeroLengthNoAccess: return .zeroLengthNoAccess
  case .refused(let refusal): return .refused(refusal)
  }
}

private func namespaceRightsValid(_ rights: UInt64, allowsSame: Bool) -> Bool {
  rights & ~UInt64(0xffff_ffff) == 0 || (allowsSame && rights == UInt64.max)
}

public enum NamespacePathWireIssue: Equatable, Sendable {
  case tooLong(limit: UInt64)
  case invalidSpan(UserSpanRefusal)
}

public enum NamespacePathWireAssessment: Equatable, Sendable {
  /// A nonzero span whose bytes may be copied by the namespace boundary.
  /// Byte syntax, UTF-8 and component structure are not knowable from the
  /// trap words alone and remain input validation of that boundary.
  case valid
  /// A zero length performs no user-memory access. For a full path it names
  /// the base node; for a single component it is later invalid path input,
  /// but neither is a malformed user-span access.
  case zeroLengthNoAccess
  case refused(NamespacePathWireIssue)
}

/// Validate only the length cap and user span of a path operand. A full path
/// is capped at 4,096 bytes; the pointer form of a single component is capped
/// at 255 bytes. This function intentionally does not inspect the bytes:
/// asynchronous namespace operations do not freeze them at the trap edge.
public func assessNamespacePathWire(
  address: UInt64, length: UInt64, singleComponent: Bool, userRange: Range<UInt64>
) -> NamespacePathWireAssessment {
  let limit = singleComponent ? UInt64(255) : UInt64(4096)
  guard length <= limit else { return .refused(.tooLong(limit: limit)) }
  switch namespaceSpan(address: address, byteCount: length, userRange: userRange) {
  case .valid: return .valid
  case .zeroLengthNoAccess: return .zeroLengthNoAccess
  case .refused(let refusal): return .refused(.invalidSpan(refusal))
  }
}

public enum NamespaceOutputWireIssue: Equatable, Sendable {
  case capacityNotUInt32(UInt64)
  case invalidSpan(UserSpanRefusal)
}

public enum NamespaceOutputWireAssessment: Equatable, Sendable {
  case valid(capacity: UInt64)
  case zeroLengthNoAccess
  case refused(NamespaceOutputWireIssue)
}

/// The variable output buffers of Node.list, Node.info, Node.displayPath and
/// Watch.read are UInt32-capacity spans. Zero capacity performs no access;
/// short nonzero capacity is valid caller slack or a service capacity
/// outcome, not malformed wire.
public func assessNamespaceOutputWire(
  address: UInt64, capacity: UInt64, userRange: Range<UInt64>
) -> NamespaceOutputWireAssessment {
  guard capacity <= UInt64(UInt32.max) else {
    return .refused(.capacityNotUInt32(capacity))
  }
  switch namespaceSpan(address: address, byteCount: capacity, userRange: userRange) {
  case .valid: return .valid(capacity: capacity)
  case .zeroLengthNoAccess: return .zeroLengthNoAccess
  case .refused(let refusal): return .refused(.invalidSpan(refusal))
  }
}

public enum NodeLookupWireIssue: Equatable, Sendable {
  case invalidRights(UInt64)
  case path(NamespacePathWireIssue)
}

public enum NodeLookupWireAssessment: Equatable, Sendable {
  case valid(requestsSameRights: Bool)
  case refused(NodeLookupWireIssue)
}

/// Node.lookup is the one namespace operation whose rights word may be the
/// all-ones Same sentinel. Every other accepted word is a subset of the
/// 32-bit version-1 object-rights mask.
public func assessNodeLookupWire(
  pathAddress: UInt64, pathLength: UInt64, rights: UInt64, userRange: Range<UInt64>
) -> NodeLookupWireAssessment {
  guard namespaceRightsValid(rights, allowsSame: true) else {
    return .refused(.invalidRights(rights))
  }
  switch assessNamespacePathWire(
    address: pathAddress, length: pathLength, singleComponent: false, userRange: userRange)
  {
  case .valid, .zeroLengthNoAccess:
    return .valid(requestsSameRights: rights == UInt64.max)
  case .refused(let issue):
    return .refused(.path(issue))
  }
}

public enum NodeCreateWireIssue: Equatable, Sendable {
  case unknownKind(UInt64)
  case unknownOptions(UInt64)
  case contradictoryOptions
  case invalidRights(UInt64)
  case name(NamespacePathWireIssue)
}

public enum NodeCreateWireAssessment: Equatable, Sendable {
  case valid(directory: Bool, exclusive: Bool, openExisting: Bool)
  case refused(NodeCreateWireIssue)
}

/// Node.create's scalar edge. Kind values 0 and 1 are file and directory;
/// exclusive and openExisting are individually meaningful but mutually
/// exclusive, and the initial rights cannot be the Same sentinel because no
/// source object is being duplicated.
public func assessNodeCreateWire(
  nameAddress: UInt64, nameLength: UInt64, kind: UInt64, options: UInt64, rights: UInt64,
  userRange: Range<UInt64>
) -> NodeCreateWireAssessment {
  guard kind <= 1 else { return .refused(.unknownKind(kind)) }
  let unknownOptions = options & ~UInt64(3)
  guard unknownOptions == 0 else { return .refused(.unknownOptions(unknownOptions)) }
  guard options != 3 else { return .refused(.contradictoryOptions) }
  guard namespaceRightsValid(rights, allowsSame: false) else {
    return .refused(.invalidRights(rights))
  }
  switch assessNamespacePathWire(
    address: nameAddress, length: nameLength, singleComponent: true, userRange: userRange)
  {
  case .valid, .zeroLengthNoAccess:
    return .valid(directory: kind == 1, exclusive: options & 1 != 0, openExisting: options & 2 != 0)
  case .refused(let issue):
    return .refused(.name(issue))
  }
}

public enum NodeDeleteWireAssessment: Equatable, Sendable {
  case valid(recursive: Bool, permanent: Bool)
  case unknownOptions(UInt64)
  case invalidName(NamespacePathWireIssue)
}

/// Node.delete has two independent option bits, Recursive and Permanent;
/// unlike create and rename they do not exclude each other.
public func assessNodeDeleteWire(
  nameAddress: UInt64, nameLength: UInt64, options: UInt64, userRange: Range<UInt64>
) -> NodeDeleteWireAssessment {
  let unknownOptions = options & ~UInt64(3)
  guard unknownOptions == 0 else { return .unknownOptions(unknownOptions) }
  switch assessNamespacePathWire(
    address: nameAddress, length: nameLength, singleComponent: true, userRange: userRange)
  {
  case .valid, .zeroLengthNoAccess:
    return .valid(recursive: options & 1 != 0, permanent: options & 2 != 0)
  case .refused(let issue):
    return .invalidName(issue)
  }
}

public enum NodeRenameWireIssue: Equatable, Sendable {
  case unknownOptions(UInt64)
  case contradictoryOptions
  case sourceName(NamespacePathWireIssue)
  case destinationName(NamespacePathWireIssue)
}

public enum NodeRenameWireAssessment: Equatable, Sendable {
  case valid(replace: Bool, exchange: Bool)
  case refused(NodeRenameWireIssue)
}

/// Node.rename validates its scalar combination before either component
/// span. Replace and Exchange cannot both be requested in one atomic rename.
public func assessNodeRenameWire(
  sourceAddress: UInt64, sourceLength: UInt64,
  destinationAddress: UInt64, destinationLength: UInt64,
  options: UInt64, userRange: Range<UInt64>
) -> NodeRenameWireAssessment {
  let unknownOptions = options & ~UInt64(3)
  guard unknownOptions == 0 else { return .refused(.unknownOptions(unknownOptions)) }
  guard options != 3 else { return .refused(.contradictoryOptions) }
  switch assessNamespacePathWire(
    address: sourceAddress, length: sourceLength, singleComponent: true, userRange: userRange)
  {
  case .valid, .zeroLengthNoAccess:
    break
  case .refused(let issue):
    return .refused(.sourceName(issue))
  }
  switch assessNamespacePathWire(
    address: destinationAddress, length: destinationLength, singleComponent: true,
    userRange: userRange)
  {
  case .valid, .zeroLengthNoAccess:
    return .valid(replace: options & 1 != 0, exchange: options & 2 != 0)
  case .refused(let issue):
    return .refused(.destinationName(issue))
  }
}

public enum NodeSetAttributesWireAssessment: Equatable, Sendable {
  case valid
  case invalidRecordSpan(UserSpanRefusal)
}

/// Node.setAttributes passes one fixed 32-byte record by reference. Its mask
/// and attribute-value contents are copied later by the namespace boundary;
/// the trap edge proves only the whole record span.
public func assessNodeSetAttributesWire(
  recordAddress: UInt64, userRange: Range<UInt64>
) -> NodeSetAttributesWireAssessment {
  switch namespaceSpan(address: recordAddress, byteCount: 32, userRange: userRange) {
  case .valid:
    return .valid
  case .zeroLengthNoAccess:
    // Impossible for a fixed 32-byte access; keep the total enum exhaustive
    // without treating the record as optional.
    return .invalidRecordSpan(.emptyUserRange)
  case .refused(let refusal):
    return .invalidRecordSpan(refusal)
  }
}

public enum SharedContainerOpenWireIssue: Equatable, Sendable {
  case invalidRights(UInt64)
  case emptyIdentifier
  case identifierTooLong(limit: UInt64)
  case invalidIdentifierSpan(UserSpanRefusal)
}

public enum SharedContainerOpenWireAssessment: Equatable, Sendable {
  case valid
  case refused(SharedContainerOpenWireIssue)
}

/// SharedContainer.open names a real nonempty container identifier of at
/// most 4,096 bytes. Unlike a lookup path, a zero-length identifier is not a
/// valid reference to an implicit base; it is malformed wire. Rights are an
/// ordinary subset of the 32-bit mask, never Same.
public func assessSharedContainerOpenWire(
  identifierAddress: UInt64, identifierLength: UInt64, rights: UInt64, userRange: Range<UInt64>
) -> SharedContainerOpenWireAssessment {
  guard namespaceRightsValid(rights, allowsSame: false) else {
    return .refused(.invalidRights(rights))
  }
  guard identifierLength != 0 else { return .refused(.emptyIdentifier) }
  guard identifierLength <= 4096 else { return .refused(.identifierTooLong(limit: 4096)) }
  switch namespaceSpan(address: identifierAddress, byteCount: identifierLength, userRange: userRange) {
  case .valid:
    return .valid
  case .zeroLengthNoAccess:
    // The nonzero-length guard above makes this case unreachable.
    return .refused(.emptyIdentifier)
  case .refused(let refusal):
    return .refused(.invalidIdentifierSpan(refusal))
  }
}

public enum FileOpenWireIssue: Equatable, Sendable {
  case unknownModeBits(UInt64)
  case noDataAccessMode
}

public struct FileOpenWireFacts: Equatable, Sendable {
  public var read: Bool
  public var write: Bool
  public var append: Bool
  public var truncate: Bool
  public var noCache: Bool
  public var synchronous: Bool
  public var requiresReadRight: Bool
  public var requiresWriteRight: Bool

  public init(
    read: Bool, write: Bool, append: Bool, truncate: Bool, noCache: Bool,
    synchronous: Bool, requiresReadRight: Bool, requiresWriteRight: Bool
  ) {
    self.read = read
    self.write = write
    self.append = append
    self.truncate = truncate
    self.noCache = noCache
    self.synchronous = synchronous
    self.requiresReadRight = requiresReadRight
    self.requiresWriteRight = requiresWriteRight
  }
}

public enum FileOpenWireAssessment: Equatable, Sendable {
  case valid(FileOpenWireFacts)
  case refused(FileOpenWireIssue)
}

/// File.open's mode word has access bits 0...3 and cache/durability
/// modifiers 4...5. At least one access bit is required; truncate-only is a
/// real mutating access form. Rights derivation is a wire fact: Read needs
/// the node Read right, while Write, Append or Truncate needs Write.
public func assessFileOpenWire(_ mode: UInt64) -> FileOpenWireAssessment {
  let unknown = mode & ~UInt64(0x3f)
  guard unknown == 0 else { return .refused(.unknownModeBits(unknown)) }
  guard mode & 0xf != 0 else { return .refused(.noDataAccessMode) }
  return .valid(
    FileOpenWireFacts(
      read: mode & 1 != 0,
      write: mode & 2 != 0,
      append: mode & 4 != 0,
      truncate: mode & 8 != 0,
      noCache: mode & 16 != 0,
      synchronous: mode & 32 != 0,
      requiresReadRight: mode & 1 != 0,
      requiresWriteRight: mode & 0xe != 0))
}

public enum NodeWatchWireAssessment: Equatable, Sendable {
  case valid(recursive: Bool, eventClasses: UInt64)
  case unknownMaskBits(UInt64)
  case noEventClass
}

/// Node.watch accepts event-class bits 0...4 with Recursive at bit 8 as a
/// modifier. Recursive by itself can never assert an event and is malformed.
public func assessNodeWatchWire(_ mask: UInt64) -> NodeWatchWireAssessment {
  let unknown = mask & ~UInt64(0x11f)
  guard unknown == 0 else { return .unknownMaskBits(unknown) }
  let events = mask & 0x1f
  guard events != 0 else { return .noEventClass }
  return .valid(recursive: mask & 0x100 != 0, eventClasses: events)
}
