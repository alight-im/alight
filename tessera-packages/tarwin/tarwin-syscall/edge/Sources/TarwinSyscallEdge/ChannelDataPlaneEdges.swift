import TarwinSyscallExact

/// Exact mutable-evidence edges of the channel data plane after EX-271's
/// fixed wire shape: `Channel.write` and `Channel.read`. These plans compose
/// the validated operand facts with object evidence a direct trap issuer can
/// observe: the section 9.3.2 capability order against user-memory access,
/// the re-resolution close race, transfer-handle batch atomicity, bounded
/// queue backpressure, close-state precedence, head-message capacity refusal
/// and receiver table room. Copy-on-write eligibility is an implementation
/// transfer decision rather than a different wire shape, and the circular
/// buffer layout, handle-table internals and signal delivery mechanics
/// remain production-kernel evidence.

/// What one resolution of the data-plane channel end proved, in the exact
/// order of section 9.3.2: publication first, then Channel type, then the
/// operation's right. The same evidence type serves the preflight and the
/// locked re-resolution because a close or replace between them is exactly
/// the race the double resolution exists to answer.
public enum ChannelDataEndEvidence: Equatable, Sendable {
  case missing
  case wrongType
  case lackingRights
  case present
}

/// What the immutable capture of the write's user input produced. Names are
/// captured before payload bytes; a names fault is InvalidArgument with no
/// further evidence consumed, while a payload fault is detected only after
/// the capability chain and transfer batch have been re-proven under the
/// pair and table locks.
public enum ChannelWriteCaptureEvidence: Equatable, Sendable {
  case captured
  case namesFaulted
  case payloadFaulted
}

/// The close and occupancy state of the exact incoming queue a write
/// targets. Either direction being closed is one peer-closed fact; the
/// queue's message-count and byte-occupancy caps are one bounded-fullness
/// fact. The oracle does not separate sender from receiver closure because
/// the transport answers both with the same PeerClosed before any occupancy
/// evidence.
public enum ChannelWriteQueueEvidence: Equatable, Sendable {
  /// The peer direction is closed in either direction. Nothing is consumed.
  case peerClosed
  /// The bounded queue cannot hold the message: its message slots are full
  /// or its byte occupancy cannot take the payload. Nothing is consumed.
  case full
  /// The queue can take the whole message.
  case writable
}

/// What one transferred handle name proved inside the exact batch. Every
/// name is validated before any move: the batch is whole or nothing, so one
/// absent or non-transferable name means no handle in the list leaves the
/// writer's table. Duplicates are part of the same move validation rather
/// than a separate lattice.
public enum ChannelTransferHandleEvidence: Equatable, Sendable {
  case transferable
  case missing
  case notTransferable
}

/// The ownership edge a `Channel.write` reached toward its transferred
/// handles. Section 16.1 moves the handles, with their rights, out of the
/// sender's table, and the transport's batch is all-or-nothing: a batch
/// that validates moves as a whole whether or not the write can enqueue,
/// and moved handles are destroyed when the write fails. A failure that
/// occurs before the batch is proven never consumes any handle, and a
/// failure of one name never consumes the others. An empty batch makes the
/// destruction edge vacuous rather than absent.
public enum ChannelWriteHandleOwnership: Equatable, Sendable {
  /// No handle left the writer's table: the refusal happened before the
  /// batch was proven, or the batch itself was invalid.
  case unmovedBatch
  /// The whole batch moved into the queue slot in operand order and travels
  /// with the message until a read installs it or a close retires it.
  case movedIntoQueue
  /// The batch was proven and moved out of the writer's table, but the
  /// write failed — a payload copy fault, a closed peer or a full queue —
  /// so every moved handle was invalidated in the writer's table and its
  /// object reference retired without a message ever existing.
  case destroyedWithFailedWrite
}

/// The externally visible outcome of `Channel.write`.
public enum ChannelWriteDataOutcome: Equatable, Sendable {
  /// The message is queued whole. Result words carry nothing: the write's
  /// success is the enqueue itself.
  case enqueued
  case refused(SyscallErrorCode)
}

