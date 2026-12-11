import TarwinSyscall

// §23.3 register sets 4, 5 and 6 on x64 (decision HV-028): with sets 0, 1
// and 3 they are the whole context of a stopped vCPU, which a VMM reads to
// snapshot or migrate a machine (§24.4) and writes to a vCPU that has not
// run to restore one. Other architectures refuse them.
//
// Set 4, 24 words, the extended state:
//    0 IA32_SYSENTER_CS    1 IA32_SYSENTER_ESP   2 IA32_SYSENTER_EIP
//    3 STAR                4 LSTAR               5 CSTAR
//    6 SFMASK              7 KERNEL_GS_BASE      8 IA32_PAT
//    9 TSC_AUX            10 XCR0               11 CR2
//   12...15 DR0...DR3     16 DR6                17 DR7
//   18 the guest's time-stamp counter
//   19 activity: bit 0 halted, bit 1 waiting for a startup message, bit 2
//      interrupts blocked by STI, bit 3 by MOV SS, bit 4 NMIs blocked
//   20 an event that was being delivered when the vCPU stopped: zero, or
//      the VMX interruption-information word (vector, type, error-code
//      flag, bit 31 valid) with the error code in the high half
//   21 the paravirtual clock's enable register, 22 steal time's
//   23 the counter value at which the paravirtual clock reads zero
// Set 5, 36 words, the in-kernel local APIC (`X64ApicState`).
// Set 6, 512 words, the vector state: the processor's standard-format
// XSAVE image (`X64VectorState`).
//
// As for set 3, whatever the processor would refuse when the state is
// loaded is refused at the call, so nothing a VMM wrote can fault the
// kernel in XRSTOR, WRMSR, a debug-register load or VM entry.
//
// The sets describe a vCPU that owes its last exit nothing: one whose `run`
// returned canceled (after `requestExit`), wait, an exception, shutdown or
// reset, or that has not run. While an instruction the VMM is emulating is
// still to be completed (`ExitCompletion.owed`) they are refused as busy,
// as they are while the vCPU runs.

extension GuestRegisterSet {
  public static let extended: UInt64 = 4
  public static let interruptController: UInt64 = 5
  public static let vector: UInt64 = 6
}

public enum X64ExtendedRegisters {
  public static let wordCount = 24
  public static let sysenterCs = 0, sysenterEsp = 1, sysenterEip = 2, star = 3, lstar = 4
  public static let cstar = 5, sfmask = 6, kernelGsBase = 7, pat = 8, tscAux = 9, xcr0 = 10
  public static let cr2 = 11, dr0 = 12, dr6 = 16, dr7 = 17, tsc = 18, activity = 19, event = 20
  public static let clock = 21, stealTime = 22, clockOrigin = 23

  public static let halted: UInt64 = 1, awaitingStartup: UInt64 = 2, blockedBySti: UInt64 = 4
  public static let blockedByMovSs: UInt64 = 8, nmiBlocked: UInt64 = 16

  /// The state after power-on or INIT; the counter and the clock's origin
  /// are the machine's and are left alone.
  public static func reset(into words: UnsafeMutableBufferPointer<UInt64>) {
    precondition(words.count == wordCount)
    for i in words.indices where i != tsc && i != clockOrigin { words[i] = 0 }
    words[pat] = 0x0007_0406_0007_0406
    words[xcr0] = 1
    words[dr6] = 0xffff_0ff0
    words[dr7] = 0x400
  }

  /// An event word VM entry accepts for delivery.
  static func validEvent(_ word: UInt64) -> Bool {
    if word == 0 { return true }
    let info = word & 0xffff_ffff, high = word >> 32
    let vector = info & 0xff, type = info >> 8 & 7, hasCode = info >> 11 & 1 != 0
    guard info >> 31 == 1, info & 0x7fff_f000 == 0 else { return false }
    switch type {
    case 0: return vector >= 16 && !hasCode && high == 0  // external interrupt
    case 2: return vector == 2 && !hasCode && high == 0  // NMI
    case 3:  // hardware exception
      guard vector < 32, vector != 2 else { return false }
      let carries = vector == 8 || (10...14).contains(vector) || vector == 17 || vector == 21
      return hasCode == carries && (hasCode ? high >> 16 == 0 : high == 0)
    // INT n, INT1, and INT3 or INTO: the high half is the instruction's
    // length.
    case 4: return !hasCode && (1...15).contains(high)
    case 5: return vector == 1 && !hasCode && (1...15).contains(high)
    case 6: return (vector == 3 || vector == 4) && !hasCode && (1...15).contains(high)
    default: return false
    }
  }

