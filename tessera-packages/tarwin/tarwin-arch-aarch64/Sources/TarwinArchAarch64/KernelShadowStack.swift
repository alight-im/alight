/// The kernel's guarded control stacks (Tarwin §8.3: "a shadow stack ...
/// aarch64 GCS when present ... beside it", and "Interrupts and exceptions
/// run on per-CPU stacks of the same size"; decision AA-062).
///
/// A value is the proof a CPU needs to turn its guarded control stack on:
/// the machine has FEAT_GCS on every CPU, the kernel root uses the guarded
/// permission layout, and two disjoint extents, the running thread's shadow
/// stack and this CPU's exception shadow stack, are each mapped page for
/// page with the shadow-stack permission and have an unmapped guard page
/// below. `enter` then continues the CPU on them.
///
/// Afterwards every kernel call pushes its return address and every return
/// is compared with it; the scheduler switches threads with
/// `switchArmMachineContextGCS`, whose saved pointer is each thread's own
/// (`ArmKernelThreadStack.initialShadowPointer` for a new one); and the
/// exception entry keeps the interrupted pointer in the trap frame
/// (`ArmTrapFrame.kernelGCSPointer`) and runs a CPU's first-level exception
/// on the exception shadow stack.
public struct ArmKernelShadowStacks: Sendable {
  public static let pageBytes: UInt64 = 16384
  /// GCSCR_EL2 of a kernel on a guarded control stack: PCRSEL (calls push,
  /// returns pop) and RVCHKEN (a return is compared with the popped entry).
  /// PUSHMEn and STREn stay clear, so no instruction but a call writes an
  /// entry; EXLOCKEN stays clear, because the exit path writes ELR_EL2 and
  /// SPSR_EL2 from the trap frame it owns.
  public static let control: UInt64 = 0x21

  public let thread: Range<UInt64>
  public let exception: Range<UInt64>

  /// The empty stack: the next call pushes into the highest entry.
  @_semantics("tarwin.context.any")
  public var threadPointer: UInt64 { thread.upperBound }
  @_semantics("tarwin.context.any")
  public var exceptionPointer: UInt64 { exception.upperBound }

  /// Whether a machine runs its kernel on guarded control stacks at all:
  /// every CPU has FEAT_GCS and the kernel root can express the permission.
  @_semantics("tarwin.context.any")
  public static func admitted(
    machineWideFeatures: ArmOptionalProcessorFeatures, layout: ArmPermissionLayout
  ) -> Bool {
    machineWideFeatures.contains(.gcs) && layout == .guarded
  }

  @_semantics("tarwin.context.any")
  static func wellFormed(
    _ thread: Range<UInt64>, _ exception: Range<UInt64>,
    kernelBase: UInt64
  ) -> Bool {
    let page = pageBytes
    return thread.lowerBound >= kernelBase + page
      && exception.lowerBound >= kernelBase + page
      && !thread.isEmpty && !exception.isEmpty
      && (thread.lowerBound | thread.upperBound | exception.lowerBound | exception.upperBound)
        & (page - 1) == 0
      // Each guard page belongs to its stack's reservation.
      && !(thread.lowerBound - page..<thread.upperBound).overlaps(
        exception.lowerBound - page..<exception.upperBound)
  }

