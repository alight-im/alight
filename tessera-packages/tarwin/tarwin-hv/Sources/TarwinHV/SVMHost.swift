// AMD64 Architecture Programmer's Manual vol. 2, chapter 15 and Appendix B:
// SVM host mode (§23.1). One VMCB per vCPU, private to the kernel; the world
// switch itself (CLGI, VMLOAD, VMRUN, VMSAVE, STGI) is the architecture
// package's entry code and consumes the page this file lays out.

/// Byte offsets inside the 4 KiB virtual machine control block.
public enum VMCB {
  public static let interceptCR = 0x000
  public static let interceptDR = 0x004
  public static let interceptExceptions = 0x008
  public static let intercept3 = 0x00c
  public static let intercept4 = 0x010
  public static let intercept5 = 0x014
  public static let pauseFilterThreshold = 0x03c
  public static let pauseFilterCount = 0x03e
  public static let ioPermissionMap = 0x040
  public static let msrPermissionMap = 0x048
  public static let tscOffset = 0x050
  public static let asid = 0x058
  public static let tlbControl = 0x05c
  public static let virtualInterrupt = 0x060
  public static let interruptShadow = 0x068
  public static let exitCode = 0x070
  public static let exitInfo1 = 0x078
  public static let exitInfo2 = 0x080
  public static let exitInterruptInfo = 0x088
  public static let nestedControl = 0x090
  public static let avicApicBar = 0x098
  public static let eventInjection = 0x0a8
  public static let nestedCR3 = 0x0b0
  public static let virtualization = 0x0b8
  public static let clean = 0x0c0
  public static let nextRip = 0x0c8
  public static let fetchedCount = 0x0d0
  public static let fetchedBytes = 0x0d1
  public static let avicBackingPage = 0x0e0
  public static let avicLogicalTable = 0x0f0
  public static let avicPhysicalTable = 0x0f8
  // State save area.
  public static let es = 0x400
  public static let cs = 0x410
  public static let ss = 0x420
  public static let ds = 0x430
  public static let fs = 0x440
  public static let gs = 0x450
  public static let gdtr = 0x460
  public static let ldtr = 0x470
  public static let idtr = 0x480
  public static let tr = 0x490
  public static let cpl = 0x4cb
  public static let efer = 0x4d0
  // The VMLOAD/VMSAVE area: the SYSCALL, SYSENTER and TLS-adjacent MSRs the
  // world switch itself does not transfer.
  public static let star = 0x4d8
  public static let lstar = 0x4e0
  public static let cstar = 0x4e8
  public static let sfmask = 0x4f0
  public static let kernelGsBase = 0x4f8
  public static let sysenterCs = 0x500
  public static let sysenterEsp = 0x508
  public static let sysenterEip = 0x510
  public static let cr4 = 0x548
  public static let cr3 = 0x550
  public static let cr0 = 0x558
  public static let dr7 = 0x560
  public static let dr6 = 0x568
  public static let rflags = 0x570
  public static let rip = 0x578
  public static let rsp = 0x5d8
  public static let rax = 0x5f8
  public static let cr2 = 0x640
  public static let pat = 0x668
  public static let size = 4096
}

/// SVM exit codes this kernel classifies.
public enum SVMExitCode {
  public static let exceptionBase: UInt64 = 0x40
  public static let intr: UInt64 = 0x60
  public static let nmi: UInt64 = 0x61
  public static let smi: UInt64 = 0x62
  public static let initSignal: UInt64 = 0x63
  public static let vintr: UInt64 = 0x64
  public static let cpuid: UInt64 = 0x72
  public static let pause: UInt64 = 0x77
  public static let hlt: UInt64 = 0x78
  public static let ioio: UInt64 = 0x7b
  public static let msr: UInt64 = 0x7c
  public static let shutdown: UInt64 = 0x7f
  public static let vmmcall: UInt64 = 0x81
  public static let xsetbv: UInt64 = 0x8d
  public static let nestedPageFault: UInt64 = 0x400
  public static let avicIncompleteIPI: UInt64 = 0x401
  public static let avicUnaccelerated: UInt64 = 0x402
  public static let invalid: UInt64 = UInt64.max
}

