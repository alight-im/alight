import TarwinPower

// The frequency ports (Tarwin §26.4 rule 1, "caps cluster frequencies"):
// how one CPU's performance request, which `ClusterFrequencyActuator`
// hands to a `PerformanceRequestPort`, reaches the hardware of each
// architecture. x64 writes a model specific register on the calling CPU;
// rv64 asks firmware through the SBI CPPC extension; aarch64 writes the
// memory register firmware describes (a `_CPC` register in system memory,
// an SCMI fast channel), which is TarwinPower's `MappedPerformancePort`
// and needs nothing here.
//
// What a port admits is decided by plain functions, tested hosted; the
// ports are freestanding kernel code, compiled by `check-embedded.sh`.

#if !hasFeature(Embedded) || arch(x86_64)
  /// What an x64 CPU's CPUID says about its performance controls.
  public struct X64PerformanceFeatures: Equatable, Sendable {
    /// IA32_PERF_CTL takes `_PSS` control values (Enhanced SpeedStep).
    public let speedStep: Bool
    /// IA32_HWP_REQUEST exists (hardware-controlled performance states).
    public let hardwareStates: Bool
    /// The AMD P-state control register exists.
    public let amdStates: Bool
    /// The AMD collaborative request register exists.
    public let amdCollaborative: Bool

    public init(speedStep: Bool, hardwareStates: Bool, amdStates: Bool, amdCollaborative: Bool) {
      self.speedStep = speedStep
      self.hardwareStates = hardwareStates
      self.amdStates = amdStates
      self.amdCollaborative = amdCollaborative
    }

    /// From the CPUID words of the calling CPU: ECX of leaf 1, EAX of leaf
    /// 6, EDX of leaf 0x8000_0007 and EBX of leaf 0x8000_0008, each zero
    /// where the CPU has no such leaf. `amd` is whether the vendor is AMD
    /// or Hygon, whose leaves these bits are read in.
    public init(amd: Bool, leaf1ECX: UInt32, leaf6EAX: UInt32, power: UInt32, extended: UInt32) {
      speedStep = !amd && leaf1ECX >> 7 & 1 != 0
      hardwareStates = !amd && leaf6EAX >> 7 & 1 != 0
      amdStates = amd && power >> 7 & 1 != 0
      amdCollaborative = amd && extended >> 27 & 1 != 0
    }
  }

  /// IA32_PERF_CTL.
  public var x64PerformanceControlMSR: UInt32 { 0x199 }
  /// IA32_HWP_REQUEST.
  public var x64HardwareRequestMSR: UInt32 { 0x774 }
  /// The AMD P-state control register.
  public var x64AMDStateControlMSR: UInt32 { 0xc001_0062 }
  /// The AMD collaborative request register.
  public var x64AMDCollaborativeRequestMSR: UInt32 { 0xc001_02b3 }

  /// The model specific register a firmware register names, when it is one
  /// this CPU has and a request is written to. A write to a register the
  /// CPU lacks is a fault in the kernel, so any other register, and any
  /// other address space, is nil: the CPU is then not driven. System I/O
  /// control ports are not admitted (decision PW-098).
  public func x64PerformanceMSR(
    _ register: PerformanceRegister, features: X64PerformanceFeatures
  ) -> UInt32? {
    guard register.space == PerformanceRegister.fixedHardware, register.fieldMask != nil,
      let number = UInt32(exactly: register.address)
    else { return nil }
    switch number {
    case x64PerformanceControlMSR: return features.speedStep ? number : nil
    case x64HardwareRequestMSR: return features.hardwareStates ? number : nil
    case x64AMDStateControlMSR: return features.amdStates ? number : nil
    case x64AMDCollaborativeRequestMSR: return features.amdCollaborative ? number : nil
    default: return nil
    }
  }

  /// A field of a model specific register a request is written to.
  public struct X64PerformanceField: Equatable, Sendable {
    public let msr: UInt32
    public let register: PerformanceRegister

    /// Nil unless `x64PerformanceMSR` admits the register.
    public init?(_ register: PerformanceRegister, features: X64PerformanceFeatures) {
      guard let msr = x64PerformanceMSR(register, features: features) else { return nil }
      self.msr = msr
      self.register = register
    }
  }

  /// Where one x64 CPU's request is written: the desired level (or the
  /// `_PSS` control value) and, where firmware has one, the maximum level.
  public struct X64PerformanceTarget: Equatable, Sendable {
    public let desired: X64PerformanceField?
    public let maximum: X64PerformanceField?

    public init(desired: X64PerformanceField?, maximum: X64PerformanceField? = nil) {
      self.desired = desired
      self.maximum = maximum
    }
  }

  /// Write `control` to the target through `read` and `write`, which act
  /// on the calling CPU's registers. False, with nothing written, when
  /// the target has no field or a field cannot hold the value. Two fields
  /// of one register are written together; the bits around a field are
  /// kept, and a field that is the whole register is written without a
  /// read. The maximum goes first, so the CPU is never asked for more
  /// than a limit that is about to fall.
  public func x64WritePerformance(
    _ control: UInt64, target: X64PerformanceTarget, read: (UInt32) -> UInt64,
    write: (UInt32, UInt64) -> Void
  ) -> Bool {
    guard target.desired != nil || target.maximum != nil else { return false }
    if let desired = target.desired, desired.register.merging(control, into: 0) == nil {
      return false
    }
    if let maximum = target.maximum, maximum.register.merging(control, into: 0) == nil {
      return false
    }
    func old(_ field: X64PerformanceField) -> UInt64 {
      field.register.fieldMask == .max ? 0 : read(field.msr)
    }
    if let desired = target.desired, let maximum = target.maximum, desired.msr == maximum.msr {
      let whole = desired.register.fieldMask == .max || maximum.register.fieldMask == .max
      let before = whole ? 0 : read(desired.msr)
      guard let limited = maximum.register.merging(control, into: before),
        let value = desired.register.merging(control, into: limited)
      else { return false }
      write(desired.msr, value)
      return true
    }
    if let maximum = target.maximum,
      let value = maximum.register.merging(control, into: old(maximum))
    {
      write(maximum.msr, value)
    }
    if let desired = target.desired,
      let value = desired.register.merging(control, into: old(desired))
    {
      write(desired.msr, value)
    }
    return true
  }

  /// What a CPU does to IA32_MISC_ENABLE before IA32_PERF_CTL takes
  /// requests.
  public enum X64SpeedStepEnable: Equatable, Sendable {
    /// Enhanced SpeedStep is on.
    case enabled
    /// Write this value to turn it on.
    case write(UInt64)
    /// Firmware turned it off and locked the choice: the CPU is not driven.
    case locked
  }

  public func x64SpeedStepEnable(miscEnable: UInt64) -> X64SpeedStepEnable {
    if miscEnable >> 16 & 1 != 0 { return .enabled }
    if miscEnable >> 20 & 1 != 0 { return .locked }
    return .write(miscEnable | 1 << 16)
  }