  /// Prove both extents in the unpublished kernel root. `threadPhysical` and
  /// `exceptionPhysical` are the first frames of contiguous backing.
  @_semantics("tarwin.context.any")
  public init?(
    tables: borrowing ArmKernelTranslation, machineWideFeatures: ArmOptionalProcessorFeatures,
    thread: Range<UInt64>, threadPhysical: UInt64,
    exception: Range<UInt64>, exceptionPhysical: UInt64
  ) {
    let page = Self.pageBytes
    guard Self.admitted(machineWideFeatures: machineWideFeatures, layout: tables.layout),
      Self.wellFormed(
        thread, exception, kernelBase: armKernelHalfBase(format: tables.format)),
      threadPhysical <= UInt64.max - (thread.upperBound - thread.lowerBound),
      exceptionPhysical <= UInt64.max - (exception.upperBound - exception.lowerBound),
      !(threadPhysical..<threadPhysical + (thread.upperBound - thread.lowerBound)).overlaps(
        exceptionPhysical..<exceptionPhysical + (exception.upperBound - exception.lowerBound)),
      tables.isGuard(thread.lowerBound - page), tables.isGuard(exception.lowerBound - page)
    else { return nil }
    var offset: UInt64 = 0
    while offset < thread.upperBound - thread.lowerBound {
      guard tables.mapsShadowStackPage(thread.lowerBound + offset, physical: threadPhysical + offset)
      else { return nil }
      offset += page
    }
    offset = 0
    while offset < exception.upperBound - exception.lowerBound {
      guard
        tables.mapsShadowStackPage(
          exception.lowerBound + offset, physical: exceptionPhysical + offset)
      else { return nil }
      offset += page
    }
    self.thread = thread
    self.exception = exception
  }

  /// For stacks mapped in the live root, which no unpublished table writer
  /// describes: a secondary CPU's, or a thread other than the first.
  // Invariant: Nothing is dereferenced here. The caller of this `@unsafe`
  // initializer vouches for what the checked one proves from the tables:
  // FEAT_GCS on every CPU, the guarded layout, and both extents mapped page
  // for page with `armKernelShadowStackPage` above an unmapped guard page.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    uncheckedThread thread: Range<UInt64>, exception: Range<UInt64>,
    format: ArmDescriptorFormat
  ) {
    guard Self.wellFormed(
      thread, exception, kernelBase: armKernelHalfBase(format: format))
    else { return nil }
    self.thread = thread
    self.exception = exception
  }
}

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_semantics("tarwin.context.any")
  @_extern(c, "tarwin_aarch64_gcs_enter")
  private func gcsEnter(
    _ thread: UInt64, _ exception: UInt64, _ continuation: UInt64, _ argument: UInt64,
    _ stackTop: UInt64
  ) -> UInt64

  extension ArmKernelShadowStacks {
    /// Turn this CPU's guarded control stack on and continue at
    /// `continuation` with `argument`, on the thread's shadow stack and with
    /// the stack pointer at `stackTop`. It returns, false and with nothing
    /// changed, only when the CPU has no per-CPU block, is inside an
    /// exception, or `stackTop` is not sixteen-byte aligned. Otherwise it
    /// does not return and `continuation` must not either: the callers'
    /// frames have no entries on the new stack, so they are abandoned, as
    /// `armEnableTranslation` abandons its caller's. The continuation is a
    /// C-convention function with a BTI landing pad, as every kernel
    /// function compiled with branch protection has.
    // Invariant: The value proves, or its unchecked creator vouched, that
    // both pointers lie in mapped shadow-stack storage of this kernel; the
    // caller of this `@unsafe` function vouches that the extents are this
    // thread's and this CPU's alone, that `continuation` is the address of
    // kernel code that does not return, and that `stackTop` is the top of a
    // kernel stack nothing else will use (the caller's own, whose frames it
    // gives up, or a fresh one).
    @_semantics("tarwin.context.any")
    @unsafe public func enter(continuation: UInt64, stackTop: UInt64, argument: UInt64) -> Bool {
      gcsEnter(threadPointer, exceptionPointer, continuation, argument, stackTop) != 0
    }
  }

  /// Whether this CPU's kernel runs on a guarded control stack: what selects
  /// `switchArmMachineContextGCS` over `switchArmMachineContext`.
  // Invariant: TPIDR_EL1 is zero or the base `armInstallPerCPUBase` accepted,
  // a pinned sixteen-byte aligned block whose first words are the control
  // words; the read is of one of them.
  @_semantics("tarwin.context.any")
  public func armKernelShadowStackActive() -> Bool {
    guard let words = unsafe UnsafePointer<UInt64>(bitPattern: UInt(armPerCPUBase())) else {
      return false
    }
    return unsafe words[ArmPerCPUExceptionLayout.userGCS / 8]
      & ArmPerCPUExceptionLayout.kernelGCSActive != 0
  }
#endif
