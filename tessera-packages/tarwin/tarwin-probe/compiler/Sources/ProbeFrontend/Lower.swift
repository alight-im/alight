import ProbeAnalysis
import TarwinProbe

// Lowering a compiled probe module to the verifier's term graph (§27.2).
//
// Only code the entry point can reach is judged. Each reachable function
// becomes one term: its blocks' instructions as weighted leaves, a `choice`
// at every branch and a `counted` term for every loop whose header count is
// proven. Anything the profile forbids becomes the matching forbidden term
// and a finding that names the function and line, so the graph alone is
// enough to refuse the probe and the finding says why.

/// The symbol every probe module exports: `(context lanes) -> verdict word`.
public let probeEntrySymbol = "tarwin_probe_entry"

public enum ProbeRefusal: Sendable, Equatable {
  case assembly, targetIntrinsic, rawPointerConversion, unmanagedInstruction
  case heapAllocation, indirectCall, recursion
  /// A loop whose header count has no proof, or control flow with a cycle
  /// that has more than one entry.
  case unprovenLoop
  /// A memory access that is not proven inside a stack slot, a constant or
  /// the hook context, or a write to the context.
  case memoryAccess
  /// A call to something that is neither in the module nor a kernel helper.
  case unresolvedCall
  /// A helper called with a map, offset or width that is not a constant, or
  /// an element index with no proven range.
  case helperArgument
  /// The entry can return a word that is not a verdict.
  case verdict
  case stackBudget
  /// An instruction or type outside the verified subset.
  case unsupported
  /// A function compiled outside the probe code model (PR-044): it may use
  /// floating-point or vector registers, or on x64 the red zone.
  case codeModel
}

public struct ProbeFinding: Sendable, Equatable {
  public let refusal: ProbeRefusal
  public let function: String
  /// Line of the module text, 1-based.
  public let line: Int
}

public enum ProbeFrontendError: Error, Equatable {
  case syntax(line: Int)
  /// The module was compiled for another architecture.
  case architecture
  /// No entry point of the expected shape.
  case entry
}

public struct ProbeLowering {
  public let terms: [ProbeTerm]
  public let findings: [ProbeFinding]
  /// Stack the deepest call chain can hold in its own slots.
  public let stackBytes: UInt64
}

public enum ProbeFrontendLimit {
  /// Bytes of stack slots along the deepest call chain.
  public static let stackBytes: UInt64 = 4096
}

private func term(for refusal: ProbeRefusal) -> ProbeTerm {
  switch refusal {
  case .assembly: return .assembly
  case .targetIntrinsic: return .targetIntrinsic
  case .rawPointerConversion: return .rawPointerConversion
  case .unmanagedInstruction: return .unmanagedInstruction
  case .heapAllocation: return .heapAllocation
  case .indirectCall: return .indirectCall
  case .recursion: return .recursiveCall
  case .unprovenLoop: return .unprovenLoop
  case .memoryAccess, .unresolvedCall, .helperArgument, .verdict, .stackBudget, .unsupported,
    .codeModel:
    return .unsupported
  }
}

/// Whether a function with these attributes is inside the probe code model
/// for `architecture` (PR-044): its target features rule out every register
/// a hit does not own, and on x64 it keeps no red zone. A function without
/// attributes has the target's defaults, which include those registers.

/// Whether the module carries the control-flow facts the exact backend must
/// lower into object compatibility properties. These are semantic LLVM module
/// flags, not compile-command evidence: the backend consumes them from the
/// verified byte string, so verification has to require them before that byte
/// string is admitted as probe input.
func insideControlFlowModule(_ module: IRModule, _ architecture: ProbeArchitecture) -> Bool {
  switch architecture {
  case .aarch64:
    // Return signing is function-attribute/machine-instruction evidence.
    return true
  case .x64:
    return module.controlFlowBranch && module.controlFlowReturn
  case .rv64:
    return module.controlFlowBranch && module.controlFlowReturn
      && module.controlFlowBranchLabelScheme == "unlabeled"
  }
}

