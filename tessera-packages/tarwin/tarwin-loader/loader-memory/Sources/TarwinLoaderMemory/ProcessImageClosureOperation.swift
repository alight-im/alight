import TarwinLoader
import TarwinLoaderLinking

// The whole batch closure operation of Tarwin.md section 7.2 steps 1 to 4:
// discover the imports of an already admitted open executable or framework,
// prove the dependency order, place and bind the images as one batch, and
// publish them in the process as one edge. The smaller operations remain
// public because a kernel composition must be able to size and pin their
// storage independently; this composition is the production sequencing of
// those operations, not a convenience wrapper with different authority.
//
// Ownership is deliberately explicit. The caller owns the root image before
// the call. Images discovery opens are closed exactly once on every refusal
// before batch ownership transfer. Once `installAndAdoptLinkClosure` accepts
// a well-formed batch it owns every non-reuse image, including the root, and
// its rollback or the process's eventual unload closes each one exactly
// once. A malformed batch refused before ownership transfer closes only the
// images discovery itself opened; the root remains the caller's.

private func closureOperationRebased<T>(
  _ buffer: UnsafeMutableBufferPointer<T>, count: Int
) -> UnsafeMutableBufferPointer<T> {
  UnsafeMutableBufferPointer(start: buffer.baseAddress, count: count)
}

private func closureOperationRebased<T>(
  _ buffer: UnsafeBufferPointer<T>, count: Int
) -> UnsafeBufferPointer<T> {
  UnsafeBufferPointer(start: buffer.baseAddress, count: count)
}

/// Caller-pinned storage of one complete discover-plan-install-publish
/// closure operation.
///
/// `discovery` shapes and bounds the closure. The remaining buffers are the
/// planner, resolution and publication scratch of the same maximum closure
/// capacity: `nodes`, `order`, `indegree`, `queue`, `handles`, `orderMarks`,
/// `installed` and `closureRecords` must have the discovery entry count;
/// `edgeStarts` one element more. `edges` bounds distinct dependency edges,
/// while `importWords` bounds their flat resolved import addresses. The
/// operation rebases every output to the discovered count. No hidden storage
/// is allocated: insufficient edge or import-address storage is an explicit
/// refusal and every overlap rule of discovery, dependency planning,
/// resolution, memory installation and adoption still applies. Every scratch
/// role must also be outside the installer's pinned memory and every process
/// table. Discovery entries remain rollback evidence across planning, so they
/// may not overlap any post-discovery write; the closure-shaped image, slot
/// and import-start input may not overlap planner output or scratch. Scratch
/// whose lifetime ends in one phase may be reused in a later phase when those
/// live-range rules still hold.
public struct LinkClosureLoadStorage {
  /// Discovery entries, hash storage and the closure-shaped output arrays.
  public var discovery: LinkClosureDiscoveryStorage
  /// Distinct dependency-edge extraction storage.
  public var edges: UnsafeMutableBufferPointer<LoaderDependencyEdge>
  /// Planner node storage, parallel to the closure images.
  public var nodes: UnsafeMutableBufferPointer<LoaderDependencyNode>
  /// The eager dependency order produced by the planner.
  public var order: UnsafeMutableBufferPointer<LoaderImageLoadStep>
  /// Planner indegree scratch.
  public var indegree: UnsafeMutableBufferPointer<UInt32>
  /// Planner queue scratch.
  public var queue: UnsafeMutableBufferPointer<UInt32>
  /// Planner per-node edge starts, one longer than the closure.
  public var edgeStarts: UnsafeMutableBufferPointer<UInt32>
  /// Flat resolved import-address output. The discovered import starts are
  /// reused as this array's slice boundaries.
  public var importWords: UnsafeMutableBufferPointer<UInt64>
  /// Resolution's module handles, parallel to closure images.
  public var handles: UnsafeMutableBufferPointer<ImageModuleHandle?>
  /// Resolution permutation scratch, parallel to closure images.
  public var orderMarks: UnsafeMutableBufferPointer<UInt32>
  /// Per-image install evidence, parallel to closure images.
  public var installed: UnsafeMutableBufferPointer<ProcessImageInstalled?>
  /// Publication records scratch, parallel to closure images.
  public var closureRecords: UnsafeMutableBufferPointer<ProcessImageRecords>

