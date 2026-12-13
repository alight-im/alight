import TarwinSyscallExact

/// Exact mutable-evidence edges of the namespace boundary after the fixed
/// operand validation of `NamespaceWatchEdges`: the asynchronous path
/// operations `Node.lookup`, `Node.create`, `Node.delete` and `Node.rename`,
/// the output and record operations `Node.list`, `Node.info`,
/// `Node.displayPath`, `Node.setAttributes` and `SharedContainer.open`,
/// the synchronous `Node.watch` object minting and the synchronous
/// non-blocking `Watch.read` drain. These plans bind the ordering a direct
/// trap issuer can observe: section 9.3.2 capability proofs before any user
/// memory is inspected, one fault-recoverable copy of each path whose bytes
/// are then immutable evidence, byte-exact section 13.2 syntax validation
/// over that copy, per-component Traverse enforcement in path order, rights
/// capping to what the base capability carries, completion reservation as
/// the ownership boundary and exactly one completion owner for every
/// forwarded operation. The namespace service's volume protocol, the lazy
/// subscription behind a Watch and the event generation of the volume remain
/// implementation evidence.

// MARK: - Shared resolution evidence

/// What one resolution of a Node capability proved, in section 9.3.2 order:
/// publication first, then Node type, then the operation's required right.
/// The required right is zero for `Node.lookup` and `Node.watch` because
/// Traverse is per-component content and the watch rights rule is
/// type-dependent; both still prove the type here.
public enum NamespaceNodeEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present
}

/// What one resolution of the completion port proved. The asynchronous
/// namespace operations always complete on a port, so a zero or otherwise
/// absent port is a synchronous refusal rather than a dropped completion.
public enum NamespacePortEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present
}

/// What the fault-recoverable copy of one user path proved. The bytes of a
/// copied path are immutable evidence for every later step: a second thread
/// mutating the user range after the copy cannot change the operation.
public enum NamespaceCopyEvidence: Equatable, Sendable {
  case copied
  case faulted
}

/// Section 13.2 path syntax over the copied bytes. The oracle validates the
/// bytes itself because the syntax is exact wire content, not implementation
/// evidence: controls U+0000 through U+001F, malformed UTF-8, empty
/// components, dot components, the 255-byte component cap and the 4,096-byte
/// path cap are all refused at the boundary with the offending offset.
public enum NamespacePathSyntax: Equatable, Sendable {
  case valid
  /// Empty path where the operation needs one component.
  case empty
  /// `invalidPath` with the offending byte offset.
  case invalid(offset: Int)
  /// `nameTooLong`: the path over 4,096 bytes or one component over 255.
  case tooLong
}

