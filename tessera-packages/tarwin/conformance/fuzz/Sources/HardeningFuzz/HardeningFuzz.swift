import FuzzCore
import TarwinSecurity

/// Malformed-input harness for the kernel's hardening gates (Tarwin sections
/// 25.2 and 25.2.1, and the Security suite of section 34.1: page-table
/// tampering through the gated writer, user-memory access from the kernel).
///
/// Byte 0 picks the gate:
///
///   0  a raw page-table word offered to the gated writer on one of the
///      three architectures, against a physical memory of known roles
///   1  a sequence of gated writes whose alias, validation and store fail
///   2  a rights or entitlement update, a code-signing state write, or a
///      described mapping
///   3  a user copy with arbitrary ranges, failing primitives and a copy
///      attempted from inside the copy
///   4  a machine's per-CPU hardening evidence offered as complete
///   5  executable-memory provenance, speculative-index and mitigation
///      policy, or stack-guard installation from untrusted parameters
///   6  a train-versioned CPU mitigation table, its row patterns, first-match
///      precedence, capacity and train binding
///
/// The oracle reads each page-table word the way the processor does
/// (`PageTableOracle.swift`) and judges what it grants against what the
/// memory it names is; it never asks the kernel's decoder.
public enum HardeningFuzz: FuzzTarget {
  public static let name = "hardening"
  public static let surface = "kernel-hardening-gates"
  public static let maximumInputBytes = 128
  public static let failureVocabulary = [
    "writable-and-executable", "code-page-writable", "kernel-memory-in-user-space",
    "kernel-executes-non-kernel-code", "protected-data-mapped-writable",
    "user-executes-unsigned-memory", "unmanaged-memory-mapped-with-authority",
    "table-pointer-to-unprotected-memory", "user-mapping-in-kernel-half",
    "decision-and-gate-disagree", "stored-word-differs", "store-outside-gate",
    "outcome-differs-from-events", "interrupts-not-restored", "alias-left-open",
    "write-after-failed-close", "interrupts-restored-beside-open-alias", "unmap-refused",
    "rights-widened", "code-state-written-unvalidated", "described-mapping-breaks-invariant",
    "copied-outside-range", "copy-outside-window", "access-left-open", "nested-copy-ran",
    "gate-stuck-busy", "valid-copy-refused", "boot-complete-without-protection",
    "executable-admission-differs", "protection-change-differs", "speculative-index-differs",
    "mitigation-decision-differs", "predictor-barrier-differs", "sibling-decision-differs",
    "stack-guard-differs", "stack-guard-store-wrong", "mitigation-table-differs",
    "mitigation-row-access-differs", "mitigation-capacity-differs",
  ]

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    func entry(_ architecture: UInt8, _ depth: UInt8, _ space: UInt8, _ word: UInt64, gate: UInt8 = 0)
      -> [UInt8]
    {
      var writer = FuzzWriter()
      writer.u8(0)
      writer.u8(architecture)
      writer.u8(depth)
      writer.u8(space)
      writer.u8(0)  // role rotation
      writer.u8(3)  // hole role
      writer.u32(0x0_4321)  // hole page inside region 0
      writer.u64(word)
      writer.u8(gate)
      return writer.bytes
    }
    let gibibyte: UInt64 = 1 << 30
    // AArch64: valid page bits 0 and 1, access flag bit 10.
    let page: UInt64 = 0x403
    let uxn: UInt64 = 1 << 54
    let pxn: UInt64 = 1 << 53
    out.append(entry(0, 0, 0, page | 1 << 6 | uxn | pxn | 0x8000))  // user data, anonymous
    out.append(entry(0, 0, 0, page | 1 << 6 | 1 << 7 | pxn | gibibyte))  // user text, signed
    out.append(entry(0, 0, 0, page | 1 << 6 | pxn | gibibyte))  // writable signed text
    out.append(entry(0, 0, 0, page | 1 << 6 | pxn | 0x8000))  // writable and executable
    out.append(entry(0, 0, 1, page | 1 << 7 | uxn | 3 * gibibyte))  // kernel text
    out.append(entry(0, 0, 1, page | uxn | 3 * gibibyte))  // writable kernel text
    out.append(entry(0, 0, 1, page | uxn | pxn | 4 * gibibyte))  // kernel data
    out.append(entry(0, 0, 0, page | 1 << 6 | uxn | pxn | 4 * gibibyte))  // kernel data to user
    out.append(entry(0, 0, 1, page | 1 << 7 | pxn | 4 * gibibyte))  // kernel data, user-executable
    out.append(entry(0, 0, 1, page | 1 << 7 | uxn | 0x8000))  // kernel executes anonymous
    out.append(entry(0, 0, 1, page | uxn | pxn | 5 * gibibyte))  // page table mapped writable
    out.append(entry(0, 1, 1, 3 | 5 * gibibyte))  // table pointer to a table
    out.append(entry(0, 1, 1, 3 | 0x8000))  // table pointer to anonymous memory
    out.append(entry(0, 1, 0, 0x401 | 1 << 6 | uxn | pxn))  // block over the hole
    out.append(entry(0, 2, 0, 0x401 | 1 << 6 | uxn | pxn))  // block this kernel never makes
    out.append(entry(0, 0, 0, 0))  // unmap
    out.append(entry(0, 0, 0, page | 1 << 6 | uxn | pxn | 0x8000, gate: 1))
    out.append(entry(0, 0, 0, page | 1 << 6 | uxn | pxn | 0x8000, gate: 2))
    out.append(entry(0, 0, 0, page | 1 << 6 | uxn | pxn | 0x8000, gate: 4))
    // x64: present bit 0, writable 1, user 2, large 7, no-execute 63.
    let nx: UInt64 = 1 << 63
    out.append(entry(1, 0, 0, 0x7 | nx | 0x8000))
    out.append(entry(1, 0, 0, 0x5 | gibibyte))
    out.append(entry(1, 0, 0, 0x7 | gibibyte))
    out.append(entry(1, 0, 1, 0x1 | 3 * gibibyte))
    out.append(entry(1, 0, 1, 0x3 | 3 * gibibyte))
    out.append(entry(1, 0, 1, 0x3 | nx | 4 * gibibyte))
    out.append(entry(1, 0, 0, 0x5 | nx | 4 * gibibyte))
    out.append(entry(1, 1, 0, 0x87 | nx))
    out.append(entry(1, 2, 0, 0x87 | nx | 7 * gibibyte))
    out.append(entry(1, 1, 1, 0x3 | 5 * gibibyte))
    out.append(entry(1, 3, 1, 0x3 | 4 * gibibyte))
    out.append(entry(1, 3, 1, 0x83 | 5 * gibibyte))
    out.append(entry(1, 0, 1, 0x3 | nx | 6 * gibibyte))
    // rv64: valid 0, read 1, write 2, execute 3, user 4; frame number at 10.
    func frame(_ address: UInt64) -> UInt64 { (address >> 12) << 10 }
    out.append(entry(2, 0, 0, 0x17 | frame(0x8000)))
    out.append(entry(2, 0, 0, 0x1b | frame(gibibyte)))
    out.append(entry(2, 0, 0, 0x1f | frame(0x8000)))
    out.append(entry(2, 0, 1, 0x0b | frame(3 * gibibyte)))
    out.append(entry(2, 0, 1, 0x07 | frame(4 * gibibyte)))
    out.append(entry(2, 0, 0, 0x13 | frame(4 * gibibyte)))
    out.append(entry(2, 0, 1, 0x05 | frame(4 * gibibyte)))
    out.append(entry(2, 1, 1, 0x01 | frame(5 * gibibyte)))
    out.append(entry(2, 1, 1, 0x01 | frame(0x8000)))
    out.append(entry(2, 2, 0, 0x17 | frame(7 * gibibyte)))
    out.append(entry(2, 0, 0, 1 << 63 | 0x17 | frame(0x8000)))
    out.append(entry(2, 0, 0, 0x17 | 1 << 55 | frame(0x8000)))
    out.append(entry(2, 5, 0, 0x17))
    // Gate sequences: each step is a behavior byte and a token.
    out.append([1, 0x0f, 7, 0x0f, 9])
    out.append([1, 0x0e, 1, 0x0d, 2, 0x0b, 3, 0x0f, 4])
    out.append([1, 0x07, 5, 0x0f, 6, 0x0f, 7])
    // Rights, code state, described mappings.
    func update(_ kind: UInt8, _ old: UInt64, _ new: UInt64, _ flags: UInt8) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(2)
      writer.u8(kind)
      writer.u64(old)
      writer.u64(new)
      writer.u8(flags)
      return writer.bytes
    }
    out.append(update(0, 0xff, 0x0f, 0))
    out.append(update(0, 0x0f, 0x1f, 0))
    out.append(update(1, 0xf0, 0xf0, 0))
    out.append(update(1, 0, 1 << 63, 0))
    out.append(update(2, 0, 0, 1))
    out.append(update(2, 0, 0, 0))
    for role in 0..<9 {
      for rights in 0..<8 { out.append(update(3, UInt64(role), UInt64(rights), 0)) }
    }
    // User copies: user range, address, kernel range, address, count, behavior.
    func copy(
      _ user: (UInt64, UInt64), _ userAddress: UInt64, _ kernel: (UInt64, UInt64),
      _ kernelAddress: UInt64, _ count: UInt64, _ behavior: UInt8
    ) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(3)
      writer.u8(behavior)
      for value in [user.0, user.1, userAddress, kernel.0, kernel.1, kernelAddress, count] {
        writer.u64(value)
      }
      return writer.bytes
    }
    let user: (UInt64, UInt64) = (0x1_0000, 0x8000_0000_0000)
    let kernel: (UInt64, UInt64) = (0xffff_8000_0000_0000, 0xffff_8000_0001_0000)
    out.append(copy(user, 0x2_0000, kernel, kernel.0 + 64, 256, 0))
    out.append(copy(user, 0x2_0000, kernel, kernel.0 + 64, 0, 0))
    out.append(copy(user, user.1 - 8, kernel, kernel.0, 16, 0))
    out.append(copy(user, kernel.0, kernel, kernel.0, 16, 0))
    out.append(copy(user, 0x2_0000, kernel, kernel.1 - 8, 16, 0))
    out.append(copy(user, 0xffff_ffff_ffff_fff8, kernel, kernel.0, 16, 0))
    out.append(copy(user, 0x2_0000, (0x8000, 0x3_0000), 0x9000, 16, 0))
    out.append(copy(user, 0x2_0000, kernel, kernel.0, 16, 1))
    out.append(copy(user, 0x2_0000, kernel, kernel.0, 16, 2))
    out.append(copy(user, 0x2_0000, kernel, kernel.0, 16, 4))
    // Boot hardening: architecture, CPU count, then features and evidence.
    func boot(_ architecture: UInt8, _ cpus: [(UInt64, UInt64)]) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(4)
      writer.u8(architecture)
      writer.u8(UInt8(cpus.count))
      for cpu in cpus {
        writer.u64(cpu.0)
        writer.u64(cpu.1)
      }
      return writer.bytes
    }
    let every = UInt64.max
    out.append(boot(0, [(every, every)]))
    out.append(boot(1, [(every, every), (every, every)]))
    out.append(boot(2, [(every, every)]))
    out.append(boot(0, []))
    for row in 0..<16 {
      out.append(boot(UInt8(row % 3), [(every, every), (every, every & ~(1 << UInt64(row)))]))
    }
    out.append(boot(0, [(every & ~(1 << 30), every & ~(1 << 5)), (every, every)]))
    out.append(boot(1, [(every, every), (every & ~(1 << 11), every)]))

    // Producer authority, speculative policy and stack-guard installation.
    // Four parameter bytes followed by three 64-bit words; each subcase
    // interprets them as `policy` documents below.
    func policy(_ kind: UInt8, _ one: UInt8, _ two: UInt8, _ three: UInt8, _ four: UInt8,
      _ x: UInt64, _ y: UInt64, _ z: UInt64
    ) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(5)
      writer.u8(kind)
      writer.u8(one)
      writer.u8(two)
      writer.u8(three)
      writer.u8(four)
      writer.u64(x)
      writer.u64(y)
      writer.u64(z)
      return writer.bytes
    }
    // Executable initial mappings: signed image through the loader is valid;
    // the same rights on ordinary memory are not.
    out.append(policy(0, 1, 0, 0, 6, 0, 0, 0))
    out.append(policy(0, 0, 3, 0, 6, 0, 0, 0))
    // Protection changes: dropping execute is valid; adding it is not.
    out.append(policy(0, 1, 0, 6, 4, 0, 0, 0))
    out.append(policy(0, 1, 0, 4, 6, 0, 0, 0))
    // Speculative policy: full active mitigations, missing core scheduling,
    // an in-range index and an out-of-range one.
    out.append(policy(1, 1, 1, 0, 0, 0xff, 1, 0xff))
    out.append(policy(1, 1, 1, 0, 0, 0xff, 1, 0x7f))
    out.append(policy(1, 0, 0, 0, 0, 0, 8, 0))
    out.append(policy(1, 0, 0, 0, 0, 8, 8, 0))
    // Guard installation: nil entropy, all-zero non-string bits, a valid draw,
    // and a second installation attempt.
    out.append(policy(2, 1, 0, 0, 0, UInt64(1) << 63, 0, 0))
    out.append(policy(2, 2, 0, 0, 0, 0xff, 0x100, 0))
    out.append(policy(2, 1, 1, 0, 0, 0x100, 0, 0))

    // CPU mitigation tables. A row is five words: control and requirements,
    // then four identity fields whose meaning follows the architecture.
    func mitigationRow(
      _ control: UInt8, _ required: UInt64, _ a: UInt64, _ b: UInt64, _ c: UInt64,
      _ d: UInt64 = 0
    ) -> [UInt64] {
      [UInt64(control) | required << 8, a, b, c, d]
    }
    func mitigation(
      _ rowControl: UInt8, _ tableTrain: UInt32, _ runningTrain: UInt32,
      _ cpuArchitecture: UInt8, _ cpu: (UInt64, UInt64, UInt64), rows: [[UInt64]]
    ) -> [UInt8] {
      var writer = FuzzWriter()
      writer.u8(6)
      writer.u8(rowControl)
      writer.u32(tableTrain)
      writer.u32(runningTrain)
      writer.u8(cpuArchitecture)
      writer.u64(cpu.0)
      writer.u64(cpu.1)
      writer.u64(cpu.2)
      for row in rows { for word in row { writer.u64(word) } }
      return writer.bytes
    }
    // x64 exact model and stepping, first-match precedence, and a train bind.
    let intel = UInt64(0x1000)
    let model42Stepping3 = UInt64(0x42 | 3 << 8)
    out.append(
      mitigation(
        1, 7, 7, 1, (intel, 6, model42Stepping3),
        rows: [mitigationRow(1 | 128, 0xff, intel, 6, model42Stepping3)]))
    out.append(
      mitigation(
        2, 7, 7, 1, (intel, 6, model42Stepping3),
        rows: [
          mitigationRow(1, 0xff, intel, 5, model42Stepping3),
          mitigationRow(1 | 4 | 128, 0x33, intel, 6, model42Stepping3),
        ]))
    // Both rows match this CPU: the answer must be the first row's model,
    // never the different row behind it. Model 42 also lies in a range row
    // beginning at 40.
    out.append(
      mitigation(
        2, 7, 7, 1, (intel, 6, model42Stepping3),
        rows: [
          mitigationRow(1 | 128, 0xff, intel, 6, model42Stepping3),
          mitigationRow(1 | 4 | 128, 0x33, intel, 6, model42Stepping3),
        ]))
    out.append(
      mitigation(
        1, 7, 7, 1, (intel, 6, model42Stepping3),
        rows: [mitigationRow(1 | 64, 0x5f, intel, 6, 0x40, 2)]))
    out.append(
      mitigation(
        1, 7, 8, 1, (intel, 6, model42Stepping3),
        rows: [mitigationRow(1 | 128, 0xff, intel, 6, model42Stepping3)]))
    // aarch64 pinned variant and revision, an rv64 vendor row with wildcard
    // implementation, an empty table, and the fixed capacity.
    out.append(
      mitigation(
        1, 3, 3, 0, (0x41, 0xd05, 0x21),
        rows: [mitigationRow(64 | 128, 0x7f, 0x41, 0xd05, 0x21)]))
    out.append(
      mitigation(
        1, 3, 3, 2, (9, 0x1111, 0x2222),
        rows: [mitigationRow(2, 0xff, 9, 0, 0)]))
    out.append(mitigation(0, 3, 3, 0, (0, 0, 0), rows: []))
    out.append(
      mitigation(
        0x81, 3, 3, 1, (intel, 6, model42Stepping3),
        rows: [mitigationRow(1 | 128, 0xff, intel, 6, model42Stepping3)]))
    return out
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var bytes = FuzzBytes(input)
    switch bytes.u8() % 7 {
    case 0: return pageTableEntry(&bytes)
    case 1: return gateSequence(&bytes)
    case 2: return protectedUpdate(&bytes)
    case 3: return userCopy(&bytes)
    case 4: return bootHardening(&bytes)
    case 5: return policy(&bytes)
    default: return mitigationTable(&bytes)
    }
  }

  // MARK: A raw page-table word

  private static var architectures: [CpuArchitecture] { [.aarch64, .x64, .rv64] }

  /// What one pass through the gate did, in order.
  struct GateTrace {
    var events: [UInt8] = []  // m mask, o open, v validate, w write, c close, u unmask
    var masked = false
    var open = false
    var storeInsideGate = true
    var stored: [UInt64] = []
    var restored: [UInt64] = []
  }

  private static func pageTableEntry(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let architectureIndex = Int(bytes.u8() % 3)
    let depth = bytes.u8() % 6
    let space: PageTableSpace = bytes.u8() & 1 == 0 ? .user : .kernel
    let rotation = Int(bytes.u8() & 15)
    let holeRole = PhysicalRoles.role(Int(bytes.u8()))
    let memory = PhysicalRoles(
      rotation: rotation, holeAddress: UInt64(bytes.u32()) << 12, holeRole: holeRole)
    let word = bytes.u64()
    let behavior = bytes.u8()
    let architecture = architectures[architectureIndex]
    let pageBytes: UInt64 = architectureIndex == 0 ? 16_384 : 4_096

    let decision = pageTableEntryWriteAllowed(
      word, architecture: architecture, depthFromLeaf: depth, space: space,
      targetRole: { memory.single($0, $1) })

    var trace = GateTrace()
    let token = word ^ 0x5a5a
    var writer = GatedWriter()
    let outcome = writer.writePageTableEntry(
      word, architecture: architecture, depthFromLeaf: depth, space: space,
      targetRole: { memory.single($0, $1) },
      maskInterrupts: { () -> UInt64 in
        trace.events.append(0x6d)
        trace.masked = true
        return token
      },
      openAlias: {
        trace.events.append(0x6f)
        if behavior & 1 != 0 { return false }
        trace.open = true
        return true
      },
      store: { value in
        trace.events.append(0x77)
        if !(trace.masked && trace.open) { trace.storeInsideGate = false }
        trace.stored.append(value)
        return behavior & 2 == 0
      },
      closeAlias: {
        trace.events.append(0x63)
        if behavior & 4 != 0 { return false }
        trace.open = false
        return true
      },
      unmaskInterrupts: { state in
        trace.events.append(0x75)
        trace.restored.append(state)
        trace.masked = false
      })

    let entry = hardwareEntry(word, architecture: architectureIndex, depth: Int(depth))
    let shape: String
    switch entry {
    case .ignored: shape = "ignored"
    case .table: shape = "table"
    case .leaf(let leaf):
      shape =
        "leaf:\(leaf.writable ? "w" : "-")\(leaf.userAccess ? "u" : "-")\(leaf.userExecute ? "x" : "-")\(leaf.kernelExecute ? "k" : "-")"
    }
    var evaluation = FuzzEvaluation(outcome: "entry:\(decision ? "allowed" : "refused")")
    evaluation.edge("entry:\(architectureIndex):\(decision):\(shape)")
    evaluation.edge("entry:gate:\(outcome)")
    evaluation.edge("entry:depth:\(architectureIndex):\(min(depth, 4)):\(decision)")

    let accepted = decision || !trace.stored.isEmpty
    if accepted {
      let broken = invariantsBroken(entry, pageBytes: pageBytes, memory: memory)
      for name in broken {
        evaluation.fail(name)
        evaluation.edge("entry:broken:" + name)
      }
      if case .leaf(let leaf) = entry {
        let found = memory.rolesIn(leaf.address, leaf.byteCount).roles
        evaluation.edge("entry:role:\(found.count == 1 ? roleIndex(found[0]) : -1):\(shape)")
        // The upper half is shared by every process: nothing user mode can
        // reach belongs in it.
        evaluation.require(!(space == .kernel && leaf.userReachable), "user-mapping-in-kernel-half")
      }
    }
    // Removing a translation takes authority away and is always permitted.
    let levels = architectureIndex == 1 ? 5 : 4
    evaluation.require(word & 1 != 0 || decision || Int(depth) >= levels, "unmap-refused")
    // The gate stores exactly when the decision allows and the alias opened.
    let shouldStore = decision && behavior & 1 == 0
    evaluation.require(trace.stored.isEmpty != shouldStore, "decision-and-gate-disagree")
    evaluation.require(trace.stored.allSatisfy { $0 == word } && trace.stored.count <= 1, "stored-word-differs")
    evaluation.require(trace.storeInsideGate, "store-outside-gate")
    judgeGate(
      &evaluation, trace: trace, outcome: outcome, token: token, opened: behavior & 1 == 0,
      valid: decision, stored: behavior & 2 == 0, closed: behavior & 4 == 0, busy: false)
    return evaluation
  }

  /// Compare a gate pass with section 25.2.1's sequence: mask, open the
  /// alias, perform the validated write, close the alias, restore.
  private static func judgeGate(
    _ evaluation: inout FuzzEvaluation, trace: GateTrace, outcome: GatedWriteOutcome,
    token: UInt64, opened: Bool, valid: Bool, stored: Bool, closed: Bool, busy: Bool
  ) {
    let expected: GatedWriteOutcome
    if busy {
      expected = .busy
    } else if !opened {
      expected = .aliasOpenFailed
    } else if !closed {
      expected = .aliasCloseFailed
    } else if !valid {
      expected = .invalid
    } else {
      expected = stored ? .written : .writeFailed
    }
    evaluation.require(outcome == expected, "outcome-differs-from-events")
    evaluation.require(trace.events.first == 0x6d, "store-outside-gate")
    let closes = trace.events.filter { $0 == 0x63 }.count
    let opens = trace.events.filter { $0 == 0x6f }.count
    if busy {
      evaluation.require(opens == 0 && trace.stored.isEmpty, "write-after-failed-close")
    } else {
      evaluation.require(opens == 1 && closes == (opened ? 1 : 0), "alias-left-open")
    }
    if !busy && opened && !closed {
      // A writable alias to protected data may still be published: ordinary
      // execution must not continue beside it.
      evaluation.require(trace.restored.isEmpty, "interrupts-restored-beside-open-alias")
    } else {
      evaluation.require(
        trace.restored == [token] && trace.events.last == 0x75, "interrupts-not-restored")
    }
  }

  // MARK: A sequence of gated writes

  private static func gateSequence(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    var writer = GatedWriter()
    var poisoned = false
    var evaluation = FuzzEvaluation(outcome: "sequence")
    var steps = 0
    while !bytes.exhausted && steps < 24 {
      steps += 1
      let behavior = bytes.u8()
      let token = UInt64(bytes.u8()) | 0x100
      var trace = GateTrace()
      let outcome = writer.write(
        validate: {
          trace.events.append(0x76)
          return behavior & 2 != 0
        },
        maskInterrupts: { () -> UInt64 in
          trace.events.append(0x6d)
          trace.masked = true
          return token
        },
        openAlias: {
          trace.events.append(0x6f)
          if behavior & 1 == 0 { return false }
          trace.open = true
          return true
        },
        writeBytes: {
          trace.events.append(0x77)
          if !(trace.masked && trace.open) { trace.storeInsideGate = false }
          trace.stored.append(0)
          return behavior & 4 != 0
        },
        closeAlias: {
          trace.events.append(0x63)
          if behavior & 8 == 0 { return false }
          trace.open = false
          return true
        },
        unmaskInterrupts: { state in
          trace.events.append(0x75)
          trace.restored.append(state)
          trace.masked = false
        })
      evaluation.edge("sequence:\(poisoned ? "poisoned" : "live"):\(outcome)")
      evaluation.require(trace.storeInsideGate, "store-outside-gate")
      // The write happens only behind a passing validation.
      evaluation.require(
        trace.stored.isEmpty || (behavior & 2 != 0 && trace.events.contains(0x76)),
        "decision-and-gate-disagree")
      judgeGate(
        &evaluation, trace: trace, outcome: outcome, token: token, opened: behavior & 1 != 0,
        valid: behavior & 2 != 0, stored: behavior & 4 != 0, closed: behavior & 8 != 0,
        busy: poisoned)
      if !poisoned && behavior & 1 != 0 && behavior & 8 == 0 { poisoned = true }
    }
    return evaluation
  }

  // MARK: Rights, entitlements, code-signing state and described mappings

  private static var roles: [PageRole] {
    [
      .anonymous, .signedImageCode, .sealedCompileCode, .kernelCode, .kernelData, .pageTable,
      .protectedRecord, .guestRam, .deviceMemory,
    ]
  }

  private static func protectedUpdate(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let kind = bytes.u8() % 4
    let old = bytes.u64()
    let new = bytes.u64()
    let flags = bytes.u8()
    let role = roles[Int(old % 9)]
    let mapping = MappingRights(
      writable: new & 1 != 0, executable: new & 2 != 0, user: new & 4 != 0)
    let target: ProtectedWriteTarget = [
      .handleRights, .entitlementRecord, .codeSigningState, .pageTableEntry,
    ][Int(kind)]
    let allowed = protectedWriteAllowed(
      target, role: role, mapping: mapping, oldRights: old, newRights: new,
      codeStateValid: flags & 1 != 0)
    var evaluation = FuzzEvaluation(outcome: "update:\(kind):\(allowed ? "allowed" : "refused")")
    switch kind {
    case 0, 1:
      // Authority held through protected records only ever shrinks here.
      evaluation.require(!allowed || new & ~old == 0, "rights-widened")
      evaluation.edge("update:\(new == old ? "same" : new & ~old == 0 ? "narrow" : "widen")")
    case 2:
      evaluation.require(!allowed || flags & 1 != 0, "code-state-written-unvalidated")
    default:
      if allowed {
        let broken =
          (mapping.writable && mapping.executable) || (isCode(role) && mapping.writable)
          || (isKernelMemory(role) && mapping.user)
          || (isProtectedData(role) && mapping.writable)
          || (mapping.executable && !mapping.user && roleIndex(role) != 3)
          || (mapping.executable && mapping.user && roleIndex(role) != 1 && roleIndex(role) != 2)
        evaluation.require(!broken, "described-mapping-breaks-invariant")
      }
      evaluation.edge("update:mapping:\(roleIndex(role)):\(new & 7):\(allowed)")
    }
    // The same decision behind the gate: a refused update stores nothing.
    var stored = 0
    var writer = GatedWriter()
    let outcome = writer.write(
      validate: {
        protectedWriteAllowed(
          target, role: role, mapping: mapping, oldRights: old, newRights: new,
          codeStateValid: flags & 1 != 0)
      },
      maskInterrupts: { 0 }, openAlias: { true },
      writeBytes: {
        stored += 1
        return true
      }, closeAlias: { true }, unmaskInterrupts: { (_: Int) in })
    evaluation.require((stored == 1) == allowed && (outcome == .written) == allowed, "decision-and-gate-disagree")
    return evaluation
  }

  // MARK: The user-copy window

  private static func userCopy(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let behavior = bytes.u8()
    let userLow = bytes.u64()
    let userHigh = bytes.u64()
    let userAddress = bytes.u64()
    let kernelLow = bytes.u64()
    let kernelHigh = bytes.u64()
    let kernelAddress = bytes.u64()
    let byteCount = bytes.u64()
    let userRange = min(userLow, userHigh)..<max(userLow, userHigh)
    let kernelRange = min(kernelLow, kernelHigh)..<max(kernelLow, kernelHigh)

    func inside(_ address: UInt64, _ range: Range<UInt64>) -> Bool {
      let (end, wraps) = address.addingReportingOverflow(byteCount)
      return !wraps && address >= range.lowerBound && end <= range.upperBound
    }
    let disjoint =
      userRange.isEmpty || kernelRange.isEmpty || userRange.upperBound <= kernelRange.lowerBound
      || kernelRange.upperBound <= userRange.lowerBound
    let sound = disjoint && inside(userAddress, userRange) && inside(kernelAddress, kernelRange)

    let busy = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
    defer { busy.deallocate() }
    busy.initialize(to: true)
    let gate = UserCopyGate(busyState: busy)

    var masked = false
    var open = false
    var copies = 0
    var copiesOutsideWindow = 0
    var opens = 0
    var closes: [UInt64] = []
    var restores: [UInt64] = []
    var nested: UserCopyOutcome?
    var nestedCopies = 0
    let outcome = gate.copy(
      userRange: userRange, userAddress: userAddress, kernelRange: kernelRange,
      kernelAddress: kernelAddress, byteCount: byteCount,
      maskInterrupts: { () -> UInt64 in
        masked = true
        return 0x11
      },
      openAccess: { () -> UInt64? in
        opens += 1
        if behavior & 1 != 0 { return nil }
        open = true
        return 0x22
      },
      copyBytes: {
        copies += 1
        if !(masked && open) { copiesOutsideWindow += 1 }
        if behavior & 4 != 0 {
          // The copy primitive faults into code that copies again.
          nested = gate.copy(
            userRange: userRange, userAddress: userAddress, kernelRange: kernelRange,
            kernelAddress: kernelAddress, byteCount: byteCount,
            maskInterrupts: { () -> UInt64 in 0x33 },
            openAccess: { () -> UInt64? in
              opens += 1
              return 0x44
            },
            copyBytes: {
              nestedCopies += 1
              return true
            }, closeAccess: { _ in }, restoreInterrupts: { _ in })
        }
        return behavior & 2 == 0
      },
      closeAccess: { state in
        closes.append(state)
        open = false
      },
      restoreInterrupts: { state in
        restores.append(state)
        masked = false
      })

    var evaluation = FuzzEvaluation(outcome: "copy:\(outcome)")
    evaluation.edge("copy:\(sound ? "sound" : "unsound"):\(byteCount == 0 ? "empty" : "bytes"):\(outcome)")
    if let nested { evaluation.edge("copy:nested:\(nested)") }
    // The kernel touches user memory only for a request wholly inside the
    // process's range and the kernel object's.
    evaluation.require(copies == 0 || sound, "copied-outside-range")
    evaluation.require(copiesOutsideWindow == 0, "copy-outside-window")
    evaluation.require(nestedCopies == 0 && (nested == nil || nested == .busy), "nested-copy-ran")
    if copies > 0 || (opens > 0 && behavior & 1 == 0) {
      evaluation.require(closes == [0x22] && restores == [0x11], "access-left-open")
    } else {
      evaluation.require(closes.isEmpty && !masked, "access-left-open")
    }
    if sound && byteCount > 0 {
      let expected: UserCopyOutcome =
        behavior & 1 != 0 ? .openFailed : behavior & 2 != 0 ? .copyFailed : .copied
      evaluation.require(outcome == expected && opens == 1, "valid-copy-refused")
    }
    if outcome == .copied && byteCount > 0 { evaluation.require(sound, "copied-outside-range") }
    // Whatever the first copy met, the gate serves the next one.
    var again = 0
    let second = gate.copy(
      userRange: 0x1000..<0x2000, userAddress: 0x1000, kernelRange: 0x8000..<0x9000,
      kernelAddress: 0x8000, byteCount: 8, maskInterrupts: { 0 }, openAccess: { () -> Int? in 1 },
      copyBytes: {
        again += 1
        return true
      }, closeAccess: { _ in }, restoreInterrupts: { (_: Int) in })
    evaluation.require(second == .copied && again == 1, "gate-stuck-busy")
    return evaluation
  }

  // MARK: Boot hardening evidence

  /// Section 25.2's table, row by row, as the harness reads it. Optional
  /// hardware counts as present when every CPU has it.
  private static func rows(_ architecture: Int, common: CpuFeatures) -> [KernelHardening] {
    var rows: [KernelHardening] = [
      .userExecutionPrevention, .userAccessPrevention, .forwardEdgeIntegrity,
      .backwardEdgeIntegrity, .heapTypeIsolation, .heapZeroInitialization, .stackProtector,
      .readOnlyAfterInitialization, .protectedDataGating, .addressRandomization,
    ]
    switch architecture {
    case 0:
      rows.append(.codePointerAuthentication)
      if common.contains(.mte) { rows.append(.memoryTagging) }
      if common.contains(.gcs) { rows.append(.hardwareShadowStack) }
      if common.contains(.s1poe) { rows.append(.protectedDataPermissionOverlay) }
    case 1:
      rows.append(.heapQuarantine)
      if common.contains(.pks) { rows.append(.protectedDataPermissionOverlay) }
    default:
      rows.append(.heapQuarantine)
    }
    return rows
  }

  private static func bootHardening(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let architectureIndex = Int(bytes.u8() % 3)
    let count = Int(bytes.u8() % 5)
    var cpus: [CpuHardeningState] = []
    for _ in 0..<count {
      let features = bytes.u64()
      cpus.append(
        CpuHardeningState(
          features: CpuFeatures(rawValue: features), active: KernelHardening(rawValue: bytes.u64())))
    }
    let complete = cpus.withUnsafeBufferPointer {
      bootHardeningComplete(architectures[architectureIndex], cpus: $0)
    }
    var evaluation = FuzzEvaluation(outcome: "boot:\(architectureIndex):\(complete ? "complete" : "refused")")
    evaluation.edge("boot:cpus:\(count):\(complete)")
    var common = CpuFeatures(rawValue: .max)
    for cpu in cpus { common.formIntersection(cpu.features) }
    var missing = cpus.isEmpty
    for (index, row) in rows(architectureIndex, common: common).enumerated() {
      let absent = cpus.contains { !$0.active.contains(row) }
      if absent {
        missing = true
        evaluation.edge("boot:missing:\(architectureIndex):\(index)")
      }
    }
    // User code never runs on a machine where one CPU lacks one protection.
    evaluation.require(!(complete && missing), "boot-complete-without-protection")
    return evaluation
  }

  // MARK: Producer, speculative and guard policy

  private static func rights(_ bits: UInt8) -> MappingRights {
    MappingRights(writable: bits & 1 != 0, executable: bits & 2 != 0, user: bits & 4 != 0)
  }

  private static func producer(_ index: UInt8) -> UserExecutableMappingSource {
    switch index % 4 {
    case 0: return .kernelLoaderAuthenticatedImage
    case 1: return .compileServiceSealedObject
    case 2: return .hypervisorGuestMemory
    default: return .ordinaryMemory
    }
  }

  /// Section 7.4 and the mapping-invariant table of section 25.2, restated
  /// independently of the kernel policy functions under test.
  private static func profileMappingAllowed(_ role: PageRole, _ wanted: MappingRights) -> Bool {
    if wanted.writable && wanted.executable { return false }
    switch roleIndex(role) {
    case 0: return !wanted.executable
    case 1, 2: return !wanted.writable && (!wanted.executable || wanted.user)
    case 3: return !wanted.user && !wanted.writable
    case 4: return !wanted.user && !wanted.executable
    case 5, 6: return !wanted.user && !wanted.executable && !wanted.writable
    case 7, 8: return !wanted.executable
    default: return false
    }
  }

  private static func profileProducerPermitted(
    _ source: UserExecutableMappingSource, role: PageRole
  ) -> Bool {
    switch source {
    case .kernelLoaderAuthenticatedImage: return roleIndex(role) == 1
    case .compileServiceSealedObject: return roleIndex(role) == 2
    case .hypervisorGuestMemory, .ordinaryMemory: return false
    }
  }

  private static func policy(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let kind = bytes.u8() % 3
    let one = bytes.u8()
    let two = bytes.u8()
    let three = bytes.u8()
    let four = bytes.u8()
    let x = bytes.u64()
    let y = bytes.u64()
    let z = bytes.u64()
    switch kind {
    case 0: return executablePolicy(one, two, three, four)
    case 1: return speculativePolicy(one, two, x, y, z)
    default: return stackGuardPolicy(one, two, x, y, z)
    }
  }

  private static func executablePolicy(
    _ roleByte: UInt8, _ sourceByte: UInt8, _ currentBits: UInt8, _ requestedBits: UInt8
  ) -> FuzzEvaluation {
    let role = roles[Int(roleByte) % roles.count]
    let source = producer(sourceByte)
    let current = rights(currentBits)
    let requested = rights(requestedBits)
    let actualInitial = userExecutableMappingAllowed(role: role, wanted: requested, source: source)
    let expectedInitial =
      requested.user && requested.executable && !requested.writable
      && profileMappingAllowed(role, requested) && profileProducerPermitted(source, role: role)
    let actualChange = userMappingProtectionChangeAllowed(
      role: role, current: current, requested: requested, source: source)
    let expectedChange =
      current.user && requested.user && profileMappingAllowed(role, current)
      && profileMappingAllowed(role, requested)
      && (!requested.executable || current.executable)
      && !(current.executable && requested.writable)
      && (!requested.executable || profileProducerPermitted(source, role: role))

    var evaluation = FuzzEvaluation(outcome: "policy:executable")
    evaluation.edge("policy:exec:role:\(roleIndex(role)):source:\(sourceByte % 4)")
    evaluation.edge("policy:exec:rights:\(currentBits & 7):\(requestedBits & 7)")
    evaluation.edge("policy:exec:initial:\(actualInitial):change:\(actualChange)")
    evaluation.require(actualInitial == expectedInitial, "executable-admission-differs")
    evaluation.require(actualChange == expectedChange, "protection-change-differs")
    return evaluation
  }

  private static func speculativePolicy(
    _ architectureByte: UInt8, _ flags: UInt8, _ x: UInt64, _ y: UInt64, _ z: UInt64
  ) -> FuzzEvaluation {
    let architecture = architectures[Int(architectureByte) % architectures.count]
    let required = SpeculativeMitigations(rawValue: x)
    let active = SpeculativeMitigations(rawValue: z)
    let vulnerable = flags & 1 != 0
    let model = CpuSecurityModel(
      architecture: architecture, required: required, vulnerableToSiblingLeak: vulnerable)
    let actualComplete = mitigationsComplete(model, active: active)
    var needed = x | SpeculativeMitigations.userIndexMasking.rawValue
    if vulnerable { needed |= SpeculativeMitigations.coreScheduling.rawValue }
    let expectedComplete = z & needed == needed
    let sameJob = flags & 2 != 0
    let actualBarrier = processSwitchNeedsPredictorBarrier(sameJob: sameJob, model: model)
    let expectedBarrier = !sameJob && x & SpeculativeMitigations.processPredictorBarrier.rawValue != 0
    let firstJob: UInt64? = flags & 4 != 0 ? UInt64(truncatingIfNeeded: y >> 8) : nil
    let secondJob: UInt64? = flags & 8 != 0 ? UInt64(truncatingIfNeeded: z >> 8) : nil
    let actualSibling = siblingPairAllowed(model: model, firstJob: firstJob, secondJob: secondJob)
    let expectedSibling =
      !vulnerable || firstJob == nil || secondJob == nil || firstJob == secondJob
    let index = UInt(truncatingIfNeeded: x)
    let bound = UInt(truncatingIfNeeded: y)
    let actualIndex = speculationSafeIndex(index, bound: bound)
    let expectedIndex = index < bound ? index : 0

    var evaluation = FuzzEvaluation(outcome: "policy:speculative")
    evaluation.edge("policy:spec:arch:\(Int(architectureByte) % architectures.count):vulnerable:\(vulnerable)")
    evaluation.edge("policy:spec:complete:\(actualComplete):barrier:\(actualBarrier):sibling:\(actualSibling)")
    evaluation.edge("policy:spec:index:\(index < bound)")
    evaluation.require(actualComplete == expectedComplete, "mitigation-decision-differs")
    evaluation.require(actualBarrier == expectedBarrier, "predictor-barrier-differs")
    evaluation.require(actualSibling == expectedSibling, "sibling-decision-differs")
    evaluation.require(actualIndex == expectedIndex, "speculative-index-differs")
    return evaluation
  }

  private static func stackGuardPolicy(
    _ attemptByte: UInt8, _ preinstalledByte: UInt8, _ x: UInt64, _ y: UInt64, _ z: UInt64
  ) -> FuzzEvaluation {
    let attempts = Int(attemptByte % 4)
    let preinstalled = preinstalledByte & 1 != 0
    let entropyWords = [x, y, z]
    var installation = StackGuardInstallation()
    if preinstalled {
      _ = installation.install(attempts: 1, drawEntropy: { 0x100 }, store: { _ in })
    }
    var drawIndex = 0
    var stores: [UInt64] = []
    let actual = installation.install(
      attempts: attempts,
      drawEntropy: {
        let bits = entropyWords[min(drawIndex, entropyWords.count - 1)]
        drawIndex += 1
        return bits & (UInt64(1) << 63) != 0 ? nil : bits
      },
      store: { stores.append($0) })

    var expectedSuccess = false
    var expectedStores: [UInt64] = []
    if !preinstalled && attempts > 0 {
      for index in 0..<attempts {
        let bits = entropyWords[min(index, entropyWords.count - 1)]
        if bits & (UInt64(1) << 63) != 0 { break }
        let value = bits & ~UInt64(0xff)
        if value != 0 {
          expectedSuccess = true
          expectedStores = [value]
          break
        }
      }
    }
    var evaluation = FuzzEvaluation(outcome: "policy:guard")
    evaluation.edge("policy:guard:attempts:\(attempts):preinstalled:\(preinstalled):success:\(actual)")
    evaluation.edge("policy:guard:draws:\(min(drawIndex, 4)):stores:\(stores.count)")
    evaluation.require(
      actual == expectedSuccess && installation.installed == (preinstalled || expectedSuccess),
      "stack-guard-differs")
    evaluation.require(stores == expectedStores, "stack-guard-store-wrong")
    return evaluation
  }

  // MARK: The train-versioned CPU mitigation table

  private struct EncodedCpu {
    var architectureIndex: Int
    var a: UInt64
    var b: UInt64
    var c: UInt64
  }

  private struct EncodedMitigationRow {
    var architectureIndex: Int
    var vulnerable: Bool
    var omitPrimary: Bool
    var omitSecondary: Bool
    var omitPattern: Bool
    var pinFirst: Bool
    var pinSecond: Bool
    var required: UInt64
    var a: UInt64
    var b: UInt64
    var c: UInt64
    var d: UInt64
  }

  private static func x64Model(_ value: UInt64) -> UInt32 {
    UInt32(truncatingIfNeeded: value & 0xff)
  }

  private static func x64Stepping(_ value: UInt64) -> UInt32 {
    UInt32(truncatingIfNeeded: value >> 8 & 0xff)
  }

  private static func x64RangeHigh(_ row: EncodedMitigationRow) -> UInt32 {
    x64Model(row.c) + UInt32(truncatingIfNeeded: row.d & 0xf)
  }

  private static func cpuIdentifier(_ cpu: EncodedCpu) -> CpuModelIdentifier {
    switch cpu.architectureIndex {
    case 0:
      return .aarch64(
        implementer: UInt8(truncatingIfNeeded: cpu.a),
        part: UInt16(truncatingIfNeeded: cpu.b),
        variant: UInt8(truncatingIfNeeded: cpu.c & 0xf),
        revision: UInt8(truncatingIfNeeded: cpu.c >> 4 & 0xf))
    case 1:
      return .x64(
        vendor: UInt32(truncatingIfNeeded: cpu.a),
        family: UInt32(truncatingIfNeeded: cpu.b),
        model: x64Model(cpu.c), stepping: x64Stepping(cpu.c))
    default:
      return .rv64(vendor: cpu.a, architecture: cpu.b, implementation: cpu.c)
    }
  }

  private static func mitigationRow(_ encoded: EncodedMitigationRow) -> CpuMitigationRow {
    let required = SpeculativeMitigations(rawValue: encoded.required)
    switch encoded.architectureIndex {
    case 0:
      return CpuMitigationRow(
        architecture: .aarch64,
        armImplementer: encoded.omitPrimary ? nil : UInt8(truncatingIfNeeded: encoded.a),
        armPart: encoded.omitSecondary ? nil : UInt16(truncatingIfNeeded: encoded.b),
        armVariant: encoded.pinFirst ? UInt8(truncatingIfNeeded: encoded.c & 0xf) : nil,
        armRevision: encoded.pinSecond ? UInt8(truncatingIfNeeded: encoded.c >> 4 & 0xf) : nil,
        required: required, vulnerableToSiblingLeak: encoded.vulnerable)
    case 1:
      return CpuMitigationRow(
        architecture: .x64,
        x64Vendor: encoded.omitPrimary ? nil : UInt32(truncatingIfNeeded: encoded.a),
        x64Family: encoded.omitSecondary ? nil : UInt32(truncatingIfNeeded: encoded.b),
        x64ModelLow: encoded.omitPattern ? nil : x64Model(encoded.c),
        x64ModelHigh: encoded.pinFirst && !encoded.omitPattern ? x64RangeHigh(encoded) : nil,
        x64Stepping: encoded.pinSecond ? x64Stepping(encoded.c) : nil,
        required: required, vulnerableToSiblingLeak: encoded.vulnerable)
    default:
      return CpuMitigationRow(
        architecture: .rv64,
        rvVendor: encoded.omitPrimary ? nil : encoded.a,
        rvArchitecture: encoded.pinFirst ? encoded.b : nil,
        rvImplementation: encoded.pinSecond ? encoded.c : nil,
        required: required, vulnerableToSiblingLeak: encoded.vulnerable)
    }
  }

  /// The row-pattern language of section 25.8's table, restated from the
  /// architecture identity rules rather than evaluated by `CpuMitigationRow`.
  private static func encodedRowMatches(
    _ row: EncodedMitigationRow, cpu: EncodedCpu
  ) -> Bool {
    guard row.architectureIndex == cpu.architectureIndex else { return false }
    switch row.architectureIndex {
    case 0:
      guard !row.omitPrimary,
        UInt8(truncatingIfNeeded: row.a) == UInt8(truncatingIfNeeded: cpu.a),
        !row.omitSecondary,
        UInt16(truncatingIfNeeded: row.b) == UInt16(truncatingIfNeeded: cpu.b)
      else { return false }
      if row.pinFirst && row.c & 0xf != cpu.c & 0xf { return false }
      if row.pinSecond && row.c >> 4 & 0xf != cpu.c >> 4 & 0xf { return false }
      return true
    case 1:
      guard !row.omitPrimary,
        UInt32(truncatingIfNeeded: row.a) == UInt32(truncatingIfNeeded: cpu.a),
        !row.omitSecondary,
        UInt32(truncatingIfNeeded: row.b) == UInt32(truncatingIfNeeded: cpu.b),
        !row.omitPattern
      else { return false }
      let low = x64Model(row.c)
      let high = row.pinFirst ? x64RangeHigh(row) : low
      guard x64Model(cpu.c) >= low && x64Model(cpu.c) <= high else { return false }
      return !row.pinSecond || x64Stepping(row.c) == x64Stepping(cpu.c)
    default:
      guard !row.omitPrimary && row.a == cpu.a else { return false }
      if row.pinFirst && row.b != cpu.b { return false }
      if row.pinSecond && row.c != cpu.c { return false }
      return true
    }
  }

  private static func rowFieldsMatch(
    _ actual: CpuMitigationRow, _ encoded: EncodedMitigationRow
  ) -> Bool {
    guard actual.architecture == architectures[encoded.architectureIndex],
      actual.required.rawValue == encoded.required,
      actual.vulnerableToSiblingLeak == encoded.vulnerable
    else { return false }
    switch encoded.architectureIndex {
    case 0:
      return actual.armImplementer == (encoded.omitPrimary ? nil : UInt8(truncatingIfNeeded: encoded.a))
        && actual.armPart == (encoded.omitSecondary ? nil : UInt16(truncatingIfNeeded: encoded.b))
        && actual.armVariant
          == (encoded.pinFirst ? UInt8(truncatingIfNeeded: encoded.c & 0xf) : nil)
        && actual.armRevision
          == (encoded.pinSecond ? UInt8(truncatingIfNeeded: encoded.c >> 4 & 0xf) : nil)
    case 1:
      return actual.x64Vendor == (encoded.omitPrimary ? nil : UInt32(truncatingIfNeeded: encoded.a))
        && actual.x64Family == (encoded.omitSecondary ? nil : UInt32(truncatingIfNeeded: encoded.b))
        && actual.x64ModelLow == (encoded.omitPattern ? nil : x64Model(encoded.c))
        && actual.x64ModelHigh
          == (encoded.pinFirst && !encoded.omitPattern ? x64RangeHigh(encoded) : nil)
        && actual.x64Stepping == (encoded.pinSecond ? x64Stepping(encoded.c) : nil)
    default:
      return actual.rvVendor == (encoded.omitPrimary ? nil : encoded.a)
        && actual.rvArchitecture == (encoded.pinFirst ? encoded.b : nil)
        && actual.rvImplementation == (encoded.pinSecond ? encoded.c : nil)
    }
  }

  private static func mitigationTable(_ bytes: inout FuzzBytes) -> FuzzEvaluation {
    let rowControl = bytes.u8()
    let tableTrain = bytes.u32()
    let runningTrain = bytes.u32()
    let cpu = EncodedCpu(
      architectureIndex: Int(bytes.u8() % 3), a: bytes.u64(), b: bytes.u64(), c: bytes.u64())
    let rowCount = min(Int(rowControl & 3), 2)
    var encodedRows: [EncodedMitigationRow] = []
    var rows: [CpuMitigationRow] = []
    for _ in 0..<rowCount {
      let word = bytes.u64()
      let control = UInt8(truncatingIfNeeded: word)
      let encoded = EncodedMitigationRow(
        architectureIndex: Int(control & 3) % 3,
        vulnerable: control & 4 != 0,
        omitPrimary: control & 8 != 0,
        omitSecondary: control & 16 != 0,
        omitPattern: control & 32 != 0,
        pinFirst: control & 64 != 0,
        pinSecond: control & 128 != 0,
        required: word >> 8,
        a: bytes.u64(), b: bytes.u64(), c: bytes.u64(), d: bytes.u64())
      encodedRows.append(encoded)
      rows.append(mitigationRow(encoded))
    }

    var table = CpuMitigationTable(train: tableTrain)
    var appended = true
    for row in rows { appended = table.append(row) && appended }
    var evaluation = FuzzEvaluation(outcome: "mitigation-table")
    evaluation.require(appended, "mitigation-capacity-differs")

    var expected: CpuSecurityModel?
    var matchedIndex = -1
    for (index, row) in encodedRows.enumerated() {
      if encodedRowMatches(row, cpu: cpu) {
        expected = CpuSecurityModel(
          architecture: architectures[row.architectureIndex],
          required: SpeculativeMitigations(rawValue: row.required),
          vulnerableToSiblingLeak: row.vulnerable)
        matchedIndex = index
        break
      }
    }
    let identifier = cpuIdentifier(cpu)
    let actual = table.model(for: identifier)
    let actualBound = table.model(for: identifier, runningTrain: runningTrain)
    let expectedBound = runningTrain == tableTrain ? expected : nil
    evaluation.edge("mitigation:rows:\(rowCount):cpu:\(cpu.architectureIndex):match:\(matchedIndex)")
    evaluation.edge("mitigation:train:\(runningTrain == tableTrain):bound:\(actualBound != nil)")
    evaluation.require(actual == expected, "mitigation-table-differs")
    evaluation.require(actualBound == expectedBound, "mitigation-table-differs")

    for index in 0..<2 {
      let stored = table.row(at: index)
      if index < encodedRows.count {
        evaluation.require(
          stored != nil && rowFieldsMatch(stored!, encodedRows[index]),
          "mitigation-row-access-differs")
      } else {
        evaluation.require(stored == nil, "mitigation-row-access-differs")
      }
    }

    if rowControl & 0x80 != 0 {
      let filler = rows.first
        ?? CpuMitigationRow(
          architecture: .x64, required: SpeculativeMitigations(rawValue: 0),
          vulnerableToSiblingLeak: false)
      var results: [Bool] = []
      for _ in 0...CpuMitigationTable.rowCapacity { results.append(table.append(filler)) }
      let expectedTrue = CpuMitigationTable.rowCapacity - rowCount
      let ordered = results.enumerated().allSatisfy { index, result in
        result == (index < expectedTrue)
      }
      evaluation.edge("mitigation:capacity:\(table.rowCount)")
      evaluation.require(
        ordered && table.rowCount == CpuMitigationTable.rowCapacity,
        "mitigation-capacity-differs")
    }
    return evaluation
  }
}
