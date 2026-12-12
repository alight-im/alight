#if os(Linux)
import Glibc
#elseif os(macOS)
import Darwin
#endif
import TVMM

// Threaded hosted composition between the confidential migration endpoints
// and one TCP byte stream. The endpoint remains the only owner of migration
// positions and ownership decisions; this file supplies the two pieces a
// monitor otherwise has to re-implement around it: exact network output
// backpressure and independent reader/writer scheduling. Every endpoint
// mutation is serialized on one connection mutex, so an emission produced by
// the migration caller and a control record arriving on the reader thread
// can never interleave inside the migration session.
//
// Output is ciphertext-queue first. Data emission uses
// `protectWhenAccepted`, so a full queue is definite pre-send backpressure
// and consumes neither migration nor TVMS sequence state. Control records
// are small, but their protection consumes a TVMS sequence immediately;
// control construction and queue acceptance are therefore one output-queue
// atomic operation. The same endpoint mutex is held across both, so no data
// frame can consume the reserved space first and neither close nor writer
// failure can intervene between constructing the record and queueing it.

/// The largest ciphertext produced for one revision-one control record.
/// It is exact rather than a tuning constant: the largest TVMC record plus
/// fixed TVMA and TVMS overhead. Using the exact bound makes control
/// preflight an atomic correctness rule rather than an estimate.
private let migrationNetworkControlCiphertextBytes =
  MigrationControlLimit.headerBytes + MigrationControlLimit.payloadBytes
  + MigrationAuthentication.envelopeOverhead
  + MigrationConfidentialTransportLimit.frameOverhead

/// The minimum output capacity a threaded migration connection can use.
/// One maximum-size confidential data frame must always be representable;
/// otherwise a large memory or storage frame would be permanently
/// unsendable while looking like transient network backpressure.
public var migrationNetworkMinimumOutputCapacity: Int {
  MigrationConfidentialTransportLimit.frameBytes
}

/// A useful default output capacity: two maximum data frames plus control
/// pipelining. It is bounded monitor memory and never scales with guest RAM,
/// migration history or the number of retransmissions.
public var migrationNetworkDefaultOutputCapacity: Int {
  MigrationConfidentialTransportLimit.frameBytes * 2
    + migrationNetworkControlCiphertextBytes
}

/// Public network-output state of one threaded migration connection.
public struct MigrationNetworkOutputStatus: Equatable, Sendable {
  /// Complete ciphertext bytes accepted but not yet written to TCP.
  public var queuedBytes: Int
  /// A socket write failed or the connection was closed with output pinned.
  /// The confidential connection is ambiguous after this and must be replaced.
  public var failed: Bool
  /// Close has begun. No new ciphertext is accepted.
  public var closed: Bool

  public init(queuedBytes: Int, failed: Bool, closed: Bool) {
    self.queuedBytes = queuedBytes
    self.failed = failed
    self.closed = closed
  }
}

/// Why the receiving half of a threaded migration connection ended.
public enum MigrationNetworkInputFailure: Equatable, Sendable {
  /// The socket itself failed or ended in a way the byte-stream layer could
  /// not distinguish from connection loss.
  case network
  /// Confidential transport or migration endpoint validation rejected input.
  case endpoint(MigrationConfidentialEndpointError)
}

/// Public input/output state of one threaded migration connection. Input end
/// is not itself failure: a migration connection may be closed deliberately
/// at an exact boundary. `inputFailure` and output failure are the evidence
/// that the connection must be replaced rather than reused.
public struct MigrationNetworkConnectionStatus: Equatable, Sendable {
  public var inputEnded: Bool
  public var inputFailure: MigrationNetworkInputFailure?
  public var output: MigrationNetworkOutputStatus
  public var closed: Bool

  public init(
    inputEnded: Bool, inputFailure: MigrationNetworkInputFailure?,
    output: MigrationNetworkOutputStatus, closed: Bool
  ) {
    self.inputEnded = inputEnded
    self.inputFailure = inputFailure
    self.output = output
    self.closed = closed
  }
}

private final class MigrationNetworkMutex {
  private var mutex = pthread_mutex_t()

  init() { pthread_mutex_init(&mutex, nil) }
  deinit { pthread_mutex_destroy(&mutex) }

  func withLock<Result>(_ body: () -> Result) -> Result {
    pthread_mutex_lock(&mutex)
    defer { pthread_mutex_unlock(&mutex) }
    return body()
  }

  /// Run `body` only when the mutex is immediately free. Output-space edge
  /// handlers use this because their work is already retried by the input or
  /// output event that makes it needed; blocking the writer behind a long
  /// data emission would turn bounded output backpressure into a deadlock.
  func tryWithLock<Result>(_ body: () -> Result) -> Result? {
    guard pthread_mutex_trylock(&mutex) == 0 else { return nil }
    defer { pthread_mutex_unlock(&mutex) }
    return body()
  }
}

/// One pthread owned by the connection object. `join` is deliberately safe
/// on the thread itself: close paths may be invoked from a machine callback
/// running on the reader, and joining oneself must not deadlock the machine.
private final class MigrationNetworkThread {
  private var thread: pthread_t?
  private var joined = false

  private final class Body {
    let run: () -> Void
    init(_ run: @escaping () -> Void) { self.run = run }
  }

  init?(_ run: @escaping @Sendable () -> Void) {
    let body = Unmanaged.passRetained(Body(run))
    #if os(macOS)
    var created: pthread_t?
    let result = pthread_create(
      &created, nil,
      { argument in
        Unmanaged<Body>.fromOpaque(argument).takeRetainedValue().run()
        return nil
      }, body.toOpaque())
    guard result == 0, let created else {
      body.release()
      return nil
    }
    #else
    var created = pthread_t()
    let result = pthread_create(
      &created, nil,
      { argument in
        if let argument {
          Unmanaged<Body>.fromOpaque(argument).takeRetainedValue().run()
        }
        return nil
      }, body.toOpaque())
    guard result == 0 else {
      body.release()
      return nil
    }
    #endif
    thread = created
  }