/// The ordered evidence edges of one `Channel.write` after fixed validation.
public enum ChannelWriteDataStep: Equatable, Sendable {
  /// Prove handle publication, Channel type and the Write right before any
  /// user memory is captured. Section 9.3.2 makes a capability refusal
  /// unreachable by memory probing: no copy may precede it.
  case preflightCapabilityResolution
  /// Capture the handle names and then the payload bytes into immutable
  /// kernel storage. Eligible large payloads take the copy-on-write
  /// transfer instead; either way no mutable user alias reaches the queue.
  case captureUserInput
  /// Resolve the end again under the pair and table locks. A close or
  /// replace between the preflight and the capture is observed here, never
  /// hidden by the earlier success.
  case lockedCapabilityResolution
  /// Validate every transferred name as present with Transfer before any
  /// move. This batch edge precedes queue evidence: an invalid list is
  /// refused even when the queue could not have accepted the message, while
  /// a valid list moves as a whole even then.
  case validateTransferBatch
  /// Close state precedes occupancy: a peer-closed answer is produced even
  /// when the queue is also full. Neither answer is a consumption edge of
  /// the message — none exists — but the proven batch has already moved
  /// and is destroyed with the failed write.
  case inspectQueueState
  /// Move the proven batch out of the writer's table in operand order, copy
  /// the payload into the circular buffer, charge the writer's buffer
  /// account and publish the readability signal change. Success is one
  /// atomic enqueue under the pair serialization.
  case enqueueMessage
}

public struct ChannelWriteDataPlan: Equatable, Sendable {
  public var outcome: ChannelWriteDataOutcome
  public var steps: [ChannelWriteDataStep]
  public var ownership: ChannelWriteHandleOwnership

  public init(
    outcome: ChannelWriteDataOutcome, steps: [ChannelWriteDataStep],
    ownership: ChannelWriteHandleOwnership
  ) {
    self.outcome = outcome
    self.steps = steps
    self.ownership = ownership
  }
}

private func channelDataResolutionError(
  _ evidence: ChannelDataEndEvidence
) -> SyscallErrorCode? {
  switch evidence {
  case .missing: .invalidHandle
  case .wrongType: .wrongType
  case .lackingRights: .accessDenied
  case .present: nil
  }
}

/// Evaluate `Channel.write`'s mutable edges after EX-271 validated the
/// operand shape. `preflight` and `locked` are independent evidence because
/// the endpoint's capability state can change between the two resolutions.
/// `batch` is the transfer evidence of the handle list in operand order;
/// the oracle requires the whole batch to be transferable before any queue
/// evidence is consumed, matching the transport's whole-or-nothing move.
/// Every refusal after the batch is proven — the payload capture fault,
/// the closed peer and the full queue alike — destroys the moved batch;
/// every earlier refusal consumes nothing.
public func assessChannelWriteDataWire(
  preflight: ChannelDataEndEvidence,
  capture: ChannelWriteCaptureEvidence,
  locked: ChannelDataEndEvidence,
  batch: [ChannelTransferHandleEvidence],
  queue: ChannelWriteQueueEvidence
) -> ChannelWriteDataPlan {
  var steps: [ChannelWriteDataStep] = [.preflightCapabilityResolution]
  func finish(
    _ outcome: ChannelWriteDataOutcome, _ ownership: ChannelWriteHandleOwnership
  ) -> ChannelWriteDataPlan {
    ChannelWriteDataPlan(outcome: outcome, steps: steps, ownership: ownership)
  }
  if let error = channelDataResolutionError(preflight) {
    return finish(.refused(error), .unmovedBatch)
  }

  steps.append(.captureUserInput)
  if capture == .namesFaulted {
    return finish(.refused(.invalidArgument), .unmovedBatch)
  }

  steps.append(.lockedCapabilityResolution)
  if let error = channelDataResolutionError(locked) {
    return finish(.refused(error), .unmovedBatch)
  }

  steps.append(.validateTransferBatch)
  for name in batch {
    switch name {
    case .missing:
      return finish(.refused(.invalidHandle), .unmovedBatch)
    case .notTransferable:
      return finish(.refused(.accessDenied), .unmovedBatch)
    case .transferable:
      break
    }
  }

  guard capture != .payloadFaulted else {
    return finish(.refused(.invalidArgument), .destroyedWithFailedWrite)
  }

  steps.append(.inspectQueueState)
  switch queue {
  case .peerClosed:
    return finish(.refused(.peerClosed), .destroyedWithFailedWrite)
  case .full:
    return finish(.refused(.shouldWait), .destroyedWithFailedWrite)
  case .writable:
    break
  }

  steps.append(.enqueueMessage)
  return finish(.enqueued, .movedIntoQueue)
}

// MARK: - Channel.read

/// What pinning the read's writable output spans produced. Output pinning
/// follows the preflight capability proof and precedes the locked queue
/// evidence, so a memory refusal cannot probe either a missing capability
/// or the queue's occupancy.
public enum ChannelReadOutputEvidence: Equatable, Sendable {
  case pinned
  case pinFaulted
}

