// §24.4 live-migration source composition. This type joins the memory and
// stopped-state emitters to Checkpoint's ownership machine. It deliberately
// does not authenticate frames or open a host-to-host channel: the transport
// owns both. Every callback is definite — false means the frame whose emission
// was interrupted was not accepted — so the sequence and object positions held
// here remain the only retransmission positions.

/// The source half of one live migration. Memory is precopied while the
/// guest runs, dirty passes are driven by the embedder's convergence policy,
/// and the terminal stop-and-copy round is followed by the stopped vCPU and
/// device records. A transport failure does not corrupt the transfer: frames
/// already accepted remain valid independent records, positions advance only
/// for them, and the operation can be retried. Dirty bitmaps supplied after a
/// failure must remain cumulative since the last successful pass; clearing
/// them then can lose a page that was never copied.
public struct MigrationSourceTransfer: Sendable {
  public let epoch: UInt64
  public let memoryBytes: UInt64
  public let pageShift: UInt8
  public let pageCount: UInt64
  public let cpuCount: Int
  public let requiredDevices: UInt64

  public private(set) var checkpoint: Checkpoint
  public private(set) var memorySequence: UInt64 = 0
  public private(set) var stateSequence: UInt64 = 0
  /// Accepted state objects in canonical order, including finish once accepted.
  public private(set) var stateObjectCount = 0
  public private(set) var initialMemoryCopied = false
  /// Contiguous initial-image pages whose memory frames were accepted.
  public private(set) var initialMemoryCopiedPages: UInt64 = 0
  public private(set) var memoryFinished = false
  public private(set) var precopyPasses: UInt64 = 0
  /// Cancellation is terminal for this transfer, not a pause: once it is
  /// observed no further migration frame may be emitted, because a caller
  /// that asked for cancellation must never find the transfer continued
  /// underneath it. Frames already accepted remain valid records and their
  /// positions exact; `abort` remains the only ownership resolution. After
  /// commit cancellation no longer exists.
  public private(set) var cancelled = false

  public init?(
    epoch: UInt64,
    memoryBytes: UInt64,
    pageShift: UInt8,
    cpuCount: Int,
    requiredDevices: UInt64
  ) {
    guard pageShift == 12 || pageShift == 14,
      memoryBytes != 0, memoryBytes & ((UInt64(1) << UInt64(pageShift)) - 1) == 0,
      cpuCount > 0, cpuCount <= 512
    else { return nil }
    self.epoch = epoch
    self.memoryBytes = memoryBytes
    self.pageShift = pageShift
    pageCount = memoryBytes >> UInt64(pageShift)
    self.cpuCount = cpuCount
    self.requiredDevices = requiredDevices
    checkpoint = Checkpoint(
      epoch: epoch, requiredDevices: requiredDevices, requiredCpus: UInt64(cpuCount))
  }

  /// Start the transfer and emit the complete initial memory image. The guest
  /// is still running; this is not the terminal memory image and no finish
  /// frame is emitted. If emission is interrupted, already accepted frames
  /// remain counted and a retry resumes at the first uncopied page with the
  /// receiver's next sequence. Initial-image frames are contiguous and in page
  /// order, so the accepted frame frontier is an exact page frontier.
  /// `cancellation` is consulted before the transfer starts and before every
  /// frame is accepted; observing it leaves every already accepted position
  /// exact and makes this transfer emit nothing further.
  public mutating func beginPrecopy(
    read: (UInt64) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emit: (MigrationFrame, [UInt8]) -> Bool
  ) -> Bool {
    guard !cancelled else { return false }
    let phaseCanBegin = checkpoint.phase == .running
      || (checkpoint.phase == .precopy && !initialMemoryCopied)
    let remainingPages = pageCount - initialMemoryCopiedPages
    guard phaseCanBegin, remainingPages != 0 else { return false }
    guard !cancellation() else {
      cancelled = true
      return false
    }
    var cancelHit = false
    defer { if cancelHit { cancelled = true } }
    if checkpoint.phase == .running {
      guard checkpoint.start(epoch) else { return false }
    }
    var accepted: UInt64 = 0
    var acceptedPages: UInt64 = 0
    let emitted = emitMigrationMemoryFrames(
      epoch: epoch,
      firstSequence: memorySequence,
      firstPage: initialMemoryCopiedPages,
      pageCount: remainingPages,
      pageShift: pageShift,
      read: read
    ) { frame, wire in
      if !cancelHit, cancellation() { cancelHit = true }
      guard !cancelHit, emit(frame, wire) else { return false }
      accepted += 1
      if case .memory(let run, _) = frame.content {
        acceptedPages += UInt64(run.pageCount)
      }
      return true
    }
    memorySequence += accepted
    initialMemoryCopiedPages += acceptedPages
    guard emitted else { return false }
    initialMemoryCopied = initialMemoryCopiedPages == pageCount
    return initialMemoryCopied
  }