func insideCodeModel(_ group: IRAttributeGroup?, _ architecture: ProbeArchitecture) -> Bool {
  guard let group, let features = group.features else { return false }
  var enabled: Set<Substring> = []
  var disabled: Set<Substring> = []
  for feature in features {
    if feature.hasPrefix("+") { enabled.insert(feature.dropFirst()) }
    if feature.hasPrefix("-") { disabled.insert(feature.dropFirst()) }
  }
  let forbidden: [Substring]
  switch architecture {
  case .aarch64: forbidden = ["fp-armv8", "neon"]
  case .x64:
    guard group.noRedZone else { return false }
    forbidden = ["sse", "sse2", "mmx", "avx"]
  case .rv64: forbidden = ["f", "d", "v"]
  }
  for feature in forbidden where !disabled.contains(feature) || enabled.contains(feature) {
    return false
  }
  // Nothing that implies them either.
  let vector: [Substring]
  switch architecture {
  case .aarch64: vector = ["sve", "sve2", "sme", "fullfp16"]
  case .x64: vector = ["sse3", "ssse3", "sse4.1", "sse4.2", "avx2", "avx512f", "fma", "f16c"]
  case .rv64: vector = ["q", "zfh", "zfhmin", "zve32x", "zve64x", "zfinx", "zdinx"]
  }
  for feature in vector where enabled.contains(feature) { return false }
  if architecture == .rv64 {
    // Forward and backward control-flow integrity are part of the probe code
    // model, not optional machine conveniences. LLVM spells both extensions
    // with the experimental prefix while they are ratified in that form;
    // accept the nonexperimental spelling as well so the verifier is not
    // tied to one toolchain's transition point. An explicit disable of either
    // spelling always loses to the other spelling's enable: the target attrs
    // are ordered compiler evidence, not a place for ambiguous interpretation.
    func controlFlowFeature(_ stable: Substring) -> Bool {
      let experimental = Substring("experimental-" + String(stable))
      return (enabled.contains(stable) || enabled.contains(experimental))
        && !disabled.contains(stable) && !disabled.contains(experimental)
    }
    guard controlFlowFeature("zicfilp"), controlFlowFeature("zicfiss") else { return false }
  }
  return true
}

func tripleMatches(_ triple: String, _ architecture: ProbeArchitecture) -> Bool {
  switch architecture {
  case .aarch64: return triple.hasPrefix("aarch64-") || triple.hasPrefix("arm64-")
  case .x64: return triple.hasPrefix("x86_64-")
  case .rv64: return triple.hasPrefix("riscv64")
  }
}

private let heapNames: Set<String> = [
  "malloc", "calloc", "realloc", "posix_memalign", "aligned_alloc", "swift_slowAlloc",
  "swift_allocObject", "swift_allocBox", "swift_initStackObject", "swift_allocEmptyBox",
]
private let unmanagedNames: Set<String> = [
  "free", "swift_retain", "swift_release", "swift_retain_n", "swift_release_n",
  "swift_bridgeObjectRetain", "swift_bridgeObjectRelease", "swift_slowDealloc",
  "swift_deallocObject", "swift_deallocClassInstance", "swift_once", "swift_isUniquelyReferenced",
  "swift_isUniquelyReferenced_native", "swift_unownedRetain", "swift_unownedRelease",
]
private let scalarIntrinsics = [
  "llvm.uadd.with.overflow.", "llvm.usub.with.overflow.", "llvm.umul.with.overflow.",
  "llvm.sadd.with.overflow.", "llvm.ssub.with.overflow.", "llvm.smul.with.overflow.",
  "llvm.umin.", "llvm.umax.", "llvm.smin.", "llvm.smax.", "llvm.abs.", "llvm.bswap.",
  "llvm.ctpop.", "llvm.ctlz.", "llvm.cttz.", "llvm.fshl.", "llvm.fshr.", "llvm.bitreverse.",
  "llvm.uadd.sat.", "llvm.usub.sat.", "llvm.sadd.sat.", "llvm.ssub.sat.",
]
private let silentIntrinsics = [
  "llvm.lifetime.", "llvm.assume", "llvm.experimental.noalias.scope.decl", "llvm.donothing",
]
private let targetIntrinsics = ["llvm.aarch64.", "llvm.arm.", "llvm.x86.", "llvm.riscv."]

// Conservative native-instruction weights (decision PR-036): the most
// instructions any of the three back ends spends on one instruction of each
// kind, counting constant materialisation and a spill for every operand.
private enum Weight {
  static let operand: UInt64 = 5
  static let function: UInt64 = 64
  static let intrinsic: UInt64 = 48
  static let call: UInt64 = 8

