/// One function in the static kernel call graph supplied to stack analysis.
/// `frameBytes` is the compiler's worst activation-frame requirement for the
/// function after inlining decisions are fixed. `activationLimit` is the
/// explicitly stated maximum number of activations of this function on one
/// kernel stack; the default one means non-recursive.
///
/// The current checker accepts direct self-recursion when its limit is greater
/// than one. Indirect cycles are rejected rather than approximated: independent
/// per-function limits do not determine one exact maximum depth for mutually
/// recursive activation patterns, and the build must fail closed
/// (`TARWIN-K0002`) instead of certifying a guess.
public struct KernelStackNode: Equatable, Sendable {
  public var frameBytes: UInt32
  public var activationLimit: UInt32

  @_semantics("tarwin.context.any")
  public init(frameBytes: UInt32, activationLimit: UInt32 = 1) {
    self.frameBytes = frameBytes
    self.activationLimit = activationLimit
  }
}

/// One statically possible call edge. Indexes are positions in the dense node
/// input array. Duplicate edges do not change the result; malformed indexes
/// make the whole graph invalid because one dropped edge could hide depth.
public struct KernelCallEdge: Equatable, Sendable {
  public var caller: UInt32
  public var callee: UInt32

  @_semantics("tarwin.context.any")
  public init(caller: UInt32, callee: UInt32) {
    self.caller = caller
    self.callee = callee
  }
}

public enum KernelStackAnalysisFailure: Equatable, Sendable {
  case workspaceMismatch
  case invalidNode(Int)
  case invalidEdge(Int)
  case unboundedDirectRecursion(edge: Int)
  case unsupportedIndirectRecursion(node: Int)
  case depthOverflow(node: Int)
}

public enum KernelStackAnalysisResult: Equatable, Sendable {
  case success(maximumDepth: UInt64)
  case failure(KernelStackAnalysisFailure)
}

/// Fixed caller-owned workspace for exact static kernel-stack analysis.
///
/// The algorithm first builds a compact adjacency representation and then
/// performs a topological walk, so successful analysis is O(nodeCount +
/// edgeCount) time and O(nodeCount + edgeCount) workspace. It allocates
/// nothing and never recurses while analyzing recursion in the input graph.
/// All buffers must remain pinned, private and unaliased for the lifetime of
/// this workspace value. Reusing one workspace is safe: every analysis rewrites
/// the state it consumes before reading it.
@safe
public struct KernelStackAnalysisWorkspace: ~Copyable {
  private let offsets: UnsafeMutableBufferPointer<Int>
  private let targets: UnsafeMutableBufferPointer<Int>
  private let indegrees: UnsafeMutableBufferPointer<Int>
  private let queue: UnsafeMutableBufferPointer<Int>
  private let order: UnsafeMutableBufferPointer<Int>
  private let longest: UnsafeMutableBufferPointer<UInt64>
  private let flags: UnsafeMutableBufferPointer<UInt8>
  public let nodeCount: Int
  public let edgeCount: Int

  /// Pin fixed analysis storage. `offsets` has one slot per node plus one,
  /// `targets` has one slot per input edge (the worst case, when no edge is a
  /// self edge), and every per-node array has exactly one slot per node.
  /// Exact counts make accidental sharing or undersized foreign storage
  /// visible instead of silently truncating the graph.
  // Invariant: The caller of this `@unsafe` initializer vouches that the
  // buffers are pinned for the workspace's lifetime and used by nothing else;
  // their sizes are checked first against the node and edge capacity, and
  // nothing is read here.
  @_semantics("tarwin.context.any")
  @unsafe public init?(
    nodeCount: Int,
    edgeCount: Int,
    offsets: UnsafeMutableBufferPointer<Int>,
    targets: UnsafeMutableBufferPointer<Int>,
    indegrees: UnsafeMutableBufferPointer<Int>,
    queue: UnsafeMutableBufferPointer<Int>,
    order: UnsafeMutableBufferPointer<Int>,
    longest: UnsafeMutableBufferPointer<UInt64>,
    flags: UnsafeMutableBufferPointer<UInt8>
  ) {
    guard nodeCount >= 0, nodeCount <= Int(UInt32.max),
      edgeCount >= 0,
      offsets.count == nodeCount + 1,
      targets.count == edgeCount,
      indegrees.count == nodeCount,
      queue.count == nodeCount,
      order.count == nodeCount,
      longest.count == nodeCount,
      flags.count == nodeCount
    else { return nil }
    unsafe self.offsets = unsafe offsets
    unsafe self.targets = unsafe targets
    unsafe self.indegrees = unsafe indegrees
    unsafe self.queue = unsafe queue
    unsafe self.order = unsafe order
    unsafe self.longest = unsafe longest
    unsafe self.flags = unsafe flags
    self.nodeCount = nodeCount
    self.edgeCount = edgeCount
  }

  /// After a successful analysis, the exact worst activation depth starting
  /// at `node` under the checked direct-recursion rule. This is diagnostic
  /// output owned by the workspace; the global result is the maximum of these
  /// values. Its contents are meaningless after a failed analysis.
  // Invariant: `node` is checked below against `nodeCount`, the length of
  // `longest` that the initializer checked.
  @_semantics("tarwin.context.any")
  public func longestDepth(for node: Int) -> UInt64? {
    guard node >= 0, node < nodeCount else { return nil }
    return unsafe longest[node]
  }

