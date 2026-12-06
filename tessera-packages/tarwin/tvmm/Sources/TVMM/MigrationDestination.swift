// §24.4 live-migration destination composition. This type joins the memory
// and stopped-state receivers into the ownership lifecycle of the machine
// being built: nothing it accepts is executed before commit, abandonment is
// possible exactly until ownership moves, and every position it exposes is
// the retransmission frontier a reconnected source resumes from. It does not
// authenticate frames or hold the host-to-host channel; the transport owns
// both. Cross-stream arrival order is not a correctness relation (VM-076),
// so memory, stopped-state and explicitly planned storage frames are accepted
// independently and only completion of every stream makes the machine prepared.

/// The destination-side ownership phase of one live migration. `receiving`
/// covers every partial state; `prepared` means every required stream finished
/// and the complete stopped machine is installed, never yet executed; `committed`
/// means the source is fenced, the decision is durable and this machine is
/// the sole owner, free to run; `abandoned` is terminal and the installed
/// state must be discarded without ever running.
public enum MigrationDestinationPhase: Sendable {
  case receiving, prepared, committed, abandoned
}

public struct MigrationDestinationTransfer: Sendable {
  public let epoch: UInt64
  public let memoryBytes: UInt64
  public let pageShift: UInt8
  public let cpuCount: Int
  public let requiredDevices: UInt64

  public private(set) var memory: MigrationMemoryReceiver
  public private(set) var state: MigrationStateReceiver
  /// The explicit non-RAM backing receiver, nil only for a machine shape with
  /// no local disks or persistent memory to transfer. When present, machine
  /// preparation is impossible before this stream's finish record.
  public private(set) var storage: MigrationStorageReceiver?
  public private(set) var phase: MigrationDestinationPhase = .receiving

  /// The machine shape is fixed once, here, and both receivers are bound to
  /// it: a frame for another memory shape, CPU count, device mask or epoch
  /// can never be accepted into this machine, however it arrives.
  public init?(
    epoch: UInt64,
    memoryBytes: UInt64,
    pageShift: UInt8,
    cpuCount: Int,
    requiredDevices: UInt64,
    storagePlan: MigrationStoragePlan? = nil
  ) {
    guard let memory = MigrationMemoryReceiver(
      epoch: epoch, memoryBytes: memoryBytes, pageShift: pageShift),
      let state = MigrationStateReceiver(
        epoch: epoch, cpuCount: cpuCount, requiredDevices: requiredDevices)
    else { return nil }
    var storage: MigrationStorageReceiver?
    if let storagePlan {
      storage = MigrationStorageReceiver(epoch: epoch, plan: storagePlan)
      guard storage != nil else { return nil }
    }
    self.epoch = epoch
    self.memoryBytes = memoryBytes
    self.pageShift = pageShift
    self.cpuCount = cpuCount
    self.requiredDevices = requiredDevices
    self.memory = memory
    self.state = state
    self.storage = storage
  }

  /// The memory-stream retransmission position: the sequence a resumed
  /// source's next memory frame must carry.
  public var memoryNextSequence: UInt64 { memory.nextSequence }
  /// The state-stream retransmission frontier, for
  /// `emitMigrationStateFramesResuming` after a reconnect.
  public var stateObjectCount: Int { state.acceptedObjectCount }
  public var stateNextSequence: UInt64 { state.nextSequence }
  /// The storage stream's exact frontier when this machine carries non-RAM
  /// backing objects. It is the small reconnection evidence from which the
  /// source resumes object and byte position without scanning transfer history.
  public var storagePosition: MigrationStoragePosition? { storage?.position }

  private mutating func advance() {
    if phase == .receiving, memory.finished, state.finished, storage?.finished ?? true {
      phase = .prepared
    }
  }

  /// Accept one canonical memory frame. The write closure owns placement
  /// into the destination machine's memory; a false answer is definite —
  /// the frame was not applied and the position did not move — so the
  /// source's retransmission frontier stays exact. Frames are refused
  /// outside the receiving phase: after commit or abandonment no further
  /// memory record of this epoch exists.
  public mutating func acceptMemoryFrame(
    _ frame: MigrationFrame, write: (UInt64, [UInt8]) -> Bool
  ) -> Bool {
    guard phase == .receiving else { return false }
    guard memory.accept(frame, write: write) else { return false }
    advance()
    return true
  }

  /// Accept one canonical stopped-state frame. The apply closure owns
  /// validation and installation of the opaque payload into the stopped
  /// vCPU or device it belongs to; a false answer leaves the object
  /// unapplied and the frontier unmoved. CPU order, device order and the
  /// finish rule are the receiver's canonical-order enforcement.
  public mutating func acceptStateFrame(
    _ frame: MigrationStateFrame, apply: (MigrationStateFrameContent) -> Bool
  ) -> Bool {
    guard phase == .receiving else { return false }
    guard state.accept(frame, apply: apply) else { return false }
    advance()
    return true
  }