  static func of(_ instruction: IRInstruction) -> UInt64 {
    let operands = UInt64(instruction.operands.count) * operand + 1
    switch instruction.kind {
    case .binary(let operation):
      switch operation {
      case .udiv, .sdiv, .urem, .srem: return operands + 6
      default: return operands + 2
      }
    case .compare: return operands + 3
    case .cast: return operands + 2
    case .select: return operands + 4
    case .phi: return 8
    case .freeze, .extractValue: return 2
    case .insertValue: return operands + 2
    case .call: return operands + call
    case .load, .store: return operands + 3
    case .alloca: return 4
    case .elementPointer: return operands + 3 * UInt64(instruction.operands.count)
    case .ret: return operands + 4
    case .branch: return 1
    case .conditionalBranch: return operands + 3
    case .switchBranch: return 2 * UInt64(instruction.targets.count) + 8
    case .unreachable, .unsupported: return 1
    }
  }
}

struct ProbeLowerer {
  let module: IRModule
  let maps: [ProbeMapShape]
  let architecture: ProbeArchitecture
  var terms: [ProbeTerm] = []
  var findings: [ProbeFinding] = []
  private var units: [Int] = []
  /// Root term and stack need of each lowered function, by function index.
  private var roots: [Int: Int] = [:]
  private var stack: [Int: UInt64] = [:]
  /// Verdict kinds each function can return: bit k for kind k, bit 7 for a
  /// word that is no verdict.
  private var verdicts: [Int: UInt8] = [:]

  init(_ module: IRModule, _ maps: [ProbeMapShape], _ architecture: ProbeArchitecture) {
    self.module = module
    self.maps = maps
    self.architecture = architecture
  }

  // MARK: Terms

  private mutating func add(_ term: ProbeTerm) -> Int {
    terms.append(term)
    return terms.count - 1
  }

  /// A term that costs exactly `weight`, built from shared doubling units.
  private mutating func weight(_ weight: UInt64) -> Int {
    var result = -1
    var bit = 0
    var rest = weight == 0 ? 1 : weight
    while rest != 0 {
      if units.count <= bit {
        let unit =
          bit == 0
          ? add(.definedScalar)
          : add(.sequence(Edges(a: units[bit - 1], b: units[bit - 1])))
        units.append(unit)
      }
      if rest & 1 == 1 {
        result = result < 0 ? units[bit] : add(.sequence(Edges(a: result, b: units[bit])))
      }
      rest >>= 1
      bit += 1
    }
    return result
  }

  private mutating func sequence(_ a: Int, _ b: Int) -> Int { add(.sequence(Edges(a: a, b: b))) }

  private mutating func choice(_ alternatives: [Int]) -> Int {
    var result = alternatives[0]
    for other in alternatives.dropFirst() { result = add(.choice(Edges(a: result, b: other))) }
    return result
  }

  private mutating func refuse(_ refusal: ProbeRefusal, _ function: IRFunction, _ line: Int) -> Int {
    findings.append(ProbeFinding(refusal: refusal, function: function.name, line: line))
    return add(term(for: refusal))
  }

  // MARK: Module

  /// Lower everything the entry reaches; the last term is the probe.
  mutating func lower(entry: Int) -> UInt64 {
    // Callees before callers, without recursing on the host stack.
    var state: [Int: UInt8] = [entry: 1]
    var callees: [Int: [Int]] = [entry: called(by: entry)]
    var pending: [(Int, Int)] = [(entry, 0)]
    while let (function, position) = pending.last {
      let list = callees[function] ?? []
      if position < list.count {
        pending[pending.count - 1].1 += 1
        let callee = list[position]
        if state[callee] == nil {
          state[callee] = 1
          callees[callee] = called(by: callee)
          pending.append((callee, 0))
        }
      } else {
        state[function] = 2
        pending.removeLast()
        lower(function: function)
      }
    }
    var root = roots[entry]!
    let returned = verdicts[entry] ?? 0x80
    let function = module.functions[entry]
    if returned & 0x80 != 0 { root = sequence(root, refuse(.verdict, function, function.line)) }
    if !insideControlFlowModule(module, architecture) {
      root = sequence(root, refuse(.codeModel, function, function.line))
    }
    // Every function the entry reaches is in the image, so each has to be
    // compiled under the probe code model.
    for reached in state.keys.sorted() {
      let function = module.functions[reached]
      let group = function.attributes.flatMap { module.attributeGroups[$0] }
      if !insideCodeModel(group, architecture) {
        root = sequence(root, refuse(.codeModel, function, function.line))
      }
    }
    let effects: [ProbeEffect] = [.pass, .drop, .redirect, .mark]
    for (index, effect) in effects.enumerated() where returned & (1 << UInt8(index + 1)) != 0 {
      root = sequence(root, add(.helper(effect)))
    }
    let bytes = stack[entry] ?? 0
    if bytes > ProbeFrontendLimit.stackBytes {
      root = sequence(root, refuse(.stackBudget, function, function.line))
    }
    return bytes
  }