  /// Analyze one immutable compiler-supplied call graph. The inputs are read
  /// once; their storage need not outlive this call. On success the returned
  /// maximum is the worst activation depth on any statically possible path,
  /// with direct self-recursion expanded by its explicit activation limit.
  /// Any malformed input or unsupported recursion shape invalidates the whole
  /// build result rather than producing a partial maximum.
  // Invariant: The node and edge counts are checked first against the workspace
  // capacity fixed by the initializer (`nodeCount + 1` offsets, `edgeCount`
  // targets, `nodeCount` of every other array). Every edge endpoint is checked
  // to be below `nodeCount` before it is used as an index; positions are prefix
  // sums bounded by `edgeCount`; queue and order positions count nodes and stay
  // below `nodeCount`.
  @_semantics("tarwin.context.any")
  public mutating func analyze(
    nodes: UnsafeBufferPointer<KernelStackNode>,
    edges: UnsafeBufferPointer<KernelCallEdge>
  ) -> KernelStackAnalysisResult {
    guard nodes.count == nodeCount, edges.count == edgeCount else {
      return .failure(.workspaceMismatch)
    }

    for index in 0..<nodeCount {
      guard unsafe nodes[index].activationLimit != 0 else {
        return .failure(.invalidNode(index))
      }
      unsafe offsets[index] = 0
      unsafe indegrees[index] = 0
      unsafe queue[index] = 0
      unsafe order[index] = 0
      unsafe longest[index] = 0
      unsafe flags[index] = 0
    }
    unsafe offsets[nodeCount] = 0

    // Count non-self outgoing edges while validating every edge and the
    // explicit bound required for direct recursion. Self edges are analyzed
    // through activation multipliers, not as ordinary adjacency, so they do
    // not make an otherwise acyclic call graph look cyclic to Kahn's walk.
    for edgeIndex in 0..<edgeCount {
      let edge = unsafe edges[edgeIndex]
      guard edge.caller < UInt32(nodeCount), edge.callee < UInt32(nodeCount) else {
        return .failure(.invalidEdge(edgeIndex))
      }
      let caller = Int(edge.caller)
      if caller == Int(edge.callee) {
        unsafe flags[caller] |= 1
        guard unsafe nodes[caller].activationLimit > 1 else {
          return .failure(.unboundedDirectRecursion(edge: edgeIndex))
        }
      } else {
        unsafe offsets[caller] += 1
        unsafe indegrees[Int(edge.callee)] += 1
      }
    }

    // Turn the per-node counts in offsets[0..<nodeCount] into prefix offsets
    // in place. `order` is a temporary write cursor during adjacency filling
    // and becomes the topological order afterwards.
    var running = 0
    for node in 0..<nodeCount {
      let count = unsafe offsets[node]
      unsafe offsets[node] = running
      running += count
    }
    unsafe offsets[nodeCount] = running
    for node in 0..<nodeCount { unsafe order[node] = unsafe offsets[node] }

    for edgeIndex in 0..<edgeCount {
      let edge = unsafe edges[edgeIndex]
      let caller = Int(edge.caller)
      guard caller != Int(edge.callee) else { continue }
      let position = unsafe order[caller]
      unsafe targets[position] = Int(edge.callee)
      unsafe order[caller] = position + 1
    }

    var queueHead = 0
    var queueTail = 0
    for node in 0..<nodeCount where unsafe indegrees[node] == 0 {
      unsafe queue[queueTail] = node
      queueTail += 1
    }

    var processed = 0
    while queueHead < queueTail {
      let node = unsafe queue[queueHead]
      queueHead += 1
      unsafe order[processed] = node
      processed += 1
      var position = unsafe offsets[node]
      while unsafe position < offsets[node + 1] {
        let callee = unsafe targets[position]
        unsafe indegrees[callee] -= 1
        if unsafe indegrees[callee] == 0 {
          unsafe queue[queueTail] = callee
          queueTail += 1
        }
        position += 1
      }
    }

    guard processed == nodeCount else {
      for node in 0..<nodeCount where unsafe indegrees[node] > 0 {
        return .failure(.unsupportedIndirectRecursion(node: node))
      }
      // Kahn's algorithm can fail only while an indegree remains. This branch
      // is defensive composition evidence for corrupted foreign storage.
      return .failure(.unsupportedIndirectRecursion(node: 0))
    }

    var maximum: UInt64 = 0
    var reverseIndex = nodeCount
    while reverseIndex != 0 {
      reverseIndex -= 1
      let node = unsafe order[reverseIndex]
      let frame = unsafe UInt64(nodes[node].frameBytes)
      let activations =
        unsafe flags[node] & 1 != 0
        ? UInt64(nodes[node].activationLimit)
        : UInt64(1)
      let ownDepth = frame * activations

      var deepestChild: UInt64 = 0
      var position = unsafe offsets[node]
      while unsafe position < offsets[node + 1] {
        let childDepth = unsafe longest[targets[position]]
        if childDepth > deepestChild { deepestChild = childDepth }
        position += 1
      }

      let (total, overflow) = ownDepth.addingReportingOverflow(deepestChild)
      guard !overflow else { return .failure(.depthOverflow(node: node)) }
      unsafe longest[node] = total
      if total > maximum { maximum = total }
    }
    return .success(maximumDepth: maximum)
  }
}

/// Largest depth admitted by Tarwin §8.3: exactly 80% of the architecture's
/// kernel or per-CPU exception stack. The comparison is exact, so a depth
/// equal to the budget passes and one byte above it fails the build.
@_semantics("tarwin.context.any")
public func kernelStackDepthWithinBudget(stackBytes: UInt64, maximumDepth: UInt64) -> Bool {
  // floor(stackBytes * 4 / 5), written without a widening multiply so even a
  // malformed large composition input fails closed instead of trapping.
  let budget = stackBytes / 5 * 4 + (stackBytes % 5) * 4 / 5
  return maximumDepth <= budget
}
