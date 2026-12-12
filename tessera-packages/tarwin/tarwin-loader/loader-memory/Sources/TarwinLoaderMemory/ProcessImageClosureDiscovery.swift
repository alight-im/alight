import TarwinLoader
import TarwinLoaderLinking

// Discovery of the dependency closure of an open image (Tarwin.md section
// 7.2 step 3). The image's `.tirload` imports are read breadth-first from
// the immutable bytes the provider already pinned. A module absent from the
// process is opened exactly once through the catalog provider; a module the
// process already publishes is represented as a reuse node whose exact
// installed open-image evidence supplies the same linkage proof. The output
// is strictly ordered by module name and is shaped for
// `planModuleDependencyOrder`, `resolveLinkClosure` and
// `installAndAdoptLinkClosure`.
//
// Discovery allocates nothing. Its hash table, entries and output storage
// are caller-pinned; lookup is by module-name hash chain, so repeated imports
// do not rescan the closure. The root image remains its caller's open image
// on every failure. Images discovery itself opened are closed exactly once
// when discovery refuses; on success ownership passes to the batch closure
// install, whose rollback and process unload close them.

/// One discovered closure node in caller-pinned discovery storage.
public struct LinkClosureDiscoveryEntry {
  /// The installer's open-image slot. For a reuse node this is evidence used
  /// during discovery only; the final parallel slot is -1 so batch install
  /// never reinstalls or closes the already published image.
  public var slot: Int
  /// The whole-image linkage proof retained with the open image.
  public var validated: LinkValidatedImage
  /// The exact module-name bytes; empty for the process executable.
  public var name: UnsafeRawBufferPointer
  /// Whether the process already publishes this module.
  public var reuseExisting: Bool
  /// The discovery hash of `name`, retained so sorting and probing do not
  /// rehash bytes.
  public var hash: UInt64

  public init(
    slot: Int, validated: LinkValidatedImage, name: UnsafeRawBufferPointer,
    reuseExisting: Bool, hash: UInt64
  ) {
    self.slot = slot
    self.validated = validated
    self.name = name
    self.reuseExisting = reuseExisting
    self.hash = hash
  }
}

/// Caller-pinned input and output storage of closure discovery.
///
/// `entries` and `images` bound the closure. `buckets` must be a nonempty
/// power of two no smaller than `entries`, so distinct-module lookup remains
/// hash-chain work rather than a scan of the closure being discovered;
/// `chains`, `sorted`, `slots` and `moduleImages` must have the same count as
/// `entries`, and `importStarts` one element more. `images`,
/// `slots`, `moduleImages` and `importStarts` are written only in their first
/// `discovered count` elements (all `importStarts` elements through that
/// count), so the caller rebases them to the returned count for the planner
/// and batch installer. Every buffer must be outside the installer's pinned
/// memory and the process's entry, frame, module-record and registration
/// tables: discovery writes this scratch while both owners' persistent state
/// is live.
public struct LinkClosureDiscoveryStorage {
  public var entries: UnsafeMutableBufferPointer<LinkClosureDiscoveryEntry>
  public var buckets: UnsafeMutableBufferPointer<UInt32>
  public var chains: UnsafeMutableBufferPointer<UInt32>
  public var sorted: UnsafeMutableBufferPointer<UInt32>
  public var images: UnsafeMutableBufferPointer<LinkClosureImage>
  public var slots: UnsafeMutableBufferPointer<Int>
  public var moduleImages: UnsafeMutableBufferPointer<LinkModuleImage>
  public var importStarts: UnsafeMutableBufferPointer<UInt64>

  public init(
    entries: UnsafeMutableBufferPointer<LinkClosureDiscoveryEntry>,
    buckets: UnsafeMutableBufferPointer<UInt32>,
    chains: UnsafeMutableBufferPointer<UInt32>,
    sorted: UnsafeMutableBufferPointer<UInt32>,
    images: UnsafeMutableBufferPointer<LinkClosureImage>,
    slots: UnsafeMutableBufferPointer<Int>,
    moduleImages: UnsafeMutableBufferPointer<LinkModuleImage>,
    importStarts: UnsafeMutableBufferPointer<UInt64>
  ) {
    self.entries = entries
    self.buckets = buckets
    self.chains = chains
    self.sorted = sorted
    self.images = images
    self.slots = slots
    self.moduleImages = moduleImages
    self.importStarts = importStarts
  }
}