  public init(
    discovery: LinkClosureDiscoveryStorage,
    edges: UnsafeMutableBufferPointer<LoaderDependencyEdge>,
    nodes: UnsafeMutableBufferPointer<LoaderDependencyNode>,
    order: UnsafeMutableBufferPointer<LoaderImageLoadStep>,
    indegree: UnsafeMutableBufferPointer<UInt32>,
    queue: UnsafeMutableBufferPointer<UInt32>,
    edgeStarts: UnsafeMutableBufferPointer<UInt32>,
    importWords: UnsafeMutableBufferPointer<UInt64>,
    handles: UnsafeMutableBufferPointer<ImageModuleHandle?>,
    orderMarks: UnsafeMutableBufferPointer<UInt32>,
    installed: UnsafeMutableBufferPointer<ProcessImageInstalled?>,
    closureRecords: UnsafeMutableBufferPointer<ProcessImageRecords>
  ) {
    self.discovery = discovery
    self.edges = edges
    self.nodes = nodes
    self.order = order
    self.indegree = indegree
    self.queue = queue
    self.edgeStarts = edgeStarts
    self.importWords = importWords
    self.handles = handles
    self.orderMarks = orderMarks
    self.installed = installed
    self.closureRecords = closureRecords
  }
}

/// What the complete closure operation came to. Every case except
/// `.published` leaves no image of the closure visible in the process.
/// Discovery-opened images are closed exactly once; on refusals made before
/// batch ownership transfer the caller's root image remains open.
public enum ProcessImageClosureLoad: Equatable {
  /// The closure is installed and visible; `first` is its first process
  /// entry and `count` how many entries this operation added.
  case published(first: Int, count: Int)
  /// Storage, image identity or planner input is malformed. No part of the
  /// batch was published; discovery-opened images were closed.
  case invalid
  /// Discovery storage cannot hold another distinct module.
  case full
  /// No installed framework supplies an imported module name.
  case missing
  /// The provider or installer cannot pin another image.
  case exhausted
  /// Image admission refused an imported framework.
  case refused(LoaderAdmissionRefusal)
  /// An import names no image in the dependency closure.
  case missingModule(image: UInt32)
  /// Edge storage ended before every distinct dependency edge was recorded.
  case edgeStorageFull
  /// Flat import-address storage ended before every import record's word.
  case importAddressStorageFull
  /// The closure has a dependency cycle.
  case cyclic
  /// The memory batch was well formed but could not be installed. Its
  /// complete rollback has already run.
  case installRefused(ProcessImageClosureInstall)
  /// Memory installation succeeded but process publication refused. The
  /// installed batch, bindings and opens have already been rolled back.
  case adoptionRefused(ProcessImageSetRefusal)
}

extension ProcessImageMemoryInstaller {
  /// Whether the complete operation's fixed-count storage agrees with the
  /// discovery closure capacity. Capacity-independent overlap is reproved by
  /// every lower layer before its first write.
  private static func closureLoadStorageShape(_ storage: LinkClosureLoadStorage) -> Bool {
    let capacity = storage.discovery.entries.count
    return capacity != 0 && storage.nodes.count == capacity
      && storage.order.count == capacity && storage.indegree.count == capacity
      && storage.queue.count == capacity && storage.edgeStarts.count == capacity + 1
      && storage.handles.count == capacity && storage.orderMarks.count == capacity
      && storage.installed.count == capacity && storage.closureRecords.count == capacity
  }

