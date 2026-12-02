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

@Test func kernelStackAnalysisRejectsIndirectCyclesRatherThanApproximatingThem() {
  let output = analyzeGraph(
    nodes: [
      KernelStackNode(frameBytes: 8, activationLimit: 4),
      KernelStackNode(frameBytes: 8, activationLimit: 4),
    ],
    edges: [
      KernelCallEdge(caller: 0, callee: 1),
      KernelCallEdge(caller: 1, callee: 0),
    ])

  guard case .failure(.unsupportedIndirectRecursion(let node)) = output.result else {
    Issue.record("expected indirect recursion failure")
    return
  }
  #expect(node == 0 || node == 1)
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
