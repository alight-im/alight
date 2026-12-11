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
    private static func accessValid(_ access: X64ACPILegacyControlAccess) -> Bool {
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
    private static func sameBlock(
      _ lhs: X64ACPILegacyControlAccess, _ rhs: X64ACPILegacyControlAccess
    ) -> Bool {
      switch (lhs, rhs) {
      case (.port(let left, _), .port(let right, _)): return left == right
      case (.memory(let lp, let lm, _), .memory(let rp, let rm, _)):
        return lp == rp || lm == rm
      default: return false
      }
    }

    @_semantics("tarwin.context.any")
    public init?(
      pm1a: X64ACPILegacyControlAccess, pm1b: X64ACPILegacyControlAccess?,
      controlLength: UInt8, sleepTypeA: UInt8, sleepTypeB: UInt8
    ) {
      guard controlLength >= 2, sleepTypeA <= 7, sleepTypeB <= 7,
        Self.accessValid(pm1a)
      else { return nil }
      if let pm1b {
        guard !Self.sameBlock(pm1a, pm1b), Self.accessValid(pm1b) else { return nil }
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