  /// Whether every scratch role of the complete operation is outside the
  /// persistent installer and process memory it can otherwise corrupt, and
  /// whether roles live across the planning boundary are separate from the
  /// writes planning makes. Lower layers prove the concurrent inputs they
  /// can see; this composition alone sees discovery entries that must
  /// survive planning for rollback, the closure-shaped batch input and the
  /// scratch of every phase at once. Scratch whose lifetime ends with one
  /// phase may deliberately be reused by a later phase.
  private func closureLoadStorageOwnership(
    _ storage: LinkClosureLoadStorage,
    process: borrowing ProcessImageSet<ProcessImageMemoryInstaller<Port, Provider>>
  ) -> Bool {
    guard
      let entriesExtent = loaderMemoryTypedExtent(storage.discovery.entries),
      let bucketsExtent = loaderMemoryTypedExtent(storage.discovery.buckets),
      let chainsExtent = loaderMemoryTypedExtent(storage.discovery.chains),
      let sortedExtent = loaderMemoryTypedExtent(storage.discovery.sorted),
      let imagesExtent = loaderMemoryTypedExtent(storage.discovery.images),
      let slotsExtent = loaderMemoryTypedExtent(storage.discovery.slots),
      let moduleImagesExtent = loaderMemoryTypedExtent(storage.discovery.moduleImages),
      let startsExtent = loaderMemoryTypedExtent(storage.discovery.importStarts),
      let edgesExtent = loaderMemoryTypedExtent(storage.edges),
      let nodesExtent = loaderMemoryTypedExtent(storage.nodes),
      let orderExtent = loaderMemoryTypedExtent(storage.order),
      let indegreeExtent = loaderMemoryTypedExtent(storage.indegree),
      let queueExtent = loaderMemoryTypedExtent(storage.queue),
      let edgeStartsExtent = loaderMemoryTypedExtent(storage.edgeStarts),
      let wordsExtent = loaderMemoryTypedExtent(storage.importWords),
      let handlesExtent = loaderMemoryTypedExtent(storage.handles),
      let marksExtent = loaderMemoryTypedExtent(storage.orderMarks),
      let installedExtent = loaderMemoryTypedExtent(storage.installed),
      let recordsExtent = loaderMemoryTypedExtent(storage.closureRecords)
    else { return false }

    func outsidePersistent<T>(
      _ buffer: UnsafeMutableBufferPointer<T>, _ extent: Range<UInt>
    ) -> Bool {
      separateFromPinnedMemory(extent) && process.scratchIsOutsideProcessStorage(buffer)
    }
    guard outsidePersistent(storage.discovery.entries, entriesExtent),
      outsidePersistent(storage.discovery.buckets, bucketsExtent),
      outsidePersistent(storage.discovery.chains, chainsExtent),
      outsidePersistent(storage.discovery.sorted, sortedExtent),
      outsidePersistent(storage.discovery.images, imagesExtent),
      outsidePersistent(storage.discovery.slots, slotsExtent),
      outsidePersistent(storage.discovery.moduleImages, moduleImagesExtent),
      outsidePersistent(storage.discovery.importStarts, startsExtent),
      outsidePersistent(storage.edges, edgesExtent),
      outsidePersistent(storage.nodes, nodesExtent),
      outsidePersistent(storage.order, orderExtent),
      outsidePersistent(storage.indegree, indegreeExtent),
      outsidePersistent(storage.queue, queueExtent),
      outsidePersistent(storage.edgeStarts, edgeStartsExtent),
      outsidePersistent(storage.importWords, wordsExtent),
      outsidePersistent(storage.handles, handlesExtent),
      outsidePersistent(storage.orderMarks, marksExtent),
      outsidePersistent(storage.installed, installedExtent),
      outsidePersistent(storage.closureRecords, recordsExtent)
    else { return false }

    // Discovery entries remain live after discovery precisely so a refusal
    // before batch ownership transfer can close exactly what discovery
    // opened. Every post-discovery write must therefore be outside them.
    guard loaderMemorySeparate(entriesExtent, edgesExtent),
      loaderMemorySeparate(entriesExtent, nodesExtent),
      loaderMemorySeparate(entriesExtent, orderExtent),
      loaderMemorySeparate(entriesExtent, indegreeExtent),
      loaderMemorySeparate(entriesExtent, queueExtent),
      loaderMemorySeparate(entriesExtent, edgeStartsExtent),
      loaderMemorySeparate(entriesExtent, wordsExtent),
      loaderMemorySeparate(entriesExtent, handlesExtent),
      loaderMemorySeparate(entriesExtent, marksExtent),
      loaderMemorySeparate(entriesExtent, installedExtent),
      loaderMemorySeparate(entriesExtent, recordsExtent)
    else { return false }

    // The closure-shaped images, slots and import starts are batch input
    // written by discovery but not inputs of the generic planner. Planning
    // writes must not be able to rewrite them before memory installation.
    func outsidePlanningWrites(_ extent: Range<UInt>) -> Bool {
      loaderMemorySeparate(extent, edgesExtent) && loaderMemorySeparate(extent, nodesExtent)
        && loaderMemorySeparate(extent, orderExtent) && loaderMemorySeparate(extent, indegreeExtent)
        && loaderMemorySeparate(extent, queueExtent) && loaderMemorySeparate(extent, edgeStartsExtent)
    }
    return outsidePlanningWrites(imagesExtent) && outsidePlanningWrites(slotsExtent)
      && outsidePlanningWrites(startsExtent)
  }

  /// Close every image discovery opened, never the caller's root. This is
  /// used only before batch ownership transfer; after that the batch's own
  /// rollback is the exact ownership path.
  private mutating func closeDiscoveredClosureImages(
    entries: UnsafeMutableBufferPointer<LinkClosureDiscoveryEntry>, count: Int
  ) {
    guard count > 1 else { return }
    for index in stride(from: count - 1, through: 1, by: -1) {
      if !entries[index].reuseExisting { close(entries[index].slot) }
    }
  }