#endif

#if arch(x86_64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  import TarwinArchX64

  /// The performance-control evidence of the calling CPU, read from its own
  /// CPUID leaves. Leaves the CPU does not enumerate are zero, so a feature
  /// bit cannot be manufactured from a missing leaf. GenuineIntel uses the
  /// Intel leaves, AuthenticAMD and HygonGenuine the extended AMD leaves and
  /// any other vendor has no admitted performance control.
  @_semantics("tarwin.context.any")
  public func x64ProbePerformanceFeatures() -> X64PerformanceFeatures {
    func leaf(_ number: UInt32) -> (UInt32, UInt32, UInt32, UInt32) {
      var row = InlineArray<4, UInt32>(repeating: 0)
      var values = (UInt32(0), UInt32(0), UInt32(0), UInt32(0))
      withUnsafeMutableBytes(of: &row) { raw in
        // Invariant: the row is four contiguous aligned UInt32 on this stack
        // frame, alive for the closure and seen through no other type; the
        // routine writes exactly those four words, copied out before reuse.
        let words = unsafe raw.bindMemory(to: UInt32.self)
        if unsafe x64ReadCPUID(leaf: number, subleaf: 0, into: words) {
          values = (unsafe words[0], unsafe words[1], unsafe words[2], unsafe words[3])
        }
      }
      return values
    }

    let leaf0 = leaf(0)
    var leaf1 = (UInt32(0), UInt32(0), UInt32(0), UInt32(0))
    var leaf6 = leaf1
    if leaf0.0 >= 1 { leaf1 = leaf(1) }
    if leaf0.0 >= 6 { leaf6 = leaf(6) }
    let extended0 = leaf(0x8000_0000)
    var power = leaf1
    var extended = leaf1
    if extended0.0 >= 0x8000_0007 { power = leaf(0x8000_0007) }
    if extended0.0 >= 0x8000_0008 { extended = leaf(0x8000_0008) }
    let genuineIntel = leaf0.1 == 0x756e_6547 && leaf0.3 == 0x4965_6e69
      && leaf0.2 == 0x6c65_746e
    let authenticAMD = leaf0.1 == 0x6874_7541 && leaf0.3 == 0x6974_6e65
      && leaf0.2 == 0x444d_4163
    let hygon = leaf0.1 == 0x6f67_7948 && leaf0.3 == 0x6e65_476e
      && leaf0.2 == 0x656e_6975
    let amd = authenticAMD || hygon
    return X64PerformanceFeatures(
      amd: amd, leaf1ECX: genuineIntel ? leaf1.2 : 0, leaf6EAX: genuineIntel ? leaf6.0 : 0,
      power: amd ? power.3 : 0, extended: amd ? extended.1 : 0)
  }

  /// Turn on, on the calling CPU, the performance control its target's
  /// registers belong to: Enhanced SpeedStep for IA32_PERF_CTL, hardware
  /// states for IA32_HWP_REQUEST, collaborative control for the AMD
  /// request register. Each CPU calls it once when it comes up and again
  /// after a sleep that lost its registers. False when firmware locked
  /// Enhanced SpeedStep off: the CPU is then left out of the actuator.
  @_semantics("tarwin.context.any")
  public func x64EnablePerformanceControl(_ target: X64PerformanceTarget) -> Bool {
    var enabled = true
    func enable(_ msr: UInt32) {
      switch msr {
      case x64PerformanceControlMSR:
        switch x64SpeedStepEnable(miscEnable: x64MSR(0x1a0)) {
        case .enabled: break
        case .write(let value): x64WriteMSR(0x1a0, value)
        case .locked: enabled = false
        }
      case x64HardwareRequestMSR:
        // IA32_PM_ENABLE: set once, it stays set until reset.
        if x64MSR(0x770) & 1 == 0 { x64WriteMSR(0x770, 1) }
      case x64AMDCollaborativeRequestMSR:
        if x64MSR(0xc001_02b1) & 1 == 0 { x64WriteMSR(0xc001_02b1, 1) }
      default: break
      }
    }
    if let desired = target.desired { enable(desired.msr) }
    if let maximum = target.maximum, maximum.msr != target.desired?.msr { enable(maximum.msr) }
    return enabled
  }

  /// The x64 CPUs' way to their performance registers. `targets[cpu]` is
  /// each kernel CPU's target; a CPU with neither field is not driven.
  @safe public struct X64PerformancePort: PerformanceRequestPort, @unchecked Sendable {
    private let targets: UnsafeBufferPointer<X64PerformanceTarget>

    // Invariant: the caller of this `@unsafe` initializer keeps `targets`
    // allocated and unchanged while the port or a copy of it is used;
    // every read is bounds-checked.
    @unsafe public init(targets: UnsafeBufferPointer<X64PerformanceTarget>) {
      unsafe self.targets = targets
    }

    public func drives(cpu: Int) -> Bool {
      guard cpu >= 0, unsafe cpu < targets.count else { return false }
      let target = unsafe targets[cpu]
      return target.desired != nil || target.maximum != nil
    }

    @_semantics("tarwin.context.any")
    public func request(_ control: UInt64, cpu: Int) -> Bool {
      guard cpu >= 0, unsafe cpu < targets.count else { return false }
      return x64WritePerformance(
        control, target: unsafe targets[cpu], read: { x64MSR($0) },
        write: { x64WriteMSR($0, $1) })
    }
  }