/// What discovering an opened image's dependency closure did.
public enum ProcessImageClosureDiscovery: Equatable {
  /// The closure is open and shaped in the first `count` output elements.
  case discovered(count: Int)
  /// Caller memory, open-image evidence, or module identity is malformed.
  case invalid
  /// Discovery storage cannot hold another distinct module.
  case full
  /// No installed framework supplies an imported module name.
  case missing
  /// The provider or installer cannot pin another image.
  case exhausted
  /// Image admission refused an imported framework.
  case refused(LoaderAdmissionRefusal)
}

extension ProcessImageMemoryInstaller {
  private static func discoveryHash(_ bytes: UnsafeRawBufferPointer) -> UInt64 {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in bytes { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3 }
    return hash ^ (hash >> 29)
  }

  private static func sameName(_ left: UnsafeRawBufferPointer, _ right: UnsafeRawBufferPointer)
    -> Bool
  {
    guard left.count == right.count else { return false }
    for at in 0..<left.count where left[at] != right[at] { return false }
    return true
  }

  private static func compareNames(_ left: UnsafeRawBufferPointer, _ right: UnsafeRawBufferPointer)
    -> Int
  {
    let count = min(left.count, right.count)
    for at in 0..<count {
      if left[at] != right[at] { return left[at] < right[at] ? -1 : 1 }
    }
    if left.count == right.count { return 0 }
    return left.count < right.count ? -1 : 1
  }

  private static func discoveryStorageShape(_ storage: LinkClosureDiscoveryStorage) -> Bool {
    let capacity = storage.entries.count
    return capacity != 0 && capacity <= Int(UInt32.max) && !storage.buckets.isEmpty
      && storage.buckets.count.nonzeroBitCount == 1
      && storage.buckets.count >= capacity && storage.buckets.count <= Int(UInt32.max)
      && storage.chains.count == capacity && storage.sorted.count == capacity
      && storage.images.count == capacity && storage.slots.count == capacity
      && storage.moduleImages.count == capacity && storage.importStarts.count == capacity + 1
  }

  /// The extents discovery writes must be pairwise disjoint and separate
  /// from the installer's pinned slots, TLS layout and page frame. This is
  /// not a complete proof of provider resource ownership (opening an image
  /// proves that separately); it is the proof that discovery bookkeeping
  /// cannot rewrite the closure-shaped output another part of the same call
  /// writes, or persistent installer state rollback and image ownership
  /// later depend on.
  private func discoveryStorageOwnership(
    _ storage: LinkClosureDiscoveryStorage,
    process: borrowing ProcessImageSet<ProcessImageMemoryInstaller<Port, Provider>>
  ) -> Bool {
    guard let entries = loaderMemoryTypedExtent(storage.entries),
      let buckets = loaderMemoryTypedExtent(storage.buckets),
      let chains = loaderMemoryTypedExtent(storage.chains),
      let sorted = loaderMemoryTypedExtent(storage.sorted),
      let images = loaderMemoryTypedExtent(storage.images),
      let slots = loaderMemoryTypedExtent(storage.slots),
      let moduleImages = loaderMemoryTypedExtent(storage.moduleImages),
      let importStarts = loaderMemoryTypedExtent(storage.importStarts)
    else { return false }
    // Keep the proof scalar: allocating even a fixed array of extents would
    // violate the kernel loader's no-allocation contract.
    guard separateFromPinnedMemory(entries) && separateFromPinnedMemory(buckets)
      && separateFromPinnedMemory(chains) && separateFromPinnedMemory(sorted)
      && separateFromPinnedMemory(images) && separateFromPinnedMemory(slots)
      && separateFromPinnedMemory(moduleImages) && separateFromPinnedMemory(importStarts)
      && process.scratchIsOutsideProcessStorage(storage.entries)
      && process.scratchIsOutsideProcessStorage(storage.buckets)
      && process.scratchIsOutsideProcessStorage(storage.chains)
      && process.scratchIsOutsideProcessStorage(storage.sorted)
      && process.scratchIsOutsideProcessStorage(storage.images)
      && process.scratchIsOutsideProcessStorage(storage.slots)
      && process.scratchIsOutsideProcessStorage(storage.moduleImages)
      && process.scratchIsOutsideProcessStorage(storage.importStarts)
    else { return false }
    return loaderMemorySeparate(entries, buckets) && loaderMemorySeparate(entries, chains)
      && loaderMemorySeparate(entries, sorted) && loaderMemorySeparate(entries, images)
      && loaderMemorySeparate(entries, slots) && loaderMemorySeparate(entries, moduleImages)
      && loaderMemorySeparate(entries, importStarts) && loaderMemorySeparate(buckets, chains)
      && loaderMemorySeparate(buckets, sorted) && loaderMemorySeparate(buckets, images)
      && loaderMemorySeparate(buckets, slots) && loaderMemorySeparate(buckets, moduleImages)
      && loaderMemorySeparate(buckets, importStarts) && loaderMemorySeparate(chains, sorted)
      && loaderMemorySeparate(chains, images) && loaderMemorySeparate(chains, slots)
      && loaderMemorySeparate(chains, moduleImages) && loaderMemorySeparate(chains, importStarts)
      && loaderMemorySeparate(sorted, images) && loaderMemorySeparate(sorted, slots)
      && loaderMemorySeparate(sorted, moduleImages) && loaderMemorySeparate(sorted, importStarts)
      && loaderMemorySeparate(images, slots) && loaderMemorySeparate(images, moduleImages)
      && loaderMemorySeparate(images, importStarts) && loaderMemorySeparate(slots, moduleImages)
      && loaderMemorySeparate(slots, importStarts)
      && loaderMemorySeparate(moduleImages, importStarts)
  }