/// Validate one copied path exactly as section 13.2 requires. With
/// `singleComponent` a separator is itself invalid at its offset.
@_semantics("tarwin.context.any")
public func assessNamespacePathSyntax(
  _ bytes: [UInt8], singleComponent: Bool
) -> NamespacePathSyntax {
  if bytes.count > 4096 { return .tooLong }
  if bytes.isEmpty { return singleComponent ? .empty : .valid }
  // RFC 3629 well-formedness: a malformed sequence is invalid at its first
  // byte. The boundary shares the object layer's exact UTF-8 grammar.
  var index = 0
  while index < bytes.count {
    let byte = bytes[index]
    let length: Int
    if byte < 0x80 {
      length = 1
    } else if byte & 0xE0 == 0xC0 {
      length = 2
      if byte < 0xC2 { return .invalid(offset: index) }
    } else if byte & 0xF0 == 0xE0 {
      length = 3
    } else if byte & 0xF8 == 0xF0 {
      length = 4
      if byte > 0xF4 { return .invalid(offset: index) }
    } else {
      return .invalid(offset: index)
    }
    if length > 1 {
      if index + length > bytes.count { return .invalid(offset: index) }
      for continuation in 1..<length {
        if bytes[index + continuation] & 0xC0 != 0x80 { return .invalid(offset: index) }
      }
      // Overlong forms, surrogates and values above U+10FFFF.
      let second = bytes[index + 1]
      if length == 3 {
        if byte == 0xE0 && second < 0xA0 { return .invalid(offset: index) }
        if byte == 0xED && second >= 0xA0 { return .invalid(offset: index) }
      }
      if length == 4 {
        if byte == 0xF0 && second < 0x90 { return .invalid(offset: index) }
        if byte == 0xF4 && second > 0x8F { return .invalid(offset: index) }
      }
    }
    index += length
  }
  var start = 0
  var position = 0
  while position <= bytes.count {
    let atEnd = position == bytes.count
    let byte: UInt8 = atEnd ? 0 : bytes[position]
    if !atEnd {
      // U+0000 through U+001F are the controls section 13.2 excludes.
      if byte < 0x20 { return .invalid(offset: position) }
      if byte != UInt8(ascii: "/") {
        position += 1
        continue
      }
      if singleComponent { return .invalid(offset: position) }
    }
    let length = position - start
    if length == 0 {
      // An empty component is a leading, trailing or doubled separator.
      return .invalid(offset: min(position, bytes.count - 1))
    }
    if length > 255 { return .tooLong }
    let dot = UInt8(ascii: ".")
    if (length == 1 && bytes[start] == dot)
      || (length == 2 && bytes[start] == dot && bytes[start + 1] == dot)
    {
      return .invalid(offset: start)
    }
    start = position + 1
    position += 1
  }
  return .valid
}

/// Per-component Traverse enforcement over one copied path, in path order.
/// The components before the last must each be traversable directories; the
/// exact failure is AccessDenied when the caller's capability chain lacks
/// Traverse over one of them and NotDirectory when one names a non-directory.
/// Component indexes count the separators crossed, so the first failing
/// prefix component is 0 whether it is the base's child or deeper.
public enum NamespaceTraverseEvidence: Equatable, Sendable {
  case cleared
  case accessDenied(component: Int)
  case notDirectory(component: Int)
}

/// The outcome of forwarding one validated operation to the namespace
/// service over its channel. A full channel is a resource refusal of the
/// submission, while a closed channel means the service is gone; neither
/// consumes the completion reservation's ownership, which transfers only on
/// acceptance.
public enum NamespaceForwardEvidence: Equatable, Sendable {
  case accepted
  case channelFull
  case serviceGone
}

/// The asynchronous namespace operation whose mutable edge is assessed.
/// Only the four path-carrying mutating operations share this exact order;
/// the output-only operations differ in which user span is pinned.
public enum NamespacePathOperation: Equatable, Sendable {
  case lookup
  case create
  case delete
  case rename
}

/// All mutable evidence one asynchronous path operation can consume.
/// Evidence an operation cannot reach is ignored: the destination fields
/// matter only to rename, and the syntax of a path is revalidated from the
/// copied bytes rather than carried as evidence. Defaults are the successful
/// path so tests can change exactly the evidence under examination.
public struct NamespacePathMutableEvidence: Equatable, Sendable {
  public var preflightNode: NamespaceNodeEvidence = .present
  public var preflightPort: NamespacePortEvidence = .present
  /// Rename only: the second preflight of the destination directory with
  /// its Create right, after the source directory and before user memory.
  public var preflightDestination: NamespaceNodeEvidence = .present
  public var pathCopy: NamespaceCopyEvidence = .copied
  /// Rename only: the copy of the destination component, taken after the
  /// source component's copy.
  public var destinationCopy: NamespaceCopyEvidence = .copied
  public var traverse: NamespaceTraverseEvidence = .cleared
  /// The rights the base capability carries. A lookup asking `Rights.same`
  /// receives exactly these; any other operation's requested rights are
  /// capped to this mask so the minted or resolved capability never exceeds
  /// the authority the operation started from.
  public var baseRights: UInt64 = 0xffff_ffff
  public var reservationHasCapacity = true
  public var forward: NamespaceForwardEvidence = .accepted