  /// True when the processor would accept an XCR0 value from a guest
  /// offered `components` (`X64GuestCpuid.extendedState`).
  public static func validExtendedControl(_ value: UInt64, components: UInt64) -> Bool {
    let avx512 = value & 0xe0
    return value & 1 != 0 && value & ~components == 0 && (value & 4 == 0 || value & 2 != 0)
      && (avx512 == 0 || (avx512 == 0xe0 && value & 4 != 0))
  }

  /// True when every word of `state` is one the kernel can load: `components`
  /// are the XCR0 bits the machine's guests may set, `rdtscp` whether
  /// TSC_AUX exists for them.
  public static func valid(
    _ state: UnsafeBufferPointer<UInt64>, physicalBits: UInt8, components: UInt64, rdtscp: Bool
  ) -> Bool {
    guard state.count == wordCount, physicalBits >= 32, physicalBits <= 52 else { return false }
    let canonical = X64SystemRegisters.canonical
    guard state[sysenterCs] >> 32 == 0, canonical(state[sysenterEsp]),
      canonical(state[sysenterEip]), canonical(state[lstar]), canonical(state[cstar]),
      state[sfmask] >> 32 == 0, canonical(state[kernelGsBase]),
      rdtscp ? state[tscAux] >> 32 == 0 : state[tscAux] == 0,
      state[xcr0] == 1 || validExtendedControl(state[xcr0], components: components)
    else { return false }
    // CR2 is the linear address of a page fault. Canonicality is enforced
    // before paging reaches the fault that publishes it, so a noncanonical
    // value is invented state rather than a processor image. Every legacy
    // 32-bit linear address is inside that canonical form.
    guard canonical(state[cr2]) else { return false }
    // Each PAT entry is a defined memory type.
    for entry in 0..<8 {
      let type = state[pat] >> UInt64(8 * entry) & 0xff
      guard type < 8, type != 2, type != 3 else { return false }
    }
    for index in 0..<4 { guard canonical(state[dr0 + index]) else { return false } }
    // DR6 and DR7: the upper halves and the always-clear bits are zero,
    // the always-set bits are set. DR7.GD (bit 13) is architectural
    // debug-register-access detection state and restores exactly; RTM (bit
    // 11) is outside Tarwin's admitted x64 feature closure, while bits 12,
    // 14 and 15 are reserved.
    guard state[dr6] >> 32 == 0, state[dr6] & 0x1000 == 0, state[dr6] & 0xffff_0ff0 == 0xffff_0ff0,
      state[dr7] >> 32 == 0, state[dr7] & 0xd800 == 0, state[dr7] & 0x400 != 0
    else { return false }
    let activity = state[self.activity]
    guard activity >> 5 == 0, activity & 3 != 3, activity & 12 != 12,
      // Nothing is being delivered to, or blocked on, a CPU that is not
      // executing.
      activity & 3 == 0 || (activity & 12 == 0 && state[event] == 0),
      validEvent(state[event])
    else { return false }
    guard
      state[clock] == 0
        || x64ParavirtualWrite(
          msr: ParavirtualABI.x64SystemTimeMSR, value: state[clock], physicalBits: physicalBits)
          != nil,
      state[stealTime] == 0
        || x64ParavirtualWrite(
          msr: ParavirtualABI.x64StealTimeMSR, value: state[stealTime],
          physicalBits: physicalBits) != nil
    else { return false }
    return true
  }
}

/// Register set 5: the in-kernel local APIC of one vCPU.
///
///    0 IA32_APIC_BASE      1 task priority       2 logical destination
///    3 destination format  4 spurious vector     5 error status, visible
///    6 error status, pending                     7 interrupt command
///    8 LVT timer   9 CMCI  10 thermal  11 performance  12 LINT0  13 LINT1
///   14 LVT error  15 divide configuration  16 initial count
///   17 current count      18 TSC deadline (zero: not armed)
///   19 bit 0: an NMI is pending
///   20...23 requested, 24...27 in service, 28...31 trigger mode: 256 bits
///   each, vector 0 in bit 0 of the first word
///   32...35 zero
public struct X64ApicState: Equatable, Sendable {
  public static let wordCount = 36
  public var words: InlineArray<36, UInt64>

