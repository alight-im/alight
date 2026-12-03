import KCore

// Tarwin §28.4/§30.1: where each CPU leaves its registers and backtrace when
// a panic stops it. Every CPU writes only its own slot, from its stop
// handler, and publishes it with one compare-and-exchange; the panicking CPU
// reads a slot only after that publication, or seals it as unresponsive so a
// CPU that answers too late can no longer publish. The area is pinned kernel
// memory set up at boot, so a panic never allocates.

/// How a CPU came to be stopped.
public enum PanicStopSource: UInt8, Sendable, Equatable {
  /// The CPU that panicked captured itself.
  case panicking = 1
  /// The CPU answered the maskable stop interrupt.
  case interrupt = 2
  /// The CPU had interrupts masked and was stopped by an NMI or pseudo-NMI.
  case nonMaskable = 3
  /// The CPU panicked while another CPU already owned the panic.
  case concurrentPanic = 4
}

/// What the area holds for one CPU once the machine is stopped.
public enum PanicCaptureStatus: Sendable, Equatable {
  case captured(PanicStopSource)
  /// The CPU was not online when the panic began.
  case offline
  /// The CPU was online and never answered either stop request.
  case unresponsive
}

@safe public struct PanicCaptureArea: ~Copyable, @unchecked Sendable {
  private let base: UnsafeMutableRawPointer
  public let cpuCount: UInt32
  /// Architecture register bytes each slot can hold.
  public let registerCapacity: UInt32
  /// Return addresses each slot can hold.
  public let frameCapacity: UInt32
  private let stride: Int

  @_semantics("tarwin.context.any")
  private static var headerBytes: Int { 16 }
  @_semantics("tarwin.context.any")
  private static var empty: UInt32 { 0 }
  @_semantics("tarwin.context.any")
  private static var writing: UInt32 { 1 }
  @_semantics("tarwin.context.any")
  private static var complete: UInt32 { 2 }
  @_semantics("tarwin.context.any")
  private static var sealedUnresponsive: UInt32 { 3 }
  @_semantics("tarwin.context.any")
  private static var sealedOffline: UInt32 { 4 }

  /// Bytes one slot occupies, or nil when the geometry is not representable.
  @_semantics("tarwin.context.any")
  private static func slotBytes(registerCapacity: UInt32, frameCapacity: UInt32) -> Int? {
    guard registerCapacity > 0, registerCapacity <= 65_536, frameCapacity <= 65_535 else {
      return nil
    }
    return headerBytes + Int((registerCapacity + 7) & ~7) + Int(frameCapacity) * 8
  }

  /// Bytes of pinned storage an area of this geometry needs.
  @_semantics("tarwin.context.any")
  public static func bytesRequired(
    cpuCount: UInt32, registerCapacity: UInt32, frameCapacity: UInt32
  ) -> Int? {
    guard cpuCount > 0, cpuCount <= 4096,
      let slot = slotBytes(registerCapacity: registerCapacity, frameCapacity: frameCapacity)
    else { return nil }
    return slot * Int(cpuCount)
  }