  private func called(by index: Int) -> [Int] {
    var seen: Set<Int> = []
    var list: [Int] = []
    for block in module.functions[index].blocks {
      for instruction in block.instructions {
        if case .call(.direct(let name)) = instruction.kind, !heapNames.contains(name),
          !unmanagedNames.contains(name), let callee = module.functionIndex[name],
          seen.insert(callee).inserted
        {
          list.append(callee)
        }
      }
    }
    return list
  }

  // MARK: Function

  private mutating func lower(function index: Int) {
    let function = module.functions[index]
    var analysis = FunctionAnalysis(module, function)
    let flow = analysis.flow
    guard flow.reducible else {
      roots[index] = refuse(.unprovenLoop, function, function.line)
      verdicts[index] = 0x80
      return
    }
    var slots: UInt64 = 0
    var deepest: UInt64 = 0
    var returned: UInt8 = 0
    var entered = [Int](repeating: -1, count: function.blocks.count)
    var exit = -1

    func region(_ block: Int, in loop: Int) -> Bool? {
      // true: runs next inside this region; false: leaves it or ends a round.
      var outer = loop
      while outer >= 0 {
        if flow.loops[outer].header == block { return false }
        outer = flow.loops[outer].parent
      }
      let inner = flow.innermost[block]
      if inner == loop { return true }
      if inner >= 0, flow.loops[inner].header == block, flow.loops[inner].parent == loop {
        return true
      }
      return false
    }

    for block in flow.reversePostorder.reversed() {
      var load: UInt64 = 0
      var special: [Int] = []
      for instruction in function.blocks[block].instructions {
        judge(
          instruction, block, index, &analysis, &load, &special, &slots, &deepest, &returned)
      }
      // Falling off the end of a block would run whatever follows it in
      // the image, so the only block without a successor or a return is one
      // that traps first.
      let listed = function.blocks[block].instructions
      if let last = listed.last, last.kind == .unreachable {
        var trapped = false
        if listed.count >= 2, case .call(.direct(let name)) = listed[listed.count - 2].kind {
          trapped = name == "llvm.trap" || name == "llvm.ubsantrap"
        }
        if !trapped { special.append(refuse(.unsupported, function, last.line)) }
      } else if let last = listed.last, !isTerminator(last.kind), last.kind != .unsupported {
        special.append(refuse(.unsupported, function, last.line))
      }
      var body = weight(load)
      for one in special { body = sequence(body, one) }

      let loop = flow.innermost[block]
      var alternatives: [Int] = []
      var ends = false
      for next in flow.successors[block] {
        if region(next, in: loop) == true, entered[next] >= 0 {
          alternatives.append(entered[next])
        } else {
          ends = true
        }
      }
      if !alternatives.isEmpty {
        if ends {
          if exit < 0 { exit = weight(1) }
          alternatives.append(exit)
        }
        body = sequence(body, choice(alternatives))
      }
      guard loop >= 0, flow.loops[loop].header == block else {
        entered[block] = body
        continue
      }
      // A loop header: the body above is one round; the loop is that round
      // counted, then whichever way out costs most.
      var node: Int
      if let bound = analysis.loopBounds[loop] {
        node = add(.counted(Bound(body: body, bound: bound)))
      } else {
        let line = function.blocks[block].instructions.first?.line ?? function.line
        node = sequence(body, refuse(.unprovenLoop, function, line))
      }
      let parent = flow.loops[loop].parent
      var ways: [Int] = []
      var seen: Set<Int> = []
      for member in flow.loops[loop].blocks {
        for next in flow.successors[member] where !flow.contains(loop, next) {
          if region(next, in: parent) == true, entered[next] >= 0,
            seen.insert(entered[next]).inserted
          {
            ways.append(entered[next])
          }
        }
      }
      if !ways.isEmpty { node = sequence(node, choice(ways)) }
      entered[block] = node
    }
    roots[index] = sequence(weight(Weight.function), entered[0])
    let (total, overflow) = slots.addingReportingOverflow(deepest)
    stack[index] = overflow ? UInt64.max : total
    verdicts[index] = returned
  }

  // MARK: Instructions

  private func plain(_ type: IRType) -> Bool {
    switch module.resolved(type) {
    case .void, .pointer: return true
    case .integer(let bits): return bits <= 64
    case .structure(let fields, _):
      return fields.count <= 4
        && fields.allSatisfy {
          if case .integer(let bits) = module.resolved($0) { return bits <= 64 }
          return false
        }
    default: return false
    }
  }

