// §23.2-§23.4 on Intel VMX: one virtual CPU's run path.
//
// `VMXGuestCpu.run` is everything between a `VirtualCpu.run` call and the
// exit record it returns: load the register sets into the VMCS, deliver what
// the in-kernel local APIC has pending, enter the guest, and handle every
// exit the kernel owns (CPUID, model-specific and control registers, the
// APIC's page and MSRs, its timer, the paravirtual calls, extended-state
// control) without leaving the kernel. Only what §23.3 gives the VMM comes
// back: MMIO, port I/O, a forwarded hypercall, wait, shutdown, an exception.
//
// The processor is reached through `VMXProcessor`, so the same code runs on
// a logical CPU in VMX root operation and, in the host tests, against a
// processor that replays exits. The kernel owns what is not the guest's:
// VMXON, the VMCS region and VMPTRLD, the host-state fields, the EPT and its
// invalidation, the thread that runs the vCPU. Decision HV-025.

/// Guest state the VMCS does not hold. `enter` loads it before the guest
/// runs and stores it after: CR2, XCR0 (with the extended state it governs
/// and the debug registers, which travel with the thread's context), and the
/// MSRs the guest reads and writes directly.
public struct VMXVolatileState: Sendable {
  public var cr2: UInt64 = 0
  public var xcr0: UInt64 = 1
  public var star: UInt64 = 0
  public var lstar: UInt64 = 0
  public var cstar: UInt64 = 0
  public var sfmask: UInt64 = 0
  public var kernelGsBase: UInt64 = 0
  public var tscAux: UInt64 = 0
  public init() {}
}

public protocol VMXProcessor {
  /// VMREAD and VMWRITE on the current VMCS, which is this vCPU's. A failed
  /// VMWRITE is remembered and makes the next `enter` fail.
  mutating func read(_ field: UInt32) -> UInt64
  mutating func write(_ field: UInt32, _ value: UInt64)
  /// Run the guest until the next VM exit. `registers` is RAX, then the
  /// entry stub's spill order (RBX, RCX, RDX, RSI, RDI, RBP, R8...R15).
  /// False for VMfail.
  mutating func enter(
    launched: Bool, registers: UnsafeMutablePointer<UInt64>, state: inout VMXVolatileState
  ) -> Bool
  func cpuid(_ leaf: UInt32, _ subleaf: UInt32) -> X64CpuidResult
  func timestamp() -> UInt64
  /// A little-endian load of 1, 2, 4 or 8 bytes of guest memory that does
  /// not cross a page; nil where the guest has no memory.
  func readGuest(physical: UInt64, width: Int) -> UInt64?
  /// The kernel's pinned mapping of a guest record that does not cross a
  /// page, for the paravirtual records the kernel writes.
  func guestRecord(physical: UInt64, length: Int) -> UnsafeMutableRawPointer?
  /// True when the access lies in no guest memory mapping, so it is the
  /// VMM's device access to emulate.
  func isDevice(physical: UInt64, width: UInt64) -> Bool
  /// An EPT violation on mapped memory the kernel can satisfy itself (a
  /// write-tracked page). True when the access may simply be retried.
  mutating func resolve(violation physical: UInt64, write: Bool) -> Bool
  /// Execute INVVPID of the architectural kind. False means the invalidation
  /// did not complete and no translation identifier may be reused on its
  /// evidence. Test doubles that do not model invalidation use the fail-closed
  /// default in `VMXVpid.swift`.
  mutating func invalidateVPID(
    _ kind: VMXVpidInvalidationKind, vpid: UInt16, linearAddress: UInt64
  ) -> Bool
  /// Execute INVEPT of the architectural kind for stage-two maintenance.
  /// False means stale EPT translations may remain and the operation that
  /// needed the invalidation must keep its backing memory quarantined.
  mutating func invalidateEPT(_ kind: VMXEPTInvalidationKind, eptPointer: UInt64) -> Bool
  /// A little-endian load of pinned machine memory backing a VMCS object
  /// (the APICv page or posted-interrupt descriptor). Nil means the memory
  /// is absent or not coherently readable; this is never guest evidence.
  func readMachine(physical: UInt64, width: Int) -> UInt64?
  /// A complete little-endian store of pinned machine memory backing a VMCS
  /// object. False means no publication happened and entry is fail-closed.
  func writeMachine(physical: UInt64, width: Int, value: UInt64) -> Bool
  /// Atomically read and clear the posted-vector map and outstanding-
  /// notification bit of the posted-interrupt descriptor at `physical`.
  /// Atomic exchange word by word is sufficient: vectors posted after one
  /// word's exchange remain in the descriptor for the next synchronization,
  /// while none committed before it can be lost. Nil means the descriptor is
  /// absent or not coherently accessible; APICv entry is then fail-closed.
  mutating func claimPostedInterrupts(physical: UInt64) -> VectorSet?
}

extension VMXProcessor {
  public func readMachine(physical: UInt64, width: Int) -> UInt64? { nil }
  public func writeMachine(physical: UInt64, width: Int, value: UInt64) -> Bool { false }
  public mutating func claimPostedInterrupts(physical: UInt64) -> VectorSet? { nil }
}

/// The VMX capability MSRs, read by the kernel on the logical CPU.
public struct VMXCapabilities: Sendable {
  public var basic: UInt64  // IA32_VMX_BASIC
  public var pin: UInt64  // IA32_VMX_TRUE_PINBASED_CTLS
  public var primary: UInt64  // IA32_VMX_TRUE_PROCBASED_CTLS
  public var secondary: UInt64  // IA32_VMX_PROCBASED_CTLS2
  public var entry: UInt64  // IA32_VMX_TRUE_ENTRY_CTLS
  public var exit: UInt64  // IA32_VMX_TRUE_EXIT_CTLS
  public var misc: UInt64  // IA32_VMX_MISC
  public var cr0Fixed0: UInt64
  public var cr4Fixed0: UInt64
  public init(
    basic: UInt64, pin: UInt64, primary: UInt64, secondary: UInt64, entry: UInt64, exit: UInt64,
    misc: UInt64, cr0Fixed0: UInt64, cr4Fixed0: UInt64
  ) {
    self.basic = basic
    self.pin = pin
    self.primary = primary
    self.secondary = secondary
    self.entry = entry
    self.exit = exit
    self.misc = misc
    self.cr0Fixed0 = cr0Fixed0
    self.cr4Fixed0 = cr4Fixed0
  }
}

/// The controls a general guest runs under, or nil on a processor that
/// cannot run one: EPT with an unrestricted guest (real mode runs as it is,
/// so a CPU started by INIT/SIPI needs no emulation), the preemption timer,
/// virtual NMIs, MSR bitmaps, and EFER and PAT switched by the VMCS.
public struct VMXGuestControls: Sendable {
  public let revision: UInt32
  public let pin, primary, secondary, entry, exit: UInt32
  /// The preemption timer counts down once per 2^timerShift TSC ticks.
  public let timerShift: UInt8
  /// CR0 and CR4 bits VMX operation needs set whatever the guest wrote.
  public let cr0Fixed, cr4Fixed: UInt64
  public let rdtscp, invpcid, tscScaling, vpid: Bool
  /// APICv capability bits. They are not enabled merely because the hardware
  /// has them: a vCPU receives them only when its configuration supplies the
  /// pinned backing pages and notification vector they consume.
  public let tprShadow, virtualizeApicAccesses, virtualizeX2Apic: Bool
  public let apicRegisterVirtualization, virtualInterruptDelivery, postedInterrupts: Bool
  /// The complete APICv composition used by Tarwin: virtual-APIC page,
  /// register/write virtualization, virtual interrupt delivery and posted
  /// interrupts. A partial capability set is not exposed as a half-feature.
  public var apicv: Bool {
    tprShadow && virtualizeApicAccesses && virtualizeX2Apic
      && apicRegisterVirtualization && virtualInterruptDelivery && postedInterrupts
  }

  private static func adjusted(_ required: UInt64, _ optional: UInt64, _ msr: UInt64) -> UInt32? {
    let allowed = msr >> 32
    guard required & ~allowed == 0 else { return nil }
    return UInt32(required | optional & allowed | msr & 0xffff_ffff)
  }

  public init?(_ c: VMXCapabilities) {
    // True capability MSRs, write-back memory type for the VMCS.
    guard c.basic >> 55 & 1 != 0, c.basic >> 50 & 15 == 6 else { return nil }
    // External-interrupt and NMI exiting, virtual NMIs, preemption timer.
    // TSC offsetting, HLT, MWAIT, CR8 load and store, unconditional I/O,
    // MSR bitmaps, MONITOR, secondary controls.
    let wanted: UInt64 =
      1 << 3 | 1 << 7 | 1 << 10 | 1 << 19 | 1 << 20 | 1 << 24 | 1 << 28 | 1 << 29 | 1 << 31
    guard let pin = Self.adjusted(1 | 1 << 3 | 1 << 5 | 1 << 6, 0, c.pin),
      let primary = Self.adjusted(wanted, 0, c.primary),
      // The guest owns CR3 and INVLPG under EPT; the windows start closed.
      primary & (1 << 2 | 1 << 9 | 1 << 15 | 1 << 16 | 1 << 22) == 0,
      c.primary >> 32 & (1 << 2 | 1 << 22) == 1 << 2 | 1 << 22,
      // EPT and unrestricted guest; RDTSCP, VPID, INVPCID and TSC scaling
      // where present. VPID is optional hardware support, but a machine that
      // elects to use it below must allocate identifiers through VMXVpidPool.
      let secondary = Self.adjusted(1 << 1 | 1 << 7, 1 << 3 | 1 << 5 | 1 << 12 | 1 << 25, c.secondary),
      // Load EFER and PAT. The IA-32e bit follows the guest's mode.
      let entry = Self.adjusted(1 << 14 | 1 << 15, 0, c.entry), entry & (1 << 9) == 0,
      c.entry >> 32 & (1 << 9) != 0,
      // 64-bit host; save and load EFER and PAT.
      let exit = Self.adjusted(1 << 9 | 1 << 18 | 1 << 19 | 1 << 20 | 1 << 21, 0, c.exit)
    else { return nil }
    revision = UInt32(c.basic & 0x7fff_ffff)
    self.pin = pin
    self.primary = primary
    self.secondary = secondary
    self.entry = entry
    self.exit = exit
    timerShift = UInt8(c.misc & 31)
    // An unrestricted guest may clear PE and PG.
    cr0Fixed = c.cr0Fixed0 & ~(1 | 1 << 31)
    cr4Fixed = c.cr4Fixed0
    rdtscp = secondary >> 3 & 1 != 0
    invpcid = secondary >> 12 & 1 != 0
    tscScaling = secondary >> 25 & 1 != 0
    vpid = secondary >> 5 & 1 != 0
    tprShadow = c.primary >> 32 & (1 << 21) != 0
    virtualizeApicAccesses = c.secondary >> 32 & 1 != 0
    virtualizeX2Apic = c.secondary >> 32 & (1 << 4) != 0
    apicRegisterVirtualization = c.secondary >> 32 & (1 << 8) != 0
    virtualInterruptDelivery = c.secondary >> 32 & (1 << 9) != 0
    postedInterrupts = c.pin >> 32 & (1 << 7) != 0
  }
}

