import TarwinSyscallExact

/// Exact wire and ownership edges of the generic object-control surface of
/// LibTessera sections 3.4 and 9: `Event.create`, `EventPair.create`,
/// `Object.signal`, `Object.setName` and `Object.info`. These validators are
/// independent of the handle table, the object headers and the event
/// endpoint registry. They pin the order in which scalar shape, capability
/// and object-state evidence is consumed, the exact manual signal
/// vocabulary, the peer retargeting of a pair endpoint signal, the total
/// rollback of event publication, and the snapshot sizing rules of the info
/// records. Handle name generation, object lifetime, observer delivery and
/// user-copy fault mechanics remain implementation evidence.

/// The manually signalable vocabulary of LibTessera section 3.4: user bits
/// 24...31 plus SIGNALED (bit 3), valid only on Event and EventPair. No
/// other object kind admits `Object.signal` at all, and reserved bits
/// 16...23 are never part of the mask.
public let objectSignalManualMask: UInt32 = 0xff00_0008

// MARK: - Object.signal

/// What the caller-visible handle resolution step of `Object.signal` proved.
/// The oracle consumes this as evidence rather than reimplementing the
/// handle table.
public enum ObjectSignalHandleEvidence: Equatable, Sendable {
  /// No publication under that exact name.
  case missing
  /// A live publication of the exact named object.
  case present
}

/// What the pinned object's kind proved. Only Event and EventPair carry a
/// manually signalable vocabulary; every other kind is WrongType even for a
/// zero-mask no-op because the operation itself does not exist there.
public enum ObjectSignalKindEvidence: Equatable, Sendable {
  case event
  case eventPair
  case otherKind
}

/// The endpoint-close state of the pair the named object belongs to. For a
/// standalone event the target is the object itself, so a peer-closed
/// outcome is unreachable once the named end itself is open.
public enum ObjectSignalEndpointEvidence: Equatable, Sendable {
  /// The named endpoint's own final closeable handle is already gone; the
  /// signal is InvalidHandle.
  case namedEndClosed
  /// The named end is open but the peer endpoint the update would land on
  /// is closed; the signal is PeerClosed.
  case peerEndClosed
  /// Both ends needed by the retargeting are open.
  case open
}

/// The externally visible outcome of `Object.signal`.
public enum ObjectSignalWireOutcome: Equatable, Sendable {
  /// The update published exactly this signal word on the target endpoint.
  /// `notified` is whether the word changed, which is the exact observer
  /// wake edge: observers in arming order are notified only on a change.
  case signaled(published: UInt32, notified: Bool)
  case refused(SyscallErrorCode)
}

/// The ordered evidence edges of one `Object.signal` call.
public enum ObjectSignalWireStep: Equatable, Sendable {
  /// The two mask words must each fit the 32-bit signal vocabulary.
  case validateMaskWordWidth
  /// The handle publication must exist.
  case resolveHandle
  /// Object type is checked before rights: a wrong kind is a programming
  /// error independent of the rights probe.
  case checkObjectKind
  /// The handle must carry the Signal right.
  case checkSignalRight
  /// Every bit of the union of set and clear must be inside the manual
  /// vocabulary. Overlap between the two halves is not malformed because
  /// the update arithmetic defines their ordering.
  case validateMaskVocabulary
  /// The endpoint close state selects InvalidHandle, PeerClosed or the
  /// update edge.
  case inspectEndpointState
  /// The signal word update itself: `(old & ~clear) | set`, one atomic
  /// publication on the target endpoint.
  case publishSignalUpdate
}

public struct ObjectSignalWirePlan: Equatable, Sendable {
  public var outcome: ObjectSignalWireOutcome
  public var steps: [ObjectSignalWireStep]

