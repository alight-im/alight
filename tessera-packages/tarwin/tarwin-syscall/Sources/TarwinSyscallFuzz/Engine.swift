import TarwinABI
import TarwinSyscall

/// Mutation populations required by the syscall continuous-fuzz contract.
public enum SyscallFuzzMutation: String, CaseIterable, Sendable {
  case callNumbers = "call-numbers"
  case argumentRegisters = "argument-registers"
  case argumentBlocks = "argument-blocks"
  case userMemory = "user-memory"

  var byteRange: ClosedRange<Int> {
    switch self {
    case .callNumbers: return 2...15
    case .argumentRegisters: return 16...79
    case .argumentBlocks: return 80...95
    case .userMemory: return 96...111
    }
  }
}

/// Fixed-size fuzz input. The first bytes select structural branches; the
/// disjoint mutation regions then mix into them as documented in Engine.
public struct SyscallFuzzInput: Hashable, Sendable {
  public static let byteCount = 128
  public var bytes: [UInt8]

  public init(bytes: [UInt8]) {
    precondition(bytes.count == Self.byteCount)
    self.bytes = bytes
  }

  public static var zero: Self { Self(bytes: [UInt8](repeating: 0, count: byteCount)) }

  func word(_ index: Int) -> UInt64 {
    precondition(index >= 0 && index < Self.byteCount / 8)
    var value: UInt64 = 0
    for byte in 0..<8 {
      value |= UInt64(bytes[index * 8 + byte]) << UInt64(byte * 8)
    }
    return value
  }
}

private func kernelError(_ code: UInt32) -> UInt64 { syscallStatus(code, 1) }

private enum ProviderOutcome {
  case success, failure, values, invalidArgument
}

private struct FuzzProvider: CallProvider {
  let responds: Bool
  let arity: UInt32
  let outcome: ProviderOutcome
  let copyFault: Bool
  let partialCopyFault: Bool
  let pattern: UInt64
  var invoked = false
  var copyCalls = 0
  var copyReturnedFault = false
  var receivedWords = 0
  var copyAddress: UInt64 = 0
  var copyCount = 0
  var argumentMismatch = false
  var tailMismatch = false
  var expectedRegisters: [UInt64] = []

  func argumentCount(for number: UInt64) -> UInt32? {
    responds ? arity : nil
  }

  mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    copyCalls += 1
    copyAddress = address
    copyCount = destination.count
    if copyFault {
      copyReturnedFault = true
      if partialCopyFault && !destination.isEmpty {
        destination[0] = pattern
      }
      return false
    }
    for index in destination.indices {
      destination[index] = pattern &+ UInt64(index) &+ address
    }
    return true
  }

  mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    invoked = true
    receivedWords = words.count
    for index in 0..<min(expectedRegisters.count, words.count)
    where words[index] != expectedRegisters[index] {
      argumentMismatch = true
    }
    if copyCount != 0 {
      let tailStart = words.count - copyCount
      if tailStart < expectedRegisters.count {
        tailMismatch = true
      } else {
        for offset in 0..<copyCount
        where words[tailStart + offset] != pattern &+ UInt64(offset) &+ copyAddress {
          tailMismatch = true
        }
      }
    }
    switch outcome {
    case .success:
      return CallResult()
    case .failure:
      return CallResult(status: kernelError(23), detail: pattern)
    case .values:
      return CallResult(status: 0, detail: 0, first: pattern, second: pattern &+ 1)
    case .invalidArgument:
      return CallResult(status: kernelError(1))
    }
  }
}

private struct DecodedCase {
  let isa: CallISA
  let savedPC: UInt64
  let originMode: Int
  let number: UInt64
  let numberMode: Int
  let providerResponds: Bool
  let arity: UInt32
  let arityMode: Int
  let scratchCount: Int
  let scratchMode: Int
  let tailMode: Int
  let copyFault: Bool
  let partialCopyFault: Bool
  let outcome: ProviderOutcome
  let registers: CallRegisters
}

private let libraryStart: UInt64 = 0x10_0000
private let libraryEnd: UInt64 = 0x20_0000
private let userStart: UInt64 = 0x40_0000
private let userEnd: UInt64 = 0x80_0000
private let sentinel: UInt64 = 0xa5a5_5a5a_c3c3_3c3c

private func control(_ input: SyscallFuzzInput, _ base: Int, _ mixer: Int) -> UInt8 {
  input.bytes[base] ^ input.bytes[mixer]
}