  /// Emit one iterative dirty-memory pass. The bitmap belongs to the caller's
  /// dirty log generation and must have exactly this memory's shape. A pass
  /// counts only when its whole bitmap was emitted; frames of an interrupted
  /// pass still advance the memory sequence because they are valid independent
  /// copies, and the next bitmap must remain cumulative. Cancellation has the
  /// same terminal emission rule as the initial copy.
  public mutating func precopyPass(
    words: [UInt64],
    read: (UInt64) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emit: (MigrationFrame, [UInt8]) -> Bool
  ) -> Bool {
    guard !cancelled else { return false }
    guard checkpoint.phase == .precopy, initialMemoryCopied, !memoryFinished else { return false }
    guard !cancellation() else {
      cancelled = true
      return false
    }
    var cancelHit = false
    defer { if cancelHit { cancelled = true } }
    var accepted: UInt64 = 0
    let emitted = emitMigrationDirtyFrames(
      epoch: epoch,
      firstSequence: memorySequence,
      words: words,
      firstPage: 0,
      pageCount: pageCount,
      pageShift: pageShift,
      read: read
    ) { frame, wire in
      if !cancelHit, cancellation() { cancelHit = true }
      guard !cancelHit, emit(frame, wire) else { return false }
      accepted += 1
      return true
    }
    memorySequence += accepted
    guard emitted else { return false }
    precopyPasses += 1
    return true
  }

  private mutating func finishMemory(
    emit: (MigrationFrame, [UInt8]) -> Bool
  ) -> Bool {
    guard !memoryFinished else { return true }
    let frame = MigrationFrame(
      epoch: epoch, sequence: memorySequence, pageShift: pageShift, content: .finish)
    guard let wire = encodeMigrationFrame(frame), emit(frame, wire) else { return false }
    memorySequence += 1
    memoryFinished = true
    return true
  }