  /// Integer-register words one argument occupies under the target's ordinary
  /// procedural ABI. Probe values are words, pointers or small aggregates of
  /// words; unsupported types contribute nothing here because they are refused
  /// independently rather than admitted with an optimistic stack bound.
  private func argumentRegisterWords(_ type: IRType) -> UInt64 {
    switch module.resolved(type) {
    case .void: return 0
    case .pointer, .integer(_): return 1
    case .structure(let fields, _):
      var total: UInt64 = 0
      for field in fields {
        let (next, overflow) = total.addingReportingOverflow(argumentRegisterWords(field))
        if overflow { return UInt64.max }
        total = next
      }
      return total
    default: return 0
    }
  }

  /// Bytes a call leaves on the interrupted kernel stack while its callee is
  /// active. The front end proves an IR-level frame bound, but that proof is
  /// incomplete if it ignores arguments that do not fit in the target ABI's
  /// integer registers: those bytes are emitted in the probe's frame even
  /// though no IR `alloca` names them. x64's System V ABI has six integer
  /// argument registers; AArch64 and RV64 have eight. Using the smaller
  /// register count is conservative for Swift internal calls whose convention
  /// may use more registers, and exact for the extern helper entry points.
  /// Every target keeps the public-call stack sixteen-byte aligned, so an
  /// odd number of spilled words also occupies its alignment padding.
  private func outgoingArgumentBytes(_ types: [IRType]) -> UInt64 {
    let registers: UInt64 = architecture == .x64 ? 6 : 8
    var words: UInt64 = 0
    for type in types {
      let (next, overflow) = words.addingReportingOverflow(argumentRegisterWords(type))
      if overflow { return UInt64.max }
      words = next
    }
    guard words > registers else { return 0 }
    let spilled = words - registers
    let (bytes, overflow) = spilled.multipliedReportingOverflow(by: 8)
    if overflow { return UInt64.max }
    let alignment: UInt64 = 16
    let remainder = bytes % alignment
    guard remainder != 0 else { return bytes }
    let (aligned, alignmentOverflow) = bytes.addingReportingOverflow(alignment - remainder)
    return alignmentOverflow ? UInt64.max : aligned
  }

  /// Saturating addition of a call's outgoing argument bytes and the stack
  /// need of the callee beneath them. An x64 `call` also writes its return
  /// address below the outgoing arguments; AArch64 and RV64 leave the return
  /// address in a link register, so their direct ABI-visible addition is zero.
  /// Tail calls need no such slot, but retaining it here is a conservative
  /// bound while the verifier does not depend on backend tail-call selection.
  private func activeCallStack(outgoing: UInt64, callee: UInt64) -> UInt64 {
    let (withArguments, argumentOverflow) = outgoing.addingReportingOverflow(callee)
    if argumentOverflow { return UInt64.max }
    let returnSlot: UInt64 = architecture == .x64 ? 8 : 0
    let (total, returnOverflow) = withArguments.addingReportingOverflow(returnSlot)
    return returnOverflow ? UInt64.max : total
  }

  private mutating func judge(
    _ instruction: IRInstruction, _ block: Int, _ index: Int, _ analysis: inout FunctionAnalysis,
    _ load: inout UInt64, _ special: inout [Int], _ slots: inout UInt64,
    _ deepest: inout UInt64, _ returned: inout UInt8
  ) {
    let function = analysis.function
    func refused(_ refusal: ProbeRefusal) {
      special.append(refuse(refusal, function, instruction.line))
    }
    load += Weight.of(instruction)
    if case .call(.direct(let name)) = instruction.kind,
      silentIntrinsics.contains(where: { name.hasPrefix($0) })
    {
      load -= Weight.of(instruction)
      return
    }
    var judged = plain(instruction.type)
    switch instruction.kind {
    case .alloca, .elementPointer: break
    default: judged = judged && plain(instruction.operandType)
    }
    guard judged else {
      refused(.unsupported)
      return
    }
    if instruction.operands.contains(.pointerConversion) {
      refused(.rawPointerConversion)
      return
    }
    if instruction.operands.contains(.other) {
      refused(.unsupported)
      return
    }
    switch instruction.kind {
    case .unsupported, .insertValue:
      refused(.unsupported)
    case .cast(let cast):
      if cast == .ptrtoint || cast == .inttoptr { refused(.rawPointerConversion) }
    case .alloca:
      guard block == 0, let bytes = analysis.slotBytes[instruction.result] else {
        refused(.unsupported)
        return
      }
      let (total, overflow) = slots.addingReportingOverflow(bytes)
      slots = overflow ? UInt64.max : total
    case .load, .store:
      let store = instruction.kind == .store
      guard !instruction.special, case .integer(let bits) = module.resolved(instruction.type),
        bits <= 64, bits % 8 == 0
      else {
        refused(.unsupported)
        return
      }
      let target = analysis.address(instruction.operands[store ? 1 : 0])
      if let read = access(target, UInt64(bits / 8), store: store, &analysis) {
        if read >= 0 { special.append(read) }
      } else {
        refused(.memoryAccess)
      }
    case .ret:
      if let value = instruction.operands.first {
        var visited: Set<Int> = []
        returned |= verdict(value, &analysis, &visited, 0)
      }
    case .call(let callee):
      call(instruction, callee, block, index, &analysis, &load, &special, &deepest)
    default:
      break
    }
  }