private func savedPC(isa: CallISA, mode: Int) -> UInt64 {
  let width = isa.instructionWidth
  let instruction: UInt64
  switch mode {
  case 0: instruction = libraryStart
  case 1: instruction = libraryStart + 64
  case 2: instruction = libraryEnd - width
  case 3: instruction = libraryStart - width
  case 4: instruction = libraryEnd
  case 5: instruction = libraryEnd - width + 1
  case 6: instruction = libraryStart + 1
  default: instruction = 0
  }
  return isa == .rv64 ? instruction : instruction + width
}

private func decode(_ input: SyscallFuzzInput) -> DecodedCase {
  let isa: CallISA
  switch input.bytes[0] % 3 {
  case 0: isa = .aarch64
  case 1: isa = .x64
  default: isa = .rv64
  }

  let originMode = Int(control(input, 1, 96) % 8)
  let numberMode = Int(control(input, 2, 8) % 9)
  let arityMode = Int(control(input, 3, 16) % 7)
  let scratchMode = Int(control(input, 4, 17) % 5)
  let tailMode = Int(control(input, 5, 80) % 8)
  let outcomeMode = Int(control(input, 7, 18) % 4)
  let copyControl = control(input, 6, 97)

  let number: UInt64
  let responds: Bool
  switch numberMode {
  case 0:
    number = TarwinCall.handleClose
    responds = true
  case 1:
    // Both terminal exit calls share the dispatcher's stop path. The input's
    // call-number population chooses which one reaches it.
    number = control(input, 9, 10) & 1 == 0 ? TarwinCall.processExit : TarwinCall.threadExit
    responds = true
  case 2:
    number = TarwinCall.eventCreate
    responds = false
  case 3:
    number = TarwinCall.watchRead + 1
    responds = false
  case 4:
    number = TarwinCall.jobFreeze - 1
    responds = false
  case 6, 7:
    // Bytes 14 and 15 belong to the call-number mutation population but do
    // not feed the mode selector. They can therefore name every generated
    // catalogue row exactly, including the sparse private banks, rather than
    // fuzzing only a few hand-picked public calls.
    let selector = UInt64(input.bytes[14]) | UInt64(input.bytes[15]) << 8
    let index = Int(selector % UInt64(TarwinCallInventory.count))
    number = TarwinCallInventory.number(at: index) ?? TarwinCall.handleClose
    responds = numberMode == 6
  default:
    number = .max
    responds = false
  }

  let capacity = UInt32(isa.argumentCount)
  let arity: UInt32
  switch arityMode {
  case 0: arity = 0
  case 1: arity = capacity - 1
  case 2: arity = capacity
  case 3: arity = capacity + 1
  case 4: arity = capacity + 3
  case 5: arity = 64
  default: arity = capacity + 2
  }

  let scratchCount: Int
  switch scratchMode {
  case 0: scratchCount = min(256, Int(arity) + 8)
  case 1: scratchCount = Int(arity)
  case 2: scratchCount = arity == 0 ? 0 : Int(arity) - 1
  case 3: scratchCount = Int(capacity)
  default: scratchCount = 0
  }

  var registers = CallRegisters()
  for index in 0..<8 {
    registers[index] = input.word(2 + index)
  }
  let directCount = arity > capacity ? Int(capacity) - 1 : Int(arity)
  if arity > capacity {
    let tailAddress: UInt64
    switch tailMode {
    case 0, 6, 7: tailAddress = userStart + 0x100
    case 1: tailAddress = userStart + 0x101
    case 2: tailAddress = userStart - 8
    case 3: tailAddress = userEnd
    case 4: tailAddress = userEnd - 8
    default: tailAddress = userEnd + 8
    }
    registers[directCount] = tailAddress
  }

  let outcome: ProviderOutcome
  switch outcomeMode {
  case 0: outcome = .success
  case 1: outcome = .failure
  case 2: outcome = .values
  default: outcome = .invalidArgument
  }

  return DecodedCase(
    isa: isa, savedPC: savedPC(isa: isa, mode: originMode), originMode: originMode,
    number: number, numberMode: numberMode, providerResponds: responds,
    arity: arity, arityMode: arityMode, scratchCount: scratchCount, scratchMode: scratchMode,
    tailMode: tailMode,
    copyFault: tailMode == 6 || tailMode == 7 || copyControl & 1 != 0,
    partialCopyFault: tailMode == 7 || copyControl & 2 != 0,
    outcome: outcome, registers: registers)
}

