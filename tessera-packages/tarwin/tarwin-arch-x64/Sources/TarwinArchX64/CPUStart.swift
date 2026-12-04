/// Secondary-CPU startup command construction for x64. Timing, firmware
/// discovery, trampoline installation and the started CPU's publication
/// handshake belong to boot composition; these types make the architectural
/// command and mailbox bytes exact.
public struct X64StartupIPIs: Equatable, Sendable {
  public let initAssertCommand: X64InterruptCommand
  public let initDeassertCommand: X64InterruptCommand
  public let startupCommand: X64InterruptCommand
  public let startupVector: UInt8

  /// `trampolinePhysical` is the 4-KiB-aligned physical entry page executed
  /// in real mode by the target CPU. Its page number must fit the SIPI vector
  /// field; memory above 1 MiB therefore cannot be a classic SIPI trampoline.
  @_semantics("tarwin.context.any")
  public init?(trampolinePhysical: UInt64, destination: UInt32) {
    guard trampolinePhysical != 0, trampolinePhysical & 4095 == 0,
      trampolinePhysical < 1 << 20
    else { return nil }
    let vector = UInt8(trampolinePhysical >> 12)
    guard vector != 0,
      let initAssertCommand = X64InterruptCommand(
        vector: 0, deliveryMode: .initDelivery, trigger: .level,
        levelAsserted: true, destination: destination),
      let initDeassertCommand = X64InterruptCommand(
        vector: 0, deliveryMode: .initDelivery, trigger: .level,
        levelAsserted: false, destination: destination),
      let startupCommand = X64InterruptCommand(
        vector: vector, deliveryMode: .startup, trigger: .edge,
        levelAsserted: true, destination: destination)
    else { return nil }
    self.initAssertCommand = initAssertCommand
    self.initDeassertCommand = initDeassertCommand
    self.startupCommand = startupCommand
    self.startupVector = vector
  }
}

/// ACPI multiprocessor wakeup mailbox layout. The structure is exactly one
/// 4 KiB memory-resident mailbox: command at 0, APIC ID at 4, wakeup vector
/// at 8, bytes 16...2047 reserved for OS use and bytes 2048...4095 reserved
/// for firmware use.
public enum X64ACPIWakeupMailbox {
  public static let bytes = 4096
  public static let commandOffset = 0
  public static let apicIDOffset = 4
  public static let wakeupVectorOffset = 8
  public static let osReservedOffset = 16
  public static let firmwareReservedOffset = 2048
  public static let commandWake: UInt16 = 1
  public static let commandTest: UInt16 = 2

  /// Serialize a wakeup request with the command byte last in program order.
  /// The caller publishes that final store with the release ordering required
  /// by its coherent-firmware handoff and polls command becoming zero as the
  /// acknowledgment; cancellation is architecturally impossible.
  // Invariant: The guard proved the mailbox holds the whole 4096-byte page at
  // a non-nil base, and every store is at a fixed offset below 16.
  // `storeBytes` makes no alignment demand. The caller owns the firmware
  // mailbox mapping.
  @_semantics("tarwin.context.any")
  public static func encodeWakeRequest(
    into mailbox: UnsafeMutableRawBufferPointer, apicID: UInt32, entryPhysical: UInt64
  ) -> Bool {
    guard mailbox.count >= bytes, let base = mailbox.baseAddress,
      entryPhysical != 0, entryPhysical & 4095 == 0, entryPhysical < 1 << 52
    else { return false }
    unsafe base.storeBytes(of: UInt16(0), toByteOffset: commandOffset, as: UInt16.self)
    unsafe base.storeBytes(of: UInt16(0), toByteOffset: 2, as: UInt16.self)
    unsafe base.storeBytes(of: apicID.littleEndian, toByteOffset: apicIDOffset, as: UInt32.self)
    unsafe base.storeBytes(of: entryPhysical.littleEndian, toByteOffset: wakeupVectorOffset, as: UInt64.self)
    unsafe base.storeBytes(of: commandWake.littleEndian, toByteOffset: commandOffset, as: UInt16.self)
    return true
  }

  /// Decode only the architectural command/state fields for tests and boot
  /// diagnostics. Reserved bytes are intentionally not interpreted.
  // Invariant: The guard proved the mailbox holds the whole 4096-byte page at
  // a non-nil base; the three loads are at fixed offsets 0, 4 and 8, and
  // `loadUnaligned` makes no alignment demand.
  @_semantics("tarwin.context.any")
  public static func decodeCommandState(
    _ mailbox: UnsafeRawBufferPointer
  ) -> (command: UInt16, apicID: UInt32, entryPhysical: UInt64)? {
    guard mailbox.count >= bytes, let base = mailbox.baseAddress else { return nil }
    return unsafe (
      UInt16(littleEndian: base.loadUnaligned(fromByteOffset: commandOffset, as: UInt16.self)),
      UInt32(littleEndian: base.loadUnaligned(fromByteOffset: apicIDOffset, as: UInt32.self)),
      UInt64(littleEndian: base.loadUnaligned(fromByteOffset: wakeupVectorOffset, as: UInt64.self))
    )
  }
}