  /// The term for a proven access of `bytes` at `target`: -1 when it needs
  /// none, nil when the access is not proven.
  private mutating func access(
    _ target: Address?, _ bytes: UInt64, store: Bool, _ analysis: inout FunctionAnalysis
  ) -> Int? {
    guard let target, target.lo >= 0 else { return nil }
    switch target.root {
    case .context:
      // Lanes are whole words; the highest offset stands for the access.
      guard !store, bytes == 8, target.lo % 8 == 0, target.step % 8 == 0 else { return nil }
      return add(.context(ByteRead(offset: UInt64(target.hi), width: bytes)))
    case .stack(let slot):
      guard let size = analysis.slotBytes[slot], UInt64(target.hi) <= size,
        bytes <= size - UInt64(target.hi)
      else { return nil }
      return -1
    case .global(let name):
      guard !store, let global = module.globals[name], global.constant, global.local,
        let size = global.bytes, UInt64(target.hi) <= size, bytes <= size - UInt64(target.hi)
      else { return nil }
      return -1
    }
  }

  private mutating func call(
    _ instruction: IRInstruction, _ callee: IRCallee, _ block: Int, _ index: Int,
    _ analysis: inout FunctionAnalysis, _ load: inout UInt64, _ special: inout [Int],
    _ deepest: inout UInt64
  ) {
    let function = analysis.function
    func refused(_ refusal: ProbeRefusal) {
      special.append(refuse(refusal, function, instruction.line))
    }
    let name: String
    switch callee {
    case .assembly: return refused(.assembly)
    case .indirect: return refused(.indirectCall)
    case .direct(let direct): name = direct
    }
    // The embedded runtime's allocation and reference counting are in the
    // module as ordinary functions; a probe that reaches them is refused by
    // name, before their bodies are looked at.
    if heapNames.contains(name) { return refused(.heapAllocation) }
    if unmanagedNames.contains(name) { return refused(.unmanagedInstruction) }
    if let target = module.functionIndex[name] {
      // A callee not lowered yet is this function or one of its callers.
      guard let root = roots[target] else { return refused(.recursion) }
      let parameters = module.functions[target].parameterTypes
      guard parameters.count == instruction.operands.count else { return refused(.unsupported) }
      for (position, operand) in instruction.operands.enumerated() {
        let passed = module.resolved(instruction.operandTypes[position])
        guard passed == module.resolved(parameters[position]) else { return refused(.unsupported) }
        if passed == .pointer {
          // The only pointer a probe function receives is the hook context.
          guard let address = analysis.address(operand), address.root == .context,
            address.lo == 0, address.hi == 0
          else { return refused(.memoryAccess) }
        }
      }
      let outgoing = outgoingArgumentBytes(module.functions[target].parameterTypes)
      let need = activeCallStack(outgoing: outgoing, callee: stack[target] ?? 0)
      if need > deepest { deepest = need }
      special.append(add(.directCall(root)))
      return
    }
    if name.hasPrefix("llvm.") {
      if name == "llvm.trap" || name == "llvm.ubsantrap" { return }
      if scalarIntrinsics.contains(where: { name.hasPrefix($0) }) {
        load += Weight.intrinsic
        return
      }
      if targetIntrinsics.contains(where: { name.hasPrefix($0) }) {
        return refused(.targetIntrinsic)
      }
      let fill = name.hasPrefix("llvm.memset.")
      if fill || name.hasPrefix("llvm.memcpy.") || name.hasPrefix("llvm.memmove.") {
        guard instruction.operands.count == 4, case .constant(let bytes) = instruction.operands[2],
          bytes <= ProbeFrontendLimit.stackBytes, instruction.operands[3] == .constant(0)
        else { return refused(.memoryAccess) }
        let target = analysis.address(instruction.operands[0])
        guard target?.root != .context, access(target, bytes, store: true, &analysis) != nil
        else { return refused(.memoryAccess) }
        if !fill {
          let source = analysis.address(instruction.operands[1])
          guard source?.root != .context, access(source, bytes, store: false, &analysis) != nil
          else { return refused(.memoryAccess) }
        }
        load += 16 + 2 * bytes
        return
      }
      return refused(.unsupported)
    }
    if name.hasPrefix("tarwin_probe_") {
      return helper(name, instruction, block, &analysis, &special, &deepest)
    }
    refused(.unresolvedCall)
  }

