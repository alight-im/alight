import TarwinPower

// The terminal-power ports (Tarwin §26.1): how `SystemShutdown`'s one
// platform operation reaches firmware on each architecture. aarch64 uses
// PSCI SYSTEM_OFF/SYSTEM_RESET, rv64 uses the SBI system-reset extension,
// and x64 uses ACPI's S5 sleep-control write or reset register. These ports
// are invoked only after the power plane has quiesced every device; they do
// not order devices, stop CPUs or decide policy.
//
// A port's false answer means no terminal effect was issued. x64 cannot know
// whether an issued ACPI write will complete, so an issued write is the point
// of no return and answers true even though the old kernel instance may run
// briefly while the platform acts on it. PSCI and SBI define that an accepted
// transition does not return, so every return is a refusal before effect.

#if !hasFeature(Embedded) || arch(arm64)
  import TarwinArchAarch64

  /// The PSCI operation of one Tarwin terminal transition. Restart uses
  /// PSCI's original SYSTEM_RESET, the architecture's complete system reset;
  /// SYSTEM_RESET2's typed/vendor forms are machine-specific evidence rather
  /// than the generic power transition.
  public enum ArmSystemPowerRequest: Equatable, Sendable {
    case powerOff
    case systemReset
  }

  @_semantics("tarwin.context.any")
  public func armSystemPowerRequest(_ kind: ShutdownKind) -> ArmSystemPowerRequest {
    switch kind {
    case .powerOff: return .powerOff
    case .restart: return .systemReset
    }
  }
#endif

#if arch(arm64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The aarch64 terminal-power port over the admitted PSCI client.
  ///
  /// PSCI SYSTEM_OFF and SYSTEM_RESET are mandatory parts of the PSCI
  /// interface floor Tarwin admits. Firmware refusing either operation is
  /// reported exactly by the architecture primitive; because an accepted
  /// operation never returns, reaching the answer path is already proof that
  /// the terminal transition was not accepted.
  public struct ArmSystemPowerPort: Sendable {
    private let client: ArmPSCIClient

    public init(client: ArmPSCIClient) {
      self.client = client
    }

    /// Ask firmware for one terminal transition. False means firmware
    /// returned a defined error or malformed word before accepting it.
    @_semantics("tarwin.context.any")
    public func perform(_ kind: ShutdownKind) -> Bool {
      switch armSystemPowerRequest(kind) {
      case .powerOff: _ = client.powerOff()
      case .systemReset: _ = client.systemReset()
      }
      return false
    }

    @_semantics("tarwin.context.any")
    public func powerOff() -> Bool { perform(.powerOff) }

    @_semantics("tarwin.context.any")
    public func restart() -> Bool { perform(.restart) }
  }
#endif