  public init(
    preflightNode: NamespaceNodeEvidence = .present,
    preflightPort: NamespacePortEvidence = .present,
    preflightDestination: NamespaceNodeEvidence = .present,
    pathCopy: NamespaceCopyEvidence = .copied,
    destinationCopy: NamespaceCopyEvidence = .copied,
    traverse: NamespaceTraverseEvidence = .cleared,
    baseRights: UInt64 = 0xffff_ffff,
    reservationHasCapacity: Bool = true,
    forward: NamespaceForwardEvidence = .accepted
  ) {
    self.preflightNode = preflightNode
    self.preflightPort = preflightPort
    self.preflightDestination = preflightDestination
    self.pathCopy = pathCopy
    self.destinationCopy = destinationCopy
    self.traverse = traverse
    self.baseRights = baseRights
    self.reservationHasCapacity = reservationHasCapacity
    self.forward = forward
  }
}

/// The ordered mutable evidence of one asynchronous path operation.
public enum NamespacePathStep: Equatable, Sendable {
  case preflightNodeResolution
  case preflightDestinationResolution
  case preflightPortResolution
  case copySourcePath
  case copyDestinationPath
  case validateSourceSyntax
  case validateDestinationSyntax
  case enforceComponentTraverse
  case capRequestedRights
  case reserveCompletion
  case forwardToService
  case releaseReservation
}

/// The result of the synchronous half of one asynchronous path operation.
public enum NamespacePathOutcome: Equatable, Sendable {
  /// Refused before any completion ownership existed, with the exact error.
  case refused(SyscallErrorCode)
  /// Refused after syntax validation with the offending byte offset in the
  /// error detail. InvalidPath and NameTooLong carry their detail on the
  /// wire; the oracle keeps them distinct from a bare refusal.
  case refusedAtOffset(SyscallErrorCode, UInt64)
  /// The operation was forwarded to the namespace service, which now owns
  /// exactly one completion of kind Namespace on the reserved port.
  case forwarded
  /// Forwarding failed after the reservation was taken; the reservation was
  /// released and the call is refused synchronously.
  case forwardingRefused(SyscallErrorCode)
}

/// The complete independently assessed plan of one asynchronous path
/// operation. `forwardedRights` is the exact capped rights word the service
/// is told the caller asked for; it is nil when the operation never reached
/// rights capping. `reservationReleased` records that a failed forward
/// returned the completion ownership to the caller rather than leaking it.
public struct NamespacePathPlan: Equatable, Sendable {
  public var outcome: NamespacePathOutcome
  public var steps: [NamespacePathStep]
  public var forwardedRights: UInt64?
  public var reservationReleased = false

  public init(
    outcome: NamespacePathOutcome,
    steps: [NamespacePathStep],
    forwardedRights: UInt64? = nil,
    reservationReleased: Bool = false
  ) {
    self.outcome = outcome
    self.steps = steps
    self.forwardedRights = forwardedRights
    self.reservationReleased = reservationReleased
  }
}

/// The exact rights word forwarded for one operation. `Rights.same` is
/// resolved against the base capability for lookup; every other request is
/// capped to the base rights. Rights the base does not carry cannot be
/// minted downstream because the service enforces the same cap.
@_semantics("tarwin.context.any")
public func namespaceForwardedRights(
  operation: NamespacePathOperation, requested: UInt64, baseRights: UInt64
) -> UInt64 {
  if operation == .lookup && requested == UInt64.max { return baseRights }
  return requested & baseRights
}

private func namespaceNodeError(_ evidence: NamespaceNodeEvidence) -> SyscallErrorCode? {
  switch evidence {
  case .missing: return .invalidHandle
  case .wrongType: return .wrongType
  case .lackingRights: return .accessDenied
  case .present: return nil
  }
}

private func namespacePortError(_ evidence: NamespacePortEvidence) -> SyscallErrorCode? {
  switch evidence {
  case .missing: return .invalidHandle
  case .wrongType: return .wrongType
  case .lackingRights: return .accessDenied
  case .present: return nil
  }
}

