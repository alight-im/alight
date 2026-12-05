/// The kind of one recorded command.
public enum KMetalCommandKind: UInt8 {
  /// Fill a byte range with one byte value.
  case fill = 1
  /// Copy a byte range into another.
  case copy = 2
  /// Run a compute pipeline over an explicit thread space.
  case dispatch = 3
}

/// Why a command was not recorded or a buffer not committed.
public enum KMetalCommandRefusal: Equatable {
  /// The context's epoch ended.
  case contextLost
  /// The buffer or command belongs to another context.
  case wrongContext
  /// The context does not hold the operation class the command needs.
  case missingOperationClass
  /// The range is empty, leaves its buffer, or asks for access the buffer
  /// was not created with, or the buffer does not resolve.
  case invalidRange
  /// Copy source and destination overlap under one binding.
  case overlapping
  /// The pipeline does not resolve as a compute pipeline of this context.
  case invalidPipeline
  /// The dispatch thread space is not representable exactly.
  case invalidDispatch
  /// The command storage is full.
  case full
  /// The command buffer was committed; it records nothing more.
  case committed
}

/// A size on three dispatch axes. Grid sizes may have a zero axis, which is
/// an empty dispatch; a threadgroup size may not.
public struct KMetalDispatchSize: Equatable {
  public let width: UInt64
  public let height: UInt64
  public let depth: UInt64

  public init(_ width: UInt64, _ height: UInt64, _ depth: UInt64) {
    self.width = width
    self.height = height
    self.depth = depth
  }
}

/// Whether a dispatch's grid was expressed in threads or in whole
/// threadgroups. The distinction matters at a partial edge group.
public enum KMetalDispatchShape: UInt8 {
  case threads = 1
  case threadgroups = 2
}

/// The frozen pipeline facts a dispatch carries. They are copied out of the
/// admission when the command is encoded so execution never depends on a
/// client reference that may close while the batch is in flight.
public struct KMetalRecordedPipeline: Equatable {
  public let ticket: KMetalPipeline
  public let operation: UInt64
  public let engine: UInt64
  public let state: UInt64
  public let programCount: Int
  public let stage0: KMetalPipelineStage?
  public let stage1: KMetalPipelineStage?
  public let stage2: KMetalPipelineStage?
  public let stage3: KMetalPipelineStage?

  internal init(ticket: KMetalPipeline, description: KMetalPipelineDescription) {
    self.ticket = ticket
    operation = description.operation
    engine = description.engine
    state = description.state
    programCount = description.programCount
    stage0 = description.stages.0
    stage1 = description.stages.1
    stage2 = description.stages.2
    stage3 = description.stages.3
  }

  internal func matches(_ description: KMetalPipelineDescription) -> Bool {
    operation == description.operation && engine == description.engine
      && state == description.state && programCount == description.programCount
      && stage0 == description.stages.0 && stage1 == description.stages.1
      && stage2 == description.stages.2 && stage3 == description.stages.3
  }
}

/// One direct compute dispatch. `threadgroupsPerGrid` is exact whether the
/// client named threads or threadgroups; `threadsPerGrid` is the exact thread
/// bound of a non-uniform dispatch, or the whole multiplied grid of a uniform
/// one. Resource binding and hardware-limit validation are the family
/// backend's command validation: this record carries the pipeline, geometry
/// and lifetime evidence every implementation needs.
public struct KMetalRecordedDispatch: Equatable {
  public let shape: KMetalDispatchShape
  public let threadgroupsPerGrid: KMetalDispatchSize
  public let threadsPerGrid: KMetalDispatchSize
  public let threadsPerThreadgroup: KMetalDispatchSize
  public let pipeline: KMetalRecordedPipeline
}

/// One recorded command, validated and copied into private storage when it
/// was encoded (Tarwin.md section 22.5 rule 3: validation happens on private
/// copies). What it carries is the driver's evidence — the local object
/// binding, the GPU address and the exact byte count — never client memory
/// or a client-computed address. A dispatch instead carries its frozen
/// pipeline and thread space in `dispatch`.
public struct KMetalRecordedCommand: Equatable {
  public let kind: KMetalCommandKind
  /// The validated destination range.
  public let destination: KMetalBufferRange
  /// The validated source range of a copy; nil for a fill.
  public let source: KMetalBufferRange?
  /// The fill byte.
  public let value: UInt8
  /// The frozen compute dispatch; nil for a fill or copy.
  public let dispatch: KMetalRecordedDispatch?
}