public enum SyscallFuzzRunOutcome: String, Sendable {
  case resumed, stopped, terminated, other
}

public struct SyscallFuzzEvaluation: Sendable {
  public var outcome: SyscallFuzzRunOutcome
  public var resultStatus: UInt64?
  public var providerInvoked: Bool
  public var copyCalls: Int
  public var copyReturnedFault: Bool
  public var receivedWords: Int
  public var coverageEdges: Set<String>
  public var failures: Set<String>
  public var counterexample: Bool
}

private func randomFill(_ input: SyscallFuzzInput, count: Int) -> [UInt64] {
  var result = [UInt64](repeating: 0, count: count)
  for index in result.indices {
    result[index] = input.word(10 + (index % 6)) &+ UInt64(index) &* 0x9e37_79b9
  }
  return result
}

/// Execute one input through the real architecture dispatchers. Scratch is a
/// small prefix of a larger sentinel-filled backing so an out-of-bounds write
/// through the unsafe interface is visible instead of merely corrupting the
/// host process silently.
public func evaluateSyscallFuzzInput(_ input: SyscallFuzzInput) -> SyscallFuzzEvaluation {
  let decoded = decode(input)
  let capacityForDirect = UInt32(decoded.isa.argumentCount)
  let directCount = decoded.arity > capacityForDirect ? Int(capacityForDirect) - 1 : Int(decoded.arity)
  var expectedRegisters: [UInt64] = []
  for index in 0..<directCount { expectedRegisters.append(decoded.registers[index]) }
  var provider = FuzzProvider(
    responds: decoded.providerResponds, arity: decoded.arity, outcome: decoded.outcome,
    copyFault: decoded.copyFault, partialCopyFault: decoded.partialCopyFault,
    pattern: input.word(10))
  provider.expectedRegisters = expectedRegisters
  var backing = [UInt64](repeating: sentinel, count: 280)
  var outcome = SyscallFuzzRunOutcome.other
  var resultStatus: UInt64? = nil
  var registerCorruption = false

  backing.withUnsafeMutableBufferPointer { full in
    let scratch = UnsafeMutableBufferPointer(rebasing: full[..<decoded.scratchCount])
    let library = libraryStart..<libraryEnd
    let user = userStart..<userEnd
    switch decoded.isa {
    case .aarch64:
      var gprs = randomFill(input, count: 31)
      for index in 0..<8 { gprs[index] = decoded.registers[index] }
      gprs[16] = decoded.number
      let original = gprs
      gprs.withUnsafeMutableBufferPointer { frame in
        let result = dispatchArm64EL0(
          esr: UInt64(0x15) << 26 | (1 << 25), spsr: 0, elr: decoded.savedPC,
          gprs: frame, libraryCode: library, userRange: user, scratch: scratch,
          provider: &provider)
        switch result {
        case .resumeEL0: outcome = .resumed
        case .stopCaller: outcome = .stopped
        case .terminateBadOrigin: outcome = .terminated
        case .otherSynchronousException, .invalidKernelFrame: outcome = .other
        }
      }
      resultStatus = outcome == .resumed ? gprs[0] : nil
      for index in 4..<31 where gprs[index] != original[index] {
        registerCorruption = true
      }
    case .x64:
      var frame = X64SyscallFrame()
      frame.rax = decoded.number
      frame.rbx = input.word(10)
      frame.rcx = decoded.savedPC
      frame.rdx = decoded.registers[2]
      frame.rsi = decoded.registers[1]
      frame.rdi = decoded.registers[0]
      frame.rbp = input.word(11)
      frame.rsp = input.word(12)
      frame.r8 = decoded.registers[4]
      frame.r9 = decoded.registers[5]
      frame.r10 = decoded.registers[3]
      frame.r11 = input.word(13)
      frame.r12 = input.word(14)
      frame.r13 = input.word(15)
      frame.r14 = input.word(10) &+ 1
      frame.r15 = input.word(11) &+ 1
      let original = frame
      switch dispatchX64Syscall(
        frame: &frame, libraryCode: library, userRange: user, scratch: scratch,
        provider: &provider)
      {
      case .resumeUser: outcome = .resumed
      case .stopCaller: outcome = .stopped
      case .terminateBadOrigin: outcome = .terminated
      }
      resultStatus = outcome == .resumed ? frame.rax : nil
      // rcx and r11 are the x64 trap-control clobbers (return PC and flags),
      // not syscall results. The stubs carry those architectural meanings
      // around `syscall`, so exactness decision EX-204 excludes them from
      // user-register preservation evidence.
      registerCorruption =
        frame.rbx != original.rbx || frame.rbp != original.rbp
        || frame.rsp != original.rsp || frame.r8 != original.r8 || frame.r9 != original.r9
        || frame.r10 != original.r10 || frame.r12 != original.r12
        || frame.r13 != original.r13 || frame.r14 != original.r14 || frame.r15 != original.r15
    case .rv64:
      var gprs = randomFill(input, count: 32)
      gprs[0] = 0
      for index in 0..<7 { gprs[10 + index] = decoded.registers[index] }
      gprs[17] = decoded.number
      let original = gprs
      gprs.withUnsafeMutableBufferPointer { frame in
        let result = dispatchRv64EL0(
          scause: 8, sstatus: 0, sepc: decoded.savedPC,
          gprs: frame, libraryCode: library, userRange: user, scratch: scratch,
          provider: &provider)
        switch result {
        case .resumeUser: outcome = .resumed
        case .stopCaller: outcome = .stopped
        case .terminateBadOrigin: outcome = .terminated
        case .otherSynchronousException, .invalidKernelFrame: outcome = .other
        }
      }
      resultStatus = outcome == .resumed ? gprs[10] : nil
      for index in 1..<10 where gprs[index] != original[index] {
        registerCorruption = true
      }
      for index in 14..<32 where gprs[index] != original[index] {
        registerCorruption = true
      }
    }
  }

  var memoryCorruption = false
  for index in decoded.scratchCount..<backing.count where backing[index] != sentinel {
    memoryCorruption = true
  }

  let capacity = UInt32(decoded.isa.argumentCount)
  let copyNeeded = decoded.arity > capacity
  let tailBytes = syscallTailBytes(decoded.arity, capacity)
  let tailAddress = decoded.registers[Int(capacity) - 1]
  let tailInRange = !copyNeeded
    || syscallTailInRange(tailAddress, tailBytes, userStart, userEnd)
  let scratchSufficient = Int(decoded.arity) <= decoded.scratchCount
  let assigned = TarwinCall.isAssigned(decoded.number)
  let instruction = decoded.isa.instruction(savedPC: decoded.savedPC)
  let originAllowed = instruction.map {
    syscallOriginAllowed(
      $0, decoded.isa.instructionWidth, libraryStart, libraryEnd)
  } ?? false

  var counterexample = false
  if originAllowed != (outcome != .terminated) { counterexample = true }
  if provider.invoked {
    if outcome == .terminated || !assigned || !decoded.providerResponds || !scratchSufficient {
      counterexample = true
    }
    if copyNeeded && (!tailInRange || provider.copyReturnedFault) { counterexample = true }
    if provider.receivedWords != Int(decoded.arity) { counterexample = true }
    if provider.argumentMismatch || provider.tailMismatch { counterexample = true }
  }
  if provider.copyCalls != 0 {
    if !copyNeeded || !tailInRange || !scratchSufficient || !assigned || !decoded.providerResponds {
      counterexample = true
    }
  }
  let terminalExit =
    decoded.number == TarwinCall.processExit || decoded.number == TarwinCall.threadExit
  let successfulExit = decoded.outcome == .success || decoded.outcome == .values
  if terminalExit && provider.invoked {
    if successfulExit {
      if outcome != .stopped { counterexample = true }
    } else if outcome == .stopped {
      counterexample = true
    }
  }
  if !terminalExit && outcome == .stopped { counterexample = true }

  var failures: Set<String> = []
  if memoryCorruption || registerCorruption {
    failures.insert("register-or-memory-corruption")
  }

  var edges: Set<String> = []
  let isaName = decoded.isa == .aarch64 ? "aarch64" : decoded.isa == .x64 ? "x64" : "rv64"
  let originEdge = originAllowed ? "origin.accepted" : "origin.rejected"
  let numberEdge: String
  if !assigned {
    numberEdge = "number.unassigned"
  } else if decoded.providerResponds {
    if decoded.number == TarwinCall.processExit {
      numberEdge = "number.process-exit"
    } else if decoded.number == TarwinCall.threadExit {
      numberEdge = "number.thread-exit"
    } else if decoded.numberMode == 6 {
      numberEdge = "number.catalogue-provider"
    } else {
      numberEdge = "number.provider"
    }
  } else if decoded.numberMode == 7 {
    numberEdge = "number.catalogue-no-provider"
  } else {
    numberEdge = "number.no-provider"
  }
  let arityEdge: String
  if decoded.arity == 0 {
    arityEdge = "arity.zero"
  } else if decoded.arity < capacity {
    arityEdge = "arity.register-only"
  } else if decoded.arity == capacity {
    arityEdge = "arity.at-register-capacity"
  } else {
    arityEdge = "arity.argument-block"
  }
  let scratchEdge = scratchSufficient ? "scratch.sufficient" : "scratch.insufficient"
  var tailEdge = "tail.none"
  if copyNeeded {
    let rangeEdge = tailInRange ? "tail.in-range" : "tail.range-rejected"
    tailEdge = "tail.required." + rangeEdge
    edges.insert(rangeEdge)
    if tailInRange && scratchSufficient {
      let copyEdge = provider.copyReturnedFault ? "tail.copy-fault" : "tail.copied"
      tailEdge += "." + copyEdge
      edges.insert(copyEdge)
    }
  }
  let invokeEdge = provider.invoked ? "invoke.called" : "invoke.not-called"
  let outcomeEdge: String
  switch outcome {
  case .resumed:
    if let status = resultStatus {
      outcomeEdge = status == 0 ? "outcome.returned-success" : "outcome.returned-error"
    } else {
      outcomeEdge = "outcome.returned-missing-status"
    }
  case .stopped: outcomeEdge = "outcome.stop-caller"
  case .terminated: outcomeEdge = "outcome.terminate-bad-origin"
  case .other: outcomeEdge = "outcome.other"
  }
  let frameEdge = registerCorruption ? "frame.registers-corrupt" : "frame.registers-preserved"
  let memoryEdge = memoryCorruption ? "memory.scratch-corrupt" : "memory.scratch-preserved"

  // Broad dimensions stay visible for operator evidence, but they are far too
  // coarse to guide mutation: the structural seed corpus can saturate them,
  // after which no input can earn corpus membership. Pairwise edges are the
  // feedback signal. They connect exactly the dispatcher decisions whose
  // ordering matters — number ownership with arity, arity with scratch and
  // tail shape, copy visibility with invocation, and invocation with terminal
  // outcome — without encoding input data values and exploding the state
  // space. A full path edge preserves the remaining cross-dimensional cases.
  edges.insert("isa.\(isaName)")
  edges.insert(originEdge)
  edges.insert(numberEdge)
  edges.insert(arityEdge)
  edges.insert(scratchEdge)
  edges.insert(copyNeeded ? "tail.required" : "tail.none")
  edges.insert(invokeEdge)
  edges.insert(outcomeEdge)
  edges.insert(frameEdge)
  edges.insert(memoryEdge)
  edges.insert("pair.isa-origin.\(isaName).\(originEdge)")
  edges.insert("pair.number-arity.\(numberEdge).\(arityEdge)")
  edges.insert("pair.arity-scratch.\(arityEdge).\(scratchEdge)")
  edges.insert("pair.arity-tail.\(arityEdge).\(tailEdge)")
  edges.insert("pair.scratch-tail.\(scratchEdge).\(tailEdge)")
  edges.insert("pair.tail-invoke.\(tailEdge).\(invokeEdge)")
  edges.insert("pair.invoke-outcome.\(invokeEdge).\(outcomeEdge)")
  edges.insert("pair.number-outcome.\(numberEdge).\(outcomeEdge)")
  edges.insert(
    "path.\(isaName).\(originEdge).\(numberEdge).\(arityEdge).\(scratchEdge).\(tailEdge).\(invokeEdge).\(outcomeEdge).\(frameEdge).\(memoryEdge)")

  return SyscallFuzzEvaluation(
    outcome: outcome, resultStatus: resultStatus, providerInvoked: provider.invoked,
    copyCalls: provider.copyCalls, copyReturnedFault: provider.copyReturnedFault,
    receivedWords: provider.receivedWords, coverageEdges: edges,
    failures: failures, counterexample: counterexample)
}