/// The incoming-queue state of the exact endpoint a read targets. Head
/// dimensions are implementation evidence admitted by the write side; they
/// are compared with the offered capacities rather than revalidated.
public enum ChannelReadQueueEvidence: Equatable, Sendable {
  case message(bytes: UInt64, handles: UInt64)
  case emptyOpen
  case emptyClosed
}

/// The externally visible outcome of `Channel.read`.
public enum ChannelReadDataOutcome: Equatable, Sendable {
  /// The head message was dequeued exactly once: the payload copy completed
  /// before any handle was installed, the handles were installed in message
  /// order and the result carries the exact byte and handle counts.
  case dequeued(bytes: UInt64, handles: UInt64)
  case refused(SyscallErrorCode)
}

/// The ordered evidence edges of one `Channel.read` after fixed validation.
public enum ChannelReadDataStep: Equatable, Sendable {
  /// Prove handle publication, Channel type and the Read right before any
  /// output page is pinned or resolved.
  case preflightCapabilityResolution
  /// Pin the writable payload and handle spans, disjoint and nonfaulting.
  case pinWritableOutput
  /// Resolve the end again under the pair and table locks.
  case lockedCapabilityResolution
  /// Inspect the head of the incoming queue. An empty open queue is
  /// ShouldWait while either closed direction is PeerClosed.
  case inspectQueueHead
  /// Compare the head dimensions with the offered capacities. A short
  /// buffer is BufferTooSmall with the exact required byte count in the
  /// detail word; the message stays queued and nothing is consumed.
  case measureHeadAgainstCapacities
  /// Prove the receiver's table holds at least as many free slots as the
  /// head carries handles. A full table is TooManyHandles with the message
  /// still queued; this edge follows the capacity comparison.
  case measureReceiverTableRoom
  /// Copy the payload before installing any handle, install the moved
  /// handles in message order and dequeue exactly once. Partial delivery
  /// does not exist: the message leaves the queue only whole.
  case dequeueMessage
}

public struct ChannelReadDataPlan: Equatable, Sendable {
  public var outcome: ChannelReadDataOutcome
  public var steps: [ChannelReadDataStep]

  public init(outcome: ChannelReadDataOutcome, steps: [ChannelReadDataStep]) {
    self.outcome = outcome
    self.steps = steps
  }
}

/// Evaluate `Channel.read`'s mutable edges after EX-271 validated the
/// clamped capacities, alignment and disjoint output spans. `byteCapacity`
/// and `handleCapacity` are the clamped wire capacities, not the message's
/// needs. `freeSlots` is the receiver table's room at the measurement edge.
/// The capacity refusal precedes the table-room refusal, so a reader learn
/// the required dimensions even when its table could not have taken them.
public func assessChannelReadDataWire(
  preflight: ChannelDataEndEvidence,
  output: ChannelReadOutputEvidence,
  locked: ChannelDataEndEvidence,
  queue: ChannelReadQueueEvidence,
  byteCapacity: UInt64,
  handleCapacity: UInt64,
  freeSlots: UInt64
) -> ChannelReadDataPlan {
  var steps: [ChannelReadDataStep] = [.preflightCapabilityResolution]
  func finish(_ outcome: ChannelReadDataOutcome) -> ChannelReadDataPlan {
    ChannelReadDataPlan(outcome: outcome, steps: steps)
  }
  if let error = channelDataResolutionError(preflight) {
    return finish(.refused(error))
  }

  steps.append(.pinWritableOutput)
  guard output == .pinned else {
    return finish(.refused(.invalidArgument))
  }

  steps.append(.lockedCapabilityResolution)
  if let error = channelDataResolutionError(locked) {
    return finish(.refused(error))
  }

  steps.append(.inspectQueueHead)
  let head: (bytes: UInt64, handles: UInt64)
  switch queue {
  case .emptyOpen:
    return finish(.refused(.shouldWait))
  case .emptyClosed:
    return finish(.refused(.peerClosed))
  case .message(let bytes, let handles):
    head = (bytes, handles)
  }

  steps.append(.measureHeadAgainstCapacities)
  guard head.bytes <= byteCapacity, head.handles <= handleCapacity else {
    return finish(.refused(.bufferTooSmall))
  }

  steps.append(.measureReceiverTableRoom)
  guard freeSlots >= head.handles else {
    return finish(.refused(.tooManyHandles))
  }

  steps.append(.dequeueMessage)
  return finish(.dequeued(bytes: head.bytes, handles: head.handles))
}