/// Caller-owned storage of one command.
public struct KMetalCommandSlot {
  internal var live = false
  internal var kind: KMetalCommandKind = .fill
  internal var destination = KMetalBufferRange(
    buffer: KMetalBuffer(raw: 0), binding: 0, offset: 0, address: 0, bytes: 0)
  internal var source: KMetalBufferRange?
  internal var value: UInt8 = 0
  internal var dispatch: KMetalRecordedDispatch?

  public init() {}
}

/// A command buffer of one context (Tarwin.md sections 22.5, 22.6 and 22.8).
///
/// Encoding validates API-visible state before anything is recorded: the
/// context is live, each command's operation class is one the context holds,
/// every range resolves in the buffer table of the context's own address
/// space with the device access the command needs, a copy's source and
/// destination are disjoint under one binding, and a dispatch names a compute
/// pipeline of the same live context. What is recorded is the validated
/// private copy; nothing executes because bytes were written (section 22.8
/// rule 1).
///
/// Submission is explicit: `commit` revalidates every named buffer and
/// pipeline against the live context and epoch, counts one use of each object
/// a command names, and freezes the buffer. The family executor publishes the
/// frozen commands to its device and calls `finish` when exactly that work
/// completed or was discarded, ending each use it counted, so a buffer or
/// pipeline closed meanwhile releases its memory only when the device no
/// longer names it (section 22.6 rule 1). A command buffer that is never
/// committed holds no use and its destruction releases nothing.
///
/// The storage is caller-owned and fixed; encoding a command past its
/// capacity is a refusal, never a reallocation.
public struct KMetalCommandBuffer: ~Copyable {
  private let slots: UnsafeMutableBufferPointer<KMetalCommandSlot>
  /// The context this buffer records for: one process, one adapter, one
  /// device epoch.
  public let process: UInt64
  public let context: UInt64
  public let epoch: UInt64
  private var count = 0
  /// The buffer was committed; the uses are counted and it records no more.
  public private(set) var committed = false
  /// The executor reported the batch completed or discarded.
  public private(set) var finished = false

  /// Start a command buffer in a live context. nil when the context takes no
  /// work or the storage is empty or already used. Each encoding operation
  /// checks the operation class its own command needs, so a compute-only
  /// context can record compute without carrying render authority.
  public init?(
    context: borrowing KMetalContext,
    slots: UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) {
    guard context.acceptsWork, !slots.isEmpty else { return nil }
    for index in slots.indices where slots[index].live { return nil }
    self.slots = slots
    process = context.process
    self.context = context.id
    epoch = context.epoch
  }

  /// The number of commands recorded.
  public var commandCount: Int { count }

  /// The recorded private copy of the command at `index`, or nil. An
  /// executor reads only this: GPU addresses, bindings and pipeline facts
  /// validated when the command was encoded and again when the buffer was
  /// committed.
  public func command(_ index: Int) -> KMetalRecordedCommand? {
    guard index >= 0, index < count, slots[index].live else { return nil }
    let slot = slots[index]
    return KMetalRecordedCommand(
      kind: slot.kind, destination: slot.destination, source: slot.source, value: slot.value,
      dispatch: slot.dispatch)
  }

  /// Whether `context` is the one this buffer records for, still live.
  private func admits(_ context: borrowing KMetalContext) -> KMetalCommandRefusal? {
    guard context.process == process, context.id == self.context, context.epoch == epoch
    else { return .wrongContext }
    guard context.acceptsWork else { return .contextLost }
    return nil
  }

  private mutating func record(
    kind: KMetalCommandKind, destination: KMetalBufferRange, source: KMetalBufferRange?,
    value: UInt8, dispatch: KMetalRecordedDispatch? = nil
  ) -> KMetalCommandRefusal? {
    guard count < slots.count else { return .full }
    slots[count].live = true
    slots[count].kind = kind
    slots[count].destination = destination
    slots[count].source = source
    slots[count].value = value
    slots[count].dispatch = dispatch
    count += 1
    return nil
  }

  /// Record a fill of `bytes` at `offset` of `buffer` with `value`. The
  /// destination must carry device-write access (Tarwin.md section 22.7
  /// rule 3). Returns the refusal, or nil when the command was recorded.
  public mutating func fill(
    _ buffer: KMetalBuffer, offset: UInt64, bytes: UInt64, value: UInt8,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable
  ) -> KMetalCommandRefusal? {
    guard !committed else { return .committed }
    if let refusal = admits(context) { return refusal }
    guard context.permits(KMetalOperation.render) else { return .missingOperationClass }
    guard
      let range = buffers.range(
        of: buffer, offset: offset, bytes: bytes, access: KMetalBufferAccess.deviceWrite,
        context: context)
    else { return .invalidRange }
    return record(kind: .fill, destination: range, source: nil, value: value)
  }

