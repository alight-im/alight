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

public struct PanicCaptureArea: ~Copyable, @unchecked Sendable {
  private let base: UnsafeMutableRawPointer
  public let cpuCount: UInt32
  /// Architecture register bytes each slot can hold.
  public let registerCapacity: UInt32
  /// Return addresses each slot can hold.
  public let frameCapacity: UInt32
  private let stride: Int

  private static var headerBytes: Int { 16 }
  private static var empty: UInt32 { 0 }
  private static var writing: UInt32 { 1 }
  private static var complete: UInt32 { 2 }
  private static var sealedUnresponsive: UInt32 { 3 }
  private static var sealedOffline: UInt32 { 4 }

  /// Bytes one slot occupies, or nil when the geometry is not representable.
  private static func slotBytes(registerCapacity: UInt32, frameCapacity: UInt32) -> Int? {
    guard registerCapacity > 0, registerCapacity <= 65_536, frameCapacity <= 65_535 else {
      return nil
    }
    return headerBytes + Int((registerCapacity + 7) & ~7) + Int(frameCapacity) * 8
  }

  /// Bytes of pinned storage an area of this geometry needs.
  public static func bytesRequired(cpuCount: UInt32, registerCapacity: UInt32, frameCapacity: UInt32)
    -> Int?
  {
    guard cpuCount > 0, cpuCount <= 4096,
      let slot = slotBytes(registerCapacity: registerCapacity, frameCapacity: frameCapacity)
    else { return nil }
    return slot * Int(cpuCount)
  }