  /// Adopt `storage` as the capture area and clear every slot. The storage
  /// must be 8-byte aligned, at least `bytesRequired` long, used by nothing
  /// else, and stay mapped and pinned for the life of the kernel.
  // Invariant: the caller hands over exclusive storage, checked here to hold
  // every slot; no CPU can be using an area that has not been returned.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    storage: UnsafeMutableRawBufferPointer, cpuCount: UInt32, registerCapacity: UInt32,
    frameCapacity: UInt32
  ) {
    guard
      let needed = PanicCaptureArea.bytesRequired(
        cpuCount: cpuCount, registerCapacity: registerCapacity, frameCapacity: frameCapacity),
      let base = storage.baseAddress, storage.count >= needed,
      UInt(bitPattern: base) & 7 == 0
    else { return nil }
    unsafe self.base = base
    self.cpuCount = cpuCount
    self.registerCapacity = registerCapacity
    self.frameCapacity = frameCapacity
    self.stride = needed / Int(cpuCount)
    unsafe base.initializeMemory(as: UInt8.self, repeating: 0, count: needed)
  }

  // Invariant: every public entry point checks `cpu < cpuCount`, so the slot
  // and its fields lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  private func slot(_ cpu: UInt32) -> UnsafeMutableRawPointer {
    unsafe base + Int(cpu) * stride
  }
  // Invariant: every public entry point checks `cpu < cpuCount`, so the slot
  // and its fields lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  private func state(_ cpu: UInt32) -> UnsafeMutablePointer<KernelAtomicUInt32> {
    unsafe slot(cpu).assumingMemoryBound(to: KernelAtomicUInt32.self)
  }
  // Invariant: every public entry point checks `cpu < cpuCount`, so the slot
  // and its fields lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  private func word(_ cpu: UInt32, _ offset: Int) -> UnsafeMutablePointer<UInt32> {
    unsafe (slot(cpu) + offset).assumingMemoryBound(to: UInt32.self)
  }
  // Invariant: every public entry point checks `cpu < cpuCount`, so the slot
  // and its fields lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  private func registers(_ cpu: UInt32) -> UnsafeMutablePointer<UInt8> {
    unsafe (slot(cpu) + PanicCaptureArea.headerBytes).assumingMemoryBound(to: UInt8.self)
  }
  // Invariant: every public entry point checks `cpu < cpuCount`, so the slot
  // and its fields lie inside the storage adopted by `init`.
  @_semantics("tarwin.context.any")
  private func frames(_ cpu: UInt32) -> UnsafeMutablePointer<UInt64> {
    unsafe (slot(cpu) + PanicCaptureArea.headerBytes + Int((registerCapacity + 7) & ~7))
      .assumingMemoryBound(to: UInt64.self)
  }

  // MARK: Writing, by the CPU that owns the slot

  /// Claim this CPU's slot for writing. False when the slot was already
  /// written or sealed; the CPU then has nothing more to record.
  // Invariant: `cpu < cpuCount` was checked, so the slot is inside the storage;
  // the header fields are written only by the CPU whose compare-and-exchange
  // claimed the slot.
  @_semantics("tarwin.context.any")
  public borrowing func begin(cpu: UInt32) -> Bool {
    guard cpu < cpuCount else { return false }
    guard
      unsafe state(cpu).pointee.compareExchangeAcqRel(
        expected: PanicCaptureArea.empty, desired: PanicCaptureArea.writing
      ).exchanged
    else { return false }
    unsafe word(cpu, 4).pointee = 0
    unsafe word(cpu, 8).pointee = 0
    return true
  }

  /// Store one architecture register byte. Valid only between `begin` and
  /// `finish` on the owning CPU. Bytes past the capacity are refused.
  // Invariant: offset is inside the slot's register bytes; the owning CPU is
  // the only writer while the slot is claimed.
  @_semantics("tarwin.context.any")
  public borrowing func putRegisterByte(cpu: UInt32, offset: UInt32, _ value: UInt8) -> Bool {
    guard cpu < cpuCount, offset < registerCapacity else { return false }
    unsafe registers(cpu)[Int(offset)] = value
    if unsafe word(cpu, 4).pointee <= offset { unsafe word(cpu, 4).pointee = offset + 1 }
    return true
  }

  /// Append one return address. False once the slot's frame capacity is
  /// used; the backtrace is then truncated.
  // Invariant: the count is below the frame capacity, so the element is
  // inside the slot; the owning CPU is the only writer.
  @_semantics("tarwin.context.any")
  public borrowing func appendFrame(cpu: UInt32, _ pc: UInt64) -> Bool {
    guard cpu < cpuCount else { return false }
    let count = unsafe word(cpu, 8).pointee
    guard count < frameCapacity else { return false }
    unsafe frames(cpu)[Int(count)] = pc
    unsafe word(cpu, 8).pointee = count + 1
    return true
  }

  /// Publish the slot. False when the panicking CPU sealed it first; the
  /// capture is then not part of the record.
  // Invariant: the source word belongs to the claimed slot; publication is
  // the release half of the reader's acquire load.
  // Only the owning CPU moves a slot out of `writing`, so a slot seen in
  // any other state here is already published or sealed and is left alone.
  @_semantics("tarwin.context.any")
  public borrowing func finish(cpu: UInt32, source: PanicStopSource) -> Bool {
    guard cpu < cpuCount else { return false }
    guard unsafe state(cpu).pointee.loadAcquire() == PanicCaptureArea.writing else { return false }
    unsafe word(cpu, 12).pointee = UInt32(source.rawValue)
    return unsafe state(cpu).pointee.compareExchangeAcqRel(
      expected: PanicCaptureArea.writing, desired: PanicCaptureArea.complete
    ).exchanged
  }

  // MARK: Reading, by the panicking CPU

  /// True once the CPU has published its capture.
  @_semantics("tarwin.context.any")
  public borrowing func isCaptured(cpu: UInt32) -> Bool {
    guard cpu < cpuCount else { return false }
    // Invariant: `cpu < cpuCount` was checked, so the slot is inside the storage.
    return unsafe state(cpu).pointee.loadAcquire() == PanicCaptureArea.complete
  }

  /// Close a slot that was not published, so that a late answer cannot
  /// change what the record says. Returns the slot's final status.
  // Invariant: `cpu < cpuCount` was checked, so the slot is inside the storage;
  // both exchanges only move a slot that is not complete into a sealed state.
  @_semantics("tarwin.context.any")
  public borrowing func seal(cpu: UInt32, online: Bool) -> PanicCaptureStatus {
    guard cpu < cpuCount else { return .offline }
    let sealed = online ? PanicCaptureArea.sealedUnresponsive : PanicCaptureArea.sealedOffline
    var seen = unsafe state(cpu).pointee.compareExchangeAcqRel(
      expected: PanicCaptureArea.empty, desired: sealed)
    if !seen.exchanged && seen.original == PanicCaptureArea.writing {
      seen = unsafe state(cpu).pointee.compareExchangeAcqRel(
        expected: PanicCaptureArea.writing, desired: sealed)
    }
    return status(cpu: cpu)
  }

  /// The slot's status. A slot neither published nor sealed reads as
  /// unresponsive: its bytes are never interpreted.
  @_semantics("tarwin.context.any")
  public borrowing func status(cpu: UInt32) -> PanicCaptureStatus {
    guard cpu < cpuCount else { return .offline }
    // Invariant: `cpu < cpuCount` was checked, so the slot is inside the storage;
    // the source word is read only after the acquire load observed its publication.
    switch unsafe state(cpu).pointee.loadAcquire() {
    case PanicCaptureArea.complete:
      let raw = UInt8(truncatingIfNeeded: unsafe word(cpu, 12).pointee)
      return .captured(PanicStopSource(rawValue: raw) ?? .interrupt)
    case PanicCaptureArea.sealedOffline: return .offline
    default: return .unresponsive
    }
  }

  /// Architecture register bytes captured for the CPU; 0 unless captured.
  @_semantics("tarwin.context.any")
  public borrowing func registerByteCount(cpu: UInt32) -> UInt32 {
    guard isCaptured(cpu: cpu) else { return 0 }
    // Invariant: published slots are immutable.
    return unsafe word(cpu, 4).pointee
  }

  @_semantics("tarwin.context.any")
  public borrowing func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    guard offset < registerByteCount(cpu: cpu) else { return 0 }
    // Invariant: offset is below the published count, which is at most the capacity.
    return unsafe registers(cpu)[Int(offset)]
  }

  /// Return addresses captured for the CPU, innermost first; 0 unless captured.
  @_semantics("tarwin.context.any")
  public borrowing func frameCount(cpu: UInt32) -> UInt32 {
    guard isCaptured(cpu: cpu) else { return 0 }
    // Invariant: published slots are immutable.
    return unsafe word(cpu, 8).pointee
  }

  @_semantics("tarwin.context.any")
  public borrowing func frame(cpu: UInt32, index: UInt32) -> UInt64 {
    guard index < frameCount(cpu: cpu) else { return 0 }
    // Invariant: index is below the published count, which is at most the capacity.
    return unsafe frames(cpu)[Int(index)]
  }

  // MARK: The record's per-CPU register payload

  /// Bytes of the CPU's register payload in the panic record: one status
  /// byte, then the captured architecture registers. Every CPU has a payload,
  /// so a record always accounts for every CPU (§28.4) even when one could
  /// not be stopped.
  @_semantics("tarwin.context.any")
  public borrowing func recordRegisterByteCount(cpu: UInt32) -> UInt32 {
    1 + registerByteCount(cpu: cpu)
  }

  /// Byte `offset` of that payload. The status byte is the stop source, or
  /// `0xFE` for an offline CPU and `0xFF` for an unresponsive one.
  @_semantics("tarwin.context.any")
  public borrowing func recordRegisterByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    if offset > 0 { return registerByte(cpu: cpu, offset: offset - 1) }
    switch status(cpu: cpu) {
    case .captured(let source): return source.rawValue
    case .offline: return 0xfe
    case .unresponsive: return 0xff
    }
  }
}
