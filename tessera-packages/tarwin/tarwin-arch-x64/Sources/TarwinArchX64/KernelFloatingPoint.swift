/// Storage layout for the standalone ordinary floating-point/vector copies
/// used by a §12.10 `@KernelFloatingPoint` bracket. The image is independent
/// of machine contexts and user trap frames so nested kernel use cannot alias
/// scheduler switch state. It is the standard (non-compacted) XSAVE image for
/// Tarwin's eager x87/SSE/AVX mask.
public enum X64KernelFloatingPointLayout {
  public static let xsave = 0
  public static let size = 1024
  public static let alignment = 64
  public static let eagerXSaveMask = X64MachineContextLayout.eagerXSaveMask

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int) -> Bool {
    count >= size && address != 0 && address & UInt64(alignment - 1) == 0
  }
}

/// What one frame of a `@KernelFloatingPoint` bracket holds on this machine:
/// the XSAVE components kernel vector code can change, and the bytes of
/// their standard-format image.
///
/// A VEX-encoded instruction clears bits 511:256 of the register it writes,
/// so on a machine whose XCR0 has the AVX-512 components a frame of x87, SSE
/// and AVX alone would give back a thread's ZMM registers with their upper
/// halves gone. The value is therefore made from the XCR0 the kernel runs
/// under: it covers every vector component enabled there, and nothing else
/// (APX's general registers and AMX's tiles are not vector state kernel code
/// compiled for general-purpose registers can reach from a bracket).
public struct X64KernelFloatingPointState: Equatable, Sendable {
  /// XSAVE requested-feature bitmap of a frame.
  public let mask: UInt64
  /// Bytes of one frame, a multiple of the XSAVE alignment.
  public let frameBytes: Int

  /// A machine whose XCR0 has x87, SSE and AVX and no AVX-512 component.
  public static let ordinary = X64KernelFloatingPointState(
    mask: x64XSaveOrdinaryComponentMask, frameBytes: X64KernelFloatingPointLayout.size)

  @_semantics("tarwin.context.any")
  private init(mask: UInt64, frameBytes: Int) {
    self.mask = mask
    self.frameBytes = frameBytes
  }