  func join() {
    guard let thread, !joined else { return }
    if pthread_equal(pthread_self(), thread) == 0 {
      pthread_join(thread, nil)
    }
    joined = true
  }
}

/// Bounded ciphertext output and its writer loop. The pump owns no thread:
/// the connection does, which keeps object lifetimes acyclic. The stream is
/// nonblocking for the connection's lifetime. The writer holds the queue
/// mutex only across memory inspection and immediate socket attempts, never
/// while waiting for the peer; writability waits happen outside it so bounded
/// queue capacity is real pipelining rather than a second socket buffer.
/// Close shuts the socket down first and therefore wakes both poll waits and
/// any operation already inside the kernel.
private final class MigrationNetworkOutputPump: @unchecked Sendable {
  let stream: MigrationNetworkStream
  private var mutex = pthread_mutex_t()
  private var condition = pthread_cond_t()
  private var queue: MigrationConfidentialOutputQueue
  private var closed = false
  private var failed = false
  /// Installed before the writer thread starts and never mutated afterwards.
  /// It runs outside the queue mutex after draining may have opened control
  /// space, letting the connection retry automatic control emission without
  /// polling.
  private var spaceHandler: (@Sendable () -> Void)?

  init?(stream: MigrationNetworkStream, capacity: Int) {
    guard capacity >= migrationNetworkMinimumOutputCapacity,
      let queue = MigrationConfidentialOutputQueue(capacity: capacity),
      // The connection supplies threaded scheduling, so it owns nonblocking
      // mode for the stream's lifetime. This keeps a slow peer from pinning
      // the queue mutex inside one blocking send: accepted queue capacity
      // remains usable as pipelining instead of merely renaming socket
      // backpressure as a locked memory buffer.
      stream.setNonblocking(true)
    else { return nil }
    self.stream = stream
    self.queue = queue
    pthread_mutex_init(&mutex, nil)
    pthread_cond_init(&condition, nil)
  }

  deinit {
    pthread_cond_destroy(&condition)
    pthread_mutex_destroy(&mutex)
  }

  func installSpaceHandler(_ handler: @escaping @Sendable () -> Void) {
    spaceHandler = handler
  }

  var status: MigrationNetworkOutputStatus {
    pthread_mutex_lock(&mutex)
    let answer = MigrationNetworkOutputStatus(
      queuedBytes: queue.queuedBytes, failed: failed, closed: closed)
    pthread_mutex_unlock(&mutex)
    return answer
  }

  /// Accept one already constructed control ciphertext and commit its endpoint
  /// mutation only if the complete frame enters the queue. Callers construct
  /// control on a value-copy endpoint while holding their endpoint mutex, so
  /// a close or writer failure raced with construction discards the copy
  /// rather than consuming migration/TVMS sequence state. Holding the queue
  /// mutex across the capacity check, acceptance and commit excludes output
  /// failure, close and competing data emission.
  func acceptControlFrame(_ frame: [UInt8], commitEndpointMutation: () -> Void) -> Bool {
    pthread_mutex_lock(&mutex)
    let accepted = !closed && !failed
      && frame.count <= migrationNetworkControlCiphertextBytes
      && queue.accept(frame)
    if accepted {
      commitEndpointMutation()
      pthread_cond_broadcast(&condition)
    }
    pthread_mutex_unlock(&mutex)
    return accepted
  }

  /// Accept one complete ciphertext frame or none of it. False is exact
  /// pre-send backpressure unless the output is already failed/closed.
  func acceptFrame(_ frame: [UInt8]) -> Bool {
    pthread_mutex_lock(&mutex)
    let accepted = !closed && !failed && queue.accept(frame)
    if accepted { pthread_cond_broadcast(&condition) }
    pthread_mutex_unlock(&mutex)
    return accepted
  }

  private func waitDeadline() -> timespec {
    var deadline = timespec()
    clock_gettime(CLOCK_REALTIME, &deadline)
    deadline.tv_nsec += 20_000_000
    if deadline.tv_nsec >= 1_000_000_000 {
      deadline.tv_sec += 1
      deadline.tv_nsec -= 1_000_000_000
    }
    return deadline
  }

  /// Accept one complete ciphertext frame after bounded socket backpressure
  /// opens space for it. The wait is inside the queue's atomic accept rather
  /// than around it, so a control frame cannot consume the space first and
  /// close/failure still publishes the same pre-effect refusal. Cancellation
  /// is polled at the same bounded cadence as the writer's writability wait;
  /// migration sequence state is untouched either way because acceptance is
  /// still whole-frame-or-nothing.
  func acceptFrameWhenAvailable(_ frame: [UInt8], cancellation: () -> Bool) -> Bool {
    pthread_mutex_lock(&mutex)
    while !closed && !failed && frame.count <= queue.capacity
      && !queue.canAccept(frameBytes: frame.count)
    {
      if cancellation() {
        pthread_mutex_unlock(&mutex)
        return false
      }
      var deadline = waitDeadline()
      _ = pthread_cond_timedwait(&condition, &mutex, &deadline)
    }
    let accepted = !closed && !failed && queue.accept(frame)
    if accepted { pthread_cond_broadcast(&condition) }
    pthread_mutex_unlock(&mutex)
    return accepted
  }

  /// End output and wake both a blocked writer and a writer waiting for
  /// ciphertext. The closed bit is published before shutting the stream down:
  /// after close begins no emission may win a race into ciphertext that this
  /// connection has already decided not to carry.
  func close() {
    pthread_mutex_lock(&mutex)
    closed = true
    pthread_cond_broadcast(&condition)
    pthread_mutex_unlock(&mutex)
    _ = stream.close()
  }