private struct XorShift64 {
  var state: UInt64
  init(seed: UInt64) { state = seed == 0 ? 0x9e37_79b9_7f4a_7c15 : seed }
  mutating func next() -> UInt64 {
    state ^= state << 13
    state ^= state >> 7
    state ^= state << 17
    return state
  }
}

/// Coverage-guided mutator. Corpus membership is earned only by inputs that
/// expose a previously unseen dispatcher edge; each iteration chooses a corpus
/// input and mutates one of the four contract populations. This is a host
/// model of all three entry ISAs, not a substitute for running the same
/// fuzzer in the architecture guests.
public struct SyscallFuzzEngine {
  public private(set) var corpus: [SyscallFuzzInput] = []
  public private(set) var counterexampleInputs: [SyscallFuzzInput] = []
  public private(set) var knownEdges: Set<String> = []
  public private(set) var failures: Set<String> = []
  public private(set) var executions: Int = 0
  public private(set) var counterexamples: Int = 0
  private var random: XorShift64

  public init(seed: UInt64) {
    random = XorShift64(seed: seed)
    for input in Self.seedCorpus() {
      execute(input)
    }
  }

  /// Continuity and memory bounds every snapshot may rely on. They are part
  /// of the fuzzer evidence contract: a valid continuity document cannot
  /// carry more live corpus rows or counterexample rows than the engine itself
  /// retains.
  public static var maximumCorpusEntries: Int { 1_024 }
  public static var maximumCounterexampleEntries: Int { 64 }