  /// The frame of a kernel that runs under `xcr0`. `avx512` is the machine's
  /// CPUID leaf 0xD evidence for the AVX-512 components and is required
  /// exactly when `xcr0` has them. Nil for an XCR0 without the whole
  /// ordinary set, with part of the AVX-512 set, with AVX-512 and no
  /// evidence, or for an image too large to state.
  @_semantics("tarwin.context.any")
  public init?(xcr0: UInt64, avx512: X64AVX512StorageLayout?) {
    guard xcr0 & x64XSaveOrdinaryComponentMask == x64XSaveOrdinaryComponentMask else {
      return nil
    }
    let wide = xcr0 & x64XSaveAVX512ComponentMask
    if wide == 0 {
      self = .ordinary
      return
    }
    let alignment = UInt64(X64KernelFloatingPointLayout.alignment)
    guard wide == x64XSaveAVX512ComponentMask, let avx512,
      avx512.storageBytes <= UInt64(Int.max) - alignment
    else { return nil }
    mask = x64XSaveEagerAVX512Mask
    frameBytes = Int((avx512.storageBytes + alignment - 1) & ~(alignment - 1))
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
/// The all-zero pattern of the value is a lane without frames, which refuses
/// every bracket, so a composition may declare it as a per-CPU variable
/// (`X64PerCPUSection.declare`) and fill it in when the CPU's frame memory
/// exists. The scheduler decides which level a bracket has and keeps the
/// order last in, first out; the lane only refuses a level it has no frame
/// for.
public struct X64KernelFloatingPointLane: Equatable, Sendable {
  /// Address of frame zero; the frames follow one another upward.
  public private(set) var storage: UInt64
  /// Nesting levels the lane has a frame for.
  public private(set) var frames: Int
  /// What each frame holds.
  public private(set) var state: X64KernelFloatingPointState

  /// Bytes of pinned, 64-byte aligned private kernel memory a lane of
  /// `frames` levels needs; nil for no level or a count that cannot be
  /// stated.
  @_semantics("tarwin.context.any")
  public static func bytes(frames: Int, state: X64KernelFloatingPointState) -> Int? {
    guard frames > 0, state.frameBytes > 0 else { return nil }
    let (bytes, overflow) = frames.multipliedReportingOverflow(by: state.frameBytes)
    return overflow ? nil : bytes
  }

  /// A lane over `count` bytes at `storage`. Nil unless the memory is
  /// aligned, does not wrap the address space and holds `frames` whole
  /// frames.
  @_semantics("tarwin.context.any")
  public init?(storage: UInt64, count: Int, frames: Int, state: X64KernelFloatingPointState) {
    guard let needed = Self.bytes(frames: frames, state: state), count >= needed,
      X64KernelFloatingPointLayout.validStorage(address: storage, count: needed),
      state.frameBytes & (X64KernelFloatingPointLayout.alignment - 1) == 0,
      storage <= UInt64.max - UInt64(needed)
    else { return nil }
    self.storage = storage
    self.frames = frames
    self.state = state
  }

  /// The frame of nesting level `depth`, or nil for a level the lane does
  /// not have.
  @_semantics("tarwin.context.any")
  public func frame(_ depth: Int) -> UInt64? {
    guard depth >= 0, depth < frames else { return nil }
    return storage + UInt64(depth) * UInt64(state.frameBytes)
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_fp_kernel_defaults")
  @_semantics("tarwin.context.any")
  private func x64FPKernelDefaults()

  @_extern(c, "tarwin_x64_xsave_mask")
  @_semantics("tarwin.context.any")
  private func x64FPSaveMask(_ storage: UInt64, _ mask: UInt64)

  @_extern(c, "tarwin_x64_xrstor_mask")
  @_semantics("tarwin.context.any")
  private func x64FPRestoreMask(_ storage: UInt64, _ mask: UInt64)

  extension X64KernelFloatingPointLane {
    /// Begin the bracket of nesting level `depth` on the running CPU: the
    /// live x87, SSE and AVX state, and the AVX-512 state where the lane's
    /// frames hold it, goes to the level's frame, and the code that follows
    /// runs with MXCSR and the x87 control word at their reset values
    /// whatever the interrupted code had chosen. False, with nothing
    /// changed, for a level the lane has no frame for; the caller must then
    /// execute no floating-point instruction.
    ///
    /// The copy and the control writes run with maskable interrupts off and
    /// the flag is put back before returning, so an interrupt whose handler
    /// opens a bracket of its own meets either the state before this call
    /// or a complete frame.
    // Invariant: `frame` answers only addresses inside the memory the
    // initializer checked for `frames` whole 64-byte-aligned frames of
    // `state.frameBytes` bytes, at least 576, so the eight header words
    // cleared here and the image XSAVE writes for `state.mask` lie inside
    // the lane. The caller of this `@unsafe` function vouches that the lane
    // is this CPU's, that its memory is pinned private kernel memory, that
    // `state` was made from the XCR0 this CPU runs under, that the thread
    // cannot move to another CPU before the matching `leave`, and that no
    // bracket at this level is open.
    @_semantics("tarwin.context.any")
    @unsafe public func enter(depth: Int) -> Bool {
      guard let frame = frame(depth) else { return false }
      let token = x64MaskInterrupts()
      // XSAVE writes XSTATE_BV for the components asked for and nothing
      // else of the header, and XRSTOR refuses a header with any other bit
      // set: the frame's memory is not assumed to have been zero.
      let header = unsafe UnsafeMutablePointer<UInt64>(bitPattern: UInt(frame) + 512)!
      var word = 0
      while word < 8 {
        unsafe header[word] = 0
        word += 1
      }
      x64FPSaveMask(frame, state.mask)
      x64FPKernelDefaults()
      x64RestoreInterrupts(token)
      return true
    }

    /// End the bracket of nesting level `depth`: every register `enter`
    /// saved is live again, bit for bit, and nothing the bracket's code left
    /// in a vector, control or status register survives. False for a level
    /// the lane has no frame for.
    // Invariant: As for `enter`; the caller of this `@unsafe` function also
    // vouches that the frame was written by the matching `enter` and that
    // every deeper bracket has ended.
    @_semantics("tarwin.context.any")
    @unsafe public func leave(depth: Int) -> Bool {
      guard let frame = frame(depth) else { return false }
      let token = x64MaskInterrupts()
      x64FPRestoreMask(frame, state.mask)
      x64RestoreInterrupts(token)
      return true
    }
  }

  @_extern(c, "tarwin_x64_fp_save")
  @_semantics("tarwin.context.any")
  private func x64FPSave(_ storage: UInt64)

  @_extern(c, "tarwin_x64_fp_restore")
  @_semantics("tarwin.context.any")
  private func x64FPRestore(_ storage: UInt64)

  /// Save the live ordinary x87/SSE/AVX register set into pinned private
  /// kernel storage. This is only the copy primitive: the scheduler's bracket
  /// owns interrupt exclusion, nesting, lane identity and the obligation to
  /// restore before returning toward the execution lane that owns the state.
  @_semantics("tarwin.context.any")
  @unsafe public func saveX64KernelFloatingPointState(
    storage: UInt64, count: Int
  ) -> Bool {
    guard X64KernelFloatingPointLayout.validStorage(address: storage, count: count)
    else { return false }
    x64FPSave(storage)
    return true
  }

  /// Restore one state previously saved by `saveX64KernelFloatingPointState`.
  /// The caller must not use this as user-frame reconstruction; user frames
  /// remain owned by exception entry/exit.
  @_semantics("tarwin.context.any")
  @unsafe public func restoreX64KernelFloatingPointState(
    storage: UInt64, count: Int
  ) -> Bool {
    guard X64KernelFloatingPointLayout.validStorage(address: storage, count: count)
    else { return false }
    x64FPRestore(storage)
    return true
  }
#endif