  /// Close images discovery opened itself, never the root and never a reuse
  /// node. The root remains the caller's because discovery did not open it.
  private mutating func closeDiscoveredImages(
    entries: UnsafeMutableBufferPointer<LinkClosureDiscoveryEntry>, count: Int
  ) {
    guard count > 1 else { return }
    for index in stride(from: count - 1, through: 1, by: -1) {
      if !entries[index].reuseExisting { close(entries[index].slot) }
    }
  }

  private func discoveredIndex(
    _ name: UnsafeRawBufferPointer, hash: UInt64,
    entries: UnsafeMutableBufferPointer<LinkClosureDiscoveryEntry>,
    buckets: UnsafeMutableBufferPointer<UInt32>,
    chains: UnsafeMutableBufferPointer<UInt32>
  ) -> Int? {
    var probe = buckets[Int(hash & UInt64(buckets.count - 1))]
    while probe != 0 {
      let index = Int(probe - 1)
      let entry = entries[index]
      if entry.hash == hash, Self.sameName(entry.name, name) { return index }
      probe = chains[index]
    }
    return nil
  }

  /// Heap-sort discovery indices by module name. The ordering is a strict
  /// total byte ordering, the exact input contract of the closure planner.
  /// The sort is in caller-pinned storage and costs O(closure log closure),
  /// never a quadratic insertion pass at scale.
  private static func sortDiscovered(
    entries: UnsafeMutableBufferPointer<LinkClosureDiscoveryEntry>,
    sorted: UnsafeMutableBufferPointer<UInt32>, count: Int
  ) {
    func less(_ left: UInt32, _ right: UInt32) -> Bool {
      compareNames(entries[Int(left)].name, entries[Int(right)].name) < 0
    }
    func siftDown(_ start: Int, _ end: Int) {
      var root = start
      while root * 2 + 1 <= end {
        let child = root * 2 + 1
        var swap = root
        if less(sorted[swap], sorted[child]) { swap = child }
        if child + 1 <= end, less(sorted[swap], sorted[child + 1]) { swap = child + 1 }
        if swap == root { return }
        let value = sorted[root]
        sorted[root] = sorted[swap]
        sorted[swap] = value
        root = swap
      }
    }
    if count < 2 { return }
    var start = (count - 2) / 2
    while true {
      siftDown(start, count - 1)
      if start == 0 { break }
      start -= 1
    }
    var end = count - 1
    while end > 0 {
      let value = sorted[end]
      sorted[end] = sorted[0]
      sorted[0] = value
      end -= 1
      siftDown(0, end)
    }
  }