#endif

#if !hasFeature(Embedded) || arch(riscv64)
  /// The SBI CPPC register a firmware register names (RISC-V functional
  /// fixed hardware: the top four address bits are 1 for an SBI register,
  /// whose number is the low 32). A control and status register (type 2)
  /// is not written from supervisor mode and any other space is not this
  /// port's: nil. SBI registers are written whole, so the field must
  /// start at bit 0.
  public func rvPerformanceRegisterID(_ register: PerformanceRegister) -> UInt32? {
    guard register.space == PerformanceRegister.fixedHardware, register.fieldMask != nil,
      register.bitOffset == 0, register.address >> 60 == 1,
      register.address & 0x0fff_ffff_0000_0000 == 0
    else { return nil }
    return UInt32(truncatingIfNeeded: register.address)
  }

  /// One SBI register a request is written to, and the widest value it
  /// holds.
  public struct RvPerformanceField: Equatable, Sendable {
    public let id: UInt32
    public let limit: UInt64

    /// `probedBits` is firmware's answer to the probe of the register:
    /// its width, zero when it has none. Nil when firmware has no such
    /// register or the register is not an SBI one. The value limit is the
    /// narrower of what firmware's tables and its probe say.
    public init?(_ register: PerformanceRegister, probedBits: UInt64) {
      guard let id = rvPerformanceRegisterID(register), probedBits != 0,
        let mask = register.fieldMask
      else { return nil }
      self.id = id
      limit = probedBits >= 64 ? mask : min(mask, (1 << probedBits) - 1)
    }
  }

  /// Where one hart's request is written.
  public struct RvPerformanceTarget: Equatable, Sendable {
    public let desired: RvPerformanceField?
    public let maximum: RvPerformanceField?

    public init(desired: RvPerformanceField?, maximum: RvPerformanceField? = nil) {
      self.desired = desired
      self.maximum = maximum
    }
  }

  /// Write `control` to the target through `write`, which returns the SBI
  /// error of writing one register of the calling hart (zero for
  /// success). False when the target has no register, a register cannot
  /// hold the value (nothing is written), or firmware refuses a write.
  /// The maximum goes first; when firmware then refuses the desired
  /// level the hart is left capped, which is the safe side of a cap.
  public func rvWritePerformance(
    _ control: UInt64, target: RvPerformanceTarget, write: (UInt32, UInt64) -> Int64
  ) -> Bool {
    guard target.desired != nil || target.maximum != nil else { return false }
    if let desired = target.desired, control > desired.limit { return false }
    if let maximum = target.maximum, control > maximum.limit { return false }
    if let maximum = target.maximum, write(maximum.id, control) != 0 { return false }
    if let desired = target.desired, write(desired.id, control) != 0 { return false }
    return true
  }
