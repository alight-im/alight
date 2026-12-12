// §23.2-§23.4 on AMD SVM: one virtual CPU's run path.
//
// `SVMGuestCpu.run` is everything between a `VirtualCpu.run` call and the
// exit record it returns: load the register sets into the VMCB, deliver what
// the in-kernel local APIC has pending, enter the guest, and handle every
// exit the kernel owns (CPUID, model-specific and control registers, the
// APIC's page and MSRs, its timer, the paravirtual calls, extended-state
// control) without leaving the kernel. Only what §23.3 gives the VMM comes
// back: MMIO, port I/O, a forwarded hypercall, wait, shutdown, an exception.
//
// The processor is reached through `SVMProcessor`, so the same code runs on
// a logical CPU executing VMRUN and, in the host tests, against a processor
// that replays exits. The kernel owns what is not the guest's: the VMCB
// page, the host-save area, the nested table and its ASID, the permission
// maps, the thread that runs the vCPU. This is the AMD composition of the
// Intel run path in VMXGuestCpu.swift.
//
// Two shape differences from Intel are architectural, not choices. SVM has
// no fixed control-register bits and no VM-entry consistency checks in the
// hypervisor's favour: the guest owns CR0 and CR3 outright, CR4 writes are
// intercepted only because the machine's feature policy (HV-030) withholds
// bits, and CR8 is intercepted because the task priority is the in-kernel
// APIC's. And SVM reports the next instruction pointer instead of an
// instruction length: with next-RIP save mandatory in this profile
// (SVMControls.requiredFeatures) stepping past an instruction is exact
// without the kernel decoding it. External interrupts are injected through
// the event-injection control when the window is open at the evaluation
// point; a closed window defers delivery to the next exit, at which the run
// loop evaluates again. A vCPU whose guest never exits is still re-evaluated
// because every slice ends at a host interrupt or an intercepted exit, and
// the machine object cancels the run when it posts work to the CPU.

/// Guest state the VMCB does not hold. XCR0 and TSC_AUX are real machine
/// registers the guest owns; VMLOAD/VMSAVE do not transfer them, so they
/// travel with the vCPU thread's context and the entry code swaps them.
public struct SVMVolatileState: Sendable {
  public var xcr0: UInt64 = 1
  public var tscAux: UInt64 = 0
  public init() {}
}

public protocol SVMProcessor {
  /// Run the guest until the next #VMEXIT. `spills` is the entry stub's
  /// register order: RBX, RCX, RDX, RSI, RDI, RBP, R8...R15. RAX, RSP, RIP
  /// and RFLAGS move through the VMCB. False for VMEXIT_INVALID, which is
  /// terminal for the vCPU.
  ///
  /// `tscRatio` is the exact 8.32 fixed-point TSC_RATIO value the entry
  /// machinery installs before VMRUN, or zero when this processor has no
  /// TSC-ratio facility and no write exists. The write is part of the same
  /// non-preemptible entry sequence as VMRUN: a separate protocol call would
  /// let the scheduler migrate another vCPU's ratio in between. Implementations
  /// that virtualize the instruction boundary must apply the same ordering.
  mutating func enter(
    spills: UnsafeMutablePointer<UInt64>, state: inout SVMVolatileState, tscRatio: UInt64
  ) -> Bool
  func cpuid(_ leaf: UInt32, _ subleaf: UInt32) -> X64CpuidResult
  func timestamp() -> UInt64
  /// The physical APIC identifier of the host processor the next `enter` will
  /// occupy, exactly as hardware must find it in the AVIC physical table. The
  /// owner must sample it inside the same non-migrating entry epoch as VMRUN;
  /// if migration can intervene, nil is the only honest answer. Nil means the
  /// owner cannot establish the identity; AVIC publication fails closed rather
  /// than inventing a doorbell target.
  func hostApicID() -> UInt32?
  /// A little-endian load of 1, 2, 4 or 8 bytes of guest memory that does
  /// not cross a page; nil where the guest has no memory.
  func readGuest(physical: UInt64, width: Int) -> UInt64?
  /// A little-endian load of machine memory pinned for the hypervisor, such
  /// as an AVIC backing page. Nil where the address is not a pinned machine
  /// record the processor owner can read exactly.
  func readMachine(physical: UInt64, width: Int) -> UInt64?
  /// A complete little-endian store of machine memory pinned for the
  /// hypervisor. False means no part of the architectural store is known to
  /// have reached the record; the caller must not enter the guest on partial
  /// backing-page evidence.
  func writeMachine(physical: UInt64, width: Int, value: UInt64) -> Bool
  /// The kernel's pinned mapping of a guest record that does not cross a
  /// page, for the paravirtual records the kernel writes.
  func guestRecord(physical: UInt64, length: Int) -> UnsafeMutableRawPointer?
  /// True when the access lies in no guest memory mapping, so it is the
  /// VMM's device access to emulate.
  func isDevice(physical: UInt64, width: UInt64) -> Bool
  /// A nested fault on mapped memory the kernel can satisfy itself (a
  /// write-tracked page). True when the access may simply be retried.
  mutating func resolve(violation physical: UInt64, write: Bool) -> Bool
}

extension SVMProcessor {
  /// Owners that do not expose pinned backing memory fail publication closed;
  /// AVIC entry is never attempted with bytes the kernel cannot establish.
  public func writeMachine(physical: UInt64, width: Int, value: UInt64) -> Bool { false }
  /// Owners without a current-host APIC identity cannot publish a runnable
  /// physical-table entry. This is fail-closed machine evidence, not a zero ID.
  public func hostApicID() -> UInt32? { nil }
}

public struct SVMGuestConfiguration: Sendable {
  /// This vCPU's index in the machine, and in its APIC bus.
  public var index: Int
  public var cpuCount: Int
  public var physicalBits: UInt8
  public var cr4Allowed: UInt64
  /// This vCPU's address-space identifier within its generation, assigned
  /// by the machine's pool.
  public var asid: UInt32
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
  /// The physical pages AVIC needs, or zero where the software APIC model
  /// answers everything itself. The backing page is this vCPU's private APIC
  /// page. The logical and physical ID tables are machine-wide structures:
  /// every vCPU configuration in one machine must carry the same two table
  /// addresses, because hardware uses them to route between vCPUs.
  public var avicBacking: UInt64
  public var avicLogical: UInt64
  public var avicPhysical: UInt64
  /// The highest guest physical APIC-table index the machine can address.
  /// A machine whose identifiers are the dense zero-based processor indices
  /// can omit it; a sparse identifier assignment must supply its exact
  /// maximum so hardware never treats a low dense index as proof that a high
  /// physical identifier is outside the table.
  public var avicMaxIndex: UInt32
  /// The instruction-set groups the machine was created with (HV-030).
  public var features: X64GuestFeatures
  /// True when entry must lease a fresh per-physical-CPU ASID through
  /// `SVMAsidPool` immediately before running. In that mode `asid` must be
  /// zero: it is not a lease, and the newly formatted VMCB carries only a
  /// never-entered placeholder until the first pool-taking run. The no-pool
  /// run overload fails closed.
  public var dynamicASID: Bool
  public init(
    index: Int, cpuCount: Int, physicalBits: UInt8, cr4Allowed: UInt64, asid: UInt32,
    tscHz: UInt64, tscOffset: UInt64, clockOrigin: UInt64, wallClock: UInt64,
    avicBacking: UInt64 = 0, avicLogical: UInt64 = 0, avicPhysical: UInt64 = 0,
    avicMaxIndex: UInt32? = nil,
    hostTscHz: UInt64? = nil, features: X64GuestFeatures = .all, dynamicASID: Bool = false
  ) {
    self.index = index
    self.cpuCount = cpuCount
    self.physicalBits = physicalBits
    self.cr4Allowed = cr4Allowed
    self.asid = asid
    self.tscHz = tscHz
    self.hostTscHz = hostTscHz
    self.tscOffset = tscOffset
    self.clockOrigin = clockOrigin
    self.wallClock = wallClock
    self.avicBacking = avicBacking
    self.avicLogical = avicLogical
    self.avicPhysical = avicPhysical
    self.avicMaxIndex = avicMaxIndex ?? UInt32(cpuCount > 0 ? cpuCount - 1 : 0)
    self.features = features
    self.dynamicASID = dynamicASID
  }
}

public enum SVMGuestEffect: Equatable, Sendable {
  /// A message this vCPU sent reached another CPU's APIC (HV-024).
  case ipi(X64IpiEffect)
  /// Paravirtual hints (HV-019): wake `cpu` from its halt; prefer `cpu`.
  case kick(cpu: Int)
  case yield(cpu: Int)
}

public enum SVMRunOutcome {
  /// What `VirtualCpu.run` returns to the VMM.
  case exit(ExitRecord)
  /// The host needs the CPU (an interrupt for it arrived, or the slice
  /// ended). Nothing is owed to the VMM; `run` again continues the guest.
  case preempted
  /// A load exit is pending and the VMM supplied no value (set 2).
  case incomplete
  /// VMEXIT_INVALID. The vCPU does not run again.
  case failed
}

private let cr0PG: UInt64 = 1 << 31
private let eferLME: UInt64 = 1 << 8, eferLMA: UInt64 = 1 << 10
private let eferSVM: UInt64 = 1 << 12

public struct SVMGuestCpu {
  /// APIC bus cycles are TSC ticks divided by 2^busShift.
  public static let busShift: UInt64 = 4
  /// Words of `registers`: RAX, the fourteen spills, RSP, in the same bank
  /// order as the Intel composition; the entry stub consumes words 1...14
  /// directly.
  public static let registerWords = 16