/// The control half of a VMCB, derived from kernel-read CPUID and MSR facts,
/// never from a VMM's claim.
public struct SVMControls {
  public let asidCount: UInt32
  public let nestedRoot: UInt64
  public let ioMap: UInt64
  public let msrMap: UInt64
  public let avic: Bool
  /// AMD's x2AVIC extension: hardware can use AVIC doorbell and backing-page
  /// operation while the guest APIC is in x2APIC mode. Plain AVIC does not
  /// imply it; an x2 guest on such a processor must run with AVIC deactivated.
  public let x2Avic: Bool
  public let tscScaling: Bool
  public let pauseFilter: Bool
  public let vmcbClean: Bool
  private let physicalBits: UInt64
  private let hostSavePA: UInt64
  private let vmcbPA: UInt64

  // CPUID Fn8000_000A EDX.
  static let np: UInt32 = 1 << 0
  static let nrips: UInt32 = 1 << 3
  static let tscRate: UInt32 = 1 << 4
  static let cleanBits: UInt32 = 1 << 5
  static let flushByAsid: UInt32 = 1 << 6
  static let decodeAssists: UInt32 = 1 << 7
  static let pauseFilterBit: UInt32 = 1 << 10
  static let avicBit: UInt32 = 1 << 13
  static let x2AvicBit: UInt32 = 1 << 18
  /// §5.1's x64 profile on AMD: nested paging and AVIC. Next-RIP save, flush
  /// by ASID and decode assists are what make exits exact without the kernel
  /// re-reading guest memory; without any of them SVM is not offered (§1.4.5).
  public static let requiredFeatures: UInt32 =
    np | nrips | flushByAsid | decodeAssists | avicBit

  /// `svm` is CPUID Fn8000_0001 ECX[2]; `vmCR` is MSR C001_0114 (bit 4,
  /// SVMDIS, means firmware locked SVM off); `asidCount` and `features` are
  /// CPUID Fn8000_000A EBX and EDX. The I/O permission map is three
  /// contiguous pages and the MSR permission map two; both are kernel-private.
  public init?(
    svm: Bool, vmCR: UInt64, asidCount: UInt32, features: UInt32, physicalBits: UInt64,
    hostSavePA: UInt64, vmcbPA: UInt64, nestedRoot: UInt64, ioMapPA: UInt64, msrMapPA: UInt64
  ) {
    guard svm, vmCR & (1 << 4) == 0,
      features & Self.requiredFeatures == Self.requiredFeatures
    else { return nil }
    self.init(
      checkedLayout: asidCount, features: features, physicalBits: physicalBits,
      hostSavePA: hostSavePA, vmcbPA: vmcbPA, nestedRoot: nestedRoot, ioMapPA: ioMapPA,
      msrMapPA: msrMapPA)
  }

  /// Region and ASID validation without the §5.1 feature admission. Internal:
  /// only the emulator world-switch diagnostic, compiled into this module,
  /// may run SVM on a CPU model lacking AVIC or decode assists.
  init?(
    checkedLayout asidCount: UInt32, features: UInt32, physicalBits: UInt64,
    hostSavePA: UInt64, vmcbPA: UInt64, nestedRoot: UInt64, ioMapPA: UInt64, msrMapPA: UInt64
  ) {
    guard features & Self.np != 0, asidCount >= 2,
      physicalBits >= 32 && physicalBits <= 52,
      (hostSavePA | vmcbPA | nestedRoot | ioMapPA | msrMapPA) & 4095 == 0,
      (hostSavePA | vmcbPA | nestedRoot | ioMapPA | msrMapPA) >> physicalBits == 0,
      Self.disjoint(
        [hostSavePA, vmcbPA, nestedRoot, ioMapPA, msrMapPA], [4096, 4096, 4096, 12288, 8192])
    else { return nil }
    self.asidCount = asidCount
    self.physicalBits = physicalBits
    self.hostSavePA = hostSavePA
    self.vmcbPA = vmcbPA
    self.nestedRoot = nestedRoot
    ioMap = ioMapPA
    msrMap = msrMapPA
    avic = features & Self.avicBit != 0
    x2Avic = features & Self.x2AvicBit != 0
    tscScaling = features & Self.tscRate != 0
    pauseFilter = features & Self.pauseFilterBit != 0
    vmcbClean = features & Self.cleanBits != 0
  }

