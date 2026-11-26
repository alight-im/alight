import FuzzCore
import TarwinHV

/// Malformed-input harness for the two system-register/CSR exit decoders of
/// section 23.3. The syndromes, transformed instructions and fetch answers are
/// architectural input: nested virtualization and an unsound machine can hand
/// the kernel bit combinations real hardware never produces, and those must
/// remain refused instead of becoming register authority for a VMM.
///
/// Byte 0 selects AArch64 or RISC-V. Byte 1 selects interrupt state, the
/// harness's delegation policy and fetch faults. The following little-endian
/// words are the raw syndrome/trap state and the environment answers. The
/// oracle independently decodes the architectural formats and also predicts
/// exactly which policy, register and fetch callbacks the decoder may make.
public enum SystemExitFuzz: FuzzTarget {
  public static let name = "system-exit"
  public static let surface = "system-register-exit-decoding"
  public static let maximumInputBytes = 58
  public static let failureVocabulary = [
    "arm-exit-differs", "arm-malformed-esr-accepted", "arm-allow-query-wrong",
    "arm-gpr-query-wrong", "rv-exit-differs", "rv-fetch-query-wrong",
    "rv-allow-query-wrong",
  ]

  struct Snapshot: Equatable {
    var reason: String
    var address: UInt64
    var width: UInt64
    var write: Bool
    var data: UInt64
    var registerIndex: UInt64
    var hypercallKind: String?
    var hypercallImmediate: UInt64
    var hypercallAarch32: Bool
  }

  static func snapshot(_ record: ExitRecord?) -> Snapshot? {
    guard let record else { return nil }
    let reason: String
    switch record.reason {
    case .mmio: reason = "mmio"
    case .portIo: reason = "portIo"
    case .hypercall: reason = "hypercall"
    case .systemRegister: reason = "systemRegister"
    case .wait: reason = "wait"
    case .exception: reason = "exception"
    case .debug: reason = "debug"
    case .shutdown: reason = "shutdown"
    case .reset: reason = "reset"
    case .canceled: reason = "canceled"
    }
    let kind: String?
    switch record.hypercall?.kind {
    case .hvc: kind = "hvc"
    case .vmcall: kind = "vmcall"
    case .vmmcall: kind = "vmmcall"
    case .sbiEcall: kind = "sbiEcall"
    case nil: kind = nil
    }
    return Snapshot(
      reason: reason, address: record.address, width: record.width, write: record.write,
      data: record.data, registerIndex: record.registerIndex, hypercallKind: kind,
      hypercallImmediate: record.hypercall?.immediate ?? 0,
      hypercallAarch32: record.hypercall?.aarch32 ?? false)
  }

  static func hypercall(_ kind: String, immediate: UInt64, aarch32: Bool = false) -> Snapshot {
    Snapshot(
      reason: "hypercall", address: 0, width: 0, write: false, data: 0, registerIndex: 0,
      hypercallKind: kind, hypercallImmediate: immediate, hypercallAarch32: aarch32)
  }

  static func waitExit() -> Snapshot {
    Snapshot(
      reason: "wait", address: 0, width: 0, write: false, data: 0, registerIndex: 0,
      hypercallKind: nil, hypercallImmediate: 0, hypercallAarch32: false)
  }

  static func systemExit(selector: UInt64, write: Bool, data: UInt64, register: UInt64) -> Snapshot {
    Snapshot(
      reason: "systemRegister", address: selector, width: 8, write: write, data: data,
      registerIndex: register, hypercallKind: nil, hypercallImmediate: 0,
      hypercallAarch32: false)
  }

  static func input(_ mode: UInt8, _ control: UInt8, _ words: [UInt64]) -> [UInt8] {
    var writer = FuzzWriter()
    writer.u8(mode)
    writer.u8(control)
    for index in 0..<7 { writer.u64(index < words.count ? words[index] : 0) }
    return writer.bytes
  }