  /// Discover and open every distinct framework imported transitively by the
  /// already open image `root`, and shape the closure for the existing batch
  /// dependency planner and installer.
  ///
  /// The root must be open and uninstalled and must carry catalog-provider
  /// linkage evidence. A module already published in `process` is not opened
  /// again: its process entry must name the exact installed open image whose
  /// linkage evidence discovery copies. Thus reuse is process evidence, not
  /// a name lookup guess, and a corrupted/mismatched process table is invalid
  /// before anything new is opened for that edge.
  ///
  /// On `.discovered` every non-reuse output slot remains open for batch
  /// installation. `images` carries nil export indexes and zero bases: batch
  /// installation replaces them with the opened instances' exact indexes and
  /// placements immediately before resolution, while reuse nodes need neither.
  public mutating func discoverLinkClosure(
    root: Int,
    process: borrowing ProcessImageSet<ProcessImageMemoryInstaller<Port, Provider>>,
    storage: LinkClosureDiscoveryStorage
  ) -> ProcessImageClosureDiscovery {
    guard pinnedMemoryIsOwned, Self.discoveryStorageShape(storage),
      discoveryStorageOwnership(storage, process: process)
    else { return .invalid }
    guard let rootOpen = opened(root), rootOpen.bound == nil,
      let rootValidated = rootOpen.resources.validatedLink
    else { return .invalid }

    for index in storage.buckets.indices { storage.buckets[index] = 0 }
    for index in storage.chains.indices { storage.chains[index] = 0 }
    var count = 1
    storage.entries[0] = LinkClosureDiscoveryEntry(
      slot: root, validated: rootValidated, name: rootOpen.resources.name,
      reuseExisting: false, hash: Self.discoveryHash(rootOpen.resources.name))
    if !rootOpen.resources.name.isEmpty {
      let hash = storage.entries[0].hash
      let bucket = Int(hash & UInt64(storage.buckets.count - 1))
      storage.chains[0] = storage.buckets[bucket]
      storage.buckets[bucket] = 1
    }

    var scan = 0
    while scan < count {
      let entry = storage.entries[scan]
      guard var cursor = LoaderImportCursor(
        entry.validated.directory, section: entry.validated.section)
      else {
        closeDiscoveredImages(entries: storage.entries, count: count)
        return .invalid
      }
      while let record = cursor.next() {
        let name = UnsafeRawBufferPointer(rebasing: entry.validated.section[record.module])
        guard !name.isEmpty else {
          closeDiscoveredImages(entries: storage.entries, count: count)
          return .invalid
        }
        let hash = Self.discoveryHash(name)
        if discoveredIndex(
          name, hash: hash, entries: storage.entries,
          buckets: storage.buckets, chains: storage.chains) != nil
        { continue }

        var slot = -1
        var reuse = false
        var validated: LinkValidatedImage?
        var moduleName = name
        if case .loaded = process.modules.state(of: name) {
          guard let processEntry = process.modules.processEntry(of: name),
            let reusedSlot = process.image(at: processEntry),
            let reusedOpen = opened(reusedSlot), reusedOpen.bound != nil,
            let evidence = reusedOpen.resources.validatedLink,
            Self.sameName(reusedOpen.resources.name, name)
          else {
            closeDiscoveredImages(entries: storage.entries, count: count)
            return .invalid
          }
          slot = reusedSlot
          reuse = true
          validated = evidence
          moduleName = reusedOpen.resources.name
        } else {
          switch open(module: name) {
          case .opened(let openedSlot, _):
            guard let openedImage = opened(openedSlot), openedImage.bound == nil,
              let evidence = openedImage.resources.validatedLink,
              Self.sameName(openedImage.resources.name, name)
            else {
              close(openedSlot)
              closeDiscoveredImages(entries: storage.entries, count: count)
              return .invalid
            }
            slot = openedSlot
            validated = evidence
            moduleName = openedImage.resources.name
          case .missing:
            closeDiscoveredImages(entries: storage.entries, count: count)
            return .missing
          case .exhausted:
            closeDiscoveredImages(entries: storage.entries, count: count)
            return .exhausted
          case .refused(let refusal):
            closeDiscoveredImages(entries: storage.entries, count: count)
            return .refused(refusal)
          }
        }
        guard count < storage.entries.count, let evidence = validated else {
          if slot >= 0, !reuse { close(slot) }
          closeDiscoveredImages(entries: storage.entries, count: count)
          return .full
        }
        let index = count
        count += 1
        storage.entries[index] = LinkClosureDiscoveryEntry(
          slot: slot, validated: evidence, name: moduleName, reuseExisting: reuse, hash: hash)
        let bucket = Int(hash & UInt64(storage.buckets.count - 1))
        storage.chains[index] = storage.buckets[bucket]
        storage.buckets[bucket] = UInt32(index + 1)
      }
      scan += 1
    }

    for index in 0..<count { storage.sorted[index] = UInt32(index) }
    Self.sortDiscovered(entries: storage.entries, sorted: storage.sorted, count: count)
    storage.importStarts[0] = 0
    for output in 0..<count {
      let entry = storage.entries[Int(storage.sorted[output])]
      storage.images[output] = LinkClosureImage(
        validated: entry.validated, name: entry.name, exports: nil, base: 0)
      storage.slots[output] = entry.reuseExisting ? -1 : entry.slot
      storage.moduleImages[output] = entry.validated.moduleImage(
        named: entry.name, alreadyLoaded: entry.reuseExisting)
      storage.importStarts[output + 1] = storage.importStarts[output]
        + UInt64(entry.validated.directory[.imports].count)
    }
    return .discovered(count: count)
  }
}
