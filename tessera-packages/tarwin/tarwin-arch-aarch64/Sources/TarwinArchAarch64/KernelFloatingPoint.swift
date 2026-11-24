/// Storage layout for the standalone ordinary floating-point/vector copies
/// used by a §12.10 `@KernelFloatingPoint` bracket. The layout is independent
/// of the machine context so a nested bracket can use fixed per-thread or
/// per-CPU storage without aliasing the scheduler's switch frame.
public enum ArmKernelFloatingPointLayout {
  public static let vectors = 0
  public static let fpcr = 512
  public static let fpsr = 520
  public static let size = 528
  public static let alignment = 16

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int) -> Bool {
    count >= size && address != 0 && address & UInt64(alignment - 1) == 0
  }
}

/// One CPU's frames for `@KernelFloatingPoint` brackets (Tarwin §8.1 rule 2,
/// §12.10 rule 2): the architecture side of the scheduler's
/// `saveUserFPForKernel(thread:depth:)` and
/// `restoreUserFPForKernel(thread:depth:)`.
///
/// A bracket at nesting level `depth` owns frame `depth` of the CPU it runs
/// on. `enter` copies the live registers into the frame and gives the kernel
/// code that follows the reset control state; `leave` puts the frame back.
/// Frame zero therefore holds what the CPU held before any kernel
/// floating-point code ran, which is the state that must be live again before
/// a return toward user execution, and every deeper frame holds the state of
/// the kernel function the bracket interrupted or was called from.
///
/// The value is two words and its all-zero pattern is a lane without frames,
/// which refuses every bracket, so a composition may declare it as a per-CPU
/// variable (`ArmPerCPUSection.declare`) and fill it in when the CPU's frame
/// memory exists. The scheduler decides which level a bracket has and keeps
/// the order last in, first out; the lane only refuses a level it has no
/// frame for.
public struct ArmKernelFloatingPointLane: Equatable, Sendable {
  /// Address of frame zero; the frames follow one another upward.
  public private(set) var storage: UInt64
  /// Nesting levels the lane has a frame for.
  public private(set) var frames: Int

  /// Bytes of pinned, sixteen-byte aligned private kernel memory a lane of
  /// `frames` levels needs; nil for no level or a count that cannot be stated.
  @_semantics("tarwin.context.any")
  public static func bytes(frames: Int) -> Int? {
    guard frames > 0 else { return nil }
    let (bytes, overflow) = frames.multipliedReportingOverflow(
      by: ArmKernelFloatingPointLayout.size)
    return overflow ? nil : bytes
  }

  /// A lane over `count` bytes at `storage`. Nil unless the memory is
  /// aligned, does not wrap the address space and holds `frames` whole
  /// frames.
  @_semantics("tarwin.context.any")
  public init?(storage: UInt64, count: Int, frames: Int) {
    guard let needed = Self.bytes(frames: frames), count >= needed,
      ArmKernelFloatingPointLayout.validStorage(address: storage, count: needed),
      storage <= UInt64.max - UInt64(needed)
    else { return nil }
    self.storage = storage
    self.frames = frames
  }

  /// The frame of nesting level `depth`, or nil for a level the lane does
  /// not have.
  @_semantics("tarwin.context.any")
  public func frame(_ depth: Int) -> UInt64? {
    guard depth >= 0, depth < frames else { return nil }
    return storage + UInt64(depth) * UInt64(ArmKernelFloatingPointLayout.size)
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_aarch64_fp_kernel_defaults")
  @_semantics("tarwin.context.any")
  private func armFPKernelDefaults()

  extension ArmKernelFloatingPointLane {
    /// Begin the bracket of nesting level `depth` on the running CPU: the
    /// live q0...q31, FPCR and FPSR go to the level's frame, and the code
    /// that follows runs with FPCR and FPSR zero whatever the interrupted
    /// code had chosen. False, with nothing changed, for a level the lane
    /// has no frame for; the caller must then execute no floating-point
    /// instruction.
    ///
    /// The copy and the control write run with every maskable exception
    /// masked and the mask is put back before returning, so an interrupt
    /// whose handler opens a bracket of its own meets either the state
    /// before this call or a complete frame.
    // Invariant: `frame` answers only addresses inside the memory the
    // initializer checked for `frames` whole aligned frames, so the assembly
    // copy stores 528 bytes inside the lane. The caller of this `@unsafe`
    // function vouches that the lane is this CPU's, that its memory is
    // pinned private kernel memory, that the thread cannot move to another
    // CPU before the matching `leave`, and that no bracket at this level is
    // open.
    @_semantics("tarwin.context.any")
    @unsafe public func enter(depth: Int) -> Bool {
      guard let frame = frame(depth) else { return false }
      let mask = armMaskArchitectedExceptions()
      armFPSave(frame)
      armFPKernelDefaults()
      armRestoreArchitectedExceptionMask(mask)
      return true
    }

    /// End the bracket of nesting level `depth`: every register `enter`
    /// saved is live again, bit for bit, and nothing the bracket's code left
    /// in a vector or status register survives. False for a level the lane
    /// has no frame for.
    // Invariant: As for `enter`; the caller of this `@unsafe` function also
    // vouches that the frame was written by the matching `enter` and that
    // every deeper bracket has ended.
    @_semantics("tarwin.context.any")
    @unsafe public func leave(depth: Int) -> Bool {
      guard let frame = frame(depth) else { return false }
      let mask = armMaskArchitectedExceptions()
      armFPRestore(frame)
      armRestoreArchitectedExceptionMask(mask)
      return true
    }
  }

  @_extern(c, "tarwin_aarch64_fp_save")
  @_semantics("tarwin.context.any")
  private func armFPSave(_ storage: UInt64)

  @_extern(c, "tarwin_aarch64_fp_restore")
  @_semantics("tarwin.context.any")
  private func armFPRestore(_ storage: UInt64)

  /// Save the live ordinary q0...q31/FPCR/FPSR register set into pinned
  /// private kernel storage. This is only the copy primitive: the scheduler's
  /// bracket must first prove interrupt/nesting ownership and which user or
  /// kernel lane the saved state belongs to. `count` is caller evidence about
  /// the pinned allocation and is checked before the assembly boundary.
  @_semantics("tarwin.context.any")
  @unsafe public func saveArmKernelFloatingPointState(
    storage: UInt64, count: Int
  ) -> Bool {
    guard ArmKernelFloatingPointLayout.validStorage(address: storage, count: count)
    else { return false }
    armFPSave(storage)
    return true
  }

  /// Restore one state previously saved by `saveArmKernelFloatingPointState`.
  /// The caller must restore before any return toward the execution lane that
  /// owns the state and must not use this as a user-context reconstruction
  /// operation; user frames remain owned by exception entry/exit.
  @_semantics("tarwin.context.any")
  @unsafe public func restoreArmKernelFloatingPointState(
    storage: UInt64, count: Int
  ) -> Bool {
    guard ArmKernelFloatingPointLayout.validStorage(address: storage, count: count)
    else { return false }
    armFPRestore(storage)
    return true
  }
#endif
