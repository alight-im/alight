import TarwinLoader

/// One authenticated image taking part in a dependency-order proof.
///
/// The module name and `.tirload` section are borrowed immutable bytes. `name`
/// is empty only for an image nothing imports, ordinarily the executable that
/// roots the graph. This value carries no authority by itself: it is the
/// dependency-planning view of an image that section 7.2 steps 1 and 2 have
/// already admitted.
public struct LinkModuleImage {
  public let name: UnsafeRawBufferPointer
  public let directory: LoaderDirectory
  public let section: UnsafeRawBufferPointer
  public let alreadyLoaded: Bool

  public init(
    name: UnsafeRawBufferPointer, directory: LoaderDirectory,
    section: UnsafeRawBufferPointer, alreadyLoaded: Bool = false
  ) {
    self.name = name
    self.directory = directory
    self.section = section
    self.alreadyLoaded = alreadyLoaded
  }
}

public enum ModuleDependencyOrder: Equatable {
  /// `order` holds every image exactly once, dependency before dependent, and
  /// the first `edgeCount` elements of edge storage are the canonical unique
  /// dependency edges.
  case planned(edgeCount: Int)
  /// Input storage, image names or an import table is malformed.
  case invalid
  /// An import names no image in the dependency closure.
  case missingModule(image: UInt32)
  /// Edge storage ended before the imports of the image were all recorded.
  case edgeStorageFull
  /// No order exists because the graph has a dependency cycle.
  case cyclic
}

private func linkExtent(_ base: UnsafeRawPointer?, _ bytes: Int) -> Range<UInt>? {
  guard bytes >= 0 else { return nil }
  if bytes == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(bytes) <= UInt.max - start else { return nil }
  return start..<(start + UInt(bytes))
}

private func typedLinkExtent<T>(_ buffer: UnsafeBufferPointer<T>) -> Range<UInt>? {
  guard buffer.count <= Int.max / MemoryLayout<T>.stride else { return nil }
  return linkExtent(
    UnsafeRawPointer(buffer.baseAddress), buffer.count * MemoryLayout<T>.stride)
}

private func mutableTypedLinkExtent<T>(_ buffer: UnsafeMutableBufferPointer<T>) -> Range<UInt>? {
  typedLinkExtent(UnsafeBufferPointer(buffer))
}

private func rawLinkExtent(_ buffer: UnsafeRawBufferPointer) -> Range<UInt>? {
  linkExtent(buffer.baseAddress, buffer.count)
}

private func separate(_ left: Range<UInt>?, _ right: Range<UInt>?) -> Bool {
  guard let left, let right else { return false }
  return !left.overlaps(right)
}

private func compareNames(_ left: UnsafeRawBufferPointer, _ right: UnsafeRawBufferPointer) -> Int {
  let count = min(left.count, right.count)
  for index in 0..<count {
    let a = left[index]
    let b = right[index]
    if a != b { return a < b ? -1 : 1 }
  }
  if left.count == right.count { return 0 }
  return left.count < right.count ? -1 : 1
}

private func edgeBefore(_ left: LoaderDependencyEdge, _ right: LoaderDependencyEdge) -> Bool {
  if left.dependency != right.dependency { return left.dependency < right.dependency }
  return left.dependent < right.dependent
}

private func sameEdge(_ left: LoaderDependencyEdge, _ right: LoaderDependencyEdge) -> Bool {
  left.dependency == right.dependency && left.dependent == right.dependent
}

private func siftEdgesDown(
  _ edges: UnsafeMutableBufferPointer<LoaderDependencyEdge>, _ root: Int, _ count: Int
) {
  var at = root
  while true {
    let left = at * 2 + 1
    guard left < count else { return }
    var largest = left
    let right = left + 1
    if right < count && edgeBefore(edges[left], edges[right]) { largest = right }
    guard edgeBefore(edges[at], edges[largest]) else { return }
    let temporary = edges[at]
    edges[at] = edges[largest]
    edges[largest] = temporary
    at = largest
  }
}