  private static func disjoint(_ base: InlineArray<5, UInt64>, _ size: InlineArray<5, UInt64>)
    -> Bool
  {
    for i in 0..<5 {
      for j in (i + 1)..<5 where overlapsGuest(base[i], size[i], base[j], size[j]) {
        return false
      }
    }
    return true
  }

  /// Intercept vector 3: INTR, NMI, SMI, INIT, RDPMC, CPUID, INVD, HLT,
  /// IOIO_PROT, MSR_PROT, task switch, FERR_FREEZE and shutdown.
  public static let intercept3: UInt32 =
    0xf | (1 << 15) | (1 << 18) | (1 << 22) | (1 << 24) | (1 << 27) | (1 << 28) | (1 << 29)
    | (1 << 30) | (1 << 31)
  /// Intercept vector 4: VMRUN (architecturally mandatory), VMMCALL, VMLOAD,
  /// VMSAVE, STGI, CLGI, SKINIT, WBINVD, MONITOR, MWAIT, XSETBV and RDPRU.
  public static let intercept4: UInt32 = 0x7f | (1 << 9) | (1 << 10) | (1 << 11) | (1 << 13) | (1 << 14)
  /// #MC always reaches the host; the VMM's requested exceptions are added.
  public static let machineCheck: UInt32 = 1 << 18

  /// Write the control area of a zeroed VMCB. `exceptions` is the bitmap of
  /// guest exception vectors the VMM asked to see (§23.3). `avicBacking`,
  /// `avicLogical` and `avicPhysical` are ignored when the CPU has no AVIC.
  public func install(
    into vmcb: UnsafeMutableRawPointer, asid: UInt32, exceptions: UInt32, tscOffset: UInt64,
    avicBacking: UInt64, avicLogical: UInt64, avicPhysical: UInt64, avicMaxIndex: UInt32
  ) -> Bool {
    guard asid != 0, asid < asidCount else { return false }
    if avic {
      guard (avicBacking | avicLogical | avicPhysical) & 4095 == 0, avicBacking != 0,
        avicLogical != 0, avicPhysical != 0,
        (avicBacking | avicLogical | avicPhysical) >> physicalBits == 0,
        avicMaxIndex <= X64AvicTables.onePageMaximumPhysicalIndex
      else { return false }
      // AVIC pages are pinned machine memory in the same physical address
      // space as the host-save/control pages and permission maps. Alignment
      // alone does not make them private: an overlapping table would let
      // backing-page publication overwrite a doorbell table or let hardware
      // consume a permission map as APIC identifiers.
      let base: InlineArray<8, UInt64> = [
        hostSavePA, vmcbPA, nestedRoot, ioMap, msrMap,
        avicBacking, avicLogical, avicPhysical,
      ]
      let size: InlineArray<8, UInt64> = [
        4096, 4096, 4096, 12_288, 8192, 4096, 4096, 4096,
      ]
      for i in 0..<8 {
        for j in (i + 1)..<8 where overlapsGuest(base[i], size[i], base[j], size[j]) {
          return false
        }
      }
    }
    func put<T: FixedWidthInteger>(_ offset: Int, _ value: T) {
      vmcb.storeBytes(of: value, toByteOffset: offset, as: T.self)
    }
    put(VMCB.interceptCR, UInt32(0))
    put(VMCB.interceptDR, UInt32(0))
    put(VMCB.interceptExceptions, exceptions | Self.machineCheck)
    put(VMCB.intercept3, Self.intercept3)
    put(VMCB.intercept4, Self.intercept4)
    put(VMCB.intercept5, UInt32(0))
    if pauseFilter { put(VMCB.pauseFilterCount, UInt16(3000)) }
    put(VMCB.ioPermissionMap, ioMap)
    put(VMCB.msrPermissionMap, msrMap)
    put(VMCB.tscOffset, tscOffset)
    put(VMCB.asid, asid)
    put(VMCB.tlbControl, UInt8(0))
    // V_INTR_MASKING: guest RFLAGS.IF never masks host interrupts.
    put(VMCB.virtualInterrupt, UInt64(1 << 24) | (avic ? UInt64(1 << 31) : 0))
    put(VMCB.nestedControl, UInt64(1))
    put(VMCB.nestedCR3, nestedRoot)
    put(VMCB.virtualization, UInt64(0))
    put(VMCB.clean, UInt32(0))
    if avic {
      put(VMCB.avicApicBar, UInt64(0xfee0_0000))
      put(VMCB.avicBackingPage, avicBacking)
      put(VMCB.avicLogicalTable, avicLogical)
      put(VMCB.avicPhysicalTable, avicPhysical | UInt64(avicMaxIndex))
    }
    return true
  }
}