  /// A kernel helper call (decision PR-035). Every argument and the result
  /// is one 64-bit word.
  private mutating func helper(
    _ name: String, _ instruction: IRInstruction, _ block: Int,
    _ analysis: inout FunctionAnalysis, _ special: inout [Int], _ deepest: inout UInt64
  ) {
    let function = analysis.function
    func refused(_ refusal: ProbeRefusal) {
      special.append(refuse(refusal, function, instruction.line))
    }
    let operands = instruction.operands
    let outgoing = outgoingArgumentBytes(instruction.operandTypes)
    let active = activeCallStack(outgoing: outgoing, callee: 0)
    if active > deepest { deepest = active }
    for type in instruction.operandTypes where module.resolved(type) != .integer(64) {
      return refused(.helperArgument)
    }
    func constant(_ position: Int) -> UInt64? {
      if case .constant(let value) = operands[position], value < 1 << 20 { return value }
      return nil
    }
    func word(_ result: Bool) -> Bool {
      let type = module.resolved(instruction.type)
      return result ? type == .integer(64) : type == .void || type == .integer(64)
    }
    switch name {
    case "tarwin_probe_map_load", "tarwin_probe_map_store":
      let store = name == "tarwin_probe_map_store"
      guard operands.count == (store ? 5 : 4), word(!store), let map = constant(0),
        let offset = constant(2), let width = constant(3),
        width == 1 || width == 2 || width == 4 || width == 8
      else { return refused(.helperArgument) }
      let element = analysis.refined(operands[1], 64, at: block)
      guard element.hi < UInt64.max else { return refused(.helperArgument) }
      let access = MapAccess(
        map: Int(map), elementBound: element.hi + 1, elementOffset: offset, width: width)
      special.append(add(store ? .mapStore(access) : .mapLoad(access)))
    case "tarwin_probe_hash_lookup", "tarwin_probe_hash_insert", "tarwin_probe_hash_erase":
      let erase = name == "tarwin_probe_hash_erase"
      guard operands.count == (erase ? 2 : 3), word(true), let map = constant(0)
      else { return refused(.helperArgument) }
      let operation: ProbeMapHelperOperation =
        erase ? .hashErase : name == "tarwin_probe_hash_insert" ? .hashInsert : .hashLookup
      special.append(add(.mapHelper(MapHelperAccess(map: Int(map), operation: operation))))
    case "tarwin_probe_ring_emit", "tarwin_probe_ring_emit_wide":
      let wide = name == "tarwin_probe_ring_emit_wide"
      let argumentCount = wide ? 34 : 6
      let maximumWords = wide ? UInt64(32) : UInt64(4)
      guard operands.count == argumentCount, word(true), let map = constant(0),
        let words = constant(1), words >= 1, words <= maximumWords
      else { return refused(.helperArgument) }
      if Int(map) < maps.count {
        let recordBytes = maps[Int(map)].elementSize
        guard recordBytes != 0, recordBytes <= maximumWords * 8,
          (recordBytes + 7) / 8 == words
        else { return refused(.helperArgument) }
      }
      special.append(add(.mapHelper(MapHelperAccess(map: Int(map), operation: .ringEmit))))
    case "tarwin_probe_packet_read":
      guard operands.count == 2, word(true), let width = constant(1)
      else { return refused(.helperArgument) }
      special.append(add(.packet(PacketAccess(width: width))))
    default:
      refused(.unresolvedCall)
    }
  }

  // MARK: Verdicts