  /// The writer thread's loop. A write failure is terminal for this TCP
  /// connection: TCP does not reveal how much of the failing write the peer
  /// received, so migration recovery must use a replacement confidential
  /// connection rather than guessing a resynchronization point.
  func writerLoop() {
    while true {
      pthread_mutex_lock(&mutex)
      while queue.isEmpty && !closed && !failed {
        pthread_cond_wait(&condition, &mutex)
      }
      if failed || (closed && queue.isEmpty) {
        pthread_mutex_unlock(&mutex)
        return
      }

      let drained = queue.drain { slice in
        switch stream.writeSome(slice) {
        case .bytes(let count): return count == 0 ? nil : count
        case .wouldBlock: return 0
        case .failure: return nil
        }
      }
      if drained.failed { failed = true }
      let controlSpace = !failed && !closed
        && queue.canAccept(frameBytes: migrationNetworkControlCiphertextBytes)
      let finish = failed || (closed && queue.isEmpty)
      pthread_cond_broadcast(&condition)
      pthread_mutex_unlock(&mutex)

      if controlSpace, let spaceHandler { spaceHandler() }
      if drained.failed { _ = stream.close() }
      if finish { return }
      // A nonempty queue after a nonblocking drain means the peer's kernel
      // buffer is full. Wait outside the queue mutex so producers can still
      // use remaining bounded capacity; shutdown/readiness wakes this wait.
      if !drained.queueIsEmpty {
        _ = stream.wait(for: [.writable], timeoutMilliseconds: 20)
      }
    }
  }
}

private func migrationNetworkInputFailure(
  _ result: Result<Void, MigrationConfidentialEndpointError>
) -> MigrationNetworkInputFailure? {
  switch result {
  case .success: return nil
  case .failure(let error): return .endpoint(error)
  }
}

private final class MigrationNetworkSourceState: @unchecked Sendable {
  let output: MigrationNetworkOutputPump
  var endpoint: MigrationConfidentialSourceEndpoint
  let endpointLock = MigrationNetworkMutex()
  let statusLock = MigrationNetworkMutex()
  var inputEnded = false
  var inputFailure: MigrationNetworkInputFailure?
  var closed = false
  /// The positions control sequence whose terminal-record retransmission has
  /// already been queued on this connection. TVMC positions sequences are
  /// migration-epoch exact, so this is not transport history or a heuristic.
  var retransmittedAtPositionsSequence: UInt64?
  /// The terminal control record sequence already present when this TCP
  /// connection was constructed. Only that record may be retransmitted
  /// automatically from positions evidence: a terminal record first emitted
  /// on this same ordered connection is never uncertain until the connection
  /// itself fails, and retransmitting it after a stale positions record would
  /// be a duplicate the destination must reject.
  let terminalSequenceAtConnectionStart: UInt64?

  init(endpoint: MigrationConfidentialSourceEndpoint, output: MigrationNetworkOutputPump) {
    terminalSequenceAtConnectionStart =
      endpoint.endpoint.session.control.terminalRecord?.sequence
    self.endpoint = endpoint
    self.output = output
  }

  func status() -> MigrationNetworkConnectionStatus {
    statusLock.withLock {
      MigrationNetworkConnectionStatus(
        inputEnded: inputEnded, inputFailure: inputFailure,
        output: output.status, closed: closed)
    }
  }

  func finishInput(failure: MigrationNetworkInputFailure?) {
    statusLock.withLock {
      inputEnded = true
      inputFailure = failure
    }
  }

  func markClosed() {
    statusLock.withLock { closed = true }
  }

  /// Queue the one uncertain terminal control record after positions prove
  /// it has not arrived. The endpoint owns whether such a record exists;
  /// this method owns only the connection-local fact that it has not already
  /// been emitted for this positions sequence.
  private func emitRetransmissionLocked() -> Bool {
    guard let positions = endpoint.endpoint.session.control.lastPositions,
      retransmittedAtPositionsSequence != positions.sequence,
      let terminal = endpoint.endpoint.session.control.terminalRecord,
      let terminalSequenceAtConnectionStart,
      terminal.sequence == terminalSequenceAtConnectionStart
    else { return true }
    var replacement = endpoint
    guard let envelope = replacement.retransmission() else { return true }
    guard output.acceptControlFrame(
      envelope.ciphertext, commitEndpointMutation: { endpoint = replacement })
    else { return false }
    retransmittedAtPositionsSequence = positions.sequence
    return true
  }

  func emitRetransmissionIfNeeded() -> Bool {
    endpointLock.withLock { emitRetransmissionLocked() }
  }

  /// Space-opened edge form. The writer is outside the output queue mutex
  /// here and endpoint critical sections never wait for the writer, so taking
  /// the endpoint lock cannot invert the lock order. Waiting is required: a
  /// missed edge is not guaranteed to recur once the queue drains empty.
  func emitRetransmissionOnSpaceOpened() -> Bool {
    endpointLock.withLock { emitRetransmissionLocked() }
  }
}

private final class MigrationNetworkDestinationState: @unchecked Sendable {
  typealias MemoryWriter = @Sendable (UInt64, [UInt8]) -> Bool
  typealias StateApplier = @Sendable (MigrationStateFrameContent) -> Bool
  typealias StorageWriter = @Sendable (MigrationStorageObject, UInt64, [UInt8]) -> Bool
  typealias StorageZeroer = @Sendable (MigrationStorageObject, UInt64, UInt64) -> Bool

  let output: MigrationNetworkOutputPump
  var endpoint: MigrationConfidentialDestinationEndpoint
  let writeMemory: MemoryWriter
  let applyState: StateApplier
  let writeStorage: StorageWriter
  let zeroStorage: StorageZeroer
  let endpointLock = MigrationNetworkMutex()
  let statusLock = MigrationNetworkMutex()
  var inputEnded = false
  var inputFailure: MigrationNetworkInputFailure?
  var closed = false
  /// Whether prepared has been queued on this connection. Reconnection, not
  /// repeated input on one connection, is what permits the control plane's
  /// deliberate prepared re-emission.
  var preparedQueued = false
  /// Whether the commit acknowledgement has entered this connection's output
  /// queue. The endpoint's historical bit cannot answer this after
  /// reconnection: an acknowledgement queued on a failed old connection is
  /// precisely the uncertain delivery a replacement must repair.
  var commitAcknowledgementQueued = false
  /// Authenticated recovery records owed before this connection's new
  /// positions record. Their migration-control sequences are epoch history;
  /// only their confidential transport ciphertext is new to this connection.
  var recoveryTransmissions: [MigrationControlEnvelope] = []
  var recoveryTransmissionIndex = 0
  /// Whether this connection's own connect positions record entered output.
  /// It must follow the whole recovery prefix, otherwise the source would see
  /// a sequence gap before the records that explain it.
  var initialPositionsQueued = false

