import TarwinProbe

// The kernel entry points of the probe helpers (§27.2 rule 4, PR-035): the
// addresses the helper vector holds (PR-039). Each acts on the frame of the
// hit running on this CPU, which the architecture port reports through one
// function it defines, `tarwin_probe_current_frame`: the value
// `ProbeHelperFrames.current(cpu:)` gives for the CPU it is called on. A
// helper reached with no hit running does nothing and returns zero.

@_extern(c, "tarwin_probe_current_frame")
func tarwinProbeCurrentFrame() -> UnsafeMutableRawPointer?

@inline(__always)
private func frame() -> UnsafeMutablePointer<ProbeHelperFrame>? {
  tarwinProbeCurrentFrame()?.assumingMemoryBound(to: ProbeHelperFrame.self)
}

@_cdecl("tarwin_probe_map_load")
public func tarwinProbeMapLoad(_ map: UInt64, _ element: UInt64, _ offset: UInt64, _ width: UInt64)
  -> UInt64
{
  frame()?.pointee.mapLoad(map, element, offset, width) ?? 0
}

@_cdecl("tarwin_probe_map_store")
public func tarwinProbeMapStore(
  _ map: UInt64, _ element: UInt64, _ offset: UInt64, _ width: UInt64, _ value: UInt64
) {
  frame()?.pointee.mapStore(map, element, offset, width, value)
}

@_cdecl("tarwin_probe_hash_lookup")
public func tarwinProbeHashLookup(_ map: UInt64, _ key: UInt64, _ missing: UInt64) -> UInt64 {
  frame()?.pointee.hashLookup(map, key, missing) ?? 0
}

@_cdecl("tarwin_probe_hash_insert")
public func tarwinProbeHashInsert(_ map: UInt64, _ key: UInt64, _ value: UInt64) -> UInt64 {
  frame()?.pointee.hashInsert(map, key, value) ?? 0
}

@_cdecl("tarwin_probe_hash_erase")
public func tarwinProbeHashErase(_ map: UInt64, _ key: UInt64) -> UInt64 {
  frame()?.pointee.hashErase(map, key) ?? 0
}

@_cdecl("tarwin_probe_ring_emit")
public func tarwinProbeRingEmit(
  _ map: UInt64, _ words: UInt64, _ first: UInt64, _ second: UInt64, _ third: UInt64,
  _ fourth: UInt64
) -> UInt64 {
  frame()?.pointee.ringEmit(map, words, first, second, third, fourth) ?? 0
}


/// The wide ring-emission helper entry. It is a distinct helper-vector slot
/// so small records keep the narrow six-argument fast path while records up
/// to the 256-byte ring maximum remain one atomic publication.
@_cdecl("tarwin_probe_ring_emit_wide")
public func tarwinProbeRingEmitWide(
  _ map: UInt64, _ words: UInt64, _ word0: UInt64, _ word1: UInt64, _ word2: UInt64, _ word3: UInt64, _ word4: UInt64, _ word5: UInt64, _ word6: UInt64, _ word7: UInt64, _ word8: UInt64, _ word9: UInt64, _ word10: UInt64, _ word11: UInt64, _ word12: UInt64, _ word13: UInt64, _ word14: UInt64, _ word15: UInt64, _ word16: UInt64, _ word17: UInt64, _ word18: UInt64, _ word19: UInt64, _ word20: UInt64, _ word21: UInt64, _ word22: UInt64, _ word23: UInt64, _ word24: UInt64, _ word25: UInt64, _ word26: UInt64, _ word27: UInt64, _ word28: UInt64, _ word29: UInt64, _ word30: UInt64, _ word31: UInt64
) -> UInt64 {
  frame()?.pointee.ringEmitWide(map, words, word0, word1, word2, word3, word4, word5, word6, word7, word8, word9, word10, word11, word12, word13, word14, word15, word16, word17, word18, word19, word20, word21, word22, word23, word24, word25, word26, word27, word28, word29, word30, word31) ?? 0
}

@_cdecl("tarwin_probe_packet_read")
public func tarwinProbePacketRead(_ index: UInt64, _ width: UInt64) -> UInt64 {
  frame()?.pointee.packetRead(index, width) ?? 0
}

