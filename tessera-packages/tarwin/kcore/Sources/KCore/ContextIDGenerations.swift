/// Tarwin §18.3: "Address-space identifiers (ASIDs, PCIDs, ASIDs on rv64)
/// avoid flushes on switches." A machine has fewer identifiers than it can
/// have address spaces (256 or 65,536 ASIDs on aarch64, 4,096 PCIDs on x64,
/// up to 65,536 ASIDs on rv64), so identifiers are handed out in
/// generations: an address space keeps its identifier for as long as the
/// generation lasts, and when the identifiers run out a new generation
/// starts, every CPU drops its cached translations once, and address spaces
/// take identifiers again as they next run.
///
/// The cost of a switch does not follow the number of address spaces or the
/// number of CPUs: a switch to an address space of the current generation is
/// two loads and one compare-exchange, with no lock. An address space pays
/// the locked path once per generation, and a generation's start (the only
/// step that visits every CPU and every bitmap word) is paid for by the
/// identifiers that generation then hands out.

/// One address space's identifier, embedded in the pinned object that owns
/// the address space. Zero-initialized means "never ran".
public struct KernelContextID: ~Copyable {
  /// `generation << 16 | identifier`; zero until the first assignment.
  fileprivate let word = KernelAtomicUInt64(0)

  @_semantics("tarwin.context.any")
  public init() {}

  /// The identifier last assigned, with its generation; nil before the first
  /// assignment. It names this address space's translations only while
  /// `generation` is the allocator's current generation: invalidation by
  /// identifier of a context of an older generation is not needed, because
  /// every CPU drops all cached translations before it runs anything of a
  /// newer generation.
  @_semantics("tarwin.context.any")
  public borrowing func assigned() -> (identifier: UInt16, generation: UInt64)? {
    let value = word.loadAcquire()
    guard value != 0 else { return nil }
    return (UInt16(truncatingIfNeeded: value), value >> 16)
  }
}

/// One CPU's part of the allocator, embedded in that CPU's per-CPU block.
public struct ContextIDProcessorState: ~Copyable {
  /// The context word this CPU is running, or zero while a new generation
  /// is being started and this CPU has not yet taken part in it.
  fileprivate let active = KernelAtomicUInt64(0)
  /// The context word this CPU was running when the current generation
  /// started: its identifier stays with that address space. Written only
  /// under the allocator's lock.
  fileprivate let reserved = KernelAtomicUInt64(0)
  /// Nonzero when this CPU must drop every cached user translation before
  /// it next installs an identifier.
  fileprivate let flushPending = KernelAtomicUInt32(0)

  @_semantics("tarwin.context.any")
  public init() {}
}

/// What the switching CPU installs.
public struct ContextIDAssignment: Equatable, Sendable {
  public let identifier: UInt16
  public let generation: UInt64
  /// True when the CPU must drop all of its cached user translations (local,
  /// not broadcast) before it installs `identifier`.
  public let flushLocal: Bool
}

/// The machine-wide identifier allocator.
@safe
public struct ContextIDGenerations: ~Copyable {
  private let bits: UnsafeMutableBufferPointer<UInt64>
  private let processors: UnsafeMutablePointer<ContextIDProcessorState>
  public let processorCount: Int
  /// Identifiers are `firstIdentifier ..< capacity`.
  public let capacity: Int
  public let firstIdentifier: Int
  private let lock = RawSpinLock()
  private let generation = KernelAtomicUInt64(1)
  /// Next identifier to try; everything from `firstIdentifier` up to it was
  /// handed out or reserved in this generation. Written under the lock.
  private let cursor: KernelAtomicUInt64