  init(
    endpoint: MigrationConfidentialDestinationEndpoint,
    output: MigrationNetworkOutputPump,
    writeMemory: @escaping MemoryWriter,
    applyState: @escaping StateApplier,
    writeStorage: @escaping StorageWriter,
    zeroStorage: @escaping StorageZeroer
  ) {
    self.endpoint = endpoint
    self.output = output
    self.writeMemory = writeMemory
    self.applyState = applyState
    self.writeStorage = writeStorage
    self.zeroStorage = zeroStorage
  }

  func status() -> MigrationNetworkConnectionStatus {
    statusLock.withLock {
      MigrationNetworkConnectionStatus(
        inputEnded: inputEnded, inputFailure: inputFailure,
        output: output.status, closed: closed)
    }
  }

  func finishInput(failure: MigrationNetworkInputFailure?) {
    statusLock.withLock {
      inputEnded = true
      inputFailure = failure
    }
  }

  func markClosed() {
    statusLock.withLock { closed = true }
  }

  /// Queue prepared when the migration transfer itself has become prepared.
  /// `makePrepared` is exactly-once in the control plane; retrying after
  /// output pressure is therefore safe, while a partial machine can never
  /// produce the record here.
  private func emitPreparedLocked() -> Bool {
    guard !preparedQueued, endpoint.endpoint.session.transfer.phase == .prepared
    else { return true }
    var replacement = endpoint
    guard let envelope = replacement.makePrepared() else { return true }
    guard output.acceptControlFrame(
      envelope.ciphertext, commitEndpointMutation: { endpoint = replacement })
    else { return false }
    preparedQueued = true
    return true
  }

  func emitPreparedAfterAutomaticPrefix() -> Bool {
    endpointLock.withLock {
      guard automaticControlPrefixCompleteLocked() else { return false }
      return emitPreparedLocked()
    }
  }

  /// Whether the recovery prefix and connect positions are already in output
  /// order. Explicit control emission before then would skip migration-control
  /// sequences even though its TCP bytes would be correctly ordered.
  func automaticControlPrefixCompleteLocked() -> Bool {
    recoveryTransmissionIndex == recoveryTransmissions.count && initialPositionsQueued
  }

  /// Emit the automatic control prefix in migration order: every uncertain
  /// old-connection record, then this connection's positions record, then a
  /// prepared fact that already exists. False means bounded output could not
  /// accept the next whole record yet (or the confidential sequence space is
  /// exhausted); the writer's space-opened edge retries without altering any
  /// migration position.
  private func emitAutomaticControlLocked() -> Bool {
    while recoveryTransmissionIndex < recoveryTransmissions.count {
      let plaintext = recoveryTransmissions[recoveryTransmissionIndex]
      var replacement = endpoint
      guard let envelope = replacement.protectTransmittedControl(plaintext)
      else { return false }
      guard output.acceptControlFrame(
        envelope.ciphertext, commitEndpointMutation: { endpoint = replacement })
      else { return false }
      switch plaintext.record.kind {
      case .prepared: preparedQueued = true
      case .commitAcknowledged: commitAcknowledgementQueued = true
      case .positions, .commit, .abandoned, .aborted: break
      }
      recoveryTransmissionIndex += 1
    }

    if !initialPositionsQueued {
      // Once abandonment is the terminal fact there is no connect frontier
      // left to advertise. The replayed abandonment itself is the complete
      // recovery obligation of the epoch.
      if endpoint.endpoint.session.control.phase == .abandoned {
        initialPositionsQueued = true
        return true
      }
      var replacement = endpoint
      guard let envelope = replacement.makePositions() else { return false }
      guard output.acceptControlFrame(
        envelope.ciphertext, commitEndpointMutation: { endpoint = replacement })
      else { return false }
      initialPositionsQueued = true
    }
    return emitPreparedLocked()
  }

  func emitAutomaticControlIfNeeded() -> Bool {
    endpointLock.withLock { emitAutomaticControlLocked() }
  }

  func automaticControlMadeProgress() -> Bool {
    endpointLock.withLock { recoveryTransmissionIndex > 0 || initialPositionsQueued }
  }

  func emitAutomaticControlOnSpaceOpened() -> Bool {
    // See the source connection's retransmission edge: this runs outside the
    // output mutex, and dropping a busy-edge retry could strand the recovery
    // prefix after the queue drains empty.
    endpointLock.withLock { emitAutomaticControlLocked() }
  }
}

private func migrationNetworkSourceReader(_ state: MigrationNetworkSourceState) {
  while true {
    switch state.output.stream.readSome(maximum: 65536) {
    case .bytes(let chunk):
      let accepted = state.endpointLock.withLock {
        state.endpoint.acceptDestinationBytes(chunk)
      }
      switch accepted {
      case .success:
        if !state.emitRetransmissionIfNeeded() { continue }
      case .failure(let error):
        state.finishInput(failure: .endpoint(error))
        return
      }
    case .end:
      let finished = state.endpointLock.withLock { state.endpoint.finishInput() }
      state.finishInput(failure: migrationNetworkInputFailure(finished))
      return
    case .wouldBlock:
      _ = state.output.stream.wait(for: .readable, timeoutMilliseconds: 20)
    case .failure:
      state.finishInput(failure: .network)
      return
    }
  }
}