  /// Whether the low eight bits of `value`, where a verdict's kind goes, are
  /// always zero.
  private func clearOfKind(_ value: IRValue, _ analysis: FunctionAnalysis, _ depth: Int) -> Bool {
    switch value {
    case .constant(let word): return word & 0xff == 0
    case .local(let id):
      guard depth < 16, let instruction = analysis.definition(id),
        case .binary(let operation) = instruction.kind,
        case .integer(64) = module.resolved(instruction.type)
      else { return false }
      let left = instruction.operands[0]
      let right = instruction.operands[1]
      switch operation {
      case .shl:
        guard case .constant(let places) = right else { return false }
        return places >= 8 && places < 64
      case .and:
        return clearOfKind(left, analysis, depth + 1) || clearOfKind(right, analysis, depth + 1)
      case .or, .xor, .add, .sub:
        return clearOfKind(left, analysis, depth + 1) && clearOfKind(right, analysis, depth + 1)
      case .mul:
        return clearOfKind(left, analysis, depth + 1) || clearOfKind(right, analysis, depth + 1)
      default:
        return false
      }
    default:
      return false
    }
  }

  private mutating func verdict(
    _ value: IRValue, _ analysis: inout FunctionAnalysis, _ visited: inout Set<Int>, _ depth: Int
  ) -> UInt8 {
    switch value {
    case .constant(let word):
      return ProbeNativeVerdict.decode(word) == nil ? 0x80 : 1 << UInt8(word & 0xff)
    case .local(let id):
      guard depth < 64 else { return 0x80 }
      guard visited.insert(id).inserted else { return 0 }
      guard let instruction = analysis.definition(id) else { return 0x80 }
      switch instruction.kind {
      case .phi:
        var result: UInt8 = 0
        for operand in instruction.operands {
          result |= verdict(operand, &analysis, &visited, depth + 1)
        }
        return result
      case .select:
        return verdict(instruction.operands[1], &analysis, &visited, depth + 1)
          | verdict(instruction.operands[2], &analysis, &visited, depth + 1)
      case .freeze:
        return verdict(instruction.operands[0], &analysis, &visited, depth + 1)
      case .call(.direct(let name)):
        guard let callee = module.functionIndex[name], let known = verdicts[callee]
        else { return 0x80 }
        return known
      case .binary(let operation):
        // An operand proven clear of the kind byte, joined with the kind.
        guard operation == .or || operation == .add || operation == .xor,
          case .constant(let kind) = instruction.operands[1], kind == 3 || kind == 4,
          clearOfKind(instruction.operands[0], analysis, 0)
        else { return 0x80 }
        return 1 << UInt8(kind)
      default:
        return 0x80
      }
    default:
      return 0x80
    }
  }
}

/// Lower the module `swiftc -emit-ir` printed for one probe.
public func lowerProbeModule(
  _ text: [UInt8], hook: ProbeHook, maps: [ProbeMapShape] = [], architecture: ProbeArchitecture
) -> Result<ProbeLowering, ProbeFrontendError> {
  let module: IRModule
  switch parseProbeModule(text) {
  case .success(let parsed): module = parsed
  case .failure(.malformed(let line)): return .failure(.syntax(line: line))
  }
  guard tripleMatches(module.triple, architecture) else { return .failure(.architecture) }
  guard let entry = module.functionIndex[probeEntrySymbol] else { return .failure(.entry) }
  let function = module.functions[entry]
  guard function.parameterTypes.count == 1,
    module.resolved(function.parameterTypes[0]) == .pointer,
    module.resolved(function.returnType) == .integer(64)
  else { return .failure(.entry) }
  var lowerer = ProbeLowerer(module, maps, architecture)
  let bytes = lowerer.lower(entry: entry)
  return .success(
    ProbeLowering(terms: lowerer.terms, findings: lowerer.findings, stackBytes: bytes))
}

public enum ProbeVerification {
  /// The probe is inside the profile; `cost` bounds one hit.
  case verified(cost: UInt64, lowering: ProbeLowering)
  /// The front end found code outside the profile.
  case refused([ProbeFinding])
  /// The term graph failed the bound, effect or map checks.
  case rejected(AnalysisFailure)
  case unreadable(ProbeFrontendError)
}

/// The whole static check of §27.2 on a compiled module.
public func verifyProbeModule(
  _ text: [UInt8], hook: ProbeHook, maps: [ProbeMapShape] = [], architecture: ProbeArchitecture
) -> ProbeVerification {
  switch lowerProbeModule(text, hook: hook, maps: maps, architecture: architecture) {
  case .failure(let error): return .unreadable(error)
  case .success(let lowering):
    if !lowering.findings.isEmpty { return .refused(lowering.findings) }
    switch worstCase(lowering.terms, hook, maps: maps) {
    case .success(let cost): return .verified(cost: cost, lowering: lowering)
    case .failure(let failure): return .rejected(failure)
    }
  }
}