public struct VMXGuestConfiguration: Sendable {
  /// This vCPU's index in the machine, and in its APIC bus.
  public var index: Int
  public var cpuCount: Int
  public var physicalBits: UInt8
  public var cr4Allowed: UInt64
  /// EPT pointer and the physical address of this vCPU's MSR bitmap page.
  public var eptPointer: UInt64
  public var msrBitmap: UInt64
  /// The guest TSC's frequency, and the guest TSC value at which the
  /// machine's paravirtual clock reads zero. `hostTscHz` is the host TSC's
  /// frequency; nil means the two are identical. Guest TSC is scaled host
  /// TSC plus `tscOffset`.
  public var tscHz: UInt64
  public var hostTscHz: UInt64?
  public var tscOffset: UInt64
  public var clockOrigin: UInt64
  /// Nanoseconds since 1970 at the clock's zero, for the wall-clock record.
  public var wallClock: UInt64
  /// The instruction-set groups the machine was created with (HV-030).
  public var features: X64GuestFeatures
  /// True when this machine uses VPIDs. The vCPU can then enter only through
  /// the pool-taking `run` overload, so an identifier cannot be invented or
  /// reused across logical CPUs without the allocator's generation proof.
  public var vpid: Bool
  /// Intel APICv backing placement. Nil keeps the software local-APIC exit
  /// path; non-nil requires the complete capability set in `controls.apicv`.
  public var apicv: X64ApicvConfiguration?
  /// The exception bitmap the monitor asked to see. Bit `n` intercepts
  /// exception vector `n`; zero is the default in which only host events
  /// produce the exception/NMI exit reason. #MC is always added by the run
  /// path as host evidence and is never part of the monitor-visible contract.
  /// This is machine-composition input rather than a create-call feature bit
  /// because §23.3 makes the monitor, not the guest, owner of exception
  /// interception.
  public var exceptions: UInt32
  public init(
    index: Int, cpuCount: Int, physicalBits: UInt8, cr4Allowed: UInt64, eptPointer: UInt64,
    msrBitmap: UInt64, tscHz: UInt64, tscOffset: UInt64, clockOrigin: UInt64, wallClock: UInt64,
    hostTscHz: UInt64? = nil, features: X64GuestFeatures = .all, vpid: Bool = false,
    apicv: X64ApicvConfiguration? = nil, exceptions: UInt32 = 0
  ) {
    self.features = features
    self.vpid = vpid
    self.apicv = apicv
    self.exceptions = exceptions
    self.index = index
    self.cpuCount = cpuCount
    self.physicalBits = physicalBits
    self.cr4Allowed = cr4Allowed
    self.eptPointer = eptPointer
    self.msrBitmap = msrBitmap
    self.tscHz = tscHz
    self.hostTscHz = hostTscHz
    self.tscOffset = tscOffset
    self.clockOrigin = clockOrigin
    self.wallClock = wallClock
  }
}

public enum VMXGuestEffect: Equatable, Sendable {
  /// A message this vCPU sent reached another CPU's APIC (HV-024).
  case ipi(X64IpiEffect)
  /// Paravirtual hints (HV-019): wake `cpu` from its halt; prefer `cpu`.
  case kick(cpu: Int)
  case yield(cpu: Int)
}

public enum VMXRunOutcome {
  /// What `VirtualCpu.run` returns to the VMM.
  case exit(ExitRecord)
  /// The host needs the CPU (an interrupt for it arrived, or the slice
  /// ended). Nothing is owed to the VMM; `run` again continues the guest.
  case preempted
  /// A load exit is pending and the VMM supplied no value (set 2).
  case incomplete
  /// VMfail or a VM-entry failure. The vCPU does not run again.
  case failed
}

private enum Field {
  static let vpid: UInt32 = 0x0000
  static let postedVector: UInt32 = 0x0002, guestInterruptStatus: UInt32 = 0x0810
  static let virtualApicPage: UInt32 = 0x2012, apicAccessPage: UInt32 = 0x2014
  static let postedDescriptor: UInt32 = 0x2016
  static let eoiExitBitmap: UInt32 = 0x201c
  static let eptPointer: UInt32 = 0x201a, msrBitmap: UInt32 = 0x2004, tscOffset: UInt32 = 0x2010
  static let tscMultiplier: UInt32 = 0x2032
  static let link: UInt32 = 0x2800, debugControl: UInt32 = 0x2802, pat: UInt32 = 0x2804
  static let efer: UInt32 = 0x2806, pdpte: UInt32 = 0x280a, guestPhysical: UInt32 = 0x2400
  static let pin: UInt32 = 0x4000, primary: UInt32 = 0x4002, exceptions: UInt32 = 0x4004
  static let secondary: UInt32 = 0x401e, exitControls: UInt32 = 0x400c
  static let entryControls: UInt32 = 0x4012, entryEvent: UInt32 = 0x4016
  static let entryError: UInt32 = 0x4018, entryLength: UInt32 = 0x401a
  static let reason: UInt32 = 0x4402, exitEvent: UInt32 = 0x4404, exitEventError: UInt32 = 0x4406
  static let vectoring: UInt32 = 0x4408, vectoringError: UInt32 = 0x440a, length: UInt32 = 0x440c
  static let interruptibility: UInt32 = 0x4824, activity: UInt32 = 0x4826
  static let timer: UInt32 = 0x482e
  static let cr0Mask: UInt32 = 0x6000, cr4Mask: UInt32 = 0x6002
  static let cr0Shadow: UInt32 = 0x6004, cr4Shadow: UInt32 = 0x6006
  static let qualification: UInt32 = 0x6400, linear: UInt32 = 0x640a
  static let cr0: UInt32 = 0x6800, cr3: UInt32 = 0x6802, cr4: UInt32 = 0x6804
  static let gdtrBase: UInt32 = 0x6816, idtrBase: UInt32 = 0x6818
  static let gdtrLimit: UInt32 = 0x4810, idtrLimit: UInt32 = 0x4812
  static let dr7: UInt32 = 0x681a, rsp: UInt32 = 0x681c, rip: UInt32 = 0x681e
  static let rflags: UInt32 = 0x6820
  // Segment fields by VMCS index: ES, CS, SS, DS, FS, GS, LDTR, TR.
  static func selector(_ i: Int) -> UInt32 { 0x800 + 2 * UInt32(i) }
  static func limit(_ i: Int) -> UInt32 { 0x4800 + 2 * UInt32(i) }
  static func rights(_ i: Int) -> UInt32 { 0x4814 + 2 * UInt32(i) }
  static func base(_ i: Int) -> UInt32 { 0x6806 + 2 * UInt32(i) }
  static let cs = 1, ss = 2, tr = 7
}

private let cr0NE: UInt64 = 1 << 5, cr0NW: UInt64 = 1 << 29, cr0CD: UInt64 = 1 << 30
private let cr0PG: UInt64 = 1 << 31
private let eferLME: UInt64 = 1 << 8, eferLMA: UInt64 = 1 << 10

public struct VMXGuestCpu {
  /// APIC bus cycles are TSC ticks divided by 2^busShift.
  public static let busShift: UInt64 = 4
  /// Words of `registers`: RAX, the fourteen spills, RSP.
  public static let registerWords = 16

  public let controls: VMXGuestControls
  public let configuration: VMXGuestConfiguration
  public let cpuid: X64GuestCpuid
  private let registers: UnsafeMutablePointer<UInt64>
  private let system: UnsafeMutablePointer<UInt64>

  /// Register set 1.
  public var pc: UInt64 = 0xfff0
  public var flags: UInt64 = 2
  /// Register set 2.
  public var completion = ExitCompletion()
  /// The VMM wrote set 3, or the vCPU was reset: `system` is loaded into
  /// the VMCS at the next run.
  public var systemDirty = true
  /// The guest has run since `system` was last read from the VMCS.
  public private(set) var systemStale = false
  public var volatile = VMXVolatileState()
  public var steal = StealTimeAccount()
  public private(set) var failed = false

  private var launched = false
  private var primary: UInt32
  private var entry: UInt32
  private var efer: UInt64 = 0
  /// The host-to-guest TSC ratio, nil where the frequencies are identical
  /// and the processor's scaling control is not needed. Its own offset is
  /// always zero; `tscOffset` below is the architectural additive offset.
  private let tscScaling: X64TscScaling?
  private var tscOffset: UInt64
  private var lastTimer: UInt64 = 0
  private var timerStarted = false
  private var access: X64MMIOAccess?
  /// A device memory-source arithmetic read whose result is a register
  /// write, RFLAGS or both.
  private var readOperation: X64MMIOReadOperation?
  /// A device memory-destination arithmetic instruction split into its
  /// ordered read and write exits.
  private var modifyOperation: X64MMIOMemoryModifyOperation?
  /// One device-memory iteration of a STOS, LODS or SCAS string instruction.
  private var stringOperation: X64MMIOStringOperation?
  /// True only after this exact software APIC state has been written to the
  /// backing page. Before then an empty or stale backing page is not evidence
  /// that hardware consumed pending bits or ended interrupts in service.
  private var apicvPublished = false
  private var portWidth: UInt8 = 0
  private var event: UInt32 = 0
  private var eventError: UInt32 = 0
  private var eventLength: UInt32 = 0
  private var clockRecord: UInt64?
  private var stealRecord: UInt64?
  private var kicked = false
  private var halted = false
  /// Set 4 said the guest was halted: the next `run` reports the wait again.
  private var resumeHalted = false
  /// INIT has happened since the VMCS was last entered: the next use of
  /// the interruptibility state finds none.
  private var blockingReset = false
  private var clockOrigin: UInt64
  /// The VMCS VPID lease currently travelling with this vCPU. It is a
  /// software allocation token, never guest-visible state. Zero means none.
  /// The owner distinguishes otherwise identical numeric/generation leases
  /// made by different logical-CPU pools, so migration cannot accidentally
  /// adopt another vCPU's cached translations.
  public private(set) var vpidIdentifier: UInt16 = 0
  public private(set) var vpidGeneration: UInt64 = 0
  public private(set) var vpidOwner: UInt64 = 0

  /// `registers` (16 words) and `system` (the 24 words of set 3, holding
  /// valid state such as `X64SystemRegisters.reset`) are this vCPU's
  /// private save area and outlive it. `bitmap` is the page at
  /// `configuration.msrBitmap`.
  public init?(
    controls: VMXGuestControls, configuration: VMXGuestConfiguration, apicIdentifier: UInt32,
    registers: UnsafeMutablePointer<UInt64>, system: UnsafeMutablePointer<UInt64>,
    bitmap: UnsafeMutableRawPointer
  ) {
    let hostTscHz = configuration.hostTscHz ?? configuration.tscHz
    guard configuration.index >= 0, configuration.index < configuration.cpuCount,
      configuration.tscHz != 0, hostTscHz != 0,
      configuration.msrBitmap & 0xfff == 0,
      configuration.cr4Allowed & controls.cr4Fixed == 0,
      !configuration.vpid || controls.vpid,
      configuration.apicv == nil || controls.apicv
    else { return nil }
    if let apicv = configuration.apicv {
      // VMCS physical references are machine-memory addresses in the width
      // the processor can address, and cannot alias this vCPU's MSR bitmap.
      guard apicv.virtualApicPage >> UInt64(configuration.physicalBits) == 0,
        apicv.postedInterruptDescriptor >> UInt64(configuration.physicalBits) == 0,
        apicv.apicAccessPage >> UInt64(configuration.physicalBits) == 0,
        apicv.virtualApicPage >> 12 != configuration.msrBitmap >> 12,
        apicv.apicAccessPage >> 12 != configuration.msrBitmap >> 12,
        apicv.postedInterruptDescriptor + 63 < configuration.msrBitmap
          || apicv.postedInterruptDescriptor > configuration.msrBitmap + 4095
      else { return nil }
    }
    if hostTscHz != configuration.tscHz {
      guard controls.tscScaling,
        let scaling = X64TscScaling(
          hostHz: hostTscHz, guestHz: configuration.tscHz, encoding: .vmx)
      else { return nil }
      tscScaling = scaling
    } else {
      tscScaling = nil
    }
    self.controls = controls
    self.configuration = configuration
    self.registers = registers
    self.system = system
    cpuid = X64GuestCpuid(
      cpuCount: UInt32(configuration.cpuCount), apicIdentifier: apicIdentifier,
      physicalBits: configuration.physicalBits, cr4Allowed: configuration.cr4Allowed,
      rdtscp: controls.rdtscp, invpcid: controls.invpcid, features: configuration.features)
    primary = controls.primary | (configuration.apicv == nil ? 0 : 1 << 21)
    entry = controls.entry
    tscOffset = configuration.tscOffset
    clockOrigin = configuration.clockOrigin
    // Every MSR exits except those the VMCS or `VMXVolatileState` switch.
    let bytes = bitmap.bindMemory(to: UInt8.self, capacity: 4096)
    for i in 0..<4096 { bytes[i] = 0xff }
    func pass(_ msr: UInt32) {
      let high = msr >= 0xc000_0000
      let bit = Int(msr & 0x1fff)
      let at = (high ? 1024 : 0) + bit / 8
      bytes[at] &= ~(1 << UInt8(bit % 8))
      bytes[2048 + at] &= ~(1 << UInt8(bit % 8))
    }
    pass(0x174)
    pass(0x175)
    pass(0x176)
    pass(0x277)
    for msr: UInt32 in 0xc000_0081...0xc000_0084 { pass(msr) }
    for msr: UInt32 in 0xc000_0100...0xc000_0102 { pass(msr) }
    if controls.rdtscp { pass(0xc000_0103) }
  }