  public let controls: SVMControls
  public let configuration: SVMGuestConfiguration
  public let cpuid: X64GuestCpuid
  /// The pinned VMCB page; the processor enters on its physical address.
  private let vmcb: UnsafeMutableRawPointer
  private let registers: UnsafeMutablePointer<UInt64>
  private let system: UnsafeMutablePointer<UInt64>

  /// Register set 1.
  public var pc: UInt64 = 0xfff0
  public var flags: UInt64 = 2
  /// Register set 2.
  public var completion = ExitCompletion()
  /// The VMM wrote set 3, or the vCPU was reset: `system` is loaded into
  /// the VMCB at the next run.
  public var systemDirty = true
  /// The guest has run since `system` was last read from the VMCB.
  public private(set) var systemStale = false
  public var volatile = SVMVolatileState()
  public var steal = StealTimeAccount()
  public private(set) var failed = false

  private var tscOffset: UInt64
  private var lastTimer: UInt64 = 0
  private var timerStarted = false
  /// True once this vCPU's exact software APIC state has established its
  /// AVIC backing page. Before then backing bytes are not hardware evidence;
  /// after then an entry can commit posted IRR bits and accelerated writes
  /// that the next boundary must import before publication overwrites them.
  private var avicPublished = false
  /// The logical-table index this vCPU most recently occupied, or nil when it
  /// occupies none. Tracking the index rather than the register value is exact:
  /// different flat/cluster spellings that name the same hardware entry need
  /// no write, while an LDR or DFR change to a non-member encoding must remove
  /// the old membership before the new entry is written.
  private var avicLogicalIndex: UInt32?
  /// Whether the physical table currently carries this vCPU's IsRunning bit.
  /// The bit is published immediately before VMRUN and cleared immediately
  /// after the exit, independent of how the exit is later classified.
  private var avicPhysicalRunning = false
  /// The exact table index `avicPhysicalRunning` was published at. Keeping
  /// the index with the running evidence means descheduling cannot derive a
  /// different slot from mutable guest APIC state.
  private var avicPhysicalIndex: UInt32 = 0
  /// The activation form last written to the VMCB: zero inactive, one xAPIC
  /// AVIC and two x2AVIC. A change is a TLB-relevant remapping of the APIC
  /// access page, not merely a control-bit update.
  private var avicControlState: UInt8
  private var access: X64MMIOAccess?
  /// A device memory-source arithmetic read whose result is a register
  /// write, RFLAGS or both.
  private var readOperation: X64MMIOReadOperation?
  /// A device memory-destination arithmetic instruction split into its
  /// ordered read and write exits.
  private var modifyOperation: X64MMIOMemoryModifyOperation?
  /// One device-memory iteration of a STOS, LODS or SCAS string instruction.
  private var stringOperation: X64MMIOStringOperation?
  private var portWidth: UInt8 = 0
  /// A pending event in the VMX interruption-information packing of set 4;
  /// the SVM injection encoding is one shift away.
  private var event: UInt32 = 0
  private var eventError: UInt32 = 0
  private var clockRecord: UInt64?
  private var stealRecord: UInt64?
  private var kicked = false
  private var halted = false
  /// Set 4 said the guest was halted: the next `run` reports the wait again.
  private var resumeHalted = false
  /// INIT has happened since the VMCB was last entered: the next use of
  /// the interrupt shadow finds none.
  private var blockingReset = false
  private var clockOrigin: UInt64
  /// The host-to-guest TSC ratio, nil where the frequencies are identical
  /// and the processor's scaling facility is not needed. Its own offset is
  /// always zero; `tscOffset` below is the architectural additive offset in
  /// the VMCB.
  private let tscScaling: X64TscScaling?
  /// The dynamic ASID lease travelling with this vCPU. These are software
  /// freshness facts, never guest state. Zero means no dynamic lease has been
  /// made; the owner distinguishes identical numeric/generation leases made by
  /// different per-physical-CPU pools.
  public private(set) var asidIdentifier: UInt32 = 0
  public private(set) var asidGeneration: UInt64 = 0
  public private(set) var asidOwner: UInt64 = 0

  /// `vmcb` is this vCPU's pinned control page (zero-filled before the
  /// first use), `registers` (16 words) and `system` (the 24 words of set
  /// 3, holding valid state such as `X64SystemRegisters.reset`) its private
  /// save area. `ioMap` (three pages) and `msrMap` (two pages) are the
  /// kernel-private permission maps at the physical addresses the controls
  /// name.
  public init?(
    controls: SVMControls, configuration: SVMGuestConfiguration, apicIdentifier: UInt32,
    vmcb: UnsafeMutableRawPointer, registers: UnsafeMutablePointer<UInt64>,
    system: UnsafeMutablePointer<UInt64>, ioMap: UnsafeMutableRawPointer,
    msrMap: UnsafeMutableRawPointer
  ) {
    let hostTscHz = configuration.hostTscHz ?? configuration.tscHz
    guard configuration.index >= 0, configuration.index < configuration.cpuCount,
      configuration.tscHz != 0, hostTscHz != 0,
      !configuration.dynamicASID || configuration.asid == 0
    else { return nil }
    if hostTscHz != configuration.tscHz {
      guard controls.tscScaling,
        let scaling = X64TscScaling(
          hostHz: hostTscHz, guestHz: configuration.tscHz, encoding: .svm)
      else { return nil }
      tscScaling = scaling
    } else {
      tscScaling = nil
    }
    self.controls = controls
    self.configuration = configuration
    // Initial machine state is reset xAPIC. `install` has therefore already
    // written the xAPIC-active form when this processor has AVIC; counting
    // that as the current state avoids spending a spurious first-entry TLB
    // flush while still flushing the first real mode transition.
    avicControlState = controls.avic ? 1 : 0
    self.vmcb = vmcb
    self.registers = registers
    self.system = system
    cpuid = X64GuestCpuid(
      cpuCount: UInt32(configuration.cpuCount), apicIdentifier: apicIdentifier,
      physicalBits: configuration.physicalBits, cr4Allowed: configuration.cr4Allowed,
      rdtscp: true, invpcid: true, features: configuration.features)
    tscOffset = configuration.tscOffset
    clockOrigin = configuration.clockOrigin

    // Every port exits: the I/O permission map intercepts what its bits
    // set, and no port is the guest's.
    let ioBytes = ioMap.bindMemory(to: UInt8.self, capacity: 3 * 4096)
    for i in 0..<(3 * 4096) { ioBytes[i] = 0xff }

    // Every MSR exits except the ones VMLOAD, VMSAVE or the VMCB switch:
    // the SYSCALL and SYSENTER registers, PAT, and the FS/GS bases.
    let msrBytes = msrMap.bindMemory(to: UInt8.self, capacity: 2 * 4096)
    for i in 0..<(2 * 4096) { msrBytes[i] = 0xff }
    func pass(_ msr: UInt32) {
      let base: Int
      let index: UInt32
      switch msr {
      case 0...0x1fff:
        base = 0
        index = msr
      case 0xc000_0000...0xc000_1fff:
        base = 0x800
        index = msr - 0xc000_0000
      case 0xc001_0000...0xc001_1fff:
        base = 0x1000
        index = msr - 0xc001_0000
      default: return
      }
      let bit = Int(index) * 2
      msrBytes[base + bit / 8] &= ~(1 << UInt8(bit % 8))
      msrBytes[base + bit / 8] &= ~(1 << UInt8(bit % 8 + 1))
    }
    for msr: UInt32 in 0x174...0x176 { pass(msr) }
    pass(0x277)
    for msr: UInt32 in 0xc000_0081...0xc000_0084 { pass(msr) }
    for msr: UInt32 in 0xc000_0100...0xc000_0103 { pass(msr) }
  }

  // MARK: VMCB access