private func migrationNetworkDestinationReader(_ state: MigrationNetworkDestinationState) {
  while true {
    switch state.output.stream.readSome(maximum: 65536) {
    case .bytes(let chunk):
      let accepted = state.endpointLock.withLock {
        state.endpoint.acceptSourceBytes(
          chunk,
          write: state.writeMemory,
          apply: state.applyState,
          writeStorage: state.writeStorage,
          zeroStorage: state.zeroStorage)
      }
      switch accepted {
      case .success:
        if !state.emitPreparedAfterAutomaticPrefix() { continue }
      case .failure(let error):
        state.finishInput(failure: .endpoint(error))
        return
      }
    case .end:
      let finished = state.endpointLock.withLock { state.endpoint.finishInput() }
      state.finishInput(failure: migrationNetworkInputFailure(finished))
      return
    case .wouldBlock:
      _ = state.output.stream.wait(for: .readable, timeoutMilliseconds: 20)
    case .failure:
      state.finishInput(failure: .network)
      return
    }
  }
}

/// A source migration endpoint carried by one TCP connection, with dedicated
/// input and output threads. Data-plane methods have their migration meanings;
/// their transport emission is the connection's bounded output queue rather
/// than a caller-assembled socket loop. Control methods return true only after
/// the complete encrypted control record is queued. They never report network
/// delivery as migration acceptance: retransmission remains controlled by the
/// destination's authenticated positions records.
public final class MigrationNetworkSourceConnection: @unchecked Sendable {
  private let state: MigrationNetworkSourceState
  private let reader: MigrationNetworkThread?
  private let writer: MigrationNetworkThread?
  private let closeLock = MigrationNetworkMutex()

  public init?(
    endpoint: MigrationConfidentialSourceEndpoint,
    stream: MigrationNetworkStream,
    outputCapacity: Int = migrationNetworkDefaultOutputCapacity
  ) {
    guard let output = MigrationNetworkOutputPump(stream: stream, capacity: outputCapacity)
    else { return nil }
    let state = MigrationNetworkSourceState(endpoint: endpoint, output: output)
    output.installSpaceHandler { [weak state] in
      guard let state else { return }
      _ = state.emitRetransmissionOnSpaceOpened()
    }
    let writer = MigrationNetworkThread { output.writerLoop() }
    guard let writer else {
      output.close()
      return nil
    }
    let reader = MigrationNetworkThread { migrationNetworkSourceReader(state) }
    guard let reader else {
      output.close()
      writer.join()
      return nil
    }
    self.state = state
    self.reader = reader
    self.writer = writer
  }

  deinit { close() }

  public var status: MigrationNetworkConnectionStatus { state.status() }

  /// Whether data emission is currently backed by this connection's exact
  /// replacement frontier. This is true on the first connection and becomes
  /// true on a replacement only after its initial positions record has been
  /// authenticated and reconciled. Migration orchestration must wait for this
  /// fact before retrying data emission refused by the frontier gate.
  public var dataEmissionHasCurrentFrontier: Bool {
    inspectEndpoint { $0.dataEmissionHasCurrentFrontier }
  }

  /// Read-only access to a copy of the confidential endpoint's value state.
  /// Mutations remain inside the connection; the copy is evidence for
  /// convergence policy, fencing decisions and diagnostics.
  public func inspectEndpoint<Result>(
    _ body: (MigrationConfidentialSourceEndpoint) -> Result
  ) -> Result {
    state.endpointLock.withLock { body(state.endpoint) }
  }

  public func beginPrecopy(
    read: (UInt64) -> [UInt8]?,
    cancellation: () -> Bool = { false }
  ) -> Bool {
    state.endpointLock.withLock {
      state.endpoint.beginPrecopy(read: read, cancellation: cancellation) { _, ciphertext in
        state.output.acceptFrame(ciphertext)
      }
    }
  }

  public func precopyPass(
    words: [UInt64],
    read: (UInt64) -> [UInt8]?,
    cancellation: () -> Bool = { false }
  ) -> Bool {
    state.endpointLock.withLock {
      state.endpoint.precopyPass(words: words, read: read, cancellation: cancellation) {
        _, ciphertext in
        state.output.acceptFrame(ciphertext)
      }
    }
  }


  /// Run the initial copy with connection-owned socket backpressure rather
  /// than caller retry polling. False remains exact: cancellation, close,
  /// output failure or a transfer refusal; no migration or TVMS sequence is
  /// consumed for an unaccepted frame. This synchronous shape is the one a
  /// machine migration lane uses after it has delegated network scheduling
  /// to the connection's writer thread.
  public func beginPrecopyBlocking(
    read: (UInt64) -> [UInt8]?,
    cancellation: () -> Bool = { false }
  ) -> Bool {
    state.endpointLock.withLock {
      state.endpoint.beginPrecopy(read: read, cancellation: cancellation) { _, ciphertext in
        state.output.acceptFrameWhenAvailable(ciphertext, cancellation: cancellation)
      }
    }
  }

  /// Run one iterative dirty pass with connection-owned socket backpressure.
  /// The transfer still treats the complete bitmap as one operation; an
  /// interrupted call can be retried or finished by the terminal copy from
  /// the exact migration positions, while every frame accepted here remains
  /// a valid independent migration record.
  public func precopyPassBlocking(
    words: [UInt64],
    read: (UInt64) -> [UInt8]?,
    cancellation: () -> Bool = { false }
  ) -> Bool {
    state.endpointLock.withLock {
      state.endpoint.precopyPass(words: words, read: read, cancellation: cancellation) {
        _, ciphertext in
        state.output.acceptFrameWhenAvailable(ciphertext, cancellation: cancellation)
      }
    }
  }

