// Entering a probe image so that a trap inside it ends the hit instead of the
// kernel (§27.2 rule 4, PR-042, PR-045).
//
// The dispatcher calls the image through the architecture's entry trampoline
// (`TarwinProbeEntryAsm`), which first saves what a return from that call
// must restore. A trap whose program counter lies inside a pinned image is
// then resumed at the trampoline's landing routine with the saved state, and
// the dispatcher sees the trampoline return the failed word.

/// What the entry trampoline saves before it calls the image: the
/// callee-saved registers, the stack pointer and the shadow stack pointer.
/// Sixteen words whose layout belongs to the trampoline.
public struct ProbeEntryState {
  @usableFromInline
  var words:
    (
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64,
      UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64
    ) = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

  /// `shadowStack` says whether the kernel is running with a shadow stack
  /// the trampoline has to keep balanced (AArch64 GCS, RISC-V Zicfiss). x64
  /// reads that from the processor.
  @inlinable
  public init(shadowStack: Bool) {
    words.15 = shadowStack ? 1 : 0
  }
}

/// The architecture's entry trampoline: call the image entry at the first
/// argument with the context in the second, saving the return state in the
/// third.
public typealias ProbeEntryTrampoline =
  @convention(c) (UInt64, UnsafeRawPointer?, UnsafeMutableRawPointer) -> UInt64

extension ProbeHelperFrames {
  /// One hit of the image whose entry is at `entry`, called with `context`
  /// through `trampoline`. Gives the word the hook point decodes: what the
  /// image returned, or the failed word when a helper faulted, the image
  /// trapped, or the CPU has no slot (in which case the image is not entered).
  @inlinable
  public func run(
    _ frame: inout ProbeHelperFrame, entry: UInt64, context: UnsafeRawPointer?,
    shadowStack: Bool, through trampoline: ProbeEntryTrampoline
  ) -> UInt64 {
    var state = ProbeEntryState(shadowStack: shadowStack)
    return withUnsafeMutablePointer(to: &state) { state in
      frame.entryState = state
      let word = run(&frame) { trampoline(entry, context, UnsafeMutableRawPointer(state)) }
      frame.entryState = nil
      return word
    }
  }

  /// For the architecture's trap handler: the saved entry state of the hit
  /// that trapped at `programCounter` on `cpu`, or nil when the trap is not a
  /// probe's (the program counter lies in no pinned image, or no hit entered
  /// through the trampoline is running there) and is handled as any other
  /// kernel trap. A non-nil answer marks the hit failed; the handler resumes
  /// the trapped context at the trampoline's landing routine with the state
  /// in the first argument register.
  @inlinable
  public func trapped(
    programCounter: UInt64, cpu: UInt64, extents: borrowing ProbeImageExtents
  ) -> UnsafeMutableRawPointer? {
    guard extents.image(containing: programCounter) != 0, let frame = current(cpu: cpu),
      let state = frame.pointee.entryState
    else { return nil }
    _ = frame.pointee.fault()
    return UnsafeMutableRawPointer(state)
  }

  /// The same question for a dispatcher that knows which image the hit
  /// current on `cpu` entered: nil unless `programCounter` lies in that
  /// image's text, `[textBase, textBase + textBytes)`.
  @inlinable
  public func trapped(
    programCounter: UInt64, cpu: UInt64, textBase: UInt64, textBytes: UInt64
  ) -> UnsafeMutableRawPointer? {
    guard programCounter >= textBase, programCounter - textBase < textBytes,
      let frame = current(cpu: cpu), let state = frame.pointee.entryState
    else { return nil }
    _ = frame.pointee.fault()
    return UnsafeMutableRawPointer(state)
  }
}