  private func word<T: FixedWidthInteger>(_ offset: Int, as type: T.Type = T.self) -> T {
    vmcb.load(fromByteOffset: offset, as: T.self)
  }
  private func put<T: FixedWidthInteger>(_ offset: Int, _ value: T) {
    vmcb.storeBytes(of: value, toByteOffset: offset, as: T.self)
  }
  private var qword: (Int) -> UInt64 {
    { offset in vmcb.load(fromByteOffset: offset, as: UInt64.self) }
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
  private func gpr(_ index: UInt64) -> UInt64 { registers[Self.slot(index)] }
  private func setGpr(_ index: UInt64, _ value: UInt64) { registers[Self.slot(index)] = value }
  private var rax: UInt64 {
    get { registers[0] }
    nonmutating set { registers[0] = newValue }
  }
  private var rcx: UInt64 { registers[2] }
  private var rdx: UInt64 {
    get { registers[3] }
    nonmutating set { registers[3] = newValue }
  }

  // MARK: System state

  // VMCB save-area offsets for set 3's segment order (CS, DS, ES, FS, GS,
  // SS, TR, LDTR).
  private static let segmentOffset: InlineArray<8, Int> = [
    VMCB.cs, VMCB.ds, VMCB.es, VMCB.fs, VMCB.gs, VMCB.ss, VMCB.tr, VMCB.ldtr,
  ]

  private mutating func loadSystem() {
    let cr0 = system[0], cr4 = system[2]
    put(VMCB.cr0, cr0)
    put(VMCB.cr3, system[1])
    put(VMCB.cr4, cr4)
    put(VMCB.efer, system[3] | eferLMA & system[3])
    put(VMCB.gdtr + 4, UInt32(truncatingIfNeeded: system[5]))
    put(VMCB.gdtr + 8, system[4])
    put(VMCB.idtr + 4, UInt32(truncatingIfNeeded: system[7]))
    put(VMCB.idtr + 8, system[6])
    for i in 0..<8 {
      let offset = Self.segmentOffset[i]
      let word = system[8 + 2 * i]
      put(offset, UInt16(truncatingIfNeeded: word))
      put(offset + 2, UInt16(truncatingIfNeeded: word >> 16))
      put(offset + 4, UInt32(truncatingIfNeeded: word >> 32))
      put(offset + 8, system[9 + 2 * i])
    }
  }

  /// Bring `system` up to date with the VMCB (a set 3 read).
  public mutating func captureSystem() {
    guard systemStale, !systemDirty else { return }
    systemStale = false
    system[0] = qword(VMCB.cr0)
    system[1] = qword(VMCB.cr3)
    system[2] = qword(VMCB.cr4)
    system[3] = qword(VMCB.efer)
    system[4] = qword(VMCB.gdtr + 8)
    system[5] = UInt64(word(VMCB.gdtr + 4, as: UInt32.self))
    system[6] = qword(VMCB.idtr + 8)
    system[7] = UInt64(word(VMCB.idtr + 4, as: UInt32.self))
    for i in 0..<8 {
      let offset = Self.segmentOffset[i]
      system[8 + 2 * i] =
        UInt64(word(offset, as: UInt16.self)) | UInt64(word(offset + 2, as: UInt16.self)) << 16
        | UInt64(word(offset + 4, as: UInt32.self)) << 32
      system[9 + 2 * i] = qword(offset + 8)
    }
  }

  /// Fill a zeroed VMCB with everything but the host state, which is the
  /// kernel's, and the guest state the first run loads. The exception
  /// bitmap is the VMM's requested set plus #MC, which always reaches the
  /// host.
  @discardableResult
  public mutating func install(exceptions: UInt32 = 0) -> Bool {
    // A dynamic machine has no lease yet. ASID one merely keeps the freshly
    // formatted control area structurally valid; the pool-taking run path
    // replaces it before the first VMRUN. Static machines keep their exact
    // configured ASID as before.
    let installedAsid = configuration.dynamicASID ? 1 : configuration.asid
    guard controls.install(
      into: vmcb, asid: installedAsid, exceptions: exceptions, tscOffset: tscOffset,
      avicBacking: configuration.avicBacking, avicLogical: configuration.avicLogical,
      avicPhysical: configuration.avicPhysical, avicMaxIndex: configuration.avicMaxIndex)
    else { return false }
    // CR8 reads and writes are the task priority of the in-kernel APIC,
    // and CR4 writes carry the machine's feature policy.
    put(VMCB.interceptCR, UInt32(1 << 8 | 1 << 24 | 1 << 20))
    put(VMCB.dr7, UInt64(0x400))
    systemDirty = true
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
    volatile.xcr0 = 1
    volatile.tscAux = 0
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
    blockingReset = true
    // Reset APIC state is published wholesale on the next AVIC entry. Fixed
    // edges hardware posted before INIT are not interrupts pending after it,
    // so the old backing page must not be imported into the reset model.
    avicPublished = false
  }

  // MARK: Register set 4 (HV-028)

  /// Set 4 read: fill `words` (24) with the extended state. The vCPU is
  /// not running and the caller holds its thread; the debug registers
  /// DR0-DR3 travel with the thread's context. `host` is the host timestamp
  /// counter sampled once by the caller for the capture, so the TSC word is
  /// the guest value at that instant rather than a fabricated constant.
  /// False while the last exit is still owed its completion.
  public mutating func captureExtended(
    bus: X64ApicBus, into words: UnsafeMutableBufferPointer<UInt64>, atHost host: UInt64
  ) -> Bool {
    typealias R = X64ExtendedRegisters
    precondition(words.count == R.wordCount)
    guard !completion.owed, !failed else { return false }
    words[R.sysenterCs] = qword(VMCB.sysenterCs) & 0xffff_ffff
    words[R.sysenterEsp] = qword(VMCB.sysenterEsp)
    words[R.sysenterEip] = qword(VMCB.sysenterEip)
    words[R.star] = qword(VMCB.star)
    words[R.lstar] = qword(VMCB.lstar)
    words[R.cstar] = qword(VMCB.cstar)
    words[R.sfmask] = qword(VMCB.sfmask)
    words[R.kernelGsBase] = qword(VMCB.kernelGsBase)
    words[R.pat] = qword(VMCB.pat)
    words[R.tscAux] = volatile.tscAux
    words[R.xcr0] = volatile.xcr0
    words[R.cr2] = qword(VMCB.cr2)
    words[R.dr7] = qword(VMCB.dr7) & 0xffff_ffff
    words[R.tsc] = guestTsc(host)
    let waiting = bus.waitingForStartup[configuration.index]
    var activity: UInt64 = waiting ? R.awaitingStartup : 0
    if !waiting, halted || resumeHalted { activity |= R.halted }
    if !waiting, !blockingReset {
      let shadow = word(VMCB.interruptShadow, as: UInt8.self)
      if shadow & 1 != 0 { activity |= R.blockedBySti | R.blockedByMovSs }
    }
    words[R.activity] = activity
    var pending = UInt64(event)
    if event >> 11 & 1 != 0 { pending |= UInt64(eventError) << 32 }
    words[R.event] = pending
    words[R.clock] = clockRecord.map { $0 | 1 } ?? 0
    words[R.stealTime] = stealRecord.map { $0 | 1 } ?? 0
    words[R.clockOrigin] = clockOrigin
    return true
  }

  /// Set 4 write: install `words`, which `validExtended` accepted. The
  /// vCPU is not running. `host` is the host time-stamp counter now.
  public mutating func loadExtended(
    bus: inout X64ApicBus, from words: UnsafeBufferPointer<UInt64>, host: UInt64
  ) {
    typealias R = X64ExtendedRegisters
    precondition(words.count == R.wordCount)
    put(VMCB.sysenterCs, words[R.sysenterCs])
    put(VMCB.sysenterEsp, words[R.sysenterEsp])
    put(VMCB.sysenterEip, words[R.sysenterEip])
    put(VMCB.star, words[R.star])
    put(VMCB.lstar, words[R.lstar])
    put(VMCB.cstar, words[R.cstar])
    put(VMCB.sfmask, words[R.sfmask])
    put(VMCB.kernelGsBase, words[R.kernelGsBase])
    put(VMCB.pat, words[R.pat])
    volatile.tscAux = words[R.tscAux]
    volatile.xcr0 = words[R.xcr0]
    put(VMCB.cr2, words[R.cr2])
    put(VMCB.dr7, words[R.dr7])
    tscOffset = words[R.tsc] &- scaledHostTsc(host)
    put(VMCB.tscOffset, tscOffset)
    // The APIC timer counts from the next run.
    timerStarted = false
    let activity = words[R.activity]
    bus.restore(cpu: configuration.index, waitingForStartup: activity & R.awaitingStartup != 0)
    halted = false
    resumeHalted = activity & R.halted != 0
    kicked = false
    // One shadow bit covers both STI and MOV SS blocking; the restore is
    // exact for either, and impossible to distinguish in the hardware state.
    let shadow: UInt8 = activity & (R.blockedBySti | R.blockedByMovSs) != 0 ? 1 : 0
    put(VMCB.interruptShadow, shadow)
    blockingReset = false
    let pending = words[R.event]
    event = UInt32(truncatingIfNeeded: pending)
    eventError = event >> 11 & 1 != 0 ? UInt32(truncatingIfNeeded: pending >> 32) : 0
    clockRecord = words[R.clock] & 1 != 0 ? words[R.clock] & ~1 : nil
    stealRecord = words[R.stealTime] & 1 != 0 ? words[R.stealTime] & ~1 : nil
    clockOrigin = words[R.clockOrigin]
    completion.redirected()
    access = nil
    readOperation = nil
    modifyOperation = nil
    stringOperation = nil
  }

  /// Resume the steal-time account from a restored guest record. Called by
  /// the machine once it has pinned the record the restored state names.
  public mutating func resumeSteal<P: SVMProcessor>(_ p: inout P) {
    guard let address = stealRecord,
      let record = p.guestRecord(physical: address, length: StealTimeAccount.recordSize)
    else { return }
    steal.resume(from: record.load(as: UInt64.self))
  }

  /// True when `words` is a set 4 this vCPU can load.
  public func validExtended<P: SVMProcessor>(_ words: UnsafeBufferPointer<UInt64>, _ p: P) -> Bool {
    X64ExtendedRegisters.valid(
      words, physicalBits: configuration.physicalBits,
      components: cpuid.extendedState(host: { p.cpuid($0, $1) }), rdtscp: true)
  }

  /// True when `image` is a set 6 the kernel can XRSTOR for this vCPU with
  /// every offered component enabled. `mxcsrMask` is the processor's. The
  /// CPUID leaf-D rows must first compose one coherent standard-format
  /// layout: malformed component evidence is refusal, never truncation.
  public func validVector<P: SVMProcessor>(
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
  /// additive offset. With no scaling facility this is exactly the host TSC.
  private func scaledHostTsc(_ host: UInt64) -> UInt64 {
    guard let tscScaling else { return host }
    return tscScaling.guestTsc(atHost: host)
  }

  private func guestTsc(_ host: UInt64) -> UInt64 { scaledHostTsc(host) &+ tscOffset }

  /// The TSC_RATIO value the low-level entry path installs immediately
  /// before VMRUN. Zero means the processor has no ratio facility. An
  /// unscaled vCPU on ratio-capable hardware still programs identity because
  /// the register is per-physical-CPU state and may otherwise carry the
  /// ratio of a vCPU that ran there before it.
  private var entryTscRatio: UInt64 {
    if let tscScaling { return tscScaling.ratio }
    return controls.tscScaling ? UInt64(1) << 32 : 0
  }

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

  private func publishClock<P: SVMProcessor>(_ p: inout P) {
    guard let address = clockRecord,
      let record = p.guestRecord(physical: address, length: ParavirtualClock.recordSize)
    else { return }
    let tsc = guestTsc(p.timestamp())
    ParavirtualClock(
      guestTscHz: configuration.tscHz, tscTimestamp: tsc,
      systemTime: nanoseconds(sinceOrigin: tsc), stable: true)?.publish(to: record) {}
  }

  private mutating func publishSteal<P: SVMProcessor>(_ p: inout P) {
    guard let address = stealRecord,
      let record = p.guestRecord(physical: address, length: StealTimeAccount.recordSize)
    else { return }
    if !steal.publish(to: record, format: .x64, barrier: {}) { stealRecord = nil }
  }

  // MARK: Events

  /// Queue an exception for the next entry. `event` uses the VMX packing
  /// of set 4; writing the VMCB shifts the error code to the high half.
  private mutating func raise(_ vector: UInt32, error: UInt32?) {
    event = 1 << 31 | 3 << 8 | vector
    if let error, qword(VMCB.cr0) & 1 != 0 {
      event |= 1 << 11
      eventError = error
    }
  }
  private mutating func protection() { raise(13, error: 0) }
  private mutating func undefined() { raise(6, error: nil) }

  /// Step past the intercepted instruction: with next-RIP save the
  /// hardware has already named the successor exactly.
  private mutating func advance() {
    var next = qword(VMCB.nextRip)
    if !long64 { next &= 0xffff_ffff }
    put(VMCB.rip, next)
    // The instruction completed: an interrupt shadow ends with it.
    put(VMCB.interruptShadow, UInt8(0))
  }

  /// True in the long mode whose code segment is 64-bit.
  private var long64: Bool {
    qword(VMCB.efer) & eferLMA != 0 && word(VMCB.cs + 2, as: UInt16.self) >> 9 & 1 != 0
  }

  /// Hand the guest what is pending. Interrupts are injected only when
  /// the window is open now; a closed window defers them to the next
  /// exit's evaluation.
  private mutating func deliver(_ bus: inout X64ApicBus) {
    if event == 0 {
      let index = configuration.index
      let apic = bus.apics[index]
      let shadow = blockingReset ? 0 : word(VMCB.interruptShadow, as: UInt8.self)
      if apic.nmiPending {
        if shadow == 0, bus.access(cpu: index, { $0.takeNmi() }) {
          event = 1 << 31 | 2 << 8 | 2
        }
      } else if apic.deliverable != nil,
        shadow == 0 && qword(VMCB.rflags) >> 9 & 1 != 0
      {
        if let vector = bus.access(cpu: index, { $0.acknowledge() }) {
          event = 1 << 31 | UInt32(vector)
        }
      }
    }
    if event != 0 {
      var injection = UInt64(event & 0xff) | UInt64((event >> 8) & 7) << 8
        | UInt64(event & (1 << 11)) | UInt64(1) << 31
      if event >> 11 & 1 != 0 { injection |= UInt64(eventError) << 32 }
      put(VMCB.eventInjection, injection)
    }
  }

  private func apply(
    _ result: X64ApicWrite, _ bus: inout X64ApicBus, _ effect: (SVMGuestEffect) -> Void
  ) -> Bool {
    switch result {
    case .fault: return false
    case .done, .endOfInterrupt: return true
    case .send(let message):
      bus.send(message, from: configuration.index) { effect(.ipi($0)) }
      return true
    }
  }

  /// Import fixed edge-triggered IRR bits hardware committed in this vCPU's
  /// AVIC backing page. Software remains the delivery authority: these bits
  /// are added to the software pending state exactly as hardware evidence,
  /// while acknowledgement, in-service state and EOI effects stay with the
  /// in-kernel APIC rather than being inferred from backing bytes.
  private mutating func importAvicRequests<P: SVMProcessor>(
    _ p: inout P, bus: inout X64ApicBus, backing: X64AvicBackingMap
  ) -> Bool {
    let cpu = configuration.index
    guard configuration.avicBacking != 0,
      let page = backing.page(cpu), page == configuration.avicBacking,
      let requested = X64AvicBacking.interruptRequests(
        page: page, { p.readMachine(physical: $0, width: $1) })
    else { return false }
    return bus.access(cpu: cpu) { $0.acceptBackedEdgeInterrupts(requested) }
  }

  /// The AVIC activation state for the guest APIC's current mode. Plain AVIC
  /// accelerates enabled xAPIC operation only; x2APIC operation requires the
  /// separate x2AVIC processor feature, and a hardware-disabled APIC has no
  /// accelerated page at all. Without x2AVIC AVIC is deactivated while
  /// the guest is in x2 mode and the software APIC remains the whole answer,
  /// rather than letting hardware interpret wide identifiers in xAPIC form.
  private func avicActivation(
    for apic: X64LocalApicRegisters
  ) -> (active: Bool, x2: Bool, maximumIndex: UInt32) {
    let x2 = apic.mode == .x2apic
    let architecturalMaximum: UInt32 = x2 ? 0x1ff : 0xfe
    let active = configuration.avicBacking != 0 && controls.avic && apic.mode != .disabled
      && (!x2 || controls.x2Avic)
    return (active, x2, min(configuration.avicMaxIndex, architecturalMaximum))
  }

  /// Synchronize the mode-dependent AVIC control bits and physical-table
  /// bound immediately before entry. These are control facts, not guest
  /// interrupt state: x2APIC mode is bit 30, AVIC enable bit 31, and the low
  /// twelve bits of the physical-table pointer are the maximum guest physical
  /// index hardware may address. The write preserves the injected interrupt
  /// priority and masking fields already present in the control word.
  private mutating func synchronizeAvicControl(_ bus: X64ApicBus) -> Bool {
    guard configuration.avicBacking != 0 else { return false }
    let apic = bus.apics[configuration.index]
    let activation = avicActivation(for: apic)
    var control = qword(VMCB.virtualInterrupt)
    control &= ~(UInt64(3) << 30)
    if activation.active {
      control |= UInt64(1) << 31
      if activation.x2 { control |= UInt64(1) << 30 }
    }
    put(VMCB.virtualInterrupt, control)
    put(
      VMCB.avicPhysicalTable,
      configuration.avicPhysical
        | UInt64(activation.active ? activation.maximumIndex : 0))
    let state: UInt8 = activation.active ? (activation.x2 ? 2 : 1) : 0
    if state != avicControlState {
      // AVIC changes how the APIC access page is translated. Entering once
      // more with a translation cached for the previous mode can send a
      // guest access to the backing page (or ordinary memory) for the wrong
      // mode, so the mode transition itself is the one-entry flush
      // TLB_CONTROL already uses for exact machine TLB invalidation.
      put(VMCB.tlbControl, word(VMCB.tlbControl, as: UInt8.self) | 1)
      avicControlState = state
    }
    return activation.active
  }

  /// Make the machine-wide logical AVIC table agree with this vCPU's current
  /// architectural xAPIC membership. Membership is independent of whether
  /// this vCPU's own mode can be accelerated: when plain AVIC is deactivated
  /// for x2APIC operation or the APIC is disabled, an old xAPIC membership
  /// must still be retired because other vCPUs can remain accelerated. In
  /// xAPIC operation a malformed logical destination or reserved DFR names no
  /// entry; write the new membership only after removing the old.
  ///
  /// The table index, not the register value, is the retained evidence:
  /// different architectural spellings of the same entry need no write, while
  /// republishing an unchanged index would let an older writer steal a
  /// contested logical bit back without a newer guest write.
  private mutating func synchronizeAvicLogical<P: SVMProcessor>(
    _ p: inout P, apic: X64LocalApicRegisters
  ) -> Bool {
    let logicalIndex: UInt32? = apic.mode == .xapic
      ? X64AvicTables.logicalIndex(
        ldr: apic.logicalDestination, destinationFormat: apic.destinationFormat)
      : nil
    guard logicalIndex != avicLogicalIndex else { return true }
    if let old = avicLogicalIndex {
      guard
        X64AvicTables.invalidateLogical(table: configuration.avicLogical, index: old, {
          p.writeMachine(physical: $0, width: $1, value: $2)
        })
      else { return false }
    }
    if logicalIndex != nil {
      guard let logicalTarget = apic.xapicIdentifier,
        X64AvicTables.publishLogical(
          table: configuration.avicLogical, ldr: apic.logicalDestination,
          destinationFormat: apic.destinationFormat,
          guestPhysicalApicID: logicalTarget, valid: true, {
            p.writeMachine(physical: $0, width: $1, value: $2)
          })
      else { return false }
    }
    avicLogicalIndex = logicalIndex
    return true
  }

  /// Publish the logical membership and physical running evidence hardware
  /// needs for this entry. Physical running evidence is republished every
  /// time because it names the current host processor and migration makes a
  /// remembered host identifier actively wrong.
  private mutating func publishAvicTables<P: SVMProcessor>(
    _ p: inout P, bus: X64ApicBus
  ) -> Bool {
    let cpu = configuration.index
    let apic = bus.apics[cpu]
    let activation = avicActivation(for: apic)

    guard synchronizeAvicLogical(&p, apic: apic) else { return false }
    guard activation.active else { return true }
    let physicalIndex: UInt32
    if activation.x2 {
      physicalIndex = apic.identifier
    } else {
      guard let xapic = apic.xapicIdentifier else { return false }
      physicalIndex = xapic
    }
    guard physicalIndex <= activation.maximumIndex,
      physicalIndex < X64AvicTables.physicalEntryCapacity,
      let host = p.hostApicID()
    else { return false }

    guard
      let entry = SVMAvicPhysicalEntry(
        backingPage: configuration.avicBacking, hostApicID: host, running: true),
      X64AvicTables.publishPhysical(
        table: configuration.avicPhysical, index: physicalIndex, entry: entry, {
          p.writeMachine(physical: $0, width: $1, value: $2)
        })
    else { return false }
    avicPhysicalIndex = physicalIndex
    avicPhysicalRunning = true
    return true
  }

  /// Clear IsRunning immediately after hardware leaves the guest. The table
  /// entry itself remains valid: a sender can still commit fixed IRR bits to
  /// the backing page, but must take the incomplete-IPI exit so the kernel
  /// wakes the descheduled target rather than ringing a stale doorbell.
  private mutating func descheduleAvicPhysical<P: SVMProcessor>(_ p: inout P) -> Bool {
    guard avicPhysicalRunning else { return true }
    guard
      X64AvicTables.deschedulePhysical(
        table: configuration.avicPhysical, index: avicPhysicalIndex,
        { p.readMachine(physical: $0, width: $1) },
        { p.writeMachine(physical: $0, width: $1, value: $2) })
    else { return false }
    avicPhysicalRunning = false
    return true
  }

  /// Publish this vCPU's software APIC state into the pinned AVIC backing
  /// page immediately before an entry. The machine-wide backing map is the
  /// ownership proof that the VMCB names the page belonging to this CPU;
  /// without it entry would let hardware consume memory this composition
  /// cannot prove is private, pinned and non-overlapping.
  private mutating func publishAvic<P: SVMProcessor>(
    _ p: inout P, bus: inout X64ApicBus, backing: X64AvicBackingMap?
  ) -> Bool {
    guard configuration.avicBacking != 0 else { return true }
    let cpu = configuration.index
    guard avicActivation(for: bus.apics[cpu]).active else { return true }
    guard let backing, backing.page(cpu) == configuration.avicBacking
    else { return false }
    // Once this software state has established the page, hardware may have
    // posted fixed edges since the last boundary. Import them before the
    // publication bitmaps are overwritten; before the first publication an
    // empty or stale page is not evidence at all.
    if avicPublished, !importAvicRequests(&p, bus: &bus, backing: backing) {
      return false
    }
    let state = bus.access(cpu: cpu) { $0.capture() }
    let published = X64AvicBacking.publish(
      state: state, page: configuration.avicBacking,
      apicIdentifier: bus.apics[cpu].identifier
    ) { physical, width, value in
      p.writeMachine(physical: physical, width: width, value: value)
    }
    if published { avicPublished = true }
    return published
  }

  /// Import exactly what hardware changed in the backing page during an
  /// entry: posted fixed-edge IRR bits first, then the register bytes an
  /// accelerated value-only write can have completed without an exit. EOI
  /// and interrupt-command side effects are not synthesized here; their trap
  /// and incomplete-IPI exits are handled below exactly once. The command's
  /// read-only delivery-status bit is hardware progress evidence rather than
  /// software register state, so it is masked before the capture/restore
  /// validator judges the register image.
  private mutating func synchronizeAvic<P: SVMProcessor>(
    _ p: inout P, bus: inout X64ApicBus, backing: X64AvicBackingMap?
  ) -> Bool {
    guard configuration.avicBacking != 0 else { return true }
    let cpu = configuration.index
    guard let backing, backing.page(cpu) == configuration.avicBacking
    else { return false }
    // The physical table keeps a valid backing entry even while this vCPU's
    // VMCB acceleration is deactivated: invalid entries are not broadcast
    // evidence. Consequently an accelerated sender can still commit IRR bits
    // for an x2APIC vCPU using plain AVIC. Those bits are hardware evidence
    // independent of the target VMCB mode and must enter the software APIC at
    // this exit boundary; deactivating the target's accelerated page does not
    // recall them. A software-disabled APIC cannot accept interrupts, so its
    // dormant backing bits remain machine memory rather than becoming either
    // guest state or a spurious machine fault.
    let activation = avicActivation(for: bus.apics[cpu])
    if avicPublished, activation.active || bus.apics[cpu].softwareEnabled,
      !importAvicRequests(&p, bus: &bus, backing: backing)
    { return false }
    guard activation.active else { return true }

    var state = bus.access(cpu: cpu) { $0.capture() }
    func backingRegister(_ offset: UInt32) -> UInt32? {
      X64AvicBacking.read32(page: configuration.avicBacking, offset: offset) {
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
    state.words[7] = UInt64(commandHigh) << 32 | UInt64(commandLow & ~(1 << 12))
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

  /// True when the kernel answers `msr` itself rather than reporting a
  /// system-register exit.
  public static func kernelHandles(msr: UInt32, write: Bool) -> Bool {
    switch msr {
    case 0x10, X64LocalApicRegisters.baseMsr, X64LocalApicRegisters.tscDeadlineMsr,
      0x800...0x8ff, 0xc000_0080, ParavirtualABI.x64WallClockMSR,
      ParavirtualABI.x64SystemTimeMSR, ParavirtualABI.x64StealTimeMSR:
      return true
    default: return false
    }
  }

  private mutating func readMsr<P: SVMProcessor>(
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
    case 0xc000_0080: return qword(VMCB.efer)
    case ParavirtualABI.x64SystemTimeMSR: return clockRecord.map { $0 | 1 } ?? 0
    case ParavirtualABI.x64StealTimeMSR: return stealRecord.map { $0 | 1 } ?? 0
    default: return nil
    }
  }

  private mutating func writeMsr<P: SVMProcessor>(
    _ index: UInt32, _ value: UInt64, _ p: inout P, _ bus: inout X64ApicBus,
    _ effect: (SVMGuestEffect) -> Void
  ) -> Bool {
    let cpu = configuration.index
    switch index {
    case 0x10:
      tscOffset = value &- scaledHostTsc(p.timestamp())
      put(VMCB.tscOffset, tscOffset)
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
      // SVME is never the guest's either: SVM is not presented.
      let efer = qword(VMCB.efer)
      let wanted = value & ~(eferLMA | eferSVM)
      guard wanted & ~(1 | eferLME | 1 << 11) == 0,
        (wanted ^ efer) & eferLME == 0 || qword(VMCB.cr0) & cr0PG == 0
      else { return false }
      put(VMCB.efer, wanted | efer & (eferLMA | eferSVM))
      return true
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

  // MARK: Exits

  private enum Step {
    case resume
    case exit(ExitRecord, length: UInt8)
    case preempted
    case failed
  }

  /// Decode the GPR operand of a trapped MOV to or from a control
  /// register from the decode-assist bytes. Nil when the bytes are not
  /// exactly that instruction; decode assists are mandatory in this
  /// profile, so inconsistency is machine corruption, not an emulation
  /// fallback.
  private func controlRegisterOperand() -> Int? {
    var byteOffset = 0
    func nextByte() -> UInt8? {
      let byte = svmFetchedByte(UnsafeRawPointer(vmcb), UInt64(byteOffset))
      byteOffset += 1
      return byte
    }
    var rexB = false
    while true {
      guard let byte = nextByte() else { return nil }
      if byte == 0x66 || byte == 0x67 { continue }
      if byte >= 0x40 && byte <= 0x4f {
        rexB = byte & 1 != 0
        continue
      }
      guard byte == 0x0f else { return nil }
      break
    }
    guard let second = nextByte(), second == 0x20 || second == 0x22,
      let modrm = nextByte(), modrm >> 6 == 3
    else { return nil }
    return Int(modrm & 7) | (rexB ? 8 : 0)
  }

  /// A MOV CR4 or MOV CR8 exit (the only control registers intercepted).
  private mutating func controlRegister(
    write: Bool, _ bus: inout X64ApicBus, _ effect: (SVMGuestEffect) -> Void
  ) -> Bool {
    guard let operand = controlRegisterOperand() else { return false }
    let cpu = configuration.index
    if !write {
      // CR8 read: the task priority's upper four bits.
      setGpr(UInt64(operand), UInt64(bus.apics[cpu].taskPriority >> 4))
      return true
    }
    let value = gpr(UInt64(operand))
    // The exit code names the register: write CR4 is 0x14, write CR8 0x18.
    switch qword(VMCB.exitCode) {
    case 0x14:
      // Every bit the write sets is one the machine offers; the processor
      // itself refuses the architecturally reserved ones.
      guard value & ~configuration.cr4Allowed == 0 else { return false }
      put(VMCB.cr4, value)
      return true
    case 0x18:
      guard value >> 4 == 0 else { return false }
      let priority = UInt32(value) << 4
      let result: X64ApicWrite? = bus.access(cpu: cpu) {
        $0.mode == .x2apic
          ? $0.writeMsr(0x808, value: UInt64(priority)) : $0.writePage(offset: 0x80, value: priority)
      }
      return result.map { apply($0, &bus, effect) } ?? true
    default:
      return false
    }
  }

  /// A nested page fault: write-tracked memory the kernel resolves, the
  /// APIC's page, a device access, or a faulting guest access the VMM owns.
  private mutating func memory<P: SVMProcessor>(
    qualification: UInt64, address: UInt64, _ p: inout P, _ bus: inout X64ApicBus,
    _ effect: (SVMGuestEffect) -> Void
  ) -> Step {
    if p.resolve(violation: address, write: qualification & 2 != 0) {
      return .resume
    }
    let fault = ExitRecord(
      reason: .exception, address: address, width: 0, write: qualification & 2 != 0,
      data: qword(VMCB.rip), registerIndex: 0)
    // An instruction fetch is never a device access.
    guard qualification & 4 == 0 else { return .exit(fault, length: 0) }
    let cpu = configuration.index
    let apic = bus.apics[cpu]
    let local = apic.mode == .xapic && address >> 12 == X64LocalApicRegisters.defaultBase >> 12
    let registers = self.registers
    let vmcbPointer = UnsafeRawPointer(vmcb)
    let operand16 = !long64 && word(VMCB.cs + 2, as: UInt16.self) >> 10 & 1 == 0
    let decoded = X64MMIOAccess(
      qualification: qualification, guestPhysicalAddress: address,
      instructionLength: nil, longMode: long64,
      defaultOperand16: operand16,
      readGPR: { registers[Self.slot($0)] },
      fetch: { svmFetchedByte(vmcbPointer, $0) },
      registered: { local || p.isDevice(physical: $0, width: $1) })
    let operation: X64MMIOReadOperation?
    let modify: X64MMIOMemoryModifyOperation?
    if decoded == nil {
      if qualification & 2 != 0 {
        operation = nil
        modify = X64MMIOMemoryModifyOperation(
          qualification: qualification, guestPhysicalAddress: address,
          instructionLength: nil, longMode: long64,
          defaultOperand16: operand16, flags: qword(VMCB.rflags),
          readGPR: { registers[Self.slot($0)] },
          fetch: { svmFetchedByte(vmcbPointer, $0) },
          registered: { local || p.isDevice(physical: $0, width: $1) })
      } else {
        operation = X64MMIOReadOperation(
          qualification: qualification, guestPhysicalAddress: address,
          instructionLength: nil, longMode: long64,
          defaultOperand16: operand16, flags: qword(VMCB.rflags),
          readGPR: { registers[Self.slot($0)] },
          fetch: { svmFetchedByte(vmcbPointer, $0) },
          registered: { local || p.isDevice(physical: $0, width: $1) })
        modify = nil
      }
    } else {
      operation = nil
      modify = nil
    }
    let string: X64MMIOStringOperation? =
      decoded == nil && operation == nil && modify == nil
      ? X64MMIOStringOperation(
        qualification: qualification, guestPhysicalAddress: address,
        instructionLength: nil, longMode: long64,
        defaultOperand16: operand16, flags: qword(VMCB.rflags),
        readGPR: { registers[Self.slot($0)] },
        fetch: { svmFetchedByte(vmcbPointer, $0) },
        registered: { local || p.isDevice(physical: $0, width: $1) })
      : nil
    guard decoded != nil || operation != nil || modify != nil || string != nil
    else { return .exit(fault, length: 0) }

    let record: ExitRecord
    let instructionLength: UInt64
    if let decoded {
      record = decoded.exit(readGPR: { registers[Self.slot($0)] })
      instructionLength = decoded.instructionLength
    } else if let operation {
      record = operation.exit()
      instructionLength = operation.instructionLength
    } else if let string {
      record = string.write ? string.writeExit() : string.readExit()
      instructionLength = string.instructionLength
    } else {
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
    // The in-kernel APIC answers its own page (HV-024). Its registers are
    // 32 bits wide whatever the access width. A vector-memory move has no
    // scalar data word to answer it with, so it keeps the architectural
    // escape path rather than writing an invented zero. A string iteration
    // against the page escapes the same way rather than advancing silently.
    guard string == nil else { return .exit(fault, length: 0) }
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
        decoded.completeLoad(UInt64(value)) { index, word in
          registers[Self.slot(index)] = word
        }
      }
    } else if let operation {
      let value = bus.access(cpu: cpu) { $0.readPage(offset: address & 0xfff) } ?? 0
      if operation.kind == .div || operation.kind == .idiv {
        let divisionOutcome = operation.completeDivisionLoad(
          UInt64(value), flags: qword(VMCB.rflags)
        ) { index, word in
          registers[Self.slot(index)] = word
        }
        guard let division = divisionOutcome else { return .failed }
        switch division {
        case .divideError:
          if word(VMCB.interceptExceptions, as: UInt32.self) & 1 != 0 {
            return .exit(
              ExitRecord(
                reason: .exception, address: 0, width: 0, write: false, data: 0,
                registerIndex: 0),
              length: 0)
          }
          raise(0, error: nil)
          return .resume
        case .completed(let divisionFlags):
          flags = divisionFlags
          put(VMCB.rflags, flags | 2)
        }
      } else {
        flags = operation.completeLoad(UInt64(value), flags: qword(VMCB.rflags)) { index, word in
          registers[Self.slot(index)] = word
        }
        put(VMCB.rflags, flags | 2)
      }
    } else if var modify {
      let offset = address & 0xfff
      let value = bus.access(cpu: cpu) { $0.readPage(offset: offset) } ?? 0
      modify.completeRead(UInt64(value), flags: qword(VMCB.rflags))
      guard let write = modify.writeExit() else { return .failed }
      let result = bus.access(cpu: cpu) {
        $0.writePage(offset: offset, value: UInt32(truncatingIfNeeded: write.data))
      }
      if let result { _ = apply(result, &bus, effect) }
      guard
        let completedFlags = modify.finish(writeGPR: { index, word in
          registers[Self.slot(index)] = word
        })
      else { return .failed }
      flags = completedFlags
      put(VMCB.rflags, flags | 2)
    }
    advance()
    return .resume
  }

  /// Compose one AVIC backing-page access with the software APIC. Trap exits
  /// name a write hardware already committed to the backing page; fault exits
  /// name a scalar MOV-family, memory-read arithmetic or memory-destination
  /// arithmetic access that has not completed. Hardware owns
  /// the backing bytes, but never routing side effects: accepting, EOI,
  /// timer arming and IPI delivery happen exactly once here.
  private mutating func avicUnaccelerated<P: SVMProcessor>(
    offset: UInt32, write: Bool, _ p: inout P, _ bus: inout X64ApicBus,
    backing: X64AvicBackingMap?, effect: (SVMGuestEffect) -> Void
  ) -> Step {
    let cpu = configuration.index
    guard configuration.avicBacking != 0,
      let backing, let page = backing.page(cpu), page == configuration.avicBacking
    else { return .failed }
    let readMachine = { physical, width in p.readMachine(physical: physical, width: width) }

    if X64AvicBacking.trapsCompletedWrite(offset: offset) {
      // A trap is already past the instruction. A read marked as one of the
      // trapped writes is contradictory evidence, and writing the backing
      // value again through software would be a duplicate rather than an
      // emulation of a pending access.
      guard write else { return .failed }
      var result: X64ApicWrite?
      if offset == X64AvicBacking.interruptCommandLowOffset {
        guard let command = X64AvicBacking.interruptCommand(
          page: page, wide: bus.apics[cpu].mode == .x2apic, readMachine)
        else { return .failed }
        result = bus.access(cpu: cpu) { $0.writeInterruptCommand(command) }
      } else {
        guard let value = X64AvicBacking.read32(page: page, offset: offset, readMachine)
        else { return .failed }
        result = bus.access(cpu: cpu) { $0.writePage(offset: UInt64(offset), value: value) }
      }
      if let result, !apply(result, &bus, effect) { return .failed }
      // Logical routing state is consumed by other accelerated vCPUs, so a
      // completed LDR/DFR write updates the machine-wide table at this exit
      // boundary rather than only when this target next enters hardware.
      if (offset == 0xd0 || offset == 0xe0),
        !synchronizeAvicLogical(&p, apic: bus.apics[cpu])
      { return .failed }
      return .resume
    }

    let registers = self.registers
    let vmcbPointer = UnsafeRawPointer(vmcb)
    let accessQualification: UInt64 = write ? (1 << 1 | 1 << 6) : (1 | 1 << 6)
    let accessAddress = page + UInt64(offset)
    let operand16 = !long64 && word(VMCB.cs + 2, as: UInt16.self) >> 10 & 1 == 0
    let decoded = X64MMIOAccess(
      qualification: accessQualification,
      guestPhysicalAddress: accessAddress, instructionLength: nil,
      longMode: long64,
      defaultOperand16: operand16,
      readGPR: { registers[Self.slot($0)] },
      fetch: { svmFetchedByte(vmcbPointer, $0) },
      registered: { _, _ in true })
    let operation: X64MMIOReadOperation?
    let modify: X64MMIOMemoryModifyOperation?
    if decoded == nil {
      if write {
        operation = nil
        modify = X64MMIOMemoryModifyOperation(
          qualification: accessQualification,
          guestPhysicalAddress: accessAddress, instructionLength: nil,
          longMode: long64,
          defaultOperand16: operand16, flags: qword(VMCB.rflags),
          readGPR: { registers[Self.slot($0)] },
          fetch: { svmFetchedByte(vmcbPointer, $0) },
          registered: { _, _ in true })
      } else {
        operation = X64MMIOReadOperation(
          qualification: accessQualification,
          guestPhysicalAddress: accessAddress, instructionLength: nil,
          longMode: long64,
          defaultOperand16: operand16, flags: qword(VMCB.rflags),
          readGPR: { registers[Self.slot($0)] },
          fetch: { svmFetchedByte(vmcbPointer, $0) },
          registered: { _, _ in true })
        modify = nil
      }
    } else {
      operation = nil
      modify = nil
    }
    guard decoded != nil || operation != nil || modify != nil else { return .failed }
    if let decoded {
      guard !decoded.vector,
        decoded.address >= page, decoded.address + decoded.width <= page + X64AvicBacking.pageBytes
      else { return .failed }
      let record = decoded.exit(readGPR: { registers[Self.slot($0)] })
      if record.write {
        let result = bus.access(cpu: cpu) {
          $0.writePage(offset: UInt64(offset), value: UInt32(truncatingIfNeeded: record.data))
        }
        if let result, !apply(result, &bus, effect) { return .failed }
        if (offset == 0xd0 || offset == 0xe0),
          !synchronizeAvicLogical(&p, apic: bus.apics[cpu])
        { return .failed }
      } else {
        let value = bus.access(cpu: cpu) { $0.readPage(offset: UInt64(offset)) } ?? 0
        decoded.completeLoad(UInt64(value)) { index, word in
          registers[Self.slot(index)] = word
        }
      }
    } else if let operation {
      guard operation.address >= page,
        operation.address + operation.width <= page + X64AvicBacking.pageBytes
      else { return .failed }
      let value = bus.access(cpu: cpu) { $0.readPage(offset: UInt64(offset)) } ?? 0
      if operation.kind == .div || operation.kind == .idiv {
        let divisionOutcome = operation.completeDivisionLoad(
          UInt64(value), flags: qword(VMCB.rflags)
        ) { index, word in
          registers[Self.slot(index)] = word
        }
        guard let division = divisionOutcome else { return .failed }
        switch division {
        case .divideError:
          if word(VMCB.interceptExceptions, as: UInt32.self) & 1 != 0 {
            return .exit(
              ExitRecord(
                reason: .exception, address: 0, width: 0, write: false, data: 0,
                registerIndex: 0),
              length: 0)
          }
          raise(0, error: nil)
          return .resume
        case .completed(let divisionFlags):
          flags = divisionFlags
          put(VMCB.rflags, flags | 2)
        }
      } else {
        flags = operation.completeLoad(UInt64(value), flags: qword(VMCB.rflags)) { index, word in
          registers[Self.slot(index)] = word
        }
        put(VMCB.rflags, flags | 2)
      }
    } else if var modify {
      guard modify.address >= page,
        modify.address + modify.width <= page + X64AvicBacking.pageBytes
      else { return .failed }
      let value = bus.access(cpu: cpu) { $0.readPage(offset: UInt64(offset)) } ?? 0
      modify.completeRead(UInt64(value), flags: qword(VMCB.rflags))
      guard let computed = modify.writeExit() else { return .failed }
      let result = bus.access(cpu: cpu) {
        $0.writePage(offset: UInt64(offset), value: UInt32(truncatingIfNeeded: computed.data))
      }
      if let result, !apply(result, &bus, effect) { return .failed }
      if (offset == 0xd0 || offset == 0xe0),
        !synchronizeAvicLogical(&p, apic: bus.apics[cpu])
      { return .failed }
      guard
        let completedFlags = modify.finish(writeGPR: { index, word in
          registers[Self.slot(index)] = word
        })
      else { return .failed }
      flags = completedFlags
      put(VMCB.rflags, flags | 2)
    }
    advance()
    return .resume
  }

  /// Import IRR bits hardware already committed for targets of an incomplete
  /// IPI whose only missing work is the wake. The command itself is never
  /// routed again: hardware has consumed exactly the fixed edge-triggered
  /// messages this branch accepts, and re-execution would double them.
  private mutating func avicWakeTargets<P: SVMProcessor>(
    command icr: UInt64, _ p: inout P, _ bus: inout X64ApicBus,
    backing: X64AvicBackingMap?, effect: (SVMGuestEffect) -> Void
  ) -> Bool {
    let cpu = configuration.index
    guard let backing,
      let message = X64Ipi(command: icr, wide: bus.apics[cpu].mode == .x2apic)
    else { return false }
    var valid = true
    bus.forEachTarget(of: message, from: cpu) { target, apic in
      guard valid, let page = backing.page(target),
        let vectors = X64AvicBacking.interruptRequests(
          page: page,
          { physical, width in p.readMachine(physical: physical, width: width) }),
        apic.acceptBackedEdgeInterrupts(vectors)
      else {
        valid = false
        return
      }
      effect(.ipi(.interrupt(cpu: target)))
    }
    return valid
  }

  /// The linear address of a string port operand: the flat ES or DS base
  /// with the index register, truncated by the instruction's address size.
  private func stringAddress(input: Bool) -> UInt64 {
    // ES is the destination of INS, DS the source of OUTS. In 64-bit mode
    // both bases are flat; the VMCB holds the architectural value either way.
    let segment = input ? VMCB.es : VMCB.ds
    let index = input ? registers[Self.slot(7)] : registers[Self.slot(6)]
    return long64 ? index : (qword(segment + 8) &+ index) & 0xffff_ffff
  }

  private mutating func handle<P: SVMProcessor>(
    _ p: inout P, _ bus: inout X64ApicBus, backing: X64AvicBackingMap?,
    _ effect: (SVMGuestEffect) -> Void
  ) -> Step {
    let cpu = configuration.index
    func plain(_ kind: GuestExit, _ address: UInt64 = 0) -> ExitRecord {
      ExitRecord(reason: kind, address: address, width: 0, write: false, data: 0, registerIndex: 0)
    }
    let code = qword(VMCB.exitCode)
    if code < 0x20 {
      // A control-register intercept: reads and writes of CR8, writes of
      // CR4. The exit code is the register with the direction in bit 4.
      if controlRegister(write: code & 0x10 != 0, &bus, effect) {
        advance()
      } else {
        protection()
      }
      return .resume
    }
    let info1 = qword(VMCB.exitInfo1)
    let state = SVMExitState(
      code: qword(VMCB.exitCode), info1: info1, info2: qword(VMCB.exitInfo2),
      rax: rax, rcx: rcx, rdx: rdx,
      stringAddress: stringAddress(input: info1 & 1 != 0),
      interruptPending: interruptPending(now: p.timestamp(), bus: &bus))
    switch svmExit(state, kernelHandles: Self.kernelHandles(msr:write:)) {
    case .hostEvent:
      return .preempted
    case .failed:
      return .failed
    case .cpuid:
      let host = p
      let answer = cpuid.answer(
        leaf: UInt32(truncatingIfNeeded: rax), subleaf: UInt32(truncatingIfNeeded: rcx),
        cr4: qword(VMCB.cr4), xcr0: volatile.xcr0, host: { host.cpuid($0, $1) })
      rax = UInt64(answer.eax)
      registers[1] = UInt64(answer.ebx)
      registers[2] = UInt64(answer.ecx)
      rdx = UInt64(answer.edx)
      advance()
      return .resume
    case .xsetbv:
      let value = rdx << 32 | rax & 0xffff_ffff
      let host = p
      // Ring 0 only, register 0 only, a combination the processor accepts.
      if rcx & 0xffff_ffff == 0, word(VMCB.cpl, as: UInt8.self) == 0,
        cpuid.validExtendedControl(value, host: { host.cpuid($0, $1) })
      {
        volatile.xcr0 = value
        advance()
      } else {
        protection()
      }
      return .resume
    case .pauseLoop:
      advance()
      return .preempted
    case .kernelRegister(let index, let write, let value):
      if write {
        if writeMsr(index, value, &p, &bus, effect) {
          advance()
        } else {
          protection()
        }
      } else if let value = readMsr(index, &p, &bus) {
        rax = value & 0xffff_ffff
        rdx = value >> 32
        advance()
      } else {
        protection()
      }
      return .resume
    case .nestedFault(let qualification, let address):
      return memory(qualification: qualification, address: address, &p, &bus, effect)
    case .avicIncompleteIPI(let icr, _, let failure):
      // An incomplete-IPI exit is a trap: the command store and the
      // instruction containing it are already complete, so there is no
      // next-RIP step here. Hardware accelerates only fixed edge-triggered
      // interrupts. For invalid targets or types it leaves the whole IPI
      // to software, so the in-kernel APIC stores and routes the complete
      // command exactly once. For a target-not-running exit hardware has
      // already marked valid targets' backing pages: import those IRR bits,
      // never route the command again, and wake exactly the same target set.
      switch failure {
      case .invalidType, .invalidTarget:
        let result = bus.access(cpu: cpu) { $0.writeInterruptCommand(icr) }
        guard apply(result, &bus, effect) else { return .failed }
        return .resume
      case .targetNotRunning:
        return avicWakeTargets(command: icr, &p, &bus, backing: backing, effect: effect)
          ? .resume : .failed
      case .invalidBackingPage:
        return .failed
      }
    case .avicUnaccelerated(let offset, let write, _):
      return avicUnaccelerated(
        offset: offset, write: write, &p, &bus, backing: backing, effect: effect)
    case .exit(let record):
      switch record.reason {
      case .wait:
        advance()
        let apic = bus.apics[cpu]
        if apic.deliverable != nil || apic.nmiPending || kicked {
          kicked = false
          return .resume
        }
        halted = true
        return .exit(record, length: 0)
      case .portIo:
        portWidth = record.portIO?.width ?? 0
        let length = UInt8(truncatingIfNeeded: qword(VMCB.nextRip) - qword(VMCB.rip))
        return .exit(record, length: length)
      case .hypercall:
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
          advance()
          return .preempted
        default:
          let length = UInt8(truncatingIfNeeded: qword(VMCB.nextRip) - qword(VMCB.rip))
          return .exit(record, length: length)
        }
        advance()
        return .resume
      default:
        // System-register exits owe their completion: the length is the
        // trapped instruction's. Exceptions, shutdown and debug exits owe
        // nothing, so their length never applies.
        let length = UInt8(truncatingIfNeeded: qword(VMCB.nextRip) - qword(VMCB.rip))
        return .exit(record, length: length)
      }
    }
  }

  /// Lease or refresh this vCPU's dynamic ASID on the physical CPU whose
  /// long-lived pool is supplied, then write it into the VMCB. Refusal is
  /// fail-closed because entering with a foreign or old-generation ASID can
  /// consume stale guest translations. The pool's generation proof is the
  /// freshness mechanism; a same-generation migration within one CPU pool does
  /// not cost a TLB flush.
  @discardableResult public mutating func assignAsid(pool: inout SVMAsidPool) -> Bool {
    guard configuration.dynamicASID else { return true }
    guard
      let assignment = pool.assign(
        current: asidIdentifier, currentGeneration: asidGeneration,
        currentOwner: asidOwner)
    else {
      failed = true
      return false
    }
    asidIdentifier = assignment.asid
    asidGeneration = assignment.generation
    asidOwner = assignment.owner
    put(VMCB.asid, assignment.asid)
    put(VMCB.tlbControl, assignment.tlbControl)
    return true
  }

  /// Run the guest until an exit is owed to the VMM, the host needs the
  /// CPU, or `slice` TSC ticks have passed. The caller armed the run
  /// (`VirtualCpuState.begin`) and `bus` is the machine's.
  ///
  /// This no-pool form is valid only for a machine configured with a static
  /// ASID. A dynamic-ASID machine must use the overload below so migration
  /// and generation freshness are proven immediately before entry; using this
  /// form is a kernel composition failure, not guest behavior.
  public mutating func run<P: SVMProcessor>(
    _ p: inout P, bus: inout X64ApicBus, slice: UInt64,
    avicBacking: X64AvicBackingMap? = nil, effect: (SVMGuestEffect) -> Void
  ) -> SVMRunOutcome {
    guard !configuration.dynamicASID else {
      failed = true
      return .failed
    }
    var consumed = false
    return runAssigned(
      &p, bus: &bus, slice: slice, avicBacking: avicBacking,
      flushConsumed: &consumed, effect: effect)
  }

  /// Run after leasing an ASID from the pool of the physical CPU on which
  /// this call is executing. `asidPool` must be that CPU's long-lived pool;
  /// passing a fresh or foreign pool loses exactly the migration evidence the
  /// allocator exists to preserve. On a static-ASID machine the pool is
  /// ignored and this overload is equivalent to the no-pool form.
  public mutating func run<P: SVMProcessor>(
    _ p: inout P, bus: inout X64ApicBus, slice: UInt64, asidPool: inout SVMAsidPool,
    avicBacking: X64AvicBackingMap? = nil, effect: (SVMGuestEffect) -> Void
  ) -> SVMRunOutcome {
    guard assignAsid(pool: &asidPool) else { return .failed }
    var consumed = false
    let outcome = runAssigned(
      &p, bus: &bus, slice: slice, avicBacking: avicBacking,
      flushConsumed: &consumed, effect: effect)
    if consumed { asidPool.flushConsumed() }
    return outcome
  }

  private mutating func runAssigned<P: SVMProcessor>(
    _ p: inout P, bus: inout X64ApicBus, slice: UInt64,
    avicBacking: X64AvicBackingMap?, flushConsumed: inout Bool,
    effect: (SVMGuestEffect) -> Void
  ) -> SVMRunOutcome {
    guard !failed else { return .failed }
    if systemDirty {
      loadSystem()
      systemDirty = false
    }
    if blockingReset {
      put(VMCB.interruptShadow, UInt8(0))
      blockingReset = false
    }
    put(VMCB.rsp, registers[15])
    put(VMCB.rip, pc)
    put(VMCB.rflags, flags | 2)
    put(VMCB.rax, registers[0])
    var interceptedException: ExitRecord?
    switch completion.resume() {
    case .incomplete: return .incomplete
    case .enter: break
    case .advance:
      if var modify = modifyOperation {
        guard
          let completedFlags = modify.finish(writeGPR: { index, word in
            registers[Self.slot(index)] = word
          })
        else {
          failed = true
          return .failed
        }
        flags = completedFlags
        put(VMCB.rflags, flags | 2)
      }
      var stepAhead = true
      if let string = stringOperation {
        // A STOS iteration retires when its store is accepted. A continuing
        // repetition keeps the program counter on the instruction: hardware
        // re-executes it with the updated index and count, exactly the
        // interruptible repetition model. A read form reaching the write
        // completion is contradictory composition evidence, not a retirement.
        guard string.kind == .stos else {
          failed = true
          return .failed
        }
        let registers = self.registers
        stepAhead = string.completeWrite(writeGPR: { index, word in
          registers[Self.slot(index)] = word
        }) != 0
      }
      if stepAhead { advance() }
    case .load(let value, let length):
      if var modify = modifyOperation {
        modify.completeRead(value, flags: flags)
        guard let record = modify.writeExit() else {
          failed = true
          return .failed
        }
        modifyOperation = modify
        completion.exited(record, instructionLength: length)
        return .exit(record)
      }
      var stepAhead = true
      if let access {
        let registers = self.registers
        access.completeLoad(value) { index, word in
          registers[Self.slot(index)] = word
        }
      } else if let readOperation {
        let registers = self.registers
        if readOperation.kind == .div || readOperation.kind == .idiv {
          let divisionOutcome = readOperation.completeDivisionLoad(value, flags: flags) { index, word in
            registers[Self.slot(index)] = word
          }
          guard let division = divisionOutcome else { return .failed }
          switch division {
          case .divideError:
            // The memory effect completed. If the monitor intercepts #DE,
            // that fault is a new architectural exit; otherwise it is raised
            // for the next entry. Either way the unstepped division has not
            // retired or consumed its next-RIP step.
            if word(VMCB.interceptExceptions, as: UInt32.self) & 1 != 0 {
              interceptedException = ExitRecord(
                reason: .exception, address: 0, width: 0, write: false, data: 0,
                registerIndex: 0)
            } else {
              raise(0, error: nil)
            }
            stepAhead = false
          case .completed(let divisionFlags):
            flags = divisionFlags
            put(VMCB.rflags, flags | 2)
          }
        } else {
          flags = readOperation.completeLoad(value, flags: flags) { index, word in
            registers[Self.slot(index)] = word
          }
          put(VMCB.rflags, flags | 2)
        }
      } else if let string = stringOperation {
        let registers = self.registers
        switch string.kind {
        case .lods:
          stepAhead = string.completeLoad(value) { index, word in
            registers[Self.slot(index)] = word
          } != 0
        case .scas:
          let completion = string.completeCompare(value, flags: flags) { index, word in
            registers[Self.slot(index)] = word
          }
          stepAhead = completion.step != 0
          flags = completion.flags
          put(VMCB.rflags, flags | 2)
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
      if stepAhead { advance() }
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
    var outcome = SVMRunOutcome.preempted
    while true {
      let now = p.timestamp()
      let used = now &- start
      guard used < slice else { break }
      advanceTimer(now, &bus)
      deliver(&bus)
      put(VMCB.rax, registers[0])
      _ = synchronizeAvicControl(bus)
      guard publishAvic(&p, bus: &bus, backing: avicBacking),
        publishAvicTables(&p, bus: bus)
      else {
        failed = true
        return .failed
      }
      let entered = p.enter(spills: registers + 1, state: &volatile, tscRatio: entryTscRatio)
      // Whether VMRUN entered and exited normally or the processor rejected
      // the control page, this vCPU no longer occupies the host processor.
      // Clear the doorbell evidence before any exit classification or APIC
      // register emulation can make the vCPU observable as running again.
      guard descheduleAvicPhysical(&p) else {
        failed = true
        return .failed
      }
      guard entered else {
        failed = true
        return .failed
      }
      guard synchronizeAvic(&p, bus: &bus, backing: avicBacking) else {
        failed = true
        return .failed
      }
      // A generation-wrap TLB flush is consumed by the first successful
      // VMRUN. Leaving TLB_CONTROL set would make every inner iteration of
      // this slice flush again without improving freshness.
      if word(VMCB.tlbControl, as: UInt8.self) != 0 {
        put(VMCB.tlbControl, UInt8(0))
        flushConsumed = true
      }
      registers[0] = qword(VMCB.rax)
      registers[15] = qword(VMCB.rsp)
      // The entry's event was delivered, or the exit interrupted its
      // delivery and reports it in the exit-interrupt information: then it
      // is delivered again, whatever the exit was.
      event = 0
      put(VMCB.eventInjection, UInt64(0))
      let interrupted = qword(VMCB.exitInterruptInfo)
      if interrupted >> 31 != 0 {
        event = UInt32(truncatingIfNeeded: interrupted) | 1 << 31
        if interrupted >> 11 & 1 != 0 {
          eventError = UInt32(truncatingIfNeeded: interrupted >> 32)
        }
      }
      let step = handle(&p, &bus, backing: avicBacking, effect)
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
    pc = qword(VMCB.rip)
    flags = qword(VMCB.rflags)
    systemStale = true
    return outcome
  }
}