  static func csrInstruction(csr: UInt64, rd: UInt64, kind: UInt64, source: UInt64 = 0) -> UInt64 {
    ((csr & 0xfff) << 20) | ((source & 31) << 15) | ((kind & 7) << 12) | ((rd & 31) << 7) | 0x73
  }

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    let armBase = (UInt64(1) << 25) | (UInt64(0x18) << 26) | (UInt64(3) << 20) | (UInt64(4) << 14)
      | (UInt64(7) << 10) | (UInt64(5) << 1)
    // MSR from x9, MRS into x7, and MSR from XZR.
    out.append(input(0, 0, [armBase | (9 << 5), 0x1234, 0]))
    out.append(input(0, 0, [armBase | (7 << 5) | 1, 0x1234, 0]))
    out.append(input(0, 0, [armBase | (31 << 5), 0x1234, 0]))
    // Delegation refused, the instruction-length bit clear, reserved ISS bits
    // set, and a nonzero upper word of the syndrome.
    out.append(input(0, 2, [armBase | (9 << 5), 0x1234, 0]))
    out.append(input(0, 0, [(armBase & ~(UInt64(1) << 25)) | (9 << 5), 0x1234, 0]))
    out.append(input(0, 0, [armBase | (9 << 5) | (1 << 22), 0x1234, 0]))
    out.append(input(0, 0, [armBase | (9 << 5) | (UInt64(1) << 32), 0x1234, 0]))
    // WFI, WFI while an interrupt is pending, WFI with reserved syndrome
    // state, and WFE (not wait-for-interrupt).
    let wfi = (UInt64(1) << 25) | (UInt64(1) << 26)
    out.append(input(0, 0, [wfi, 0, 0]))
    out.append(input(0, 1, [wfi, 0, 0]))
    out.append(input(0, 0, [wfi | 4, 0, 0]))
    out.append(input(0, 0, [wfi | 1, 0, 0]))
    // HVC in its AArch64 and AArch32 syndrome classes, including an immediate.
    out.append(input(0, 0, [(UInt64(1) << 25) | (UInt64(0x16) << 26) | 0x9d31, 0, 0]))
    out.append(input(0, 0, [(UInt64(1) << 25) | (UInt64(0x12) << 26) | 0x42, 0, 0]))
    out.append(input(0, 0, [(UInt64(1) << 25) | (UInt64(0x16) << 26) | (UInt64(1) << 24), 0, 0]))