/// ASIDs tag guest TLB entries. One pool per physical CPU: a vCPU may keep
/// only the lease made by the same pool generation on the same CPU. Migration
/// or generation mismatch takes a fresh ASID, and when the pool wraps every
/// guest translation on this CPU is flushed at the next VMRUN (TLB_CONTROL
/// bit 0) so no ASID is ever reused with stale entries. The owner is part of
/// every lease because two per-CPU pools can otherwise choose the same numeric
/// ASID in the same generation and make migration look like reuse.
public struct SVMAsidPool {
  public private(set) var generation: UInt64 = 1
  private var next: UInt32 = 1
  /// True after pool wrap until one successful VMRUN on this CPU consumes the
  /// architectural all-ASID flush. Keeping the obligation in the pool, rather
  /// than only in one returned assignment, means a vCPU cannot lose it by
  /// being descheduled or migrated before its first entry.
  private var flushPending = false
  private let count: UInt32
  public let owner: UInt64

  public init?(count: UInt32, owner: UInt64) {
    guard count >= 2 else { return nil }
    self.count = count
    self.owner = owner
  }

  public struct Assignment: Equatable {
    public let asid: UInt32
    public let generation: UInt64
    /// Stable physical-CPU pool identity that made the lease.
    public let owner: UInt64
    /// TLB_CONTROL value for the next VMRUN.
    public let tlbControl: UInt8
  }

  /// Lease an ASID for a vCPU entering on this pool's CPU. Nil means the
  /// generation counter itself is exhausted; since equality is the freshness
  /// proof, it is never allowed to wrap.
  public mutating func assign(
    current: UInt32, currentGeneration: UInt64, currentOwner: UInt64
  ) -> Assignment? {
    if current != 0 && current < count && currentGeneration == generation && currentOwner == owner {
      return Assignment(
        asid: current, generation: generation, owner: owner,
        tlbControl: flushPending ? 1 : 0)
    }
    if next >= count {
      guard generation != UInt64.max else { return nil }
      generation += 1
      next = 1
      flushPending = true
    }
    let asid = next
    next += 1
    return Assignment(
      asid: asid, generation: generation, owner: owner,
      tlbControl: flushPending ? 1 : 0)
  }

  /// Record that one VMRUN on this CPU consumed the generation-wrap flush.
  /// The run path calls this only after processor entry succeeded; a failed
  /// VMRUN is terminal for its vCPU and cannot silently authorize reuse.
  public mutating func flushConsumed() { flushPending = false }
}

/// TSC offset and scaling (§23.4). The guest reads
/// `((host × ratio) >> fractionBits) + offset`, wrapping at 64 bits: SVM's
/// TSC_RATIO MSR is 8.32 fixed point, VMX's TSC multiplier 16.48.
public struct X64TscScaling: Equatable {
  public enum Encoding { case svm, vmx }
  public let ratio: UInt64
  public let fractionBits: UInt64
  public private(set) var offset: UInt64 = 0

  public init?(hostHz: UInt64, guestHz: UInt64, encoding: Encoding) {
    let fraction: UInt64 = encoding == .svm ? 32 : 48
    guard hostHz != 0, guestHz != 0 else { return nil }
    let high = guestHz >> (64 - fraction)
    guard high < hostHz else { return nil }
    let ratio = hostHz.dividingFullWidth((high, guestHz << fraction)).quotient
    // SVM reserves ratio bits 63...40; a zero ratio is invalid on both.
    guard ratio != 0, encoding == .vmx || ratio >> 40 == 0 else { return nil }
    self.ratio = ratio
    fractionBits = fraction
  }