  // MARK: Registers

  private static func slot(_ index: UInt64) -> Int {
    switch index & 15 {
    case 0: return 0
    case 1: return 2
    case 2: return 3
    case 3: return 1
    case 4: return 15
    case 5: return 6
    case 6: return 4
    case 7: return 5
    // R8...R15 follow RBP in the spill order: words 7 to 14.
    case let high: return Int(high) - 1
    }
  }
  private func gpr<P: VMXProcessor>(_ index: UInt64, _ p: inout P) -> UInt64 {
    index & 15 == 4 ? p.read(Field.rsp) : registers[Self.slot(index)]
  }
  private func setGpr<P: VMXProcessor>(_ index: UInt64, _ value: UInt64, _ p: inout P) {
    if index & 15 == 4 { p.write(Field.rsp, value) } else { registers[Self.slot(index)] = value }
  }
  private var rax: UInt64 {
    get { registers[0] }
    nonmutating set { registers[0] = newValue }
  }
  private var rcx: UInt64 { registers[2] }
  private var rdx: UInt64 {
    get { registers[3] }
    nonmutating set { registers[3] = newValue }
  }

  // Set 3 segment order (CS, DS, ES, FS, GS, SS, TR, LDTR) to VMCS order.
  private static let segmentField: InlineArray<8, Int> = [1, 3, 0, 4, 5, 2, 7, 6]

  private var cr0Mask: UInt64 { controls.cr0Fixed | cr0NE | cr0NW | cr0CD | cr0PG }

  private mutating func loadSystem<P: VMXProcessor>(_ p: inout P) {
    let cr0 = system[0], cr4 = system[2]
    efer = system[3]
    p.write(Field.cr0, cr0 & ~(cr0NW | cr0CD) | controls.cr0Fixed)
    p.write(Field.cr0Shadow, cr0)
    p.write(Field.cr3, system[1])
    p.write(Field.cr4, cr4 | controls.cr4Fixed)
    p.write(Field.cr4Shadow, cr4)
    p.write(Field.efer, efer)
    entry = controls.entry | (efer & eferLMA != 0 ? 1 << 9 : 0)
    p.write(Field.entryControls, UInt64(entry))
    p.write(Field.gdtrBase, system[4])
    p.write(Field.gdtrLimit, system[5])
    p.write(Field.idtrBase, system[6])
    p.write(Field.idtrLimit, system[7])
    for i in 0..<8 {
      let field = Self.segmentField[i]
      let word = system[8 + 2 * i]
      let attributes = word >> 16 & 0xffff
      var rights = attributes & 0xff | (attributes & 0xf00) << 4
      if attributes & 0x80 == 0 {
        rights = 1 << 16
      } else if i < 6 {
        rights |= 1  // a loaded segment has been accessed
      } else if i == 6 && efer & eferLMA != 0 {
        rights = rights & ~0xf | 11
      }
      p.write(Field.selector(field), word & 0xffff)
      p.write(Field.limit(field), word >> 32)
      p.write(Field.rights(field), rights)
      p.write(Field.base(field), system[9 + 2 * i])
    }
    loadPointers(&p, cr0: cr0, cr4: cr4, cr3: system[1])
  }

  /// PAE paging outside long mode reads its four directory pointers from
  /// the VMCS.
  private func loadPointers<P: VMXProcessor>(_ p: inout P, cr0: UInt64, cr4: UInt64, cr3: UInt64) {
    guard cr0 & cr0PG != 0, cr4 >> 5 & 1 != 0, efer & eferLMA == 0 else { return }
    for i: UInt64 in 0..<4 {
      p.write(
        Field.pdpte + 2 * UInt32(i),
        p.readGuest(physical: cr3 & 0xffff_ffe0 + 8 * i, width: 8) ?? 0)
    }
  }

  private func guestCr0<P: VMXProcessor>(_ p: inout P) -> UInt64 {
    p.read(Field.cr0) & ~cr0Mask | p.read(Field.cr0Shadow) & cr0Mask
  }
  private func guestCr4<P: VMXProcessor>(_ p: inout P) -> UInt64 {
    p.read(Field.cr4) & configuration.cr4Allowed
  }

  /// Bring `system` up to date with the VMCS (a set 3 read). The VMCS is
  /// current on the calling CPU.
  public mutating func captureSystem<P: VMXProcessor>(_ p: inout P) {
    guard systemStale, !systemDirty else { return }
    systemStale = false
    system[0] = guestCr0(&p)
    system[1] = p.read(Field.cr3)
    system[2] = guestCr4(&p)
    system[3] = p.read(Field.efer)
    system[4] = p.read(Field.gdtrBase)
    system[5] = p.read(Field.gdtrLimit) & 0xffff
    system[6] = p.read(Field.idtrBase)
    system[7] = p.read(Field.idtrLimit) & 0xffff
    for i in 0..<8 {
      let field = Self.segmentField[i]
      let rights = p.read(Field.rights(field))
      var attributes = rights & 0xff | rights >> 4 & 0xf00
      if rights >> 16 & 1 != 0 { attributes &= ~0x80 }
      system[8 + 2 * i] =
        p.read(Field.selector(field)) & 0xffff | attributes << 16
        | (p.read(Field.limit(field)) & 0xffff_ffff) << 32
      system[9 + 2 * i] = p.read(Field.base(field))
    }
  }

  /// Fill a freshly cleared, current VMCS with everything but the host
  /// state, which is the kernel's.
  public mutating func install<P: VMXProcessor>(_ p: inout P) {
    var pin = controls.pin
    var secondary = controls.secondary
    if let apicv = configuration.apicv {
      // APICv is a complete composition, not a menu of independent bits.
      // The access address is the architectural local-APIC page this model
      // owns (the APIC does not implement relocation to another page).
      pin |= 1 << 7
      secondary |= 1 | 1 << 4 | 1 << 8 | 1 << 9
      p.write(Field.virtualApicPage, apicv.virtualApicPage)
      p.write(Field.apicAccessPage, apicv.apicAccessPage)
      p.write(Field.postedDescriptor, apicv.postedInterruptDescriptor)
      p.write(Field.postedVector, UInt64(apicv.notificationVector))
      // Virtualized EOI is reported for every external vector, so software
      // arbitration and the hardware ISR cannot drift apart silently.
      for i: UInt32 in 0..<4 { p.write(Field.eoiExitBitmap + 2 * i, UInt64.max) }
      p.write(Field.guestInterruptStatus, 0)
    } else {
      p.write(Field.virtualApicPage, 0)
      p.write(Field.apicAccessPage, 0)
      p.write(Field.postedDescriptor, 0)
      p.write(Field.postedVector, 0)
      for i: UInt32 in 0..<4 { p.write(Field.eoiExitBitmap + 2 * i, 0) }
      p.write(Field.guestInterruptStatus, 0)
    }
    if tscScaling == nil { secondary &= ~(1 << 25) }
    if !configuration.vpid { secondary &= ~(1 << 5) }
    p.write(Field.pin, UInt64(pin))
    p.write(Field.primary, UInt64(primary))
    p.write(Field.secondary, UInt64(secondary))
    p.write(Field.vpid, UInt64(vpidIdentifier))
    p.write(Field.exitControls, UInt64(controls.exit))
    p.write(Field.entryControls, UInt64(entry))
    p.write(Field.eptPointer, configuration.eptPointer)
    p.write(Field.msrBitmap, configuration.msrBitmap)
    p.write(Field.tscOffset, tscOffset)
    if let tscScaling {
      p.write(Field.tscMultiplier, tscScaling.ratio)
    }
    p.write(Field.link, .max)
    // #MC always reaches the host; the monitor's requested exceptions are
    // added to that kernel-owned bit, matching the SVM composition.
    p.write(Field.exceptions, UInt64(configuration.exceptions | 1 << 18))
    // Page-fault error-code mask and match, CR3 target count, and the
    // three MSR-list counts.
    p.write(0x4006, 0)
    p.write(0x4008, 0)
    p.write(0x400a, 0)
    p.write(0x400e, 0)
    p.write(0x4010, 0)
    p.write(0x4014, 0)
    p.write(Field.entryEvent, 0)
    p.write(Field.cr0Mask, cr0Mask)
    p.write(Field.cr4Mask, ~configuration.cr4Allowed)
    p.write(Field.debugControl, 0)
    p.write(Field.pat, 0x0007_0406_0007_0406)
    p.write(Field.dr7, 0x400)
    // Pending debug exceptions and the SYSENTER MSRs.
    p.write(0x6822, 0)
    p.write(0x482a, 0)
    p.write(0x6824, 0)
    p.write(0x6826, 0)
    p.write(Field.interruptibility, 0)
    p.write(Field.activity, 0)
    systemDirty = true
  }

  /// Lease or refresh this vCPU's VPID on the logical CPU whose pool is
  /// supplied, then write the non-zero identifier into the current VMCS.
  /// The machine owner calls this immediately before every entry through the
  /// pool-taking `run` overload. Refusal is fail-closed because entering with
  /// zero or with a lease of another CPU/generation can consume stale combined
  /// translations. No identifier is flushed merely because the lease changed:
  /// the allocator's per-CPU generation and wrap invalidation provide the
  /// freshness proof.
  @discardableResult public mutating func assignVpid<P: VMXProcessor>(
    _ p: inout P, pool: inout VMXVpidPool
  ) -> Bool {
    guard configuration.vpid else { return true }
    guard controls.vpid,
      let assignment = pool.assign(
        current: vpidIdentifier, currentGeneration: vpidGeneration,
        currentOwner: vpidOwner,
        invalidateAllContexts: {
          p.invalidateVPID(.allContexts, vpid: 0, linearAddress: 0)
        })
    else {
      failed = true
      return false
    }
    vpidIdentifier = assignment.vpid
    vpidGeneration = assignment.generation
    vpidOwner = assignment.owner
    p.write(Field.vpid, UInt64(assignment.vpid))
    return true
  }

  /// INIT (HV-024 `.initialized`): the architectural reset state. The vCPU
  /// is not running.
  public mutating func initialize() {
    X64SystemRegisters.reset(into: UnsafeMutableBufferPointer(start: system, count: 24))
    for i in 0..<Self.registerWords { registers[i] = 0 }
    rdx = 0x600
    pc = 0xfff0
    flags = 2
    volatile.cr2 = 0
    volatile.xcr0 = 1
    systemDirty = true
    completion.redirected()
    access = nil
    readOperation = nil
    modifyOperation = nil
    stringOperation = nil
    event = 0
    kicked = false
    halted = false
    resumeHalted = false
    // INIT ends blocking by STI, by MOV SS and by NMI; the VMCS is not
    // necessarily current here, so the field is cleared when it next is.
    blockingReset = true
  }

  // MARK: Register set 4 (HV-028)

  /// Set 4 read: fill `words` (24) with the extended state. The VMCS is
  /// current, the vCPU is not running, and the caller has stored the
  /// processor's values into `volatile`. The debug registers DR0-DR3 and
  /// DR6 travel with the vCPU thread's context: their five words are the
  /// caller's to fill. False while the last exit is still owed its
  /// completion, when the sets are not yet the state after the instruction.
  public mutating func captureExtended<P: VMXProcessor>(
    _ p: inout P, bus: X64ApicBus, into words: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    typealias R = X64ExtendedRegisters
    precondition(words.count == R.wordCount)
    guard !completion.owed, !failed else { return false }
    words[R.sysenterCs] = p.read(0x482a) & 0xffff_ffff
    words[R.sysenterEsp] = p.read(0x6824)
    words[R.sysenterEip] = p.read(0x6826)
    words[R.star] = volatile.star
    words[R.lstar] = volatile.lstar
    words[R.cstar] = volatile.cstar
    words[R.sfmask] = volatile.sfmask
    words[R.kernelGsBase] = volatile.kernelGsBase
    words[R.pat] = p.read(Field.pat)
    words[R.tscAux] = controls.rdtscp ? volatile.tscAux : 0
    words[R.xcr0] = volatile.xcr0
    words[R.cr2] = volatile.cr2
    words[R.dr7] = p.read(Field.dr7) & 0xffff_ffff
    words[R.tsc] = guestTsc(p.timestamp())
    let waiting = bus.waitingForStartup[configuration.index]
    let blocked = waiting || blockingReset ? 0 : p.read(Field.interruptibility)
    var activity: UInt64 = waiting ? R.awaitingStartup : 0
    if !waiting, halted || resumeHalted { activity |= R.halted }
    if blocked & 1 != 0 { activity |= R.blockedBySti }
    if blocked & 2 != 0 { activity |= R.blockedByMovSs }
    if blocked & 8 != 0 { activity |= R.nmiBlocked }
    words[R.activity] = activity
    var pending = UInt64(event)
    if event >> 11 & 1 != 0 { pending |= UInt64(eventError) << 32 }
    if event >> 8 & 7 >= 4 { pending |= UInt64(eventLength) << 32 }
    words[R.event] = pending
    words[R.clock] = clockRecord.map { $0 | 1 } ?? 0
    words[R.stealTime] = stealRecord.map { $0 | 1 } ?? 0
    words[R.clockOrigin] = clockOrigin
    return true
  }