/// The copied 4 KiB secondary-CPU trampoline template and its embedded boot
/// fields. The template itself is privileged position-independent assembly;
/// this serializer publishes only the architectural control and composition
/// handoff words at their fixed offsets. The secondary root named by `cr3`
/// must identity-map the copied trampoline and map the kernel higher half;
/// because legacy 32-bit paging activation writes CR3 as a 32-bit register,
/// the root page itself must be below 4 GiB for the classic SIPI path
/// (decision AX-023).
public enum X64APTrampoline {
  public static let bytes = 4096
  public static let magic: UInt32 = 0x5041_5854  // "TXAP" in little-endian bytes
  public static let acpiEntryOffset: UInt64 = 0x300
  public static let statusReady: UInt64 = 1

  public static let cr0Offset = 0x08
  public static let cr3Offset = 0x10
  public static let cr4Offset = 0x18
  public static let eferOffset = 0x20
  public static let supervisorCETOffset = 0x28
  public static let shadowTokenOffset = 0x30
  public static let stackTopOffset = 0x38
  public static let perCPUBaseOffset = 0x40
  public static let entryOffset = 0x48
  public static let cpuIDOffset = 0x50
  public static let statusOffset = 0x58
  /// Kernel-half entry the copied trampoline jumps to before the
  /// composition's entry: the architecture's secondary high-half entry,
  /// which arms LASS where enumerated. It is a data word because the
  /// template is position-independent; zero selects the legacy direct jump.
  public static let highHalfEntryOffset = 0xa0

  /// Validate one complete startup publication. `la57` is the machine mode
  /// selected by boot composition and must exactly match CR4.LA57. Kernel
  /// virtual handoff addresses use that mode's canonical upper half. The
  /// shadow token is the final qword of an unused supervisor shadow stack;
  /// the assembly constructs its restore token with WRSS and activates it
  /// before the first indirect jump to kernel composition code.
  @_semantics("tarwin.context.any")
  public static func valid(
    cr0: UInt64, cr3: UInt64, cr4: UInt64, efer: UInt64,
    supervisorCET: UInt64, shadowToken: UInt64, stackTop: UInt64,
    perCPUBase: UInt64, entry: UInt64, cpuID: UInt64, la57: Bool,
    secondaryEntry: UInt64
  ) -> Bool {
    guard cr0 & X64CR0.tarwinRequired == X64CR0.tarwinRequired,
      cr0 & X64CR0.tarwinForbidden == 0,
      cr3 != 0, cr3 & 4095 == 0, cr3 < UInt64(1) << 32
    else { return false }
    let cr4Required = X64CR4.pae | X64CR4.osfxsr | X64CR4.osxmmexcpt
      | X64CR4.osxsave | X64CR4.tarwinMandatory
    guard cr4 & cr4Required == cr4Required,
      (cr4 & X64CR4.la57 != 0) == la57,
      efer & X64EFER.tarwinMandatory == X64EFER.tarwinMandatory,
      efer & X64EFER.lma == 0,
      supervisorCET == X64SupervisorCET.tarwinKernel,
      cpuID <= UInt64(UInt32.max)
    else { return false }
    return shadowToken != 0 && shadowToken & 7 == 0
      && x64CanonicalKernelAddress(shadowToken, la57: la57)
      && stackTop != 0 && stackTop & 15 == 0
      && x64CanonicalKernelAddress(stackTop, la57: la57)
      && perCPUBase != 0 && perCPUBase & 63 == 0
      && x64CanonicalKernelAddress(perCPUBase, la57: la57)
      && entry != 0
      && x64CanonicalKernelAddress(entry, la57: la57)
      && secondaryEntry != 0
      && x64CanonicalKernelAddress(secondaryEntry, la57: la57)
  }

