import TarwinObject

/// Exact ownership of one command admitted to a mediated queue. The sequence
/// is queue-local, nonzero and monotonic; it orders the private command bytes
/// only. Completion or fence signaling still belongs to the driver's exact
/// completion-order machinery.
public struct GpuMediatedSubmission: Equatable {
  public let queue: UInt64
  public let process: ProcessKey
  public let context: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let operation: UInt64
  public let allocation: UInt64
  public let sequence: UInt64
  public let bytes: Int
  /// The frozen scheduling class of the queue generation that admitted the
  /// command. Family scheduling consumes this exact evidence; a later queue
  /// generation with another priority cannot rewrite it.
  public let priority: GpuQueuePriority

  fileprivate init(
    queue: UInt64, process: ProcessKey, context: UInt64, device: UInt64,
    slotEpoch: UInt64, operation: UInt64, allocation: UInt64,
    sequence: UInt64, bytes: Int, priority: GpuQueuePriority
  ) {
    self.queue = queue
    self.process = process
    self.context = context
    self.device = device
    self.slotEpoch = slotEpoch
    self.operation = operation
    self.allocation = allocation
    self.sequence = sequence
    self.bytes = bytes
    self.priority = priority
  }
}

/// One serialized mediated submission queue. Unlike a user-mode ring, neither
/// positions nor command bytes are shared with the client. A submission copies
/// into this driver-private fixed slot first and the family validation closure
/// sees only that private copy; failed validation consumes no sequence and
/// publishes no work. A full ring is definite non-submission.
///
/// The queue owns no allocation: slot bytes and parallel length metadata are
/// caller-owned for the whole queue generation. The slot bytes must be exactly
/// one charged system-memory `GpuAllocation` admitted at construction, so a
/// client cannot shift private command storage into an uncharged driver pool. All
/// operations are serialized by the driver's queue lock. Retiring a slot means
/// the device/driver no longer needs its bytes; it is not execution completion
/// and does not signal a timeline.
public struct GpuMediatedQueue: ~Copyable {
  public let queue: UInt64
  public let process: ProcessKey
  public let context: UInt64
  public let device: UInt64
  public let slotEpoch: UInt64
  public let operation: UInt64
  /// The scheduling class admitted for this queue generation. It never
  /// changes in place: a priority change is a drained replacement generation,
  /// so work already consumed by the device keeps its original ordering.
  public let priority: GpuQueuePriority
  /// Unique charged system-memory allocation whose bytes are exactly this
  /// queue's private slot storage. The identifier lets teardown compose the
  /// charge release only after drain; it is not client authority.
  public let allocation: UInt64
  public let capacity: Int
  public let slotBytes: Int

  private let slots: UnsafeMutableRawBufferPointer
  private let lengths: UnsafeMutableBufferPointer<UInt16>
  private var oldestSequence: UInt64 = 1
  private var nextSequence: UInt64 = 1
  /// Total commands ever admitted into this queue generation. Memory
  /// lifetime publication uses zero as proof that no private command bytes
  /// were consumed before the allocation reference existed; draining the
  /// current window does not reset this evidence.
  public private(set) var admittedCommands: UInt64 = 0
  public private(set) var count: Int = 0
  public private(set) var disconnected = false

  /// Publish one fixed-geometry queue generation for `client`. The copied
  /// context proof supplies identity and epoch, while operation and realtime
  /// priority authority are queried from the live executable/job intersection
  /// at publication rather than inherited from the proof's creation time.
  public init?(
    queue: UInt64, context: GpuContextProof, allocation: borrowing GpuAllocation,
    operation: UInt64,
    slotBytes: Int,
    slots storage: UnsafeMutableRawBufferPointer,
    lengths: UnsafeMutableBufferPointer<UInt16>,
    priority: GpuQueuePriority = .default,
    client: borrowing ProcessExecution, tree: borrowing JobTree
  ) {
    guard queue != 0, operation != 0, operation & ~GpuOperationClass.validMask == 0,
      operation & (operation - 1) == 0, context.permits(operation),
      context.process == client.member,
      GpuOperationClass.liveAndPermitted(operation, client: client, tree: tree),
      GpuQueuePriority.currentlyPermitted(priority, client: client, tree: tree),
      slotBytes >= 64, slotBytes <= 4096, slotBytes % 64 == 0,
      !lengths.isEmpty, lengths.count <= 4096,
      lengths.count & (lengths.count - 1) == 0,
      storage.count == slotBytes * lengths.count, storage.baseAddress != nil,
      allocation.backing == .system,
      allocation.chargedProcess == context.process,
      allocation.bytes == UInt64(storage.count)
    else { return nil }
    let metadataBytes = UnsafeRawBufferPointer(
      start: lengths.baseAddress, count: lengths.count * MemoryLayout<UInt16>.stride)
    guard !Self.overlaps(UnsafeRawBufferPointer(storage), metadataBytes) else { return nil }
    for length in lengths where length != 0 { return nil }
    storage.baseAddress?.initializeMemory(as: UInt8.self, repeating: 0, count: storage.count)
    self.queue = queue
    process = context.process
    self.context = context.context
    device = context.device
    slotEpoch = context.slotEpoch
    self.operation = operation
    self.priority = priority
    self.allocation = allocation.id
    capacity = lengths.count
    self.slotBytes = slotBytes
    slots = storage
    self.lengths = lengths
  }

  public var isFull: Bool { count == capacity }