  /// Set 4 write: install `words`, which `validExtended` accepted. The VMCS
  /// is current and filled (`install`), and the vCPU is not running. The
  /// caller loads DR0-DR3 and DR6 into the thread's context and `volatile`
  /// into the processor before the next entry.
  public mutating func loadExtended<P: VMXProcessor>(
    _ p: inout P, bus: inout X64ApicBus, from words: UnsafeBufferPointer<UInt64>
  ) {
    typealias R = X64ExtendedRegisters
    precondition(words.count == R.wordCount)
    p.write(0x482a, words[R.sysenterCs])
    p.write(0x6824, words[R.sysenterEsp])
    p.write(0x6826, words[R.sysenterEip])
    volatile.star = words[R.star]
    volatile.lstar = words[R.lstar]
    volatile.cstar = words[R.cstar]
    volatile.sfmask = words[R.sfmask]
    volatile.kernelGsBase = words[R.kernelGsBase]
    p.write(Field.pat, words[R.pat])
    volatile.tscAux = words[R.tscAux]
    volatile.xcr0 = words[R.xcr0]
    volatile.cr2 = words[R.cr2]
    p.write(Field.dr7, words[R.dr7])
    tscOffset = words[R.tsc] &- scaledHostTsc(p.timestamp())
    p.write(Field.tscOffset, tscOffset)
    // The APIC timer counts from the next run, and backing written for the
    // prior state is not evidence about the restored one.
    timerStarted = false
    apicvPublished = false
    let activity = words[R.activity]
    bus.restore(cpu: configuration.index, waitingForStartup: activity & R.awaitingStartup != 0)
    halted = false
    resumeHalted = activity & R.halted != 0
    kicked = false
    var blocked: UInt64 = 0
    if activity & R.blockedBySti != 0 { blocked |= 1 }
    if activity & R.blockedByMovSs != 0 { blocked |= 2 }
    if activity & R.nmiBlocked != 0 { blocked |= 8 }
    p.write(Field.interruptibility, blocked)
    blockingReset = false
    let pending = words[R.event]
    event = UInt32(truncatingIfNeeded: pending)
    eventError = event >> 11 & 1 != 0 ? UInt32(truncatingIfNeeded: pending >> 32) : 0
    eventLength = event >> 8 & 7 >= 4 ? UInt32(truncatingIfNeeded: pending >> 32) : 0
    clockRecord = words[R.clock] & 1 != 0 ? words[R.clock] & ~1 : nil
    stealRecord = words[R.stealTime] & 1 != 0 ? words[R.stealTime] & ~1 : nil
    clockOrigin = words[R.clockOrigin]
    // The guest's records continue: the clock from the restored origin,
    // stolen time from the total the guest last read.
    publishClock(&p)
    if let address = stealRecord,
      let record = p.guestRecord(physical: address, length: StealTimeAccount.recordSize)
    {
      steal.resume(from: record.load(as: UInt64.self))
    }
    completion.redirected()
    access = nil
    readOperation = nil
    modifyOperation = nil
    stringOperation = nil
  }

  /// True when `words` is a set 4 this vCPU can load.
  public func validExtended<P: VMXProcessor>(_ words: UnsafeBufferPointer<UInt64>, _ p: P) -> Bool
  {
    X64ExtendedRegisters.valid(
      words, physicalBits: configuration.physicalBits,
      components: cpuid.extendedState(host: { p.cpuid($0, $1) }), rdtscp: controls.rdtscp)
  }

  /// True when `image` is a set 6 the kernel can XRSTOR for this vCPU with
  /// every offered component enabled. `mxcsrMask` is the processor's. The
  /// CPUID leaf-D rows must first compose one coherent standard-format
  /// layout: malformed component evidence is refusal, never truncation.
  public func validVector<P: VMXProcessor>(
    _ image: UnsafeRawBufferPointer, mxcsrMask: UInt32, _ p: P
  ) -> Bool {
    guard let layout = cpuid.vectorLayout(host: { p.cpuid($0, $1) }) else { return false }
    return layout.valid(image, mxcsrMask: mxcsrMask)
  }

  /// Startup after INIT (HV-024 `.started`): real mode at `vector << 12`.
  public mutating func start(vector: UInt8) {
    let cs = 8 + 2 * X64SystemRegisters.cs
    system[cs] = system[cs] & ~0xffff | UInt64(vector) << 8
    system[cs + 1] = UInt64(vector) << 12
    pc = 0
    systemDirty = true
  }

  // MARK: Time

  /// Host TSC scaled into the guest's time base before the architectural
  /// additive offset. With no scaling control this is exactly the host TSC.
  private func scaledHostTsc(_ host: UInt64) -> UInt64 {
    guard let tscScaling else { return host }
    return tscScaling.guestTsc(atHost: host)
  }

  private func guestTsc(_ host: UInt64) -> UInt64 { scaledHostTsc(host) &+ tscOffset }

  private mutating func advanceTimer(_ now: UInt64, _ bus: inout X64ApicBus) {
    if !timerStarted {
      timerStarted = true
      lastTimer = now
    }
    let cycles = (now &- lastTimer) >> Self.busShift
    lastTimer &+= cycles << Self.busShift
    let tsc = guestTsc(now)
    bus.access(cpu: configuration.index) { $0.advanceTimer(elapsedBusCycles: cycles, tsc: tsc) }
  }

  /// The host TSC value at which this vCPU's APIC timer next fires, nil
  /// when it is not counting. A blocked vCPU's thread sleeps until then.
  /// `now` is the host timestamp counter at the caller; TSC-deadline
  /// conversion through a scaling ratio is exact relative to that point.
  public func timerDeadline(bus: X64ApicBus, atHost now: UInt64) -> UInt64? {
    let timer = bus.apics[configuration.index].timer
    guard !timer.masked else { return nil }
    if timer.mode == .tscDeadline {
      guard timer.deadlineArmed else { return nil }
      let scaledDeadline = timer.tscDeadline &- tscOffset
      guard let tscScaling else { return scaledDeadline }
      return tscScaling.hostDeadline(forGuest: scaledDeadline, now: now)
    }
    guard timer.currentCount != 0 else { return nil }
    return lastTimer &+ (UInt64(timer.currentCount) * timer.divisor) << Self.busShift
  }

  /// Advance the APIC timer to `now` and say whether this vCPU has
  /// something to run for: the `interruptPending` of an idle-aware run
  /// (HV-023). A CPU waiting for its startup message has nothing.
  public mutating func interruptPending(now: UInt64, bus: inout X64ApicBus) -> Bool {
    guard !bus.waitingForStartup[configuration.index] else { return false }
    advanceTimer(now, &bus)
    let apic = bus.apics[configuration.index]
    return apic.deliverable != nil || apic.nmiPending || kicked
  }

  /// A paravirtual kick addressed to this vCPU (HV-019): its halt ends.
  public mutating func kick() { kicked = true }

  private func nanoseconds(sinceOrigin tsc: UInt64) -> UInt64 {
    let product = (tsc &- clockOrigin).multipliedFullWidth(by: 1_000_000_000)
    guard product.high < configuration.tscHz else { return .max }
    return configuration.tscHz.dividingFullWidth(product).quotient
  }

  private func publishClock<P: VMXProcessor>(_ p: inout P) {
    guard let address = clockRecord,
      let record = p.guestRecord(physical: address, length: ParavirtualClock.recordSize)
    else { return }
    let tsc = guestTsc(p.timestamp())
    ParavirtualClock(
      guestTscHz: configuration.tscHz, tscTimestamp: tsc,
      systemTime: nanoseconds(sinceOrigin: tsc), stable: true)?.publish(to: record) {}
  }

  // MARK: Events

  /// Queue an exception for the next entry.
  private mutating func raise<P: VMXProcessor>(_ vector: UInt32, error: UInt32?, _ p: inout P) {
    event = 1 << 31 | 3 << 8 | vector
    // Real mode pushes no error code.
    if let error, p.read(Field.cr0) & 1 != 0 {
      event |= 1 << 11
      eventError = error
    }
  }
  private mutating func protection<P: VMXProcessor>(_ p: inout P) { raise(13, error: 0, &p) }
  private mutating func undefined<P: VMXProcessor>(_ p: inout P) { raise(6, error: nil, &p) }

  private mutating func advance<P: VMXProcessor>(_ p: inout P, by length: UInt64? = nil) {
    var next = p.read(Field.rip) &+ (length ?? p.read(Field.length))
    if p.read(Field.rights(Field.cs)) >> 13 & 1 == 0 || efer & eferLMA == 0 { next &= 0xffff_ffff }
    p.write(Field.rip, next)
    // The instruction completed: blocking by STI or MOV SS ends with it.
    let blocked = p.read(Field.interruptibility)
    if blocked & 3 != 0 { p.write(Field.interruptibility, blocked & ~3) }
  }

  /// Hand the guest what is pending, or ask for the exit that says when it
  /// can take it.
  private mutating func deliver<P: VMXProcessor>(_ p: inout P, _ bus: inout X64ApicBus) {
    var wanted = controls.primary | (configuration.apicv == nil ? 0 : 1 << 21)
    let index = configuration.index
    // With virtual-interrupt delivery the processor evaluates the published
    // IRR itself. Software must not also acknowledge the same bit and inject
    // it through VM-entry; doing so would deliver one interrupt twice. NMI
    // delivery remains a VM-entry event because APICv does not virtualize it.
    let hardwareFixedDelivery = configuration.apicv != nil
    if event == 0 {
      let apic = bus.apics[index]
      if apic.nmiPending || (!hardwareFixedDelivery && apic.deliverable != nil) {
        let blocked = p.read(Field.interruptibility)
        if apic.nmiPending {
          if blocked & 0xb == 0 {
            if bus.access(cpu: index, { $0.takeNmi() }) { event = 1 << 31 | 2 << 8 | 2 }
          } else {
            wanted |= 1 << 22
          }
        } else if blocked & 3 == 0 && p.read(Field.rflags) >> 9 & 1 != 0 {
          if let vector = bus.access(cpu: index, { $0.acknowledge() }) {
            event = 1 << 31 | UInt32(vector)
          }
        }
      }
    }
    let apic = bus.apics[index]
    // Without APICv, whatever is still pending is taken at the next open
    // window. With it, hardware observes the backing page continuously and
    // the software window exit is neither needed nor authoritative.
    if !hardwareFixedDelivery, apic.deliverable != nil { wanted |= 1 << 2 }
    if apic.nmiPending { wanted |= 1 << 22 }
    if wanted != primary {
      primary = wanted
      p.write(Field.primary, UInt64(wanted))
    }
    if event != 0 {
      if event >> 8 & 7 == 2 {
        // An NMI is entered with nothing blocking it. One whose delivery a
        // VM exit cut short left blocking by NMI set, which the processor
        // set when delivery began and sets again as this one is delivered.
        let blocked = p.read(Field.interruptibility)
        if blocked & 0xb != 0 { p.write(Field.interruptibility, blocked & ~0xb) }
      }
      p.write(Field.entryEvent, UInt64(event))
      if event >> 11 & 1 != 0 { p.write(Field.entryError, UInt64(eventError)) }
      let type = event >> 8 & 7
      if type >= 4 { p.write(Field.entryLength, UInt64(eventLength)) }
    }
  }