  /// Stop the machine, copy the final dirty bitmap, terminate memory, and emit
  /// every stopped CPU/device record. The machine-side stop evidence is the
  /// caller's; this operation enters Checkpoint's stopped phase before copying
  /// and remains there if transport fails, so a retry never asks the machine to
  /// stop again. `irqTimerSaved` is the hypervisor-side in-kernel device state
  /// evidence and `destinationMemoryDurable` is the destination's durable-memory
  /// evidence; both are required before Checkpoint can call the capture whole.
  ///
  /// A retry after a partial state emission resumes at the exact unaccepted
  /// object. A retry after a partial dirty copy must pass a bitmap cumulative
  /// since the last successful pass; duplication of a page is safe, omission is
  /// not. Once memory finish has been accepted no further memory frame exists.
  ///
  /// `cancellation` is consulted before the stopped transition, before every
  /// memory or state frame is accepted, and again before capture is sealed.
  /// Observing it is terminal for emission but does not move ownership: the
  /// machine-side stopped evidence remains the caller's, positions already
  /// accepted stay exact, and `abort` is required to resolve the transfer.
  public mutating func stopAndCapture(
    cpusExited: Bool,
    dmaDrained: Bool,
    inputsFrozen: Bool,
    dirtyWords: [UInt64],
    irqTimerSaved: Bool,
    destinationMemoryDurable: Bool,
    readMemory: (UInt64) -> [UInt8]?,
    cpuState: (Int) -> [UInt8]?,
    deviceState: (Int) -> [UInt8]?,
    cancellation: () -> Bool = { false },
    emitMemory: (MigrationFrame, [UInt8]) -> Bool,
    emitState: (MigrationStateFrame, [UInt8]) -> Bool
  ) -> Bool {
    guard !cancelled, initialMemoryCopied else { return false }
    guard checkpoint.phase == .precopy || checkpoint.phase == .stopped else { return false }
    if checkpoint.phase == .precopy {
      guard cpusExited, dmaDrained, inputsFrozen else { return false }
    }
    guard !cancellation() else {
      cancelled = true
      return false
    }
    var memoryCancelHit = false
    var stateCancelHit = false
    defer {
      if memoryCancelHit || stateCancelHit { cancelled = true }
    }
    let emittingMemory = { (frame: MigrationFrame, wire: [UInt8]) in
      if !memoryCancelHit, cancellation() { memoryCancelHit = true }
      guard !memoryCancelHit else { return false }
      return emitMemory(frame, wire)
    }
    let emittingState = { (frame: MigrationStateFrame, wire: [UInt8]) in
      if !stateCancelHit, cancellation() { stateCancelHit = true }
      guard !stateCancelHit else { return false }
      return emitState(frame, wire)
    }
    if checkpoint.phase == .precopy {
      guard checkpoint.stopped(cpusExited, dmaDrained, inputsFrozen) else { return false }
    }

    if !memoryFinished {
      var acceptedMemory: UInt64 = 0
      let dirtyEmitted = emitMigrationDirtyFrames(
        epoch: epoch,
        firstSequence: memorySequence,
        words: dirtyWords,
        firstPage: 0,
        pageCount: pageCount,
        pageShift: pageShift,
        read: readMemory
      ) { frame, wire in
        guard emittingMemory(frame, wire) else { return false }
        acceptedMemory += 1
        return true
      }
      memorySequence += acceptedMemory
      guard dirtyEmitted, finishMemory(emit: emittingMemory) else { return false }
    }

    var staged = checkpoint
    var nextStateSequence = stateSequence
    var acceptedObjects = 0
    let stateEmitted = emitMigrationStateFramesResuming(
      epoch: epoch,
      firstSequence: stateSequence,
      firstObject: stateObjectCount,
      cpuCount: cpuCount,
      requiredDevices: requiredDevices,
      cpuState: cpuState,
      deviceState: deviceState
    ) { frame, wire in
      var recorded = staged
      switch frame.content {
      case .cpu(let index, _):
        guard recorded.cpuSaved(UInt64(index)) else { return false }
      case .device(let index, _):
        guard recorded.devicesSaved(UInt64(1) << UInt64(index)) else { return false }
      case .finish:
        break
      }
      guard emittingState(frame, wire) else { return false }
      staged = recorded
      acceptedObjects += 1
      nextStateSequence = frame.sequence + 1
      return true
    }
    stateSequence = nextStateSequence
    stateObjectCount += acceptedObjects
    checkpoint = staged
    guard stateEmitted else { return false }
    guard !cancelled, !cancellation() else {
      cancelled = true
      return false
    }

    return checkpoint.seal(
      true, irqTimerSaved, destinationMemoryDurable)
  }

  /// The destination has verified the complete captured machine and is ready
  /// to become its owner. This is Checkpoint's prepared transition, nothing
  /// more; transport authentication and the control message that carries the
  /// verification belong to the host-to-host channel.
  public mutating func prepare(destinationVerified: Bool) -> Bool {
    guard !cancelled else { return false }
    return checkpoint.prepared(epoch, destinationVerified)
  }

  /// Commit ownership only after the source is fenced and the commit decision
  /// is durable. A lost acknowledgement after this point is not an abort.
  public mutating func commit(sourceFenced: Bool, decisionDurable: Bool) -> Bool {
    guard !cancelled else { return false }
    return checkpoint.commit(sourceFenced, decisionDurable)
  }

  public mutating func retire() -> Bool {
    checkpoint.retired(epoch)
  }

  /// Abandon the transfer while abandonment can still not split ownership.
  public mutating func abort() -> Bool {
    checkpoint.abort()
  }
}