  /// Drive `controller`'s bounded dirty-generation policy over this threaded
  /// connection. The caller supplies the machine/backend dirty-log sampler
  /// and page reader; this method supplies exact transfer emission, bounded
  /// output backpressure and cancellation propagation. It performs no stop,
  /// storage, fencing or commit operation: a true result means only that the
  /// live precopy phase may now enter terminal stop-and-copy with the
  /// outcome's dirty generation.
  public func drivePrecopy(
    controller: inout MigrationPrecopyController,
    sampleDirty: ((UInt64, [UInt64]) -> Bool) -> Bool,
    read: @escaping (UInt64) -> [UInt8]?,
    cancellation: @escaping () -> Bool = { false },
    beforeInitialCopy: @escaping () -> Bool = { true }
  ) -> Result<MigrationPrecopyOutcome, MigrationPrecopyFailure> {
    controller.drive(
      sampleDirty: sampleDirty,
      beginPrecopy: { beginPrecopyBlocking(read: read, cancellation: cancellation) },
      dirtyPass: { words in
        precopyPassBlocking(words: words, read: read, cancellation: cancellation)
      },
      cancellation: cancellation,
      beforeInitialCopy: beforeInitialCopy)
  }

  public func stopAndCapture(
    cpusExited: Bool,
    dmaDrained: Bool,
    inputsFrozen: Bool,
    dirtyWords: [UInt64],
    irqTimerSaved: Bool,
    destinationMemoryDurable: Bool,
    readMemory: (UInt64) -> [UInt8]?,
    cpuState: (Int) -> [UInt8]?,
    deviceState: (Int) -> [UInt8]?,
    cancellation: () -> Bool = { false }
  ) -> Bool {
    state.endpointLock.withLock {
      state.endpoint.stopAndCapture(
        cpusExited: cpusExited,
        dmaDrained: dmaDrained,
        inputsFrozen: inputsFrozen,
        dirtyWords: dirtyWords,
        irqTimerSaved: irqTimerSaved,
        destinationMemoryDurable: destinationMemoryDurable,
        readMemory: readMemory,
        cpuState: cpuState,
        deviceState: deviceState,
        cancellation: cancellation,
        emitMemory: { _, ciphertext in state.output.acceptFrame(ciphertext) },
        emitState: { _, ciphertext in state.output.acceptFrame(ciphertext) })
    }
  }


  /// Run terminal stop-and-copy with connection-owned output backpressure.
  /// All machine stop and durability evidence is still supplied before this
  /// method starts; blocking here only waits for ciphertext capacity, never
  /// for guest or device progress. Cancellation remains a frame-boundary
  /// pre-effect answer and the transfer's stopped positions remain exact.
  public func stopAndCaptureBlocking(
    cpusExited: Bool,
    dmaDrained: Bool,
    inputsFrozen: Bool,
    dirtyWords: [UInt64],
    irqTimerSaved: Bool,
    destinationMemoryDurable: Bool,
    readMemory: (UInt64) -> [UInt8]?,
    cpuState: (Int) -> [UInt8]?,
    deviceState: (Int) -> [UInt8]?,
    cancellation: () -> Bool = { false }
  ) -> Bool {
    state.endpointLock.withLock {
      state.endpoint.stopAndCapture(
        cpusExited: cpusExited,
        dmaDrained: dmaDrained,
        inputsFrozen: inputsFrozen,
        dirtyWords: dirtyWords,
        irqTimerSaved: irqTimerSaved,
        destinationMemoryDurable: destinationMemoryDurable,
        readMemory: readMemory,
        cpuState: cpuState,
        deviceState: deviceState,
        cancellation: cancellation,
        emitMemory: { _, ciphertext in
          state.output.acceptFrameWhenAvailable(ciphertext, cancellation: cancellation)
        },
        emitState: { _, ciphertext in
          state.output.acceptFrameWhenAvailable(ciphertext, cancellation: cancellation)
        })
    }
  }

  public func emitStorage(
    extents: (MigrationStorageObject) -> [MigrationStorageExtent]?,
    read: (MigrationStorageObject, UInt64, Int) -> [UInt8]?,
    cancellation: () -> Bool = { false }
  ) -> Bool {
    state.endpointLock.withLock {
      state.endpoint.emitStorage(extents: extents, read: read, cancellation: cancellation) {
        _, ciphertext in
        state.output.acceptFrame(ciphertext)
      }
    }
  }

  /// Emit the storage stream with connection-owned output backpressure.
  /// Host extent/read failures remain definite storage failures; only socket
  /// capacity is waited for, and never while holding machine or file locks
  /// supplied by the caller's callbacks.
  public func emitStorageBlocking(
    extents: (MigrationStorageObject) -> [MigrationStorageExtent]?,
    read: (MigrationStorageObject, UInt64, Int) -> [UInt8]?,
    cancellation: () -> Bool = { false }
  ) -> Bool {
    state.endpointLock.withLock {
      state.endpoint.emitStorage(extents: extents, read: read, cancellation: cancellation) {
        _, ciphertext in
        state.output.acceptFrameWhenAvailable(ciphertext, cancellation: cancellation)
      }
    }
  }

  /// Commit ownership and queue the encrypted commit record atomically with
  /// that control-plane transition. False means neither happened.
  public func commit(sourceFenced: Bool, decisionDurable: Bool) -> Bool {
    state.endpointLock.withLock {
      var replacement = state.endpoint
      guard let envelope = replacement.commit(
        sourceFenced: sourceFenced, decisionDurable: decisionDurable)
      else { return false }
      return state.output.acceptControlFrame(envelope.ciphertext) {
        state.endpoint = replacement
      }
    }
  }

  /// Abort before commit and queue the encrypted abort record atomically.
  public func abort() -> Bool {
    state.endpointLock.withLock {
      var replacement = state.endpoint
      guard let envelope = replacement.abort() else { return false }
      return state.output.acceptControlFrame(envelope.ciphertext) {
        state.endpoint = replacement
      }
    }
  }