  private func slotIndex(_ sequence: UInt64) -> Int {
    Int((sequence - 1) & UInt64(capacity - 1))
  }

  private func slot(_ index: Int) -> UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(
      start: slots.baseAddress?.advanced(by: index * slotBytes), count: slotBytes)
  }

  private static func overlaps(
    _ first: UnsafeRawBufferPointer, _ second: UnsafeRawBufferPointer
  ) -> Bool {
    guard let firstBase = first.baseAddress, let secondBase = second.baseAddress else {
      return true
    }
    let firstAddress = UInt(bitPattern: firstBase)
    let secondAddress = UInt(bitPattern: secondBase)
    if firstAddress <= secondAddress {
      return secondAddress - firstAddress < UInt(first.count)
    }
    return firstAddress - secondAddress < UInt(second.count)
  }

  private func ticket(sequence: UInt64, bytes: Int) -> GpuMediatedSubmission {
    GpuMediatedSubmission(
      queue: queue, process: process, context: context, device: device,
      slotEpoch: slotEpoch, operation: operation, allocation: allocation,
      sequence: sequence, bytes: bytes, priority: priority)
  }

  /// Copy and validate one command, then publish it as the next serial queue
  /// item. Context proof resolution and the live executable/job entitlement
  /// intersection are repeated here rather than treating queue creation as
  /// continuing authority. The validation closure receives only the private
  /// slot bytes; it must perform the family opcode, object, memory, timeline
  /// and deadline validation required by Tarwin.md section 22.
  public mutating func submit(
    client: borrowing ProcessExecution,
    tree: borrowing JobTree,
    contexts: borrowing GpuContextRegistry,
    slotEpoch currentEpoch: UInt64,
    bytes source: UnsafeRawBufferPointer,
    validate: (UnsafeRawBufferPointer) -> Bool
  ) -> GpuMediatedSubmission? {
    guard !disconnected, !isFull, nextSequence != .max,
      !source.isEmpty, source.count <= slotBytes,
      contexts.proof(
        for: context, client: client, tree: tree, device: device,
        slotEpoch: currentEpoch, requiredOperations: operation) != nil,
      GpuQueuePriority.currentlyPermitted(priority, client: client, tree: tree)
    else { return nil }
    let index = slotIndex(nextSequence)
    let destination = slot(index)
    guard !Self.overlaps(UnsafeRawBufferPointer(destination), source) else { return nil }
    destination.initializeMemory(as: UInt8.self, repeating: 0)
    destination.copyMemory(from: source)
    let privateBytes = UnsafeRawBufferPointer(start: destination.baseAddress, count: source.count)
    guard validate(privateBytes) else { return nil }
    lengths[index] = UInt16(source.count)
    let sequence = nextSequence
    nextSequence += 1
    admittedCommands += 1
    count += 1
    return ticket(sequence: sequence, bytes: source.count)
  }

  /// Metadata for the oldest command whose private bytes remain live.
  public func oldest() -> GpuMediatedSubmission? {
    guard count != 0 else { return nil }
    let index = slotIndex(oldestSequence)
    return ticket(sequence: oldestSequence, bytes: Int(lengths[index]))
  }

  /// Access the oldest exact private command bytes without exposing them to
  /// the client. The bytes remain stable until `retireOldest` or `drain`; the
  /// closure must not store the pointer past that retirement.
  public func withOldest<Result>(
    _ body: (GpuMediatedSubmission, UnsafeRawBufferPointer) throws -> Result
  ) rethrows -> Result? {
    guard count != 0 else { return nil }
    let index = slotIndex(oldestSequence)
    let length = Int(lengths[index])
    let bytes = UnsafeRawBufferPointer(
      start: slots.baseAddress?.advanced(by: index * slotBytes), count: length)
    return try body(ticket(sequence: oldestSequence, bytes: length), bytes)
  }

  /// Retire the exact oldest private command bytes after execution no longer
  /// needs them. Retirement is not completion evidence; ordered completion
  /// and fence failure/signaling are separate driver obligations.
  public mutating func retireOldest(_ submission: GpuMediatedSubmission) -> Bool {
    guard count != 0, let live = oldest(), live == submission else { return false }
    let index = slotIndex(oldestSequence)
    slot(index).initializeMemory(as: UInt8.self, repeating: 0)
    lengths[index] = 0
    if oldestSequence != .max { oldestSequence += 1 }
    count -= 1
    return true
  }

  /// Stop admission for reset, restart or teardown. Already admitted bytes
  /// remain drain evidence until retired exactly.
  public mutating func disconnect() {
    disconnected = true
  }

  /// Drain live commands in admission order. The callback owns the family's
  /// exact timeline failure or terminal-completion action for each command.
  /// A false callback stops draining before that command is retired so no
  /// ownership evidence is lost. Empty fixed slots are never scanned beyond
  /// the bounded live-window modulo walk.
  public mutating func drain(
    _ body: (GpuMediatedSubmission, UnsafeRawBufferPointer) -> Bool
  ) -> Bool {
    disconnect()
    while count != 0 {
      guard let submission = oldest() else { return false }
      let index = slotIndex(oldestSequence)
      let bytes = UnsafeRawBufferPointer(
        start: slots.baseAddress?.advanced(by: index * slotBytes), count: submission.bytes)
      guard body(submission, bytes) else { return false }
      guard retireOldest(submission) else { return false }
    }
    return true
  }
}