#endif

#if arch(riscv64) && os(none) && hasFeature(Embedded) && hasFeature(Extern)
  // Performance.S of TarwinPowerPortsRv64Asm.
  @_extern(c, "tarwin_power_rv64_cppc_probe") private func probe(_ register: UInt64) -> UInt64
  @_extern(c, "tarwin_power_rv64_cppc_write")
  private func write(_ register: UInt64, _ value: UInt64) -> Int64

  /// The field of the calling hart for a firmware register: firmware is
  /// asked whether it has the register. Nil when it has not.
  @_semantics("tarwin.context.any")
  public func rvPerformanceField(_ register: PerformanceRegister) -> RvPerformanceField? {
    guard let id = rvPerformanceRegisterID(register) else { return nil }
    return RvPerformanceField(register, probedBits: probe(UInt64(id)))
  }

  /// The rv64 harts' way to their performance registers, which firmware
  /// keeps. `targets[cpu]` is each kernel CPU's target.
  @safe public struct RvPerformancePort: PerformanceRequestPort, @unchecked Sendable {
    private let targets: UnsafeBufferPointer<RvPerformanceTarget>

    // Invariant: the caller of this `@unsafe` initializer keeps `targets`
    // allocated and unchanged while the port or a copy of it is used;
    // every read is bounds-checked.
    @unsafe public init(targets: UnsafeBufferPointer<RvPerformanceTarget>) {
      unsafe self.targets = targets
    }

    public func drives(cpu: Int) -> Bool {
      guard cpu >= 0, unsafe cpu < targets.count else { return false }
      let target = unsafe targets[cpu]
      return target.desired != nil || target.maximum != nil
    }

    @_semantics("tarwin.context.any")
    public func request(_ control: UInt64, cpu: Int) -> Bool {
      guard cpu >= 0, unsafe cpu < targets.count else { return false }
      return rvWritePerformance(control, target: unsafe targets[cpu]) {
        write(UInt64($0), $1)
      }
    }
  }
#endif
