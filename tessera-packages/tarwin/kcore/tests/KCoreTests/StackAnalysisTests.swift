import KCore
import Testing

private typealias StackAnalysisOutput = (
  result: KernelStackAnalysisResult,
  depths: [UInt64]
)

private func analyzeGraph(
  nodes: [KernelStackNode],
  edges: [KernelCallEdge],
  dropWorkspaceSlots: Bool = false
) -> StackAnalysisOutput {
  var offsets = [Int](repeating: 0, count: nodes.count + 1)
  var targets = [Int](repeating: 0, count: edges.count)
  var indegrees = [Int](repeating: 0, count: nodes.count)
  var queue = [Int](repeating: 0, count: nodes.count)
  var order = [Int](repeating: 0, count: nodes.count)
  var longest = [UInt64](repeating: 0, count: nodes.count)
  var flags = [UInt8](repeating: 0, count: nodes.count)

  return offsets.withUnsafeMutableBufferPointer { offsetsBuffer in
    targets.withUnsafeMutableBufferPointer { targetsBuffer in
      indegrees.withUnsafeMutableBufferPointer { indegreesBuffer in
        queue.withUnsafeMutableBufferPointer { queueBuffer in
          order.withUnsafeMutableBufferPointer { orderBuffer in
            longest.withUnsafeMutableBufferPointer { longestBuffer in
              flags.withUnsafeMutableBufferPointer { flagsBuffer in
                nodes.withUnsafeBufferPointer { nodesBuffer in
                  edges.withUnsafeBufferPointer { edgesBuffer in
                    let targetSlice = dropWorkspaceSlots && targetsBuffer.count != 0
                      ? UnsafeMutableBufferPointer(
                        start: targetsBuffer.baseAddress, count: targetsBuffer.count - 1)
                      : targetsBuffer
                    guard var workspace = KernelStackAnalysisWorkspace(
                      nodeCount: nodes.count,
                      edgeCount: edges.count,
                      offsets: offsetsBuffer,
                      targets: targetSlice,
                      indegrees: indegreesBuffer,
                      queue: queueBuffer,
                      order: orderBuffer,
                      longest: longestBuffer,
                      flags: flagsBuffer
                    ) else {
                      return (result: .failure(.workspaceMismatch), depths: [])
                    }
                    let result = workspace.analyze(nodes: nodesBuffer, edges: edgesBuffer)
                    if case .success = result {
                      var depths: [UInt64] = []
                      depths.reserveCapacity(nodes.count)
                      for node in 0..<nodes.count {
                        if let depth = workspace.longestDepth(for: node) {
                          depths.append(depth)
                        }
                      }
                      return (result: result, depths: depths)
                    }
                    return (result: result, depths: [])
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

@Test func kernelStackAnalysisComputesTheDeepestDAGPathExactly() {
  let output = analyzeGraph(
    nodes: [
      KernelStackNode(frameBytes: 100),
      KernelStackNode(frameBytes: 40),
      KernelStackNode(frameBytes: 30),
      KernelStackNode(frameBytes: 10),
    ],
    edges: [
      KernelCallEdge(caller: 0, callee: 1),
      KernelCallEdge(caller: 0, callee: 2),
      KernelCallEdge(caller: 1, callee: 3),
      KernelCallEdge(caller: 2, callee: 3),
    ])

  #expect(output.result == .success(maximumDepth: 150))
  #expect(output.depths == [150, 50, 40, 10])
}

@Test func kernelStackAnalysisExpandsOnlyBoundedDirectRecursion() {
  let output = analyzeGraph(
    nodes: [
      KernelStackNode(frameBytes: 64, activationLimit: 4),
      KernelStackNode(frameBytes: 32),
    ],
    edges: [
      KernelCallEdge(caller: 0, callee: 0),
      KernelCallEdge(caller: 0, callee: 1),
    ])

  // Four bounded activations of the recursive frame, then the deepest exit
  // through its nonrecursive callee.
  #expect(output.result == .success(maximumDepth: 288))
  #expect(output.depths == [288, 32])

  let unbounded = analyzeGraph(
    nodes: [KernelStackNode(frameBytes: 64)],
    edges: [KernelCallEdge(caller: 0, callee: 0)])
  #expect(unbounded.result == .failure(.unboundedDirectRecursion(edge: 0)))
}

@Test func kernelStackAnalysisRejectsCallCyclesWithoutStatedBounds() {
  // A cycle through two functions where one states no bound.
  let output = analyzeGraph(
    nodes: [
      KernelStackNode(frameBytes: 8, activationLimit: 4),
      KernelStackNode(frameBytes: 8),
    ],
    edges: [
      KernelCallEdge(caller: 0, callee: 1),
      KernelCallEdge(caller: 1, callee: 0),
    ])
  #expect(output.result == .failure(.unsupportedIndirectRecursion(node: 1)))

  // A bound of one stated nowhere is not a bound.
  let neither = analyzeGraph(
    nodes: [KernelStackNode(frameBytes: 8), KernelStackNode(frameBytes: 8)],
    edges: [
      KernelCallEdge(caller: 0, callee: 1),
      KernelCallEdge(caller: 1, callee: 0),
    ])
  guard case .failure(.unsupportedIndirectRecursion(let node)) = neither.result else {
    Issue.record("expected an unbounded call cycle to be refused")
    return
  }
  #expect(node == 0 || node == 1)
}

@Test func kernelStackAnalysisChargesABoundedCallCycleEveryActivation() {
  // 0 calls the cycle 1 -> 2 -> 3 -> 1; 2 also calls the leaf 4 and 3 calls
  // itself. 1 states a bound of three, 2 a bound of one, 3 a bound of two.
  let output = analyzeGraph(
    nodes: [
      KernelStackNode(frameBytes: 16),
      KernelStackNode(frameBytes: 32, activationLimit: 3),
      KernelStackNode(frameBytes: 64, statedActivationLimit: 1),
      KernelStackNode(frameBytes: 8, activationLimit: 2),
      KernelStackNode(frameBytes: 100),
    ],
    edges: [
      KernelCallEdge(caller: 0, callee: 1),
      KernelCallEdge(caller: 1, callee: 2),
      KernelCallEdge(caller: 2, callee: 3),
      KernelCallEdge(caller: 3, callee: 1),
      KernelCallEdge(caller: 3, callee: 3),
      KernelCallEdge(caller: 2, callee: 4),
    ])
  // The cycle holds at most 3 * 32 + 64 + 2 * 8 = 176 bytes and then the leaf.
  #expect(output.result == .success(maximumDepth: 16 + 176 + 100))
  #expect(output.depths == [292, 276, 276, 276, 100])
}

/// Section 8.1 rule 5 against a model: components from the transitive
/// closure, depths by memoized descent over the components.
@Test func kernelStackAnalysisMatchesAClosureModelOnRandomGraphs() {
  var seed: UInt64 = 0x7A12_5EED_0000_0001
  func next(_ bound: Int) -> Int {
    seed = seed &* 6364136223846793005 &+ 1442695040888963407
    return Int((seed >> 33) % UInt64(bound))
  }
  for _ in 0..<2_000 {
    let count = 1 + next(10)
    var nodes: [KernelStackNode] = []
    for _ in 0..<count {
      let frame = UInt32(next(200))
      switch next(4) {
      case 0: nodes.append(KernelStackNode(frameBytes: frame))
      case 1: nodes.append(KernelStackNode(frameBytes: frame, statedActivationLimit: 1))
      default:
        nodes.append(KernelStackNode(frameBytes: frame, activationLimit: UInt32(2 + next(4))))
      }
    }
    var edges: [KernelCallEdge] = []
    for _ in 0..<next(count * 2 + 1) {
      edges.append(KernelCallEdge(caller: UInt32(next(count)), callee: UInt32(next(count))))
    }

    var reach = [[Bool]](repeating: [Bool](repeating: false, count: count), count: count)
    for index in 0..<count { reach[index][index] = true }
    for edge in edges { reach[Int(edge.caller)][Int(edge.callee)] = true }
    for middle in 0..<count {
      for from in 0..<count where reach[from][middle] {
        for to in 0..<count where reach[middle][to] { reach[from][to] = true }
      }
    }
    let selfCalls = Set(edges.filter { $0.caller == $0.callee }.map { Int($0.caller) })
    func members(_ node: Int) -> [Int] { (0..<count).filter { reach[node][$0] && reach[$0][node] } }

    var expected: KernelStackAnalysisResult? = nil
    for edge in edges where edge.caller == edge.callee {
      if nodes[Int(edge.caller)].activationLimit <= 1 {
        expected = .failure(.unboundedDirectRecursion(edge: edges.firstIndex(of: edge)!))
        break
      }
    }
    var depth = [UInt64?](repeating: nil, count: count)
    func model(_ node: Int) -> UInt64? {
      if let known = depth[node] { return known }
      let group = members(node)
      var own: UInt64 = 0
      var callees: UInt64 = 0
      for member in group {
        if group.count > 1 && !nodes[member].statesActivationLimit { return nil }
        let times = group.count > 1 || selfCalls.contains(member)
          ? UInt64(nodes[member].activationLimit) : 1
        own += UInt64(nodes[member].frameBytes) * times
        for edge in edges where Int(edge.caller) == member && !group.contains(Int(edge.callee)) {
          guard let below = model(Int(edge.callee)) else { return nil }
          callees = max(callees, below)
        }
      }
      for member in group { depth[member] = own + callees }
      return own + callees
    }
    if expected == nil {
      var maximum: UInt64 = 0
      var refused = false
      for node in 0..<count {
        guard let value = model(node) else { refused = true; break }
        maximum = max(maximum, value)
      }
      if !refused { expected = .success(maximumDepth: maximum) }
    }

    let output = analyzeGraph(nodes: nodes, edges: edges)
    if let expected {
      #expect(output.result == expected)
      if case .success = expected { #expect(output.depths == depth.map { $0! }) }
    } else {
      guard case .failure(.unsupportedIndirectRecursion(let node)) = output.result else {
        Issue.record("expected a call cycle without stated bounds to be refused")
        return
      }
      #expect(members(node).count > 1 && !nodes[node].statesActivationLimit)
    }
  }
}

@Test func kernelStackAnalysisWalksADeepCycleChainWithoutRecursing() {
  // 50,000 two-function cycles in a chain: a walk that recursed per call
  // level would need a stack far deeper than the host thread's.
  let pairs = 50_000
  var nodes: [KernelStackNode] = []
  var edges: [KernelCallEdge] = []
  for pair in 0..<pairs {
    nodes.append(KernelStackNode(frameBytes: 1, statedActivationLimit: 2))
    nodes.append(KernelStackNode(frameBytes: 1, statedActivationLimit: 1))
    let first = UInt32(pair * 2)
    edges.append(KernelCallEdge(caller: first, callee: first + 1))
    edges.append(KernelCallEdge(caller: first + 1, callee: first))
    if pair + 1 < pairs { edges.append(KernelCallEdge(caller: first + 1, callee: first + 2)) }
  }
  let output = analyzeGraph(nodes: nodes, edges: edges)
  #expect(output.result == .success(maximumDepth: UInt64(pairs * 3)))
  #expect(output.depths.first == UInt64(pairs * 3))
  #expect(output.depths.last == 3)
}

@Test func kernelStackAnalysisFailsClosedForMalformedInputAndOverflow() {
  #expect(analyzeGraph(
    nodes: [KernelStackNode(frameBytes: 1, activationLimit: 0)],
    edges: []
  ).result == .failure(.invalidNode(0)))

  #expect(analyzeGraph(
    nodes: [KernelStackNode(frameBytes: 1)],
    edges: [KernelCallEdge(caller: 0, callee: 2)]
  ).result == .failure(.invalidEdge(0)))

  #expect(analyzeGraph(
    nodes: [KernelStackNode(frameBytes: 1)],
    edges: [KernelCallEdge(caller: 0, callee: 0)],
    dropWorkspaceSlots: true
  ).result == .failure(.workspaceMismatch))

  let huge = analyzeGraph(
    nodes: [
      KernelStackNode(frameBytes: UInt32.max, activationLimit: UInt32.max),
      KernelStackNode(frameBytes: UInt32.max, activationLimit: UInt32.max),
    ],
    edges: [
      KernelCallEdge(caller: 0, callee: 0),
      KernelCallEdge(caller: 0, callee: 1),
      KernelCallEdge(caller: 1, callee: 1),
    ])
  #expect(huge.result == .failure(.depthOverflow(node: 0)))
}

@Test func kernelStackAnalysisStaysLinearAndExactOnAWideLayeredGraph() {
  // A 100,000-node layered DAG with both adjacent and skip edges. This is
  // large enough to expose accidental quadratic neighbor scans while the
  // expected deepest path remains behaviorally exact: every layer can be
  // active once.
  let count = 100_000
  var nodes: [KernelStackNode] = []
  nodes.reserveCapacity(count)
  for _ in 0..<count { nodes.append(KernelStackNode(frameBytes: 1)) }

  var edges: [KernelCallEdge] = []
  edges.reserveCapacity((count - 1) + (count - 2) + count / 2)
  for index in 0..<(count - 1) {
    edges.append(KernelCallEdge(caller: UInt32(index), callee: UInt32(index + 1)))
  }
  for index in 0..<(count - 2) {
    edges.append(KernelCallEdge(caller: UInt32(index), callee: UInt32(index + 2)))
  }
  for index in stride(from: 0, to: count - 16, by: 2) {
    edges.append(KernelCallEdge(caller: UInt32(index), callee: UInt32(index + 16)))
  }

  let output = analyzeGraph(nodes: nodes, edges: edges)
  #expect(output.result == .success(maximumDepth: UInt64(count)))
  #expect(output.depths.first == UInt64(count))
  #expect(output.depths.last == 1)
}

@Test func kernelStackBudgetComparisonIsExactAndNeverOverflows() {
  #expect(kernelStackDepthWithinBudget(stackBytes: 32768, maximumDepth: 32768 * 4 / 5))
  #expect(!kernelStackDepthWithinBudget(stackBytes: 32768, maximumDepth: 32768 * 4 / 5 + 1))
  #expect(kernelStackDepthWithinBudget(stackBytes: 5, maximumDepth: 4))
  #expect(!kernelStackDepthWithinBudget(stackBytes: 5, maximumDepth: 5))
  #expect(kernelStackDepthWithinBudget(stackBytes: UInt64.max, maximumDepth: UInt64.max / 5 * 4))
  #expect(!kernelStackDepthWithinBudget(stackBytes: UInt64.max, maximumDepth: UInt64.max / 5 * 4 + 1))
}