  public var coverageEdgeCount: Int { knownEdges.count }
  public var corpusEntryCount: Int { corpus.count }

  /// Fold persisted corpus evidence into this engine by executing every input
  /// through the real dispatcher oracle. Re-execution is deliberate: the
  /// engine never trusts a snapshot's claimed edge set, failure set or
  /// counterexample classification. Inputs whose edges are already known cost
  /// one execution and add no duplicate corpus entry; inputs exposing edges the
  /// current seed corpus does not know earn membership exactly as freshly
  /// mutated inputs do. Counterexamples re-enter their bounded evidence list
  /// through the same oracle path.
  ///
  /// Continuous campaign restarts use this to preserve coverage feedback
  /// across process restarts without pretending that the restore itself is new
  /// fuzz progress. The execution count increases by the number of replayed
  /// inputs, because those dispatcher executions really happened.
  public mutating func restoreCorpus(_ inputs: [SyscallFuzzInput]) {
    for input in inputs { execute(input) }
  }

  public static func seedCorpus() -> [SyscallFuzzInput] {
    var seeds: [SyscallFuzzInput] = []
    for isa in 0..<3 {
      for number in 0..<8 {
        for tail in [0, 1, 3, 4, 6, 7] {
          var bytes = [UInt8](repeating: 0, count: SyscallFuzzInput.byteCount)
          bytes[0] = UInt8(isa)
          bytes[1] = 1
          bytes[2] = UInt8(number)
          bytes[3] = UInt8((number + tail) % 7)
          bytes[4] = UInt8((number + tail) % 5)
          bytes[5] = UInt8(tail)
          bytes[7] = UInt8((isa + number + tail) % 4)
          for index in 16..<SyscallFuzzInput.byteCount {
            bytes[index] = UInt8((index * 37 + isa * 11 + number * 7 + tail) & 0xff)
          }
          // Keep the control mixers zero in the structural seeds. The mutation
          // regions still carry deterministic nonzero register and user-memory
          // payload below their first bytes.
          // Terminal-exit seeds choose both calls while every other number
          // shape keeps the control byte zero.
          bytes[8] = 0
          bytes[9] = number == 1 ? UInt8((isa + tail) & 1) : 0
          bytes[16] = 0
          bytes[17] = 0
          bytes[18] = 0
          bytes[80] = 0
          bytes[96] = 0
          bytes[97] = 0
          if number == 6 || number == 7 {
            // Seed catalogue modes at the final sparse private-bank row rather
            // than only at the first public row, so the initial evidence proves
            // that catalogue mutation reaches the high end of the train table.
            let catalogueIndex = TarwinCallInventory.count - 1
            bytes[14] = UInt8(truncatingIfNeeded: catalogueIndex)
            bytes[15] = UInt8(truncatingIfNeeded: catalogueIndex >> 8)
          }
          seeds.append(SyscallFuzzInput(bytes: bytes))
        }
      }
    }
    for origin in 0..<8 {
      var bytes = [UInt8](repeating: 0, count: SyscallFuzzInput.byteCount)
      bytes[0] = UInt8(origin % 3)
      bytes[1] = UInt8(origin)
      bytes[2] = 0
      bytes[3] = 1
      bytes[4] = 0
      bytes[5] = 0
      seeds.append(SyscallFuzzInput(bytes: bytes))
    }
    return seeds
  }