  public var isIdentity: Bool { ratio == UInt64(1) << fractionBits }

  private func scaled(_ host: UInt64) -> UInt64 {
    let product = host.multipliedFullWidth(by: ratio)
    return (product.low >> fractionBits) | (product.high << (64 - fractionBits))
  }

  public func guestTsc(atHost host: UInt64) -> UInt64 { scaled(host) &+ offset }

  /// Guest WRMSR IA32_TSC, restore after migration: choose the offset so the
  /// guest reads `value` at host time `host`.
  public mutating func setGuestTsc(_ value: UInt64, atHost host: UInt64) {
    offset = value &- scaled(host)
  }

  /// The earliest host TSC at or after `now` at which the guest TSC has
  /// reached `deadline` (TSC-deadline timer arming). `nil` when the deadline
  /// is not representable as a host count.
  public func hostDeadline(forGuest deadline: UInt64, now: UInt64) -> UInt64? {
    let distance = deadline &- guestTsc(atHost: now)
    if distance == 0 || distance >> 63 != 0 { return now }
    let high = distance >> (64 - fractionBits)
    guard high < ratio else { return nil }
    let (quotient, remainder) = ratio.dividingFullWidth((high, distance << fractionBits))
    let (sum, overflow) = now.addingReportingOverflow(quotient)
    guard !overflow, remainder == 0 || sum != .max else { return nil }
    return sum + (remainder == 0 ? 0 : 1)
  }
}

/// AVIC physical APIC ID table entry (one per guest APIC ID). The host
/// physical APIC identifier field is twelve bits in both xAPIC and x2AVIC
/// operation; the guest mode bounds the table index a guest processor may
/// occupy, never the width of the host-processor identifier the doorbell
/// needs.
public struct SVMAvicPhysicalEntry: Equatable {
  public let raw: UInt64
  public init?(backingPage: UInt64, hostApicID: UInt32, running: Bool) {
    guard backingPage & 4095 == 0, backingPage >> 52 == 0, backingPage != 0,
      hostApicID <= 0xfff
    else { return nil }
    raw = UInt64(1) << 63 | (running ? UInt64(1) << 62 : 0) | backingPage | UInt64(hostApicID)
  }
  public var valid: Bool { raw >> 63 != 0 }
  public var running: Bool { raw & (1 << 62) != 0 }
  /// Scheduling a vCPU out clears IsRunning so senders take the incomplete-IPI
  /// exit and the kernel wakes the target instead of ringing a stale doorbell.
  public func descheduled() -> UInt64 { raw & ~(UInt64(1) << 62) }
}

public enum SVMAvicIPIFailure: Equatable {
  case invalidType, targetNotRunning, invalidTarget, invalidBackingPage
}

/// What the kernel does with one #VMEXIT.
public enum SVMExitDisposition {
  /// Report to the VMM (§23.3).
  case exit(ExitRecord)
  /// A physical interrupt, NMI, SMI or INIT arrived, or the virtual interrupt
  /// window opened: the host services it and re-enters.
  case hostEvent
  /// A nested page fault on a data access or instruction fetch. The
  /// qualification uses `X64MMIOAccess`'s normalized bits; the caller resolves
  /// it against the VM's extents (demand fault, write tracking) or decodes MMIO.
  case nestedFault(qualification: UInt64, address: UInt64)
  /// CPUID and XSETBV are answered from the VM's CPU feature set.
  case cpuid
  case xsetbv
  /// PAUSE-loop exit: a spinning vCPU yields (§23.7's spin hint, host side).
  case pauseLoop
  /// An MSR the kernel emulates (APIC, TSC, paravirtual clock).
  case kernelRegister(index: UInt32, write: Bool, value: UInt64)
  case avicIncompleteIPI(icr: UInt64, index: UInt32, failure: SVMAvicIPIFailure)
  case avicUnaccelerated(offset: UInt32, write: Bool, vector: UInt8)
  /// VMEXIT_INVALID or an exit this configuration cannot produce: the VMCB is
  /// quarantined and the vCPU never re-entered.
  case failed
}

