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
  public init(
    index: Int, cpuCount: Int, physicalBits: UInt8, cr4Allowed: UInt64, eptPointer: UInt64,
    msrBitmap: UInt64, tscHz: UInt64, tscOffset: UInt64, clockOrigin: UInt64, wallClock: UInt64,
    hostTscHz: UInt64? = nil, features: X64GuestFeatures = .all, vpid: Bool = false
  ) {
    self.features = features
    self.vpid = vpid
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
  static let eptPointer: UInt32 = 0x201a, msrBitmap: UInt32 = 0x2004, tscOffset: UInt32 = 0x2010
  static let tscMultiplier: UInt32 = 0x2032
  static let link: UInt32 = 0x2800, debugControl: UInt32 = 0x2802, pat: UInt32 = 0x2804
  static let efer: UInt32 = 0x2806, pdpte: UInt32 = 0x280a, guestPhysical: UInt32 = 0x2400
  static let pin: UInt32 = 0x4000, primary: UInt32 = 0x4002, exceptions: UInt32 = 0x4004
  static let secondary: UInt32 = 0x401e, exitControls: UInt32 = 0x400c
  static let entryControls: UInt32 = 0x4012, entryEvent: UInt32 = 0x4016
  static let entryError: UInt32 = 0x4018, entryLength: UInt32 = 0x401a
  static let reason: UInt32 = 0x4402, exitEvent: UInt32 = 0x4404, vectoring: UInt32 = 0x4408
  static let vectoringError: UInt32 = 0x440a, length: UInt32 = 0x440c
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
      !configuration.vpid || controls.vpid
    else { return nil }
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
    primary = controls.primary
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
    p.write(Field.pin, UInt64(controls.pin))
    p.write(Field.primary, UInt64(primary))
    var secondary = controls.secondary
    if tscScaling == nil { secondary &= ~(1 << 25) }
    if !configuration.vpid { secondary &= ~(1 << 5) }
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
    p.write(Field.exceptions, 0)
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
    // The APIC timer counts from the next run.
    timerStarted = false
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
  }

  /// True when `words` is a set 4 this vCPU can load.
  public func validExtended<P: VMXProcessor>(_ words: UnsafeBufferPointer<UInt64>, _ p: P) -> Bool
  {
    X64ExtendedRegisters.valid(
      words, physicalBits: configuration.physicalBits,
      components: cpuid.extendedState(host: { p.cpuid($0, $1) }), rdtscp: controls.rdtscp)
  }

  /// True when `image` is a set 6 the kernel can XRSTOR for this vCPU with
  /// every offered component enabled. `mxcsrMask` is the processor's.
  public func validVector<P: VMXProcessor>(
    _ image: UnsafeRawBufferPointer, mxcsrMask: UInt32, _ p: P
  ) -> Bool {
    let components = cpuid.extendedState(host: { p.cpuid($0, $1) }) | 3
    return X64VectorState.valid(
      image, components: components,
      areaBytes: Int(cpuid.standardArea(components, host: { p.cpuid($0, $1) })),
      mxcsrMask: mxcsrMask)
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
    var wanted = controls.primary
    let index = configuration.index
    if event == 0 {
      let apic = bus.apics[index]
      if apic.nmiPending || apic.deliverable != nil {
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
    // Whatever is still pending is taken at the next open window.
    if apic.deliverable != nil { wanted |= 1 << 2 }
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
    let decoded = X64MMIOAccess(
      qualification: q & 7 | (q >> 7 & 1) << 6, guestPhysicalAddress: address,
      instructionLength: p.read(Field.length), longMode: long,
      defaultOperand16: !long && code >> 14 & 1 == 0,
      readGPR: { $0 & 15 == 4 ? stack : registers[Self.slot($0)] },
      fetch: { offset in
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
      },
      registered: { local || processor.isDevice(physical: $0, width: $1) })
    guard let decoded else { return .exit(fault, length: 0) }
    let record = decoded.exit(readGPR: { $0 & 15 == 4 ? stack : registers[Self.slot($0)] })
    guard local else {
      access = decoded
      return .exit(record, length: UInt8(decoded.instructionLength))
    }
    // The in-kernel APIC answers its own page (HV-024). Its registers are
    // 32 bits wide whatever the access width. A vector-memory move has no
    // scalar data word to answer it with, so it keeps the architectural
    // escape path rather than writing an invented zero.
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
    advance(&p, by: decoded.instructionLength)
    return .resume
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
      // The exception bitmap is empty, so this is the host's NMI.
      let info = p.read(Field.exitEvent)
      if info >> 8 & 7 == 2 { return .preempted }
      return .exit(plain(.exception, info & 0xff), length: 0)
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
    case 48: return memory(&p, &bus, effect)
    case 52: return .resume  // the timer or the slice; the caller looks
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
    _ p: inout P, bus: inout X64ApicBus, slice: UInt64, effect: (VMXGuestEffect) -> Void
  ) -> VMXRunOutcome {
    guard !configuration.vpid else {
      failed = true
      return .failed
    }
    return runAssigned(&p, bus: &bus, slice: slice, effect: effect)
  }

  /// Run after leasing a VPID from the pool of the logical CPU on which this
  /// call is executing. `vpidPool` must be that CPU's long-lived pool; passing
  /// a fresh or foreign pool loses exactly the migration evidence it exists to
  /// preserve. When VPIDs are disabled the pool is ignored and this overload is
  /// equivalent to the no-pool form.
  public mutating func run<P: VMXProcessor>(
    _ p: inout P, bus: inout X64ApicBus, slice: UInt64, vpidPool: inout VMXVpidPool,
    effect: (VMXGuestEffect) -> Void
  ) -> VMXRunOutcome {
    guard assignVpid(&p, pool: &vpidPool) else { return .failed }
    return runAssigned(&p, bus: &bus, slice: slice, effect: effect)
  }

  private mutating func runAssigned<P: VMXProcessor>(
    _ p: inout P, bus: inout X64ApicBus, slice: UInt64, effect: (VMXGuestEffect) -> Void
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
    switch completion.resume() {
    case .incomplete: return .incomplete
    case .enter: break
    case .advance(let length): advance(&p, by: UInt64(length))
    case .load(let value, let length):
      if let access {
        let registers = self.registers
        var stack: UInt64?
        access.completeLoad(value) { index, word in
          if index & 15 == 4 { stack = word } else { registers[Self.slot(index)] = word }
        }
        if let stack { p.write(Field.rsp, stack) }
      } else {
        // IN: AL and AX keep the rest of RAX, EAX clears the upper half.
        switch portWidth {
        case 1: rax = rax & ~0xff | value & 0xff
        case 2: rax = rax & ~0xffff | value & 0xffff
        default: rax = value & 0xffff_ffff
        }
      }
      advance(&p, by: UInt64(length))
    }
    access = nil
    publishSteal(&p)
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
      guard p.enter(launched: launched, registers: registers, state: &volatile) else {
        failed = true
        return .failed
      }
      launched = true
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
