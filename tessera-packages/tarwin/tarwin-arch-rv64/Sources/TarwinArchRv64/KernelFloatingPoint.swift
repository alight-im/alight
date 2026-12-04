/// Storage layout for the standalone ordinary floating-point/vector copies
/// used by a §12.10 `@KernelFloatingPoint` bracket. Scalar FP state and the
/// vector-control words have fixed offsets; the v0...v31 area is machine-
/// dependent because rv64.base makes RVV mandatory while leaving VLEN to the
/// hart. The layout is independent of machine contexts and user trap frames.
public enum Rv64KernelFloatingPointLayout {
  public static let f0 = 0
  public static let floatingPointBytes = 256
  public static let fcsr = 256
  public static let vectorType = 264
  public static let vectorLength = 272
  public static let vectorStart = 280
  public static let vectorCSR = 288
  public static let vectorLengthBytes = 296
  public static let vectorRegisters = 320
  public static let fixedHeaderBytes = 320
  public static let alignment = 64

  @_semantics("tarwin.context.any")
  public static func size(vlenb: UInt64) -> Int? {
    guard let vectorBytes = Rv64MachineContextLayout.vectorRegisterBytes(vlenb: vlenb),
      vectorBytes <= UInt64(Int.max - fixedHeaderBytes)
    else { return nil }
    return fixedHeaderBytes + Int(vectorBytes)
  }

  @_semantics("tarwin.context.any")
  public static func validStorage(address: UInt64, count: Int, vlenb: UInt64) -> Bool {
    size(vlenb: vlenb).map { count >= $0 } == true
      && address != 0 && address & UInt64(alignment - 1) == 0
  }
}

/// One hart's frames for `@KernelFloatingPoint` brackets (Tarwin §8.1 rule
/// 2, §12.10 rule 2): the architecture side of the scheduler's
/// `saveUserFPForKernel(thread:depth:)` and
/// `restoreUserFPForKernel(thread:depth:)`.
///
/// A bracket at nesting level `depth` owns frame `depth` of the hart it runs
/// on. `enter` copies the live registers into the frame and gives the kernel
/// code that follows the reset control state; `leave` puts the frame back.
/// Frame zero therefore holds what the hart held before any kernel
/// floating-point code ran, which is the state that must be live again before
/// a return toward user execution, and every deeper frame holds the state of
/// the kernel function the bracket interrupted or was called from. The trap
/// path saves f0 to f31 and fcsr of what it interrupts and no vector
/// register, so a handler that runs vector code has no other place to keep
/// the interrupted code's v0 to v31.
///
/// The all-zero pattern of the value is a lane without frames, which refuses
/// every bracket, so a composition may declare it as a per-CPU variable and
/// fill it in when the hart's frame memory exists. The scheduler decides
/// which level a bracket has and keeps the order last in, first out; the
/// lane only refuses a level it has no frame for.
public struct Rv64KernelFloatingPointLane: Equatable, Sendable {
  /// Address of frame zero; the frames follow one another upward.
  public private(set) var storage: UInt64
  /// Nesting levels the lane has a frame for.
  public private(set) var frames: Int
  /// The hart's vector register width in bytes, the `vlenb` CSR.
  public private(set) var vlenb: UInt64

  /// Bytes from one frame to the next on a hart of this vector width: the
  /// frame rounded up to the frame alignment. Nil for a width that is not a
  /// power of two or whose frame cannot be stated.
  @_semantics("tarwin.context.any")
  public static func frameBytes(vlenb: UInt64) -> Int? {
    let alignment = Rv64KernelFloatingPointLayout.alignment
    guard let size = Rv64KernelFloatingPointLayout.size(vlenb: vlenb),
      size <= Int.max - (alignment - 1)
    else { return nil }
    return (size + alignment - 1) & ~(alignment - 1)
  }

  /// Bytes of pinned, 64-byte aligned private kernel memory a lane of
  /// `frames` levels needs; nil for no level or a count that cannot be
  /// stated.
  @_semantics("tarwin.context.any")
  public static func bytes(frames: Int, vlenb: UInt64) -> Int? {
    guard frames > 0, let frame = frameBytes(vlenb: vlenb) else { return nil }
    let (bytes, overflow) = frames.multipliedReportingOverflow(by: frame)
    return overflow ? nil : bytes
  }

