/// The kind of one recorded command.
public enum KMetalCommandKind: UInt8 {
  /// Fill a byte range with one byte value.
  case fill = 1
  /// Copy a byte range into another.
  case copy = 2
}

/// Why a command was not recorded or a buffer not committed.
public enum KMetalCommandRefusal: Equatable {
  /// The context's epoch ended.
  case contextLost
  /// The buffer or command belongs to another context.
  case wrongContext
  /// The context does not hold the render class blit work needs.
  case missingOperationClass
  /// The range is empty, leaves its buffer, or asks for access the buffer
  /// was not created with, or the buffer does not resolve.
  case invalidRange
  /// Copy source and destination overlap under one binding.
  case overlapping
  /// The command storage is full.
  case full
  /// The command buffer was committed; it records nothing more.
  case committed
}

/// One recorded command, validated and copied into private storage when it
/// was encoded (Tarwin.md section 22.5 rule 3: validation happens on private
/// copies). What it carries is the driver's evidence — the local object
/// binding, the GPU address and the exact byte count — never client memory
/// or a client-computed address.
public struct KMetalRecordedCommand: Equatable {
  public let kind: KMetalCommandKind
  /// The validated destination range.
  public let destination: KMetalBufferRange
  /// The validated source range of a copy; nil for a fill.
  public let source: KMetalBufferRange?
  /// The fill byte.
  public let value: UInt8
}

/// Caller-owned storage of one command.
public struct KMetalCommandSlot {
  internal var live = false
  internal var kind: KMetalCommandKind = .fill
  internal var destination = KMetalBufferRange(
    buffer: KMetalBuffer(raw: 0), binding: 0, offset: 0, address: 0, bytes: 0)
  internal var source: KMetalBufferRange?
  internal var value: UInt8 = 0

  public init() {}
}

/// A command buffer of one context (Tarwin.md sections 22.5, 22.6 and 22.8).
///
/// Encoding validates API-visible state before anything is recorded: the
/// context is live and holds the render class blit usage needs, every range
/// resolves in the buffer table of the context's own address space with the
/// device access the command needs, and a copy's source and destination are
/// disjoint under one binding. What is recorded is the validated private
/// copy; nothing executes because bytes were written (section 22.8 rule 1).
///
/// Submission is explicit: `commit` revalidates every named buffer against
/// the live context and epoch, counts one use of each buffer a command
/// names, and freezes the buffer. The family executor publishes the frozen
/// commands to its device and calls `finish` when exactly that work
/// completed or was discarded, ending each use it counted, so a buffer
/// closed meanwhile releases its memory only when the device no longer
/// names it (section 22.6 rule 1). A command buffer that is never committed
/// holds no use and its destruction releases nothing.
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

  /// Start a command buffer in a live context holding the render class.
  /// nil when the context takes no work, lacks the class, or the storage is
  /// empty or already used.
  public init?(
    context: borrowing KMetalContext,
    slots: UnsafeMutableBufferPointer<KMetalCommandSlot>
  ) {
    guard context.acceptsWork, context.permits(KMetalOperation.render), !slots.isEmpty
    else { return nil }
    for index in slots.indices where slots[index].live { return nil }
    self.slots = slots
    process = context.process
    self.context = context.id
    epoch = context.epoch
  }

  /// The number of commands recorded.
  public var commandCount: Int { count }

  /// The recorded private copy of the command at `index`, or nil. An
  /// executor reads only this: GPU addresses and bindings validated when
  /// the command was encoded and again when the buffer was committed.
  public func command(_ index: Int) -> KMetalRecordedCommand? {
    guard index >= 0, index < count, slots[index].live else { return nil }
    let slot = slots[index]
    return KMetalRecordedCommand(
      kind: slot.kind, destination: slot.destination, source: slot.source, value: slot.value)
  }

  /// Whether `context` is the one this buffer records for, still live.
  private func admits(_ context: borrowing KMetalContext) -> KMetalCommandRefusal? {
    guard context.process == process, context.id == self.context, context.epoch == epoch
    else { return .wrongContext }
    guard context.acceptsWork else { return .contextLost }
    guard context.permits(KMetalOperation.render) else { return .missingOperationClass }
    return nil
  }

  private mutating func record(
    kind: KMetalCommandKind, destination: KMetalBufferRange, source: KMetalBufferRange?,
    value: UInt8
  ) -> KMetalCommandRefusal? {
    guard count < slots.count else { return .full }
    slots[count].live = true
    slots[count].kind = kind
    slots[count].destination = destination
    slots[count].source = source
    slots[count].value = value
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

  /// Submit explicitly (Tarwin.md section 22.8 rule 1). Every buffer a
  /// recorded command names is validated again against the live context and
  /// epoch — nothing submitted earlier is trusted — and then counts one use
  /// for each command that names it, so its memory cannot leave while the
  /// device may still hold the command. False, with nothing counted, when
  /// the context no longer admits work or any buffer stopped resolving;
  /// such a batch is never partially submitted.
  public mutating func commit(
    context: borrowing KMetalContext, buffers: inout KMetalBufferTable
  ) -> Bool {
    guard !committed, !finished, count != 0, admits(context) == nil else { return false }
    for index in 0..<count {
      let slot = slots[index]
      guard buffers.resolve(slot.destination.buffer, context: context) != nil else {
        return false
      }
      if let source = slot.source, buffers.resolve(source.buffer, context: context) == nil {
        return false
      }
    }
    // Counting cannot fail for a buffer that just resolved in the same
    // context, except at the use count's limit. Roll back rather than leave
    // a use counted for work never published.
    var counted = 0
    var failed = false
    while counted < count, !failed {
      let slot = slots[counted]
      if buffers.beginUse(slot.destination.buffer, context: context) {
        if let source = slot.source, !buffers.beginUse(source.buffer, context: context) {
          buffers.endUse(slot.destination.buffer)
          failed = true
        }
      } else {
        failed = true
      }
      if !failed { counted += 1 }
    }
    guard !failed else {
      for index in 0..<counted {
        let slot = slots[index]
        buffers.endUse(slot.destination.buffer)
        if let source = slot.source { buffers.endUse(source.buffer) }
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
  /// discarded: every use `commit` counted ends (Tarwin.md section 22.6
  /// rule 1). False when the buffer was never committed or was finished
  /// before; a use ends exactly once.
  public mutating func finish(buffers: inout KMetalBufferTable) -> Bool {
    guard committed, !finished else { return false }
    finished = true
    for index in 0..<count {
      let slot = slots[index]
      buffers.endUse(slot.destination.buffer)
      if let source = slot.source { buffers.endUse(source.buffer) }
      slots[index].live = false
    }
    return true
  }
}
