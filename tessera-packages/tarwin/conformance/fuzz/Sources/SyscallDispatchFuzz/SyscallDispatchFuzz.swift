import FuzzCore
import TarwinABI
import TarwinSyscall

/// A word-for-word record of a result. `CallResult` deliberately carries no
/// Equatable conformance, so the harness compares the four public words it
/// contracts rather than depending on a synthesized representation.
struct DispatchResultWords: Equatable {
  var status: UInt64
  var detail: UInt64
  var first: UInt64
  var second: UInt64

  init(_ result: CallResult) {
    status = result.status
    detail = result.detail
    first = result.first
    second = result.second
  }

  init(status: UInt64, detail: UInt64, first: UInt64, second: UInt64) {
    self.status = status
    self.detail = detail
    self.first = first
    self.second = second
  }

  var callResult: CallResult {
    CallResult(status: status, detail: detail, first: first, second: second)
  }
}

enum DispatchOutcome: Equatable {
  case terminateBadOrigin
  case stopCaller
  case returned(DispatchResultWords)
}

struct ObservedCallEvent: Equatable {
  var exiting: Bool
  var number: UInt64
  var words: [UInt64]
}

struct ObservedCopyEvent: Equatable {
  var hook: String
  var number: UInt64
  var address: UInt64
  var words: Int
}

struct ObservedInvokeEvent: Equatable {
  var number: UInt64
  var words: [UInt64]
}

final class DispatchProbeState {
  var argumentQueries: [UInt64] = []
  var copies: [ObservedCopyEvent] = []
  var invocations: [ObservedInvokeEvent] = []
}

struct DispatchObserver: CallObserver {
  var events: [ObservedCallEvent] = []

  mutating func callEntered(number: UInt64, words: UnsafeBufferPointer<UInt64>) {
    events.append(ObservedCallEvent(exiting: false, number: number, words: Array(words)))
  }

  mutating func callExited(
    number: UInt64, words: UnsafeBufferPointer<UInt64>, result: CallResult
  ) {
    events.append(ObservedCallEvent(exiting: true, number: number, words: Array(words)))
  }
}

/// Malformed-input harness for the architecture-neutral system-call
/// dispatcher (Tarwin sections 10.2, 10.3, 27.3 and 28.2, and suite 34.1).
/// The architecture entries are covered by `syscall-entry`; this target owns
/// what happens after they decode their registers: origin gating, call-table
/// and provider arity refusal, argument-tail copying, exact observer events,
/// result forwarding and the process-exit stop. Providers and observers are
/// hostile test doubles, while the independent oracle below decides which of
/// them may run and with exactly which logical words.
public enum SyscallDispatchFuzz: FuzzTarget {
  public static let name = "syscall-dispatch"
  public static let surface = "system-call-dispatch-observer"
  public static let maximumInputBytes = 10 + 8 + 8 + 8 * 8
  public static let failureVocabulary = [
    "bad-origin-not-terminated", "origin-observed", "origin-provider-ran",
    "unassigned-provider-ran", "unassigned-copy-ran", "missing-provider-invoked",
    "small-scratch-copy-ran", "small-scratch-invoked", "invalid-tail-copy-ran",
    "tail-copy-missing", "copy-hook-kind-differs", "copy-arguments-differ",
    "argument-query-count-differs", "invocation-count-differs",
    "argument-words-differ", "observer-events-differ", "observer-exit-before-entry",
    "result-differs", "refusal-status-differs", "exit-not-stopped",
    "nonexit-stopped", "scratch-register-words-differ",
  ]

  static let library: Range<UInt64> = 0x1000_0000..<0x1000_4000
  static let user: Range<UInt64> = 0x2000_0000..<0x2001_0000

  struct DispatchExpectation {
    var outcome: DispatchOutcome
    var events: [ObservedCallEvent]
    var argumentQueries: [UInt64]
    var copies: [ObservedCopyEvent]
    var invocations: [ObservedInvokeEvent]
    var registerWordsInScratch: [UInt64]
    var originValid: Bool
    var copyShouldRun: Bool
    var copyHook: String?
  }