  private func apply(
    _ result: X64ApicWrite, _ bus: inout X64ApicBus, _ effect: (VMXGuestEffect) -> Void
  ) -> Bool {
    switch result {
    case .fault: return false
    case .done, .endOfInterrupt: return true
    case .send(let message):
      bus.send(message, from: configuration.index) { effect(.ipi($0)) }
      return true
    }
  }

  /// Publish this vCPU's software APIC state into the pinned virtual-APIC
  /// page immediately before an entry. The machine-wide backing map is the
  /// ownership proof tying the page and descriptor in the configuration to
  /// this CPU index; without it the VMCS would name memory this composition
  /// cannot prove is private, pinned and non-overlapping.
  private mutating func publishApicv<P: VMXProcessor>(
    _ p: inout P, bus: inout X64ApicBus, backing: X64ApicvBackingMap?
  ) -> Bool {
    guard let apicv = configuration.apicv else { return true }
    let cpu = configuration.index
    guard let backing, backing.page(cpu) == apicv.virtualApicPage,
      backing.descriptor(cpu) == apicv.postedInterruptDescriptor,
      backing.apicAccessPage == apicv.apicAccessPage
    else { return false }
    // Interrupt-remapping hardware commits vectors into the descriptor, not
    // directly into software state. Claim them atomically before publication;
    // a bit that arrives after the claim remains in the descriptor for the
    // next synchronization rather than being overwritten or duplicated.
    guard let posted = p.claimPostedInterrupts(physical: apicv.postedInterruptDescriptor),
      bus.access(cpu: cpu, { $0.acceptBackedEdgeInterrupts(posted) })
    else { return false }
    // Posted notification hardware may have committed delivery bits since
    // the last exit boundary. Import those before overwriting the bitmaps;
    // the machine's interrupt-remapping composition must not notify a root-
    // mode CPU after this point and before entry. This is valid only once
    // this exact software state has established the backing page: before that
    // zeroed or stale bytes are not hardware evidence.
    if apicvPublished,
      !synchronizeApicvDelivery(&p, bus: &bus, backing: backing)
    { return false }
    let state = bus.access(cpu: cpu) { $0.capture() }
    let published = X64ApicvBacking.publish(
      state: state, page: apicv.virtualApicPage, apicIdentifier: bus.apics[cpu].identifier
    ) { physical, width, value in
      p.writeMachine(physical: physical, width: width, value: value)
    }
    if published { apicvPublished = true }
    return published
  }

  /// Import the delivery bitmaps hardware changed in the virtual-APIC page.
  /// This is a synchronization boundary, not a second interrupt controller:
  /// software retains routing and timer authority while the hardware bitmaps
  /// prove which posted edges arrived, which software edge virtual-interrupt
  /// delivery consumed, and which in-service bit EOI ended.
  private mutating func synchronizeApicvDelivery<P: VMXProcessor>(
    _ p: inout P, bus: inout X64ApicBus, backing: X64ApicvBackingMap
  ) -> Bool {
    guard let apicv = configuration.apicv else { return true }
    let cpu = configuration.index
    guard backing.page(cpu) == apicv.virtualApicPage,
      backing.descriptor(cpu) == apicv.postedInterruptDescriptor,
      backing.apicAccessPage == apicv.apicAccessPage,
      let requested = X64ApicvBacking.interruptRequests(
        page: apicv.virtualApicPage, { p.readMachine(physical: $0, width: $1) }),
      let inService = X64ApicvBacking.interruptsInService(
        page: apicv.virtualApicPage, { p.readMachine(physical: $0, width: $1) })
    else { return false }
    return bus.access(cpu: cpu) {
      $0.synchronizeBackedDelivery(requested: requested, inService: inService)
    }
  }

  /// Import exactly what hardware changed in the virtual-APIC page during
  /// the entry, first the delivery bitmaps and then the value-only register
  /// bytes APIC-register virtualization may have completed without an exit.
  private mutating func synchronizeApicv<P: VMXProcessor>(
    _ p: inout P, bus: inout X64ApicBus, backing: X64ApicvBackingMap?
  ) -> Bool {
    guard let apicv = configuration.apicv else { return true }
    let cpu = configuration.index
    guard let backing, backing.page(cpu) == apicv.virtualApicPage,
      backing.descriptor(cpu) == apicv.postedInterruptDescriptor,
      backing.apicAccessPage == apicv.apicAccessPage,
      synchronizeApicvDelivery(&p, bus: &bus, backing: backing)
    else { return false }

    // Register virtualization can complete value-only writes in the backing
    // page without an exit. Import those register bytes after the delivery
    // bitmaps, through the ordinary capture/restore validator, rather than
    // believing them blindly. EOI and interrupt-command side effects are not
    // synthesized here: when hardware cannot complete those writes itself it
    // reports the after-the-fact APIC-write exit handled below.
    var state = bus.access(cpu: cpu) { $0.capture() }
    func backingRegister(_ offset: UInt32) -> UInt32? {
      X64ApicvBacking.read32(page: apicv.virtualApicPage, offset: offset) {
        p.readMachine(physical: $0, width: $1)
      }
    }
    guard let priority = backingRegister(0x80), let logical = backingRegister(0xd0),
      let format = backingRegister(0xe0), let spurious = backingRegister(0xf0),
      let error = backingRegister(0x280), let commandLow = backingRegister(0x300),
      let commandHigh = backingRegister(0x310), let timerLvt = backingRegister(0x320),
      let cmci = backingRegister(0x2f0), let thermal = backingRegister(0x330),
      let performance = backingRegister(0x340), let lint0 = backingRegister(0x350),
      let lint1 = backingRegister(0x360), let lvtError = backingRegister(0x370),
      let divide = backingRegister(0x3e0), let initial = backingRegister(0x380),
      let current = backingRegister(0x390)
    else { return false }
    state.words[1] = UInt64(priority)
    state.words[2] = UInt64(logical)
    state.words[3] = UInt64(format)
    state.words[4] = UInt64(spurious)
    state.words[5] = UInt64(error)
    state.words[7] = UInt64(commandHigh) << 32 | UInt64(commandLow)
    state.words[8] = UInt64(timerLvt)
    state.words[9] = UInt64(cmci)
    state.words[10] = UInt64(thermal)
    state.words[11] = UInt64(performance)
    state.words[12] = UInt64(lint0)
    state.words[13] = UInt64(lint1)
    state.words[14] = UInt64(lvtError)
    state.words[15] = UInt64(divide)
    state.words[16] = UInt64(initial)
    state.words[17] = UInt64(current)
    return bus.access(cpu: cpu) { $0.restore(state) }
  }

  // MARK: Model-specific registers

  private mutating func readMsr<P: VMXProcessor>(
    _ index: UInt32, _ p: inout P, _ bus: inout X64ApicBus
  ) -> UInt64? {
    let apic = bus.apics[configuration.index]
    switch index {
    case 0x10: return guestTsc(p.timestamp())
    case X64LocalApicRegisters.baseMsr: return apic.base
    case X64LocalApicRegisters.tscDeadlineMsr:
      advanceTimer(p.timestamp(), &bus)
      return bus.apics[configuration.index].tscDeadline
    case 0x800...0x8ff: return apic.readMsr(index)
    case 0xc000_0080: return efer
    // Feature control: locked, VMX off. Microcode revision in the high half.
    case 0x3a: return 1
    case 0x8b: return 1 << 32
    // Platform identity, platform information, miscellaneous enables (fast
    // strings), debug control.
    case 0x17, 0xce, 0x1d9: return 0
    case 0x1a0: return 1
    case ParavirtualABI.x64SystemTimeMSR: return clockRecord.map { $0 | 1 } ?? 0
    case ParavirtualABI.x64StealTimeMSR: return stealRecord.map { $0 | 1 } ?? 0
    default: return nil
    }
  }

  private mutating func writeMsr<P: VMXProcessor>(
    _ index: UInt32, _ value: UInt64, _ p: inout P, _ bus: inout X64ApicBus,
    _ effect: (VMXGuestEffect) -> Void
  ) -> Bool {
    let cpu = configuration.index
    switch index {
    case 0x10:
      tscOffset = value &- scaledHostTsc(p.timestamp())
      p.write(Field.tscOffset, tscOffset)
      return true
    case X64LocalApicRegisters.baseMsr: return bus.access(cpu: cpu) { $0.writeBase(value) }
    case X64LocalApicRegisters.tscDeadlineMsr:
      advanceTimer(p.timestamp(), &bus)
      bus.access(cpu: cpu) { $0.writeTscDeadline(value) }
      return true
    case 0x800...0x8ff:
      return apply(bus.access(cpu: cpu) { $0.writeMsr(index, value: value) }, &bus, effect)
    case 0xc000_0080:
      // SCE, LME and NXE; LMA follows paging and is not the guest's to set.
      let wanted = value & ~eferLMA
      guard wanted & ~(1 | eferLME | 1 << 11) == 0,
        (wanted ^ efer) & eferLME == 0 || p.read(Field.cr0) & cr0PG == 0
      else { return false }
      efer = wanted | efer & eferLMA
      p.write(Field.efer, efer)
      return true
    // Microcode update trigger and signature, miscellaneous enables, debug
    // control with nothing enabled.
    case 0x79, 0x8b, 0x1a0: return true
    case 0x1d9: return value == 0
    case ParavirtualABI.x64WallClockMSR:
      // Seconds and nanoseconds at the paravirtual clock's zero; the guest
      // adds the clock.
      guard value >> UInt64(configuration.physicalBits) == 0, value & 0xfff <= 4096 - 12,
        value & 3 == 0,
        let record = p.guestRecord(physical: value, length: 12)
      else { return false }
      let version = record.load(as: UInt32.self) | 1
      record.storeBytes(of: version, as: UInt32.self)
      record.storeBytes(
        of: UInt32(truncatingIfNeeded: configuration.wallClock / 1_000_000_000), toByteOffset: 4,
        as: UInt32.self)
      record.storeBytes(
        of: UInt32(configuration.wallClock % 1_000_000_000), toByteOffset: 8, as: UInt32.self)
      record.storeBytes(of: version &+ 1, as: UInt32.self)
      return true
    default:
      switch x64ParavirtualWrite(
        msr: index, value: value, physicalBits: configuration.physicalBits)
      {
      case .clock(let address):
        clockRecord = address
        publishClock(&p)
        return true
      case .stealTime(let address):
        stealRecord = address
        publishSteal(&p)
        return true
      case nil: return false
      }
    }
  }

  private mutating func publishSteal<P: VMXProcessor>(_ p: inout P) {
    guard let address = stealRecord,
      let record = p.guestRecord(physical: address, length: StealTimeAccount.recordSize)
    else { return }
    if !steal.publish(to: record, format: .x64, barrier: {}) { stealRecord = nil }
  }

  // MARK: Exits

  private enum Step {
    case resume
    case exit(ExitRecord, length: UInt8)
    case preempted
    case failed
  }

  private mutating func writeCr0<P: VMXProcessor>(_ value: UInt64, _ p: inout P) -> Bool {
    let paging = value & cr0PG != 0
    guard value >> 32 == 0, !paging || value & 1 != 0, value & cr0NW == 0 || value & cr0CD != 0
    else { return false }
    let was = guestCr0(&p) & cr0PG != 0
    let cr4 = p.read(Field.cr4)
    if paging && !was && efer & eferLME != 0 {
      // Entering long mode needs PAE, and a 64-bit busy task register.
      guard cr4 >> 5 & 1 != 0 else { return false }
      efer |= eferLMA
      let rights = p.read(Field.rights(Field.tr))
      p.write(Field.rights(Field.tr), rights & ~0xf | 11)
    } else if !paging {
      efer &= ~eferLMA
    }
    entry = controls.entry | (efer & eferLMA != 0 ? 1 << 9 : 0)
    p.write(Field.cr0, value & ~(cr0NW | cr0CD) | controls.cr0Fixed)
    p.write(Field.cr0Shadow, value)
    p.write(Field.efer, efer)
    p.write(Field.entryControls, UInt64(entry))
    loadPointers(&p, cr0: value, cr4: cr4, cr3: p.read(Field.cr3))
    return true
  }