/// Assess one asynchronous path operation after fixed validation. The
/// section 9.3.2 ordering is exact: every capability proof happens before
/// any user memory is inspected, so a trap issuer can mutate its path bytes
/// concurrently and still observe one immutable operation.
@_semantics("tarwin.context.any")
public func assessNamespacePathMutableWire(
  operation: NamespacePathOperation,
  requestedRights: UInt64,
  sourcePath: [UInt8],
  destinationPath: [UInt8] = [],
  evidence: NamespacePathMutableEvidence
) -> NamespacePathPlan {
  var steps: [NamespacePathStep] = [.preflightNodeResolution]

  func refused(_ error: SyscallErrorCode) -> NamespacePathPlan {
    NamespacePathPlan(outcome: .refused(error), steps: steps)
  }

  if let error = namespaceNodeError(evidence.preflightNode) { return refused(error) }
  if operation == .rename {
    steps.append(.preflightDestinationResolution)
    if let error = namespaceNodeError(evidence.preflightDestination) { return refused(error) }
  }
  steps.append(.preflightPortResolution)
  if let error = namespacePortError(evidence.preflightPort) { return refused(error) }

  steps.append(.copySourcePath)
  guard evidence.pathCopy == .copied else { return refused(.invalidArgument) }
  steps.append(.validateSourceSyntax)
  switch assessNamespacePathSyntax(sourcePath, singleComponent: operation != .lookup) {
  case .valid: break
  case .empty:
    return NamespacePathPlan(outcome: .refusedAtOffset(.invalidPath, 0), steps: steps)
  case .invalid(let offset):
    return NamespacePathPlan(
      outcome: .refusedAtOffset(.invalidPath, UInt64(offset)), steps: steps)
  case .tooLong:
    return NamespacePathPlan(outcome: .refused(.nameTooLong), steps: steps)
  }
  if operation == .rename {
    steps.append(.copyDestinationPath)
    guard evidence.destinationCopy == .copied else { return refused(.invalidArgument) }
    steps.append(.validateDestinationSyntax)
    switch assessNamespacePathSyntax(destinationPath, singleComponent: true) {
    case .valid: break
    case .empty:
      return NamespacePathPlan(outcome: .refusedAtOffset(.invalidPath, 0), steps: steps)
    case .invalid(let offset):
      return NamespacePathPlan(
        outcome: .refusedAtOffset(.invalidPath, UInt64(offset)), steps: steps)
    case .tooLong:
      return NamespacePathPlan(outcome: .refused(.nameTooLong), steps: steps)
    }
  }

  steps.append(.enforceComponentTraverse)
  switch evidence.traverse {
  case .cleared: break
  case .accessDenied: return refused(.accessDenied)
  case .notDirectory: return refused(.notDirectory)
  }

  steps.append(.capRequestedRights)
  let forwardedRights = namespaceForwardedRights(
    operation: operation, requested: requestedRights, baseRights: evidence.baseRights)

  steps.append(.reserveCompletion)
  guard evidence.reservationHasCapacity else { return refused(.quotaExceeded) }

  steps.append(.forwardToService)
  switch evidence.forward {
  case .accepted:
    return NamespacePathPlan(outcome: .forwarded, steps: steps, forwardedRights: forwardedRights)
  case .channelFull:
    steps.append(.releaseReservation)
    return NamespacePathPlan(
      outcome: .forwardingRefused(.outOfMemory), steps: steps,
      forwardedRights: forwardedRights, reservationReleased: true)
  case .serviceGone:
    steps.append(.releaseReservation)
    return NamespacePathPlan(
      outcome: .forwardingRefused(.peerClosed), steps: steps,
      forwardedRights: forwardedRights, reservationReleased: true)
  }
}

// MARK: - Node.watch