  /// Adopt `storage` as the capture area and clear every slot. The storage
  /// must be 8-byte aligned, at least `bytesRequired` long, used by nothing
  /// else, and stay mapped and pinned for the life of the kernel.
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
    self.base = base
    self.cpuCount = cpuCount
    self.registerCapacity = registerCapacity
    self.frameCapacity = frameCapacity
    self.stride = needed / Int(cpuCount)
    // unsafe: the caller hands over exclusive storage of at least `needed`
    // bytes, checked above, and no CPU can be using an area not yet returned.
    unsafe base.initializeMemory(as: UInt8.self, repeating: 0, count: needed)
  }

  // unsafe invariant for every accessor below: `cpu < cpuCount` is checked by
  // each public entry point, so the slot lies inside the storage adopted by
  // `init`; the header is 16 bytes at an 8-aligned address.
  private func slot(_ cpu: UInt32) -> UnsafeMutableRawPointer {
    unsafe base + Int(cpu) * stride
  }
  private func state(_ cpu: UInt32) -> UnsafeMutablePointer<KernelAtomicUInt32> {
    unsafe slot(cpu).assumingMemoryBound(to: KernelAtomicUInt32.self)
  }
  private func word(_ cpu: UInt32, _ offset: Int) -> UnsafeMutablePointer<UInt32> {
    unsafe (slot(cpu) + offset).assumingMemoryBound(to: UInt32.self)
  }
  private func registers(_ cpu: UInt32) -> UnsafeMutablePointer<UInt8> {
    unsafe (slot(cpu) + PanicCaptureArea.headerBytes).assumingMemoryBound(to: UInt8.self)
  }
  private func frames(_ cpu: UInt32) -> UnsafeMutablePointer<UInt64> {
    unsafe (slot(cpu) + PanicCaptureArea.headerBytes + Int((registerCapacity + 7) & ~7))
      .assumingMemoryBound(to: UInt64.self)
  }

  // MARK: Writing, by the CPU that owns the slot

  /// Claim this CPU's slot for writing. False when the slot was already
  /// written or sealed; the CPU then has nothing more to record.
  public borrowing func begin(cpu: UInt32) -> Bool {
    guard cpu < cpuCount else { return false }
    // unsafe: see the accessor invariant; the header fields are written only
    // by the CPU whose compare-and-exchange claimed the slot.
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
  public borrowing func putRegisterByte(cpu: UInt32, offset: UInt32, _ value: UInt8) -> Bool {
    guard cpu < cpuCount, offset < registerCapacity else { return false }
    // unsafe: offset is inside the slot's register bytes; the owning CPU is
    // the only writer while the slot is claimed.
    unsafe registers(cpu)[Int(offset)] = value
    if unsafe word(cpu, 4).pointee <= offset { unsafe word(cpu, 4).pointee = offset + 1 }
    return true
  }

  /// Append one return address. False once the slot's frame capacity is
  /// used; the backtrace is then truncated.
  public borrowing func appendFrame(cpu: UInt32, _ pc: UInt64) -> Bool {
    guard cpu < cpuCount else { return false }
    // unsafe: the count is below the frame capacity, so the element is
    // inside the slot; the owning CPU is the only writer.
    let count = unsafe word(cpu, 8).pointee
    guard count < frameCapacity else { return false }
    unsafe frames(cpu)[Int(count)] = pc
    unsafe word(cpu, 8).pointee = count + 1
    return true
  }

  /// Publish the slot. False when the panicking CPU sealed it first; the
  /// capture is then not part of the record.
  public borrowing func finish(cpu: UInt32, source: PanicStopSource) -> Bool {
    guard cpu < cpuCount else { return false }
    // unsafe: the source word belongs to the claimed slot; publication is
    // the release half of the reader's acquire load.
    // Only the owning CPU moves a slot out of `writing`, so a slot seen in
    // any other state here is already published or sealed and is left alone.
    guard unsafe state(cpu).pointee.loadAcquire() == PanicCaptureArea.writing else { return false }
    unsafe word(cpu, 12).pointee = UInt32(source.rawValue)
    return unsafe state(cpu).pointee.compareExchangeAcqRel(
      expected: PanicCaptureArea.writing, desired: PanicCaptureArea.complete
    ).exchanged
  }

  // MARK: Reading, by the panicking CPU

  /// True once the CPU has published its capture.
  public borrowing func isCaptured(cpu: UInt32) -> Bool {
    guard cpu < cpuCount else { return false }
    // unsafe: see the accessor invariant.
    return unsafe state(cpu).pointee.loadAcquire() == PanicCaptureArea.complete
  }

  /// Close a slot that was not published, so that a late answer cannot
  /// change what the record says. Returns the slot's final status.
  public borrowing func seal(cpu: UInt32, online: Bool) -> PanicCaptureStatus {
    guard cpu < cpuCount else { return .offline }
    let sealed = online ? PanicCaptureArea.sealedUnresponsive : PanicCaptureArea.sealedOffline
    // unsafe: see the accessor invariant; both exchanges only move a slot
    // that is not complete into a sealed state.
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
  public borrowing func status(cpu: UInt32) -> PanicCaptureStatus {
    guard cpu < cpuCount else { return .offline }
    // unsafe: see the accessor invariant; the source word is read only
    // after the acquire load observed its publication.
    switch unsafe state(cpu).pointee.loadAcquire() {
    case PanicCaptureArea.complete:
      let raw = UInt8(truncatingIfNeeded: unsafe word(cpu, 12).pointee)
      return .captured(PanicStopSource(rawValue: raw) ?? .interrupt)
    case PanicCaptureArea.sealedOffline: return .offline
    default: return .unresponsive
    }
  }

  /// Architecture register bytes captured for the CPU; 0 unless captured.
  public borrowing func registerByteCount(cpu: UInt32) -> UInt32 {
    guard isCaptured(cpu: cpu) else { return 0 }
    // unsafe: published slots are immutable.
    return unsafe word(cpu, 4).pointee
  }

  public borrowing func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    guard offset < registerByteCount(cpu: cpu) else { return 0 }
    // unsafe: offset is below the published count, which is at most the capacity.
    return unsafe registers(cpu)[Int(offset)]
  }

  /// Return addresses captured for the CPU, innermost first; 0 unless captured.
  public borrowing func frameCount(cpu: UInt32) -> UInt32 {
    guard isCaptured(cpu: cpu) else { return 0 }
    // unsafe: published slots are immutable.
    return unsafe word(cpu, 8).pointee
  }

  public borrowing func frame(cpu: UInt32, index: UInt32) -> UInt64 {
    guard index < frameCount(cpu: cpu) else { return 0 }
    // unsafe: index is below the published count, which is at most the capacity.
    return unsafe frames(cpu)[Int(index)]
  }

  // MARK: The record's per-CPU register payload

  /// Bytes of the CPU's register payload in the panic record: one status
  /// byte, then the captured architecture registers. Every CPU has a payload,
  /// so a record always accounts for every CPU (§28.4) even when one could
  /// not be stopped.
  public borrowing func recordRegisterByteCount(cpu: UInt32) -> UInt32 {
    1 + registerByteCount(cpu: cpu)
  }

  /// Byte `offset` of that payload. The status byte is the stop source, or
  /// `0xFE` for an offline CPU and `0xFF` for an unresponsive one.
  public borrowing func recordRegisterByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    if offset > 0 { return registerByte(cpu: cpu, offset: offset - 1) }
    switch status(cpu: cpu) {
    case .captured(let source): return source.rawValue
    case .offline: return 0xfe
    case .unresponsive: return 0xff
    }
  }
}