  /// Queue the uncertain terminal record named by the newest positions input.
  /// Automatic retransmission runs only for a terminal record that already
  /// existed when this connection was constructed: positions on the same
  /// reliable connection that first carries a terminal record are ordering
  /// evidence, never proof that the record was lost. This explicit form is
  /// for the host control plane's recovery policy after it replaces or
  /// revalidates a connection.
  public func retransmit() -> Bool {
    state.endpointLock.withLock {
      var replacement = state.endpoint
      guard let envelope = replacement.retransmission() else { return false }
      return state.output.acceptControlFrame(envelope.ciphertext) {
        state.endpoint = replacement
      }
    }
  }

  public func retire() -> Bool {
    state.endpointLock.withLock { state.endpoint.retire() }
  }

  /// Construct the next confidential connection for the same migration
  /// attempt on an already connected replacement TCP stream. Migration
  /// positions and ownership state carry over exactly; ciphertext still
  /// queued here does not, because replacement keys and sequence numbers make
  /// it meaningless. The caller decides when to close this old connection:
  /// that policy is fencing/recovery orchestration, not endpoint state.
  public func replacementConnection(
    transport secret: MigrationTransportSecret,
    stream: MigrationNetworkStream,
    outputCapacity: Int = migrationNetworkDefaultOutputCapacity
  ) -> MigrationNetworkSourceConnection? {
    state.endpointLock.withLock {
      guard let endpoint = state.endpoint.replacementConnection(transport: secret)
      else { return nil }
      return MigrationNetworkSourceConnection(
        endpoint: endpoint, stream: stream, outputCapacity: outputCapacity)
    }
  }

  /// Close the TCP connection and retire both threads. Recovery after an
  /// uncertain close belongs to replacement confidential connections and the
  /// migration positions protocol, never to reuse of this stream.
  public func close() {
    closeLock.withLock {
      state.output.close()
      reader?.join()
      writer?.join()
      state.markClosed()
    }
  }
}

/// A destination migration endpoint carried by one TCP connection. The
/// initial positions record is queued automatically before the initializer
/// returns, as the protocol requires on connect. Prepared is queued
/// automatically when incoming data makes the transfer prepared; if output
/// pressure delays it, the writer's space-opened edge retries it without
/// polling. Durability acknowledgement remains explicit because only the
/// host control plane knows when its commit decision is durable.
public final class MigrationNetworkDestinationConnection: @unchecked Sendable {
  private let state: MigrationNetworkDestinationState
  private let reader: MigrationNetworkThread?
  private let writer: MigrationNetworkThread?
  private let closeLock = MigrationNetworkMutex()

  public init?(
    endpoint: MigrationConfidentialDestinationEndpoint,
    stream: MigrationNetworkStream,
    writeMemory: @escaping @Sendable (UInt64, [UInt8]) -> Bool,
    applyState: @escaping @Sendable (MigrationStateFrameContent) -> Bool,
    writeStorage: @escaping @Sendable (MigrationStorageObject, UInt64, [UInt8]) -> Bool = { _, _, _ in false },
    zeroStorage: @escaping @Sendable (MigrationStorageObject, UInt64, UInt64) -> Bool = { _, _, _ in true },
    outputCapacity: Int = migrationNetworkDefaultOutputCapacity
  ) {
    guard let output = MigrationNetworkOutputPump(stream: stream, capacity: outputCapacity)
    else { return nil }
    guard let recoveryTransmissions = endpoint.reconnectionTransmissions()
    else {
      output.close()
      return nil
    }
    let state = MigrationNetworkDestinationState(
      endpoint: endpoint,
      output: output,
      writeMemory: writeMemory,
      applyState: applyState,
      writeStorage: writeStorage,
      zeroStorage: zeroStorage)
    state.recoveryTransmissions = recoveryTransmissions
    output.installSpaceHandler { [weak state] in
      guard let state else { return }
      _ = state.emitAutomaticControlOnSpaceOpened()
    }
    let writer = MigrationNetworkThread { output.writerLoop() }
    guard let writer else {
      output.close()
      return nil
    }
    let reader = MigrationNetworkThread { migrationNetworkDestinationReader(state) }
    guard let reader else {
      output.close()
      writer.join()
      return nil
    }
    self.state = state
    self.reader = reader
    self.writer = writer

    // The automatic control prefix is recovery history first and this
    // connection's positions record second. With no recovery history the
    // queue is empty at the positions emission, so failure there remains the
    // composition failure the protocol has always had. With recovery history
    // a false answer can be ordinary bounded-output pressure; the writer's
    // space-opened edge continues the exact prefix.
    let automaticControlStarted = state.emitAutomaticControlIfNeeded()
    if !automaticControlStarted, !state.automaticControlMadeProgress() {
      close()
      return nil
    }
  }

  /// Compose destination installation with the host-independent exact
  /// backing-object set. This spelling keeps object dispatch, exact byte-count
  /// identity, bounded whole-frame writes and zero coverage together rather
  /// than asking every embedder to reconstruct those rules as closures. Memory
  /// and stopped-state installation remain machine-specific because they must
  /// target the not-yet-run destination machine itself.
  public convenience init?(
    endpoint: MigrationConfidentialDestinationEndpoint,
    stream: MigrationNetworkStream,
    writeMemory: @escaping @Sendable (UInt64, [UInt8]) -> Bool,
    applyState: @escaping @Sendable (MigrationStateFrameContent) -> Bool,
    storage: MigrationStorageBackingSet,
    outputCapacity: Int = migrationNetworkDefaultOutputCapacity
  ) {
    self.init(
      endpoint: endpoint,
      stream: stream,
      writeMemory: writeMemory,
      applyState: applyState,
      writeStorage: { object, offset, bytes in
        storage.write(object: object, offset: offset, bytes: bytes)
      },
      zeroStorage: { object, offset, length in
        storage.zero(object: object, offset: offset, length: length)
      },
      outputCapacity: outputCapacity)
  }

  deinit { close() }

  public var status: MigrationNetworkConnectionStatus { state.status() }

  public func inspectEndpoint<Result>(
    _ body: (MigrationConfidentialDestinationEndpoint) -> Result
  ) -> Result {
    state.endpointLock.withLock { body(state.endpoint) }
  }