/// The type-dependent rights evidence of `Node.watch`. Section 20.4's rule
/// makes the watch report changes to the node or, where the handle allows
/// traversal, its subtree. A non-recursive watch over a file-like node needs
/// no further right than the handle itself; a recursive watch is meaningful
/// only where the node's type admits descent and the capability carries
/// Traverse, and a directory watch reports its entries only when the
/// capability carries Enumerate or Read.
public enum NamespaceWatchRightsEvidence: Equatable, Sendable {
  /// The capability satisfies whatever the type-dependent rule asks of it.
  case satisfied
  /// The mask asked for recursion but the capability lacks Traverse, or the
  /// node's type admits no descent at all.
  case recursionNotTraversable
  /// The node is a directory whose entries the mask watches but the
  /// capability carries neither Enumerate nor Read.
  case entriesNotReadable
}

/// The first attempt to allocate the kernel Watch object and its retry.
/// The object is minted synchronously because the call returns its handle;
/// the service subscription behind it is lazy and never part of this edge.
public enum NamespaceWatchCreationEvidence: Equatable, Sendable {
  case createdFirstAttempt
  case createdAfterReclaim
  case exhaustedAfterReclaim
}

/// Whether installation in the caller's handle table names the new Watch.
public enum NamespaceWatchInstallEvidence: Equatable, Sendable {
  case installed(UInt64)
  case tableFull
}

/// All mutable evidence `Node.watch` can consume after its fixed mask
/// validation.
public struct NamespaceWatchMutableEvidence: Equatable, Sendable {
  public var node: NamespaceNodeEvidence = .present
  public var rights: NamespaceWatchRightsEvidence = .satisfied
  public var creation: NamespaceWatchCreationEvidence = .createdFirstAttempt
  public var installation: NamespaceWatchInstallEvidence = .installed(7)

  public init(
    node: NamespaceNodeEvidence = .present,
    rights: NamespaceWatchRightsEvidence = .satisfied,
    creation: NamespaceWatchCreationEvidence = .createdFirstAttempt,
    installation: NamespaceWatchInstallEvidence = .installed(7)
  ) {
    self.node = node
    self.rights = rights
    self.creation = creation
    self.installation = installation
  }
}

/// The ordered mutable evidence of `Node.watch`.
public enum NamespaceWatchStep: Equatable, Sendable {
  case resolveNode
  case proveTypeDependentRights
  case createWatchObject
  case reclaimWatchObjectStorage
  case retryWatchObjectCreation
  case installWatchHandle
  case releaseConstructionReference
}

/// The synchronous outcome of `Node.watch`.
public enum NamespaceWatchOutcome: Equatable, Sendable {
  /// The new Watch handle, returned in the first result word.
  case watching(UInt64)
  case refused(SyscallErrorCode)
}

/// The exact rights installed on a freshly minted Watch capability: Wait
/// and Inspect for the signal and info surface, Read for `Watch.read`,
/// Duplicate and Transfer as ordinary handle propagation. Transfer survives
/// because nothing in section 20.4 makes a watch unshareable; the events it
/// reports remain bounded by the watched node's rights, not the watch's.
public var namespaceWatchMintedRights: UInt64 {
  (1 << 7) | (1 << 8) | (1 << 2) | (1 << 0) | (1 << 1)
}

/// The complete independently assessed plan of `Node.watch`. A minted
/// Watch starts with neither `readable` nor `overrun` asserted; those
/// signals are later publication evidence of the lazy subscription. When
/// installation fails the construction reference release is also the last
/// reference, so the fresh object is destroyed rather than leaking.
public struct NamespaceWatchPlan: Equatable, Sendable {
  public var outcome: NamespaceWatchOutcome
  public var steps: [NamespaceWatchStep]
  public var mintedRights: UInt64?
  public var constructionReferenceReleased = false
  public var watchObjectDestroyed = false

  public init(
    outcome: NamespaceWatchOutcome,
    steps: [NamespaceWatchStep],
    mintedRights: UInt64? = nil,
    constructionReferenceReleased: Bool = false,
    watchObjectDestroyed: Bool = false
  ) {
    self.outcome = outcome
    self.steps = steps
    self.mintedRights = mintedRights
    self.constructionReferenceReleased = constructionReferenceReleased
    self.watchObjectDestroyed = watchObjectDestroyed
  }
}

