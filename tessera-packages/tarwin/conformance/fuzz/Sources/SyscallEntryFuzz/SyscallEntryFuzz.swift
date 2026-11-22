import FuzzCore
import TarwinABI
import TarwinSyscall

/// Malformed-input harness for the three architecture system-call entries
/// (Tarwin sections 10.1 to 10.3 and Appendix A.3).
///
/// The existing `syscall-fuzz` covers the architecture-neutral dispatcher;
/// this target covers what sits in front of it: trap classification, the
/// per-architecture register conventions and result write-back. The oracle
/// is an independent model of section 10.2's table, compared word for word.
public enum SyscallEntryFuzz: FuzzTarget {
  public static let name = "syscall-entry"
  public static let surface = "system-call-entry"
  public static let maximumInputBytes = layoutBytes
  public static let failureVocabulary = [
    "handler-ran-outside-libtessera", "handler-ran-for-non-syscall-trap",
    "handler-ran-for-unassigned-call", "handler-ran-after-bad-argument-block",
    "handler-ran-twice", "wrong-argument-words", "valid-call-not-delivered",
    "valid-origin-terminated", "copy-outside-user-range", "refusal-reported-success",
    "result-registers-wrong", "unrelated-register-changed", "frame-changed-without-resume",
    "stop-without-exit", "exit-not-stopped",
  ]

  static let layoutBytes = 4 + 3 * 8 + 32 * 8 + 8 + 16 * 8
  static let library: Range<UInt64> = 0x1_0000_4000..<0x1_0000_8000
  static let user: Range<UInt64> = 0x1_0000_0000..<0x8000_0000_0000
  static let memoryWords = 16
  static let scratchSizes = [16, 16, 16, 16, 13, 12, 8, 7, 6, 5, 1, 0]

  /// Records what the entry asked of the kernel's call table and memory.
  struct Model: CallProvider {
    let arity: UInt32?
    let memoryBase: UInt64
    let memory: [UInt64]
    let succeed: Bool
    var invocations: [(number: UInt64, words: [UInt64])] = []
    var copies: [(address: UInt64, words: Int)] = []

    func argumentCount(for number: UInt64) -> UInt32? { arity }

    func readable(_ address: UInt64, _ words: Int) -> Bool {
      let bytes = UInt64(words) * 8
      let (end, wraps) = address.addingReportingOverflow(bytes)
      let (limit, limitWraps) = memoryBase.addingReportingOverflow(UInt64(memory.count) * 8)
      return !wraps && !limitWraps && address >= memoryBase && end <= limit
        && (address - memoryBase) % 8 == 0
    }

    mutating func copyUserWords(
      from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
    ) -> Bool {
      copies.append((address, destination.count))
      guard readable(address, destination.count) else { return false }
      let first = Int((address - memoryBase) / 8)
      for index in destination.indices { destination[index] = memory[first + index] }
      return true
    }

    static func result(_ number: UInt64, _ words: [UInt64], succeed: Bool) -> CallResult {
      var mix: UInt64 = number &* 0x9e37_79b9_7f4a_7c15
      for word in words { mix = (mix ^ word) &* 0x1000_0000_01b3 }
      return CallResult(
        status: succeed ? 0 : (mix | 1), detail: mix ^ 0x5555, first: ~mix,
        second: UInt64(words.count))
    }

    mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
      let copy = Array(words)
      invocations.append((number, copy))
      return Self.result(number, copy, succeed: succeed)
    }
  }

  static func encode(
    isa: UInt8, scratch: UInt8, arity: UInt8, succeed: Bool, control: [UInt64],
    registers: [UInt64], memoryBase: UInt64, memory: [UInt64]
  ) -> [UInt8] {
    var w = FuzzWriter()
    w.u8(isa)
    w.u8(scratch)
    w.u8(arity)
    w.u8(succeed ? 1 : 0)
    for i in 0..<3 { w.u64(i < control.count ? control[i] : 0) }
    for i in 0..<32 { w.u64(i < registers.count ? registers[i] : 0) }
    w.u64(memoryBase)
    for i in 0..<memoryWords { w.u64(i < memory.count ? memory[i] : 0) }
    return w.bytes
  }

  /// One well-formed call per architecture and arity class, plus calls from
  /// outside LibTessera, non-syscall traps and bad argument blocks.
  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    let base: UInt64 = 0x2_0000_0000
    let memory = (0..<memoryWords).map { UInt64(0xa000 + $0) }
    let svc: UInt64 = 0x15 << 26 | 1 << 25
    let inside = library.lowerBound + 0x100
    for arity in [UInt8(0), 3, 6, 7, 8, 9, 12] {
      for number in [UInt64(1), 45, 89] {
        var arm = (0..<32).map { UInt64(0x1100 + $0) }
        arm[16] = number
        arm[7] = base + 16
        out.append(
          encode(
            isa: 0, scratch: 0, arity: arity, succeed: number != 1, control: [svc, 0, inside + 4],
            registers: arm, memoryBase: base, memory: memory))
        var x64 = (0..<32).map { UInt64(0x2200 + $0) }
        x64[0] = number
        x64[2] = inside + 2
        x64[9] = base + 8
        out.append(
          encode(
            isa: 1, scratch: 0, arity: arity, succeed: number != 1, control: [],
            registers: x64, memoryBase: base, memory: memory))
        var rv = (0..<32).map { UInt64(0x3300 + $0) }
        rv[0] = 0
        rv[17] = number
        rv[16] = base
        out.append(
          encode(
            isa: 2, scratch: 0, arity: arity, succeed: number != 1, control: [8, 0, inside],
            registers: rv, memoryBase: base, memory: memory))
      }
    }
    var stray = (0..<32).map { UInt64(0x4400 + $0) }
    stray[16] = 1
    stray[0] = 1
    stray[17] = 1
    // Outside LibTessera, one byte before it, and straddling its end.
    let strayOrigins: [UInt64] = [0x1_0000_3000, library.lowerBound, library.upperBound + 2, 0, .max]
    for pc in strayOrigins {
      out.append(encode(isa: 0, scratch: 0, arity: 2, succeed: true, control: [svc, 0, pc], registers: stray, memoryBase: base, memory: memory))
      var frame = stray
      frame[2] = pc
      out.append(encode(isa: 1, scratch: 0, arity: 2, succeed: true, control: [], registers: frame, memoryBase: base, memory: memory))
      out.append(encode(isa: 2, scratch: 0, arity: 2, succeed: true, control: [8, 0, pc], registers: stray, memoryBase: base, memory: memory))
    }
    // Not system calls: a data abort, an svc with an immediate, a kernel-mode
    // trap, an rv64 page fault and an ecall from supervisor mode.
    out.append(encode(isa: 0, scratch: 0, arity: 2, succeed: true, control: [0x24 << 26, 0, inside + 4], registers: stray, memoryBase: base, memory: memory))
    out.append(encode(isa: 0, scratch: 0, arity: 2, succeed: true, control: [svc | 7, 0, inside + 4], registers: stray, memoryBase: base, memory: memory))
    out.append(encode(isa: 0, scratch: 0, arity: 2, succeed: true, control: [svc, 5, inside + 4], registers: stray, memoryBase: base, memory: memory))
    out.append(encode(isa: 2, scratch: 0, arity: 2, succeed: true, control: [13, 0, inside], registers: stray, memoryBase: base, memory: memory))
    out.append(encode(isa: 2, scratch: 0, arity: 2, succeed: true, control: [8, 0x100, inside], registers: stray, memoryBase: base, memory: memory))
    // Argument blocks: unmapped, misaligned, below the user range, wrapping.
    let badBlocks: [UInt64] = [0x3_0000_0000, base + 4, 0x1000, .max - 7, base + 8 * 14]
    for pointer in badBlocks {
      var arm = stray
      arm[7] = pointer
      out.append(encode(isa: 0, scratch: 0, arity: 12, succeed: true, control: [svc, 0, inside + 4], registers: arm, memoryBase: base, memory: memory))
    }
    out.append(encode(isa: 0, scratch: 9, arity: 6, succeed: true, control: [svc, 0, inside + 4], registers: stray, memoryBase: base, memory: memory))
    out.append(encode(isa: 0, scratch: 0, arity: 0x80, succeed: true, control: [svc, 0, inside + 4], registers: stray, memoryBase: base, memory: memory))
    return out
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let isaIndex = Int(reader.u8() % 3)
    let scratchCount = scratchSizes[Int(reader.u8()) % scratchSizes.count]
    let arityByte = reader.u8()
    let succeed = reader.u8() & 1 != 0
    let control = (0..<3).map { _ in reader.u64() }
    var registers = (0..<32).map { _ in reader.u64() }
    let memoryBase = reader.u64()
    let memory = (0..<memoryWords).map { _ in reader.u64() }
    let arity: UInt32? = arityByte & 0x80 != 0 ? nil : UInt32(arityByte % 14)
    let isa: CallISA = [.aarch64, .x64, .rv64][isaIndex]
    if isaIndex == 2 { registers[0] = 0 }
    let before = registers

    // The model of section 10.2: where each ISA keeps the call number, the
    // arguments, the results, and the trapping instruction.
    let number: UInt64
    let arguments: [UInt64]
    let resultSlots: [Int]
    let frameWords: Int
    let clean: Bool
    let instruction: UInt64?
    let aligned: Bool
    switch isa {
    case .aarch64:
      number = before[16]
      arguments = Array(before[0..<8])
      resultSlots = [0, 1, 2, 3]
      frameWords = 31
      clean = control[0] >> 26 & 63 == 0x15 && control[0] & 0xffff == 0
        && control[0] >> 25 & 1 == 1 && control[1] & 31 == 0
      instruction = control[2] >= 4 ? control[2] - 4 : nil
      aligned = control[2] & 3 == 0
    case .x64:
      // rax rbx rcx rdx rsi rdi rbp rsp r8...r15
      number = before[0]
      arguments = [before[5], before[4], before[3], before[10], before[8], before[9]]
      resultSlots = [0, 3, 4, 5]
      frameWords = 16
      clean = true
      instruction = before[2] >= 2 ? before[2] - 2 : nil
      aligned = true
    case .rv64:
      number = before[17]
      arguments = Array(before[10..<17])
      resultSlots = [10, 11, 12, 13]
      frameWords = 32
      clean = control[0] == 8 && control[1] & 0x100 == 0
      instruction = control[2]
      aligned = control[2] & 1 == 0
    }
    let width: UInt64 = isa == .x64 ? 2 : 4
    let originInside: Bool
    if let instruction {
      let (end, wraps) = instruction.addingReportingOverflow(width)
      originInside = !wraps && instruction >= library.lowerBound && end <= library.upperBound
    } else {
      originInside = false
    }

    var model = Model(arity: arity, memoryBase: memoryBase, memory: memory, succeed: succeed)
    enum Outcome: String { case resume, stop, terminate, other, invalidFrame }
    let outcome: Outcome = withUnsafeTemporaryAllocation(of: UInt64.self, capacity: max(1, scratchCount)) { raw in
      let scratch = UnsafeMutableBufferPointer(rebasing: raw[..<scratchCount])
      for index in raw.indices { raw[index] = 0xdead_beef }
      switch isa {
      case .aarch64:
        return registers.withUnsafeMutableBufferPointer { all in
          let gprs = UnsafeMutableBufferPointer(rebasing: all[..<31])
          switch dispatchArm64EL0(
            esr: control[0], spsr: control[1], elr: control[2], gprs: gprs,
            libraryCode: library, userRange: user, scratch: scratch, provider: &model)
          {
          case .resumeEL0: return .resume
          case .stopCaller: return .stop
          case .terminateBadOrigin: return .terminate
          case .otherSynchronousException: return .other
          case .invalidKernelFrame: return .invalidFrame
          }
        }
      case .x64:
        var frame = X64SyscallFrame()
        (frame.rax, frame.rbx, frame.rcx, frame.rdx) = (registers[0], registers[1], registers[2], registers[3])
        (frame.rsi, frame.rdi, frame.rbp, frame.rsp) = (registers[4], registers[5], registers[6], registers[7])
        (frame.r8, frame.r9, frame.r10, frame.r11) = (registers[8], registers[9], registers[10], registers[11])
        (frame.r12, frame.r13, frame.r14, frame.r15) = (registers[12], registers[13], registers[14], registers[15])
        let verdict = dispatchX64Syscall(
          frame: &frame, libraryCode: library, userRange: user, scratch: scratch,
          provider: &model)
        let after = [
          frame.rax, frame.rbx, frame.rcx, frame.rdx, frame.rsi, frame.rdi, frame.rbp, frame.rsp,
          frame.r8, frame.r9, frame.r10, frame.r11, frame.r12, frame.r13, frame.r14, frame.r15,
        ]
        for index in after.indices { registers[index] = after[index] }
        switch verdict {
        case .resumeUser: return .resume
        case .stopCaller: return .stop
        case .terminateBadOrigin: return .terminate
        }
      case .rv64:
        return registers.withUnsafeMutableBufferPointer { gprs in
          switch dispatchRv64EL0(
            scause: control[0], sstatus: control[1], sepc: control[2], gprs: gprs,
            libraryCode: library, userRange: user, scratch: scratch, provider: &model)
          {
          case .resumeUser: return .resume
          case .stopCaller: return .stop
          case .terminateBadOrigin: return .terminate
          case .otherSynchronousException: return .other
          case .invalidKernelFrame: return .invalidFrame
          }
        }
      }
    }

    var result = FuzzEvaluation(outcome: "\(isaIndex):\(outcome.rawValue)")
    result.edge("clean:\(clean):origin:\(originInside)")
    let ran = model.invocations.first
    result.require(model.invocations.count <= 1, "handler-ran-twice")

    // Safety: nothing reaches a handler unless every gate passed.
    if ran != nil {
      result.require(originInside, "handler-ran-outside-libtessera")
      result.require(clean, "handler-ran-for-non-syscall-trap")
      result.require(TarwinCall.isAssigned(number) && arity != nil, "handler-ran-for-unassigned-call")
    }
    for copy in model.copies {
      let (end, wraps) = copy.address.addingReportingOverflow(UInt64(copy.words) * 8)
      result.require(
        !wraps && copy.address % 8 == 0 && copy.address >= user.lowerBound
          && end <= user.upperBound,
        "copy-outside-user-range")
    }
    if outcome == .stop {
      result.require(ran?.number == TarwinCall.processExit, "stop-without-exit")
    }
    if outcome != .resume {
      // A frame that does not resume belongs to the fault or exit path.
      result.require(Array(registers[..<frameWords]) == Array(before[..<frameWords]), "frame-changed-without-resume")
    }

    // Liveness and exactness for a well-formed trap from LibTessera.
    guard clean, originInside, aligned else {
      result.edge("gate:\(clean):\(originInside):\(aligned)")
      return result
    }
    result.require(outcome != .terminate, "valid-origin-terminated")
    let capacity = isa.argumentCount
    var expected: [UInt64]?
    var refusal = "none"
    if !TarwinCall.isAssigned(number) || arity == nil {
      refusal = "unassigned"
    } else if let arity {
      let n = Int(arity)
      if n > scratchCount {
        refusal = "scratch"
      } else if n <= capacity {
        expected = Array(arguments[..<n])
      } else {
        let pointer = arguments[capacity - 1]
        let tail = n - capacity + 1
        let (end, wraps) = pointer.addingReportingOverflow(UInt64(tail) * 8)
        let inRange = !wraps && pointer % 8 == 0 && pointer >= user.lowerBound
          && end <= user.upperBound
        if !inRange {
          refusal = "block-range"
          result.require(model.copies.isEmpty, "copy-outside-user-range")
        } else if !model.readable(pointer, tail) {
          refusal = "block-fault"
        } else {
          let first = Int((pointer - memoryBase) / 8)
          expected = Array(arguments[..<(capacity - 1)]) + Array(memory[first..<(first + tail)])
        }
      }
    }
    result.edge("arity:\(arity.map { min(Int($0), capacity + 2) } ?? -1):refusal:\(refusal)")

    guard let expected else {
      if refusal.hasPrefix("block") {
        result.require(ran == nil, "handler-ran-after-bad-argument-block")
      }
      result.require(ran == nil, "valid-call-not-delivered")
      result.require(outcome == .resume, "valid-call-not-delivered")
      if outcome == .resume {
        result.require(registers[resultSlots[0]] != 0, "refusal-reported-success")
        checkPreserved(&result, isa, registers, before, resultSlots, frameWords)
      }
      return result
    }
    guard let ran else {
      result.fail("valid-call-not-delivered")
      return result
    }
    result.require(ran.number == number && ran.words == expected, "wrong-argument-words")
    let reply = Model.result(number, ran.words, succeed: succeed)
    if number == TarwinCall.processExit && reply.status == 0 {
      result.require(outcome == .stop, "exit-not-stopped")
      result.edge("exit")
      return result
    }
    result.require(outcome == .resume, "valid-call-not-delivered")
    if outcome == .resume {
      let got = resultSlots.map { registers[$0] }
      result.require(got == [reply.status, reply.detail, reply.first, reply.second], "result-registers-wrong")
      checkPreserved(&result, isa, registers, before, resultSlots, frameWords)
    }
    return result
  }

  /// Section 10.2 rule 3: every register not used for results is preserved.
  /// The x64 `syscall` instruction itself clobbers rcx and r11.
  private static func checkPreserved(
    _ result: inout FuzzEvaluation, _ isa: CallISA, _ after: [UInt64], _ before: [UInt64],
    _ resultSlots: [Int], _ frameWords: Int
  ) {
    for index in 0..<frameWords where !resultSlots.contains(index) {
      if isa == .x64 && (index == 2 || index == 11) { continue }
      if after[index] != before[index] { result.fail("unrelated-register-changed") }
    }
  }
}
