/// One image in an eager dependency graph. Identity, authentication, target
/// admission and module resolution are established before graph construction;
/// node indexes here name only those already authenticated images.
public struct LoaderDependencyNode: Equatable {
  /// True when this exact image is already loaded in the target process. The
  /// image still participates in dependency ordering, but the emitted step
  /// tells the installer to reuse it rather than load or initialize it again.
  public let alreadyLoaded: Bool

  public init(alreadyLoaded: Bool) {
    self.alreadyLoaded = alreadyLoaded
  }
}

/// One eager dependency edge. `dependent` directly imports `dependency`.
/// Edge input must be strictly sorted by `(dependency, dependent)` with no
/// duplicate edge. That canonical order is the adjacency index input: it lets
/// planning cost stay proportional to the graph rather than scanning every
/// edge for every image.
public struct LoaderDependencyEdge: Equatable {
  public let dependent: UInt32
  public let dependency: UInt32

  public init(dependent: UInt32, dependency: UInt32) {
    self.dependent = dependent
    self.dependency = dependency
  }
}

/// One deterministic load-order step. Dependencies always precede their
/// dependents. A reused image is not loaded or initialized again, but remains
/// in the order so every dependent still has a complete authenticated graph.
public struct LoaderImageLoadStep: Equatable {
  public let image: UInt32
  public let reuseExisting: Bool

  public init(image: UInt32, reuseExisting: Bool) {
    self.image = image
    self.reuseExisting = reuseExisting
  }
}

public enum LoaderDependencyPlanResult: Equatable {
  case planned
  case invalid
  case cyclic
}

private func typedLoaderExtent(_ base: UnsafeRawPointer?, count: Int, stride: Int) -> Range<UInt>? {
  let (bytes, overflow) = count.multipliedReportingOverflow(by: stride)
  guard !overflow else { return nil }
  return relocationExtent(base, bytes)
}

private func immutableLoaderExtent<T>(_ buffer: UnsafeBufferPointer<T>) -> Range<UInt>? {
  typedLoaderExtent(
    UnsafeRawPointer(buffer.baseAddress), count: buffer.count,
    stride: MemoryLayout<T>.stride)
}

private func mutableLoaderExtent<T>(_ buffer: UnsafeMutableBufferPointer<T>) -> Range<UInt>? {
  typedLoaderExtent(
    UnsafeRawPointer(buffer.baseAddress), count: buffer.count,
    stride: MemoryLayout<T>.stride)
}

/// Plan the deterministic eager load order of one authenticated dependency
/// graph. The result contains every node exactly once, dependency before
/// dependent. Cycles are invalid input rather than being partially loaded:
/// Tarwin binds imports eagerly, so a cycle has no order in which every
/// import is bound before the image that needs it.
///
/// `nodes` and `edges` are immutable inputs. `order`, `indegree`, `queue`
/// and `edgeStarts` are caller-owned scratch/results; all four are exact-size
/// and disjoint from one another and the inputs. `edgeStarts` has one entry
/// per node plus a sentinel. Validation, indexing and planning together are
/// linear in nodes plus edges. False-like validation outcomes are represented
/// by `.invalid`; scratch contents are unspecified after any non-planned
/// result.
public func planEagerImageLoadOrder(
  nodes: UnsafeBufferPointer<LoaderDependencyNode>,
  edges: UnsafeBufferPointer<LoaderDependencyEdge>,
  order: UnsafeMutableBufferPointer<LoaderImageLoadStep>,
  indegree: UnsafeMutableBufferPointer<UInt32>,
  queue: UnsafeMutableBufferPointer<UInt32>,
  edgeStarts: UnsafeMutableBufferPointer<UInt32>
) -> LoaderDependencyPlanResult {
  let nodeCount = nodes.count
  guard nodeCount > 0, nodeCount <= Int(UInt32.max),
    edges.count <= Int(UInt32.max),
    order.count == nodeCount, indegree.count == nodeCount,
    queue.count == nodeCount, edgeStarts.count == nodeCount + 1,
    let nodesRange = immutableLoaderExtent(nodes),
    let edgesRange = immutableLoaderExtent(edges),
    let orderRange = mutableLoaderExtent(order),
    let indegreeRange = mutableLoaderExtent(indegree),
    let queueRange = mutableLoaderExtent(queue),
    let startsRange = mutableLoaderExtent(edgeStarts)
  else { return .invalid }
  // Keep overlap validation scalar: allocation is not part of the kernel
  // loader's dependency-planning contract, however small the temporary would be.
  if orderRange.overlaps(indegreeRange) || orderRange.overlaps(queueRange)
    || orderRange.overlaps(startsRange) || indegreeRange.overlaps(queueRange)
    || indegreeRange.overlaps(startsRange) || queueRange.overlaps(startsRange)
    || nodesRange.overlaps(orderRange) || nodesRange.overlaps(indegreeRange)
    || nodesRange.overlaps(queueRange) || nodesRange.overlaps(startsRange)
    || edgesRange.overlaps(orderRange) || edgesRange.overlaps(indegreeRange)
    || edgesRange.overlaps(queueRange) || edgesRange.overlaps(startsRange)
  {
    return .invalid
  }

  var previousDependency = UInt32.zero
  var previousDependent = UInt32.zero
  var hasPrevious = false
  for edge in edges {
    guard edge.dependent < nodeCount, edge.dependency < nodeCount,
      edge.dependent != edge.dependency
    else { return .invalid }
    if hasPrevious {
      let afterPrevious = edge.dependency > previousDependency
        || (edge.dependency == previousDependency && edge.dependent > previousDependent)
      guard afterPrevious else { return .invalid }
    }
    previousDependency = edge.dependency
    previousDependent = edge.dependent
    hasPrevious = true
  }

  for index in 0..<nodeCount { indegree[index] = 0 }
  for edge in edges {
    indegree[Int(edge.dependent)] += 1
  }

  // Convert the canonical edge order into per-dependency start indexes in
  // one linear pass. Empty dependencies use the following edge index, and
  // the sentinel is exactly the edge count.
  var edgeAt = 0
  for node in 0..<nodeCount {
    edgeStarts[node] = UInt32(edgeAt)
    while edgeAt < edges.count && edges[edgeAt].dependency == UInt32(node) {
      edgeAt += 1
    }
  }
  guard edgeAt == edges.count else { return .invalid }
  edgeStarts[nodeCount] = UInt32(edges.count)

  var head = 0
  var tail = 0
  for index in 0..<nodeCount where indegree[index] == 0 {
    queue[tail] = UInt32(index)
    tail += 1
  }
  var emitted = 0
  while head < tail {
    let dependency = queue[head]
    head += 1
    order[emitted] = LoaderImageLoadStep(
      image: dependency, reuseExisting: nodes[Int(dependency)].alreadyLoaded)
    emitted += 1
    let start = Int(edgeStarts[Int(dependency)])
    let end = Int(dependency) + 1 < edgeStarts.count ? Int(edgeStarts[Int(dependency) + 1]) : edges.count
    guard start <= end, end <= edges.count else { return .invalid }
    for edgeAt in start..<end {
      let edge = edges[edgeAt]
      guard edge.dependency == dependency else { return .invalid }
      let dependent = Int(edge.dependent)
      guard indegree[dependent] != 0 else { return .invalid }
      indegree[dependent] -= 1
      if indegree[dependent] == 0 {
        queue[tail] = edge.dependent
        tail += 1
      }
    }
  }
  return emitted == nodeCount ? .planned : .cyclic
}