/// Assess `Node.watch` after fixed mask validation.
@_semantics("tarwin.context.any")
public func assessNodeWatchMutableWire(
  evidence: NamespaceWatchMutableEvidence
) -> NamespaceWatchPlan {
  var steps: [NamespaceWatchStep] = [.resolveNode]

  func refused(_ error: SyscallErrorCode) -> NamespaceWatchPlan {
    NamespaceWatchPlan(outcome: .refused(error), steps: steps)
  }

  if let error = namespaceNodeError(evidence.node) { return refused(error) }
  steps.append(.proveTypeDependentRights)
  switch evidence.rights {
  case .satisfied: break
  case .recursionNotTraversable: return refused(.accessDenied)
  case .entriesNotReadable: return refused(.accessDenied)
  }

  steps.append(.createWatchObject)
  let created = evidence.creation != .exhaustedAfterReclaim
  if evidence.creation != .createdFirstAttempt {
    steps.append(.reclaimWatchObjectStorage)
    steps.append(.retryWatchObjectCreation)
  }
  guard created else { return refused(.outOfMemory) }

  steps.append(.installWatchHandle)
  steps.append(.releaseConstructionReference)
  switch evidence.installation {
  case .installed(let handle):
    return NamespaceWatchPlan(
      outcome: .watching(handle), steps: steps,
      mintedRights: namespaceWatchMintedRights,
      constructionReferenceReleased: true)
  case .tableFull:
    return NamespaceWatchPlan(
      outcome: .refused(.tooManyHandles), steps: steps,
      mintedRights: namespaceWatchMintedRights,
      constructionReferenceReleased: true, watchObjectDestroyed: true)
  }
}

// MARK: - Watch.read

/// What one resolution of a Watch capability proved for `Watch.read`. The
/// required right is Read; the handle table proof is otherwise the ordinary
/// publication-then-type ordering.
public enum NamespaceWatchReadEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present
}

/// What pinning the caller's output span proved. Watch.read is synchronous
/// and non-blocking, so the span is pinned for the drain alone rather than
/// for a completion.
public enum NamespaceWatchOutputEvidence: Equatable, Sendable {
  case writable
  case faulted
}

/// The queue state of the watch at the drain. Events are packed records of
/// one 16-byte header plus the name, padded to eight bytes; a record is
/// written only when it fits whole, so a drain never publishes a torn
/// event. `overrunRaised` is the object's dropped-event evidence: it asserts
/// the overrun signal and is reported, never silently cleared, by a drain.
public struct NamespaceWatchQueueEvidence: Equatable, Sendable {
  /// The byte counts of the queued events in FIFO order.
  public var eventBytes: [Int]
  public var overrunRaised = false

  public init(eventBytes: [Int] = [], overrunRaised: Bool = false) {
    self.eventBytes = eventBytes
    self.overrunRaised = overrunRaised
  }
}

/// All mutable evidence `Watch.read` can consume.
public struct NamespaceWatchReadMutableEvidence: Equatable, Sendable {
  public var watch: NamespaceWatchReadEvidence = .present
  public var output: NamespaceWatchOutputEvidence = .writable
  public var queue: NamespaceWatchQueueEvidence

  public init(
    watch: NamespaceWatchReadEvidence = .present,
    output: NamespaceWatchOutputEvidence = .writable,
    queue: NamespaceWatchQueueEvidence = NamespaceWatchQueueEvidence()
  ) {
    self.watch = watch
    self.output = output
    self.queue = queue
  }
}

/// The ordered mutable evidence of `Watch.read`.
public enum NamespaceWatchReadStep: Equatable, Sendable {
  case resolveWatch
  case pinOutputSpan
  case drainEvents
  case publishReadableSignal
}

/// The synchronous outcome of `Watch.read`: the exact bytes written, zero
/// included. Zero is not an error because the drain is non-blocking.
public enum NamespaceWatchReadOutcome: Equatable, Sendable {
  case drained(bytesWritten: UInt64)
  case refused(SyscallErrorCode)
}