  /// Queue the exact migration positions frontier. The initializer performs
  /// this once automatically; callers use this explicit form when their
  /// reconnection policy requires a fresh frontier report.
  public func makePositions() -> Bool {
    state.endpointLock.withLock {
      guard state.automaticControlPrefixCompleteLocked() else { return false }
      var replacement = state.endpoint
      guard let envelope = replacement.makePositions() else { return false }
      return state.output.acceptControlFrame(envelope.ciphertext) {
        state.endpoint = replacement
      }
    }
  }

  /// Queue prepared if the transfer is prepared. Normally the input reader
  /// performs this automatically; explicit use is harmless because the
  /// control plane emits prepared exactly once.
  public func makePrepared() -> Bool {
    state.emitPreparedAfterAutomaticPrefix()
  }

  /// Whether the acknowledgement entered this connection's output queue.
  /// Migration-start composition uses this connection-local fact rather than
  /// the endpoint's historical emission bit, which may describe ciphertext
  /// lost with an old connection.
  var acknowledgementIsQueuedOnConnection: Bool {
    state.endpointLock.withLock { state.commitAcknowledgementQueued }
  }

  /// Queue acknowledgement of the commit decision after the host control
  /// plane has made that decision durable. On a replacement confidential
  /// connection the endpoint deliberately re-emits the same acknowledgement
  /// fact when necessary; delivery of the old connection's ciphertext is not
  /// knowable and is not evidence.
  public func makeCommitAcknowledged(decisionDurable: Bool) -> Bool {
    state.endpointLock.withLock {
      guard state.automaticControlPrefixCompleteLocked() else { return false }
      // Automatic replacement recovery may already have carried this exact
      // idempotent fact on this ordered connection. Once it is in this queue
      // there is no uncertainty a second copy could resolve: either the stream
      // delivers it or the stream fails and a replacement owns recovery.
      if state.commitAcknowledgementQueued { return true }
      var replacement = state.endpoint
      // If the endpoint already emitted the fact anywhere before this
      // connection accepted it, that ciphertext is not delivery evidence for
      // this authoritative stream. Re-emission is the same idempotent fact at
      // this stream's next exact control sequence.
      let mustReemit = replacement.endpoint.session.control.commitAcknowledgementSent
      let envelope = mustReemit
        ? replacement.makeCommitAcknowledgedAfterReconnection(decisionDurable: decisionDurable)
        : replacement.makeCommitAcknowledged(decisionDurable: decisionDurable)
      guard let envelope = envelope else { return false }
      let accepted = state.output.acceptControlFrame(envelope.ciphertext) {
        state.endpoint = replacement
      }
      if accepted { state.commitAcknowledgementQueued = true }
      return accepted
    }
  }

  /// Abandon before the prepared promise and queue the encrypted abandonment
  /// record atomically with that installation transition.
  public func abandon() -> Bool {
    state.endpointLock.withLock {
      guard state.automaticControlPrefixCompleteLocked() else { return false }
      var replacement = state.endpoint
      guard let envelope = replacement.abandon() else { return false }
      return state.output.acceptControlFrame(envelope.ciphertext) {
        state.endpoint = replacement
      }
    }
  }

  /// Construct the next confidential connection for the same migration
  /// attempt, carrying the same machine installation closures. Its initial
  /// positions record advertises the exact destination frontier under fresh
  /// connection keys; this connection's undrained ciphertext is not copied.
  public func replacementConnection(
    transport secret: MigrationTransportSecret,
    stream: MigrationNetworkStream,
    outputCapacity: Int = migrationNetworkDefaultOutputCapacity
  ) -> MigrationNetworkDestinationConnection? {
    state.endpointLock.withLock {
      guard let endpoint = state.endpoint.replacementConnection(transport: secret)
      else { return nil }
      return MigrationNetworkDestinationConnection(
        endpoint: endpoint,
        stream: stream,
        writeMemory: state.writeMemory,
        applyState: state.applyState,
        writeStorage: state.writeStorage,
        zeroStorage: state.zeroStorage,
        outputCapacity: outputCapacity)
    }
  }

  public func close() {
    closeLock.withLock {
      state.output.close()
      reader?.join()
      writer?.join()
      state.markClosed()
    }
  }
}

extension MigrationDestinationMachine {
  /// Compose a network destination connection that installs directly into
  /// this not-yet-running machine. Memory frames go to the machine's exact
  /// contiguous RAM image, CPU records are retained until vCPU creation,
  /// device records are installed in their quiescent models, and storage
  /// frames are dispatched only to backing objects whose whole identity is
  /// in the admitted plan. Composition is refused unless the endpoint's
  /// admitted memory shape, CPU count, required-device mask and storage plan
  /// are exactly this machine's. The migration endpoint remains the sole owner of
  /// stream ordering, positions and commit; this composition supplies only
  /// the machine effects those ordered frames name.
  public func makeConnection(
    endpoint: MigrationConfidentialDestinationEndpoint,
    stream: MigrationNetworkStream,
    outputCapacity: Int = migrationNetworkDefaultOutputCapacity
  ) -> MigrationNetworkDestinationConnection? {
    let transfer = endpoint.endpoint.session.transfer
    guard transfer.memoryBytes == shape.memoryBytes,
      transfer.pageShift == shape.pageShift,
      transfer.cpuCount == shape.cpuCount,
      transfer.requiredDevices == shape.requiredDevices,
      (transfer.storage?.plan ?? .empty) == storagePlan
    else { return nil }
    return MigrationNetworkDestinationConnection(
      endpoint: endpoint,
      stream: stream,
      writeMemory: { [self] offset, bytes in writeMemory(offset, bytes) },
      applyState: { [self] content in applyState(content) },
      writeStorage: { [self] object, offset, bytes in
        writeStorage(object: object, offset: offset, bytes: bytes)
      },
      zeroStorage: { [self] object, offset, length in
        zeroStorage(object: object, offset: offset, length: length)
      },
      outputCapacity: outputCapacity)
  }
}
