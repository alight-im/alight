/// Why a capture operation was refused.
public enum KMetalCaptureRefusal: Equatable {
  /// The ticket names no live capture session.
  case noSession
  /// The context's epoch ended, or the session stopped recording; nothing
  /// more is recorded.
  case notRecording
  /// The batch or memory belongs to another context, process or epoch.
  case wrongContext
  /// Capture records work as submitted: the batch was never committed.
  case uncommittedBatch
  /// The batch finished; its command records are gone.
  case finishedBatch
  /// The fixed record or byte storage holds no more; nothing was half
  /// recorded.
  case saturated
  /// The memory the bytes would be copied from is protected, or the
  /// composition could not evidence that it is not (Tarwin.md section 22.10
  /// rule 4: capture never discloses protected content).
  case protectedMemory
  /// The range does not resolve as device-read memory of the capturing
  /// context, or the payload's byte count is not the range's exact extent.
  case invalidRange
}

/// A driver reference to one capture session. It names a slot and a
/// generation of one table.
public struct KMetalCapture: Equatable {
  internal let raw: UInt64
}

/// What one capture record holds. A command record is the exact validated
/// private copy the batch carried; a payload record is the exact byte extent
/// of unprotected memory of the capturing context copied into the capture's
/// byte storage.
public enum KMetalCaptureRecordKind: UInt8 {
  case command = 1
  case payload = 2
}

/// Caller-owned storage of one capture record. The record stream orders
/// every command and payload of the capture exactly as recording reached
/// them.
public struct KMetalCaptureRecordSlot {
  internal var live = false
  internal var kind: KMetalCaptureRecordKind = .command
  /// The commit ordinal of the batch within the capture, so the order of
  /// commands across batches is exact; zero for a payload record.
  internal var batch: UInt64 = 0
  /// The command's index inside its batch.
  internal var command: UInt32 = 0
  internal var commandKind: KMetalCommandKind = .fill
  internal var destination = KMetalBufferRange(
    buffer: KMetalBuffer(raw: 0), binding: 0, offset: 0, address: 0, bytes: 0)
  internal var source: KMetalBufferRange?
  internal var value: UInt8 = 0
  internal var dispatch: KMetalRecordedDispatch?
  internal var indirectDispatch: KMetalRecordedIndirectDispatch?
  internal var draw: KMetalRecordedDraw?
  internal var indexedDraw: KMetalRecordedIndexedDraw?
  internal var indirectDraw: KMetalRecordedIndirectDraw?
  internal var indirectIndexedDraw: KMetalRecordedIndirectIndexedDraw?
  internal var meshDraw: KMetalRecordedMeshDraw?
  internal var indirectMeshDraw: KMetalRecordedIndirectMeshDraw?
  internal var textureCopy: KMetalRecordedTextureCopy?
  internal var bufferTextureCopy: KMetalRecordedBufferTextureCopy?
  internal var mipmapGeneration: KMetalRecordedMipmapGeneration?
  internal var videoOperation: KMetalRecordedVideoOperation?
  internal var barrier: KMetalRecordedBarrier?
  internal var acceleratorInvocation: KMetalRecordedAcceleratorInvocation?
  /// A payload record's validated source memory.
  internal var payloadRange = KMetalBufferRange(
    buffer: KMetalBuffer(raw: 0), binding: 0, offset: 0, address: 0, bytes: 0)
  /// Offset and byte count of the payload in the capture's byte storage.
  internal var payloadOffset: UInt64 = 0
  internal var payloadBytes: UInt64 = 0

  public init() {}
}

/// One capture record read back. Reading never mutates the session.
public struct KMetalCaptureRecord: Equatable {
  public let kind: KMetalCaptureRecordKind
  public let batch: UInt64
  public let command: UInt32
  /// The recorded command; nil for a payload record.
  public let recordedCommand: KMetalRecordedCommand?
  /// The validated memory a payload was copied from.
  public let payloadRange: KMetalBufferRange
  /// A payload's extent in the capture's byte storage.
  public let payloadOffset: UInt64
  public let payloadBytes: UInt64
}