  /// Record a copy of `bytes` from `sourceOffset` of `source` to
  /// `destinationOffset` of `destination`. The source must carry
  /// device-read access and the destination device-write access; under one
  /// binding the two ranges must be disjoint (Tarwin.md section 22.5 rule
  /// 3). Returns the refusal, or nil when the command was recorded.
  public mutating func copy(
    from source: KMetalBuffer, sourceOffset: UInt64,
    to destination: KMetalBuffer, destinationOffset: UInt64, bytes: UInt64,
    context: borrowing KMetalContext, buffers: borrowing KMetalBufferTable
  ) -> KMetalCommandRefusal? {
    guard !committed else { return .committed }
    if let refusal = admits(context) { return refusal }
    guard context.permits(KMetalOperation.render) else { return .missingOperationClass }
    guard
      let sourceRange = buffers.range(
        of: source, offset: sourceOffset, bytes: bytes,
        access: KMetalBufferAccess.deviceRead, context: context),
      let destinationRange = buffers.range(
        of: destination, offset: destinationOffset, bytes: bytes,
        access: KMetalBufferAccess.deviceWrite, context: context)
    else { return .invalidRange }
    if sourceRange.binding == destinationRange.binding {
      let sourceEnd = sourceRange.address + sourceRange.bytes
      let destinationEnd = destinationRange.address + destinationRange.bytes
      guard sourceRange.address >= destinationEnd || destinationRange.address >= sourceEnd
      else { return .overlapping }
    }
    return record(kind: .copy, destination: destinationRange, source: sourceRange, value: 0)
  }

  private static func positive(_ size: KMetalDispatchSize) -> Bool {
    size.width != 0 && size.height != 0 && size.depth != 0
  }

  private static func roundedThreadgroupAxis(_ threads: UInt64, perThreadgroup: UInt64) -> UInt64? {
    guard perThreadgroup != 0 else { return nil }
    let rounded = threads.addingReportingOverflow(perThreadgroup - 1)
    guard !rounded.overflow else { return nil }
    return rounded.partialValue / perThreadgroup
  }

  private static func threadgroups(
    for threadsPerGrid: KMetalDispatchSize, perThreadgroup: KMetalDispatchSize
  ) -> KMetalDispatchSize? {
    guard positive(perThreadgroup),
      let width = roundedThreadgroupAxis(threadsPerGrid.width, perThreadgroup: perThreadgroup.width),
      let height = roundedThreadgroupAxis(threadsPerGrid.height, perThreadgroup: perThreadgroup.height),
      let depth = roundedThreadgroupAxis(threadsPerGrid.depth, perThreadgroup: perThreadgroup.depth)
    else { return nil }
    return KMetalDispatchSize(width, height, depth)
  }

  private static func multipliedAxis(_ threadgroups: UInt64, perThreadgroup: UInt64) -> UInt64? {
    let product = threadgroups.multipliedReportingOverflow(by: perThreadgroup)
    return product.overflow ? nil : product.partialValue
  }

  private static func wholeGrid(
    for threadgroupsPerGrid: KMetalDispatchSize, perThreadgroup: KMetalDispatchSize
  ) -> KMetalDispatchSize? {
    guard positive(perThreadgroup),
      let width = multipliedAxis(threadgroupsPerGrid.width, perThreadgroup: perThreadgroup.width),
      let height = multipliedAxis(threadgroupsPerGrid.height, perThreadgroup: perThreadgroup.height),
      let depth = multipliedAxis(threadgroupsPerGrid.depth, perThreadgroup: perThreadgroup.depth)
    else { return nil }
    return KMetalDispatchSize(width, height, depth)
  }

  private mutating func recordDispatch(
    pipeline: KMetalPipeline, shape: KMetalDispatchShape,
    threadgroupsPerGrid: KMetalDispatchSize, threadsPerGrid: KMetalDispatchSize,
    threadsPerThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    guard !committed else { return .committed }
    if let refusal = admits(context) { return refusal }
    guard context.permits(KMetalOperation.compute) else { return .missingOperationClass }
    guard
      let description = pipelines.resolve(pipeline, context: context),
      description.kind == .compute, description.operation == KMetalOperation.compute
    else { return .invalidPipeline }
    let dispatch = KMetalRecordedDispatch(
      shape: shape, threadgroupsPerGrid: threadgroupsPerGrid, threadsPerGrid: threadsPerGrid,
      threadsPerThreadgroup: threadsPerThreadgroup,
      pipeline: KMetalRecordedPipeline(ticket: pipeline, description: description))
    return record(
      kind: .dispatch,
      destination: KMetalBufferRange(
        buffer: KMetalBuffer(raw: 0), binding: 0, offset: 0, address: 0, bytes: 0),
      source: nil, value: 0, dispatch: dispatch)
  }