  public init() { words = .init(repeating: 0) }

  public init?(_ buffer: UnsafeBufferPointer<UInt64>) {
    guard buffer.count == Self.wordCount else { return nil }
    words = .init(repeating: 0)
    for i in 0..<Self.wordCount { words[i] = buffer[i] }
  }

  public func copy(into buffer: UnsafeMutableBufferPointer<UInt64>) {
    precondition(buffer.count == Self.wordCount)
    for i in 0..<Self.wordCount { buffer[i] = words[i] }
  }

  public static func == (a: X64ApicState, b: X64ApicState) -> Bool {
    for i in 0..<wordCount where a.words[i] != b.words[i] { return false }
    return true
  }
}

/// Register set 6: the vector state, as the processor's standard-format
/// XSAVE image (512-byte legacy region, 64-byte header, then each
/// component at its CPUID offset). 4,096 bytes hold every component a
/// guest is offered (`X64GuestCpuid.extendedStateOffered`).
public enum X64VectorState {
  public static let wordCount = 512
  public static let byteCount = 4096
  /// Byte offset of MXCSR in the fixed legacy region.
  public static let mxcsr = 24
  /// The architectural reset MXCSR value: every exception masked, round to
  /// nearest and no flush/denormal control.
  public static let resetMXCSR: UInt32 = 0x1f80

  /// The image XRSTOR turns into the initial state of every component.
  /// XSTATE_BV is zero so component registers initialize architecturally;
  /// standard-form XRSTOR nevertheless consumes MXCSR from the legacy image,
  /// which therefore carries its reset value explicitly.
  public static func reset(into image: UnsafeMutableRawBufferPointer) {
    precondition(image.count == byteCount)
    image.initializeMemory(as: UInt8.self, repeating: 0)
    image.storeBytes(of: resetMXCSR, toByteOffset: mxcsr, as: UInt32.self)
  }

  /// The smallest CPUID-coherent standard-format area for `components`, or
  /// nil when the component closure is outside the guest contract. The fixed
  /// legacy/header region is 576 bytes; AVX upper halves, opmask state,
  /// ZMM_Hi256 and Hi16_ZMM occupy their architectural component sizes in
  /// addition. CPUID may enumerate padding that makes the true area larger,
  /// never smaller.
  public static func minimumAreaBytes(components: UInt64) -> Int? {
    guard components & ~UInt64(0xe7) == 0, components & 1 != 0,
      components & 4 == 0 || components & 2 != 0
    else { return nil }
    let avx512 = components & 0xe0
    guard avx512 == 0 || (avx512 == 0xe0 && components & 4 != 0) else { return nil }
    var bytes = 576
    if components & 4 != 0 { bytes += 256 }
    if components & 0x20 != 0 { bytes += 64 }
    if components & 0x40 != 0 { bytes += 512 }
    if components & 0x80 != 0 { bytes += 1024 }
    return bytes
  }

  /// True when XRSTOR, with XCR0 holding `components`, loads `image`
  /// without a fault and without reading past it: a standard-format header
  /// naming only those components, no reserved header byte set, and no
  /// reserved MXCSR bit (`mxcsrMask` is the processor's MXCSR_MASK).
  /// `areaBytes` is CPUID leaf 0xD's size for `components`; because XRSTOR
  /// consumes every component named by XCR0, that evidence must be large
  /// enough for those components rather than merely at least the fixed
  /// header. Migration input otherwise silently truncates vector state.
  public static func valid(
    _ image: UnsafeRawBufferPointer, components: UInt64, areaBytes: Int, mxcsrMask: UInt32
  ) -> Bool {
    guard image.count == byteCount,
      let minimumAreaBytes = minimumAreaBytes(components: components),
      areaBytes >= minimumAreaBytes, areaBytes <= byteCount
    else { return false }
    let present = image.loadUnaligned(fromByteOffset: 512, as: UInt64.self)
    guard present & ~components == 0,
      image.loadUnaligned(fromByteOffset: 520, as: UInt64.self) == 0
    else { return false }
    for offset in stride(from: 528, to: 576, by: 8) {
      guard image.loadUnaligned(fromByteOffset: offset, as: UInt64.self) == 0 else { return false }
    }
    // MXCSR is loaded whenever SSE or AVX state is enabled, whether or not
    // the image marks them present.
    if components & 6 != 0 {
      let mxcsr = image.loadUnaligned(fromByteOffset: 24, as: UInt32.self)
      guard mxcsr & ~mxcsrMask == 0 else { return false }
    }
    // Nothing the kernel did not name travels in the bytes past the area.
    // CPUID's area end is evidence, not an aligned structure boundary: check
    // every tail byte rather than sampling aligned words and hiding the first
    // few bytes of a nonzero tail between the end and the next word.
    for offset in areaBytes..<byteCount where image[offset] != 0 { return false }
    return true
  }