private func sortEdges(_ edges: UnsafeMutableBufferPointer<LoaderDependencyEdge>, count: Int) {
  if count < 2 { return }
  var root = count / 2
  while root > 0 {
    root -= 1
    siftEdgesDown(edges, root, count)
  }
  var end = count
  while end > 1 {
    end -= 1
    let temporary = edges[0]
    edges[0] = edges[end]
    edges[end] = temporary
    siftEdgesDown(edges, 0, end)
  }
}

/// Extract the module dependency edges of a closure of authenticated images
/// and prove its eager load order.
///
/// Tarwin binds imports eagerly, so dependency order is part of linkage, not
/// an installation preference. Images are input in strictly ascending module
/// name order (raw UTF-8 bytes), with at most one empty root image first. Every
/// distinct `(dependent, dependency)` pair discovered in `.tirload` import
/// records is emitted into `edgeStorage`, heap-sorted into the canonical order
/// `planEagerImageLoadOrder` requires and made unique before planning.
/// Repetitions of one dependency through several imported symbols are
/// suppressed while scanning, so edge storage bounds distinct graph edges,
/// not attacker-chosen import repetitions. Missing modules and cycles refuse
/// the whole closure; no partial order is presented as usable.
///
/// The cost is one pass over all import records plus `e log e` ordering of `e`
/// unique edges. No module's import list is scanned once per image. Output
/// storage is caller-pinned and must be disjoint from the input images and all
/// name and loader-record bytes. After `.planned`, `order[0..<images.count]`
/// is the order; after every other result output contents are unspecified.
public func planModuleDependencyOrder(
  images: UnsafeBufferPointer<LinkModuleImage>,
  edgeStorage: UnsafeMutableBufferPointer<LoaderDependencyEdge>,
  nodeStorage: UnsafeMutableBufferPointer<LoaderDependencyNode>,
  order: UnsafeMutableBufferPointer<LoaderImageLoadStep>,
  indegree: UnsafeMutableBufferPointer<UInt32>,
  queue: UnsafeMutableBufferPointer<UInt32>,
  edgeStarts: UnsafeMutableBufferPointer<UInt32>
) -> ModuleDependencyOrder {
  let count = images.count
  guard count > 0, count <= Int(UInt32.max),
    nodeStorage.count == count, order.count == count,
    indegree.count == count, queue.count == count,
    edgeStarts.count == count + 1
  else { return .invalid }

  guard let imagesExtent = typedLinkExtent(images),
    let edgesExtent = mutableTypedLinkExtent(edgeStorage),
    let nodesExtent = mutableTypedLinkExtent(nodeStorage),
    let orderExtent = mutableTypedLinkExtent(order),
    let indegreeExtent = mutableTypedLinkExtent(indegree),
    let queueExtent = mutableTypedLinkExtent(queue),
    let startsExtent = mutableTypedLinkExtent(edgeStarts)
  else { return .invalid }
  // Keep the disjointness proof scalar: this package is part of the kernel
  // loader and must not allocate even a fixed array of extents.
  guard separate(edgesExtent, imagesExtent), separate(nodesExtent, imagesExtent),
    separate(orderExtent, imagesExtent), separate(indegreeExtent, imagesExtent),
    separate(queueExtent, imagesExtent), separate(startsExtent, imagesExtent),
    separate(edgesExtent, nodesExtent), separate(edgesExtent, orderExtent),
    separate(edgesExtent, indegreeExtent), separate(edgesExtent, queueExtent),
    separate(edgesExtent, startsExtent), separate(nodesExtent, orderExtent),
    separate(nodesExtent, indegreeExtent), separate(nodesExtent, queueExtent),
    separate(nodesExtent, startsExtent), separate(orderExtent, indegreeExtent),
    separate(orderExtent, queueExtent), separate(orderExtent, startsExtent),
    separate(indegreeExtent, queueExtent), separate(indegreeExtent, startsExtent),
    separate(queueExtent, startsExtent)
  else { return .invalid }

  // The module table is a sorted binary-search table. An empty name is the
  // unimportable root and therefore sorts first; strict order rejects a second.
  for index in 0..<count {
    let image = images[index]
    guard let nameExtent = rawLinkExtent(image.name), let sectionExtent = rawLinkExtent(image.section)
    else { return .invalid }
    guard separate(nameExtent, edgesExtent), separate(nameExtent, nodesExtent),
      separate(nameExtent, orderExtent), separate(nameExtent, indegreeExtent),
      separate(nameExtent, queueExtent), separate(nameExtent, startsExtent),
      separate(sectionExtent, edgesExtent), separate(sectionExtent, nodesExtent),
      separate(sectionExtent, orderExtent), separate(sectionExtent, indegreeExtent),
      separate(sectionExtent, queueExtent), separate(sectionExtent, startsExtent)
    else { return .invalid }
    if index != 0 {
      guard compareNames(images[index - 1].name, image.name) < 0 else { return .invalid }
    }
  }

  func moduleIndex(of name: UnsafeRawBufferPointer) -> UInt32? {
    var low = 0
    var high = count
    while low < high {
      let middle = low + (high - low) / 2
      let ordering = compareNames(images[middle].name, name)
      if ordering == 0 { return UInt32(middle) }
      if ordering < 0 { low = middle + 1 } else { high = middle }
    }
    return nil
  }

  var edgeCount = 0
  // A module may import another module through many symbols. Only the first
  // import is a dependency edge; recording every repetition before the
  // canonical sort would let duplicate imports exhaust edge storage even when
  // every distinct edge fits. `indegree` is planner scratch and is fully
  // initialized by `planEagerImageLoadOrder`, so extraction can use it as one
  // generation-tagged mark a dependency: the dependent's number is unique for
  // the whole extraction, so a stale mark of an earlier dependent can never
  // suppress this dependent's first edge. Zeroing the marks once keeps the
  // scan proportional to the closure; a bitset rezeroed for every dependent
  // would cost images²/32 even when the graph has no repeated imports.
  for index in 0..<count { indegree[index] = 0 }
  for imageIndex in 0..<count {
    let image = images[imageIndex]
    guard var cursor = LoaderImportCursor(image.directory, section: image.section)
    else { return .invalid }
    let dependentMark = UInt32(imageIndex + 1)
    while let record = cursor.next() {
      guard record.module.lowerBound >= 0, record.module.upperBound <= image.section.count
      else { return .invalid }
      let module = UnsafeRawBufferPointer(rebasing: image.section[record.module])
      guard !module.isEmpty, let dependency = moduleIndex(of: module)
      else { return .missingModule(image: UInt32(imageIndex)) }
      // A self-import is the shortest dependency cycle. It is cyclic input,
      // not malformed edge ordering: the edge never reaches the core planner.
      if dependency == UInt32(imageIndex) { return .cyclic }
      let dependencyIndex = Int(dependency)
      if indegree[dependencyIndex] == dependentMark { continue }
      indegree[dependencyIndex] = dependentMark
      guard edgeCount < edgeStorage.count else { return .edgeStorageFull }
      edgeStorage[edgeCount] = LoaderDependencyEdge(
        dependent: UInt32(imageIndex), dependency: dependency)
      edgeCount += 1
    }
  }

  sortEdges(edgeStorage, count: edgeCount)
  var uniqueCount = 0
  if edgeCount != 0 {
    uniqueCount = 1
    for index in 1..<edgeCount where !sameEdge(edgeStorage[index], edgeStorage[uniqueCount - 1]) {
      edgeStorage[uniqueCount] = edgeStorage[index]
      uniqueCount += 1
    }
  }

  for index in 0..<count {
    nodeStorage[index] = LoaderDependencyNode(alreadyLoaded: images[index].alreadyLoaded)
  }
  let edges = UnsafeBufferPointer(
    start: UnsafePointer(edgeStorage.baseAddress), count: uniqueCount)
  let nodes = UnsafeBufferPointer(
    start: UnsafePointer(nodeStorage.baseAddress), count: count)
  switch planEagerImageLoadOrder(
    nodes: nodes, edges: edges, order: order, indegree: indegree,
    queue: queue, edgeStarts: edgeStarts)
  {
  case .planned: return .planned(edgeCount: uniqueCount)
  case .invalid: return .invalid
  case .cyclic: return .cyclic
  }
}
