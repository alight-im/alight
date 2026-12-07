/// Shared admission edges of the generic handle and object calls of
/// LibTessera §3.5. These functions do not replace the object-specific
/// implementation of an info topic, signal target or wait arm: they make the
/// part that must be identical for every object kind unrepresentable to get
/// wrong. The exact handle publication is resolved once, object type and
/// rights are checked in the specification's deterministic order, the input
/// mask or topic is validated, and only then is the object-specific edge
/// invoked while the object pin is still owned by this call.
///
/// Every function expects the caller to hold the handle table's read epoch
/// for the whole call. The object-specific closure runs before the pin is
/// dropped; it may therefore use the pinned object under its object lock, but
/// it must not reenter the handle table mutation lane. Retire is the
/// composition's deferred object-destruction lane exactly as in every other
/// handle-pin consumer.
public enum ObjectGenericCalls {
  /// The result of `Handle.info`. The call inspects only the local capability
  /// publication, so it has no rights or wrong-type outcome and never pins the
  /// object beyond the table's read epoch.
  public enum HandleInfoResult: Equatable, Sendable {
    case invalidHandle
    case bufferTooSmall(UInt64)
    case written(UInt64)
  }

  /// Write the exact 32-byte `HandleInfo` wire record of one live local
  /// handle. The handle is resolved first; capacity is measured second; no
  /// byte is published for either refusal. Bytes beyond the required record
  /// belong to the caller and are left untouched by the wire writer.
  // Invariant: `output` is writable user memory already copied into or
  // validated by the syscall composition; only the fixed record extent is
  // passed to the serializer after the capacity check.
  @_semantics("tarwin.context.any")
  public static func handleInfo(
    in view: HandleReadView,
    name: UInt64,
    output: UnsafeMutableRawBufferPointer
  ) -> HandleInfoResult {
    guard case .found(let info) = view.infoWithinEpoch(name) else { return .invalidHandle }
    let required = UInt64(ObjectHandleInfo.wireByteCount)
    guard UInt64(output.count) >= required else { return .bufferTooSmall(required) }
    guard unsafe info.writeWire(into: output) else { return .bufferTooSmall(required) }
    return .written(required)
  }

  /// Close one handle through the complete generic close edge. This helper
  /// adds the object-lifecycle half that the raw table mutation deliberately
  /// returns as data: copied koid/type evidence from a global closeable-handle
  /// one-to-zero transition is reported exactly once through `lastHandle`.
  /// Operation invalidation still runs inside the table edge before the
  /// object reference is dropped.
  // Invariant: `retire` is the composition's non-allocating epoch retirement
  // lane; callbacks are synchronous and never reenter this table.
  @_semantics("tarwin.context.any")
  public static func close(
    in table: inout HandleTable,
    name: UInt64,
    invalidate: (UInt64) -> Void = { _ in },
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    lastHandle: (UInt64, UInt32) -> Void = { _, _ in }
  ) -> HandleCloseOutcome {
    let outcome = unsafe table.closeDetailed(
      name, invalidate: invalidate, retire: retire)
    if outcome.closed, outcome.lastHandle { lastHandle(outcome.koid, outcome.kind) }
    return outcome
  }

  /// The result of `Handle.closeMany`. LibTessera requires the batch to
  /// continue past invalid entries and to report InvalidHandle when any one
  /// entry was invalid; there is no partial-count result because every valid
  /// entry was closed in list order.
  public enum CloseManyResult: Equatable, Sendable {
    case closedAll
    case invalidHandle
  }

  /// Close every name in one kernel-private immutable batch. Each valid close
  /// uses the same edge as `Handle.close`: the table publication is removed,
  /// operation invalidation runs while the close still owns the object
  /// reference, and the object reference is dropped only after that edge. An
  /// invalid entry affects only the final result, never the processing of
  /// later entries. Duplicated names are therefore first closed and then
  /// observed stale, exactly as userspace specified them.
  ///
  /// `lastHandle` receives copied object identity for every global
  /// closeable-handle one-to-zero transition. It is a lifecycle callback, not
  /// a count of batch successes: borrowed kernel names never produce it and a
  /// duplicate capability produces it only when the final closeable capability
  /// disappears.
  // Invariant: `names` is the caller's kernel-private copy of already
  // validated user input, read only inside its bounds. `retire` is the
  // composition's non-allocating epoch retirement lane.
  @_semantics("tarwin.context.any")
  public static func closeMany(
    in table: inout HandleTable,
    names: UnsafeBufferPointer<UInt64>,
    invalidate: (UInt64) -> Void = { _ in },
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    lastHandle: (UInt64, UInt32) -> Void = { _, _ in }
  ) -> CloseManyResult {
    var sawInvalid = false
    for unsafe name in unsafe names {
      let outcome = unsafe close(
        in: &table, name: name,
        invalidate: invalidate, retire: retire, lastHandle: lastHandle)
      if !outcome.closed { sawInvalid = true }
    }
    return sawInvalid ? .invalidHandle : .closedAll
  }