    let read = csrInstruction(csr: 0x180, rd: 16, kind: 2)
    // A valid CSR read supplied through htinst/stval, and the same instruction
    // fetched as two halfwords because no transformed instruction was written.
    out.append(input(1, 0, [22, 0x180, 0x8002, read, 0, 0, 0]))
    out.append(input(1, 0, [22, 0x180, 0x8002, 0, 0x2873, 0x1800, 0]))
    // Refused delegation, a pending interrupt only changing WFI, a missing
    // low or high fetch half, and one whose first half is not SYSTEM.
    out.append(input(1, 2, [22, 0x180, 0x8002, read, 0, 0, 0]))
    out.append(input(1, 0, [22, 0x180, 0x8002, 0, 0x2873, 0x1800, 0]))
    out.append(input(1, 16, [22, 0x180, 0x8002, 0, 0x2873, 0x1800, 0]))
    out.append(input(1, 32, [22, 0x180, 0x8002, 0, 0x2873, 0x1800, 0]))
    out.append(input(1, 0, [22, 0x180, 0x8002, 0, 0x2872, 0x1800, 0]))
    // WFI, RMW/write forms that must not be delegated, wrong trap state and
    // a VS-mode environment call.
    out.append(input(1, 0, [22, 0x180, 0x8002, 0x1050_0073, 0, 0, 0]))
    out.append(input(1, 1, [22, 0x180, 0x8002, 0x1050_0073, 0, 0, 0]))
    out.append(input(1, 0, [22, 0x180, 0x8002, csrInstruction(csr: 0x180, rd: 1, kind: 2, source: 1), 0, 0, 0]))
    out.append(input(1, 0, [22, 0x180, 0x8002, csrInstruction(csr: 0x180, rd: 1, kind: 1), 0, 0, 0]))
    out.append(input(1, 0, [22, 0x80, 0x8002, read, 0, 0, 0]))
    out.append(input(1, 0, [22, 0x180, 0x8003, read, 0, 0, 0]))
    out.append(input(1, 0, [10, 0, 1, 0, 0, 0, 0]))
    return out
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let mode = reader.u8() % 2
    let control = reader.u8()
    let words = (0..<7).map { _ in reader.u64() }
    if mode == 0 { return arm(control, words) }
    return rv(control, words)
  }

  // MARK: Shared harness environment

  /// The delegation answer is part of the input environment. Both sides use
  /// the same pure function; what is checked is whether the decoder asks the
  /// policy exactly once, with the exact selector and direction, and honors it.
  static func allowDecision(_ policy: UInt8, selector: UInt64, write: Bool) -> Bool {
    switch policy % 6 {
    case 0: return true
    case 1: return false
    case 2: return write
    case 3: return !write
    case 4: return selector & 1 == 0
    default: return selector < 0x1000
    }
  }

  static func gprValue(_ register: UInt64, salt: UInt64) -> UInt64 {
    salt ^ (register &* 0x9e37_79b9_7f4a_7c15) ^ (register << 17)
  }

  // MARK: AArch64 syndrome input

  struct ArmExpectation {
    var record: Snapshot?
    var allowQueries: [(UInt64, Bool)] = []
    var gprReads: [UInt64] = []
    var strictRefusal = false
  }

  static func armOracle(
    esr: UInt64, interruptPending: Bool, policy: UInt8, salt: UInt64
  ) -> ArmExpectation {
    var expected = ArmExpectation(record: nil)
    // HVC syndrome: EC 0x16 for AArch64 or 0x12 for AArch32, IL set,
    // bits 63...32 and 24...16 zero, immediate in bits 15...0.
    let hypercallClass = (esr >> 26) & 63 == 0x16 || (esr >> 26) & 63 == 0x12
    if hypercallClass {
      guard esr & (1 << 25) != 0, esr >> 32 == 0, esr & 0x01ff_0000 == 0 else {
        expected.strictRefusal = esr & (1 << 25) != 0
        return expected
      }
      let ec = (esr >> 26) & 63
      expected.record = hypercall("hvc", immediate: esr & 0xffff, aarch32: ec == 0x12)
      return expected
    }
    guard esr >> 32 == 0, esr & (1 << 25) != 0 else {
      expected.strictRefusal = esr >> 32 != 0
      return expected
    }
    let ec = (esr >> 26) & 63
    if ec == 1 {
      // WFI has a zero instruction-specific syndrome; WFE (bit 0) is a
      // different event and every other ISS bit is RES0.
      guard esr & 0x1ff_ffff == 0 else {
        expected.strictRefusal = true
        return expected
      }
      if !interruptPending { expected.record = waitExit() }
      return expected
    }
    guard ec == 0x18 else { return expected }
    // Bits 24...22 are RES0 in the MSR/MRS ISS. The rest is the architectural
    // op0:op1:CRn:CRm:op2 selector, Rt and direction.
    guard esr & 0x1c0_0000 == 0 else {
      expected.strictRefusal = true
      return expected
    }
    let selector =
      ((esr >> 20 & 3) << 14) | ((esr >> 14 & 7) << 11)
      | ((esr >> 10 & 15) << 7) | ((esr >> 1 & 15) << 3) | (esr >> 17 & 7)
    let register = esr >> 5 & 31
    let write = esr & 1 == 0
    let allowed = allowDecision(policy, selector: selector, write: write)
    expected.allowQueries.append((selector, write))
    guard allowed else { return expected }
    var data: UInt64 = 0
    if write && register != 31 {
      expected.gprReads.append(register)
      data = gprValue(register, salt: salt)
    }
    expected.record = systemExit(selector: selector, write: write, data: data, register: register)
    return expected
  }

  static func arm(_ control: UInt8, _ words: [UInt64]) -> FuzzEvaluation {
    let esr = words[0]
    let salt = words[1]
    let interruptPending = control & 1 != 0
    let policy = (control >> 1) & 7
    let oracle = armOracle(
      esr: esr, interruptPending: interruptPending, policy: policy, salt: salt)
    var allowQueries: [(UInt64, Bool)] = []
    var gprReads: [UInt64] = []
    let actual = armSystemExit(
      esr: esr, interruptPending: interruptPending,
      allow: { selector, write in
        allowQueries.append((selector, write))
        return allowDecision(policy, selector: selector, write: write)
      },
      readGPR: { register in
        gprReads.append(register)
        return gprValue(register, salt: salt)
      })
    let actualSnapshot = snapshot(actual)
    var result = FuzzEvaluation(outcome: actualSnapshot == nil ? "arm-refused" : "arm-\(actualSnapshot!.reason)")
    result.edge("arm:ec:\((esr >> 26) & 63):pending:\(interruptPending)")
    result.edge("arm:high:\(esr >> 32 == 0):policy:\(min(policy % 6, 5))")
    if actualSnapshot != oracle.record {
      if oracle.strictRefusal && actualSnapshot != nil {
        result.fail("arm-malformed-esr-accepted")
      } else {
        result.fail("arm-exit-differs")
      }
    }
    if !oracle.strictRefusal {
      result.require(sameQueries(allowQueries, oracle.allowQueries), "arm-allow-query-wrong")
      result.require(gprReads == oracle.gprReads, "arm-gpr-query-wrong")
    }
    return result
  }

  static func sameQueries(_ a: [(UInt64, Bool)], _ b: [(UInt64, Bool)]) -> Bool {
    guard a.count == b.count else { return false }
    for index in a.indices where a[index] != b[index] { return false }
    return true
  }

  // MARK: RISC-V virtual-instruction input

  struct RVExpectation {
    var record: Snapshot?
    var fetches: [UInt64] = []
    var allowQueries: [UInt64] = []
  }

  static func fetched(
    _ address: UInt64, pc: UInt64, low: UInt64, high: UInt64, control: UInt8, salt: UInt64
  ) -> UInt16? {
    if address == pc {
      guard control & 16 == 0 else { return nil }
      return UInt16(truncatingIfNeeded: low)
    }
    if address == pc &+ 2 {
      guard control & 32 == 0 else { return nil }
      return UInt16(truncatingIfNeeded: high)
    }
    guard control & 64 != 0 else { return nil }
    return UInt16(truncatingIfNeeded: address ^ salt)
  }

  static func rvOracle(
    cause: UInt64, hstatus: UInt64, pc: UInt64, stval: UInt64, interruptPending: Bool,
    policy: UInt8, low: UInt64, high: UInt64, control: UInt8, salt: UInt64
  ) -> RVExpectation {
    var expected = RVExpectation(record: nil)
    if cause == 10 {
      expected.record = hypercall("sbiEcall", immediate: 0)
      return expected
    }
    guard cause == 22, hstatus & 0x180 == 0x180, pc & 1 == 0, pc <= UInt64.max - 4 else {
      return expected
    }
    var instruction = stval
    if stval == 0 {
      expected.fetches.append(pc)
      guard let lo = fetched(pc, pc: pc, low: low, high: high, control: control, salt: salt),
        lo & 0x7f == 0x73
      else { return expected }
      expected.fetches.append(pc &+ 2)
      guard let hi = fetched(pc &+ 2, pc: pc, low: low, high: high, control: control, salt: salt)
      else { return expected }
      instruction = (UInt64(hi) << 16) | UInt64(lo)
    }
    if instruction == 0x1050_0073 {
      if !interruptPending { expected.record = waitExit() }
      return expected
    }
    let kind = instruction >> 12 & 7
    guard instruction >> 32 == 0, instruction & 0x7f == 0x73, instruction & 0xf8000 == 0,
      kind == 2 || kind == 3 || kind == 6 || kind == 7
    else { return expected }
    let selector = instruction >> 20
    let allowed = allowDecision(policy, selector: selector, write: false)
    expected.allowQueries.append(selector)
    guard allowed else { return expected }
    expected.record = systemExit(
      selector: selector, write: false, data: 0, register: instruction >> 7 & 31)
    return expected
  }

  static func rv(_ control: UInt8, _ words: [UInt64]) -> FuzzEvaluation {
    let cause = words[0]
    let hstatus = words[1]
    let pc = words[2]
    let stval = words[3]
    let low = words[4]
    let high = words[5]
    let salt = words[6]
    let interruptPending = control & 1 != 0
    let policy = (control >> 1) & 7
    let oracle = rvOracle(
      cause: cause, hstatus: hstatus, pc: pc, stval: stval, interruptPending: interruptPending,
      policy: policy, low: low, high: high, control: control, salt: salt)
    var fetches: [UInt64] = []
    var allowQueries: [UInt64] = []
    let actual = rvSystemExit(
      cause: cause, hstatus: hstatus, pc: pc, stval: stval, interruptPending: interruptPending,
      fetch: { address in
        fetches.append(address)
        return fetched(address, pc: pc, low: low, high: high, control: control, salt: salt)
      },
      allowRead: { selector in
        allowQueries.append(selector)
        return allowDecision(policy, selector: selector, write: false)
      })
    let actualSnapshot = snapshot(actual)
    var result = FuzzEvaluation(outcome: actualSnapshot == nil ? "rv-refused" : "rv-\(actualSnapshot!.reason)")
    let causeBucket = cause == 10 ? "hypercall" : cause == 22 ? "virtual-instruction" : "other"
    result.edge("rv:cause:\(causeBucket):stval:\(stval != 0):pending:\(interruptPending)")
    result.edge("rv:fetch-fault:\((control >> 4) & 3):policy:\(min(policy % 6, 5))")
    result.require(actualSnapshot == oracle.record, "rv-exit-differs")
    result.require(fetches == oracle.fetches, "rv-fetch-query-wrong")
    result.require(allowQueries == oracle.allowQueries, "rv-allow-query-wrong")
    return result
  }
}