  private mutating func execute(_ input: SyscallFuzzInput) {
    executions += 1
    let evaluation = evaluateSyscallFuzzInput(input)
    if evaluation.counterexample {
      counterexamples += 1
      if counterexampleInputs.count < Self.maximumCounterexampleEntries &&
        !counterexampleInputs.contains(input) {
        counterexampleInputs.append(input)
      }
    }
    failures.formUnion(evaluation.failures)
    let new = evaluation.coverageEdges.subtracting(knownEdges)
    guard !new.isEmpty else { return }
    knownEdges.formUnion(evaluation.coverageEdges)
    corpus.append(input)
    if corpus.count > Self.maximumCorpusEntries {
      corpus.removeFirst()
    }
  }

  private mutating func mutate(_ input: SyscallFuzzInput, _ mutation: SyscallFuzzMutation)
    -> SyscallFuzzInput
  {
    var bytes = input.bytes
    let range = mutation.byteRange
    let width = range.upperBound - range.lowerBound + 1
    let operation = random.next() % 5
    switch operation {
    case 0:
      let at = range.lowerBound + Int(random.next() % UInt64(width))
      bytes[at] ^= UInt8(1) << UInt8(random.next() % 8)
    case 1:
      let at = range.lowerBound + Int(random.next() % UInt64(width))
      let value = UInt8(truncatingIfNeeded: random.next())
      bytes[at] ^= value == 0 ? 1 : value
    case 2:
      let at = range.lowerBound + Int(random.next() % UInt64(width))
      let delta = UInt8(truncatingIfNeeded: 1 + random.next() % 31)
      if random.next() & 1 == 0 {
        bytes[at] = bytes[at] &+ delta
      } else {
        bytes[at] = bytes[at] &- delta
      }
    case 3:
      let count = min(8, width)
      let at = range.lowerBound + Int(random.next() % UInt64(width - count + 1))
      var word = random.next()
      for offset in 0..<count {
        bytes[at + offset] = UInt8(truncatingIfNeeded: word)
        word >>= 8
      }
    default:
      let at = range.lowerBound + Int(random.next() % UInt64(width))
      bytes[at] = random.next() & 1 == 0 ? 0 : .max
    }
    return SyscallFuzzInput(bytes: bytes)
  }