/// Caller-owned storage of the capture session.
public struct KMetalCaptureSlot {
  internal var generation: UInt64 = 0
  internal var live = false
  internal var recording = false
  internal var process: UInt64 = 0
  internal var context: UInt64 = 0
  internal var epoch: UInt64 = 0
  internal var batches: UInt64 = 0
  internal var records: Int = 0
  internal var bytesUsed: UInt64 = 0
  /// Recording met full storage at least once; the capture is honest about
  /// being a prefix, never silently complete.
  internal var saturated = false

  public init() {}
}

/// The frame capture of one adapter's driver (Tarwin.md section 22.10
/// rule 4).
///
/// A capture records the capturing context's own commands, metadata and
/// unprotected bytes — and nothing else, ever:
///
/// - the session is bound at `begin` to one live context's exact process,
///   context and epoch. A batch or memory range of any other context,
///   process or epoch is refused, so a capture can never disclose another
///   process's command payload or memory;
/// - commands are recorded only from a committed, unfinished batch: capture
///   records work exactly as submitted, and what it copies is the batch's
///   own validated private copies — GPU addresses, bindings, dispatch or
///   accelerator-invocation memory and frozen pipeline facts — never client
///   memory re-read at capture time;
/// - payload bytes are copied only through `recordPayload`, only for a
///   range that resolves as device-read memory of the capturing context,
///   and only when the composition evidences the memory is not protected.
///   Protected memory leaves through no capture path (Tarwin.md section
///   22.10 rule 5).
///
/// One session is live at a time, as a capture manager serializes capture
/// on the device: `begin` refuses while a session is live, recording or
/// not, so a later capture can never overwrite evidence an earlier one
/// still serves. The record and byte storage is caller-owned and fixed;
/// records and bytes past capacity are never half written, the first
/// saturation ends the capture's claim of completeness and is reported in
/// `saturated` and by the refusing answer. When the context's epoch ends,
/// recording stops; what was captured remains readable until `end`, since
/// it is the capturing client's own evidence of its own work. `end`
/// releases the whole session and its storage for the next capture.
public struct KMetalCaptureTable: ~Copyable {
  private static let maximumGeneration: UInt64 = (1 << 44) - 1

  private let slot: UnsafeMutablePointer<KMetalCaptureSlot>
  private let records: UnsafeMutableBufferPointer<KMetalCaptureRecordSlot>
  private let bytes: UnsafeMutableRawBufferPointer

  /// Take caller-owned session, record and byte storage. `slot` is the one
  /// session's storage; `records` and `bytes` fill in recording order and
  /// are released whole at `end`. Everything must start unused.
  public init?(
    slot: UnsafeMutablePointer<KMetalCaptureSlot>,
    records: UnsafeMutableBufferPointer<KMetalCaptureRecordSlot>,
    bytes: UnsafeMutableRawBufferPointer
  ) {
    guard !records.isEmpty, slot.pointee.generation == 0, !slot.pointee.live else { return nil }
    for index in records.indices where records[index].live { return nil }
    slot.pointee.generation = 1
    self.slot = slot
    self.records = records
    self.bytes = bytes
  }

  private func held(_ raw: UInt64) -> Bool {
    slot.pointee.live && slot.pointee.generation == raw
  }

  /// Whether a capture session is live, recording or not.
  public var inUse: Bool { slot.pointee.live }

  /// Begin a capture of `context`. nil when the context takes no work or a
  /// session is still live; nothing is recorded then.
  public mutating func begin(context: borrowing KMetalContext) -> KMetalCapture? {
    guard context.acceptsWork, !slot.pointee.live,
      slot.pointee.generation < Self.maximumGeneration
    else { return nil }
    slot.pointee.live = true
    slot.pointee.recording = true
    slot.pointee.process = context.process
    slot.pointee.context = context.id
    slot.pointee.epoch = context.epoch
    slot.pointee.batches = 0
    slot.pointee.records = 0
    slot.pointee.bytesUsed = 0
    slot.pointee.saturated = false
    return KMetalCapture(raw: slot.pointee.generation)
  }

  private func admits(
    _ capture: KMetalCapture, context: borrowing KMetalContext
  ) -> KMetalCaptureRefusal? {
    guard held(capture.raw) else { return .noSession }
    guard slot.pointee.recording, context.acceptsWork else { return .notRecording }
    guard context.process == slot.pointee.process, context.id == slot.pointee.context,
      context.epoch == slot.pointee.epoch
    else { return .wrongContext }
    return nil
  }