  /// A lane over `count` bytes at `storage`. Nil unless the memory is
  /// aligned, does not wrap the address space and holds `frames` whole
  /// frames.
  @_semantics("tarwin.context.any")
  public init?(storage: UInt64, count: Int, frames: Int, vlenb: UInt64) {
    guard let needed = Self.bytes(frames: frames, vlenb: vlenb), count >= needed,
      Rv64KernelFloatingPointLayout.validStorage(address: storage, count: needed, vlenb: vlenb),
      storage <= UInt64.max - UInt64(needed)
    else { return nil }
    self.storage = storage
    self.frames = frames
    self.vlenb = vlenb
  }

  /// The frame of nesting level `depth`, or nil for a level the lane does
  /// not have.
  @_semantics("tarwin.context.any")
  public func frame(_ depth: Int) -> UInt64? {
    guard depth >= 0, depth < frames, let stride = Self.frameBytes(vlenb: vlenb) else {
      return nil
    }
    return storage + UInt64(depth) * UInt64(stride)
  }
}

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_fp_save")
  @_semantics("tarwin.context.any")
  private func rvFPSave(_ storage: UInt64, _ vlenb: UInt64)

  @_extern(c, "tarwin_rv64_fp_restore")
  @_semantics("tarwin.context.any")
  private func rvFPRestore(_ storage: UInt64, _ vlenb: UInt64)

  @_extern(c, "tarwin_rv64_fp_kernel_defaults")
  @_semantics("tarwin.context.any")
  private func rvFPKernelDefaults()

  extension Rv64KernelFloatingPointLane {
    /// Begin the bracket of nesting level `depth` on the running hart: f0 to
    /// f31, fcsr, v0 to v31 and the vector control state go to the level's
    /// frame, and the code that follows runs with fcsr, vcsr and vstart zero
    /// whatever the interrupted code had chosen. False, with nothing changed,
    /// for a level the lane has no frame for; the caller must then execute
    /// no floating-point or vector instruction.
    ///
    /// The copy and the control writes run with interrupts off and the
    /// enable is put back before returning, so an interrupt whose handler
    /// opens a bracket of its own meets either the state before this call
    /// or a complete frame.
    // Invariant: `frame` answers only addresses inside the memory the
    // initializer checked for `frames` whole 64-byte-aligned frames of this
    // vector width, and the save routine stops the hart rather than write
    // if the hart's own `vlenb` is not the lane's. The caller of this
    // `@unsafe` function vouches that the lane is this hart's, that its
    // memory is pinned private kernel memory, that the thread cannot move
    // to another hart before the matching `leave`, and that no bracket at
    // this level is open.
    @_semantics("tarwin.context.any")
    @unsafe public func enter(depth: Int) -> Bool {
      guard let frame = frame(depth) else { return false }
      let token = rv64MaskInterrupts()
      rvFPSave(frame, vlenb)
      rvFPKernelDefaults()
      rv64RestoreInterrupts(token)
      return true
    }

    /// End the bracket of nesting level `depth`: every register `enter`
    /// saved is live again, bit for bit, and nothing the bracket's code left
    /// in a floating-point, vector, control or status register survives.
    /// False for a level the lane has no frame for.
    // Invariant: As for `enter`; the caller of this `@unsafe` function also
    // vouches that the frame was written by the matching `enter` and that
    // every deeper bracket has ended.
    @_semantics("tarwin.context.any")
    @unsafe public func leave(depth: Int) -> Bool {
      guard let frame = frame(depth) else { return false }
      let token = rv64MaskInterrupts()
      rvFPRestore(frame, vlenb)
      rv64RestoreInterrupts(token)
      return true
    }
  }

  /// Save the live ordinary scalar-FP and complete RVV register set into
  /// pinned private kernel storage. This is only the copy primitive: the
  /// scheduler's bracket owns interrupt exclusion, nesting, lane identity and
  /// the obligation to restore before returning toward the execution lane.
  @_semantics("tarwin.context.any")
  @unsafe public func saveRv64KernelFloatingPointState(
    storage: UInt64, count: Int, vlenb: UInt64
  ) -> Bool {
    guard Rv64KernelFloatingPointLayout.validStorage(
      address: storage, count: count, vlenb: vlenb)
    else { return false }
    rvFPSave(storage, vlenb)
    return true
  }

  /// Restore one state previously saved by `saveRv64KernelFloatingPointState`
  /// on a hart with the same uniform VLEN. User frames remain owned by trap
  /// entry/exit rather than this bracket.
  @_semantics("tarwin.context.any")
  @unsafe public func restoreRv64KernelFloatingPointState(
    storage: UInt64, count: Int, vlenb: UInt64
  ) -> Bool {
    guard Rv64KernelFloatingPointLayout.validStorage(
      address: storage, count: count, vlenb: vlenb)
    else { return false }
    rvFPRestore(storage, vlenb)
    return true
  }
#endif