  public mutating func run(iterations: Int) {
    guard iterations > 0, !corpus.isEmpty else { return }
    for _ in 0..<iterations {
      let baseIndex = Int(random.next() % UInt64(corpus.count))
      let mutationIndex = Int(random.next() % UInt64(SyscallFuzzMutation.allCases.count))
      let mutation = SyscallFuzzMutation.allCases[mutationIndex]
      execute(mutate(corpus[baseIndex], mutation))
    }
  }

  /// Strict machine-readable health prefix consumed by the conformance
  /// controller. Corpus and counterexample evidence is appended by the host
  /// driver after the terminator, so this prefix remains small and stable.
  public func healthPrefix(
    collection: String, arch: String, build: String, run: String, active: Bool
  ) -> String {
    var lines = [
      "tarwin-fuzz-health\tv1\t26.11.1",
      "collection\t\(collection)",
      "key\tsyscall.continuous-fuzz",
      "arch\t\(arch)",
      "build\t\(build)",
      "run\t\(run)",
      "method\tcoverage-guided",
      "surface\tsystem-call-entry",
      "inputs\tvalid-and-invalid",
      "coverage-edges\t\(coverageEdgeCount)",
      "corpus-entries\t\(corpusEntryCount)",
      "executions\t\(executions)",
      "counterexamples\t\(counterexamples)",
      "failures\t\(failures.isEmpty ? "none" : failures.sorted().joined(separator: ","))",
      "active\t\(active ? "true" : "false")",
    ]
    for mutation in SyscallFuzzMutation.allCases {
      lines.append("mutation\t\(mutation.rawValue)\tenabled")
    }
    lines.append("end\ttarwin-fuzz-health")
    return lines.joined(separator: "\n") + "\n"
  }
}