  /// Duplicate one handle through the table's atomic derivation edge.
  /// `TarwinRights.same` is valid only here and resolves to the source's exact
  /// rights. The result is the table's precise InvalidHandle, AccessDenied or
  /// capacity evidence; amplification and a missing Duplicate bit are both
  /// AccessDenied at this object-independent surface.
  @_semantics("tarwin.context.any")
  public static func duplicate(
    in table: inout HandleTable,
    name: UInt64,
    rights: UInt64
  ) -> HandleMutation {
    table.derive(name, rights: rights, duplicate: true)
  }

  /// Atomically replace one handle with a narrowed capability to the same
  /// object. `TarwinRights.same` remains reserved for duplicate and is denied
  /// here. The table edge invalidates the old generation and publishes the
  /// replacement as one writer-lock transaction; it is never close followed
  /// by create, so closeable-handle lifetime accounting is preserved exactly.
  @_semantics("tarwin.context.any")
  public static func replace(
    in table: inout HandleTable,
    name: UInt64,
    rights: UInt64
  ) -> HandleMutation {
    table.derive(name, rights: rights, duplicate: false)
  }

  /// Atomically replace one handle and return the exact publication evidence
  /// of the successful substitution. The evidence is produced inside the same
  /// table writer-lock edge as the replacement, after the old generation has
  /// been invalidated and the replacement name is live. Revocation
  /// compositions must use these copied masks rather than re-resolving the
  /// old handle: the old generation is dead by construction and its slot may
  /// later be reused by an unrelated capability.
  @_semantics("tarwin.context.any")
  public static func replaceDetailed(
    in table: inout HandleTable,
    name: UInt64,
    rights: UInt64
  ) -> HandleReplacementResult {
    var publication: HandleReplacementPublication?
    let result = table.derive(
      name, rights: rights, duplicate: false,
      replacementPublished: { publication = $0 })
    switch result {
    case .invalidHandle:
      return .invalidHandle
    case .accessDenied:
      return .accessDenied
    case .limit:
      return .limit
    case .installed:
      guard let publication else {
        preconditionFailure("successful replacement did not publish exact evidence")
      }
      return .replaced(publication)
    }
  }

  /// The result of `Object.setName`. There is no wrong-type outcome because
  /// §3.5 defines a diagnostic name on every object kind.
  public enum SetName: Equatable, Sendable {
    case invalidHandle
    case accessDenied
    case invalidArgument
    case published
  }

  /// The object-independent half of `Object.setName`. Capability admission
  /// precedes string validation: a caller without SetProperty cannot use
  /// malformed input to distinguish valid names or object state. Validation
  /// is repeated at the object-header write boundary so no composition can
  /// publish malformed diagnostic text by using the header directly.
  // Invariant: Every object header this function is handed or holds is pinned
  // by the successful table lookup until the grant is dropped below; headers
  // are not retained after return. `bytes` is read only below its count.
  @_semantics("tarwin.context.any")
  public static func setName(
    in view: HandleReadView,
    name: UInt64,
    bytes: UnsafeRawBufferPointer,
    retire: (UnsafePointer<ObjectHeader>) -> Void
  ) -> SetName {
    switch view.pinWithinEpoch(name, kind: 0, need: TarwinRights.setProperty) {
    case .invalidHandle:
      return .invalidHandle
    case .wrongType:
      // A kind-zero lookup cannot produce wrongType; preserve the exact
      // capability failure as invalid rather than inventing object access.
      return .invalidHandle
    case .accessDenied:
      return .accessDenied
    case .found(let grant):
      let header = unsafe grant.header
      let outcome: SetName
      if unsafe !header.pointee.setDiagnosticNameIfValid(bytes) {
        outcome = .invalidArgument
      } else {
        outcome = .published
      }
      unsafe grant.drop(retire: retire)
      return outcome
    }
  }

