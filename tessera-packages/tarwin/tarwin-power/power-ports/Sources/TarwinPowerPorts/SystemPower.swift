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
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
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