  /// Publish the boot fields in one copied trampoline page. The caller copies
  /// the assembly template first; this method intentionally does not zero the
  /// page, because the template's code, GDT and fixed magic are part of the
  /// handoff. It clears only the startup status. Release ordering with the
  /// INIT-SIPI-SIPI or ACPI mailbox write remains composition-owned.
  // Invariant: The guard proved the trampoline holds `bytes` bytes at a non-
  // nil base, and every offset written (4 and the `…Offset` constants, each
  // at most `bytes - 8`) lies inside it. The caller owns the page and no CPU
  // is executing it.
  @_semantics("tarwin.context.any")
  public static func encode(
    into trampoline: UnsafeMutableRawBufferPointer,
    cr0: UInt64, cr3: UInt64, cr4: UInt64, efer: UInt64,
    supervisorCET: UInt64, shadowToken: UInt64, stackTop: UInt64,
    perCPUBase: UInt64, entry: UInt64, cpuID: UInt64, la57: Bool,
    secondaryEntry: UInt64
  ) -> Bool {
    guard trampoline.count >= bytes, let base = trampoline.baseAddress,
      valid(
        cr0: cr0, cr3: cr3, cr4: cr4, efer: efer,
        supervisorCET: supervisorCET, shadowToken: shadowToken,
        stackTop: stackTop, perCPUBase: perCPUBase, entry: entry,
        cpuID: cpuID, la57: la57, secondaryEntry: secondaryEntry)
    else { return false }
    @_semantics("tarwin.context.any")
    func write64(_ value: UInt64, at offset: Int) {
      unsafe base.storeBytes(of: value.littleEndian, toByteOffset: offset, as: UInt64.self)
    }
    unsafe base.storeBytes(of: magic.littleEndian, toByteOffset: 4, as: UInt32.self)
    write64(cr0, at: cr0Offset)
    write64(cr3, at: cr3Offset)
    write64(cr4, at: cr4Offset)
    write64(efer, at: eferOffset)
    write64(supervisorCET, at: supervisorCETOffset)
    write64(shadowToken, at: shadowTokenOffset)
    write64(stackTop, at: stackTopOffset)
    write64(perCPUBase, at: perCPUBaseOffset)
    write64(entry, at: entryOffset)
    write64(cpuID, at: cpuIDOffset)
    write64(0, at: statusOffset)
    write64(secondaryEntry, at: highHalfEntryOffset)
    return true
  }

  /// Decode the complete architectural handoff for tests and boot
  /// diagnostics. The far-jump scratch, GDTR scratch, GDT and template code
  /// are deliberately not interpreted here.
  // Invariant: The guard proved the trampoline holds `bytes` bytes at a non-
  // nil base before the first load, and every offset read (4 and the
  // `…Offset` constants) lies inside it; `loadUnaligned`
  // makes no alignment demand.
  @_semantics("tarwin.context.any")
  public static func decode(
    _ trampoline: UnsafeRawBufferPointer
  ) -> (
    cr0: UInt64, cr3: UInt64, cr4: UInt64, efer: UInt64,
    supervisorCET: UInt64, shadowToken: UInt64, stackTop: UInt64,
    perCPUBase: UInt64, entry: UInt64, cpuID: UInt64, status: UInt64,
    secondaryEntry: UInt64
  )? {
    guard trampoline.count >= bytes, let base = trampoline.baseAddress,
      unsafe UInt32(littleEndian: base.loadUnaligned(fromByteOffset: 4, as: UInt32.self)) == magic
    else { return nil }
    @_semantics("tarwin.context.any")
    func read64(_ offset: Int) -> UInt64 {
      unsafe UInt64(littleEndian: base.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
    }
    return (
      read64(cr0Offset), read64(cr3Offset), read64(cr4Offset), read64(eferOffset),
      read64(supervisorCETOffset), read64(shadowTokenOffset), read64(stackTopOffset),
      read64(perCPUBaseOffset), read64(entryOffset), read64(cpuIDOffset), read64(statusOffset),
      read64(highHalfEntryOffset)
    )
  }
}

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  @_extern(c, "tarwin_x64_ap_trampoline_address")
  @_semantics("tarwin.context.any")
  private func apTrampolineAddress() -> UInt64

  /// Kernel-image virtual address of the 4 KiB position-independent AP
  /// trampoline template. The boot composer copies exactly `bytes` from here
  /// into the low physical page and publishes the ACPI entry as the copy's
  /// physical base plus `acpiEntryOffset` when using the mailbox mechanism.
  @_semantics("tarwin.context.any")
  public func x64APTrampolineTemplate() -> (imageVirtualAddress: UInt64, bytes: Int, acpiEntryOffset: UInt64) {
    (apTrampolineAddress(), X64APTrampoline.bytes, X64APTrampoline.acpiEntryOffset)
  }

  @_extern(c, "tarwin_x64_secondary_high_half_entry_address")
  @_semantics("tarwin.context.any")
  private func secondaryHighHalfEntryAddress() -> UInt64

  /// Kernel-image virtual address of the architecture's first upper-half
  /// entry for a secondary CPU, the word `X64APTrampoline.encode` publishes
  /// as `secondaryEntry`. The copied trampoline jumps there before the
  /// composition's entry; it arms LASS where the machine enumerates it,
  /// which no lower-half code can do for itself.
  @_semantics("tarwin.context.any")
  public func x64SecondaryHighHalfEntry() -> UInt64 { secondaryHighHalfEntryAddress() }
#endif
