import KCore

/// Facts the image cannot state about itself. Each line of the annotation
/// text is one of:
///
///     frame <symbol> <bytes>         the function's frame, replacing the scan
///     activations <symbol> <count>   bound on direct self-recursion
///     calls <symbol> <callee>...     every target of the symbol's indirect calls
///     external <symbol> <bytes>      the symbol's indirect calls reach code that
///                                    is no function of the image (a page the
///                                    caller chose) and needs at most <bytes>
///                                    of stack, charged to the symbol's frame
///     jumps <symbol>                 the symbol's indirect jumps stay inside the function
///     foreign <symbol>               the symbol's bytes never run on a kernel stack
///
/// A function may be named by any symbol at its address.
///
/// `foreign` covers data the image does not mark and code of another
/// execution mode (a real-mode trampoline); such bytes are not decoded.
///
/// `#` starts a comment. An annotation naming a symbol the image does not
/// define is an error, so a renamed function cannot keep a stale exemption.
public struct StackAnnotations: Sendable {
  public var frames: [String: UInt32] = [:]
  public var activations: [String: UInt32] = [:]
  public var calls: [String: [String]] = [:]
  public var localJumps: Set<String> = []
  public var foreign: Set<String> = []
  public var externals: [String: UInt32] = [:]

  public init() {}

  public init?(text: String) {
    for raw in text.split(separator: "\n", omittingEmptySubsequences: true) {
      let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
      let fields = line.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
      guard let verb = fields.first else { continue }
      switch (verb, fields.count) {
      case ("frame", 3):
        guard let bytes = UInt32(fields[2]), frames[fields[1]] == nil else { return nil }
        frames[fields[1]] = bytes
      case ("activations", 3):
        guard let count = UInt32(fields[2]), count > 0, activations[fields[1]] == nil
        else { return nil }
        activations[fields[1]] = count
      case ("calls", 3...):
        guard calls[fields[1]] == nil else { return nil }
        calls[fields[1]] = Array(fields[2...])
      case ("external", 3):
        guard let bytes = UInt32(fields[2]), externals[fields[1]] == nil else { return nil }
        externals[fields[1]] = bytes
      case ("jumps", 2):
        localJumps.insert(fields[1])
      case ("foreign", 2):
        foreign.insert(fields[1])
      default:
        return nil
      }
    }
  }
}

/// One reason the image cannot be certified. Every one is `TARWIN-K0002`.
public enum StackViolation: Equatable, Sendable {
  case dynamicStackPointer(function: String)
  case indirectCall(function: String)
  case indirectJump(function: String)
  case undecodable(function: String)
  case callOutsideImage(function: String, target: UInt64)
  case unknownAnnotatedSymbol(String)
  case unboundedRecursion(function: String)
  case indirectRecursion(function: String)
  case malformedGraph
  case overBudget(depth: UInt64, budget: UInt64, deepest: String)

  public var message: String {
    switch self {
    case .dynamicStackPointer(let f):
      return "\(f) changes the stack pointer by an amount the image does not state; annotate `frame \(f) <bytes>`"
    case .indirectCall(let f):
      return "\(f) makes an indirect call; annotate `calls \(f) <callee>...`"
    case .indirectJump(let f):
      return "\(f) makes an indirect jump; annotate `jumps \(f)` or `calls \(f) <callee>...`"
    case .undecodable(let f):
      return "\(f) holds bytes that are not instructions; give data an object symbol type, annotate `foreign \(f)` or move it out of executable sections"
    case .callOutsideImage(let f, let target):
      return "\(f) branches to 0x\(String(target, radix: 16)), which no function of the image contains"
    case .unknownAnnotatedSymbol(let s):
      return "annotation names \(s), which the image does not define"
    case .unboundedRecursion(let f):
      return "\(f) calls itself without an `activations` bound"
    case .indirectRecursion(let f):
      return "\(f) is part of a call cycle through other functions"
    case .malformedGraph:
      return "the call graph is malformed"
    case .overBudget(let depth, let budget, let deepest):
      return "stack depth \(depth) bytes from \(deepest) exceeds the budget of \(budget) bytes"
    }
  }
}

public struct StackReport: Equatable, Sendable {
  public var maximumDepth: UInt64
  public var deepest: String
  public var functionCount: Int
  public var edgeCount: Int