  private mutating func controlRegister<P: VMXProcessor>(
    _ p: inout P, _ bus: inout X64ApicBus, _ effect: (VMXGuestEffect) -> Void
  ) -> Bool {
    let q = p.read(Field.qualification)
    let type = q >> 4 & 3, register = q >> 8 & 15
    let cpu = configuration.index
    switch (q & 15, type) {
    case (0, 0): return writeCr0(gpr(register, &p), &p)
    case (0, 2): return writeCr0(guestCr0(&p) & ~8, &p)
    case (0, 3):
      // LMSW loads PE, MP, EM and TS and cannot clear PE.
      let now = guestCr0(&p)
      return writeCr0(now & ~0xe | q >> 16 & 0xf | now & 1, &p)
    case (3, 0):
      p.write(Field.cr3, gpr(register, &p))
      return true
    case (3, 1):
      setGpr(register, p.read(Field.cr3), &p)
      return true
    case (8, 0):
      // CR8 is the task priority's upper four bits.
      let value = gpr(register, &p)
      guard value >> 4 == 0 else { return false }
      let priority = UInt32(value) << 4
      let result: X64ApicWrite? = bus.access(cpu: cpu) {
        $0.mode == .x2apic
          ? $0.writeMsr(0x808, value: UInt64(priority)) : $0.writePage(offset: 0x80, value: priority)
      }
      return result.map { apply($0, &bus, effect) } ?? true
    case (8, 1):
      setGpr(register, UInt64(bus.apics[cpu].taskPriority >> 4), &p)
      return true
    default:
      // CR4: only a bit the machine does not offer reaches here.
      return false
    }
  }

  /// An EPT violation: the APIC's page, a write-tracked page, or a device.
  private mutating func memory<P: VMXProcessor>(
    _ p: inout P, _ bus: inout X64ApicBus, _ effect: (VMXGuestEffect) -> Void
  ) -> Step {
    let q = p.read(Field.qualification)
    let address = p.read(Field.guestPhysical)
    let vectoring = UInt32(truncatingIfNeeded: p.read(Field.vectoring))
    if p.resolve(violation: address, write: q & 2 != 0) {
      // The event whose delivery the fault interrupted is delivered again.
      return .resume
    }
    let rip = p.read(Field.rip)
    let fault = ExitRecord(
      reason: .exception, address: address, width: 0, write: q & 2 != 0, data: rip,
      registerIndex: 0)
    guard vectoring >> 31 == 0 else {
      // Delivery reached memory nothing backs: the fault replaces the event.
      event = 0
      return .exit(fault, length: 0)
    }
    let cpu = configuration.index
    let apic = bus.apics[cpu]
    let local = apic.mode == .xapic && address >> 12 == X64LocalApicRegisters.defaultBase >> 12
    let code = p.read(Field.rights(Field.cs))
    let long = efer & eferLMA != 0 && code >> 13 & 1 != 0
    let base = long ? 0 : p.read(Field.base(Field.cs))
    let paging = X64GuestPaging(cr0: p.read(Field.cr0), cr4: p.read(Field.cr4), efer: efer)
    let cr3 = p.read(Field.cr3)
    let stack = p.read(Field.rsp)
    let registers = self.registers
    let processor = p
    var page: UInt64 = .max
    var frame: UInt64 = 0
    let accessQualification = q & 7 | (q >> 7 & 1) << 6
    let accessLength = p.read(Field.length)
    let operand16 = !long && code >> 14 & 1 == 0
    let readRegister: (UInt64) -> UInt64 = { $0 & 15 == 4 ? stack : registers[Self.slot($0)] }
    let fetchByte: (UInt64) -> UInt8? = { offset in
      var linear = base &+ rip &+ offset
      if !long { linear &= 0xffff_ffff }
      if linear >> 12 != page {
        guard
          let found = x64GuestTranslate(
            linear: linear, paging: paging, cr3: cr3,
            read: { processor.readGuest(physical: $0, width: $1) })
        else { return nil }
        page = linear >> 12
        frame = found & ~0xfff
      }
      return processor.readGuest(physical: frame | linear & 0xfff, width: 1).map { UInt8($0) }
    }
    let registeredAccess: (UInt64, UInt64) -> Bool = {
      local || processor.isDevice(physical: $0, width: $1)
    }
    let decoded = X64MMIOAccess(
      qualification: accessQualification, guestPhysicalAddress: address,
      instructionLength: accessLength, longMode: long,
      defaultOperand16: operand16,
      readGPR: readRegister, fetch: fetchByte, registered: registeredAccess)
    let operation: X64MMIOReadOperation?
    let modify: X64MMIOMemoryModifyOperation?
    if decoded == nil {
      if accessQualification & 2 != 0 {
        operation = nil
        modify = X64MMIOMemoryModifyOperation(
          qualification: accessQualification, guestPhysicalAddress: address,
          instructionLength: accessLength, longMode: long,
          defaultOperand16: operand16, flags: p.read(Field.rflags),
          readGPR: readRegister, fetch: fetchByte, registered: registeredAccess)
      } else {
        operation = X64MMIOReadOperation(
          qualification: accessQualification, guestPhysicalAddress: address,
          instructionLength: accessLength, longMode: long,
          defaultOperand16: operand16, flags: p.read(Field.rflags),
          readGPR: readRegister, fetch: fetchByte, registered: registeredAccess)
        modify = nil
      }
    } else {
      operation = nil
      modify = nil
    }
    let string: X64MMIOStringOperation? =
      decoded == nil && operation == nil && modify == nil
      ? X64MMIOStringOperation(
        qualification: accessQualification, guestPhysicalAddress: address,
        instructionLength: accessLength, longMode: long,
        defaultOperand16: operand16, flags: p.read(Field.rflags),
        readGPR: readRegister, fetch: fetchByte, registered: registeredAccess)
      : nil
    guard decoded != nil || operation != nil || modify != nil || string != nil
    else { return .exit(fault, length: 0) }

    let record: ExitRecord
    let instructionLength: UInt64
    if let decoded {
      record = decoded.exit(readGPR: readRegister)
      instructionLength = decoded.instructionLength
    } else if let operation {
      // The operation decoder owns the arithmetic completion: CMP completes
      // into RFLAGS alone, while memory-source ALU forms also write their
      // architectural target register.
      record = operation.exit()
      instructionLength = operation.instructionLength
    } else if let string {
      // One string-instruction iteration is one memory effect: the store of
      // STOS or the read of LODS and SCAS.
      record = string.write ? string.writeExit() : string.readExit()
      instructionLength = string.instructionLength
    } else {
      // A memory-destination ALU instruction first owes exactly its read
      // half. The completion path emits the computed write as a second exit.
      guard let modify else { return .failed }
      record = modify.readExit()
      instructionLength = modify.instructionLength
    }
    guard local else {
      if let decoded {
        access = decoded
      } else if operation != nil {
        self.readOperation = operation
      } else if let string {
        stringOperation = string
      } else {
        self.modifyOperation = modify
      }
      return .exit(record, length: UInt8(instructionLength))
    }
    // The in-kernel APIC emulation answers only plain scalar accesses: a
    // string iteration against its page keeps the architectural escape path.
    guard string == nil else { return .exit(fault, length: 0) }
    // The in-kernel APIC answers its own page (HV-024). Its registers are
    // 32 bits wide whatever the access width. A vector-memory move has no
    // scalar data word to answer it with, so it keeps the architectural
    // escape path rather than writing an invented zero.
    if let decoded {
      if decoded.vector { return .exit(fault, length: 0) }
      let offset = address & 0xfff
      if record.write {
        let result = bus.access(cpu: cpu) {
          $0.writePage(offset: offset, value: UInt32(truncatingIfNeeded: record.data))
        }
        if let result { _ = apply(result, &bus, effect) }
      } else {
        let value = bus.access(cpu: cpu) { $0.readPage(offset: offset) } ?? 0
        var newStack: UInt64?
        decoded.completeLoad(UInt64(value)) { index, word in
          if index & 15 == 4 { newStack = word } else { registers[Self.slot(index)] = word }
        }
        if let newStack { p.write(Field.rsp, newStack) }
      }
    } else if let operation {
      let value = bus.access(cpu: cpu) { $0.readPage(offset: address & 0xfff) } ?? 0
      var newStack: UInt64?
      if operation.kind == .div || operation.kind == .idiv {
        let divisionOutcome = operation.completeDivisionLoad(
          UInt64(value), flags: p.read(Field.rflags)
        ) { index, word in
          if index & 15 == 4 { newStack = word } else { registers[Self.slot(index)] = word }
        }
        guard let division = divisionOutcome else { return .failed }
        switch division {
        case .divideError:
          if configuration.exceptions & 1 != 0 {
            return .exit(
              ExitRecord(
                reason: .exception, address: 0, width: 0, write: false, data: 0,
                registerIndex: 0),
              length: 0)
          }
          raise(0, error: nil, &p)
          if let newStack { p.write(Field.rsp, newStack) }
          return .resume
        case .completed(let divisionFlags):
          flags = divisionFlags
        }
      } else {
        flags = operation.completeLoad(UInt64(value), flags: p.read(Field.rflags)) { index, word in
          if index & 15 == 4 { newStack = word } else { registers[Self.slot(index)] = word }
        }
      }
      if let newStack { p.write(Field.rsp, newStack) }
      p.write(Field.rflags, flags | 2)
    } else if var modify {
      // In-kernel APIC emulation performs the same ordered read before the
      // computed write; there is no machine-owner round trip for this page.
      let offset = address & 0xfff
      let value = bus.access(cpu: cpu) { $0.readPage(offset: offset) } ?? 0
      modify.completeRead(UInt64(value), flags: p.read(Field.rflags))
      guard let write = modify.writeExit() else { return .failed }
      let result = bus.access(cpu: cpu) {
        $0.writePage(offset: offset, value: UInt32(truncatingIfNeeded: write.data))
      }
      if let result { _ = apply(result, &bus, effect) }
      var newStack: UInt64?
      guard
        let completedFlags = modify.finish(writeGPR: { index, word in
          if index & 15 == 4 { newStack = word } else { registers[Self.slot(index)] = word }
        })
      else { return .failed }
      if let newStack { p.write(Field.rsp, newStack) }
      flags = completedFlags
      p.write(Field.rflags, flags | 2)
    }
    advance(&p, by: instructionLength)
    return .resume
  }

  /// An Intel APIC-write exit. The write has already reached the backing
  /// page and the exit is trap-like: the instruction is complete, so no RIP
  /// advancement is owed. This applies its architectural side effect exactly
  /// once. Hardware supplies the aligned register offset in the exit
  /// qualification. Anything malformed is machine/processor disagreement,
  /// never a guest fault the VMM may reinterpret.
  private mutating func apicvWrite<P: VMXProcessor>(
    _ p: inout P, _ bus: inout X64ApicBus, _ effect: (VMXGuestEffect) -> Void
  ) -> Step {
    guard let apicv = configuration.apicv else { return .failed }
    let offset = UInt32(truncatingIfNeeded: p.read(Field.qualification)) & 0xff0
    guard X64ApicvBacking.writableRegister(offset: offset) else { return .failed }
    let cpu = configuration.index
    let extended = bus.apics[cpu].mode == .x2apic
    let result: X64ApicWrite?
    if offset == X64ApicvBacking.interruptCommandLowOffset {
      guard let command = X64ApicvBacking.interruptCommand(
        page: apicv.virtualApicPage, wide: extended,
        { p.readMachine(physical: $0, width: $1) })
      else { return .failed }
      result = bus.access(cpu: cpu) { $0.writeInterruptCommand(command) }
    } else {
      guard let value = X64ApicvBacking.read32(
        page: apicv.virtualApicPage, offset: offset,
        { p.readMachine(physical: $0, width: $1) })
      else { return .failed }
      if extended {
        result = bus.access(cpu: cpu) {
          $0.writeMsr(0x800 + offset / 16, value: UInt64(value))
        }
      } else {
        result = bus.access(cpu: cpu) { $0.writePage(offset: UInt64(offset), value: value) }
      }
    }
    guard let result, apply(result, &bus, effect) else { return .failed }
    return .resume
  }