#if !hasFeature(Embedded) || arch(x86_64)
  import TarwinArchX64

  /// The directly addressable ACPI spaces a hardware-reduced sleep-control
  /// register may use here. PCI-configuration routing is not admitted: only
  /// the PCI enumerator's owner can translate it.
  public enum X64ACPISleepControlAddressSpace: UInt8, Equatable, Sendable {
    case systemMemory = 0
    case systemIO = 1
  }

  /// A validated byte-wide hardware-reduced ACPI sleep-control register.
  public struct X64ACPISleepControlRegister: Equatable, Sendable {
    public let space: X64ACPISleepControlAddressSpace
    public let address: UInt64

    @_semantics("tarwin.context.any")
    public init?(space rawSpace: UInt8, bitWidth: UInt8, bitOffset: UInt8, address: UInt64) {
      guard bitWidth == 8, bitOffset == 0, address != 0,
        let space = X64ACPISleepControlAddressSpace(rawValue: rawSpace)
      else { return nil }
      if space == .systemIO {
        guard address <= UInt64(UInt16.max) else { return nil }
      }
      self.space = space
      self.address = address
    }
  }

  /// Whether `mapped` can be composition's exact kernel virtual mapping of
  /// a physical register address. Whatever page size the memory composition
  /// used, the in-four-KiB-page offsets must agree; a zero mapping is not a
  /// kernel device-memory mapping.
  @_semantics("tarwin.context.any")
  public func x64ACPIRegisterMappingValid(physical: UInt64, mapped: UInt64) -> Bool {
    physical != 0 && mapped != 0 && (physical & 0xfff) == (mapped & 0xfff)
  }

  /// Hardware-reduced ACPI's one-byte sleep-control value. The three
  /// sleep-type bits begin at bit two and bit five is sleep enable; every
  /// other bit is zero in this write, as the extended sleep contract defines.
  @_semantics("tarwin.context.any")
  public func x64ACPIHardwareReducedSleepControl(_ sleepType: UInt8) -> UInt8? {
    guard sleepType <= 7 else { return nil }
    return sleepType << 2 | 0x20
  }

  /// The legacy PM1-control value for entering a sleep type. SLP_TYP is
  /// replaced and SLP_EN is set in the same ordered write, exactly as ACPI's
  /// sleep and soft-off sequences define; every other bit of the register
  /// read is preserved exactly.
  @_semantics("tarwin.context.any")
  public func x64ACPILegacySleepControl(
    _ sleepType: UInt8, current: UInt16
  ) -> UInt16? {
    guard sleepType <= 7 else { return nil }
    let cleared = current & ~UInt16(0x1c00 | 0x2000)
    return cleared | (UInt16(sleepType) << 10) | 0x2000
  }

  /// How one legacy PM1 control block is reached. ACPI 2.0 extended the
  /// fixed-register model beyond system I/O, so a block may be memory mapped.
  /// `accessBytes` is the GAS access width after ACPI's undefined-access
  /// fallback: one for byte access and two for word access. The memory form
  /// carries both the physical firmware address and the exact kernel virtual
  /// mapping composition proved for it; their in-page offsets must agree.
  public enum X64ACPILegacyControlAccess: Equatable, Hashable, Sendable {
    case port(UInt16, accessBytes: UInt8)
    case memory(physical: UInt64, mapped: UInt64, accessBytes: UInt8)
  }

  /// Convert one selected legacy or extended PM1-control GAS into the access
  /// the port can perform. The register must begin at bit zero and be at
  /// least the 16 bits containing SLP_TYP/SLP_EN, and its access size must
  /// name ACPI's byte or word PM1-control access (zero selects the word
  /// fallback). ACPI requires the block base to be 32-bit aligned. System I/O
  /// must fit the x64 port space without wrapping; system memory keeps the physical
  /// address as evidence beside composition's exact kernel mapping. Other
  /// spaces are outside this terminal primitive.
  @_semantics("tarwin.context.any")
  public func x64ACPILegacyControlAccess(
    space: UInt8, bitWidth: UInt8, bitOffset: UInt8, accessSize: UInt8,
    address: UInt64, mappedAddress: UInt64
  ) -> X64ACPILegacyControlAccess? {
    guard bitWidth >= 16, bitOffset == 0, address != 0 else { return nil }
    let accessBytes: UInt8
    switch accessSize {
    case 0: accessBytes = 2
    case 1, 2: accessBytes = accessSize
    default: return nil
    }
    if space == 0,
      mappedAddress == 0 || (address & 3) != 0 || (mappedAddress & 3) != 0
        || (address & 0xfff) != (mappedAddress & 0xfff)
    {
      return nil
    }
    switch space {
    case 0:
      return .memory(physical: address, mapped: mappedAddress, accessBytes: accessBytes)
    case 1:
      guard let port = UInt16(exactly: address), (port & 3) == 0 else { return nil }
      if accessBytes == 1 {
        guard port != UInt16.max, x64PortAccessValid(port &+ 1, width: 1) else { return nil }
      } else {
        guard x64PortAccessValid(port, width: 2) else { return nil }
      }
      return .port(port, accessBytes: accessBytes)
    default:
      return nil
    }
  }

  /// The GAS form of one extended PM1 control-block address, reduced to the
  /// facts this port consumes. `accessSize` chooses the byte or word access
  /// ACPI permits for PM1 control; zero is the undefined-access fallback and
  /// uses the register's natural word form.
  public struct X64ACPIGenericControlAddress: Equatable, Sendable {
    public let space: UInt8
    public let bitWidth: UInt8
    public let bitOffset: UInt8
    public let accessSize: UInt8
    public let address: UInt64

    @_semantics("tarwin.context.any")
    public init(
      space: UInt8, bitWidth: UInt8, bitOffset: UInt8, accessSize: UInt8, address: UInt64
    ) {
      self.space = space
      self.bitWidth = bitWidth
      self.bitOffset = bitOffset
      self.accessSize = accessSize
      self.address = address
    }
  }

  /// Select one PM1 control block exactly as the FADT orders its legacy and
  /// extended forms: a nonzero extended address that this port can use wins;
  /// otherwise the legacy system-port field is the fallback. A memory extended
  /// address is usable only together with composition's exact kernel mapping.
  /// Unsupported address spaces and malformed shapes make the corresponding
  /// form unusable rather than silently rewriting it.
  @_semantics("tarwin.context.any")
  public func x64SelectACPILegacyControlAccess(
    legacyPort: UInt32, extended: X64ACPIGenericControlAddress?, mappedAddress: UInt64
  ) -> X64ACPILegacyControlAccess? {
    if let extended {
      if let access = x64ACPILegacyControlAccess(
        space: extended.space, bitWidth: extended.bitWidth, bitOffset: extended.bitOffset,
        accessSize: extended.accessSize, address: extended.address, mappedAddress: mappedAddress
      ) {
        return access
      }
    }
    guard legacyPort != 0 else { return nil }
    return x64ACPILegacyControlAccess(
      space: 1, bitWidth: 16, bitOffset: 0, accessSize: 0,
      address: UInt64(legacyPort), mappedAddress: 0)
  }

  /// Compose complete legacy S5 evidence from the FADT-shaped legacy and
  /// extended addresses of both PM1 blocks. PM1a must be usable. If PM1b is
  /// described in either form it must also be usable: silently dropping a
  /// described partition would write only half of one logical register. A
  /// wholly absent PM1b is the valid single-block form. The mapped addresses
  /// are composition's exact mappings for the two memory forms; they are
  /// ignored for system-I/O forms.
  @_semantics("tarwin.context.any")
  public func x64ComposeACPILegacyPowerOff(
    pm1aLegacyPort: UInt32, pm1aExtended: X64ACPIGenericControlAddress?,
    pm1aMappedAddress: UInt64,
    pm1bLegacyPort: UInt32, pm1bExtended: X64ACPIGenericControlAddress?,
    pm1bMappedAddress: UInt64,
    controlLength: UInt8, sleepTypeA: UInt8, sleepTypeB: UInt8
  ) -> X64ACPILegacyPowerOff? {
    guard let pm1a = x64SelectACPILegacyControlAccess(
      legacyPort: pm1aLegacyPort, extended: pm1aExtended, mappedAddress: pm1aMappedAddress)
    else { return nil }
    var pm1b: X64ACPILegacyControlAccess? = nil
    if pm1bLegacyPort != 0 || pm1bExtended != nil {
      guard let access = x64SelectACPILegacyControlAccess(
        legacyPort: pm1bLegacyPort, extended: pm1bExtended, mappedAddress: pm1bMappedAddress)
      else { return nil }
      pm1b = access
    }
    return X64ACPILegacyPowerOff(
      pm1a: pm1a, pm1b: pm1b, controlLength: controlLength,
      sleepTypeA: sleepTypeA, sleepTypeB: sleepTypeB)
  }

  /// Whether one system-I/O or memory access has the shape ACPI requires
  /// for a fixed PM1 register block. The paging-mode-specific half of memory
  /// validation belongs to the port that performs the access.
  @_semantics("tarwin.context.any")
  private func x64ACPIPM1AccessValid(_ access: X64ACPILegacyControlAccess) -> Bool {
    switch access {
    case .port(let port, let accessBytes):
      guard port != 0, accessBytes == 1 || accessBytes == 2, (port & 3) == 0 else { return false }
      if accessBytes == 1 {
        return port != UInt16.max && x64PortAccessValid(port &+ 1, width: 1)
      }
      return x64PortAccessValid(port, width: 2)
    case .memory(let physical, let mapped, let accessBytes):
      guard accessBytes == 1 || accessBytes == 2 else { return false }
      return x64ACPIRegisterMappingValid(physical: physical, mapped: mapped)
        && (physical & 3) == 0 && (mapped & 3) == 0
    }
  }

  /// Whether two accesses name one PM1 block regardless of byte/word access
  /// form. PM1a and PM1b are partitions of one logical register, so giving
  /// both the same block is not a valid partitioned implementation.
  @_semantics("tarwin.context.any")
  private func x64ACPIPM1SameBlock(
    _ lhs: X64ACPILegacyControlAccess, _ rhs: X64ACPILegacyControlAccess
  ) -> Bool {
    switch (lhs, rhs) {
    case (.port(let left, _), .port(let right, _)): return left == right
    case (.memory(let lp, let lm, _), .memory(let rp, let rm, _)):
      return lp == rp || lm == rm
    default: return false
    }
  }

  /// Validated legacy ACPI S5 entry evidence. PM1 control is a 16-bit
  /// register at the start of a block whose FADT length is at least two;
  /// PM1b is optional and, when present, is a different partitioned block.
  /// A sleep type above the three-bit field is malformed
  /// firmware evidence and never reaches the terminal path.
  public struct X64ACPILegacyPowerOff: Equatable, Sendable {
    public let pm1a: X64ACPILegacyControlAccess
    public let pm1b: X64ACPILegacyControlAccess?
    public let controlLength: UInt8
    public let sleepTypeA: UInt8
    public let sleepTypeB: UInt8

    @_semantics("tarwin.context.any")
    public init?(
      pm1a: X64ACPILegacyControlAccess, pm1b: X64ACPILegacyControlAccess?,
      controlLength: UInt8, sleepTypeA: UInt8, sleepTypeB: UInt8
    ) {
      guard controlLength >= 2, sleepTypeA <= 7, sleepTypeB <= 7,
        x64ACPIPM1AccessValid(pm1a)
      else { return nil }
      if let pm1b {
        guard !x64ACPIPM1SameBlock(pm1a, pm1b), x64ACPIPM1AccessValid(pm1b) else { return nil }
      }
      self.pm1a = pm1a
      self.pm1b = pm1b
      self.controlLength = controlLength
      self.sleepTypeA = sleepTypeA
      self.sleepTypeB = sleepTypeB
    }

    @_semantics("tarwin.context.any")
    public init?(
      pm1aPort: UInt16, pm1bPort: UInt16?, controlLength: UInt8,
      sleepTypeA: UInt8, sleepTypeB: UInt8
    ) {
      self.init(
        pm1a: .port(pm1aPort, accessBytes: 2),
        pm1b: pm1bPort.map { X64ACPILegacyControlAccess.port($0, accessBytes: 2) },
        controlLength: controlLength, sleepTypeA: sleepTypeA, sleepTypeB: sleepTypeB)
    }
  }

  /// Perform the legacy PM1 control sequence through caller-supplied
  /// accesses. ACPI partitions one logical control register across PM1a and
  /// PM1b: implemented bits are ORed for a read, while writes go to both
  /// blocks. A missing read happens before the first write and is false.
  /// ACPI's terminal sequence writes SLP_TYP with SLP_EN set to PM1a first,
  /// then the corresponding value to PM1b when present. True means the PM1a
  /// terminal write was issued; the PM1b write is still performed whenever
  /// the old kernel continues while the platform acts on the first write.
  @_semantics("tarwin.context.any")
  public func x64WriteACPILegacyPowerOff(
    _ method: X64ACPILegacyPowerOff,
    read: (X64ACPILegacyControlAccess) -> UInt16?,
    write: (X64ACPILegacyControlAccess, UInt16) -> Void
  ) -> Bool {
    guard let currentA = read(method.pm1a) else { return false }
    var current = currentA
    if let pm1b = method.pm1b {
      guard let currentB = read(pm1b) else { return false }
      current |= currentB
    }
    guard let valueA = x64ACPILegacySleepControl(method.sleepTypeA, current: current),
      let valueB = x64ACPILegacySleepControl(method.sleepTypeB, current: current)
    else { return false }

    write(method.pm1a, valueA)
    if let pm1b = method.pm1b { write(pm1b, valueB) }
    return true
  }

  /// Validated fixed ACPI PM1 event-block evidence.
  ///
  /// The access values name the base of the complete PM1a and optional PM1b
  /// event blocks rather than either half-register directly. `byteLength` is
  /// the FADT's PM1_EVT_LEN: the first half of each block is its status
  /// register and the second half its enable register. The architectural
  /// status and enable vocabularies are the low sixteen bits of those halves;
  /// wider firmware-described halves remain composition evidence rather than
  /// bits this arithmetic interprets.
  public struct X64ACPIPM1EventBlocks: Equatable, Sendable {
    public let pm1a: X64ACPILegacyControlAccess
    public let pm1b: X64ACPILegacyControlAccess?
    public let byteLength: UInt8

    /// Bytes in each of the status and enable halves.
    public var halfByteLength: UInt8 { byteLength / 2 }

    /// Byte offset from the block base to the enable register.
    public var enableByteOffset: UInt8 { halfByteLength }

    @_semantics("tarwin.context.any")
    public init?(
      pm1a: X64ACPILegacyControlAccess, pm1b: X64ACPILegacyControlAccess?,
      byteLength: UInt8
    ) {
      guard x64ACPIPM1EventBlockLayout(byteLength: byteLength) != nil,
        x64ACPIPM1AccessValid(pm1a)
      else { return nil }
      if let pm1b {
        guard !x64ACPIPM1SameBlock(pm1a, pm1b), x64ACPIPM1AccessValid(pm1b) else { return nil }
      }
      self.pm1a = pm1a
      self.pm1b = pm1b
      self.byteLength = byteLength
    }

    @_semantics("tarwin.context.any")
    public init?(pm1aPort: UInt16, pm1bPort: UInt16?, byteLength: UInt8) {
      self.init(
        pm1a: .port(pm1aPort, accessBytes: 2),
        pm1b: pm1bPort.map { X64ACPILegacyControlAccess.port($0, accessBytes: 2) },
        byteLength: byteLength)
    }
  }

  /// Compose complete fixed PM1 event evidence from the FADT-shaped legacy
  /// and extended addresses of both blocks. The selection rule is the same as
  /// for PM1 control: a nonzero usable extended address wins over the legacy
  /// port. PM1a must be usable, while a described PM1b must also be usable so
  /// no half of one partitioned logical register is silently dropped.
  @_semantics("tarwin.context.any")
  public func x64ComposeACPIPM1Events(
    pm1aLegacyPort: UInt32, pm1aExtended: X64ACPIGenericControlAddress?,
    pm1aMappedAddress: UInt64,
    pm1bLegacyPort: UInt32, pm1bExtended: X64ACPIGenericControlAddress?,
    pm1bMappedAddress: UInt64,
    byteLength: UInt8
  ) -> X64ACPIPM1EventBlocks? {
    guard let pm1a = x64SelectACPILegacyControlAccess(
      legacyPort: pm1aLegacyPort, extended: pm1aExtended, mappedAddress: pm1aMappedAddress)
    else { return nil }
    var pm1b: X64ACPILegacyControlAccess? = nil
    if pm1bLegacyPort != 0 || pm1bExtended != nil {
      guard let access = x64SelectACPILegacyControlAccess(
        legacyPort: pm1bLegacyPort, extended: pm1bExtended, mappedAddress: pm1bMappedAddress)
      else { return nil }
      pm1b = access
    }
    return X64ACPIPM1EventBlocks(pm1a: pm1a, pm1b: pm1b, byteLength: byteLength)
  }

  /// Read the logical fixed PM1 status register through caller-supplied
  /// register-half accesses. ACPI partitions implemented bits over PM1a and
  /// PM1b, so the architectural answer is their bitwise OR. `byteOffset` is
  /// zero here; the access value and offset together let the caller perform
  /// the byte or word accesses its GAS admitted. A missing read of either
  /// described partition makes the logical answer absent rather than treating
  /// unread hardware as zero.
  @_semantics("tarwin.context.any")
  public func x64ReadACPIPM1EventStatus(
    _ events: X64ACPIPM1EventBlocks,
    read: (X64ACPILegacyControlAccess, UInt8) -> UInt16?
  ) -> UInt16? {
    guard let status = read(events.pm1a, 0) else { return nil }
    guard let pm1b = events.pm1b else { return status }
    guard let statusB = read(pm1b, 0) else { return nil }
    return status | statusB
  }

  /// Read the logical fixed PM1 enable register through caller-supplied
  /// register-half accesses. As with status, implemented partition bits are
  /// ORed and an unreadable described partition is not zero evidence.
  @_semantics("tarwin.context.any")
  public func x64ReadACPIPM1EventEnable(
    _ events: X64ACPIPM1EventBlocks,
    read: (X64ACPILegacyControlAccess, UInt8) -> UInt16?
  ) -> UInt16? {
    let offset = events.enableByteOffset
    guard let enable = read(events.pm1a, offset) else { return nil }
    guard let pm1b = events.pm1b else { return enable }
    guard let enableB = read(pm1b, offset) else { return nil }
    return enable | enableB
  }

  /// Clear implemented sticky fixed-PM1 status bits in every described
  /// partition. Write-one bits outside the implemented mask are dropped
  /// before the first access, so ignored bit eleven and reserved bits are
  /// never written as clear requests. The same masked value goes to PM1a and
  /// PM1b because ACPI does not require software to know which partition
  /// implements each bit. The return is the exact value written; zero means
  /// the request contained no implemented sticky bit and no access was made.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64ClearACPIPM1EventStatus(
    _ events: X64ACPIPM1EventBlocks, bits: UInt16,
    write: (X64ACPILegacyControlAccess, UInt8, UInt16) -> Void
  ) -> UInt16 {
    let clear = bits & x64acpiPM1WriteClearStatusMask
    guard clear != 0 else { return 0 }
    write(events.pm1a, 0, clear)
    if let pm1b = events.pm1b { write(pm1b, 0, clear) }
    return clear
  }

  /// Program the fixed-PM1 enable halves in every described partition. The
  /// caller's requested bits are first masked by the machine's support facts
  /// through `x64ACPIPM1EnableWrite`, so unsupported optional bits are zero
  /// exactly as ACPI directs and PCI Express wake bit fourteen keeps its
  /// disable meaning. The exact value written to PM1a and PM1b is returned.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64ProgramACPIPM1EventEnable(
    _ events: X64ACPIPM1EventBlocks,
    requested: UInt16, timer: Bool, global: Bool,
    fixedPowerButton: Bool, fixedSleepButton: Bool,
    rtcFixedStatus: Bool, pciExpressWake: Bool,
    write: (X64ACPILegacyControlAccess, UInt8, UInt16) -> Void
  ) -> UInt16 {
    let value = x64ACPIPM1EnableWrite(
      requested: requested, timer: timer, global: global,
      fixedPowerButton: fixedPowerButton, fixedSleepButton: fixedSleepButton,
      rtcFixedStatus: rtcFixedStatus, pciExpressWake: pciExpressWake)
    let offset = events.enableByteOffset
    write(events.pm1a, offset, value)
    if let pm1b = events.pm1b { write(pm1b, offset, value) }
    return value
  }

  /// ACPI's hardware-reduced sleep-status register bit. WAK_STS is bit
  /// seven of SLEEP_STATUS_REG: set by the platform when a sleeping state
  /// ended in a wake, sticky until software clears it with a written one.
  /// Every other bit of the register is reserved, so the write-one-to-clear
  /// request is exactly this bit and nothing else.
  public let x64acpiHardwareReducedWakeStatusBit = UInt8(1 << 7)

  /// Whether one hardware-reduced sleep-status byte shows the machine woke
  /// from a sleeping state. On hardware-reduced ACPI there are no PM1 event
  /// registers; this single bit is the whole fixed wake-cause vocabulary,
  /// and which GPE or other event caused the wake is read back through the
  /// interrupt controller's own evidence rather than fixed event bits.
  @_semantics("tarwin.context.any")
  public func x64ACPIHardwareReducedWakeSignaled(status: UInt8) -> Bool {
    status & x64acpiHardwareReducedWakeStatusBit != 0
  }

  /// The architectural effect of software's write-one-to-clear operation on
  /// the hardware-reduced sleep-status register. Only WAK_STS is defined;
  /// a correct clear writes exactly bit seven, and a written zero changes
  /// nothing. The exact value written is constant, so composition audits
  /// the operation rather than a varying request.
  @_semantics("tarwin.context.any")
  public func x64ACPIHardwareReducedSleepStatusAfterWrite(current: UInt8, write: UInt8) -> UInt8 {
    current & ~write
  }

  /// The validated hardware-reduced sleep register pair: one byte-wide
  /// control register and one byte-wide status register in system memory or
  /// system I/O. The firmware decoder proved the pair is present together;
  /// composition proves here that the two registers are distinct, because
  /// one register cannot be both the entry write and the wake readback.
  /// System-memory forms carry the composition's exact kernel mappings.
  public struct X64ACPIHardwareReducedSleepRegisters: Equatable, Sendable {
    public let control: X64ACPISleepControlRegister
    public let controlMappedAddress: UInt64
    public let status: X64ACPISleepControlRegister
    public let statusMappedAddress: UInt64

    @_semantics("tarwin.context.any")
    public init?(
      control: X64ACPISleepControlRegister, controlMappedAddress: UInt64 = 0,
      status: X64ACPISleepControlRegister, statusMappedAddress: UInt64 = 0
    ) {
      guard x64ACPIHardwareReducedSleepByteAccessValid(
        control, mappedAddress: controlMappedAddress),
        x64ACPIHardwareReducedSleepByteAccessValid(status, mappedAddress: statusMappedAddress)
      else { return nil }
      if control.space == status.space, control.address == status.address { return nil }
      self.control = control
      self.controlMappedAddress = controlMappedAddress
      self.status = status
      self.statusMappedAddress = statusMappedAddress
    }
  }

  /// Whether one byte-wide hardware-reduced sleep register has an access
  /// shape the port can use: an in-range nonzero system-I/O port, or a
  /// system-memory physical address with composition's exact in-page
  /// agreeing kernel mapping.
  @_semantics("tarwin.context.any")
  private func x64ACPIHardwareReducedSleepByteAccessValid(
    _ register: X64ACPISleepControlRegister, mappedAddress: UInt64
  ) -> Bool {
    switch register.space {
    case .systemIO:
      guard let port = UInt16(exactly: register.address),
        x64PortAccessValid(port, width: 1)
      else { return false }
      return true
    case .systemMemory:
      return x64ACPIRegisterMappingValid(physical: register.address, mapped: mappedAddress)
    }
  }

  /// Whether one byte-wide hardware-reduced sleep register can be accessed
  /// on a machine whose paging mode is known. Discovery validates the exact
  /// in-page-agreeing mapping without knowing that mode; this is the port's
  /// narrower pre-access answer. System memory must be a naturally aligned
  /// canonical kernel-half address in the selected mode, while a system-I/O
  /// register must fit the x64 port space without wrapping.
  @_semantics("tarwin.context.any")
  public func x64ACPIHardwareReducedSleepAccessValid(
    _ register: X64ACPISleepControlRegister, mappedAddress: UInt64, la57: Bool
  ) -> Bool {
    guard x64ACPIHardwareReducedSleepByteAccessValid(
      register, mappedAddress: mappedAddress)
    else { return false }
    switch register.space {
    case .systemIO:
      return true
    case .systemMemory:
      return x64MMIOAccessValid(mappedAddress, width: 1, la57: la57)
    }
  }

  /// Read the hardware-reduced sleep-status byte through caller-supplied
  /// byte access. The access closure names the register's space and address
  /// exactly; composition owns the physical port or mapping traffic. A
  /// missing answer is absent evidence rather than a zero status byte.
  @_semantics("tarwin.context.any")
  public func x64ReadACPIHardwareReducedSleepStatus(
    _ registers: X64ACPIHardwareReducedSleepRegisters,
    read: (X64ACPISleepControlAddressSpace, UInt64) -> UInt8?
  ) -> UInt8? {
    read(registers.status.space, registers.status.address)
  }

  /// Clear the hardware-reduced wake-status bit after a wake readback. The
  /// exact write-one-to-clear byte is constant bit seven: no other bit is
  /// defined, and writing anything else would be a request against reserved
  /// bits. The exact value written is returned.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64ClearACPIHardwareReducedWakeStatus(
    _ registers: X64ACPIHardwareReducedSleepRegisters,
    write: (X64ACPISleepControlAddressSpace, UInt64, UInt8) -> Void
  ) -> UInt8 {
    write(registers.status.space, registers.status.address, x64acpiHardwareReducedWakeStatusBit)
    return x64acpiHardwareReducedWakeStatusBit
  }

  /// Validated hardware-reduced ACPI S5 entry evidence.
  public struct X64ACPIHardwareReducedPowerOff: Equatable, Sendable {
    public let register: X64ACPISleepControlRegister
    public let sleepType: UInt8

    @_semantics("tarwin.context.any")
    public init?(register: X64ACPISleepControlRegister, sleepType: UInt8) {
      guard sleepType <= 7 else { return nil }
      self.register = register
      self.sleepType = sleepType
    }
  }

  /// The x64 ACPI mechanism machine composition proved for orderly S5
  /// power-off. Hardware-reduced systems use the FADT sleep-control register;
  /// legacy systems use the PM1a and optional PM1b control blocks, whether
  /// firmware describes them in system I/O or system memory.
  public enum X64ACPISystemPowerOff: Equatable, Sendable {
    case hardwareReduced(X64ACPIHardwareReducedPowerOff)
    case legacy(X64ACPILegacyPowerOff)
  }

  /// ACPI's architecturally defined PM1 status bits in their exact positions.
  /// Bit eleven is ignored rather than reserved and therefore is not part of
  /// the write-one-to-clear mask.
  public let x64acpiPM1TimerStatusBit = UInt16(1 << 0)
  public let x64acpiPM1BusMasterStatusBit = UInt16(1 << 4)
  public let x64acpiPM1GlobalStatusBit = UInt16(1 << 5)
  public let x64acpiPM1PowerButtonStatusBit = UInt16(1 << 8)
  public let x64acpiPM1SleepButtonStatusBit = UInt16(1 << 9)
  public let x64acpiPM1RTCStatusBit = UInt16(1 << 10)
  public let x64acpiPM1IgnoredStatusBit = UInt16(1 << 11)
  public let x64acpiPM1PCIExpressWakeStatusBit = UInt16(1 << 14)
  public let x64acpiPM1WakeStatusBit = UInt16(1 << 15)
  public let x64acpiPM1WriteClearStatusMask = UInt16(0xc731)
  public let x64acpiPM1KnownStatusMask = UInt16(0xcf31)

  /// One raw PM1 status half-register. The bits can be split over PM1a and
  /// PM1b; composition ORs the halves before constructing this logical view.
  public struct X64ACPIPM1Status: Equatable, Sendable {
    public let rawValue: UInt16

    @_semantics("tarwin.context.any")
    public init(rawValue: UInt16) { self.rawValue = rawValue }

    public var timerCarry: Bool { rawValue & x64acpiPM1TimerStatusBit != 0 }
    public var busMaster: Bool { rawValue & x64acpiPM1BusMasterStatusBit != 0 }
    public var global: Bool { rawValue & x64acpiPM1GlobalStatusBit != 0 }
    public var powerButton: Bool { rawValue & x64acpiPM1PowerButtonStatusBit != 0 }
    public var sleepButton: Bool { rawValue & x64acpiPM1SleepButtonStatusBit != 0 }
    public var rtc: Bool { rawValue & x64acpiPM1RTCStatusBit != 0 }
    public var pciExpressWake: Bool { rawValue & x64acpiPM1PCIExpressWakeStatusBit != 0 }
    public var wake: Bool { rawValue & x64acpiPM1WakeStatusBit != 0 }

    /// Raw bits in ACPI's ignored bit position. Composition must not treat
    /// them as an event or clear them.
    public var ignoredBits: UInt16 { rawValue & x64acpiPM1IgnoredStatusBit }

    /// Raw bits outside every defined or ignored PM1 status position.
    public var reservedBits: UInt16 { rawValue & ~x64acpiPM1KnownStatusMask }
  }

  /// The architectural effect of software's write-one-to-clear operation on
  /// implemented sticky PM1 status bits. Writes outside that mask have no
  /// effect in this arithmetic; level-sensitive hardware can still set a bit
  /// again immediately when its input remains active, which is machine state
  /// rather than write arithmetic.
  @_semantics("tarwin.context.any")
  public func x64ACPIPM1StatusAfterWrite(current: UInt16, write: UInt16) -> UInt16 {
    current & ~(write & x64acpiPM1WriteClearStatusMask)
  }

  /// ACPI's architecturally defined PM1 enable bits in their exact positions.
  /// Bit fourteen is named PCIEXP_WAKE_DIS by the specification: it masks
  /// wake propagation but does not clear or produce PCI Express wake status.
  public let x64acpiPM1TimerEnableBit = UInt16(1 << 0)
  public let x64acpiPM1GlobalEnableBit = UInt16(1 << 5)
  public let x64acpiPM1PowerButtonEnableBit = UInt16(1 << 8)
  public let x64acpiPM1SleepButtonEnableBit = UInt16(1 << 9)
  public let x64acpiPM1RTCEnableBit = UInt16(1 << 10)
  public let x64acpiPM1PCIExpressWakeDisableBit = UInt16(1 << 14)
  public let x64acpiPM1KnownEnableMask = UInt16(0x4721)

  /// The enable bits a machine supports, with unsupported optional bits
  /// written as zero exactly as ACPI directs. Timer/global support is an
  /// explicit caller input because the FADT's button and RTC flags do not
  /// describe those features. `pciExpressWake` is the FADT support bit; it
  /// controls whether the disable bit exists, not whether it is set.
  @_semantics("tarwin.context.any")
  public func x64ACPIPM1EnableWrite(
    requested: UInt16, timer: Bool, global: Bool,
    fixedPowerButton: Bool, fixedSleepButton: Bool,
    rtcFixedStatus: Bool, pciExpressWake: Bool
  ) -> UInt16 {
    var supported = UInt16(0)
    if timer { supported |= x64acpiPM1TimerEnableBit }
    if global { supported |= x64acpiPM1GlobalEnableBit }
    if fixedPowerButton { supported |= x64acpiPM1PowerButtonEnableBit }
    if fixedSleepButton { supported |= x64acpiPM1SleepButtonEnableBit }
    if rtcFixedStatus { supported |= x64acpiPM1RTCEnableBit }
    if pciExpressWake { supported |= x64acpiPM1PCIExpressWakeDisableBit }
    return requested & supported
  }

  /// Which wake sources composition arms for one sleep entry.
  ///
  /// The booleans are the composition's own wake policy after it has
  /// decided them: whether the wake timer is programmed in the machine's
  /// RTC, whether the fixed power and sleep buttons wake, and whether PCI
  /// Express wake signaling reaches the machine. Support facts are separate
  /// inputs of `x64ACPIPM1EnableWrite`; this vocabulary is the request.
  public struct X64ACPIPM1SleepWakeArming: Equatable, Sendable {
    public let rtcAlarm: Bool
    public let powerButton: Bool
    public let sleepButton: Bool
    public let pciExpressWake: Bool

    @_semantics("tarwin.context.any")
    public init(rtcAlarm: Bool, powerButton: Bool, sleepButton: Bool, pciExpressWake: Bool) {
      self.rtcAlarm = rtcAlarm
      self.powerButton = powerButton
      self.sleepButton = sleepButton
      self.pciExpressWake = pciExpressWake
    }
  }

  /// The requested PM1 enable word for one sleep entry's wake arming.
  /// Wake sources are the fixed-button, sleep-button and RTC enable bits;
  /// the wake timer counter's own enable bit is not a sleep-wake source.
  /// PCI Express bit fourteen is PCIEXP_WAKE_DIS, so the inverted request
  /// is exact: an armed PCI Express wake writes the disable bit clear and
  /// a machine without it writes the bit set, masking propagation rather
  /// than manufacturing a wake source. `x64ACPIPM1EnableWrite` still masks
  /// the result by the machine's support facts, so an unsupported request
  /// never reaches the register.
  @_semantics("tarwin.context.any")
  public func x64ACPIPM1SleepWakeEnableRequest(_ arming: X64ACPIPM1SleepWakeArming) -> UInt16 {
    var request = UInt16(0)
    if arming.rtcAlarm { request |= x64acpiPM1RTCEnableBit }
    if arming.powerButton { request |= x64acpiPM1PowerButtonEnableBit }
    if arming.sleepButton { request |= x64acpiPM1SleepButtonEnableBit }
    if !arming.pciExpressWake { request |= x64acpiPM1PCIExpressWakeDisableBit }
    return request
  }

  /// Whether the enabled timer, global, fixed-power-button or fixed-sleep
  /// button status bits raise the fixed-event SCI in the working state.
  /// RTC enable is a wake-event control in ACPI's PM1 enable vocabulary and
  /// PCI Express bit fourteen is a disable mask, so neither is included here.
  @_semantics("tarwin.context.any")
  public func x64ACPIPM1FixedEventSCI(status: UInt16, enable: UInt16) -> Bool {
    status & enable
      & (x64acpiPM1TimerStatusBit | x64acpiPM1GlobalStatusBit
        | x64acpiPM1PowerButtonStatusBit | x64acpiPM1SleepButtonStatusBit) != 0
  }

  /// Validate the fixed PM1 event block's equal status/enable halves and
  /// return `(statusBytes, enableByteOffset)`. ACPI requires PM1_EVT_LEN to
  /// be at least four; an odd length cannot split into the equal halves the
  /// register model defines.
  @_semantics("tarwin.context.any")
  public func x64ACPIPM1EventBlockLayout(byteLength: UInt8) -> (statusBytes: UInt8, enableByteOffset: UInt8)? {
    guard byteLength >= 4, byteLength & 1 == 0 else { return nil }
    return (byteLength / 2, byteLength / 2)
  }

  /// Validate one fixed GPE block's equal status/enable halves and return
  /// `(statusBytes, enableByteOffset)`. A nonzero GPE block length must be
  /// even because the first half of the block is its sticky status bytes
  /// and the second half its enable bytes. The smallest block is two bytes:
  /// one status byte and the matching enable byte. A zero length names no
  /// block rather than a layout.
  @_semantics("tarwin.context.any")
  public func x64ACPICPEBlockLayout(byteLength: UInt8) -> (statusBytes: UInt8, enableByteOffset: UInt8)? {
    guard byteLength >= 2, byteLength & 1 == 0 else { return nil }
    return (byteLength / 2, byteLength / 2)
  }

  /// Whether one system-I/O or memory access has the shape a fixed GPE
  /// block base requires. GPE registers are byte wide and ACPI places no
  /// alignment contract on the block base, so neither the four-byte PM1
  /// alignment nor a word access form applies; byte and word granularities
  /// remain the composition's own access-width choice.
  @_semantics("tarwin.context.any")
  private func x64ACPICPEAccessValid(_ access: X64ACPILegacyControlAccess) -> Bool {
    switch access {
    case .port(let port, let accessBytes):
      guard port != 0, accessBytes == 1 || accessBytes == 2 else { return false }
      return x64PortAccessValid(port, width: accessBytes)
    case .memory(let physical, let mapped, let accessBytes):
      guard accessBytes == 1 || accessBytes == 2 else { return false }
      return x64ACPIRegisterMappingValid(physical: physical, mapped: mapped)
    }
  }

  /// Which fixed GPE block one general-purpose event number lands in. GPE0
  /// events number from zero; GPE1 events number from the FADT's GPE1 base.
  public enum X64ACPICPEBlockID: UInt8, Equatable, Sendable {
    case gpe0 = 0
    case gpe1 = 1
  }

  /// The exact byte and bit of one general-purpose event inside its block.
  public struct X64ACPICPELocation: Equatable, Sendable {
    public let block: X64ACPICPEBlockID
    /// Byte index within the block's status or enable half; both halves
    /// use the same index for one event.
    public let byteIndex: UInt8
    /// Bit number within that byte, zero through seven.
    public let bit: UInt8

    @_semantics("tarwin.context.any")
    public init(block: X64ACPICPEBlockID, byteIndex: UInt8, bit: UInt8) {
      self.block = block
      self.byteIndex = byteIndex
      self.bit = bit
    }

    /// The single-bit mask of this event within its byte.
    public var mask: UInt8 { UInt8(1) << bit }
  }

  /// Validated fixed GPE block base evidence. The access names the base of
  /// the whole block; status bytes begin at offset zero and enable bytes at
  /// the half length, exactly as the FADT's block lengths define.
  public struct X64ACPICPEBlock: Equatable, Sendable {
    public let access: X64ACPILegacyControlAccess
    public let byteLength: UInt8

    @_semantics("tarwin.context.any")
    public init?(access: X64ACPILegacyControlAccess, byteLength: UInt8) {
      guard x64ACPICPEBlockLayout(byteLength: byteLength) != nil,
        x64ACPICPEAccessValid(access)
      else { return nil }
      self.access = access
      self.byteLength = byteLength
    }

    /// Bytes in each of the status and enable halves.
    public var halfByteLength: UInt8 { byteLength / 2 }

    /// Byte offset from the block base to the enable half.
    public var enableByteOffset: UInt8 { halfByteLength }

    /// The number of general-purpose events this block carries.
    public var eventCount: UInt16 { UInt16(halfByteLength) * 8 }
  }

  /// The composed fixed GPE blocks with the FADT's event numbering.
  ///
  /// GPE0's events number from zero up to its event count, GPE1's from
  /// `gpe1Base` up to the base plus its event count. The two ranges may not
  /// overlap: overlapping firmware numbering would make one bit number mean
  /// two events, so composition refuses it rather than choosing a block.
  /// At least one block must exist. A present GPE1 keeps whatever base the
  /// FADT states, including zero; an absent GPE1 requires a zero base,
  /// matching the firmware decoder's exact evidence contract.
  public struct X64ACPICPEBlocks: Equatable, Sendable {
    public let gpe0: X64ACPICPEBlock?
    public let gpe1: X64ACPICPEBlock?
    public let gpe1Base: UInt8

    @_semantics("tarwin.context.any")
    public init?(gpe0: X64ACPICPEBlock?, gpe1: X64ACPICPEBlock?, gpe1Base: UInt8) {
      guard gpe0 != nil || gpe1 != nil else { return nil }
      if gpe1 == nil {
        guard gpe1Base == 0 else { return nil }
      }
      if let gpe0, let gpe1 {
        // GPE0 covers [0, end0) in the number space and GPE1 covers
        // [gpe1Base, gpe1Base + count1). Because GPE0 starts at zero and
        // both ranges are nonempty, they are disjoint exactly when GPE1's
        // base is at or above the end of GPE0's numbering.
        guard UInt32(gpe1Base) >= UInt32(gpe0.eventCount) else { return nil }
      }
      self.gpe0 = gpe0
      self.gpe1 = gpe1
      self.gpe1Base = gpe1Base
    }

    /// The byte and bit of one general-purpose event number, or nil when no
    /// fixed block carries it. A number inside neither fixed range may still
    /// be a namespace GPE block device's event, which this evidence does
    /// not cover; nil is that exact answer rather than a failure.
    @_semantics("tarwin.context.any")
    public func location(gpe: UInt16) -> X64ACPICPELocation? {
      if let gpe0 {
        let count = gpe0.eventCount
        if gpe < count {
          return X64ACPICPELocation(
            block: .gpe0, byteIndex: UInt8(gpe / 8), bit: UInt8(gpe % 8))
        }
      }
      if let gpe1 {
        let base = UInt16(gpe1Base)
        if gpe >= base {
          let index = gpe - base
          if index < gpe1.eventCount {
            return X64ACPICPELocation(
              block: .gpe1, byteIndex: UInt8(index / 8), bit: UInt8(index % 8))
          }
        }
      }
      return nil
    }
  }

  /// Compose validated fixed GPE blocks from the FADT-shaped legacy and
  /// extended addresses. The selection rule matches the PM1 composition:
  /// a nonzero usable extended address wins over the legacy port for the
  /// same block. Either block may be absent entirely, but a block whose
  /// length says it exists must compose a usable access.
  @_semantics("tarwin.context.any")
  public func x64ComposeACPICPEBlocks(
    gpe0LegacyPort: UInt32, gpe0Extended: X64ACPIGenericControlAddress?,
    gpe0MappedAddress: UInt64, gpe0ByteLength: UInt8,
    gpe1LegacyPort: UInt32, gpe1Extended: X64ACPIGenericControlAddress?,
    gpe1MappedAddress: UInt64, gpe1ByteLength: UInt8,
    gpe1Base: UInt8
  ) -> X64ACPICPEBlocks? {
    var gpe0: X64ACPICPEBlock? = nil
    var gpe1: X64ACPICPEBlock? = nil
    if gpe0ByteLength != 0 {
      guard let access = x64SelectACPICPEAccess(
        legacyPort: gpe0LegacyPort, extended: gpe0Extended, mappedAddress: gpe0MappedAddress),
        let block = X64ACPICPEBlock(access: access, byteLength: gpe0ByteLength)
      else { return nil }
      gpe0 = block
    }
    if gpe1ByteLength != 0 {
      guard let access = x64SelectACPICPEAccess(
        legacyPort: gpe1LegacyPort, extended: gpe1Extended, mappedAddress: gpe1MappedAddress),
        let block = X64ACPICPEBlock(access: access, byteLength: gpe1ByteLength)
      else { return nil }
      gpe1 = block
    }
    return X64ACPICPEBlocks(gpe0: gpe0, gpe1: gpe1, gpe1Base: gpe1Base)
  }

  /// Select one fixed GPE block base exactly as the FADT orders its legacy
  /// and extended forms: a nonzero extended address the port can use wins;
  /// the legacy system-port field is the fallback. GPE registers are byte
  /// wide, so neither the PM1 bit-width floor nor its alignment applies.
  @_semantics("tarwin.context.any")
  public func x64SelectACPICPEAccess(
    legacyPort: UInt32, extended: X64ACPIGenericControlAddress?, mappedAddress: UInt64
  ) -> X64ACPILegacyControlAccess? {
    if let extended {
      if let access = x64ACPICPEAccess(
        space: extended.space, bitWidth: extended.bitWidth, bitOffset: extended.bitOffset,
        accessSize: extended.accessSize, address: extended.address, mappedAddress: mappedAddress
      ) {
        return access
      }
    }
    guard legacyPort != 0, let port = UInt16(exactly: legacyPort),
      x64PortAccessValid(port, width: 1)
    else { return nil }
    return .port(port, accessBytes: 1)
  }

  /// Validate one extended GPE block address for this port. Byte-wide
  /// registers carry no alignment contract; a memory form still requires
  /// composition's exact kernel mapping with in-page offsets that agree.
  @_semantics("tarwin.context.any")
  public func x64ACPICPEAccess(
    space: UInt8, bitWidth: UInt8, bitOffset: UInt8, accessSize: UInt8,
    address: UInt64, mappedAddress: UInt64
  ) -> X64ACPILegacyControlAccess? {
    guard bitWidth != 0, bitOffset == 0, address != 0 else { return nil }
    let accessBytes: UInt8
    switch accessSize {
    case 0: accessBytes = 1
    case 1, 2: accessBytes = accessSize
    default: return nil
    }
    switch space {
    case 0:
      guard x64ACPIRegisterMappingValid(physical: address, mapped: mappedAddress)
      else { return nil }
      return .memory(physical: address, mapped: mappedAddress, accessBytes: accessBytes)
    case 1:
      guard let port = UInt16(exactly: address), x64PortAccessValid(port, width: accessBytes)
      else { return nil }
      return .port(port, accessBytes: accessBytes)
    default:
      return nil
    }
  }

  /// The architectural effect of software's write-one-to-clear operation on
  /// sticky GPE status bits. Every bit of a GPE block's status half is
  /// sticky and clears on a written one; a written zero changes nothing.
  /// A level-sensitive input can set its bit again immediately, which is
  /// machine state rather than write arithmetic.
  @_semantics("tarwin.context.any")
  public func x64ACPICPEStatusByteAfterWrite(current: UInt8, write: UInt8) -> UInt8 {
    current & ~write
  }

  /// Which events of one byte are both enabled and pending. This exact
  /// conjunction is what raises the GPE's share of the SCI or, during a
  /// sleep with wake-enabled events, what wakes the machine.
  @_semantics("tarwin.context.any")
  public func x64ACPICPEPendingMask(statusByte: UInt8, enableByte: UInt8) -> UInt8 {
    statusByte & enableByte
  }

  /// Read one status byte of one GPE block through caller-supplied byte
  /// accesses. The second closure argument is the byte offset from the
  /// block base; a byte index outside the status half is no answer rather
  /// than an access into the enable half.
  @_semantics("tarwin.context.any")
  public func x64ReadACPICPEStatusByte(
    _ block: X64ACPICPEBlock, byteIndex: UInt8,
    read: (X64ACPILegacyControlAccess, UInt8) -> UInt8?
  ) -> UInt8? {
    guard byteIndex < block.halfByteLength else { return nil }
    return read(block.access, byteIndex)
  }

  /// Read one enable byte of one GPE block. The byte index is within the
  /// enable half, exactly matching the status half's indexing for the same
  /// event, and lands at the half-length offset from the block base.
  @_semantics("tarwin.context.any")
  public func x64ReadACPICPEEnableByte(
    _ block: X64ACPICPEBlock, byteIndex: UInt8,
    read: (X64ACPILegacyControlAccess, UInt8) -> UInt8?
  ) -> UInt8? {
    guard byteIndex < block.halfByteLength else { return nil }
    return read(block.access, block.enableByteOffset &+ byteIndex)
  }

  /// Write one enable byte of one GPE block. GPE enable bits are plain
  /// read/write bits rather than sticky or write-one semantics: a set bit
  /// propagates the event, a clear bit masks it without touching status.
  @_semantics("tarwin.context.any")
  public func x64WriteACPICPEEnableByte(
    _ block: X64ACPICPEBlock, byteIndex: UInt8, value: UInt8,
    write: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void
  ) {
    guard byteIndex < block.halfByteLength else { return }
    write(block.access, block.enableByteOffset &+ byteIndex, value)
  }

  /// Clear sticky status bits of one byte. The request's zero bits perform
  /// no clear; a fully zero request performs no access at all. The exact
  /// value written is returned so composition can audit what it asked
  /// hardware to clear.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64ClearACPICPEStatusByte(
    _ block: X64ACPICPEBlock, byteIndex: UInt8, bits: UInt8,
    write: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void
  ) -> UInt8 {
    guard byteIndex < block.halfByteLength, bits != 0 else { return 0 }
    write(block.access, byteIndex, bits)
    return bits
  }

  /// Clear every sticky status bit of one block. Writing all ones to each
  /// status byte is the write-one-to-clear of every implemented event bit
  /// at once, the exact preparation a sleep entry needs so no stale event
  /// wakes the machine the instant its enable is programmed. The number of
  /// status bytes written is returned.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64ClearAllACPICPEStatus(
    _ block: X64ACPICPEBlock,
    write: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void
  ) -> UInt8 {
    var index = UInt8(0)
    while index < block.halfByteLength {
      write(block.access, index, 0xff)
      index &+= 1
    }
    return index
  }

  /// The enable byte with one event's bit set or cleared. GPE enable bits
  /// are plain bits, so arming sets the event's mask and disarming clears
  /// it; every other event's bit is preserved exactly. Masking an event
  /// never touches its sticky status bit, which keeps a latched event
  /// observable for the wake-cause readback after resume.
  @_semantics("tarwin.context.any")
  public func x64ACPICPEEnableWrite(current: UInt8, mask: UInt8, armed: Bool) -> UInt8 {
    armed ? current | mask : current & ~mask
  }

  /// Arm or disarm one general-purpose event in its block's enable half.
  /// The byte is read, the exact bit revised and the whole byte written
  /// back, so sibling events in the same byte keep their arming. False
  /// means the read produced no answer and nothing was written; a
  /// composition that cannot read its enable half must not guess at the
  /// sibling bits it would overwrite.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64ProgramACPICPEEvent(
    _ blocks: X64ACPICPEBlocks, at location: X64ACPICPELocation, armed: Bool,
    read: (X64ACPILegacyControlAccess, UInt8) -> UInt8?,
    write: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void
  ) -> Bool {
    let block: X64ACPICPEBlock
    switch location.block {
    case .gpe0:
      guard let gpe0 = blocks.gpe0 else { return false }
      block = gpe0
    case .gpe1:
      guard let gpe1 = blocks.gpe1 else { return false }
      block = gpe1
    }
    guard let current = x64ReadACPICPEEnableByte(block, byteIndex: location.byteIndex, read: read)
    else { return false }
    x64WriteACPICPEEnableByte(
      block, byteIndex: location.byteIndex,
      value: x64ACPICPEEnableWrite(current: current, mask: location.mask, armed: armed),
      write: write)
    return true
  }

  /// Whether one event's byte shows it both enabled and pending: the exact
  /// per-event form of the pending conjunction, used for wake-cause
  /// readback and runtime dispatch alike. A masked or unpending event is
  /// not a cause; the sticky status bit may still be set, which is why
  /// sleep entry clears status before arming rather than reading cause
  /// from stale bits.
  @_semantics("tarwin.context.any")
  public func x64ACPICPEEventSignaled(statusByte: UInt8, enableByte: UInt8, mask: UInt8) -> Bool {
    x64ACPICPEPendingMask(statusByte: statusByte, enableByte: enableByte) & mask != 0
  }

  /// The exact enable byte of one fixed GPE byte index for a total wake
  /// arming. `armed` is composition's exact wake policy, consulted once per
  /// event number of the byte: events it answers true carry their enable
  /// bit set, every other event carries it clear, because a runtime event
  /// left enabled is a spurious wake source the machine never armed. GPE
  /// enable bits are plain read/write bits and sleep entry's arming is
  /// total — every event is either armed or masked — so the byte is exact
  /// arithmetic rather than a read-modify-write and no sibling bit needs
  /// preservation.
  @_semantics("tarwin.context.any")
  public func x64ACPICPEWakeArmingByte(
    eventBase: UInt16, byteIndex: UInt8, armed: (UInt16) -> Bool
  ) -> UInt8 {
    var target = UInt8(0)
    var bit = UInt8(0)
    while bit < 8 {
      let event = eventBase &+ UInt16(byteIndex) &* 8 &+ UInt16(bit)
      if armed(event) { target |= UInt8(1) << bit }
      bit &+= 1
    }
    return target
  }

  /// Program every fixed GPE event's enable bit for one sleep entry's wake
  /// arming. Each enable byte of both blocks is written exactly once with
  /// `x64ACPICPEWakeArmingByte`'s exact arming, so the access sequence is
  /// deterministic for audit and a byte never keeps an arming composition
  /// did not ask for. The number of bytes written is returned; in a
  /// complete preparation it equals both blocks' combined half lengths.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64ProgramACPICPEWakeArming(
    _ blocks: X64ACPICPEBlocks, armed: (UInt16) -> Bool,
    write: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void
  ) -> UInt16 {
    var written = UInt16(0)
    if let gpe0 = blocks.gpe0 {
      written &+= x64ProgramACPICPEBlockWakeArming(gpe0, eventBase: 0, armed: armed, write: write)
    }
    if let gpe1 = blocks.gpe1 {
      written &+= x64ProgramACPICPEBlockWakeArming(
        gpe1, eventBase: UInt16(blocks.gpe1Base), armed: armed, write: write)
    }
    return written
  }

  /// Program one block's enable half byte by byte for wake arming, the
  /// per-block form of `x64ProgramACPICPEWakeArming` over event numbers
  /// beginning at `eventBase`.
  @_semantics("tarwin.context.any")
  private func x64ProgramACPICPEBlockWakeArming(
    _ block: X64ACPICPEBlock, eventBase: UInt16, armed: (UInt16) -> Bool,
    write: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void
  ) -> UInt16 {
    var byteIndex = UInt8(0)
    while byteIndex < block.halfByteLength {
      x64WriteACPICPEEnableByte(
        block, byteIndex: byteIndex,
        value: x64ACPICPEWakeArmingByte(
          eventBase: eventBase, byteIndex: byteIndex, armed: armed),
        write: write)
      byteIndex &+= 1
    }
    return UInt16(byteIndex)
  }

  /// Enumerate every fixed GPE event that is both enabled and pending, in
  /// ascending event-number order, invoking `body` with each exact `\_GPE`
  /// number. This scan is the wake-cause readback after resume and the
  /// runtime dispatch lookup for the GPE share of the SCI alike: in both
  /// the answer is the status-and-enable conjunction per byte, read back
  /// through the same caller-supplied accesses. A byte whose status or
  /// enable half cannot be read is skipped rather than treated as zero or
  /// all-ones evidence, and the count of such bytes is returned so
  /// composition can tell a complete scan from one with accounting gaps.
  /// The scan clears nothing; sticky status bits stay latched for the
  /// dispatch or audit path that owns clearing them.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64ScanACPICPEPendingEvents(
    _ blocks: X64ACPICPEBlocks,
    read: (X64ACPILegacyControlAccess, UInt8) -> UInt8?,
    body: (UInt16) -> Void
  ) -> UInt16 {
    var unreadable = UInt16(0)
    if let gpe0 = blocks.gpe0 {
      unreadable &+= x64ScanACPICPEBlockPendingEvents(
        gpe0, eventBase: 0, read: read, body: body)
    }
    if let gpe1 = blocks.gpe1 {
      unreadable &+= x64ScanACPICPEBlockPendingEvents(
        gpe1, eventBase: UInt16(blocks.gpe1Base), read: read, body: body)
    }
    return unreadable
  }

  /// Enumerate one block's enabled-and-pending events, the per-block form
  /// of `x64ScanACPICPEPendingEvents` over event numbers beginning at
  /// `eventBase`.
  @_semantics("tarwin.context.any")
  private func x64ScanACPICPEBlockPendingEvents(
    _ block: X64ACPICPEBlock, eventBase: UInt16,
    read: (X64ACPILegacyControlAccess, UInt8) -> UInt8?,
    body: (UInt16) -> Void
  ) -> UInt16 {
    var unreadable = UInt16(0)
    var byteIndex = UInt8(0)
    while byteIndex < block.halfByteLength {
      guard
        let status = x64ReadACPICPEStatusByte(block, byteIndex: byteIndex, read: read),
        let enable = x64ReadACPICPEEnableByte(block, byteIndex: byteIndex, read: read)
      else {
        unreadable &+= 1
        byteIndex &+= 1
        continue
      }
      var pending = x64ACPICPEPendingMask(statusByte: status, enableByte: enable)
      var bit = UInt8(0)
      while pending != 0 {
        if pending & 1 != 0 {
          body(eventBase &+ UInt16(byteIndex) &* 8 &+ UInt16(bit))
        }
        pending >>= 1
        bit &+= 1
      }
      byteIndex &+= 1
    }
    return unreadable
  }

  /// The fixed-PM1 wake-cause evidence of one logical status word read back
  /// after a wake. The booleans are the exact sticky bits of the wake
  /// vocabulary: WAK_STS, the machine's statement that a sleeping state
  /// ended in a wake; RTC status; the fixed power and sleep button status
  /// bits; and the PCI Express wake status bit. The decode is bit-level
  /// rather than policy: which sources composition armed decides which bits
  /// can be causes, a level-sensitive input can reassert its bit, and bits
  /// outside the wake vocabulary (timer, bus master, global) are not wake
  /// causes even when set. `raw` preserves the whole word exactly for
  /// audit.
  public struct X64ACPIPM1WakeCause: Equatable, Sendable {
    /// WAK_STS (bit 15): the system was in a sleeping state when an enabled
    /// wake event occurred.
    public let wake: Bool
    /// RTC_STS (bit 10): the real-time clock alarm signaled.
    public let rtcAlarm: Bool
    /// PWRBTN_STS (bit 8): the fixed power button signaled.
    public let powerButton: Bool
    /// SLPBTN_STS (bit 9): the fixed sleep button signaled.
    public let sleepButton: Bool
    /// PCIEXP_WAKE_STS (bit 14): PCI Express wake signaling reached the
    /// machine. Unlike the enable half's bit fourteen this is plain status;
    /// it carries no disable inversion.
    public let pciExpressWake: Bool
    /// The exact logical status word the cause was decoded from.
    public let raw: UInt16

    @_semantics("tarwin.context.any")
    public init(
      wake: Bool, rtcAlarm: Bool, powerButton: Bool, sleepButton: Bool,
      pciExpressWake: Bool, raw: UInt16
    ) {
      self.wake = wake
      self.rtcAlarm = rtcAlarm
      self.powerButton = powerButton
      self.sleepButton = sleepButton
      self.pciExpressWake = pciExpressWake
      self.raw = raw
    }
  }

  /// Decode the fixed-PM1 wake-cause evidence of one logical PM1 status
  /// word. Reserved and non-wake bits are preserved in `raw` but never
  /// decoded into a cause: the ignored bit eleven is not evidence, and the
  /// wake timer counter is a runtime event source rather than a sleep-wake
  /// one, exactly as in the arming vocabulary.
  @_semantics("tarwin.context.any")
  public func x64ACPIPM1WakeCauseDecode(status: UInt16) -> X64ACPIPM1WakeCause {
    X64ACPIPM1WakeCause(
      wake: status & x64acpiPM1WakeStatusBit != 0,
      rtcAlarm: status & x64acpiPM1RTCStatusBit != 0,
      powerButton: status & x64acpiPM1PowerButtonStatusBit != 0,
      sleepButton: status & x64acpiPM1SleepButtonStatusBit != 0,
      pciExpressWake: status & x64acpiPM1PCIExpressWakeStatusBit != 0,
      raw: status)
  }

  /// The exact evidence of one sleep entry's fixed-register wake
  /// preparation. The byte counts compare against the blocks' combined
  /// half lengths — one status byte and one enable byte per half byte of
  /// both GPE blocks — so composition can tell complete preparation from a
  /// partial one rather than discovering it as a machine that never wakes.
  public struct X64ACPISleepWakePreparation: Equatable, Sendable {
    /// The exact write-one-to-clear value written to the PM1 status halves.
    public let pm1StatusClear: UInt16
    /// The exact support-masked value written to the PM1 enable halves.
    public let pm1EnableWritten: UInt16
    /// GPE status bytes cleared. Equals both blocks' combined half lengths
    /// in a complete preparation.
    public let gpeStatusBytesCleared: UInt16
    /// GPE enable bytes written with the exact total arming. In a complete
    /// preparation it equals `gpeStatusBytesCleared`, one write per byte of
    /// both halves of both blocks.
    public let gpeEnableBytesWritten: UInt16

    @_semantics("tarwin.context.any")
    public init(
      pm1StatusClear: UInt16, pm1EnableWritten: UInt16,
      gpeStatusBytesCleared: UInt16, gpeEnableBytesWritten: UInt16
    ) {
      self.pm1StatusClear = pm1StatusClear
      self.pm1EnableWritten = pm1EnableWritten
      self.gpeStatusBytesCleared = gpeStatusBytesCleared
      self.gpeEnableBytesWritten = gpeEnableBytesWritten
    }
  }

  /// Perform one sleep entry's fixed-register wake preparation in ACPI's
  /// exact order, over the composed PM1 event blocks and, when the machine
  /// has them, the composed fixed GPE blocks.
  ///
  /// The GPE half runs first: every status byte of both blocks is cleared
  /// with all-ones write-one-to-clear so no stale event is latched, and
  /// only then are the enable halves programmed from composition's wake
  /// arming. Clearing before arming is the contract of
  /// `x64ClearAllACPICPEStatus`: a stale latched event cleared after its
  /// enable was programmed would wake the machine the instant the write
  /// landed, and clearing per byte is whole-block exact arithmetic rather
  /// than the per-event policy of which events may wake. The PM1 half then
  /// clears every implemented sticky status bit — not only the armed ones,
  /// because a masked but latched bit is still stale evidence for the next
  /// readback — and programs the enable halves with the arming's exact
  /// inverted request masked by the machine's support facts.
  ///
  /// A level-sensitive input can reassert its status bit the moment it is
  /// cleared; that is machine state, and the conjunction with the freshly
  /// programmed enables is exactly the wake the machine armed. Which events
  /// are wake sources remains composition policy: `armedGPE` is consulted
  /// once per fixed event number, and a machine with no fixed GPE blocks
  /// passes nil. The actual sleep-type write, `_PTS`/`_TTS` invocation and
  /// the decision of which sleeping state is entered remain the machine's.
  @_semantics("tarwin.context.any")
  public func x64PrepareACPISleepWakes(
    pm1 events: X64ACPIPM1EventBlocks,
    arming: X64ACPIPM1SleepWakeArming,
    timerSupport: Bool, globalSupport: Bool,
    fixedPowerButtonSupport: Bool, fixedSleepButtonSupport: Bool,
    rtcFixedStatusSupport: Bool, pciExpressWakeSupport: Bool,
    gpes: X64ACPICPEBlocks?, armedGPE: (UInt16) -> Bool,
    writePM1: (X64ACPILegacyControlAccess, UInt8, UInt16) -> Void,
    writeGPE: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void
  ) -> X64ACPISleepWakePreparation {
    var gpeStatusBytesCleared = UInt16(0)
    var gpeEnableBytesWritten = UInt16(0)
    if let gpes {
      if let gpe0 = gpes.gpe0 {
        gpeStatusBytesCleared &+= UInt16(
          x64ClearAllACPICPEStatus(gpe0, write: writeGPE))
      }
      if let gpe1 = gpes.gpe1 {
        gpeStatusBytesCleared &+= UInt16(
          x64ClearAllACPICPEStatus(gpe1, write: writeGPE))
      }
      gpeEnableBytesWritten = x64ProgramACPICPEWakeArming(
        gpes, armed: armedGPE, write: writeGPE)
    }
    let cleared = x64ClearACPIPM1EventStatus(events, bits: 0xffff, write: writePM1)
    let written = x64ProgramACPIPM1EventEnable(
      events,
      requested: x64ACPIPM1SleepWakeEnableRequest(arming),
      timer: timerSupport, global: globalSupport,
      fixedPowerButton: fixedPowerButtonSupport,
      fixedSleepButton: fixedSleepButtonSupport,
      rtcFixedStatus: rtcFixedStatusSupport,
      pciExpressWake: pciExpressWakeSupport,
      write: writePM1)
    return X64ACPISleepWakePreparation(
      pm1StatusClear: cleared, pm1EnableWritten: written,
      gpeStatusBytesCleared: gpeStatusBytesCleared,
      gpeEnableBytesWritten: gpeEnableBytesWritten)
  }

  /// The exact evidence of one wake-cause readback after resume. The PM1
  /// half is the decoded logical status word; the GPE scan results are
  /// delivered to composition's consumer during the readback rather than
  /// stored here, because which events matter is dispatch policy.
  public struct X64ACPIWakeReadback: Equatable, Sendable {
    /// The decoded fixed-PM1 wake cause, or nil when the logical status
    /// word could not be read — an unreadable described partition is no
    /// evidence, exactly as in the runtime reads.
    public let pm1Cause: X64ACPIPM1WakeCause?
    /// Fixed GPE byte positions whose status or enable half could not be
    /// read during the scan. Zero means the scan was complete.
    public let gpeScanGaps: UInt16

    @_semantics("tarwin.context.any")
    public init(pm1Cause: X64ACPIPM1WakeCause?, gpeScanGaps: UInt16) {
      self.pm1Cause = pm1Cause
      self.gpeScanGaps = gpeScanGaps
    }
  }

  /// Perform one wake-cause readback after resume: read the logical PM1
  /// status word through both partitions and decode its exact bit-level
  /// cause, then scan the fixed GPE blocks for events both enabled and
  /// pending in ascending number order, delivering each to `gpeCause`.
  ///
  /// The readback is pure evidence: it clears nothing, because which bits
  /// are cleared and when is the dispatch path's ownership — a sticky bit
  /// cleared before its cause is consumed is a lost wake. The enables are
  /// still exactly what the sleep entry programmed, so the scan's
  /// conjunction answers which armed events actually signaled rather than
  /// every latched bit; a masked event's latched status remains observable
  /// in the raw bytes for composition's own audit but is never reported as
  /// a cause. Composition owns disarming the wake set afterwards — the
  /// same total arming primitive with an all-false policy — and the
  /// ordered clearing of the causes it consumed.
  @_semantics("tarwin.context.any")
  public func x64ReadACPIWakeCauses(
    pm1 events: X64ACPIPM1EventBlocks,
    gpes: X64ACPICPEBlocks?,
    readPM1: (X64ACPILegacyControlAccess, UInt8) -> UInt16?,
    readGPE: (X64ACPILegacyControlAccess, UInt8) -> UInt8?,
    gpeCause: (UInt16) -> Void
  ) -> X64ACPIWakeReadback {
    var pm1Cause: X64ACPIPM1WakeCause? = nil
    if let status = x64ReadACPIPM1EventStatus(events, read: readPM1) {
      pm1Cause = x64ACPIPM1WakeCauseDecode(status: status)
    }
    var gaps = UInt16(0)
    if let gpes {
      gaps = x64ScanACPICPEPendingEvents(gpes, read: readGPE, body: gpeCause)
    }
    return X64ACPIWakeReadback(pm1Cause: pm1Cause, gpeScanGaps: gaps)
  }

  /// Legacy PM1 sleeping-state entry evidence. ACPI's partitioned PM1
  /// control write is one mechanism shared by every sleeping state and by
  /// the S5 soft-off: the SLP_TYPa/SLP_TYPb pair of the entered state's
  /// `_Sx` object occupies exactly the fields `X64ACPILegacyPowerOff` was
  /// validated against, and the block shape, partitioning and selection
  /// rules do not depend on which state the machine enters. The alias
  /// names the evidence for its sleeping-state use rather than
  /// duplicating one exact validation in two types.
  public typealias X64ACPILegacySleepEntry = X64ACPILegacyPowerOff

  /// Perform the legacy PM1 sleeping-state entry write through
  /// caller-supplied accesses. The hardware sequence is exactly ACPI's
  /// ordered SLP_TYP+SLP_EN write the S5 primitive performs — PM1a first,
  /// then PM1b when present, preserving unrelated implemented control
  /// bits — because it is one mechanism; this entry point exists so the
  /// sleeping-state contract is named where it is used rather than
  /// reimplemented. False is a pre-effect refusal: the pre-write control
  /// read of a described partition failed and no write was issued.
  ///
  /// True means the terminal write was issued, which is the sleep entry's
  /// point of no return in one direction only: the wake arming must be
  /// complete before it, but unlike power-off the machine may resume
  /// execution. For a state whose resume returns to the next instruction
  /// the write is immediately followed by the wake-cause readback; for a
  /// state whose resume passes through firmware the readback runs wherever
  /// composition resumes. Whether the machine actually slept is never
  /// knowable at the write itself — a platform can refuse the state or
  /// wake instantly on a pending armed event — so the write's true answer
  /// is evidence only that the request was issued, and the readback's
  /// wake-status evidence decides what happened.
  @_semantics("tarwin.context.any")
  public func x64WriteACPILegacySleepEntry(
    _ entry: X64ACPILegacySleepEntry,
    read: (X64ACPILegacyControlAccess) -> UInt16?,
    write: (X64ACPILegacyControlAccess, UInt16) -> Void
  ) -> Bool {
    x64WriteACPILegacyPowerOff(entry, read: read, write: write)
  }

  /// Validated hardware-reduced sleeping-state entry evidence: the
  /// register pair and one three-bit sleep type. The evidence is the pair
  /// rather than the control register alone — unlike power-off, whose
  /// machine never comes back — because a sleeping state entered without
  /// its WAK_STS readback is a transition whose outcome can never be
  /// known: the pair's presence together is exactly what the firmware
  /// decoder proved, and composition proves distinctness in the pair
  /// itself.
  public struct X64ACPIHardwareReducedSleepEntry: Equatable, Sendable {
    public let registers: X64ACPIHardwareReducedSleepRegisters
    public let sleepType: UInt8

    @_semantics("tarwin.context.any")
    public init?(registers: X64ACPIHardwareReducedSleepRegisters, sleepType: UInt8) {
      guard sleepType <= 7 else { return nil }
      self.registers = registers
      self.sleepType = sleepType
    }
  }

  /// Perform the hardware-reduced sleeping-state entry write: the exact
  /// one-byte sleep-control value — sleep type at bit two, sleep enable at
  /// bit five, every other bit zero as the extended contract defines —
  /// through caller-supplied access naming the control register's space
  /// and address. The exact byte written is returned. The write cannot be
  /// refused once the evidence is validated, because the only malformed
  /// input — a sleep type above the three-bit field — is refused at
  /// construction rather than at the point of no return. As with the
  /// legacy write, an issued byte is evidence of the request alone; the
  /// status half of the pair answers what the machine did.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64WriteACPIHardwareReducedSleepEntry(
    _ entry: X64ACPIHardwareReducedSleepEntry,
    write: (X64ACPISleepControlAddressSpace, UInt64, UInt8) -> Void
  ) -> UInt8 {
    // Construction validated the three-bit type, so the control byte
    // arithmetic cannot fail here.
    let value = x64ACPIHardwareReducedSleepControl(entry.sleepType) ?? 0
    write(entry.registers.control.space, entry.registers.control.address, value)
    return value
  }

  /// What the wake-status evidence of one resumed execution says the
  /// machine did after a sleeping-state entry write.
  public enum X64ACPISleepOutcome: UInt8, Equatable, Sendable {
    /// The wake-status bit was set: the machine entered the sleeping
    /// state and a wake event ended it. Hardware raises WAK_STS exactly
    /// on that transition, so the set bit is positive evidence of the
    /// whole sleep-wake cycle rather than of the entry alone.
    case slept = 1
    /// The wake-status bit was clear: the platform refused the state,
    /// the write never reached a sleeping state, or firmware does not
    /// implement the bit. Composition cannot tell these apart from this
    /// evidence and must treat the machine as having never slept.
    case notSlept = 2
    /// The status evidence itself could not be read — an unreadable
    /// described PM1 partition or a missing hardware-reduced answer —
    /// so neither outcome has evidence.
    case noEvidence = 3
  }

  /// Classify one resumed legacy execution from the logical PM1 status
  /// word read after it. The classification is pure arithmetic over
  /// evidence already read: it performs no access and clears nothing, so
  /// the same readback serves the outcome question and the wake-cause
  /// decode exactly once. Only the wake bit answers this question — the
  /// RTC, button and PCI Express bits say which event woke a machine that
  /// slept, never whether it slept.
  @_semantics("tarwin.context.any")
  public func x64ACPILegacySleepOutcome(status: UInt16?) -> X64ACPISleepOutcome {
    guard let status else { return .noEvidence }
    return status & x64acpiPM1WakeStatusBit != 0 ? .slept : .notSlept
  }

  /// Classify one resumed hardware-reduced execution from the sleep-status
  /// byte read after it. WAK_STS is bit seven of that byte and the whole
  /// fixed wake-cause vocabulary of a hardware-reduced machine; every
  /// other bit is reserved and never evidence either way.
  @_semantics("tarwin.context.any")
  public func x64ACPIHardwareReducedSleepOutcome(status: UInt8?) -> X64ACPISleepOutcome {
    guard let status else { return .noEvidence }
    return x64ACPIHardwareReducedWakeSignaled(status: status) ? .slept : .notSlept
  }

  /// Perform one hardware-reduced sleep entry's fixed-register wake
  /// preparation: clear the sleep-status register's wake bit before the
  /// entry write, so the readback's outcome classification is evidence of
  /// this cycle alone.
  ///
  /// A hardware-reduced machine has no PM1 event registers and no fixed
  /// event enables to program — wake arming is the interrupt controller's
  /// own evidence and remains composition's — so the register pair's whole
  /// preparation is the clear. It is not optional arithmetic: WAK_STS is
  /// sticky write-one-to-clear, so a bit left set from a previous wake
  /// would make a refused or never-entered transition read back as
  /// `slept`, and the classifier cannot tell stale evidence from a real
  /// sleep-wake cycle. Clearing before the entry write is exactly the
  /// stale-evidence contract the legacy preparation's status clears carry,
  /// in the one register the hardware-reduced interface has. The exact
  /// constant byte written is returned for audit.
  ///
  /// The clear runs before `x64WriteACPIHardwareReducedSleepEntry` and
  /// never after it: a clear after the write could erase a wake that ended
  /// a short sleep before any software ran again.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64PrepareACPIHardwareReducedSleep(
    _ registers: X64ACPIHardwareReducedSleepRegisters,
    write: (X64ACPISleepControlAddressSpace, UInt64, UInt8) -> Void
  ) -> UInt8 {
    x64ClearACPIHardwareReducedWakeStatus(registers, write: write)
  }

  /// Perform one hardware-reduced wake-cause readback after resume: read
  /// the sleep-status byte and classify what the machine did.
  ///
  /// WAK_STS is the whole fixed wake-cause vocabulary of a hardware-reduced
  /// machine — which interrupting event caused the wake is the interrupt
  /// controller's own evidence rather than a fixed register bit — so the
  /// readback's register half is exactly the outcome question. As with the
  /// legacy readback, this primitive is pure evidence and clears nothing:
  /// the sticky bit belongs to the dispatch path that consumes it, because
  /// a bit cleared before its evidence is consumed is a wake whose outcome
  /// can never be known. Composition owns the clear afterwards, which is
  /// exactly the preparation primitive's constant write.
  @_semantics("tarwin.context.any")
  public func x64ReadACPIHardwareReducedWake(
    _ registers: X64ACPIHardwareReducedSleepRegisters,
    read: (X64ACPISleepControlAddressSpace, UInt64) -> UInt8?
  ) -> X64ACPISleepOutcome {
    x64ACPIHardwareReducedSleepOutcome(
      status: x64ReadACPIHardwareReducedSleepStatus(registers, read: read))
  }

  /// One runtime fixed event of the PM1 status/enable register pair.
  ///
  /// These are exactly the events of `x64ACPIPM1FixedEventSCI`'s working-
  /// state conjunction: the power-management timer carry, the global event
  /// and the fixed power and sleep buttons. The RTC bit is wake-event
  /// control rather than a runtime SCI source, the bus-master bit has no
  /// enable half, PCI Express bit fourteen is wake-only and WAK_STS is the
  /// sleep-wake evidence bit, so none of them is a runtime fixed event.
  public enum X64ACPIPM1FixedEvent: UInt8, Equatable, Sendable {
    /// TMR_STS/TMR_EN (bit zero): the power-management timer carried.
    case powerManagementTimer = 0
    /// GBL_STS/GBL_EN (bit five): the global event signaled.
    case global = 5
    /// PWRBTN_STS/PWRBTN_EN (bit eight): the fixed power button pressed.
    case powerButton = 8
    /// SLPBTN_STS/SLPBTN_EN (bit nine): the fixed sleep button pressed.
    case sleepButton = 9
  }

  /// The exact status-and-enable bit position of one runtime fixed event.
  /// Status and enable share the position in ACPI's fixed PM1 layout.
  @_semantics("tarwin.context.any")
  public func x64ACPIPM1FixedEventBit(_ event: X64ACPIPM1FixedEvent) -> UInt16 {
    UInt16(1) << event.rawValue
  }

  /// Which runtime fixed events are both enabled and pending in one pair
  /// of logical PM1 status and enable words. The exact conjunction is
  /// masked to the runtime vocabulary: wake-only, enableless and ignored
  /// bits are never a runtime event even when both words carry them.
  @_semantics("tarwin.context.any")
  public func x64ACPIPM1PendingFixedEventMask(status: UInt16, enable: UInt16) -> UInt16 {
    status & enable
      & (x64acpiPM1TimerStatusBit | x64acpiPM1GlobalStatusBit
        | x64acpiPM1PowerButtonStatusBit | x64acpiPM1SleepButtonStatusBit)
  }

  /// Arm or disarm one runtime fixed event in the PM1 enable halves. The
  /// runtime revision is a read-modify-write rather than the sleep entry's
  /// total write: enabling the power button's SCI must not disturb the
  /// timer or global enables the machine is already running with, so the
  /// logical enable word is read through both partitions under the same
  /// no-evidence rule as the runtime reads, exactly the event's own bit is
  /// revised and the word is written back to every partition. Every
  /// sibling bit is preserved exactly, including positions outside the
  /// runtime vocabulary, because the word read back is the machine's own
  /// state. False means a described partition did not answer and nothing
  /// was written — a composition that cannot read its enable halves must
  /// not guess at the sibling bits it would overwrite. Whether the machine
  /// supports the event at all is composition's knowledge, exactly as the
  /// support facts are inputs of the sleep-time total write.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64ProgramACPIPM1FixedEvent(
    pm1 events: X64ACPIPM1EventBlocks, event: X64ACPIPM1FixedEvent, armed: Bool,
    read: (X64ACPILegacyControlAccess, UInt8) -> UInt16?,
    write: (X64ACPILegacyControlAccess, UInt8, UInt16) -> Void
  ) -> Bool {
    guard let current = x64ReadACPIPM1EventEnable(events, read: read) else { return false }
    let bit = x64ACPIPM1FixedEventBit(event)
    let revised = armed ? current | bit : current & ~bit
    let offset = events.enableByteOffset
    write(events.pm1a, offset, revised)
    if let pm1b = events.pm1b { write(pm1b, offset, revised) }
    return true
  }

  /// The exact evidence of one runtime fixed-event dispatch pass. `events`
  /// is the mask of events delivered and cleared, in the same bit positions
  /// as the status register; `evidence` is false when the logical status
  /// or enable word could not be read, in which case nothing was consumed
  /// and nothing written.
  public struct X64ACPIPM1FixedDispatch: Equatable, Sendable {
    /// The exact bits of the events consumed and cleared this pass.
    public let events: UInt16
    /// Whether the dispatch saw complete register evidence. False means
    /// an unreadable described partition and no consumption at all.
    public let evidence: Bool

    @_semantics("tarwin.context.any")
    public init(events: UInt16, evidence: Bool) {
      self.events = events
      self.evidence = evidence
    }
  }

  /// Dispatch the pending runtime fixed events of one SCI assertion in
  /// ascending bit order, consuming each before its sticky status bit is
  /// cleared.
  ///
  /// The pass reads the logical status and enable words once each with the
  /// no-evidence rule of the runtime reads: a described partition that does
  /// not answer makes the whole dispatch absent evidence rather than zero,
  /// because consuming on a partial reading could clear an event whose
  /// enable half was never seen. For every event both enabled and pending,
  /// in ascending bit order, `consume` runs first and the exact one-bit
  /// write-one-clear to both partitions follows it — the same ordering the
  /// wake-cause readback documents, because a bit cleared before its event
  /// is consumed is a lost event. The clear is immediate per event rather
  /// than batched: a level-sensitive input that reasserts its bit during a
  /// later event's consumption is new evidence and must survive to the next
  /// assertion, which a batched clear would wipe out. Reasserted bits are
  /// not lost evidence in either direction — the SCI is level-triggered, so
  /// any conjunction still or newly set raises the next assertion — and one
  /// pass per assertion is the exact dispatch unit, never a loop that a
  /// stuck level input could trap inside interrupt context forever.
  ///
  /// Which fixed events mean what to power policy — a power-button press is
  /// the machine's input event, the timer carry is a expired firmware
  /// timer — remains composition's; this primitive owns only the exact
  /// scan-consume-clear ordering over hardware evidence.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64DispatchACPIPM1FixedEvents(
    pm1 events: X64ACPIPM1EventBlocks,
    read: (X64ACPILegacyControlAccess, UInt8) -> UInt16?,
    write: (X64ACPILegacyControlAccess, UInt8, UInt16) -> Void,
    consume: (X64ACPIPM1FixedEvent) -> Void
  ) -> X64ACPIPM1FixedDispatch {
    guard let status = x64ReadACPIPM1EventStatus(events, read: read),
      let enable = x64ReadACPIPM1EventEnable(events, read: read)
    else { return X64ACPIPM1FixedDispatch(events: 0, evidence: false) }
    let pending = x64ACPIPM1PendingFixedEventMask(status: status, enable: enable)
    var dispatched = UInt16(0)
    // Ascending bit order is the raw-value order of the event vocabulary:
    // bits without a runtime event are not in the mask by construction.
    var position = UInt8(0)
    while position < 16 {
      if let event = X64ACPIPM1FixedEvent(rawValue: position) {
        let bit = x64ACPIPM1FixedEventBit(event)
        if pending & bit != 0 {
          consume(event)
          x64ClearACPIPM1EventStatus(events, bits: bit, write: write)
          dispatched |= bit
        }
      }
      position &+= 1
    }
    return X64ACPIPM1FixedDispatch(events: dispatched, evidence: true)
  }

  /// The exact evidence of one runtime GPE dispatch pass.
  public struct X64ACPICPEDispatch: Equatable, Sendable {
    /// Events consumed and cleared this pass.
    public let eventsDispatched: UInt16
    /// Byte positions whose status or enable half could not be read. A
    /// gap byte's events are neither consumed nor cleared: unreadable
    /// hardware is no evidence, never zero or all-ones.
    public let gaps: UInt16

    @_semantics("tarwin.context.any")
    public init(eventsDispatched: UInt16, gaps: UInt16) {
      self.eventsDispatched = eventsDispatched
      self.gaps = gaps
    }
  }

  /// Dispatch the pending runtime events of the fixed GPE blocks in
  /// ascending `\_GPE` number order, with the exact clear ordering of each
  /// event's trigger.
  ///
  /// The trigger question is composition's exact namespace knowledge: the
  /// event's control method is named `_Lxx` for level-triggered and `_Exx`
  /// for edge-triggered, so `edge` is consulted once per pending event
  /// number and must answer from that naming rather than from policy. The
  /// ordering is exact because the two triggers lose events in opposite
  /// directions. An edge-triggered input latches on transition: a second
  /// edge arriving while the handler runs cannot be distinguished in a bit
  /// that was already set the whole time, so the bit is cleared before
  /// `consume` runs — a edge arriving during consumption latches afresh
  /// and survives to the next assertion, where a clear afterwards would
  /// have wiped it unconsumed. A level-triggered input reasserts whenever
  /// the condition persists, so no ordering can lose it, but the handler
  /// is exactly what makes the condition inactive: clearing before the
  /// handler runs would reassert immediately and manufacture a spurious
  /// intermediate assertion, so the clear follows `consume`.
  ///
  /// One pass per SCI assertion is the exact dispatch unit, as with the
  /// fixed events: the shared SCI is level-triggered, so any conjunction
  /// still or newly set after the pass raises the next assertion, and the
  /// pass neither loops on a stuck input nor clears an event it has not
  /// consumed. The per-event clear writes exactly the event's own bit —
  /// write-one-to-clear semantics mean a byte written with only that bit
  /// set touches nothing else — so sibling events of the same byte keep
  /// their latched evidence for their own ascending turn. What the event
  /// means — invoking the `_Lxx`/`_Exx` method, waking a device driver —
  /// is composition's consumption; this primitive owns the ordering alone.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64DispatchACPICPEEvents(
    _ blocks: X64ACPICPEBlocks,
    edge: (UInt16) -> Bool,
    read: (X64ACPILegacyControlAccess, UInt8) -> UInt8?,
    write: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void,
    consume: (UInt16) -> Void
  ) -> X64ACPICPEDispatch {
    var dispatched = UInt16(0)
    var gaps = UInt16(0)
    if let gpe0 = blocks.gpe0 {
      let result = x64DispatchACPICPEBlockEvents(
        gpe0, eventBase: 0, edge: edge, read: read, write: write, consume: consume)
      dispatched &+= result.eventsDispatched
      gaps &+= result.gaps
    }
    if let gpe1 = blocks.gpe1 {
      let result = x64DispatchACPICPEBlockEvents(
        gpe1, eventBase: UInt16(blocks.gpe1Base),
        edge: edge, read: read, write: write, consume: consume)
      dispatched &+= result.eventsDispatched
      gaps &+= result.gaps
    }
    return X64ACPICPEDispatch(eventsDispatched: dispatched, gaps: gaps)
  }

  /// Dispatch one block's pending events in ascending order, the per-block
  /// form of `x64DispatchACPICPEEvents` over event numbers beginning at
  /// `eventBase`.
  @_semantics("tarwin.context.any")
  private func x64DispatchACPICPEBlockEvents(
    _ block: X64ACPICPEBlock, eventBase: UInt16,
    edge: (UInt16) -> Bool,
    read: (X64ACPILegacyControlAccess, UInt8) -> UInt8?,
    write: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void,
    consume: (UInt16) -> Void
  ) -> X64ACPICPEDispatch {
    var dispatched = UInt16(0)
    var gaps = UInt16(0)
    var byteIndex = UInt8(0)
    while byteIndex < block.halfByteLength {
      guard
        let status = x64ReadACPICPEStatusByte(block, byteIndex: byteIndex, read: read),
        let enable = x64ReadACPICPEEnableByte(block, byteIndex: byteIndex, read: read)
      else {
        gaps &+= 1
        byteIndex &+= 1
        continue
      }
      var pending = x64ACPICPEPendingMask(statusByte: status, enableByte: enable)
      var bit = UInt8(0)
      while pending != 0 {
        defer {
          pending >>= 1
          bit &+= 1
        }
        guard pending & 1 != 0 else { continue }
        let event = eventBase &+ UInt16(byteIndex) &* 8 &+ UInt16(bit)
        let mask = UInt8(1) << bit
        if edge(event) {
          // Edge: clear before consumption so a edge arriving during the
          // handler latches afresh instead of vanishing into a bit that
          // was set the whole time.
          x64ClearACPICPEStatusByte(block, byteIndex: byteIndex, bits: mask, write: write)
          consume(event)
        } else {
          // Level: consume before the clear, because the handler is what
          // deasserts the condition and an early clear reasserts at once.
          consume(event)
          x64ClearACPICPEStatusByte(block, byteIndex: byteIndex, bits: mask, write: write)
        }
        dispatched &+= 1
      }
      byteIndex &+= 1
    }
    return X64ACPICPEDispatch(eventsDispatched: dispatched, gaps: gaps)
  }

  /// The exact evidence of one composed SCI dispatch pass: the fixed half's
  /// result and the fixed GPE half's result of the same assertion. The two
  /// halves are reported separately because their evidence vocabularies
  /// differ — the fixed half is all-or-nothing register evidence while the
  /// GPE half counts byte gaps — and composition audits each against its
  /// own machine facts.
  public struct X64ACPIDispatch: Equatable, Sendable {
    /// The fixed-PM1 half of the pass.
    public let fixed: X64ACPIPM1FixedDispatch
    /// The fixed-GPE half of the pass, or nil on a machine with no fixed
    /// GPE blocks.
    public let gpes: X64ACPICPEDispatch?

    @_semantics("tarwin.context.any")
    public init(fixed: X64ACPIPM1FixedDispatch, gpes: X64ACPICPEDispatch?) {
      self.fixed = fixed
      self.gpes = gpes
    }
  }

  /// Dispatch one SCI assertion completely: the fixed PM1 events and the
  /// fixed GPE events of the same interrupt in one pass, fixed half first.
  ///
  /// Both halves answer the same level-triggered system control interrupt,
  /// so the assertion is their shared dispatch unit: a composition that
  /// dispatched them as independent ad-hoc passes would have to decide per
  /// machine whether the halves interleave, repeat or order, where any
  /// divergence is a behavior invented rather than derived. One pass makes
  /// the unit structural — whatever conjunction remains or newly latches
  /// in either half after the pass raises the next assertion, exactly as
  /// each half documents alone. The fixed half runs first because its
  /// events are the machine's architecturally named power events in a
  /// bounded sixteen-bit vocabulary, dispatching in constant time, while
  /// the GPE half scales with the machine's event capacity: ordering the
  /// bounded half first keeps one assertion's worst-case latency
  /// dominated by the machine's size rather than adding the fixed cost
  /// behind it. The ordering is invisible to correctness in either direction
  /// — both passes are complete per assertion — so it is fixed here for
  /// audit rather than left to composition.
  ///
  /// Each half keeps its own exact rules inside the pass: consumption
  /// before clearing, the edge/level split in the GPE half, per-event
  /// one-bit clears and the no-evidence and gap accounting. What the
  /// events mean remains composition's consumption, and a hardware-reduced
  /// machine has no fixed registers to dispatch at all — its runtime
  /// events arrive through interrupt-controller evidence instead.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func x64DispatchACPIEvents(
    pm1 events: X64ACPIPM1EventBlocks,
    gpes: X64ACPICPEBlocks?,
    edge: (UInt16) -> Bool,
    readPM1: (X64ACPILegacyControlAccess, UInt8) -> UInt16?,
    writePM1: (X64ACPILegacyControlAccess, UInt8, UInt16) -> Void,
    readGPE: (X64ACPILegacyControlAccess, UInt8) -> UInt8?,
    writeGPE: (X64ACPILegacyControlAccess, UInt8, UInt8) -> Void,
    consumeFixed: (X64ACPIPM1FixedEvent) -> Void,
    consumeGPE: (UInt16) -> Void
  ) -> X64ACPIDispatch {
    let fixed = x64DispatchACPIPM1FixedEvents(
      pm1: events, read: readPM1, write: writePM1, consume: consumeFixed)
    var gpeResult: X64ACPICPEDispatch? = nil
    if let gpes {
      gpeResult = x64DispatchACPICPEEvents(
        gpes, edge: edge, read: readGPE, write: writeGPE, consume: consumeGPE)
    }
    return X64ACPIDispatch(fixed: fixed, gpes: gpeResult)
  }
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The x64 hardware-reduced ACPI sleeping-state port over one validated
  /// register pair. The port is deliberately narrower than the system-sleep
  /// composition: it performs the pair's exact byte accesses, while wake
  /// arming through the interrupt controller, `_TTS`/`_PTS`/`_WAK`, device
  /// quiescing and the decision to enter a state remain composition work.
  ///
  /// Every system-memory access is revalidated against the machine's paging
  /// mode immediately before use. Discovery-time evidence validation cannot
  /// know whether the kernel uses four- or five-level paging, and a canonical
  /// address in the other mode is not a mapping merely because its in-page
  /// offset agrees. Entry preflights both halves before the control write:
  /// writing a state whose status half cannot be read back would manufacture
  /// a transition whose outcome can never be known.
  @safe public struct X64ACPIHardwareReducedSleepPort: Sendable {
    private let entry: X64ACPIHardwareReducedSleepEntry
    private let la57: Bool

    public init(entry: X64ACPIHardwareReducedSleepEntry, la57: Bool) {
      self.entry = entry
      self.la57 = la57
    }

    @_semantics("tarwin.context.any")
    private func accessValid(
      _ register: X64ACPISleepControlRegister, mappedAddress: UInt64
    ) -> Bool {
      x64ACPIHardwareReducedSleepAccessValid(
        register, mappedAddress: mappedAddress, la57: la57)
    }

    @_semantics("tarwin.context.any")
    private func write(
      _ register: X64ACPISleepControlRegister, mappedAddress: UInt64, value: UInt8
    ) -> Bool {
      guard accessValid(register, mappedAddress: mappedAddress) else { return false }
      switch register.space {
      case .systemIO:
        // The exact-width guard above makes the truncation lossless.
        x64PortWrite8(UInt16(truncatingIfNeeded: register.address), value)
        return true
      case .systemMemory:
        return x64MMIOWrite8(address: mappedAddress, value: value, la57: la57)
      }
    }

    @_semantics("tarwin.context.any")
    private func read(
      _ register: X64ACPISleepControlRegister, mappedAddress: UInt64
    ) -> UInt8? {
      guard accessValid(register, mappedAddress: mappedAddress) else { return nil }
      switch register.space {
      case .systemIO:
        return x64PortRead8(UInt16(truncatingIfNeeded: register.address))
      case .systemMemory:
        return x64MMIORead8(address: mappedAddress, la57: la57)
      }
    }

    /// Perform the pair's required pre-entry preparation: write exactly the
    /// hardware-reduced WAK_STS bit to the sleep-status register. False means
    /// the byte write was not issued. The clear must run before the control
    /// write; running it afterwards could erase a wake that ended a short
    /// sleep before software ran again.
    @_semantics("tarwin.context.any")
    @discardableResult
    public func prepare() -> Bool {
      write(
        entry.registers.status, mappedAddress: entry.registers.statusMappedAddress,
        value: x64acpiHardwareReducedWakeStatusBit)
    }

    /// Issue the sleeping-state entry write and return the exact control
    /// byte written. Both register accesses are validated before the first
    /// byte is written; nil means the entry write was not issued. An issued
    /// byte is evidence of the request alone: the platform may refuse the
    /// state or wake immediately, so `wakeOutcome` after execution resumes
    /// is the register evidence of what happened.
    @_semantics("tarwin.context.any")
    public func enter() -> UInt8? {
      guard accessValid(
        entry.registers.control, mappedAddress: entry.registers.controlMappedAddress),
        accessValid(entry.registers.status, mappedAddress: entry.registers.statusMappedAddress)
      else { return nil }
      // Construction validated the three-bit sleep type, so the control
      // byte arithmetic cannot fail.
      let value = x64ACPIHardwareReducedSleepControl(entry.sleepType) ?? 0
      guard write(
        entry.registers.control, mappedAddress: entry.registers.controlMappedAddress,
        value: value)
      else { return nil }
      return value
    }

    /// Read the sleep-status byte and classify one resumed execution. The
    /// readback clears nothing: the sticky bit belongs to the path that
    /// consumes the outcome, because clearing it first would make a real
    /// sleep-wake cycle indistinguishable from a refusal.
    @_semantics("tarwin.context.any")
    public func wakeOutcome() -> X64ACPISleepOutcome {
      x64ACPIHardwareReducedSleepOutcome(
        status: read(
          entry.registers.status, mappedAddress: entry.registers.statusMappedAddress))
    }

    /// Clear WAK_STS after its outcome has been consumed. This is exactly
    /// the same constant write-one-to-clear byte as pre-entry preparation;
    /// false means the byte write was not issued.
    @_semantics("tarwin.context.any")
    @discardableResult
    public func clearWakeStatus() -> Bool {
      prepare()
    }
  }

  /// The x64 legacy ACPI sleeping-state port over the validated PM1 control
  /// entry, the fixed PM1 event blocks and the machine's optional fixed GPE
  /// blocks. The port is deliberately narrower than the system-sleep
  /// composition: it performs the fixed registers' exact port-I/O and MMIO
  /// accesses, while `_TTS`/`_PTS`/`_WAK`, device quiescing, interrupt-controller
  /// wake evidence and the decision to enter a state remain composition work.
  ///
  /// Construction joins evidence that the FADT carries separately and refuses
  /// a control block that is also named as an event block: one hardware range
  /// cannot be both the write that enters sleep and the status/enable pair
  /// whose readback proves what happened. Every memory access is revalidated
  /// against the machine's paging mode immediately before use, because the
  /// discovery-time mapping evidence cannot know whether the kernel selected
  /// four- or five-level paging. Entry preflights the control write and the
  /// complete wake readback surface before the first access with an effect;
  /// entering without that evidence would manufacture a transition whose
  /// outcome or cause can never be known.
  @safe public struct X64ACPILegacySleepPort: Sendable {
    private let entry: X64ACPILegacySleepEntry
    private let events: X64ACPIPM1EventBlocks
    private let gpes: X64ACPICPEBlocks?
    private let la57: Bool

    public init?(
      entry: X64ACPILegacySleepEntry,
      events: X64ACPIPM1EventBlocks,
      gpes: X64ACPICPEBlocks? = nil,
      la57: Bool
    ) {
      guard !x64ACPIPM1SameBlock(entry.pm1a, events.pm1a) else { return nil }
      if let pm1b = entry.pm1b {
        guard !x64ACPIPM1SameBlock(pm1b, events.pm1a) else { return nil }
      }
      if let pm1b = events.pm1b {
        guard !x64ACPIPM1SameBlock(entry.pm1a, pm1b) else { return nil }
        if let controlB = entry.pm1b {
          guard !x64ACPIPM1SameBlock(controlB, pm1b) else { return nil }
        }
      }
      self.entry = entry
      self.events = events
      self.gpes = gpes
      self.la57 = la57
    }

    @_semantics("tarwin.context.any")
    private func portAt(_ port: UInt16, byteOffset: UInt16) -> UInt16? {
      let address = UInt32(port) + UInt32(byteOffset)
      guard address <= UInt32(UInt16.max) else { return nil }
      return UInt16(address)
    }

    @_semantics("tarwin.context.any")
    private func mappedAt(_ mapped: UInt64, byteOffset: UInt16) -> UInt64? {
      let (address, overflow) = mapped.addingReportingOverflow(UInt64(byteOffset))
      return overflow ? nil : address
    }

    /// Whether one byte of a fixed register block can be accessed. GPE
    /// registers are byte wide, so this is their access form regardless of
    /// the block base's firmware access granularity evidence.
    @_semantics("tarwin.context.any")
    private func byteAccessValid(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt16
    ) -> Bool {
      switch access {
      case .port(let port, _):
        guard let address = portAt(port, byteOffset: byteOffset) else { return false }
        return x64PortAccessValid(address, width: 1)
      case .memory(_, let mapped, _):
        guard let address = mappedAt(mapped, byteOffset: byteOffset) else { return false }
        return x64MMIOAccessValid(address, width: 1, la57: la57)
      }
    }

    /// Whether one naturally aligned 16-bit access can be performed at a
    /// fixed-block byte offset in the machine's actual paging mode.
    @_semantics("tarwin.context.any")
    private func wordAccessValid(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt16
    ) -> Bool {
      switch access {
      case .port(let port, _):
        guard let address = portAt(port, byteOffset: byteOffset) else { return false }
        return x64PortAccessValid(address, width: 2)
      case .memory(_, let mapped, _):
        guard let address = mappedAt(mapped, byteOffset: byteOffset) else { return false }
        return x64MMIOAccessValid(address, width: 2, la57: la57)
      }
    }

    /// Whether the complete 16-bit PM1 register at `byteOffset` can be
    /// accessed in the block's firmware-selected byte or word form.
    @_semantics("tarwin.context.any")
    private func pm1AccessValid(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt8
    ) -> Bool {
      let offset = UInt16(byteOffset)
      let accessBytes: UInt8
      switch access {
      case .port(_, let bytes): accessBytes = bytes
      case .memory(_, _, let bytes): accessBytes = bytes
      }
      if accessBytes == 1 {
        return byteAccessValid(access, byteOffset: offset)
          && byteAccessValid(access, byteOffset: offset + 1)
      }
      return wordAccessValid(access, byteOffset: offset)
    }

    @_semantics("tarwin.context.any")
    private func readByte(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt16
    ) -> UInt8? {
      guard byteAccessValid(access, byteOffset: byteOffset) else { return nil }
      switch access {
      case .port(let port, _):
        guard let address = portAt(port, byteOffset: byteOffset) else { return nil }
        return x64PortRead8(address)
      case .memory(_, let mapped, _):
        guard let address = mappedAt(mapped, byteOffset: byteOffset) else { return nil }
        return x64MMIORead8(address: address, la57: la57)
      }
    }

    @_semantics("tarwin.context.any")
    @discardableResult
    private func writeByte(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt16, value: UInt8
    ) -> Bool {
      guard byteAccessValid(access, byteOffset: byteOffset) else { return false }
      switch access {
      case .port(let port, _):
        guard let address = portAt(port, byteOffset: byteOffset) else { return false }
        x64PortWrite8(address, value)
        return true
      case .memory(_, let mapped, _):
        guard let address = mappedAt(mapped, byteOffset: byteOffset) else { return false }
        return x64MMIOWrite8(address: address, value: value, la57: la57)
      }
    }

    /// Read one 16-bit PM1 register. Firmware's byte form is exactly two
    /// byte reads in ascending order because every bit of an event status or
    /// enable register is significant; the control register is the separate
    /// narrower case below.
    @_semantics("tarwin.context.any")
    private func readPM1Register(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt8
    ) -> UInt16? {
      guard pm1AccessValid(access, byteOffset: byteOffset) else { return nil }
      let offset = UInt16(byteOffset)
      switch access {
      case .port(let port, let accessBytes):
        guard let address = portAt(port, byteOffset: offset) else { return nil }
        if accessBytes == 1 {
          guard let low = readByte(access, byteOffset: offset),
            let high = readByte(access, byteOffset: offset + 1)
          else { return nil }
          return UInt16(low) | UInt16(high) << 8
        }
        return x64PortRead16(address)
      case .memory(_, let mapped, let accessBytes):
        if accessBytes == 1 {
          guard let low = readByte(access, byteOffset: offset),
            let high = readByte(access, byteOffset: offset + 1)
          else { return nil }
          return UInt16(low) | UInt16(high) << 8
        }
        guard let address = mappedAt(mapped, byteOffset: offset) else { return nil }
        return x64MMIORead16(address: address, la57: la57)
      }
    }

    /// Write one 16-bit PM1 event register. Byte form writes low then high
    /// in ascending order; both accesses are prevalidated before either one,
    /// so the ordering is deterministic without creating a partial write
    /// failure path. Word form is one exact 16-bit access.
    @_semantics("tarwin.context.any")
    @discardableResult
    private func writePM1Register(
      _ access: X64ACPILegacyControlAccess, byteOffset: UInt8, value: UInt16
    ) -> Bool {
      guard pm1AccessValid(access, byteOffset: byteOffset) else { return false }
      let offset = UInt16(byteOffset)
      switch access {
      case .port(let port, let accessBytes):
        if accessBytes == 1 {
          guard writeByte(access, byteOffset: offset, value: UInt8(truncatingIfNeeded: value)),
            writeByte(access, byteOffset: offset + 1, value: UInt8(truncatingIfNeeded: value >> 8))
          else { return false }
          return true
        }
        guard let address = portAt(port, byteOffset: offset) else { return false }
        return x64PortWrite16(address, value)
      case .memory(_, let mapped, let accessBytes):
        if accessBytes == 1 {
          guard writeByte(access, byteOffset: offset, value: UInt8(truncatingIfNeeded: value)),
            writeByte(access, byteOffset: offset + 1, value: UInt8(truncatingIfNeeded: value >> 8))
          else { return false }
          return true
        }
        guard let address = mappedAt(mapped, byteOffset: offset) else { return false }
        return x64MMIOWrite16(address: address, value: value, la57: la57)
      }
    }

    /// Whether the PM1 control access needed for entry is valid. In byte
    /// form only the register's second byte is touched: SLP_TYP and SLP_EN
    /// live there, while the low byte is neither read nor written merely to
    /// satisfy an artificial wider access.
    @_semantics("tarwin.context.any")
    private func controlAccessValid(_ access: X64ACPILegacyControlAccess) -> Bool {
      let accessBytes: UInt8
      switch access {
      case .port(_, let bytes): accessBytes = bytes
      case .memory(_, _, let bytes): accessBytes = bytes
      }
      if accessBytes == 1 {
        return byteAccessValid(access, byteOffset: 1)
      }
      return wordAccessValid(access, byteOffset: 0)
    }

    @_semantics("tarwin.context.any")
    private func readControl(_ access: X64ACPILegacyControlAccess) -> UInt16? {
      guard controlAccessValid(access) else { return nil }
      let accessBytes: UInt8
      switch access {
      case .port(_, let bytes): accessBytes = bytes
      case .memory(_, _, let bytes): accessBytes = bytes
      }
      if accessBytes == 1 {
        return readByte(access, byteOffset: 1).map { UInt16($0) << 8 }
      }
      return readPM1Register(access, byteOffset: 0)
    }

    @_semantics("tarwin.context.any")
    @discardableResult
    private func writeControl(_ access: X64ACPILegacyControlAccess, value: UInt16) -> Bool {
      guard controlAccessValid(access) else { return false }
      let accessBytes: UInt8
      switch access {
      case .port(_, let bytes): accessBytes = bytes
      case .memory(_, _, let bytes): accessBytes = bytes
      }
      if accessBytes == 1 {
        return writeByte(access, byteOffset: 1, value: UInt8(truncatingIfNeeded: value >> 8))
      }
      return writePM1Register(access, byteOffset: 0, value: value)
    }

    @_semantics("tarwin.context.any")
    private func pm1StatusAccessValid() -> Bool {
      guard pm1AccessValid(events.pm1a, byteOffset: 0) else { return false }
      if let pm1b = events.pm1b {
        guard pm1AccessValid(pm1b, byteOffset: 0) else { return false }
      }
      return true
    }

    @_semantics("tarwin.context.any")
    private func pm1EventAccessValid() -> Bool {
      guard pm1StatusAccessValid(),
        pm1AccessValid(events.pm1a, byteOffset: events.enableByteOffset)
      else { return false }
      if let pm1b = events.pm1b {
        guard pm1AccessValid(pm1b, byteOffset: events.enableByteOffset) else { return false }
      }
      return true
    }

    @_semantics("tarwin.context.any")
    private func gpeBlockAccessValid(_ block: X64ACPICPEBlock) -> Bool {
      var index = UInt8(0)
      while index < block.halfByteLength {
        guard byteAccessValid(block.access, byteOffset: UInt16(index)),
          byteAccessValid(
            block.access,
            byteOffset: UInt16(block.enableByteOffset) + UInt16(index))
        else { return false }
        index &+= 1
      }
      return true
    }

    @_semantics("tarwin.context.any")
    private func gpeAccessValid() -> Bool {
      guard let gpes else { return true }
      if let gpe0 = gpes.gpe0 {
        guard gpeBlockAccessValid(gpe0) else { return false }
      }
      if let gpe1 = gpes.gpe1 {
        guard gpeBlockAccessValid(gpe1) else { return false }
      }
      return true
    }

    @_semantics("tarwin.context.any")
    private func preparationAccessValid() -> Bool {
      pm1EventAccessValid() && gpeAccessValid()
    }

    @_semantics("tarwin.context.any")
    private func entryAccessValid() -> Bool {
      guard controlAccessValid(entry.pm1a), pm1StatusAccessValid(), gpeAccessValid()
      else { return false }
      if let pm1b = entry.pm1b {
        guard controlAccessValid(pm1b) else { return false }
      }
      return true
    }

    /// Perform one sleep entry's fixed-register wake preparation in the
    /// exact order of `x64PrepareACPISleepWakes`: clear fixed GPE status,
    /// program the total GPE arming, clear implemented sticky PM1 status
    /// bits and program the support-masked PM1 enables. Nil means the write
    /// surface was not completely accessible and no preparation write was
    /// issued; a partial preparation is never a harmless preparation.
    @_semantics("tarwin.context.any")
    public func prepare(
      arming: X64ACPIPM1SleepWakeArming,
      timerSupport: Bool, globalSupport: Bool,
      fixedPowerButtonSupport: Bool, fixedSleepButtonSupport: Bool,
      rtcFixedStatusSupport: Bool, pciExpressWakeSupport: Bool,
      armedGPE: (UInt16) -> Bool
    ) -> X64ACPISleepWakePreparation? {
      guard preparationAccessValid() else { return nil }
      return x64PrepareACPISleepWakes(
        pm1: events, arming: arming,
        timerSupport: timerSupport, globalSupport: globalSupport,
        fixedPowerButtonSupport: fixedPowerButtonSupport,
        fixedSleepButtonSupport: fixedSleepButtonSupport,
        rtcFixedStatusSupport: rtcFixedStatusSupport,
        pciExpressWakeSupport: pciExpressWakeSupport,
        gpes: gpes, armedGPE: armedGPE,
        writePM1: { _ = writePM1Register($0, byteOffset: $1, value: $2) },
        writeGPE: { _ = writeByte($0, byteOffset: UInt16($1), value: $2) })
    }

    /// Issue the legacy sleeping-state entry write in ACPI's PM1a-before-
    /// PM1b order. False is a pre-effect refusal: the control accesses or
    /// the readback evidence surface are not completely accessible, or a
    /// described control partition's pre-write read produced no answer. True
    /// means the point-of-no-return PM1a write was issued; the platform can
    /// still refuse the state or wake immediately, so only the readback's
    /// WAK_STS evidence says what happened.
    @_semantics("tarwin.context.any")
    public func enter() -> Bool {
      guard entryAccessValid() else { return false }
      return x64WriteACPILegacySleepEntry(
        entry,
        read: { readControl($0) },
        write: { _ = writeControl($0, value: $1) })
    }

    /// Read the logical PM1 status word through both described partitions
    /// and classify one resumed execution. Nothing is cleared: WAK_STS is
    /// sticky evidence owned by the path that consumes the outcome.
    @_semantics("tarwin.context.any")
    public func wakeOutcome() -> X64ACPISleepOutcome {
      x64ACPILegacySleepOutcome(
        status: x64ReadACPIPM1EventStatus(
          events,
          read: { readPM1Register($0, byteOffset: $1) }))
    }

    /// Perform the complete fixed wake-cause readback: decode the logical
    /// PM1 status word and scan the fixed GPE blocks for enabled-and-pending
    /// events in ascending order, delivering each exact event number to
    /// `gpeCause`. The readback clears nothing; consumed causes are cleared
    /// through `clearStatus(bits:)` by the path that consumed them.
    @_semantics("tarwin.context.any")
    public func wakeCauses(gpeCause: (UInt16) -> Void) -> X64ACPIWakeReadback {
      x64ReadACPIWakeCauses(
        pm1: events, gpes: gpes,
        readPM1: { readPM1Register($0, byteOffset: $1) },
        readGPE: { readByte($0, byteOffset: UInt16($1)) },
        gpeCause: gpeCause)
    }

    /// Clear implemented sticky PM1 status bits in every described
    /// partition and return the exact masked value written. Nil means one
    /// status access was invalid and no clear was issued. Bits outside the
    /// implemented write-one-to-clear mask are dropped by the underlying
    /// arithmetic before the first access.
    @_semantics("tarwin.context.any")
    public func clearStatus(bits: UInt16) -> UInt16? {
      guard pm1StatusAccessValid() else { return nil }
      return x64ClearACPIPM1EventStatus(
        events, bits: bits,
        write: { _ = writePM1Register($0, byteOffset: $1, value: $2) })
    }

    /// Clear WAK_STS after the outcome evidence has been consumed. The
    /// returned value is exactly the one-bit clear written to both described
    /// partitions; nil means no write was issued.
    @_semantics("tarwin.context.any")
    public func clearWakeStatus() -> UInt16? {
      clearStatus(bits: x64acpiPM1WakeStatusBit)
    }
  }

  /// The x64 terminal-power port over the platform's validated ACPI terminal
  /// registers. `powerOff` is nil on a machine with no admitted S5 mechanism;
  /// `reset` is nil when the FADT has no valid reset register. System-memory
  /// registers require the composition's exact kernel virtual mapping address.
  @safe public struct X64SystemPowerPort: Sendable {
    private let powerOffMechanism: X64ACPISystemPowerOff?
    private let resetRegister: X64ACPIResetRegister?
    private let sleepControlMappedAddress: UInt64
    private let resetMappedAddress: UInt64
    private let la57: Bool

    public init(
      powerOff: X64ACPISystemPowerOff? = nil,
      sleepControlMappedAddress: UInt64 = 0,
      reset: X64ACPIResetRegister? = nil,
      resetMappedAddress: UInt64 = 0,
      la57: Bool
    ) {
      powerOffMechanism = powerOff
      self.sleepControlMappedAddress = sleepControlMappedAddress
      resetRegister = reset
      self.resetMappedAddress = resetMappedAddress
      self.la57 = la57
    }

    @_semantics("tarwin.context.any")
    private func legacyAccessValid(_ access: X64ACPILegacyControlAccess) -> Bool {
      switch access {
      case .port(let port, let accessBytes):
        guard port != 0, (port & 3) == 0 else { return false }
        if accessBytes == 1 {
          return port != UInt16.max && x64PortAccessValid(port &+ 1, width: 1)
        }
        return x64PortAccessValid(port, width: 2)
      case .memory(_, let mapped, let accessBytes):
        if accessBytes == 1 {
          return x64MMIOAccessValid(mapped &+ 1, width: 1, la57: la57)
        }
        return x64MMIOAccessValid(mapped, width: 2, la57: la57)
      }
    }

    @_semantics("tarwin.context.any")
    private func legacyRead(_ access: X64ACPILegacyControlAccess) -> UInt16? {
      switch access {
      case .port(let port, let accessBytes):
        if accessBytes == 1 { return UInt16(x64PortRead8(port &+ 1)) << 8 }
        return x64PortRead16(port)
      case .memory(_, let mapped, let accessBytes):
        if accessBytes == 1 {
          return x64MMIORead8(address: mapped &+ 1, la57: la57).map { UInt16($0) << 8 }
        }
        return x64MMIORead16(address: mapped, la57: la57)
      }
    }

    @_semantics("tarwin.context.any")
    private func legacyWrite(_ access: X64ACPILegacyControlAccess, _ value: UInt16) {
      switch access {
      case .port(let port, let accessBytes):
        if accessBytes == 1 {
          x64PortWrite8(port &+ 1, UInt8(value >> 8))
        } else {
          _ = x64PortWrite16(port, value)
        }
      case .memory(_, let mapped, let accessBytes):
        if accessBytes == 1 {
          _ = x64MMIOWrite8(address: mapped &+ 1, value: UInt8(value >> 8), la57: la57)
        } else {
          _ = x64MMIOWrite16(address: mapped, value: value, la57: la57)
        }
      }
    }

    /// Write the legacy PM1 control pair in ACPI's PM1a-before-PM1b order.
    /// Validate memory mappings and port shapes before the first write; a
    /// failed read likewise happens before effect and is a pre-effect refusal.
    /// The byte form touches only the block's second byte: SLP_TYP and SLP_EN
    /// live there, while the low byte is never written and therefore needs no
    /// artificial read for preservation.
    @_semantics("tarwin.context.any")
    private func legacyPowerOff(_ method: X64ACPILegacyPowerOff) -> Bool {
      guard legacyAccessValid(method.pm1a) else { return false }
      if let pm1b = method.pm1b {
        guard legacyAccessValid(pm1b) else { return false }
      }
      return x64WriteACPILegacyPowerOff(
        method,
        read: { legacyRead($0) },
        write: { legacyWrite($0, $1) })
    }

    /// Ask ACPI firmware for S5 soft-off. True means the terminal write was
    /// issued; the platform may still remove power asynchronously, so the
    /// power transition must not roll devices back merely because the next
    /// instruction ran.
    @_semantics("tarwin.context.any")
    public func powerOff() -> Bool {
      guard let powerOffMechanism else { return false }
      switch powerOffMechanism {
      case .legacy(let method):
        return legacyPowerOff(method)
      case .hardwareReduced(let method):
        guard let value = x64ACPIHardwareReducedSleepControl(method.sleepType) else {
          return false
        }
        switch method.register.space {
        case .systemIO:
          guard let port = UInt16(exactly: method.register.address),
            x64PortAccessValid(port, width: 1)
          else { return false }
          x64PortWrite8(port, value)
          return true
        case .systemMemory:
          guard x64ACPIRegisterMappingValid(
            physical: method.register.address, mapped: sleepControlMappedAddress)
          else { return false }
          return x64MMIOWrite8(
            address: sleepControlMappedAddress, value: value, la57: la57)
        }
      }
    }

    /// Ask ACPI firmware for reset. True means the reset-register write was
    /// issued; a write that could not be validated or mapped was not issued.
    @_semantics("tarwin.context.any")
    public func restart() -> Bool {
      guard let resetRegister else { return false }
      switch resetRegister.space {
      case .systemIO:
        return x64ACPIResetSystemIO(resetRegister) == .issued
      case .systemMemory:
        guard x64ACPIRegisterMappingValid(
          physical: resetRegister.address, mapped: resetMappedAddress)
        else { return false }
        return x64ACPIResetSystemMemory(
          resetRegister, mappedAddress: resetMappedAddress, la57: la57) == .issued
      }
    }

    @_semantics("tarwin.context.any")
    public func perform(_ kind: ShutdownKind) -> Bool {
      switch kind {
      case .powerOff: return powerOff()
      case .restart: return restart()
      }
    }
  }