  /// The result of the object half of `Object.signal` before the
  /// object-specific publication edge runs. The generic payload carries the
  /// object-specific result so an Event, an EventPair endpoint or a future
  /// manually signalable object can preserve its own publication outcome
  /// without weakening the shared admission checks.
  public enum Signal<T> {
    case invalidHandle
    case wrongType
    case accessDenied
    case invalidArgument
    case admitted(T)
  }

  /// Admit one `Object.signal` operation. Type is checked before rights for
  /// the reason documented at the handle layer: wrong kind is a programming
  /// error independent of the rights probe. Only Event and EventPair have a
  /// manually signalable vocabulary, and the centralized signal model owns
  /// the mask. `publish` runs with the object pin live and receives the exact
  /// header the handle named; for an EventPair it remains responsible for
  /// choosing the linked target and publishing under that object's signal
  /// lock, because that pairing is object-specific rather than generic
  /// handle machinery.
  // Invariant: Every object header this function is handed or holds is pinned
  // by the successful table lookup until the grant is dropped after `publish`;
  // the callback receives that pinned header but must not retain its address.
  @_semantics("tarwin.context.any")
  public static func signal<T>(
    in view: HandleReadView,
    name: UInt64,
    set: UInt32,
    clear: UInt32,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    publish: (UnsafePointer<ObjectHeader>) -> T
  ) -> Signal<T> {
    switch view.pinWithinEpoch(name, kind: 0, need: 0) {
    case .invalidHandle:
      return .invalidHandle
    case .wrongType:
      return .invalidHandle
    case .accessDenied:
      return .accessDenied
    case .found(let grant):
      let header = unsafe grant.header
      let kind = unsafe header.pointee.kind
      let outcome: Signal<T>
      if kind != TarwinKind.event && kind != TarwinKind.eventPair {
        outcome = .wrongType
      } else if grant.rights & TarwinRights.signal == 0 {
        outcome = .accessDenied
      } else if !TarwinObjectSignals.signalUpdateValid(kind: kind, set: set, clear: clear) {
        outcome = .invalidArgument
      } else {
        outcome = .admitted(unsafe publish(header))
      }
      unsafe grant.drop(retire: retire)
      return outcome
    }
  }

  /// Produce one fixed-size info record with the exact input ordering the
  /// object-specific writers cannot represent in a Boolean: topic version is
  /// rejected before capacity is measured, and capacity is measured before
  /// the object's serializer is entered. `write` is invoked only when both
  /// are valid; its false result is therefore live-state unavailability, not
  /// ambiguity about which input failed. The writer contract remains no
  /// partial publication on refusal.
  @_semantics("tarwin.context.any")
  public static func infoWrite(
    version: UInt32,
    supportedVersion: UInt32,
    output: UnsafeMutableRawBufferPointer,
    requiredBytes: UInt64,
    write: () -> Bool
  ) -> InfoWrite {
    guard version == supportedVersion else { return .invalidVersion }
    guard UInt64(output.count) >= requiredBytes else { return .bufferTooSmall(requiredBytes) }
    return write() ? .written(requiredBytes) : .unavailable
  }

  /// The object-specific result of writing one info topic. A refused or
  /// undersized write must publish no bytes. `unavailable` means the topic is
  /// well formed but the object's present state cannot supply it.
  public enum InfoWrite: Equatable, Sendable {
    case invalidVersion
    case unavailable
    case bufferTooSmall(UInt64)
    case written(UInt64)
  }

  /// The result of `Object.info`. The topic/type relation is validated before
  /// object-specific serialization. `invalidTopic` is the InvalidArgument
  /// condition of asking for a topic belonging to another object type;
  /// keeping it distinct here lets the syscall surface map errors without
  /// losing audit evidence.
  public enum Info {
    case invalidHandle
    case accessDenied
    case invalidTopic
    case invalidVersion
    case unavailable
    case bufferTooSmall(UInt64)
    case written(UInt64)
  }