  /// A TPR-below-threshold exit carries no new guest write to emulate; the
  /// backing page's TPR is the committed value. Importing it lets software
  /// arbitration observe the priority change before the next entry.
  private mutating func apicvTaskPriority<P: VMXProcessor>(
    _ p: inout P, _ bus: inout X64ApicBus, _ effect: (VMXGuestEffect) -> Void
  ) -> Step {
    guard let apicv = configuration.apicv,
      let value = X64ApicvBacking.read32(
        page: apicv.virtualApicPage, offset: X64ApicvBacking.taskPriorityOffset,
        { p.readMachine(physical: $0, width: $1) })
    else { return .failed }
    let cpu = configuration.index
    let extended = bus.apics[cpu].mode == .x2apic
    let result = bus.access(cpu: cpu) {
      extended
        ? $0.writeMsr(0x808, value: UInt64(value))
        : $0.writePage(offset: 0x80, value: value)
    }
    guard let result, apply(result, &bus, effect) else { return .failed }
    return .resume
  }

  /// A virtualized EOI is trap-like: the write instruction has completed
  /// and hardware has already cleared the backing ISR bit. Software performs
  /// the same EOI once so priority, trigger-mode and level-triggered source
  /// effects stay architectural.
  private mutating func apicvEndOfInterrupt<P: VMXProcessor>(
    _ p: inout P, _ bus: inout X64ApicBus, _ effect: (VMXGuestEffect) -> Void
  ) -> Step {
    let cpu = configuration.index
    let vector = UInt8(truncatingIfNeeded: p.read(Field.qualification))
    let result = bus.access(cpu: cpu) { $0.endBackedInterrupt(vector: vector) }
    guard apply(result, &bus, effect) else { return .failed }
    return .resume
  }

  /// Decode and emulate an unaccelerated linear xAPIC access reported by an
  /// APIC-access exit. The access itself did not complete architecturally,
  /// unlike the after-the-fact APIC-write exit; it is advanced here only
  /// after its exact scalar effect, or ordered read/write effect pair for
  /// memory-destination arithmetic, has been applied.
  private mutating func apicAccess<P: VMXProcessor>(
    _ p: inout P, _ bus: inout X64ApicBus, _ effect: (VMXGuestEffect) -> Void
  ) -> Step {
    let q = p.read(Field.qualification)
    let offset = q & 0xfff
    let type = q >> 12 & 0xf
    guard type == 0 || type == 1 else { return .failed }
    let address = X64LocalApicRegisters.defaultBase + offset
    let rip = p.read(Field.rip)
    let fault = ExitRecord(
      reason: .exception, address: address, width: 0, write: type == 1, data: rip,
      registerIndex: 0)
    let cpu = configuration.index
    let code = p.read(Field.rights(Field.cs))
    let long = efer & eferLMA != 0 && code >> 13 & 1 != 0
    let base = long ? 0 : p.read(Field.base(Field.cs))
    let paging = X64GuestPaging(cr0: p.read(Field.cr0), cr4: p.read(Field.cr4), efer: efer)
    let cr3 = p.read(Field.cr3)
    let stack = p.read(Field.rsp)
    let registers = self.registers
    let processor = p
    var page: UInt64 = .max
    var frame: UInt64 = 0
    // APIC-access exits report linear reads and writes. Their qualification
    // lacks the EPT access bits, so supply the scalar data-access shape the
    // instruction decoder needs; the decode still comes from the exact bytes
    // at the stopped instruction pointer.
    let accessQualification = (type == 1 ? UInt64(2) : UInt64(1)) | 1 << 6
    let accessLength = p.read(Field.length)
    let operand16 = !long && code >> 14 & 1 == 0
    let readRegister: (UInt64) -> UInt64 = { $0 & 15 == 4 ? stack : registers[Self.slot($0)] }
    let fetchByte: (UInt64) -> UInt8? = { byteOffset in
      var linear = base &+ rip &+ byteOffset
      if !long { linear &= 0xffff_ffff }
      if linear >> 12 != page {
        guard
          let found = x64GuestTranslate(
            linear: linear, paging: paging, cr3: cr3,
            read: { processor.readGuest(physical: $0, width: $1) })
        else { return nil }
        page = linear >> 12
        frame = found & ~0xfff
      }
      return processor.readGuest(physical: frame | linear & 0xfff, width: 1).map { UInt8($0) }
    }
    let decoded = X64MMIOAccess(
      qualification: accessQualification, guestPhysicalAddress: address,
      instructionLength: accessLength, longMode: long,
      defaultOperand16: operand16,
      readGPR: readRegister, fetch: fetchByte,
      registered: { _, _ in true })
    let operation: X64MMIOReadOperation? =
      decoded == nil && type == 0
      ? X64MMIOReadOperation(
        qualification: accessQualification, guestPhysicalAddress: address,
        instructionLength: accessLength, longMode: long,
        defaultOperand16: operand16, flags: p.read(Field.rflags),
        readGPR: readRegister, fetch: fetchByte,
        registered: { _, _ in true })
      : nil
    let modify: X64MMIOMemoryModifyOperation? =
      decoded == nil && type == 1
      ? X64MMIOMemoryModifyOperation(
        qualification: accessQualification, guestPhysicalAddress: address,
        instructionLength: accessLength, longMode: long,
        defaultOperand16: operand16, flags: p.read(Field.rflags),
        readGPR: readRegister, fetch: fetchByte,
        registered: { _, _ in true })
      : nil
    if let decoded {
      guard !decoded.vector, decoded.width == 4, decoded.address & 0xf == 0
      else { return .exit(fault, length: 0) }
      let record = decoded.exit(readGPR: readRegister)
      if record.write {
        let result = bus.access(cpu: cpu) {
          $0.writePage(offset: record.address & 0xfff, value: UInt32(truncatingIfNeeded: record.data))
        }
        guard let result, apply(result, &bus, effect) else { return .exit(fault, length: 0) }
      } else {
        let value = bus.access(cpu: cpu) { $0.readPage(offset: record.address & 0xfff) } ?? 0
        var newStack: UInt64?
        decoded.completeLoad(UInt64(value)) { index, word in
          if index & 15 == 4 { newStack = word } else { registers[Self.slot(index)] = word }
        }
        if let newStack { p.write(Field.rsp, newStack) }
      }
      advance(&p, by: decoded.instructionLength)
    } else if let operation {
      guard operation.width == 4, operation.address & 0xf == 0 else { return .exit(fault, length: 0) }
      let value = bus.access(cpu: cpu) { $0.readPage(offset: operation.address & 0xfff) } ?? 0
      var newStack: UInt64?
      if operation.kind == .div || operation.kind == .idiv {
        let divisionOutcome = operation.completeDivisionLoad(
          UInt64(value), flags: p.read(Field.rflags)
        ) { index, word in
          if index & 15 == 4 { newStack = word } else { registers[Self.slot(index)] = word }
        }
        guard let division = divisionOutcome else { return .failed }
        switch division {
        case .divideError:
          if configuration.exceptions & 1 != 0 {
            return .exit(
              ExitRecord(
                reason: .exception, address: 0, width: 0, write: false, data: 0,
                registerIndex: 0),
              length: 0)
          }
          raise(0, error: nil, &p)
          return .resume
        case .completed(let divisionFlags):
          flags = divisionFlags
        }
      } else {
        flags = operation.completeLoad(UInt64(value), flags: p.read(Field.rflags)) { index, word in
          if index & 15 == 4 { newStack = word } else { registers[Self.slot(index)] = word }
        }
      }
      if let newStack { p.write(Field.rsp, newStack) }
      p.write(Field.rflags, flags | 2)
      advance(&p, by: operation.instructionLength)
    } else if var modify {
      guard modify.width == 4, modify.address & 0xf == 0 else { return .exit(fault, length: 0) }
      let value = bus.access(cpu: cpu) { $0.readPage(offset: modify.address & 0xfff) } ?? 0
      modify.completeRead(UInt64(value), flags: p.read(Field.rflags))
      guard let write = modify.writeExit() else { return .failed }
      let result = bus.access(cpu: cpu) {
        $0.writePage(offset: write.address & 0xfff, value: UInt32(truncatingIfNeeded: write.data))
      }
      guard let result, apply(result, &bus, effect) else { return .exit(fault, length: 0) }
      var newStack: UInt64?
      guard
        let completedFlags = modify.finish(writeGPR: { index, word in
          if index & 15 == 4 { newStack = word } else { registers[Self.slot(index)] = word }
        })
      else { return .failed }
      if let newStack { p.write(Field.rsp, newStack) }
      flags = completedFlags
      p.write(Field.rflags, flags | 2)
      advance(&p, by: modify.instructionLength)
    } else {
      return .exit(fault, length: 0)
    }
    return .resume
  }


  /// Classify VMX's exception-or-NMI exit. A host NMI remains run control.
  /// A guest exception is architectural evidence only when its vector's bit
  /// is one the monitor asked to intercept; any other exception reaching
  /// this exit contradicts the VMCS and fails closed rather than becoming
  /// authority. #DB and #BP are the §23.3 debug exit; other intercepted
  /// exceptions carry their vector, error evidence and, for #PF, faulting
  /// linear address exactly as the SVM run path reports them.
  private func exceptionOrNmi<P: VMXProcessor>(_ p: inout P) -> Step {
    let info = p.read(Field.exitEvent)
    // The interruption-information word is valid for this exit. Bits 30...12
    // other than the error-code flag are reserved; bit 31 is validity.
    guard info >> 31 == 1, info & 0x7fff_f000 == 0 else { return .failed }
    let vector = info & 0xff
    let type = info >> 8 & 7
    let hasError = info >> 11 & 1 != 0
    if type == 2, vector == 2 { return hasError ? .failed : .preempted }
    // A machine check is host run control, never a guest exception the
    // monitor can claim by setting bit eighteen.
    if type == 3, vector == 18 { return hasError ? .failed : .preempted }
    // Fifteen and twenty-two through thirty-one are architecturally
    // reserved exception numbers, vector two is the NMI above and vector
    // twenty (#VE) cannot occur in this composition because EPT-violation
    // virtualization is not enabled. Hardware reporting one as a guest
    // exception is malformed evidence even if a monitor bit happens to name it.
    guard (vector <= 14 && vector != 2) || (16...19).contains(vector) || vector == 21,
      configuration.exceptions & UInt32(1) << UInt32(vector) != 0
    else { return .failed }
    // The interruption type is exact evidence, not a free-form input. Type 5
    // is privileged INT1, type 6 is INT3/INTO, and hardware exceptions use
    // type 3 — but #BP and #OF are software exceptions, not type 3. Error-code
    // presence follows the vector architecturally.
    guard (type == 3 && vector != 3 && vector != 4) || (type == 5 && vector == 1)
      || (type == 6 && (vector == 3 || vector == 4))
    else { return .failed }
    let carriesError = vector == 8 || (10...14).contains(vector) || vector == 17 || vector == 21
    guard hasError == carriesError else { return .failed }
    let error = hasError ? p.read(Field.exitEventError) : 0
    let data = vector == 14 ? p.read(Field.linear) : error
    let kind: GuestExit = vector == 1 || vector == 3 ? .debug : .exception
    return .exit(
      ExitRecord(reason: kind, address: vector, width: 0, write: false, data: data, registerIndex: 0),
      length: 0)
  }