  /// Byte range of one architectural eight-byte vector lane in the
  /// standard-format XSAVE image. `components` is XCR0; the three offsets
  /// are CPUID leaf 0xD's offsets for the AVX upper-YMM, ZMM_Hi256 and
  /// Hi16_ZMM components respectively. The result is nil when the lane does
  /// not exist in the offered state or when the component evidence cannot
  /// name a naturally aligned fixed-size component inside the image.
  ///
  /// The split is architectural rather than a contiguous register array:
  /// lanes zero and one of ZMM0...15 are the legacy XMM state, lanes two
  /// and three are the upper-YMM component, lanes four through seven are
  /// ZMM_Hi256, and every lane of ZMM16...31 is in Hi16_ZMM. VMMs use this
  /// to move exact vector-load bytes without reimplementing XSAVE layout.
  public static func vectorLaneByteRange(
    register: UInt64, lane: UInt64, components: UInt64,
    upperYmmOffset: Int, zmmHi256Offset: Int, hi16ZmmOffset: Int
  ) -> Range<Int>? {
    guard register < 32, lane < 8 else { return nil }

    func componentBase(_ offset: Int, _ bytes: Int) -> Int? {
      // Dynamic standard-format components begin after the fixed 512-byte
      // legacy region and 64-byte header. Their CPUID offsets are naturally
      // aligned to the component size class Tarwin uses; in practice every
      // architectural xsave component here is 64-byte aligned.
      guard offset >= 576, offset & 63 == 0, offset <= byteCount - bytes else { return nil }
      return offset
    }

    func range(_ base: Int, _ byte: UInt64) -> Range<Int> {
      let start = base + Int(byte)
      return start..<(start + 8)
    }

    // Validate every enabled dynamic component this routine can place before
    // trusting any one of them. Offsets arrive from CPUID rather than from
    // the image itself; overlapping component evidence would otherwise make
    // independent lane writes corrupt each other.
    let upperYmm: Int?
    if components & 4 != 0 {
      guard let base = componentBase(upperYmmOffset, 256) else { return nil }
      upperYmm = base
    } else {
      upperYmm = nil
    }
    let zmmHi256: Int?
    if components & 0x40 != 0 {
      guard let base = componentBase(zmmHi256Offset, 512) else { return nil }
      zmmHi256 = base
    } else {
      zmmHi256 = nil
    }
    let hi16Zmm: Int?
    if components & 0x80 != 0 {
      guard let base = componentBase(hi16ZmmOffset, 1024) else { return nil }
      hi16Zmm = base
    } else {
      hi16Zmm = nil
    }
    func disjoint(_ first: Int, _ firstBytes: Int, _ second: Int, _ secondBytes: Int) -> Bool {
      first + firstBytes <= second || second + secondBytes <= first
    }
    if let upperYmm, let zmmHi256 {
      guard disjoint(upperYmm, 256, zmmHi256, 512) else { return nil }
    }
    if let upperYmm, let hi16Zmm {
      guard disjoint(upperYmm, 256, hi16Zmm, 1024) else { return nil }
    }
    if let zmmHi256, let hi16Zmm {
      guard disjoint(zmmHi256, 512, hi16Zmm, 1024) else { return nil }
    }

    if register < 16 {
      if lane < 2 {
        guard components & 2 != 0 else { return nil }
        return range(160 + Int(register) * 16, lane * 8)
      }
      if lane < 4 {
        guard let base = upperYmm else { return nil }
        return range(base + Int(register) * 16, (lane - 2) * 8)
      }
      guard let base = zmmHi256 else { return nil }
      return range(base + Int(register) * 32, (lane - 4) * 8)
    }

    guard let base = hi16Zmm else { return nil }
    return range(base + Int(register - 16) * 64, lane * 8)
  }
}