  /// Accept one canonical storage frame. The backing writer and zero-cover
  /// closure own placement in the destination object; either false answer is
  /// definite non-acceptance, so the receiver frontier remains the exact frame
  /// a reconnected source must emit again. Storage frames are refused outside
  /// the receiving phase even when their bytes are otherwise canonical.
  public mutating func acceptStorageFrame(
    _ frame: MigrationStorageFrame,
    write: (MigrationStorageObject, UInt64, [UInt8]) -> Bool,
    zero: (MigrationStorageObject, UInt64, UInt64) -> Bool = { _, _, _ in true }
  ) -> Bool {
    guard phase == .receiving, var receiver = storage else { return false }
    guard receiver.accept(frame, write: write, zero: zero) else {
      storage = receiver
      return false
    }
    storage = receiver
    advance()
    return true
  }

  /// Accept one authenticated memory envelope. Authentication and canonical
  /// validation complete before the ownership phase is consulted, and no
  /// unauthenticated or transplanted byte reaches the machine. A terminal
  /// phase rejects as `receiverRejected`: like receiver backpressure it is
  /// definite and consumes nothing.
  public mutating func acceptMemoryEnvelope(
    key: MigrationAuthenticationKey,
    bytes: [UInt8],
    write: (UInt64, [UInt8]) -> Bool
  ) -> Result<Int, MigrationAuthenticatedTransportError> {
    switch openAuthenticatedMigrationMemoryFrame(key: key, bytes: bytes) {
    case .failure(let error):
      return .failure(.envelope(error))
    case .success(let decoded):
      guard acceptMemoryFrame(decoded.frame, write: write) else {
        return .failure(.receiverRejected)
      }
      return .success(decoded.consumed)
    }
  }

  /// Accept one authenticated stopped-state envelope, with the same
  /// authentication-before-ownership rule as the memory intake.
  public mutating func acceptStateEnvelope(
    key: MigrationAuthenticationKey,
    bytes: [UInt8],
    apply: (MigrationStateFrameContent) -> Bool
  ) -> Result<Int, MigrationAuthenticatedTransportError> {
    switch openAuthenticatedMigrationStateFrame(key: key, bytes: bytes) {
    case .failure(let error):
      return .failure(.envelope(error))
    case .success(let decoded):
      guard acceptStateFrame(decoded.frame, apply: apply) else {
        return .failure(.receiverRejected)
      }
      return .success(decoded.consumed)
    }
  }

  /// Accept one authenticated storage envelope. TVMA authentication and the
  /// canonical storage-frame parse complete before either the ownership phase
  /// or backing writer is consulted; unauthenticated bytes never become disk
  /// or persistent-memory contents.
  public mutating func acceptStorageEnvelope(
    key: MigrationAuthenticationKey,
    bytes: [UInt8],
    write: (MigrationStorageObject, UInt64, [UInt8]) -> Bool,
    zero: (MigrationStorageObject, UInt64, UInt64) -> Bool = { _, _, _ in true }
  ) -> Result<Int, MigrationAuthenticatedTransportError> {
    switch openExactAuthenticatedMigrationStorageFrame(key: key, bytes: bytes) {
    case .failure(let error):
      return .failure(.envelope(error))
    case .success(let frame):
      guard acceptStorageFrame(frame, write: write, zero: zero) else {
        return .failure(.receiverRejected)
      }
      // The exact envelope is one frame, so consumed input is the envelope's
      // whole byte count rather than the inner frame's shorter payload size.
      return .success(bytes.count)
    }
  }

  /// Become the machine's sole owner. Commit is the atomic ownership move:
  /// it requires the complete prepared machine, proof the source is fenced
  /// and a durable commit decision, and after it no abandonment exists —
  /// a lost acknowledgement afterwards is not an abort. Only now may the
  /// machine execute.
  public mutating func commit(sourceFenced: Bool, decisionDurable: Bool) -> Bool {
    guard phase == .prepared, sourceFenced, decisionDurable else { return false }
    phase = .committed
    return true
  }

  /// Abandon the migration while abandonment cannot split ownership. Until
  /// commit the source still owns the running machine, so discarding the
  /// partial or prepared installation loses nothing. The phase is terminal:
  /// positions never move again and the installed state is never run, so a
  /// retried migration takes a fresh epoch rather than reusing this one.
  public mutating func abandon() -> Bool {
    guard phase == .receiving || phase == .prepared else { return false }
    phase = .abandoned
    return true
  }
}