  /// Admit and write one `Object.info` topic. Inspect is required even when
  /// the topic writer would fail, because information about the object is not
  /// available to a capability that cannot inspect it. The writer is invoked
  /// only after the topic is known to belong to the object's exact kind and
  /// while the object pin is live. Its contract is the same as the wire
  /// writers in `ObjectInfoWire`: reject before the first byte when the
  /// version or capacity is wrong, and never write outside the exact record.
  // Invariant: Every object header this function is handed or holds is pinned
  // by the successful table lookup until the grant is dropped after `write`;
  // `output` is passed through and may be written only by that callback.
  @_semantics("tarwin.context.any")
  public static func info(
    in view: HandleReadView,
    name: UInt64,
    topic: UInt32,
    version: UInt32,
    output: UnsafeMutableRawBufferPointer,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    write: (UnsafePointer<ObjectHeader>, UInt32, UnsafeMutableRawBufferPointer) -> InfoWrite
  ) -> Info {
    switch view.pinWithinEpoch(name, kind: 0, need: TarwinRights.inspect) {
    case .invalidHandle:
      return .invalidHandle
    case .wrongType:
      return .invalidHandle
    case .accessDenied:
      return .accessDenied
    case .found(let grant):
      let header = unsafe grant.header
      let outcome: Info
      if !ObjectInfoWire.topicMatches(kind: unsafe header.pointee.kind, topic: topic) {
        outcome = .invalidTopic
      } else {
        switch unsafe write(header, version, output) {
        case .invalidVersion:
          outcome = .invalidVersion
        case .unavailable:
          outcome = .unavailable
        case .bufferTooSmall(let required):
          outcome = .bufferTooSmall(required)
        case .written(let bytes):
          outcome = .written(bytes)
        }
      }
      unsafe grant.drop(retire: retire)
      return outcome
    }
  }

  /// The object-independent admission result of `Object.wait` or
  /// `Object.waitAsync`. The payload is produced by the object-specific
  /// blocking or observer arm edge after vocabulary and Wait authority have
  /// been proved. Synchronous waits additionally reject a zero mask because
  /// they cannot be woken by it; asynchronous observers keep the centralized
  /// vocabulary answer exactly, including the specification's valid but
  /// never-satisfied zero mask.
  public enum Wait<T> {
    case invalidHandle
    case accessDenied
    case invalidArgument
    case admitted(T)
  }

  // Invariant: Every object header this function is handed or holds is pinned
  // by the successful table lookup until the grant is dropped after `admit`;
  // the callback receives that pinned header but must not retain its address.
  @_semantics("tarwin.context.any")
  private static func wait<T>(
    in view: HandleReadView,
    name: UInt64,
    signals: UInt32,
    synchronous: Bool,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    admit: (UnsafePointer<ObjectHeader>) -> T
  ) -> Wait<T> {
    switch view.pinWithinEpoch(name, kind: 0, need: TarwinRights.wait) {
    case .invalidHandle:
      return .invalidHandle
    case .wrongType:
      return .invalidHandle
    case .accessDenied:
      return .accessDenied
    case .found(let grant):
      let header = unsafe grant.header
      let kind = unsafe header.pointee.kind
      let outcome: Wait<T>
      if (synchronous && signals == 0)
        || !TarwinObjectSignals.waitMaskValid(kind: kind, signals: signals)
      {
        outcome = .invalidArgument
      } else {
        outcome = .admitted(unsafe admit(header))
      }
      unsafe grant.drop(retire: retire)
      return outcome
    }
  }

  /// Admit the object half of a synchronous `Object.wait`. The callback is
  /// the operation-publication edge (normally the rights-aware blocking-wait
  /// admission) and must run under the object's operation lock if the caller
  /// did not already hold it. A satisfied wait can complete inside the
  /// callback without occupying revocation capacity.
  @_semantics("tarwin.context.any")
  public static func waitBlocking<T>(
    in view: HandleReadView,
    name: UInt64,
    signals: UInt32,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    admit: (UnsafePointer<ObjectHeader>) -> T
  ) -> Wait<T> {
    unsafe wait(
      in: view, name: name, signals: signals, synchronous: true,
      retire: retire, admit: admit)
  }

  /// Admit the object half of `Object.waitAsync`. The destination port and
  /// completion key are deliberately not parameters here: resolving and
  /// pinning the port is the IPC composition's separate capability edge. This
  /// helper proves only the observed object's exact kind vocabulary and the
  /// handle's Wait right, then invokes the observer arming edge while the
  /// object pin is live.
  @_semantics("tarwin.context.any")
  public static func waitAsync<T>(
    in view: HandleReadView,
    name: UInt64,
    signals: UInt32,
    retire: (UnsafePointer<ObjectHeader>) -> Void,
    admit: (UnsafePointer<ObjectHeader>) -> T
  ) -> Wait<T> {
    unsafe wait(
      in: view, name: name, signals: signals, synchronous: false,
      retire: retire, admit: admit)
  }
}
