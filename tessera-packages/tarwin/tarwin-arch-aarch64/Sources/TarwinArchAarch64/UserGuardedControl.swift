#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// Enable user guarded-control-stack execution state on this CPU and publish
  /// it to the exception entry.
  ///
  /// The machine-wide feature intersection must contain FEAT_GCS. The boundary
  /// programs `GCSCRE0_EL1` to Tarwin's one user policy,
  /// `ArmInitialControlStack.control`, requires exact read-back evidence and
  /// only then sets `ArmPerCPUExceptionLayout.userGCSActive` in this CPU's
  /// control words. Before that store the entry neither captures nor restores
  /// `GCSPR_EL0`; after it every lower-level frame carries that state. False
  /// means the feature is absent from the machine-wide evidence, no per-CPU
  /// control block is installed, this CPU is inside an exception frame, or the
  /// control register did not accept the exact architectural write.
  ///
  /// Publication is a bring-up transition, not a thread operation: the
  /// composition performs it on each CPU before that CPU can first enter user
  /// mode. A frame captured before publication has no resumable user control
  /// stack pointer, so no later publication may retroactively acquire one.
  // Invariant: The caller of this `@unsafe` function vouches that TPIDR_EL1
  // holds this CPU's installed block, whose first variable is the control
  // words (`ArmPerCPUSection.control`, byte zero of every block), pinned
  // private kernel memory, and that the thread cannot move to another CPU
  // between the read of the base and the store (it runs before scheduling
  // or with migration disabled). The control block is
  // sixteen-byte aligned, so the variable is inside the block and aligned.
  @_semantics("tarwin.context.any")
  @unsafe public func armPublishUserGuardedControlStack(
    machineWideFeatures: ArmOptionalProcessorFeatures
  ) -> Bool {
    guard
      let control = unsafe UnsafeMutablePointer<ArmPerCPUControl>(
        bitPattern: UInt(armPerCPUBase()))
    else { return false }
    let current = unsafe control.pointee.userGCS
    let nesting = unsafe control.pointee.exceptionNesting
    guard
      let publication = ArmPerCPUControl.userGCSPublicationWord(
        current: current, machineWideFeatures: machineWideFeatures,
        exceptionNesting: nesting)
    else { return false }

    armWriteUserGCSControl(ArmInitialControlStack.control)
    guard armReadUserGCSControl() == ArmInitialControlStack.control else { return false }
    unsafe control.pointee.userGCS = publication
    return true
  }
#endif