  /// Record every command of a committed batch of the capturing context,
  /// exactly as submitted. nil when the whole batch was recorded. The
  /// refusal is definite: `.uncommittedBatch` for a batch never submitted,
  /// `.finishedBatch` for one whose records are gone, `.wrongContext` for
  /// work of any other context, process or epoch, `.saturated` when the
  /// fixed record storage filled — in which case the batch's remaining
  /// commands are absent and the capture is marked saturated rather than
  /// silently partial.
  public mutating func record(
    batch: borrowing KMetalCommandBuffer, capture: KMetalCapture,
    context: borrowing KMetalContext
  ) -> KMetalCaptureRefusal? {
    if let refusal = admits(capture, context: context) { return refusal }
    guard batch.process == slot.pointee.process, batch.context == slot.pointee.context,
      batch.epoch == slot.pointee.epoch
    else { return .wrongContext }
    guard batch.committed else { return .uncommittedBatch }
    guard !batch.finished else { return .finishedBatch }
    slot.pointee.batches += 1
    let ordinal = slot.pointee.batches
    var recorded = 0
    while recorded < batch.commandCount {
      guard let command = batch.command(recorded) else {
        slot.pointee.saturated = true
        return .saturated
      }
      let index = slot.pointee.records
      guard index < records.count, !records[index].live else {
        slot.pointee.saturated = true
        return .saturated
      }
      records[index].live = true
      records[index].kind = .command
      records[index].batch = ordinal
      records[index].command = UInt32(recorded)
      records[index].commandKind = command.kind
      records[index].destination = command.destination
      records[index].source = command.source
      records[index].value = command.value
      records[index].dispatch = command.dispatch
      records[index].indirectDispatch = command.indirectDispatch
      records[index].draw = command.draw
      records[index].indexedDraw = command.indexedDraw
      records[index].indirectDraw = command.indirectDraw
      records[index].indirectIndexedDraw = command.indirectIndexedDraw
      records[index].meshDraw = command.meshDraw
      records[index].indirectMeshDraw = command.indirectMeshDraw
      records[index].textureCopy = command.textureCopy
      records[index].bufferTextureCopy = command.bufferTextureCopy
      records[index].mipmapGeneration = command.mipmapGeneration
      records[index].videoOperation = command.videoOperation
      records[index].barrier = command.barrier
      records[index].acceleratorInvocation = command.acceleratorInvocation
      slot.pointee.records = index + 1
      recorded += 1
    }
    return nil
  }

  /// Copy payload bytes of the capturing context's own unprotected memory
  /// into the capture. `range` must resolve in the context's buffer table
  /// as device-read memory of the capturing context: capture never copies
  /// memory another context or process owns. `unprotected` is the
  /// composition's trusted evidence that the memory is not protected
  /// content; without it the refusal is `.protectedMemory` and nothing is
  /// copied (Tarwin.md section 22.10 rules 4 and 5). The payload is the
  /// composition's own readback, exactly the range's extent, copied once
  /// into fixed capture storage at capture time.
  public mutating func recordPayload(
    of range: KMetalBufferRange, bytes payload: UnsafeRawBufferPointer,
    unprotected: Bool, capture: KMetalCapture,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable
  ) -> KMetalCaptureRefusal? {
    if let refusal = admits(capture, context: context) { return refusal }
    guard unprotected else { return .protectedMemory }
    guard
      let validated = buffers.range(
        of: range.buffer, offset: range.offset, bytes: range.bytes,
        access: KMetalBufferAccess.deviceRead, context: context),
      validated.binding == range.binding, validated.address == range.address,
      UInt64(payload.count) == range.bytes, let payloadBase = payload.baseAddress
    else { return .invalidRange }
    let used = slot.pointee.bytesUsed
    let index = slot.pointee.records
    guard index < records.count, !records[index].live,
      used <= UInt64(bytes.count), range.bytes <= UInt64(bytes.count) - used,
      let storageBase = bytes.baseAddress
    else {
      slot.pointee.saturated = true
      return .saturated
    }
    storageBase.advanced(by: Int(used)).copyMemory(from: payloadBase, byteCount: payload.count)
    records[index].live = true
    records[index].kind = .payload
    records[index].batch = 0
    records[index].command = 0
    records[index].payloadRange = validated
    records[index].payloadOffset = used
    records[index].payloadBytes = range.bytes
    slot.pointee.records = index + 1
    slot.pointee.bytesUsed = used + range.bytes
    return nil
  }

