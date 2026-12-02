#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_rv64_context_init")
  private func contextInit(_ context: UInt64, _ stackTop: UInt64, _ entry: UInt64, _ argument: UInt64, _ shadowSP: UInt64)
  @_extern(c, "tarwin_rv64_context_switch")
  private func contextSwitch(_ save: UInt64, _ restore: UInt64)
  @_extern(c, "tarwin_rv64_sret_frame")
  private func sretFrame(_ frame: UInt64, _ exceptionTop: UInt64)
  @_extern(c, "tarwin_rv64_write_satp")
  private func writeSatp(_ value: UInt64)
  @_extern(c, "tarwin_rv64_write_stvec")
  private func writeStvec(_ value: UInt64)
  @_extern(c, "tarwin_rv64_install_percpu_base")
  private func installPerCPUBaseAssembly(_ value: UInt64)
  @_extern(c, "tarwin_rv64_read_tp")
  private func readThreadPointer() -> UInt64
  @_extern(c, "tarwin_rv64_sfence_vma")
  private func sfenceVma(_ rs1: UInt64, _ rs2: UInt64)
  @_extern(c, "tarwin_rv64_sinval_vma")
  private func sinvalVma(_ rs1: UInt64, _ rs2: UInt64)
  @_extern(c, "tarwin_rv64_read_time")
  private func readTime() -> UInt64
  @_extern(c, "tarwin_rv64_read_vlenb")
  private func readVectorLengthBytes() -> UInt64
  @_extern(c, "tarwin_rv64_write_stimecmp")
  private func writeSupervisorTimeCompare(_ value: UInt64)

  @unsafe public func initializeRv64MachineContext(
    _ context: UInt64, stackTop: UInt64, entry: UInt64, argument: UInt64, shadowSP: UInt64
  ) {
    precondition(context != 0 && context & UInt64(Rv64MachineContextLayout.alignment - 1) == 0)
    precondition(stackTop != 0 && stackTop & 15 == 0)
    precondition(entry != 0)
    precondition(shadowSP != 0 && shadowSP & 7 == 0)
    contextInit(context, stackTop, entry, argument, shadowSP)
  }

  @unsafe public func switchRv64MachineContext(save: UInt64, restore: UInt64) {
    precondition(save != 0 && save & UInt64(Rv64MachineContextLayout.alignment - 1) == 0)
    precondition(restore != 0 && restore & UInt64(Rv64MachineContextLayout.alignment - 1) == 0)
    contextSwitch(save, restore)
  }

  @unsafe public func enterRv64UserFrame(frame: UInt64, exceptionTop: UInt64) -> Never {
    precondition(frame != 0 && frame & UInt64(Rv64TrapLayout.alignment - 1) == 0)
    precondition(exceptionTop != 0 && exceptionTop & 15 == 0)
    sretFrame(frame, exceptionTop)
    preconditionFailure("tarwin_rv64_sret_frame returned")
  }

  @unsafe public func activateRv64UserRoot(
    rootPhysical: UInt64, asid: UInt16, sv57: Bool = false
  ) -> Bool {
    let encoded = sv57
      ? Rv64Satp.sv57(rootPhysical: rootPhysical, asid: asid)
      : Rv64Satp.sv48(rootPhysical: rootPhysical, asid: asid)
    guard let satp = encoded else { return false }
    writeSatp(satp)
    return true
  }

  /// Activate a finished root in the Sv48/Sv57 mode selected when its tables
  /// were built. The composition owns ASID allocation, root lifetime and the
  /// invalidation evidence required before reuse.
  @unsafe public func activateRv64UserRoot(
    _ root: borrowing RvFinishedUserRoot, asid: UInt16
  ) -> Bool {
    guard let satp = root.satp(asid: asid) else { return false }
    writeSatp(satp)
    return true
  }

  @unsafe public func installRv64TrapVector(address: UInt64, sv57: Bool = false) -> Bool {
    guard rvTrapVectorValid(address, sv57: sv57) else { return false }
    writeStvec(address)
    return true
  }

  /// Install the kernel-mode per-CPU discipline of §8.4: `tp` names the
  /// block and `sscratch` is zero while any kernel text can trap. The user
  /// transition primitive publishes the same base in `sscratch` itself.
  @unsafe public func installRv64PerCPUBase(_ address: UInt64) -> Bool {
    guard address != 0, address & 15 == 0 else { return false }
    installPerCPUBaseAssembly(address)
    return readThreadPointer() == address
  }

  /// Whole-address-space or whole-ASID invalidation is SFENCE.VMA even on a
  /// Svinval machine: SINVAL.VMA covers leaf translations only.
  @unsafe public func invalidateRv64Translations(
    va: UInt64, asid: UInt16, sv57: Bool = false
  ) -> Bool {
    guard let operands = rvSfenceVmaOperands(va: va, asid: asid, sv57: sv57) else { return false }
    sfenceVma(operands.rs1, operands.rs2)
    return true
  }

  /// Invalidate exactly one published leaf using mandatory Svinval when the
  /// machine supplies it. Shootdown coordination remains composition work.
  /// `sv57` must carry the active translation mode: without it an otherwise
  /// valid Sv57 user address above the Sv48 low half would be rejected here.
  @unsafe public func invalidateRv64LeafTranslation(
    va: UInt64, asid: UInt16, svinval: Bool = true, sv57: Bool = false
  ) -> Bool {
    guard let invalidation = rvLeafVmaInvalidation(
      va: va, asid: asid, svinval: svinval, sv57: sv57)
    else { return false }
    switch invalidation.operation {
    case .sinvalVma: sinvalVma(invalidation.rs1, invalidation.rs2)
    case .sfenceVma: sfenceVma(invalidation.rs1, invalidation.rs2)
    }
    return true
  }

  public func rv64TimeCounter() -> UInt64 { readTime() }

  /// Architectural bytes in one vector register on this hart. The SMP boot
  /// composition reads this on every hart and rejects a non-uniform or
  /// malformed value before threads can migrate (decision AR-022).
  public func rv64VectorLengthBytes() -> UInt64 { readVectorLengthBytes() }

  /// Program the Sstc supervisor timer comparator with one architectural
  /// time-counter value. Deadline policy and tickless accounting belong to
  /// the scheduler composition; the CSR accepts the raw counter domain.
  public func rv64WriteSupervisorTimeCompare(_ value: UInt64) {
    writeSupervisorTimeCompare(value)
  }
#endif