/// The kernel entry address of `helper`, for `ProbeHelperVector.fill`.
public func probeHelperEntryAddress(_ helper: ProbeHelper) -> UInt64 {
  switch helper {
  case .mapLoad:
    let entry: @convention(c) (UInt64, UInt64, UInt64, UInt64) -> UInt64 = tarwinProbeMapLoad
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .mapStore:
    let entry: @convention(c) (UInt64, UInt64, UInt64, UInt64, UInt64) -> Void =
      tarwinProbeMapStore
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .hashLookup:
    let entry: @convention(c) (UInt64, UInt64, UInt64) -> UInt64 = tarwinProbeHashLookup
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .hashInsert:
    let entry: @convention(c) (UInt64, UInt64, UInt64) -> UInt64 = tarwinProbeHashInsert
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .hashErase:
    let entry: @convention(c) (UInt64, UInt64) -> UInt64 = tarwinProbeHashErase
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .ringEmit:
    let entry: @convention(c) (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) -> UInt64 =
      tarwinProbeRingEmit
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .packetRead:
    let entry: @convention(c) (UInt64, UInt64) -> UInt64 = tarwinProbePacketRead
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  case .ringEmitWide:
    let entry: @convention(c) (
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
      UInt64, UInt64, UInt64, UInt64
    ) -> UInt64 = tarwinProbeRingEmitWide
    return UInt64(UInt(bitPattern: unsafeBitCast(entry, to: UnsafeRawPointer.self)))
  }
}

// The entry trampoline (PR-045), defined for each architecture in
// `TarwinProbeEntryAsm`.

@_extern(c, "tarwin_probe_enter")
func tarwinProbeEnter(
  _ entry: UInt64, _ context: UnsafeRawPointer?, _ state: UnsafeMutableRawPointer
) -> UInt64

@_extern(c, "tarwin_probe_trapped")
func tarwinProbeTrapped(_ state: UnsafeMutableRawPointer)

extension ProbeHelperFrames {
  /// One hit of the image whose entry is at `entry`, through this
  /// architecture's trampoline. `shadowStack` is whether the kernel runs with
  /// a shadow stack; x64 finds that out itself.
  @inlinable
  public func run(
    _ frame: inout ProbeHelperFrame, entry: UInt64, context: UnsafeRawPointer?,
    shadowStack: Bool = false
  ) -> UInt64 {
    run(&frame, entry: entry, context: context, shadowStack: shadowStack, through: probeEnter)
  }
}

@usableFromInline let probeEnter: ProbeEntryTrampoline = tarwinProbeEnter

/// Where a trapped context resumes, and with what in its first argument
/// register, to end a probe's hit as failed.
public struct ProbeTrapResume: Equatable, Sendable {
  public let programCounter: UInt64
  public let argument: UInt64

  /// One structurally valid recovery pair transported between the probe
  /// dispatcher and an architecture trap-frame adapter. This initializer is
  /// deliberately only structural evidence: nonzero program counter and
  /// nonzero eight-byte-aligned saved-state argument. The dispatcher remains
  /// the authority that the program counter is the probe trampoline's
  /// landing pad and the argument the current hit's saved entry state;
  /// architecture frame mutation remains the authority for canonical kernel
  /// text and privilege rules.
  public init?(programCounter: UInt64, argument: UInt64) {
    guard programCounter != 0, argument != 0, argument & 7 == 0 else { return nil }
    self.programCounter = programCounter
    self.argument = argument
  }

  /// Resume at the trampoline's landing routine with a hit's saved state.
  init(state: UnsafeMutableRawPointer) {
    let landing: @convention(c) (UnsafeMutableRawPointer) -> Void = tarwinProbeTrapped
    programCounter = UInt64(UInt(bitPattern: unsafeBitCast(landing, to: UnsafeRawPointer.self)))
    argument = UInt64(UInt(bitPattern: state))
  }
}

/// For the architecture's trap handler, before it treats a kernel-mode trap
/// as fatal: nil when the trap at `programCounter` on `cpu` is not a probe's.
/// Otherwise the handler sets the trapped context's program counter and first
/// argument register to the answer, leaves its stack pointer and interrupt
/// state alone, clears any pending landing-pad expectation (BTYPE, the
/// indirect-branch tracker, ELP) and returns from the trap.
public func probeTrapResume(
  programCounter: UInt64, cpu: UInt64, extents: borrowing ProbeImageExtents,
  frames: borrowing ProbeHelperFrames
) -> ProbeTrapResume? {
  guard let state = frames.trapped(programCounter: programCounter, cpu: cpu, extents: extents)
  else { return nil }
  return ProbeTrapResume(state: state)
}