  /// `bits` holds two bitmaps one after the other, each `(capacity + 63) / 64`
  /// words (`bitmapWords(capacity:)` in all): the identifiers in use in this
  /// generation, and those among them that were kept for what a CPU was
  /// running when it started. `processors` holds one initialized state per
  /// CPU. There must be more
  /// identifiers than CPUs, so that a new generation, which keeps one
  /// identifier per CPU, always has one to hand out.
  // Invariant: The caller of this `@unsafe` initializer vouches that `bits`
  // and `processorCount` initialized states at `processors` are pinned and
  // given to this allocator alone for its lifetime. `bits` is written only
  // over its own `indices`.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    bits: UnsafeMutableBufferPointer<UInt64>,
    processors: UnsafeMutablePointer<ContextIDProcessorState>, processorCount: Int,
    capacity: Int, firstIdentifier: Int = 0
  ) {
    guard capacity > 0, capacity <= 65536, firstIdentifier >= 0,
      firstIdentifier < capacity, processorCount > 0,
      capacity - firstIdentifier > processorCount,
      bits.count >= Self.bitmapWords(capacity: capacity)
    else { return nil }
    for index in bits.indices { unsafe bits[index] = 0 }
    unsafe self.bits = unsafe bits
    unsafe self.processors = unsafe processors
    self.processorCount = processorCount
    self.capacity = capacity
    self.firstIdentifier = firstIdentifier
    self.cursor = KernelAtomicUInt64(UInt64(firstIdentifier))
  }

  /// Words of bitmap storage an allocator of `capacity` identifiers needs,
  /// or zero when the capacity is outside the supported identity space. The
  /// subtraction form keeps even `Int.max` input from trapping before the
  /// geometry refusal can be applied.
  @_semantics("tarwin.context.any")
  public static func bitmapWords(capacity: Int) -> Int {
    guard capacity > 0, capacity <= 65536 else { return 0 }
    return 2 * ((capacity - 1) / 64 + 1)
  }

  /// The generation identifiers are being handed out in. It only grows.
  @_semantics("tarwin.context.any")
  public borrowing func currentGeneration() -> UInt64 { generation.loadAcquire() }

  /// Give `context` an identifier for CPU `cpu` to run it under, and record
  /// that this CPU runs it. Called by the switching CPU itself with
  /// interrupts masked, which stay masked until the identifier is installed
  /// (after the local flush, when one is asked for). `pause` is the
  /// architecture's spin relaxation.
  ///
  // Invariant: no work counter is passed, so nothing outside the allocator's
  // own storage is written.
  @_semantics("tarwin.context.any")
  public borrowing func assign(
    _ context: borrowing KernelContextID, cpu: Int, pause: () -> Void
  ) -> ContextIDAssignment {
    unsafe assign(context, cpu: cpu, pause: pause, examined: nil)
  }

  /// `assign(_:cpu:pause:)` that also counts its work: `examined`, when
  /// given, is increased by the bitmap words and CPU states the call looked
  /// at; a switch within a generation adds nothing. The caller vouches that
  /// `examined` points at an initialized `Int` only it uses during the call.
  // Invariant: `cpu` is checked against `processorCount`, the number of
  // initialized states the initializer's caller vouched for at `processors`.
  // The states' fields are atomics; `reserved` and the bitmap are touched
  // only inside the lock.
  @_semantics("tarwin.context.any")
  @unsafe public borrowing func assign(
    _ context: borrowing KernelContextID, cpu: Int, pause: () -> Void,
    examined: UnsafeMutablePointer<Int>?
  ) -> ContextIDAssignment {
    precondition(cpu >= 0 && cpu < processorCount, "ContextIDGenerations: no such CPU")
    let state = unsafe processors + cpu
    var value = context.word.loadSeqCst()
    // A CPU whose `active` word is zero is being carried into a new
    // generation and must take the lock. Otherwise, if the context belongs
    // to the generation read here and the exchange succeeds, the context is
    // recorded as running before any later generation's start reads this
    // CPU's word, so its identifier is kept for it.
    let running = unsafe state.pointee.active.loadSeqCst()
    if running != 0, value != 0, value >> 16 == generation.loadSeqCst(),
      unsafe state.pointee.active.compareExchangeSeqCst(expected: running, desired: value)
        .exchanged
    {
      return ContextIDAssignment(
        identifier: UInt16(truncatingIfNeeded: value), generation: value >> 16, flushLocal: false)
    }

    lock.lock(pause: pause)
    value = context.word.loadSeqCst()
    if value == 0 || value >> 16 != generation.loadSeqCst() {
      value = unsafe renew(value, examined: examined)
      context.word.storeSeqCst(value)
    }
    let flush = unsafe state.pointee.flushPending.exchangeRelease(0) != 0
    unsafe state.pointee.active.storeSeqCst(value)
    lock.unlock()
    return ContextIDAssignment(
      identifier: UInt16(truncatingIfNeeded: value), generation: value >> 16, flushLocal: flush)
  }

  /// Record that CPU `cpu` is about to drop all of its cached user
  /// translations for its own reasons (for example on its way out of a
  /// low-power state that lost them), so a flush still owed to this
  /// allocator is paid by it. Called by that CPU with interrupts masked.
  // Invariant: `cpu` is checked against `processorCount`, the number of
  // initialized states at `processors`.
  @_semantics("tarwin.context.any")
  public borrowing func localFlushDone(cpu: Int) {
    precondition(cpu >= 0 && cpu < processorCount, "ContextIDGenerations: no such CPU")
    _ = unsafe (processors + cpu).pointee.flushPending.exchangeRelease(0)
  }

  // Invariant: `identifier` is below `capacity`, and the initializer checked
  // that `bits` holds two bitmaps of `(capacity + 63) / 64` words. Lock held.
  @_semantics("tarwin.context.any")
  private borrowing func testAndSet(_ identifier: Int) -> Bool {
    let bit = UInt64(1) << UInt64(identifier & 63)
    let was = unsafe bits[identifier >> 6] & bit != 0
    unsafe bits[identifier >> 6] |= bit
    return was
  }

  /// Whether `identifier` was kept for a CPU when this generation started.
  // Invariant: `identifier` is below `capacity`, so the word is inside the
  // second of the two bitmaps the initializer checked `bits` to hold. Lock
  // held.
  @_semantics("tarwin.context.any")
  private borrowing func isKept(_ identifier: Int) -> Bool {
    let word = (capacity + 63) / 64 + identifier >> 6
    return unsafe bits[word] & (UInt64(1) << UInt64(identifier & 63)) != 0
  }

  /// A context word for the current generation. Lock held.
  // Invariant: Only called with the lock held, so the bitmap, `cursor` and
  // every `reserved` word are this CPU's alone; the states read are the
  // `processorCount` initialized ones at `processors`.
  @_semantics("tarwin.context.any")
  private borrowing func renew(_ old: UInt64, examined: UnsafeMutablePointer<Int>?) -> UInt64 {
    var current = generation.loadSeqCst()
    if old != 0 {
      let identifier = Int(old & 0xffff)
      let kept = current << 16 | UInt64(identifier)
      // The bit is set when the identifier is in use in this generation: by
      // this address space, if a CPU was running it when the generation
      // started, or by another that was given it since. Clear means free.
      if !testAndSet(identifier) { return kept }
      // In use. It is this address space's only if a CPU was running it when
      // the generation started; the CPUs are searched only for an
      // identifier that was kept then, of which there are at most as many
      // as CPUs.
      var mine = false
      if isKept(identifier) {
        var index = 0
        while index < processorCount {
          let state = unsafe processors + index
          if unsafe state.pointee.reserved.loadRelaxed() == old {
            unsafe state.pointee.reserved.storeRelaxed(kept)
            mine = true
          }
          index += 1
        }
        if let examined = unsafe examined { unsafe examined.pointee += processorCount }
      }
      if mine { return kept }
    }
    if let identifier = unsafe takeFree(examined: examined) {
      return current << 16 | UInt64(identifier)
    }
    // Out of identifiers: start a generation.
    precondition(current < (UInt64(1) << 47), "ContextIDGenerations: generations exhausted")
    current += 1
    generation.storeSeqCst(current)
    unsafe startGeneration(examined: examined)
    guard let identifier = unsafe takeFree(examined: examined) else {
      // More identifiers than CPUs, and a new generation keeps at most one
      // per CPU.
      preconditionFailure("ContextIDGenerations: a new generation has no identifier")
    }
    return current << 16 | UInt64(identifier)
  }

  /// The lowest free identifier at or after the cursor. Lock held. The
  /// cursor only moves forward within a generation, so a generation reads
  /// each bitmap word a bounded number of times however many identifiers it
  /// hands out.
  // Invariant: Lock held. `word` stays below `(capacity + 63) / 64`, the
  // length of the first bitmap the initializer checked `bits` to hold.
  @_semantics("tarwin.context.any")
  private borrowing func takeFree(examined: UnsafeMutablePointer<Int>?) -> Int? {
    var next = Int(cursor.loadRelaxed())
    while next < capacity {
      let word = next >> 6
      // Bits below `next` in this word count as taken.
      let taken = unsafe bits[word] | ((UInt64(1) << UInt64(next & 63)) &- 1)
      if let examined = unsafe examined { unsafe examined.pointee += 1 }
      if taken != .max {
        let identifier = word << 6 + (~taken).trailingZeroBitCount
        guard identifier < capacity else { break }
        unsafe bits[word] |= UInt64(1) << UInt64(identifier & 63)
        cursor.storeRelaxed(UInt64(identifier + 1))
        return identifier
      }
      next = (word + 1) << 6
    }
    cursor.storeRelaxed(UInt64(capacity))
    return nil
  }

  /// Start the generation just published: free every identifier except the
  /// one each CPU is running under, and make every CPU owe a local flush.
  // Invariant: Lock held, so the bitmap and every `reserved` word are this
  // CPU's alone. An identifier read from a context word was produced by
  // this allocator and is below `capacity`.
  @_semantics("tarwin.context.any")
  private borrowing func startGeneration(examined: UnsafeMutablePointer<Int>?) {
    let words = (capacity + 63) / 64
    var word = 0
    while word < 2 * words {
      unsafe bits[word] = 0
      word += 1
    }
    var index = 0
    while index < processorCount {
      let state = unsafe processors + index
      // Zero makes the CPU's next switch take the lock. A CPU that was
      // already carried into an earlier generation and has not switched
      // since still runs under its reserved identifier.
      var running = unsafe state.pointee.active.exchangeSeqCst(0)
      if running == 0 { running = unsafe state.pointee.reserved.loadRelaxed() }
      if running != 0 {
        let identifier = Int(running & 0xffff)
        _ = testAndSet(identifier)
        unsafe bits[words + identifier >> 6] |= UInt64(1) << UInt64(identifier & 63)
      }
      unsafe state.pointee.reserved.storeRelaxed(running)
      unsafe state.pointee.flushPending.storeRelease(1)
      index += 1
    }
    cursor.storeRelaxed(UInt64(firstIdentifier))
    if let examined = unsafe examined { unsafe examined.pointee += 2 * words + processorCount }
  }
}