  static func resultWords(mode: UInt8, number: UInt64, words: [UInt64]) -> DispatchResultWords {
    var mix = number &* 0x9e37_79b9_7f4a_7c15
    for word in words { mix = (mix ^ word) &* 0x1000_0000_01b3 }
    switch mode % 4 {
    case 0:
      return DispatchResultWords(status: 0, detail: mix, first: ~mix, second: UInt64(words.count))
    case 1:
      return DispatchResultWords(
        status: 42 | (UInt64(3) << 32), detail: mix, first: ~mix, second: UInt64(words.count))
    case 2:
      return DispatchResultWords(status: 0, detail: 0, first: mix, second: 0)
    default:
      return DispatchResultWords(
        status: (mix | 1) & 0xffff_ffff, detail: mix ^ 0x5a5a, first: ~mix,
        second: UInt64(words.count))
    }
  }

  static func copyPayload(tailBase: UInt64, index: Int) -> UInt64 {
    tailBase &+ UInt64(index + 1) &* 0x0101_0101_0101_0101
  }

  static func performCopy(
    state: DispatchProbeState, hook: String, number: UInt64, address: UInt64,
    destination: UnsafeMutableBufferPointer<UInt64>, copyMode: UInt8, tailBase: UInt64
  ) -> Bool {
    state.copies.append(ObservedCopyEvent(
      hook: hook, number: number, address: address, words: destination.count))
    switch copyMode % 4 {
    case 0, 1:
      for index in destination.indices { destination[index] = copyPayload(tailBase: tailBase, index: index) }
      return true
    case 2:
      return false
    default:
      if !destination.isEmpty { destination[0] = copyPayload(tailBase: tailBase, index: 0) }
      return false
    }
  }

  struct NumberedProvider: CallProvider {
    let state: DispatchProbeState
    let arity: UInt32?
    let copyMode: UInt8
    let resultMode: UInt8
    let tailBase: UInt64

    func argumentCount(for number: UInt64) -> UInt32? {
      state.argumentQueries.append(number)
      return arity
    }

    mutating func copyUserWords(
      from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
    ) -> Bool {
      performCopy(
        state: state, hook: "legacy", number: UInt64.max, address: address,
        destination: destination, copyMode: copyMode, tailBase: tailBase)
    }

    mutating func copyUserWords(
      number: UInt64, from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
    ) -> Bool {
      performCopy(
        state: state, hook: "numbered", number: number, address: address,
        destination: destination, copyMode: copyMode, tailBase: tailBase)
    }

    mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
      let copy = Array(words)
      state.invocations.append(ObservedInvokeEvent(number: number, words: copy))
      return resultWords(mode: resultMode, number: number, words: copy).callResult
    }
  }

  struct LegacyProvider: CallProvider {
    let state: DispatchProbeState
    let arity: UInt32?
    let copyMode: UInt8
    let resultMode: UInt8
    let tailBase: UInt64

    func argumentCount(for number: UInt64) -> UInt32? {
      state.argumentQueries.append(number)
      return arity
    }

    mutating func copyUserWords(
      from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
    ) -> Bool {
      performCopy(
        state: state, hook: "legacy", number: UInt64.max, address: address,
        destination: destination, copyMode: copyMode, tailBase: tailBase)
    }

    mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
      let copy = Array(words)
      state.invocations.append(ObservedInvokeEvent(number: number, words: copy))
      return resultWords(mode: resultMode, number: number, words: copy).callResult
    }
  }

  static func chooseISA(_ byte: UInt8) -> CallISA {
    [.aarch64, .x64, .rv64][Int(byte % 3)]
  }

  static func chooseNumber(_ shape: UInt8, _ word: UInt64) -> UInt64 {
    switch shape % 16 {
    case 0: return TarwinCall.processExit
    case 1: return TarwinCall.channelWrite
    case 2: return TarwinCall.threadYield
    case 3: return TarwinCall.objectWait
    case 4: return TarwinCall.virtualMachineCreate
    case 5: return TarwinCall.deviceRootChange
    case 6: return TarwinCall.powerSleep
    case 7: return TarwinCall.handleClose
    case 8: return 0
    case 9: return 136
    case 10: return 65_535
    case 11: return 66_000
    case 12: return UInt64.max
    case 13: return word
    case 14: return word & 0xffff
    default: return word | 1
    }
  }

  static func arity(for byte: UInt8, capacity: Int) -> UInt32? {
    if byte & 0x80 != 0 { return nil }
    let cap = UInt32(capacity)
    switch byte % 12 {
    case 0: return 0
    case 1: return 1
    case 2: return cap == 0 ? 0 : cap - 1
    case 3: return cap
    case 4: return cap + 1
    case 5: return cap + 2
    case 6: return 12
    case 7: return 24
    case 8: return 64
    case 9: return UInt32(byte & 0x7f)
    default: return UInt32((byte & 0x7f) % (UInt8(cap) + 3))
    }
  }

  static func scratchCount(for byte: UInt8, capacity: Int) -> Int {
    let values = [0, 1, max(0, capacity - 1), capacity, capacity + 1, 12, 24, 32]
    return values[Int(byte) % values.count]
  }

  static func instructionAddress(isa: CallISA, savedPC: UInt64) -> UInt64? {
    switch isa {
    case .aarch64:
      guard savedPC >= 4, savedPC & 3 == 0 else { return nil }
      return savedPC - 4
    case .x64:
      guard savedPC >= 2 else { return nil }
      return savedPC - 2
    case .rv64:
      guard savedPC & 1 == 0 else { return nil }
      return savedPC
    }
  }

  static func originValid(isa: CallISA, savedPC: UInt64) -> Bool {
    guard let instruction = instructionAddress(isa: isa, savedPC: savedPC) else { return false }
    let width: UInt64 = isa == .x64 ? 2 : 4
    guard instruction >= library.lowerBound, instruction < library.upperBound else { return false }
    return width <= library.upperBound - instruction
  }

  static func chooseSavedPC(_ shape: UInt8, isa: CallISA, entropy: UInt64) -> UInt64 {
    let width: UInt64 = isa == .x64 ? 2 : 4
    let firstInstruction = library.lowerBound
    let lastInstruction = library.upperBound - width
    let firstValid = isa == .rv64 ? firstInstruction : firstInstruction + width
    let lastValid = isa == .rv64 ? lastInstruction : lastInstruction + width
    switch shape % 12 {
    case 0, 1: return firstValid
    case 2: return lastValid
    case 3: return firstInstruction
    case 4: return library.upperBound
    case 5: return 0
    case 6: return UInt64.max
    case 7: return firstValid + 1
    case 8: return library.lowerBound == 0 ? 0 : library.lowerBound - width
    case 9: return lastValid + width
    case 10: return firstValid &+ (entropy % 0x1000)
    default: return entropy
    }
  }

  static func chooseTailAddress(_ shape: UInt8, entropy: UInt64, bytes: UInt64) -> UInt64 {
    let valid = user.lowerBound + 0x80
    let endValid = user.upperBound - bytes
    switch shape % 12 {
    case 0, 1: return valid
    case 2: return user.lowerBound
    case 3: return endValid
    case 4: return valid + 1
    case 5: return user.lowerBound - 8
    case 6: return user.upperBound
    case 7: return endValid + 8
    case 8: return UInt64.max - 7
    case 9: return 0
    case 10: return user.lowerBound + (entropy % 0x8000) & ~7
    default: return entropy
    }
  }

  static func refusal(_ code: UInt32) -> DispatchResultWords {
    DispatchResultWords(
      status: code == 0 ? 0 : UInt64(code) | (UInt64(1) << 32), detail: 0, first: 0, second: 0)
  }

  static func observed(_ exiting: Bool, _ number: UInt64, _ words: [UInt64]) -> ObservedCallEvent {
    ObservedCallEvent(exiting: exiting, number: number, words: words)
  }

  static func refuseExpectation(
    number: UInt64, code: UInt32, gathered: [UInt64], queries: [UInt64],
    copies: [ObservedCopyEvent], registerWords: [UInt64], copyHook: String?
  ) -> DispatchExpectation {
    let result = refusal(code)
    return DispatchExpectation(
      outcome: .returned(result),
      events: [observed(false, number, gathered), observed(true, number, gathered)],
      argumentQueries: queries,
      copies: copies,
      invocations: [],
      registerWordsInScratch: registerWords,
      originValid: true,
      copyShouldRun: !copies.isEmpty,
      copyHook: copyHook)
  }

  static func expect(
    isa: CallISA, savedPC: UInt64, number: UInt64, arity: UInt32?, scratchCount: Int,
    registers initialRegisters: [UInt64], tailAddress: UInt64, tailBase: UInt64,
    copyMode: UInt8, resultMode: UInt8, legacyProvider: Bool
  ) -> DispatchExpectation {
    guard originValid(isa: isa, savedPC: savedPC) else {
      return DispatchExpectation(
        outcome: .terminateBadOrigin, events: [], argumentQueries: [], copies: [], invocations: [],
        registerWordsInScratch: [], originValid: false, copyShouldRun: false, copyHook: nil)
    }

    var registers = initialRegisters
    let capacity = isa == .aarch64 ? 8 : isa == .x64 ? 6 : 7
    let empty = DispatchExpectation(
      outcome: .returned(refusal(1)), events: [], argumentQueries: [], copies: [], invocations: [],
      registerWordsInScratch: [], originValid: true, copyShouldRun: false, copyHook: nil)
    guard TarwinCall.isAssigned(number) else {
      return refuseExpectation(
        number: number, code: 1, gathered: [], queries: [], copies: [],
        registerWords: [], copyHook: nil)
    }
    guard let slots = arity else {
      return refuseExpectation(
        number: number, code: 10, gathered: [], queries: [number], copies: [],
        registerWords: [], copyHook: nil)
    }
    let n = Int(slots)
    guard n <= scratchCount else {
      return refuseExpectation(
        number: number, code: 90, gathered: [], queries: [number], copies: [],
        registerWords: [], copyHook: nil)
    }
    guard n <= 1_000_000 else { return empty }
    let count = n > capacity ? capacity - 1 : n
    if count != n, count < registers.count { registers[count] = tailAddress }
    let gathered = Array(registers[..<count])
    var words = gathered
    var copies: [ObservedCopyEvent] = []
    let hook = legacyProvider ? "legacy" : "numbered"
    if count != n {
      let tailWords = n - count
      let bytes = UInt64(tailWords) * 8
      let tailInRange = bytes != 0 && bytes & 7 == 0 && tailAddress & 7 == 0
        && tailAddress >= user.lowerBound && tailAddress < user.upperBound
        && bytes <= user.upperBound - tailAddress
      if tailInRange {
        copies.append(ObservedCopyEvent(
          hook: hook, number: legacyProvider ? UInt64.max : number,
          address: tailAddress, words: tailWords))
      }
      guard tailInRange else {
        return refuseExpectation(
          number: number, code: 1, gathered: gathered, queries: [number], copies: [],
          registerWords: gathered, copyHook: nil)
      }
      guard copyMode % 4 <= 1 else {
        return refuseExpectation(
          number: number, code: 1, gathered: gathered, queries: [number], copies: copies,
          registerWords: gathered, copyHook: hook)
      }
      for index in 0..<tailWords { words.append(copyPayload(tailBase: tailBase, index: index)) }
    }

    let result = resultWords(mode: resultMode, number: number, words: words)
    let outcome: DispatchOutcome = number == TarwinCall.processExit && result.status == 0
      ? .stopCaller : .returned(result)
    return DispatchExpectation(
      outcome: outcome,
      events: [observed(false, number, words), observed(true, number, words)],
      argumentQueries: [number],
      copies: copies,
      invocations: [ObservedInvokeEvent(number: number, words: words)],
      registerWordsInScratch: gathered,
      originValid: true,
      copyShouldRun: !copies.isEmpty,
      copyHook: copies.isEmpty ? nil : hook)
  }

  static func run<P: CallProvider>(
    isa: CallISA, savedPC: UInt64, number: UInt64, registers: [UInt64],
    scratchCount: Int, provider: inout P, observer: inout DispatchObserver
  ) -> (DispatchOutcome, [UInt64]) {
    var callRegisters = CallRegisters()
    for index in 0..<min(8, registers.count) { callRegisters[index] = registers[index] }
    var scratchStorage = [UInt64](repeating: 0xdead_beef_dead_beef, count: max(1, scratchCount))
    return scratchStorage.withUnsafeMutableBufferPointer { whole in
      let scratch = UnsafeMutableBufferPointer(rebasing: whole[..<scratchCount])
      let result = dispatchCall(
        isa: isa, savedPC: savedPC, libraryCode: library, userRange: user,
        number: number, registers: callRegisters, scratch: scratch,
        provider: &provider, observer: &observer)
      let outcome: DispatchOutcome
      switch result {
      case .terminateBadOrigin: outcome = .terminateBadOrigin
      case .stopCaller: outcome = .stopCaller
      case .returned(let reply): outcome = .returned(DispatchResultWords(reply))
      }
      return (outcome, Array(whole))
    }
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let isa = chooseISA(reader.u8())
    let pcShape = reader.u8()
    let numberShape = reader.u8()
    let arityByte = reader.u8()
    let scratchByte = reader.u8()
    let copyMode = reader.u8()
    let resultMode = reader.u8()
    let tailShape = reader.u8()
    let providerShape = reader.u8()
    _ = reader.u8()
    let numberWord = reader.u64()
    let tailBase = reader.u64()
    var registers = (0..<8).map { _ in reader.u64() }

    let capacity = isa.argumentCount
    let arity = arity(for: arityByte, capacity: capacity)
    let scratchCount = scratchCount(for: scratchByte, capacity: capacity)
    let number = chooseNumber(numberShape, numberWord)
    let savedPC = chooseSavedPC(pcShape, isa: isa, entropy: numberWord ^ tailBase)
    let provisionalN = Int(arity ?? 0)
    let provisionalCount = provisionalN > capacity ? capacity - 1 : provisionalN
    let tailWords = max(0, provisionalN - provisionalCount)
    let tailBytes = UInt64(tailWords) * 8
    let tailAddress = chooseTailAddress(tailShape, entropy: tailBase, bytes: tailBytes)
    if provisionalN > capacity, provisionalCount < registers.count {
      registers[provisionalCount] = tailAddress
    }
    let legacyProvider = providerShape & 1 != 0
    let expected = expect(
      isa: isa, savedPC: savedPC, number: number, arity: arity, scratchCount: scratchCount,
      registers: registers, tailAddress: tailAddress, tailBase: tailBase,
      copyMode: copyMode, resultMode: resultMode, legacyProvider: legacyProvider)

    let state = DispatchProbeState()
    var observer = DispatchObserver()
    let actual: DispatchOutcome
    let scratchAfter: [UInt64]
    if legacyProvider {
      var provider = LegacyProvider(
        state: state, arity: arity, copyMode: copyMode, resultMode: resultMode, tailBase: tailBase)
      (actual, scratchAfter) = run(
        isa: isa, savedPC: savedPC, number: number, registers: registers,
        scratchCount: scratchCount, provider: &provider, observer: &observer)
    } else {
      var provider = NumberedProvider(
        state: state, arity: arity, copyMode: copyMode, resultMode: resultMode, tailBase: tailBase)
      (actual, scratchAfter) = run(
        isa: isa, savedPC: savedPC, number: number, registers: registers,
        scratchCount: scratchCount, provider: &provider, observer: &observer)
    }

    var evaluation = FuzzEvaluation(outcome: "dispatch")
    evaluation.edge("isa:\(isa == .aarch64 ? 0 : isa == .x64 ? 1 : 2)")
    evaluation.edge("origin:\(expected.originValid)")
    evaluation.edge("assigned:\(TarwinCall.isAssigned(number))")
    evaluation.edge("arity:\(arity.map { min(Int($0), capacity + 2) } ?? -1)")
    evaluation.edge("scratch:\(scratchCount)")
    evaluation.edge("copy-mode:\(copyMode % 4)")
    evaluation.edge("provider:\(legacyProvider ? "legacy" : "numbered")")
    evaluation.edge(state.copies.isEmpty ? "copy:none" : state.invocations.isEmpty ? "copy:failed" : "copy:succeeded")

    evaluation.require(actual == expected.outcome, "result-differs")
    evaluation.require(observer.events == expected.events, "observer-events-differ")
    evaluation.require(state.argumentQueries == expected.argumentQueries,
      "argument-query-count-differs")
    evaluation.require(state.copies == expected.copies, "copy-arguments-differ")
    evaluation.require(state.invocations == expected.invocations, "invocation-count-differs")

    if !expected.originValid {
      evaluation.require(actual == .terminateBadOrigin, "bad-origin-not-terminated")
      evaluation.require(observer.events.isEmpty, "origin-observed")
      evaluation.require(state.argumentQueries.isEmpty && state.copies.isEmpty
        && state.invocations.isEmpty, "origin-provider-ran")
    }
    if expected.originValid && !TarwinCall.isAssigned(number) {
      evaluation.require(state.argumentQueries.isEmpty, "unassigned-provider-ran")
      evaluation.require(state.copies.isEmpty, "unassigned-copy-ran")
    }
    if arity == nil, TarwinCall.isAssigned(number), expected.originValid {
      evaluation.require(state.invocations.isEmpty, "missing-provider-invoked")
    }
    if let slots = arity, Int(slots) > scratchCount {
      evaluation.require(state.copies.isEmpty, "small-scratch-copy-ran")
      evaluation.require(state.invocations.isEmpty, "small-scratch-invoked")
    }
    if expected.copyShouldRun {
      evaluation.require(!state.copies.isEmpty, "tail-copy-missing")
      evaluation.require(state.copies.first?.hook == expected.copyHook, "copy-hook-kind-differs")
    }
    if !expected.copyShouldRun, provisionalN > capacity {
      evaluation.require(state.copies.isEmpty, "invalid-tail-copy-ran")
    }
    for index in 0..<min(expected.registerWordsInScratch.count, scratchAfter.count) {
      evaluation.require(scratchAfter[index] == expected.registerWordsInScratch[index],
        "scratch-register-words-differ")
    }

    if observer.events.count == 2 {
      evaluation.require(!observer.events[1].exiting || observer.events[0].exiting == false,
        "observer-exit-before-entry")
    }
    if number == TarwinCall.processExit,
      case .returned(let reply) = actual, reply.status == 0
    {
      evaluation.fail("exit-not-stopped")
    }
    if actual == .stopCaller {
      evaluation.require(number == TarwinCall.processExit, "nonexit-stopped")
    }
    if case .returned(let reply) = actual {
      if case .returned(let wanted) = expected.outcome {
        evaluation.require(reply == wanted, "refusal-status-differs")
      }
    }
    if !state.invocations.isEmpty {
      evaluation.require(state.invocations[0].words == expected.invocations.first?.words,
        "argument-words-differ")
    }
    evaluation.edge("outcome:\(actual == .terminateBadOrigin ? "terminate" : actual == .stopCaller ? "stop" : "return")")
    return evaluation
  }

  public static func seeds() -> [[UInt8]] {
    func seed(
      isa: UInt8, pc: UInt8, number: UInt8, arity: UInt8, scratch: UInt8,
      copy: UInt8, result: UInt8, tail: UInt8, provider: UInt8,
      numberWord: UInt64 = 0, tailBase: UInt64 = 0x7171, registers: [UInt64] = []
    ) -> [UInt8] {
      var writer = FuzzWriter()
      for byte in [isa, pc, number, arity, scratch, copy, result, tail, provider, 0] {
        writer.u8(byte)
      }
      writer.u64(numberWord)
      writer.u64(tailBase)
      for index in 0..<8 {
        writer.u64(index < registers.count ? registers[index] : UInt64(0x5000 + index))
      }
      return writer.bytes
    }

    let arguments = [UInt64(11), 22, 33, 44, 55, 66, 77, 88]
    var out: [[UInt8]] = []
    for isa in UInt8(0)...2 {
      // A register-only valid call, a tail-valid call, and process exit.
      out.append(seed(
        isa: isa, pc: 0, number: 1, arity: 1, scratch: 4, copy: 0, result: 0,
        tail: 0, provider: 0, registers: arguments))
      out.append(seed(
        isa: isa, pc: 0, number: 2, arity: 4, scratch: 5, copy: 0, result: 1,
        tail: 0, provider: 0, registers: arguments))
      out.append(seed(
        isa: isa, pc: 0, number: 0, arity: 0, scratch: 3, copy: 0, result: 0,
        tail: 0, provider: 1, registers: arguments))
      // Both copy-hook implementations, refused copies, and malformed tails.
      out.append(seed(
        isa: isa, pc: 0, number: 3, arity: 4, scratch: 5, copy: 2, result: 1,
        tail: 0, provider: 0, registers: arguments))
      out.append(seed(
        isa: isa, pc: 0, number: 3, arity: 4, scratch: 5, copy: 3, result: 1,
        tail: 0, provider: 1, registers: arguments))
      out.append(seed(
        isa: isa, pc: 0, number: 3, arity: 4, scratch: 5, copy: 0, result: 1,
        tail: 4, provider: 0, registers: arguments))
      // Origin, assignment, provider and scratch refusals.
      out.append(seed(
        isa: isa, pc: 9, number: 1, arity: 1, scratch: 4, copy: 0, result: 0,
        tail: 0, provider: 0, registers: arguments))
      out.append(seed(
        isa: isa, pc: 0, number: 8, arity: 1, scratch: 4, copy: 0, result: 0,
        tail: 0, provider: 0, registers: arguments))
      out.append(seed(
        isa: isa, pc: 0, number: 1, arity: 0x81, scratch: 4, copy: 0, result: 0,
        tail: 0, provider: 0, registers: arguments))
      out.append(seed(
        isa: isa, pc: 0, number: 1, arity: 8, scratch: 0, copy: 0, result: 0,
        tail: 0, provider: 0, registers: arguments))
    }
    return out
  }
}