/// Guest state the decoder needs beyond the VMCB exit fields.
public struct SVMExitState {
  public var code: UInt64
  public var info1: UInt64
  public var info2: UInt64
  public var rax: UInt64
  public var rcx: UInt64
  public var rdx: UInt64
  /// Linear address of the INS/OUTS memory operand, formed by the caller.
  public var stringAddress: UInt64
  public var interruptPending: Bool

  public init(
    code: UInt64, info1: UInt64, info2: UInt64, rax: UInt64 = 0, rcx: UInt64 = 0,
    rdx: UInt64 = 0, stringAddress: UInt64 = 0, interruptPending: Bool = false
  ) {
    self.code = code
    self.info1 = info1
    self.info2 = info2
    self.rax = rax
    self.rcx = rcx
    self.rdx = rdx
    self.stringAddress = stringAddress
    self.interruptPending = interruptPending
  }
}

private func plainExit(_ reason: GuestExit, address: UInt64 = 0, data: UInt64 = 0) -> ExitRecord {
  ExitRecord(reason: reason, address: address, width: 0, write: false, data: data, registerIndex: 0)
}

/// IOIO intercept: EXITINFO1 bit 0 is IN, bit 2 string, bit 3 REP, bits 4...6
/// the one-hot operand size, bits 7...9 the one-hot address size, bits 16...31
/// the port. SVM does not distinguish the immediate-port encoding.
public func svmPortIOExit(info1: UInt64, rax: UInt64, rcx: UInt64, memoryAddress: UInt64)
  -> ExitRecord?
{
  guard info1 >> 32 == 0, info1 & 2 == 0 else { return nil }
  let width: UInt8
  switch (info1 >> 4) & 7 {
  case 1: width = 1
  case 2: width = 2
  case 4: width = 4
  default: return nil
  }
  let addressSize = (info1 >> 7) & 7
  guard addressSize == 1 || addressSize == 2 || addressSize == 4 else { return nil }
  let input = info1 & 1 != 0
  let string = info1 & 4 != 0
  let repeated = info1 & 8 != 0
  let port = UInt16(truncatingIfNeeded: info1 >> 16)
  var count: UInt64 = 1
  if string && repeated {
    // The count register is truncated to the instruction's address size.
    count = addressSize == 4 ? rcx : (addressSize == 2 ? rcx & 0xffff_ffff : rcx & 0xffff)
    guard count != 0 else { return nil }
  }
  let data = !input && !string ? rax & ((UInt64(1) << (UInt64(width) * 8)) - 1) : 0
  let info = X64PortIOInfo(
    port: port, width: width, input: input, string: string, repeated: repeated,
    immediatePort: false, count: count, memoryAddress: string ? memoryAddress : 0, data: data)
  return ExitRecord(
    reason: .portIo, address: UInt64(port), width: UInt64(width), write: !input, data: data,
    registerIndex: 0, portIO: info)
}