  public init(maximumDepth: UInt64, deepest: String, functionCount: Int, edgeCount: Int) {
    self.maximumDepth = maximumDepth
    self.deepest = deepest
    self.functionCount = functionCount
    self.edgeCount = edgeCount
  }
}

public enum StackVerdict: Equatable, Sendable {
  case within(StackReport)
  case violations([StackViolation])
}

/// The frame of one function: the deepest the stack pointer gets below its
/// value at entry. The scan is linear. After an instruction that leaves the
/// function, the following block is assumed to run at the deepest level seen
/// so far, which is never less than its true level. A function that copies
/// the stack pointer to the frame pointer is taken to keep it there until it
/// returns, so restoring the stack pointer from it returns to that level.
func scannedFrame(_ function: StackFunction) -> UInt32? {
  var depth = stackEntryBytes
  var deepest = depth
  var saved: Int64?
  for effect in function.effects {
    switch effect {
    case .dynamic:
      return nil
    case .adjust(let delta):
      depth -= delta
      if depth < 0 { depth = 0 }
      deepest = max(deepest, depth)
    case .frameSave:
      saved = depth
    case .frameRestore(let above):
      guard let saved else { return nil }
      depth = max(saved - above, 0)
    case .leave, .indirectJump, .stop:
      depth = deepest
    case .jump(let target):
      if target < function.address || target >= function.end { depth = deepest }
    case .call(let target):
      // A call to a label inside the function is not an activation of it;
      // what its return addresses add up to is for a `frame` annotation.
      if target > function.address && target < function.end { return nil }
    default:
      break
    }
  }
  return UInt32(exactly: deepest)
}

/// Whether control can run past the end of the function into what follows.
private func fallsThrough(_ function: StackFunction) -> Bool {
  for effect in function.effects.reversed() {
    switch effect {
    case .padding: continue
    case .leave, .jump, .indirectJump, .stop, .undecodable: return false
    default: return true
    }
  }
  return false
}

/// Sort `functions` by address, drop the instructions of `foreign` symbols,
/// and join every loop that spans symbols into one function.
///
/// A symbol starts a function, but assembly also names positions inside one
/// (an instruction a fault handler recognizes). A jump or branch back to an
/// earlier symbol is a loop over the symbols it spans, not a tail call, when
/// none of the later ones is known to start a function: none is declared one
/// (`STT_FUNC`) and none is the target of a direct call. Those symbols are
/// one function, scanned as one, and the later ones become labels of it. `labels` maps each
/// such symbol to the index of the function that absorbed it.
private func joinedLoops(
  _ input: [StackFunction], foreign: Set<String>
) -> (functions: [StackFunction], labels: [String: Int]) {
  var sorted = input.sorted { $0.address < $1.address }
  for index in sorted.indices
  where foreign.contains(sorted[index].name) || sorted[index].aliases.contains(where: foreign.contains) {
    sorted[index].effects = []
  }
  var called: Set<UInt64> = []
  for function in sorted {
    for case .call(let target) in function.effects { called.insert(target) }
  }
  // declaredBefore[i] counts known function starts among sorted[0..<i].
  var declaredBefore = [Int](repeating: 0, count: sorted.count + 1)
  for index in sorted.indices {
    let starts = sorted[index].declared || called.contains(sorted[index].address)
    declaredBefore[index + 1] = declaredBefore[index] + (starts ? 1 : 0)
  }
  func containing(_ address: UInt64) -> Int? {
    var low = 0
    var high = sorted.count
    while low < high {
      let middle = (low + high) / 2
      if sorted[middle].address <= address { low = middle + 1 } else { high = middle }
    }
    guard low > 0, address < sorted[low - 1].end else { return nil }
    return low - 1
  }
  // joins[i] > 0 after the prefix sum means sorted[i] continues sorted[i - 1].
  var joins = [Int](repeating: 0, count: sorted.count + 1)
  for (index, function) in sorted.enumerated() {
    for effect in function.effects {
      let target: UInt64
      switch effect {
      case .jump(let to), .branch(let to): target = to
      default: continue
      }
      guard target < function.address, let first = containing(target),
        declaredBefore[index + 1] - declaredBefore[first + 1] == 0
      else { continue }
      joins[first + 1] += 1
      joins[index + 1] -= 1
    }
  }
  var functions: [StackFunction] = []
  functions.reserveCapacity(sorted.count)
  var labels: [String: Int] = [:]
  var open = 0
  for (index, function) in sorted.enumerated() {
    open += joins[index]
    if open > 0, index > 0 {
      functions[functions.count - 1].effects += function.effects
      functions[functions.count - 1].end = function.end
      for name in [function.name] + function.aliases where labels[name] == nil {
        labels[name] = functions.count - 1
      }
    } else {
      functions.append(function)
    }
  }
  return (functions, labels)
}