  /// Discover, plan, install and publish the dependency closure of the
  /// already open image `root` as one loader operation.
  ///
  /// The root must have been opened through this installer and must carry
  /// catalog-provider linkage evidence. Discovery opens every missing
  /// transitive framework exactly once, `planModuleDependencyOrder` extracts
  /// canonical dependency edges and emits eager order, and
  /// `installAndAdoptLinkClosure` performs placement-first batch memory
  /// installation and atomic process publication using the installer's
  /// current initializer context. `moduleRecords` must be the exact pinned
  /// backing with which the process's module table was constructed.
  ///
  /// On `.published` every non-reuse image, including the caller's root, is
  /// owned by the process and will close through rollback or
  /// `unloadAll`. On `.invalid`, `.full`, `.missing`, `.exhausted`,
  /// `.refused`, `.missingModule`, `.edgeStorageFull`,
  /// `.importAddressStorageFull` or `.cyclic`, no batch ownership transfer
  /// occurred: images discovery opened have been closed here and the root
  /// remains the caller's open image. On `.installRefused` or
  /// `.adoptionRefused` the batch edge accepted the opens and its complete
  /// rollback has already closed them, including the root.
  public mutating func loadLinkClosure(
    root: Int,
    process: inout ProcessImageSet<ProcessImageMemoryInstaller<Port, Provider>>,
    storage: LinkClosureLoadStorage,
    moduleRecords: UnsafeMutableBufferPointer<ImageModuleRecord>
  ) -> ProcessImageClosureLoad {
    guard pinnedMemoryIsOwned, Self.closureLoadStorageShape(storage),
      process.modules.usesBacking(moduleRecords),
      closureLoadStorageOwnership(storage, process: process)
    else { return .invalid }

    let discovery = discoverLinkClosure(
      root: root, process: process, storage: storage.discovery)
    let count: Int
    switch discovery {
    case .discovered(let discovered): count = discovered
    case .invalid: return .invalid
    case .full: return .full
    case .missing: return .missing
    case .exhausted: return .exhausted
    case .refused(let refusal): return .refused(refusal)
    }

    let capacity = storage.discovery.entries.count
    let entries = storage.discovery.entries
    let images = closureOperationRebased(storage.discovery.images, count: count)
    let slots = closureOperationRebased(storage.discovery.slots, count: count)
    let moduleImages = closureOperationRebased(storage.discovery.moduleImages, count: count)
    let starts = closureOperationRebased(storage.discovery.importStarts, count: count + 1)
    let order = closureOperationRebased(storage.order, count: count)
    let nodes = closureOperationRebased(storage.nodes, count: count)
    let indegree = closureOperationRebased(storage.indegree, count: count)
    let queue = closureOperationRebased(storage.queue, count: count)
    let edgeStarts = closureOperationRebased(storage.edgeStarts, count: count + 1)
    let handles = closureOperationRebased(storage.handles, count: count)
    let orderMarks = closureOperationRebased(storage.orderMarks, count: count)
    let installed = closureOperationRebased(storage.installed, count: count)
    let closureRecords = closureOperationRebased(storage.closureRecords, count: count)

    func closeDiscoveryOpened() {
      closeDiscoveredClosureImages(
        entries: UnsafeMutableBufferPointer(start: entries.baseAddress, count: capacity),
        count: count)
    }

    guard starts[count] <= UInt64(storage.importWords.count) else {
      closeDiscoveryOpened()
      return .importAddressStorageFull
    }
    let words = closureOperationRebased(storage.importWords, count: Int(starts[count]))

    switch planModuleDependencyOrder(
      images: UnsafeBufferPointer(moduleImages), edgeStorage: storage.edges,
      nodeStorage: nodes, order: order, indegree: indegree, queue: queue,
      edgeStarts: edgeStarts)
    {
    case .planned: break
    case .invalid:
      closeDiscoveryOpened()
      return .invalid
    case .missingModule(let image):
      closeDiscoveryOpened()
      return .missingModule(image: image)
    case .edgeStorageFull:
      closeDiscoveryOpened()
      return .edgeStorageFull
    case .cyclic:
      closeDiscoveryOpened()
      return .cyclic
    }

    let publication = installAndAdoptLinkClosure(
      process: &process, images: images, slots: UnsafeBufferPointer(slots),
      order: UnsafeBufferPointer(order),
      addresses: LinkClosureImportAddresses(
        words: words, starts: UnsafeBufferPointer(starts)),
      handles: handles, orderMarks: orderMarks, moduleRecords: moduleRecords,
      installed: installed, closureRecords: closureRecords, context: context)
    switch publication {
    case .published(let first, let added):
      return .published(first: first, count: added)
    case .invalid:
      // The composition edge defines this as a refusal before ownership
      // transfer. Discovery opened every non-root image represented here,
      // so close those opens rather than leaking them behind a malformed
      // caller-pinned storage contract. The root remains its caller's.
      closeDiscoveryOpened()
      return .invalid
    case .installRefused(let refusal):
      return .installRefused(refusal)
    case .adoptionRefused(let refusal):
      return .adoptionRefused(refusal)
    }
  }
}