/// Classify one #VMEXIT. `kernelHandles(msr, write)` names the MSRs the kernel
/// emulates; every other intercepted MSR access is a system-register exit.
public func svmExit(_ state: SVMExitState, kernelHandles: (UInt32, Bool) -> Bool)
  -> SVMExitDisposition
{
  let code = state.code
  switch code {
  case SVMExitCode.intr, SVMExitCode.nmi, SVMExitCode.smi, SVMExitCode.initSignal,
    SVMExitCode.vintr:
    return .hostEvent
  case SVMExitCode.cpuid: return .cpuid
  case SVMExitCode.xsetbv: return .xsetbv
  case SVMExitCode.pause: return .pauseLoop
  case SVMExitCode.hlt:
    return state.interruptPending ? .hostEvent : .exit(plainExit(.wait))
  case SVMExitCode.ioio:
    guard
      let record = svmPortIOExit(
        info1: state.info1, rax: state.rax, rcx: state.rcx, memoryAddress: state.stringAddress)
    else { return .failed }
    return .exit(record)
  case SVMExitCode.msr:
    guard state.info1 <= 1 else { return .failed }
    let write = state.info1 == 1
    let index = UInt32(truncatingIfNeeded: state.rcx)
    let value = write ? (state.rdx & 0xffff_ffff) << 32 | (state.rax & 0xffff_ffff) : 0
    if kernelHandles(index, write) {
      return .kernelRegister(index: index, write: write, value: value)
    }
    return .exit(
      ExitRecord(
        reason: .systemRegister, address: UInt64(index), width: 8, write: write, data: value,
        registerIndex: 0))
  case SVMExitCode.shutdown: return .exit(plainExit(.shutdown))
  case SVMExitCode.vmmcall:
    guard let record = svmHypercallExit(exitCode: code) else { return .failed }
    return .exit(record)
  case SVMExitCode.nestedPageFault:
    // EXITINFO1 is a page-fault error code: bit 1 write, bit 3 reserved-bit
    // violation, bit 4 instruction fetch; bits 32 and 33 mark a fault taken
    // while walking the guest's own page tables, which is never one access of
    // the faulting instruction's operand.
    let error = state.info1
    guard error & 8 == 0, error >> 34 == 0 else { return .failed }
    let fetch = error & 16 != 0
    let write = error & 2 != 0
    guard !(fetch && write) else { return .failed }
    var qualification: UInt64 = fetch ? 4 : (write ? 2 : 1)
    if error >> 32 == 0 { qualification |= 1 << 6 }
    return .nestedFault(qualification: qualification, address: state.info2)
  case SVMExitCode.avicIncompleteIPI:
    let failure: SVMAvicIPIFailure
    switch state.info2 >> 32 {
    case 0: failure = .invalidType
    case 1: failure = .targetNotRunning
    case 2: failure = .invalidTarget
    case 3: failure = .invalidBackingPage
    default: return .failed
    }
    return .avicIncompleteIPI(
      icr: state.info1, index: UInt32(truncatingIfNeeded: state.info2), failure: failure)
  case SVMExitCode.avicUnaccelerated:
    return .avicUnaccelerated(
      offset: UInt32(state.info1 & 0xff0), write: state.info1 >> 32 & 1 != 0,
      vector: UInt8(truncatingIfNeeded: state.info2))
  default:
    if code >= SVMExitCode.exceptionBase && code < SVMExitCode.exceptionBase + 32 {
      let vector = code - SVMExitCode.exceptionBase
      if vector == 18 { return .hostEvent }
      // #DB and #BP are debug events; any other vector is here only because
      // the VMM asked to see it. The error code travels as data; for #PF
      // EXITINFO2 is the faulting linear address. An exception has no target
      // register: wire word five names a register only for MMIO and
      // system-register accesses (HV-015), so it is zero here — the error
      // code must not become register authority for a VMM reading the fixed
      // record.
      if vector == 1 || vector == 3 { return .exit(plainExit(.debug, address: vector)) }
      return .exit(
        ExitRecord(
          reason: .exception, address: vector, width: 0, write: false,
          data: vector == 14 ? state.info2 : state.info1, registerIndex: 0))
    }
    return .failed
  }
}

/// The VMCB's decode-assist bytes as an `X64MMIOAccess` fetch source.
public func svmFetchedByte(_ vmcb: UnsafeRawPointer, _ offset: UInt64) -> UInt8? {
  let count = vmcb.load(fromByteOffset: VMCB.fetchedCount, as: UInt8.self) & 0xf
  guard offset < UInt64(count) else { return nil }
  return vmcb.load(fromByteOffset: VMCB.fetchedBytes + Int(offset), as: UInt8.self)
}

/// Owned with the VMCB by the CPU running it. VMEXIT_INVALID means the
/// consistency checks rejected guest state: the VMCB is never retried.
public struct SVMRunState: ~Copyable {
  private var failed = false
  public init() {}
  public mutating func run(enter: () -> Void, readCode: () -> UInt64) -> UInt64? {
    guard !failed else { return nil }
    enter()
    let code = readCode()
    if code == SVMExitCode.invalid {
      failed = true
      return nil
    }
    return code
  }
}