/// Section 8.3: compute the maximum stack depth of every path from the call
/// graph of `functions` and fail if any exceeds 80% of `stackBytes`.
///
/// Edges are direct calls, jumps and conditional branches that leave their
/// function, running off the end of a function into the next one, and the
/// callees annotations declare. A transfer that is not a call is charged like
/// one, on top of the whole frame it leaves, which can only overstate.
public func stackVerdict(
  functions input: [StackFunction], annotations: StackAnnotations, stackBytes: UInt64
) -> StackVerdict {
  var violations: [StackViolation] = []
  let (functions, labels) = joinedLoops(input, foreign: annotations.foreign)
  var indexByName: [String: Int] = [:]
  // A name the image defines twice names the first function; an alias never
  // displaces a function's own name.
  for (index, function) in functions.enumerated() where indexByName[function.name] == nil {
    indexByName[function.name] = index
  }
  for (index, function) in functions.enumerated() {
    for alias in function.aliases where indexByName[alias] == nil { indexByName[alias] = index }
  }
  /// What an annotation states for a function under any of its names.
  func stated<Fact>(_ facts: [String: Fact], _ function: StackFunction) -> Fact? {
    if let fact = facts[function.name] { return fact }
    for alias in function.aliases { if let fact = facts[alias] { return fact } }
    return nil
  }
  func named(_ names: Set<String>, _ function: StackFunction) -> Bool {
    names.contains(function.name) || function.aliases.contains(where: names.contains)
  }
  // A label inside a function is a valid callee, standing for the function;
  // it has no frame, calls or bound of its own to annotate.
  var calleeByName = labels
  calleeByName.merge(indexByName) { _, function in function }
  let subjects =
    Array(annotations.frames.keys) + Array(annotations.activations.keys)
    + Array(annotations.calls.keys) + Array(annotations.localJumps)
    + Array(annotations.externals.keys)
  var unknown = Set(subjects.filter { indexByName[$0] == nil })
  unknown.formUnion(annotations.calls.values.flatMap { $0 }.filter { calleeByName[$0] == nil })
  unknown.formUnion(annotations.foreign.filter { calleeByName[$0] == nil })
  for name in unknown.sorted() {
    violations.append(.unknownAnnotatedSymbol(name))
  }
  // Functions are sorted by address within a section but sections interleave
  // arbitrarily, so containment is a search over a sorted copy.
  let order = functions.indices.sorted { functions[$0].address < functions[$1].address }
  func containing(_ address: UInt64) -> Int? {
    var low = 0
    var high = order.count
    while low < high {
      let middle = (low + high) / 2
      if functions[order[middle]].address <= address { low = middle + 1 } else { high = middle }
    }
    guard low > 0 else { return nil }
    let candidate = order[low - 1]
    return address < functions[candidate].end ? candidate : nil
  }

  var nodes: [KernelStackNode] = []
  var edges: [KernelCallEdge] = []
  for (index, function) in functions.enumerated() {
    let frame: UInt32
    if let known = stated(annotations.frames, function) {
      frame = known
    } else if named(annotations.foreign, function) {
      frame = 0
    } else if let scanned = scannedFrame(function) {
      frame = scanned
    } else {
      violations.append(.dynamicStackPointer(function: function.name))
      frame = 0
    }
    let external = stated(annotations.externals, function)
    let (charged, overflow) = frame.addingReportingOverflow(external ?? 0)
    if overflow { violations.append(.malformedGraph) }
    let bytes = overflow ? frame : charged
    if let limit = stated(annotations.activations, function) {
      nodes.append(KernelStackNode(frameBytes: bytes, statedActivationLimit: limit))
    } else {
      nodes.append(KernelStackNode(frameBytes: bytes))
    }
    var sawIndirectCall = false
    var sawIndirectJump = false
    var sawUndecodable = false
    for effectIndex in function.effects.indices {
      switch function.effects[effectIndex] {
      case .call(let target):
        if target > function.address && target < function.end { break }
        if let callee = containing(target) {
          edges.append(KernelCallEdge(caller: UInt32(index), callee: UInt32(callee)))
        } else {
          violations.append(.callOutsideImage(function: function.name, target: target))
        }
      case .jump(let target), .branch(let target):
        guard target < function.address || target >= function.end else { break }
        if let callee = containing(target) {
          edges.append(KernelCallEdge(caller: UInt32(index), callee: UInt32(callee)))
        } else {
          violations.append(.callOutsideImage(function: function.name, target: target))
        }
      case .indirectCall: sawIndirectCall = true
      case .undecodable: sawUndecodable = true
      case .indirectJump:
        if effectIndex >= function.instructionAddresses.count
          || !function.localJumps.contains(function.instructionAddresses[effectIndex])
        {
          sawIndirectJump = true
        }
      default: break
      }
    }
    let declared = stated(annotations.calls, function)
    for callee in declared ?? [] {
      if let target = calleeByName[callee] {
        edges.append(KernelCallEdge(caller: UInt32(index), callee: UInt32(target)))
      }
    }
    if fallsThrough(function), let next = containing(function.end), next != index {
      edges.append(KernelCallEdge(caller: UInt32(index), callee: UInt32(next)))
    }
    if sawUndecodable { violations.append(.undecodable(function: function.name)) }
    if sawIndirectCall, declared == nil, external == nil {
      violations.append(.indirectCall(function: function.name))
    }
    if sawIndirectJump, declared == nil, !named(annotations.localJumps, function) {
      violations.append(.indirectJump(function: function.name))
    }
  }

  let count = nodes.count
  let offsets = UnsafeMutableBufferPointer<Int>.allocate(capacity: count + 1)
  let targets = UnsafeMutableBufferPointer<Int>.allocate(capacity: edges.count)
  let indegrees = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
  let queue = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
  let sorted = UnsafeMutableBufferPointer<Int>.allocate(capacity: count)
  let longest = UnsafeMutableBufferPointer<UInt64>.allocate(capacity: count)
  let flags = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: count)
  defer {
    offsets.deallocate(); targets.deallocate(); indegrees.deallocate(); queue.deallocate()
    sorted.deallocate(); longest.deallocate(); flags.deallocate()
  }
  offsets.initialize(repeating: 0); targets.initialize(repeating: 0)
  indegrees.initialize(repeating: 0); queue.initialize(repeating: 0)
  sorted.initialize(repeating: 0); longest.initialize(repeating: 0)
  flags.initialize(repeating: 0)
  // The buffers are allocated above with exactly the counts the workspace
  // requires, are private to this call and outlive the workspace.
  guard
    var workspace = unsafe KernelStackAnalysisWorkspace(
      nodeCount: count, edgeCount: edges.count, offsets: offsets, targets: targets,
      indegrees: indegrees, queue: queue, order: sorted, longest: longest, flags: flags)
  else { return .violations(violations + [.malformedGraph]) }
  let result = nodes.withUnsafeBufferPointer { nodeBuffer in
    edges.withUnsafeBufferPointer { edgeBuffer in
      workspace.analyze(nodes: nodeBuffer, edges: edgeBuffer)
    }
  }
  switch result {
  case .failure(.unboundedDirectRecursion(let edge)):
    violations.append(.unboundedRecursion(function: functions[Int(edges[edge].caller)].name))
  case .failure(.unsupportedIndirectRecursion(let node)):
    violations.append(.indirectRecursion(function: functions[node].name))
  case .failure:
    violations.append(.malformedGraph)
  case .success(let maximumDepth):
    var deepest = ""
    for index in 0..<count where workspace.longestDepth(for: index) == maximumDepth {
      deepest = functions[index].name
      break
    }
    if !kernelStackDepthWithinBudget(stackBytes: stackBytes, maximumDepth: maximumDepth) {
      violations.append(
        .overBudget(depth: maximumDepth, budget: stackBytes / 5 * 4 + (stackBytes % 5) * 4 / 5,
          deepest: deepest))
    }
    if violations.isEmpty {
      return .within(
        StackReport(
          maximumDepth: maximumDepth, deepest: deepest, functionCount: count,
          edgeCount: edges.count))
    }
  }
  return .violations(violations)
}