  public init(outcome: ObjectSignalWireOutcome, steps: [ObjectSignalWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `Object.signal` in production edge order. Width validation of
/// both mask words precedes every object edge because a word outside the
/// 32-bit vocabulary cannot even name signals. Kind evidence precedes
/// rights evidence, which precedes vocabulary validation. The update lands
/// on the peer endpoint of a pair — never on the end the handle names —
/// because a pair endpoint exists to be signaled by its counterpart's
/// owner; a standalone event is its own target.
public func assessObjectSignalWire(
  setWord: UInt64,
  clearWord: UInt64,
  handle: ObjectSignalHandleEvidence,
  kind: ObjectSignalKindEvidence,
  signalRightHeld: Bool,
  endpoint: ObjectSignalEndpointEvidence,
  targetSignals: UInt32
) -> ObjectSignalWirePlan {
  var steps: [ObjectSignalWireStep] = [.validateMaskWordWidth]
  guard let set = UInt32(exactly: setWord), let clear = UInt32(exactly: clearWord) else {
    return ObjectSignalWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }

  steps.append(.resolveHandle)
  guard handle == .present else {
    return ObjectSignalWirePlan(outcome: .refused(.invalidHandle), steps: steps)
  }

  steps.append(.checkObjectKind)
  guard kind != .otherKind else {
    return ObjectSignalWirePlan(outcome: .refused(.wrongType), steps: steps)
  }

  steps.append(.checkSignalRight)
  guard signalRightHeld else {
    return ObjectSignalWirePlan(outcome: .refused(.accessDenied), steps: steps)
  }

  steps.append(.validateMaskVocabulary)
  guard (set | clear) & ~objectSignalManualMask == 0 else {
    return ObjectSignalWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }

  steps.append(.inspectEndpointState)
  switch endpoint {
  case .namedEndClosed:
    return ObjectSignalWirePlan(outcome: .refused(.invalidHandle), steps: steps)
  case .peerEndClosed:
    return ObjectSignalWirePlan(outcome: .refused(.peerClosed), steps: steps)
  case .open:
    break
  }

  steps.append(.publishSignalUpdate)
  let published = (targetSignals & ~clear) | set
  return ObjectSignalWirePlan(
    outcome: .signaled(published: published, notified: published != targetSignals),
    steps: steps)
}

// MARK: - Event.create / EventPair.create

/// The externally visible outcome of event creation.
public enum EventCreateWireOutcome: Equatable, Sendable {
  /// Publication succeeded. `first` and `second` are nonzero handle names;
  /// `second` is zero exactly for a standalone event. The initial signal
  /// word was published atomically with the installation, so no observer
  /// can ever see the object with a different earlier word.
  case created
  case refused(SyscallErrorCode)
}

public enum EventCreateWireStep: Equatable, Sendable {
  /// The initial signal word must fit the 32-bit vocabulary and name only
  /// manually signalable bits. `EventPair.create` carries no initial-word
  /// argument at all: its pair begins with both words zero, and a nonzero
  /// initial for a pair is malformed by construction.
  case validateInitialMask
  /// The caller's table must hold one unused slot per endpoint before any
  /// publication.
  case measureTableCapacity
  /// Publication itself is one serialized edge with total rollback: if the
  /// second installation fails, the first name is withdrawn as reserved
  /// state — never as a user-visible close transition — and both signal
  /// words are restored.
  case publishEndpoints
}

/// The ownership edge the publication performed.
public enum EventCreateOwnershipEdge: Equatable, Sendable {
  case noMutation
  /// Both endpoints installed; the creator references are released after
  /// publication exactly once.
  case publishedAtomically
  /// The second installation failed; the first name was closed inside the
  /// same locked publication edge, the reserved closeable-handle counts and
  /// object references were released, and the prior signal words restored.
  case rolledBackTotally
}

public struct EventCreateWirePlan: Equatable, Sendable {
  public var outcome: EventCreateWireOutcome
  public var steps: [EventCreateWireStep]
  public var ownership: EventCreateOwnershipEdge

  public init(
    outcome: EventCreateWireOutcome, steps: [EventCreateWireStep],
    ownership: EventCreateOwnershipEdge
  ) {
    self.outcome = outcome
    self.steps = steps
    self.ownership = ownership
  }
}

/// Evaluate `Event.create` and `EventPair.create`. `pair` selects the call;
/// `initialWord` is the call's wire argument for `Event.create` and must be
/// zero for `EventPair.create`, which carries no argument. `freeSlots` is
/// the caller table's unused-slot evidence; `secondInstallFails` models the
/// capacity proof being defeated inside publication, which composition
/// cannot rule out because installation is not a single atomic table
/// operation. Mask refusal precedes capacity evidence, and capacity refusal
/// precedes publication.
public func assessEventCreateWire(
  pair: Bool,
  initialWord: UInt64,
  freeSlots: UInt64,
  secondInstallFails: Bool
) -> EventCreateWirePlan {
  var steps: [EventCreateWireStep] = [.validateInitialMask]
  guard let initial = UInt32(exactly: initialWord),
    initial & ~objectSignalManualMask == 0,
    !pair || initial == 0
  else {
    return EventCreateWirePlan(
      outcome: .refused(.invalidArgument), steps: steps, ownership: .noMutation)
  }

  steps.append(.measureTableCapacity)
  let needed: UInt64 = pair ? 2 : 1
  guard freeSlots >= needed else {
    return EventCreateWirePlan(
      outcome: .refused(.tooManyHandles), steps: steps, ownership: .noMutation)
  }

  steps.append(.publishEndpoints)
  if pair && secondInstallFails {
    return EventCreateWirePlan(
      outcome: .refused(.tooManyHandles), steps: steps, ownership: .rolledBackTotally)
  }
  return EventCreateWirePlan(
    outcome: .created, steps: steps, ownership: .publishedAtomically)
}

// MARK: - Object.setName

/// The externally visible outcome of `Object.setName`.
public enum ObjectSetNameWireOutcome: Equatable, Sendable {
  case named
  case refused(SyscallErrorCode)
}

/// The ordered evidence edges of one `Object.setName` call. Section 9.3.2
/// resolves rights before any user-memory access, so a caller without the
/// capability cannot use the copy itself as a probe, and the UTF-8 content
/// check can never hide a capability refusal behind InvalidArgument.
public enum ObjectSetNameWireStep: Equatable, Sendable {
  /// Count above the fixed 64-byte diagnostic ceiling is NameTooLong.
  case validateCountCeiling
  /// The input span must lie wholly inside the user range.
  case validateInputSpan
  /// Capability resolution of the exact handle with SetProperty, before any
  /// user byte is read.
  case resolveRightsBeforeUserAccess
  /// The copied bytes must be valid UTF-8.
  case validateUtf8Content
  /// The final pinned republication edge that stores the name.
  case publishName
}

public struct ObjectSetNameWirePlan: Equatable, Sendable {
  public var outcome: ObjectSetNameWireOutcome
  public var steps: [ObjectSetNameWireStep]

  public init(outcome: ObjectSetNameWireOutcome, steps: [ObjectSetNameWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `Object.setName`. `resolution` is the capability evidence of the
/// exact handle: missing, wrong type or lacking SetProperty. Zero-length
/// names are valid and perform no user access at any address, but the span
/// shape and the capability order are unchanged.
public func assessObjectSetNameWire(
  count: UInt64,
  spanInUserRange: Bool,
  resolution: ObjectSignalHandleEvidence,
  setPropertyRightHeld: Bool,
  utf8Valid: Bool
) -> ObjectSetNameWirePlan {
  var steps: [ObjectSetNameWireStep] = [.validateCountCeiling]
  guard count <= 64 else {
    return ObjectSetNameWirePlan(outcome: .refused(.nameTooLong), steps: steps)
  }

  steps.append(.validateInputSpan)
  guard spanInUserRange else {
    return ObjectSetNameWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }

  steps.append(.resolveRightsBeforeUserAccess)
  guard resolution == .present else {
    return ObjectSetNameWirePlan(outcome: .refused(.invalidHandle), steps: steps)
  }
  guard setPropertyRightHeld else {
    return ObjectSetNameWirePlan(outcome: .refused(.accessDenied), steps: steps)
  }

  steps.append(.validateUtf8Content)
  guard utf8Valid else {
    return ObjectSetNameWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }

  steps.append(.publishName)
  return ObjectSetNameWirePlan(outcome: .named, steps: steps)
}

// MARK: - Object.info

/// The externally visible outcome of `Object.info`.
public enum ObjectInfoWireOutcome: Equatable, Sendable {
  /// The record was serialized in exactly `size` bytes. The answer's first
  /// value is that exact size, never the caller's larger capacity.
  case written(size: UInt64)
  /// The buffer is too short; nothing was written and the detail word is
  /// the nonzero required size for the requested version.
  case bufferTooSmall(required: UInt64)
  case refused(SyscallErrorCode)
}

/// The ordered evidence edges of one `Object.info` call. The output span
/// shape is validated before handle resolution, but type-topic, version and
/// capacity validation all happen beneath the pinned Inspect capability
/// because information about the object is not available to a capability
/// that cannot inspect it.
public enum ObjectInfoWireStep: Equatable, Sendable {
  /// Topic and version words must each fit 32 bits.
  case validateScalarWidths
  /// The whole output span must lie inside the user range before any
  /// handle evidence is consulted.
  case validateOutputSpan
  /// Resolution of the exact handle with the Inspect right.
  case resolveInspectCapability
  /// The topic must belong to the object's exact type; a topic of another
  /// type is Unsupported.
  case validateTopicBelongsToType
  /// Version is rejected before capacity is measured: an unsupported
  /// version has no required size to report.
  case validateRecordVersion
  /// Capacity is measured before the object's serializer is entered, and a
  /// short buffer writes nothing.
  case measureBufferCapacity
  /// The snapshot itself: one consistent record built under the object's
  /// own lock and copied out after release.
  case serializeSnapshot
}

public struct ObjectInfoWirePlan: Equatable, Sendable {
  public var outcome: ObjectInfoWireOutcome
  public var steps: [ObjectInfoWireStep]

  public init(outcome: ObjectInfoWireOutcome, steps: [ObjectInfoWireStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `Object.info`. Version refusal precedes capacity measurement,
/// and capacity refusal precedes serialization; a BufferTooSmall answer
/// carries the exact nonzero required size in the detail word and writes no
/// bytes. `requiredSize` is the record extent of the requested version;
/// `bytesAvailable` the caller's declared output capacity.
public func assessObjectInfoWire(
  topicWord: UInt64,
  versionWord: UInt64,
  spanInUserRange: Bool,
  resolution: ObjectSignalHandleEvidence,
  inspectRightHeld: Bool,
  topicBelongsToType: Bool,
  versionSupported: Bool,
  requiredSize: UInt64,
  bytesAvailable: UInt64
) -> ObjectInfoWirePlan {
  var steps: [ObjectInfoWireStep] = [.validateScalarWidths]
  guard UInt32(exactly: topicWord) != nil, UInt32(exactly: versionWord) != nil else {
    return ObjectInfoWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }

  steps.append(.validateOutputSpan)
  guard spanInUserRange else {
    return ObjectInfoWirePlan(outcome: .refused(.invalidArgument), steps: steps)
  }

  steps.append(.resolveInspectCapability)
  guard resolution == .present else {
    return ObjectInfoWirePlan(outcome: .refused(.invalidHandle), steps: steps)
  }
  guard inspectRightHeld else {
    return ObjectInfoWirePlan(outcome: .refused(.accessDenied), steps: steps)
  }

  steps.append(.validateTopicBelongsToType)
  guard topicBelongsToType else {
    return ObjectInfoWirePlan(outcome: .refused(.unsupported), steps: steps)
  }

  steps.append(.validateRecordVersion)
  guard versionSupported else {
    return ObjectInfoWirePlan(outcome: .refused(.unsupported), steps: steps)
  }

  steps.append(.measureBufferCapacity)
  guard bytesAvailable >= requiredSize else {
    return ObjectInfoWirePlan(outcome: .bufferTooSmall(required: requiredSize), steps: steps)
  }

  steps.append(.serializeSnapshot)
  return ObjectInfoWirePlan(outcome: .written(size: requiredSize), steps: steps)
}