  /// Record a non-uniform compute dispatch. `threadsPerGrid` is the exact
  /// thread bound; a zero axis is an empty dispatch. The threadgroup count is
  /// each axis divided by its positive threadgroup size and rounded up, and
  /// an unrepresentable count refuses the command. Hardware limits and the
  /// resources the pipeline reads or writes remain the family backend's
  /// validation; this command proves the pipeline, context, epoch, geometry
  /// and lifetime the backend publishes against.
  public mutating func dispatchThreads(
    pipeline: KMetalPipeline, threadsPerGrid: KMetalDispatchSize,
    threadsPerThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    guard
      let threadgroupsPerGrid = Self.threadgroups(
        for: threadsPerGrid, perThreadgroup: threadsPerThreadgroup)
    else { return .invalidDispatch }
    return recordDispatch(
      pipeline: pipeline, shape: .threads, threadgroupsPerGrid: threadgroupsPerGrid,
      threadsPerGrid: threadsPerGrid, threadsPerThreadgroup: threadsPerThreadgroup,
      context: context, pipelines: pipelines)
  }

  /// Record a uniform compute dispatch in whole threadgroups. A zero axis is
  /// an empty dispatch; the multiplied exact thread grid must be
  /// representable. The same pipeline, context, family-resource and hardware
  /// validation rules as `dispatchThreads` apply.
  public mutating func dispatchThreadgroups(
    pipeline: KMetalPipeline, threadgroupsPerGrid: KMetalDispatchSize,
    threadsPerThreadgroup: KMetalDispatchSize,
    context: borrowing KMetalContext, pipelines: borrowing KMetalPipelineTable
  ) -> KMetalCommandRefusal? {
    guard
      let threadsPerGrid = Self.wholeGrid(
        for: threadgroupsPerGrid, perThreadgroup: threadsPerThreadgroup)
    else { return .invalidDispatch }
    return recordDispatch(
      pipeline: pipeline, shape: .threadgroups, threadgroupsPerGrid: threadgroupsPerGrid,
      threadsPerGrid: threadsPerGrid, threadsPerThreadgroup: threadsPerThreadgroup,
      context: context, pipelines: pipelines)
  }

  private func recordsDispatch() -> Bool {
    for index in 0..<count where slots[index].live && slots[index].kind == .dispatch {
      return true
    }
    return false
  }

  private static func validateBufferUses(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    buffers: borrowing KMetalBufferTable
  ) -> Bool {
    guard slot.kind != .dispatch else { return true }
    guard buffers.resolve(slot.destination.buffer, context: context) != nil else { return false }
    if let source = slot.source, buffers.resolve(source.buffer, context: context) == nil {
      return false
    }
    return true
  }

  private static func validatePipelineUse(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    pipelines: borrowing KMetalPipelineTable
  ) -> Bool {
    guard slot.kind == .dispatch, let dispatch = slot.dispatch else { return slot.kind != .dispatch }
    guard
      let description = pipelines.resolve(dispatch.pipeline.ticket, context: context),
      description.kind == .compute, description.operation == KMetalOperation.compute,
      dispatch.pipeline.matches(description)
    else { return false }
    return true
  }

  private static func beginBufferUses(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    buffers: inout KMetalBufferTable
  ) -> Bool {
    guard slot.kind != .dispatch else { return true }
    guard buffers.beginUse(slot.destination.buffer, context: context) else { return false }
    if let source = slot.source, !buffers.beginUse(source.buffer, context: context) {
      buffers.endUse(slot.destination.buffer)
      return false
    }
    return true
  }

  private static func endBufferUses(
    of slot: KMetalCommandSlot, buffers: inout KMetalBufferTable
  ) {
    guard slot.kind != .dispatch else { return }
    buffers.endUse(slot.destination.buffer)
    if let source = slot.source { buffers.endUse(source.buffer) }
  }

  private static func beginPipelineUse(
    of slot: KMetalCommandSlot, context: borrowing KMetalContext,
    pipelines: inout KMetalPipelineTable
  ) -> Bool {
    guard slot.kind == .dispatch, let dispatch = slot.dispatch else { return slot.kind != .dispatch }
    return pipelines.beginUse(dispatch.pipeline.ticket, context: context)
  }

  private static func endPipelineUse(
    of slot: KMetalCommandSlot, pipelines: inout KMetalPipelineTable
  ) {
    guard slot.kind == .dispatch, let dispatch = slot.dispatch else { return }
    pipelines.endUse(dispatch.pipeline.ticket)
  }