/// The complete independently assessed plan of `Watch.read`. `eventsTaken`
/// counts the whole records copied, `eventsLeft` the records whose head did
/// not fit whole, and `readableAfter` whether the object still asserts its
/// readable signal when the call returns: exactly when events remain queued.
/// The overrun signal is never cleared by a drain.
public struct NamespaceWatchReadPlan: Equatable, Sendable {
  public var outcome: NamespaceWatchReadOutcome
  public var steps: [NamespaceWatchReadStep]
  public var eventsTaken = 0
  public var eventsLeft = 0
  public var readableAfter = false

  public init(
    outcome: NamespaceWatchReadOutcome,
    steps: [NamespaceWatchReadStep],
    eventsTaken: Int = 0,
    eventsLeft: Int = 0,
    readableAfter: Bool = false
  ) {
    self.outcome = outcome
    self.steps = steps
    self.eventsTaken = eventsTaken
    self.eventsLeft = eventsLeft
    self.readableAfter = readableAfter
  }
}

/// Assess `Watch.read` after fixed validation of the output span's shape.
/// The drain is exact FIFO: records leave the queue in order and a record
/// that does not fit whole in the remaining space stops the drain with every
/// later record still queued behind it.
@_semantics("tarwin.context.any")
public func assessWatchReadMutableWire(
  outBytes: UInt64,
  evidence: NamespaceWatchReadMutableEvidence
) -> NamespaceWatchReadPlan {
  var steps: [NamespaceWatchReadStep] = [.resolveWatch]

  func refused(_ error: SyscallErrorCode) -> NamespaceWatchReadPlan {
    NamespaceWatchReadPlan(outcome: .refused(error), steps: steps)
  }

  switch evidence.watch {
  case .missing: return refused(.invalidHandle)
  case .wrongType: return refused(.wrongType)
  case .lackingRights: return refused(.accessDenied)
  case .present: break
  }
  steps.append(.pinOutputSpan)
  guard evidence.output == .writable else { return refused(.invalidArgument) }

  steps.append(.drainEvents)
  var remaining = outBytes
  var written: UInt64 = 0
  var taken = 0
  for recordBytes in evidence.queue.eventBytes {
    guard recordBytes >= 0, UInt64(recordBytes) <= remaining else { break }
    remaining -= UInt64(recordBytes)
    written += UInt64(recordBytes)
    taken += 1
  }
  let left = evidence.queue.eventBytes.count - taken
  steps.append(.publishReadableSignal)
  return NamespaceWatchReadPlan(
    outcome: .drained(bytesWritten: written), steps: steps,
    eventsTaken: taken, eventsLeft: left, readableAfter: left > 0)
}

// MARK: - Output and record operations

/// The output-carrying or record-carrying namespace operation whose mutable
/// edge is assessed. Unlike the path operations these carry no path syntax:
/// list, info and displayPath pin one output span, setAttributes copies one
/// fixed 32-byte record, and sharedContainerOpen copies its container id.
public enum NamespaceOutputOperation: Equatable, Sendable {
  case list
  case info
  case displayPath
  case setAttributes
  case sharedContainerOpen
}

/// What pinning or copying the operation's one user span proved. Output
/// spans are pinned writable; the attribute record and the container id are
/// immutable evidence after one fault-recoverable copy.
public enum NamespaceSpanEvidence: Equatable, Sendable {
  case settled
  case faulted
}

/// The boundary's entitlement evidence for `sharedContainerOpen`. Only this
/// operation carries the check because the container identity, not any node
/// capability, is the authority it exercises.
public enum NamespaceEntitlementEvidence: Equatable, Sendable {
  case entitled
  case notEntitled
}