  /// The record at `index` of the capture's stream, in recording order, or
  /// nil past its end. Reading is open after recording stopped: the capture
  /// is the capturing client's own evidence of its own work.
  public func record(
    _ capture: KMetalCapture, at index: Int
  ) -> KMetalCaptureRecord? {
    guard held(capture.raw), index >= 0, index < slot.pointee.records, records[index].live
    else { return nil }
    let entry = records[index]
    let command = KMetalRecordedCommand(
      kind: entry.commandKind, destination: entry.destination, source: entry.source,
      value: entry.value, dispatch: entry.dispatch, indirectDispatch: entry.indirectDispatch,
      draw: entry.draw, indexedDraw: entry.indexedDraw,
      indirectDraw: entry.indirectDraw, indirectIndexedDraw: entry.indirectIndexedDraw,
      meshDraw: entry.meshDraw, indirectMeshDraw: entry.indirectMeshDraw,
      textureCopy: entry.textureCopy, bufferTextureCopy: entry.bufferTextureCopy,
      mipmapGeneration: entry.mipmapGeneration, videoOperation: entry.videoOperation,
      barrier: entry.barrier, acceleratorInvocation: entry.acceleratorInvocation)
    return KMetalCaptureRecord(
      kind: entry.kind, batch: entry.batch, command: entry.command,
      recordedCommand: entry.kind == .command ? command : nil,
      payloadRange: entry.payloadRange, payloadOffset: entry.payloadOffset,
      payloadBytes: entry.payloadBytes)
  }

  /// The number of records the capture holds.
  public func recordCount(_ capture: KMetalCapture) -> Int {
    guard held(capture.raw) else { return 0 }
    return slot.pointee.records
  }

  /// Read captured payload bytes. The extent must lie inside what the
  /// session copied; nil otherwise.
  public func payload(
    _ capture: KMetalCapture, offset: UInt64, bytes count: UInt64
  ) -> UnsafeRawBufferPointer? {
    guard held(capture.raw), count != 0, let base = bytes.baseAddress else { return nil }
    let used = slot.pointee.bytesUsed
    guard offset <= used, count <= used - offset else { return nil }
    return UnsafeRawBufferPointer(start: base.advanced(by: Int(offset)), count: Int(count))
  }

  /// The commit ordinals, byte use and saturation fact of the capture.
  /// `saturated` is true once fixed storage filled: the capture is then an
  /// honest prefix, never a silent one.
  public func facts(
    of capture: KMetalCapture
  ) -> (batches: UInt64, bytesUsed: UInt64, saturated: Bool)? {
    guard held(capture.raw) else { return nil }
    return (slot.pointee.batches, slot.pointee.bytesUsed, slot.pointee.saturated)
  }

  /// End the capture session and release its records and byte storage for
  /// the next capture. False when the ticket names no live session.
  public mutating func end(_ capture: KMetalCapture) -> Bool {
    guard held(capture.raw) else { return false }
    for index in 0..<slot.pointee.records where records[index].live {
      records[index].live = false
    }
    slot.pointee.live = false
    slot.pointee.recording = false
    slot.pointee.records = 0
    slot.pointee.bytesUsed = 0
    slot.pointee.generation += 1
    return true
  }

  /// Stop recording when the capturing context's epoch ended (Tarwin.md
  /// section 22.10 rule 1). What was captured stays readable until `end`;
  /// nothing new is recorded for a dead epoch.
  public mutating func contextEnded(context: UInt64, epoch: UInt64) {
    if slot.pointee.live, slot.pointee.context == context, slot.pointee.epoch == epoch {
      slot.pointee.recording = false
    }
  }

  /// Whether the session is live and still recording.
  public func isRecording(_ capture: KMetalCapture) -> Bool {
    held(capture.raw) && slot.pointee.recording
  }
}