  /// Submit explicitly (Tarwin.md section 22.8 rule 1) a batch with no
  /// dispatch. Every buffer a recorded command names is validated again
  /// against the live context and epoch — nothing submitted earlier is
  /// trusted — and then counts one use for each command that names it, so its
  /// memory cannot leave while the device may still hold the command. False,
  /// with nothing counted, when the context no longer admits work, any buffer
  /// stopped resolving, or the batch contains a dispatch; such a batch is
  /// never partially submitted.
  public mutating func commit(
    context: borrowing KMetalContext, buffers: inout KMetalBufferTable
  ) -> Bool {
    guard !committed, !finished, count != 0, admits(context) == nil, !recordsDispatch()
    else { return false }
    for index in 0..<count where !Self.validateBufferUses(
      of: slots[index], context: context, buffers: buffers)
    {
      return false
    }
    // Counting cannot fail for a buffer that just resolved in the same
    // context, except at the use count's limit. Roll back rather than leave
    // a use counted for work never published.
    var counted = 0
    while counted < count,
      Self.beginBufferUses(of: slots[counted], context: context, buffers: &buffers)
    {
      counted += 1
    }
    guard counted == count else {
      for index in 0..<counted { Self.endBufferUses(of: slots[index], buffers: &buffers) }
      return false
    }
    committed = true
    return true
  }

  /// Submit explicitly a batch that may contain compute dispatches. Every
  /// buffer and pipeline is revalidated against the live context and epoch,
  /// then counted once per command that names it. The frozen dispatch facts
  /// must still be exactly what the live pipeline admission resolves to.
  /// False with nothing counted when any object stopped resolving; the batch
  /// is never partially submitted.
  public mutating func commit(
    context: borrowing KMetalContext, buffers: inout KMetalBufferTable,
    pipelines: inout KMetalPipelineTable
  ) -> Bool {
    guard !committed, !finished, count != 0, admits(context) == nil else { return false }
    for index in 0..<count {
      let slot = slots[index]
      guard
        Self.validateBufferUses(of: slot, context: context, buffers: buffers),
        Self.validatePipelineUse(of: slot, context: context, pipelines: pipelines)
      else { return false }
    }
    var counted = 0
    var failed = false
    while counted < count, !failed {
      let slot = slots[counted]
      if Self.beginBufferUses(of: slot, context: context, buffers: &buffers) {
        if Self.beginPipelineUse(of: slot, context: context, pipelines: &pipelines) {
          counted += 1
        } else {
          Self.endBufferUses(of: slot, buffers: &buffers)
          failed = true
        }
      } else {
        failed = true
      }
    }
    guard !failed else {
      for index in 0..<counted {
        let slot = slots[index]
        Self.endPipelineUse(of: slot, pipelines: &pipelines)
        Self.endBufferUses(of: slot, buffers: &buffers)
      }
      return false
    }
    committed = true
    return true
  }

  /// Abandon an uncommitted buffer: its records are dropped and the storage
  /// is free for another buffer. Nothing was counted, so nothing ends. False
  /// for a committed batch, whose records the executor still reads; that
  /// batch leaves only through `finish`.
  public mutating func discard() -> Bool {
    guard !committed, !finished else { return false }
    for index in 0..<count { slots[index].live = false }
    count = 0
    return true
  }

  /// The executor's report that exactly this batch completed or was
  /// discarded: every buffer use `commit` counted ends (Tarwin.md section
  /// 22.6 rule 1). False when the buffer was never committed, was finished
  /// before, or contains a dispatch; a dispatch batch must finish through the
  /// pipeline-aware form so its pipeline use ends exactly once too.
  public mutating func finish(buffers: inout KMetalBufferTable) -> Bool {
    guard committed, !finished, !recordsDispatch() else { return false }
    finished = true
    for index in 0..<count {
      Self.endBufferUses(of: slots[index], buffers: &buffers)
      slots[index].live = false
    }
    return true
  }

  /// The executor's report for a batch committed with pipeline accounting:
  /// every buffer and pipeline use ends exactly once.
  public mutating func finish(
    buffers: inout KMetalBufferTable, pipelines: inout KMetalPipelineTable
  ) -> Bool {
    guard committed, !finished else { return false }
    finished = true
    for index in 0..<count {
      let slot = slots[index]
      Self.endPipelineUse(of: slot, pipelines: &pipelines)
      Self.endBufferUses(of: slot, buffers: &buffers)
      slots[index].live = false
    }
    return true
  }
}