#endif

#if !hasFeature(Embedded) || arch(riscv64)
  import TarwinArchRv64

  /// The SBI reset type of one Tarwin terminal transition. Restart uses the
  /// cold form because Tarwin's generic restart is a complete machine reset;
  /// warm reset is a weaker implementation distinction firmware may offer,
  /// not the portable power contract.
  @_semantics("tarwin.context.any")
  public func rvSystemPowerResetType(_ kind: ShutdownKind) -> RvSystemResetType {
    switch kind {
    case .powerOff: return .shutdown
    case .restart: return .coldReboot
    }
  }
#endif

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  /// The rv64 terminal-power port over SBI SRST. Construction probes the
  /// extension once; a machine without it has no port rather than a terminal
  /// operation that fails only after every device has been quiesced.
  public struct RvSystemPowerPort: Sendable {
    @_semantics("tarwin.context.any")
    public init?() {
      guard rvSystemResetAvailable() else { return nil }
    }

    /// Ask firmware for one terminal transition. SBI defines no successful
    /// return: every error or malformed word reaching this path is refusal
    /// before effect.
    @_semantics("tarwin.context.any")
    public func perform(_ kind: ShutdownKind) -> Bool {
      _ = rvSystemReset(rvSystemPowerResetType(kind), reason: .none)
      return false
    }

    @_semantics("tarwin.context.any")
    public func powerOff() -> Bool { perform(.powerOff) }

    @_semantics("tarwin.context.any")
    public func restart() -> Bool { perform(.restart) }
  }
#endif