  private mutating func handle<P: VMXProcessor>(
    _ reason: UInt32, _ p: inout P, _ bus: inout X64ApicBus, _ effect: (VMXGuestEffect) -> Void
  ) -> Step {
    let cpu = configuration.index
    func plain(_ kind: GuestExit, _ address: UInt64 = 0) -> ExitRecord {
      ExitRecord(reason: kind, address: address, width: 0, write: false, data: 0, registerIndex: 0)
    }
    switch reason {
    case 0:
      return exceptionOrNmi(&p)
    case 1: return .preempted
    case 2: return .exit(plain(.shutdown), length: 0)
    case 7, 8: return .resume  // a window opened; `deliver` uses it
    case 10:
      let host = p
      let answer = cpuid.answer(
        leaf: UInt32(truncatingIfNeeded: rax), subleaf: UInt32(truncatingIfNeeded: rcx),
        cr4: guestCr4(&p), xcr0: volatile.xcr0, host: { host.cpuid($0, $1) })
      rax = UInt64(answer.eax)
      registers[1] = UInt64(answer.ebx)
      registers[2] = UInt64(answer.ecx)
      rdx = UInt64(answer.edx)
      advance(&p)
    case 12:
      advance(&p)
      let apic = bus.apics[cpu]
      if apic.deliverable != nil || apic.nmiPending || kicked {
        kicked = false
        return .resume
      }
      halted = true
      return .exit(plain(.wait), length: 0)
    case 18:
      switch x64ParavirtualCall(
        rax: rax, rbx: registers[1], rcx: rcx, cpuCount: UInt64(configuration.cpuCount))
      {
      case .complete(let first, _): rax = first
      case .kick(let target):
        effect(.kick(cpu: Int(target)))
        rax = 0
      case .yield(let target):
        effect(.yield(cpu: Int(target)))
        rax = 0
        advance(&p)
        return .preempted
      default:
        let length = UInt8(truncatingIfNeeded: p.read(Field.length))
        guard let record = vmxHypercallExit(basicReason: 18) else { return .failed }
        return .exit(record, length: length)
      }
      advance(&p)
    case 28:
      if controlRegister(&p, &bus, effect) { advance(&p) } else { protection(&p) }
    case 30:
      let q = p.read(Field.qualification)
      guard
        let record = x64PortIOExit(
          qualification: q, rax: rax, rcx: rcx,
          memoryAddress: q >> 4 & 1 != 0 ? p.read(Field.linear) : 0)
      else { return .exit(plain(.exception, q), length: 0) }
      portWidth = record.portIO?.width ?? 0
      return .exit(record, length: UInt8(truncatingIfNeeded: p.read(Field.length)))
    case 31:
      guard let value = readMsr(UInt32(truncatingIfNeeded: rcx), &p, &bus) else {
        protection(&p)
        return .resume
      }
      rax = value & 0xffff_ffff
      rdx = value >> 32
      advance(&p)
    case 32:
      let value = rdx << 32 | rax & 0xffff_ffff
      if writeMsr(UInt32(truncatingIfNeeded: rcx), value, &p, &bus, effect) {
        advance(&p)
      } else {
        protection(&p)
      }
    case 36, 39: undefined(&p)  // MWAIT and MONITOR are not presented
    case 43: return apicvTaskPriority(&p, &bus, effect)
    case 44: return apicAccess(&p, &bus, effect)
    case 45: return apicvEndOfInterrupt(&p, &bus, effect)
    case 48: return memory(&p, &bus, effect)
    case 52: return .resume  // the timer or the slice; the caller looks
    case 56: return apicvWrite(&p, &bus, effect)
    case 55:
      let value = rdx << 32 | rax & 0xffff_ffff
      let host = p
      // Ring 0 only, register 0 only, a combination the processor accepts.
      if rcx & 0xffff_ffff == 0, p.read(Field.rights(Field.ss)) >> 5 & 3 == 0,
        cpuid.validExtendedControl(value, host: { host.cpuid($0, $1) })
      {
        volatile.xcr0 = value
        advance(&p)
      } else {
        protection(&p)
      }
    // VMX instructions, INVEPT and INVVPID: VMX is not presented.
    case 19...27, 50, 53: undefined(&p)
    default:
      // Nothing the controls ask for: report it rather than guess.
      return .exit(plain(.exception, UInt64(reason)), length: 0)
    }
    return .resume
  }

  /// Run the guest until an exit is owed to the VMM, the host needs the
  /// CPU, or `slice` TSC ticks have passed. The VMCS is current, the caller
  /// armed the run (`VirtualCpuState.begin`), and `bus` is the machine's.
  ///
  /// This no-pool form is valid only for a machine configured without VPIDs.
  /// A VPID machine must use the overload below so migration and generation
  /// freshness are proven immediately before entry; refusing here is a kernel
  /// composition failure, not guest behavior.
  public mutating func run<P: VMXProcessor>(
    _ p: inout P, bus: inout X64ApicBus, slice: UInt64,
    apicvBacking: X64ApicvBackingMap? = nil, effect: (VMXGuestEffect) -> Void
  ) -> VMXRunOutcome {
    guard !configuration.vpid else {
      failed = true
      return .failed
    }
    return runAssigned(
      &p, bus: &bus, slice: slice, apicvBacking: apicvBacking, effect: effect)
  }

  /// Run after leasing a VPID from the pool of the logical CPU on which this
  /// call is executing. `vpidPool` must be that CPU's long-lived pool; passing
  /// a fresh or foreign pool loses exactly the migration evidence it exists to
  /// preserve. When VPIDs are disabled the pool is ignored and this overload is
  /// equivalent to the no-pool form.
  public mutating func run<P: VMXProcessor>(
    _ p: inout P, bus: inout X64ApicBus, slice: UInt64, vpidPool: inout VMXVpidPool,
    apicvBacking: X64ApicvBackingMap? = nil, effect: (VMXGuestEffect) -> Void
  ) -> VMXRunOutcome {
    guard assignVpid(&p, pool: &vpidPool) else { return .failed }
    return runAssigned(
      &p, bus: &bus, slice: slice, apicvBacking: apicvBacking, effect: effect)
  }

  private mutating func runAssigned<P: VMXProcessor>(
    _ p: inout P, bus: inout X64ApicBus, slice: UInt64,
    apicvBacking: X64ApicvBackingMap?, effect: (VMXGuestEffect) -> Void
  ) -> VMXRunOutcome {
    guard !failed else { return .failed }
    if systemDirty {
      loadSystem(&p)
      systemDirty = false
    }
    if blockingReset {
      p.write(Field.interruptibility, 0)
      blockingReset = false
    }
    p.write(Field.rsp, registers[15])
    p.write(Field.rip, pc)
    p.write(Field.rflags, flags | 2)
    var interceptedException: ExitRecord?
    switch completion.resume() {
    case .incomplete: return .incomplete
    case .enter: break
    case .advance(let length):
      var step = UInt64(length)
      if var modify = modifyOperation {
        // The write half has been accepted. Only now may the stopped state
        // expose the instruction's RFLAGS result and step off its bytes.
        var newStack: UInt64?
        let registers = self.registers
        guard
          let completedFlags = modify.finish(writeGPR: { index, word in
            if index & 15 == 4 { newStack = word } else { registers[Self.slot(index)] = word }
          })
        else {
          failed = true
          return .failed
        }
        if let newStack { p.write(Field.rsp, newStack) }
        flags = completedFlags
        p.write(Field.rflags, flags | 2)
      }
      if let string = stringOperation {
        // A STOS iteration retires when its store is accepted. The index
        // and count publish now; a continuing repetition keeps the program
        // counter on the instruction so the next entry re-executes it. A
        // read form reaching the write completion is contradictory kernel
        // composition evidence rather than a retirement.
        guard string.kind == .stos else {
          failed = true
          return .failed
        }
        let registers = self.registers
        step = string.completeWrite { index, word in
          registers[Self.slot(index)] = word
        }
      }
      advance(&p, by: step)
    case .load(let value, let length):
      if var modify = modifyOperation {
        modify.completeRead(value, flags: flags)
        guard let record = modify.writeExit() else {
          failed = true
          return .failed
        }
        modifyOperation = modify
        // The write is a second exit of the same instruction, not retirement
        // of it. RFLAGS and the program counter deliberately remain those of
        // the stopped instruction until this write completes.
        completion.exited(record, instructionLength: length)
        return .exit(record)
      }
      var step = UInt64(length)
      var completesInstruction = true
      if let access {
        let registers = self.registers
        var stack: UInt64?
        access.completeLoad(value) { index, word in
          if index & 15 == 4 { stack = word } else { registers[Self.slot(index)] = word }
        }
        if let stack { p.write(Field.rsp, stack) }
      } else if let readOperation {
        let registers = self.registers
        var stack: UInt64?
        if readOperation.kind == .div || readOperation.kind == .idiv {
          let divisionOutcome = readOperation.completeDivisionLoad(value, flags: flags) { index, word in
            if index & 15 == 4 { stack = word } else { registers[Self.slot(index)] = word }
          }
          guard let division = divisionOutcome else { return .failed }
          switch division {
          case .divideError:
            // The device read completed. If the monitor intercepts #DE, the
            // fault it asked to see is a new architectural exit; otherwise
            // the exception is delivered by the next guest entry. Either way
            // the unstepped division has not retired.
            if configuration.exceptions & 1 != 0 {
              interceptedException = ExitRecord(
                reason: .exception, address: 0, width: 0, write: false, data: 0,
                registerIndex: 0)
            } else {
              raise(0, error: nil, &p)
            }
            completesInstruction = false
          case .completed(let divisionFlags):
            flags = divisionFlags
          }
        } else {
          flags = readOperation.completeLoad(value, flags: flags) { index, word in
            if index & 15 == 4 { stack = word } else { registers[Self.slot(index)] = word }
          }
        }
        if let stack { p.write(Field.rsp, stack) }
        if completesInstruction { p.write(Field.rflags, flags | 2) }
      } else if let string = stringOperation {
        let registers = self.registers
        switch string.kind {
        case .lods:
          step = string.completeLoad(value) { index, word in
            registers[Self.slot(index)] = word
          }
        case .scas:
          let completion = string.completeCompare(value, flags: flags) { index, word in
            registers[Self.slot(index)] = word
          }
          step = completion.step
          flags = completion.flags
          p.write(Field.rflags, flags | 2)
        case .stos:
          // A store iteration never returns through the load completion.
          failed = true
          return .failed
        }
      } else {
        // IN: AL and AX keep the rest of RAX, EAX clears the upper half.
        switch portWidth {
        case 1: rax = rax & ~0xff | value & 0xff
        case 2: rax = rax & ~0xffff | value & 0xffff
        default: rax = value & 0xffff_ffff
        }
      }
      if completesInstruction { advance(&p, by: step) }
    }
    access = nil
    readOperation = nil
    modifyOperation = nil
    stringOperation = nil
    publishSteal(&p)
    if let interceptedException {
      completion.exited(interceptedException, instructionLength: 0)
      return .exit(interceptedException)
    }
    if halted {
      // Whatever ended the halt, a kick that arrived during it is spent.
      halted = false
      kicked = false
    }
    if resumeHalted {
      // A restored guest that was halted is halted still, unless something
      // has arrived for it since.
      resumeHalted = false
      advanceTimer(p.timestamp(), &bus)
      let apic = bus.apics[configuration.index]
      if apic.deliverable == nil && !apic.nmiPending {
        halted = true
        let record = ExitRecord(
          reason: .wait, address: 0, width: 0, write: false, data: 0, registerIndex: 0)
        completion.exited(record, instructionLength: 0)
        return .exit(record)
      }
    }
    let start = p.timestamp()
    var outcome = VMXRunOutcome.preempted
    while true {
      let now = p.timestamp()
      let used = now &- start
      guard used < slice else { break }
      advanceTimer(now, &bus)
      deliver(&p, &bus)
      var ticks = slice - used
      if let deadline = timerDeadline(bus: bus, atHost: now) {
        ticks = min(ticks, deadline > now ? deadline - now : 1)
      }
      p.write(Field.timer, min(max(ticks >> UInt64(controls.timerShift), 1), 0xffff_ffff))
      guard publishApicv(&p, bus: &bus, backing: apicvBacking) else {
        failed = true
        return .failed
      }
      guard p.enter(launched: launched, registers: registers, state: &volatile) else {
        failed = true
        return .failed
      }
      launched = true
      guard synchronizeApicv(&p, bus: &bus, backing: apicvBacking) else {
        failed = true
        return .failed
      }
      let reason = UInt32(truncatingIfNeeded: p.read(Field.reason))
      guard reason >> 31 == 0 else {
        failed = true
        return .failed
      }
      // The entry's event was delivered, or the exit interrupted its
      // delivery and reports it back: then it is delivered again, whatever
      // the exit was (a host interrupt, the slice's end, a fault).
      event = 0
      let vectoring = UInt32(truncatingIfNeeded: p.read(Field.vectoring))
      if vectoring >> 31 != 0 {
        event = vectoring & ~(1 << 12)
        if event >> 11 & 1 != 0 {
          eventError = UInt32(truncatingIfNeeded: p.read(Field.vectoringError))
        }
        if event >> 8 & 7 >= 4 {
          eventLength = UInt32(truncatingIfNeeded: p.read(Field.length))
        }
      }
      let step = handle(reason & 0xffff, &p, &bus, effect)
      if case .resume = step { continue }
      switch step {
      case .exit(let record, let length):
        completion.exited(record, instructionLength: length)
        outcome = .exit(record)
      case .failed:
        failed = true
        outcome = .failed
      case .resume, .preempted: break
      }
      break
    }
    registers[15] = p.read(Field.rsp)
    pc = p.read(Field.rip)
    flags = p.read(Field.rflags)
    systemStale = true
    return outcome
  }
}