/// All mutable evidence one output or record operation can consume.
/// `preflightNode` is ignored by sharedContainerOpen, which preflights only
/// the completion port because no node capability is involved.
public struct NamespaceOutputMutableEvidence: Equatable, Sendable {
  public var preflightNode: NamespaceNodeEvidence = .present
  public var preflightPort: NamespacePortEvidence = .present
  public var span: NamespaceSpanEvidence = .settled
  public var entitlement: NamespaceEntitlementEvidence = .entitled
  public var reservationHasCapacity = true
  public var forward: NamespaceForwardEvidence = .accepted

  public init(
    preflightNode: NamespaceNodeEvidence = .present,
    preflightPort: NamespacePortEvidence = .present,
    span: NamespaceSpanEvidence = .settled,
    entitlement: NamespaceEntitlementEvidence = .entitled,
    reservationHasCapacity: Bool = true,
    forward: NamespaceForwardEvidence = .accepted
  ) {
    self.preflightNode = preflightNode
    self.preflightPort = preflightPort
    self.span = span
    self.entitlement = entitlement
    self.reservationHasCapacity = reservationHasCapacity
    self.forward = forward
  }
}

/// The ordered mutable evidence of one output or record operation.
public enum NamespaceOutputStep: Equatable, Sendable {
  case preflightNodeResolution
  case preflightPortResolution
  case settleUserSpan
  case proveEntitlement
  case reserveCompletion
  case forwardToService
  case releaseReservation
}

/// The result of the synchronous half of one output or record operation.
public enum NamespaceOutputOutcome: Equatable, Sendable {
  case refused(SyscallErrorCode)
  case forwarded
  case forwardingRefused(SyscallErrorCode)
}

/// The complete independently assessed plan.
public struct NamespaceOutputPlan: Equatable, Sendable {
  public var outcome: NamespaceOutputOutcome
  public var steps: [NamespaceOutputStep]
  public var reservationReleased = false

  public init(
    outcome: NamespaceOutputOutcome,
    steps: [NamespaceOutputStep],
    reservationReleased: Bool = false
  ) {
    self.outcome = outcome
    self.steps = steps
    self.reservationReleased = reservationReleased
  }
}

/// Assess one output or record operation after fixed validation. The
/// capability proofs again precede any user-memory access. The
/// entitlement proof of sharedContainerOpen is the boundary's own check over
/// the caller's entitlement set; it is ordered after the id copy so a trap
/// issuer observes one immutable container identity either way.
@_semantics("tarwin.context.any")
public func assessNamespaceOutputMutableWire(
  operation: NamespaceOutputOperation,
  evidence: NamespaceOutputMutableEvidence
) -> NamespaceOutputPlan {
  var steps: [NamespaceOutputStep] = []

  func refused(_ error: SyscallErrorCode) -> NamespaceOutputPlan {
    NamespaceOutputPlan(outcome: .refused(error), steps: steps)
  }

  if operation != .sharedContainerOpen {
    steps.append(.preflightNodeResolution)
    if let error = namespaceNodeError(evidence.preflightNode) { return refused(error) }
  }
  steps.append(.preflightPortResolution)
  if let error = namespacePortError(evidence.preflightPort) { return refused(error) }

  steps.append(.settleUserSpan)
  guard evidence.span == .settled else { return refused(.invalidArgument) }
  if operation == .sharedContainerOpen {
    steps.append(.proveEntitlement)
    guard evidence.entitlement == .entitled else { return refused(.notEntitled) }
  }

  steps.append(.reserveCompletion)
  guard evidence.reservationHasCapacity else { return refused(.quotaExceeded) }

  steps.append(.forwardToService)
  switch evidence.forward {
  case .accepted:
    return NamespaceOutputPlan(outcome: .forwarded, steps: steps)
  case .channelFull:
    steps.append(.releaseReservation)
    return NamespaceOutputPlan(
      outcome: .forwardingRefused(.outOfMemory), steps: steps, reservationReleased: true)
  case .serviceGone:
    steps.append(.releaseReservation)
    return NamespaceOutputPlan(
      outcome: .forwardingRefused(.peerClosed), steps: steps, reservationReleased: true)
  }
}
