/// One function in the static kernel call graph supplied to stack analysis.
/// `frameBytes` is the compiler's worst activation-frame requirement for the
/// function after inlining decisions are fixed. `activationLimit` is the
/// maximum number of activations of this function on one kernel stack; one
/// means non-recursive. `statesActivationLimit` says the limit was stated for
/// this function rather than assumed.
///
/// Recursion is accepted only under a stated bound (section 8.1 rule 5). A
/// function that calls itself needs a limit greater than one. Functions that
/// call each other in a cycle each need a stated limit, and the cycle is then
/// charged every member's frame times its limit: no stack can hold more of
/// them than that, whatever order the activations take, so the result never
/// understates the depth. Without the bounds the build fails closed
/// (`TARWIN-K0002`).
public struct KernelStackNode: Equatable, Sendable {
  public var frameBytes: UInt32
  public var activationLimit: UInt32
  public var statesActivationLimit: Bool

  /// A limit above one is a stated bound; the default one states nothing.
  @_semantics("tarwin.context.any")
  public init(frameBytes: UInt32, activationLimit: UInt32 = 1) {
    self.frameBytes = frameBytes
    self.activationLimit = activationLimit
    self.statesActivationLimit = activationLimit > 1
  }

  /// A function whose bound is stated, including a stated bound of one for
  /// a member of a call cycle that is on the stack at most once.
  @_semantics("tarwin.context.any")
  public init(frameBytes: UInt32, statedActivationLimit: UInt32) {
    self.frameBytes = frameBytes
    self.activationLimit = statedActivationLimit
    self.statesActivationLimit = true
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
  /// `node` is in a call cycle through other functions and states no
  /// activation limit.
  case unsupportedIndirectRecursion(node: Int)
  case depthOverflow(node: Int)
}

public enum KernelStackAnalysisResult: Equatable, Sendable {
  case success(maximumDepth: UInt64)
  case failure(KernelStackAnalysisFailure)
}

/// Fixed caller-owned workspace for exact static kernel-stack analysis.
///
/// The algorithm first builds a compact adjacency representation, then finds
/// the strongly connected components of the graph (Pearce's one-array form of
/// Tarjan's algorithm, run with an explicit stack) and walks them callees
/// first, so analysis is O(nodeCount + edgeCount) time and O(nodeCount +
/// edgeCount) workspace. It allocates nothing and never recurses while
/// analyzing recursion in the input graph.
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
  /// at `node` under the checked recursion rules (every member of a call
  /// cycle reports the depth of the whole cycle). This is diagnostic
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
  /// with recursion expanded by its stated activation limits. Any malformed
  /// input or recursion without a stated bound invalidates the whole build
  /// result rather than producing a partial maximum.
  // Invariant: The node and edge counts are checked first against the workspace
  // capacity fixed by the initializer (`nodeCount + 1` offsets, `edgeCount`
  // targets, `nodeCount` of every other array). Every edge endpoint is checked
  // to be below `nodeCount` before it is used as an index; positions are prefix
  // sums bounded by `edgeCount`; the two stacks held in `queue` together hold
  // each node at most once, component numbers and group positions count nodes
  // and stay below `nodeCount`.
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
    // explicit bound required for direct recursion. Self edges are charged
    // through the activation limit, not kept as adjacency.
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
      }
    }

    // Turn the per-node counts in offsets[0..<nodeCount] into prefix offsets
    // in place. `order` is a temporary write cursor during adjacency filling.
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

    // Strongly connected components. `indegrees` holds each node's visit
    // index while it is open and its component number once closed (zero is
    // unvisited); `order` is the node's cursor into its callees; `queue`
    // holds the walk's stack from the front and the nodes waiting for their
    // component's root from the back. Flag bit 2 marks a node that is still
    // the root of its component. Component numbers count down from
    // nodeCount - 1 and a component closes after every component it calls,
    // so a callee's component always has the larger number.
    for node in 0..<nodeCount { unsafe order[node] = unsafe offsets[node] }
    var visitIndex = 1
    var component = nodeCount - 1
    var front = 0
    var back = nodeCount
    for start in 0..<nodeCount where unsafe indegrees[start] == 0 {
      unsafe queue[front] = start
      front += 1
      unsafe indegrees[start] = visitIndex
      visitIndex += 1
      unsafe flags[start] |= 2
      while front != 0 {
        let node = unsafe queue[front - 1]
        let cursor = unsafe order[node]
        if unsafe cursor < offsets[node + 1] {
          unsafe order[node] = cursor + 1
          let callee = unsafe targets[cursor]
          if unsafe indegrees[callee] == 0 {
            unsafe queue[front] = callee
            front += 1
            unsafe indegrees[callee] = visitIndex
            visitIndex += 1
            unsafe flags[callee] |= 2
          } else if unsafe indegrees[callee] < indegrees[node] {
            unsafe indegrees[node] = unsafe indegrees[callee]
            unsafe flags[node] &= ~2
          }
          continue
        }
        front -= 1
        if front != 0 {
          // Returning to the caller: it reaches whatever this node reached.
          let caller = unsafe queue[front - 1]
          if unsafe indegrees[node] < indegrees[caller] {
            unsafe indegrees[caller] = unsafe indegrees[node]
            unsafe flags[caller] &= ~2
          }
        }
        if unsafe flags[node] & 2 != 0 {
          visitIndex -= 1
          while unsafe back < nodeCount && indegrees[node] <= indegrees[queue[back]] {
            unsafe indegrees[queue[back]] = component
            back += 1
            visitIndex -= 1
          }
          unsafe indegrees[node] = component
          component -= 1
        } else {
          back -= 1
          unsafe queue[back] = node
        }
      }
    }

    // Group the nodes by component: `order` becomes the end of each
    // component's run in `queue`.
    for index in 0..<nodeCount { unsafe order[index] = 0 }
    for node in 0..<nodeCount { unsafe order[indegrees[node]] += 1 }
    running = 0
    for index in 0..<nodeCount {
      let count = unsafe order[index]
      unsafe order[index] = running
      running += count
    }
    for node in 0..<nodeCount {
      let number = unsafe indegrees[node]
      unsafe queue[order[number]] = node
      unsafe order[number] += 1
    }

    // Callees first. A component's depth is what its own activations can
    // hold plus the deepest component it calls.
    var maximum: UInt64 = 0
    var number = nodeCount
    while number != 0 {
      number -= 1
      let groupStart = unsafe number == 0 ? 0 : order[number - 1]
      let groupEnd = unsafe order[number]
      guard groupStart < groupEnd else { continue }
      let cyclic = groupEnd - groupStart > 1
      var own: UInt64 = 0
      var deepestCallee: UInt64 = 0
      for position in groupStart..<groupEnd {
        let node = unsafe queue[position]
        if unsafe cyclic && !nodes[node].statesActivationLimit {
          return .failure(.unsupportedIndirectRecursion(node: node))
        }
        let frame = unsafe UInt64(nodes[node].frameBytes)
        let activations =
          unsafe cyclic || flags[node] & 1 != 0
          ? UInt64(nodes[node].activationLimit)
          : UInt64(1)
        let (sum, overflow) = own.addingReportingOverflow(frame * activations)
        guard !overflow else { return .failure(.depthOverflow(node: node)) }
        own = sum
        var edge = unsafe offsets[node]
        while unsafe edge < offsets[node + 1] {
          let callee = unsafe targets[edge]
          if unsafe indegrees[callee] != number {
            let depth = unsafe longest[callee]
            if depth > deepestCallee { deepestCallee = depth }
          }
          edge += 1
        }
      }
      let (total, overflow) = own.addingReportingOverflow(deepestCallee)
      guard !overflow else {
        return unsafe .failure(.depthOverflow(node: queue[groupStart]))
      }
      for position in groupStart..<groupEnd { unsafe longest[queue[position]] = total }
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
