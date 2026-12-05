import TarwinLoader

// Exact ownership of the pinned state the image cache and process-image
// loads mutate. These objects are caller-pinned precisely so the loader
// allocates nothing; that contract is meaningful only when their extents
// cannot rewrite one another or the immutable inputs and writable scratch a
// load uses.

func loaderMemoryExtent(_ base: UnsafeRawPointer?, _ bytes: Int) -> Range<UInt>? {
  guard bytes >= 0 else { return nil }
  if bytes == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(bytes) <= UInt.max - start else { return nil }
  return start..<(start + UInt(bytes))
}

func loaderMemoryTypedExtent<T>(_ buffer: UnsafeBufferPointer<T>) -> Range<UInt>? {
  guard buffer.count <= Int.max / MemoryLayout<T>.stride else { return nil }
  return loaderMemoryExtent(
    UnsafeRawPointer(buffer.baseAddress), buffer.count * MemoryLayout<T>.stride)
}

func loaderMemoryTypedExtent<T>(_ buffer: UnsafeMutableBufferPointer<T>) -> Range<UInt>? {
  loaderMemoryTypedExtent(UnsafeBufferPointer(buffer))
}

func loaderMemoryPointerExtent<T>(_ pointer: UnsafePointer<T>) -> Range<UInt>? {
  loaderMemoryExtent(UnsafeRawPointer(pointer), MemoryLayout<T>.stride)
}

func loaderMemorySeparate(_ left: Range<UInt>?, _ right: Range<UInt>?) -> Bool {
  guard let left, let right else { return false }
  return !left.overlaps(right)
}

/// Whether the fixed index and backing-state storage of an `ImageInstanceCache`
/// is pairwise disjoint. The buffers may be independently pinned or carved at
/// disjoint offsets of one pinned block; they may never overlap.
func imageCachePinnedMemoryOwnership(
  nodes: UnsafeMutableBufferPointer<ImageSharingCacheNode>,
  codes: UnsafeMutableBufferPointer<ImageCodeState>,
  datas: UnsafeMutableBufferPointer<ImageDataState>,
  records: UnsafeMutableBufferPointer<ImageInstanceRecord>,
  attachments: UnsafeMutableBufferPointer<ImageAttachment>
) -> Bool {
  guard let nodesExtent = loaderMemoryTypedExtent(nodes),
    let codesExtent = loaderMemoryTypedExtent(codes),
    let datasExtent = loaderMemoryTypedExtent(datas),
    let recordsExtent = loaderMemoryTypedExtent(records),
    let attachmentsExtent = loaderMemoryTypedExtent(attachments)
  else { return false }
  return loaderMemorySeparate(nodesExtent, codesExtent)
    && loaderMemorySeparate(nodesExtent, datasExtent)
    && loaderMemorySeparate(nodesExtent, recordsExtent)
    && loaderMemorySeparate(nodesExtent, attachmentsExtent)
    && loaderMemorySeparate(codesExtent, datasExtent)
    && loaderMemorySeparate(codesExtent, recordsExtent)
    && loaderMemorySeparate(codesExtent, attachmentsExtent)
    && loaderMemorySeparate(datasExtent, recordsExtent)
    && loaderMemorySeparate(datasExtent, attachmentsExtent)
    && loaderMemorySeparate(recordsExtent, attachmentsExtent)
}

private func imageInstancePinnedMemoryExtents(
  storage: ImageInstanceStorage, target: ImageProcessTarget
) -> (
  code: Range<UInt>, data: Range<UInt>, record: Range<UInt>, process: Range<UInt>,
  attachments: Range<UInt>
)? {
  guard let code = loaderMemoryPointerExtent(UnsafePointer(storage.code)),
    let data = loaderMemoryPointerExtent(UnsafePointer(storage.data)),
    let record = loaderMemoryPointerExtent(UnsafePointer(storage.record)),
    let process = loaderMemoryPointerExtent(UnsafePointer(target.data)),
    let attachments = loaderMemoryTypedExtent(storage.attachments)
  else { return nil }
  return (code, data, record, process, attachments)
}

/// The extents a `ProcessImageMemoryInstaller` owns for the process's
/// lifetime: its open-image slots, the static-TLS layout and its page frame.
/// They are caller-pinned so the installer allocates nothing; their exact
/// extents are the memory every install, rollback and page-in writeback may
/// mutate.
func processImageInstallerPinnedMemoryExtents<Machine: ImageDataMachine>(
  slots: UnsafeMutableBufferPointer<ProcessImageSlot<Machine>>,
  layout: UnsafeMutablePointer<StaticTLSLayout>,
  frame: UnsafeMutableBufferPointer<UInt8>
) -> (slots: Range<UInt>, layout: Range<UInt>, frame: Range<UInt>)? {
  guard let slotsExtent = loaderMemoryTypedExtent(slots),
    let layoutExtent = loaderMemoryPointerExtent(UnsafePointer(layout)),
    let frameExtent = loaderMemoryTypedExtent(frame)
  else { return nil }
  return (slotsExtent, layoutExtent, frameExtent)
}

/// Whether the installer's three pinned mutable extents are pairwise
/// disjoint. Overlap is not an image refusal discovered halfway through a
/// load: it is malformed caller memory that no installer operation may write.
func processImageInstallerPinnedMemoryOwnership<Machine: ImageDataMachine>(
  slots: UnsafeMutableBufferPointer<ProcessImageSlot<Machine>>,
  layout: UnsafeMutablePointer<StaticTLSLayout>,
  frame: UnsafeMutableBufferPointer<UInt8>
) -> Bool {
  guard let extents = processImageInstallerPinnedMemoryExtents(
    slots: slots, layout: layout, frame: frame)
  else { return false }
  return loaderMemorySeparate(extents.slots, extents.layout)
    && loaderMemorySeparate(extents.slots, extents.frame)
    && loaderMemorySeparate(extents.layout, extents.frame)
}

/// Whether one input or output extent is exactly outside every pinned extent
/// the installer may mutate. Nil is false, as it is elsewhere in the loader:
/// an extent that cannot be represented cannot be proved owned.
func processImageInstallerSeparateFromPinnedMemory<Machine: ImageDataMachine>(
  _ extent: Range<UInt>?,
  slots: UnsafeMutableBufferPointer<ProcessImageSlot<Machine>>,
  layout: UnsafeMutablePointer<StaticTLSLayout>,
  frame: UnsafeMutableBufferPointer<UInt8>
) -> Bool {
  guard let extents = processImageInstallerPinnedMemoryExtents(
    slots: slots, layout: layout, frame: frame)
  else { return false }
  return loaderMemorySeparate(extent, extents.slots)
    && loaderMemorySeparate(extent, extents.layout)
    && loaderMemorySeparate(extent, extents.frame)
}

/// Whether one extent is outside the installer's persistent open-image and
/// TLS state but not necessarily its page frame. Page-in entry points do not
/// use the installer's own frame, so a caller may deliberately reuse that
/// pinned page as their page-in scratch; what it may never overlap is state
/// the same operation reads or writes back.
func processImageInstallerSeparateFromPinnedStateMemory<Machine: ImageDataMachine>(
  _ extent: Range<UInt>?,
  slots: UnsafeMutableBufferPointer<ProcessImageSlot<Machine>>,
  layout: UnsafeMutablePointer<StaticTLSLayout>,
  frame: UnsafeMutableBufferPointer<UInt8>
) -> Bool {
  guard let extents = processImageInstallerPinnedMemoryExtents(
    slots: slots, layout: layout, frame: frame)
  else { return false }
  return loaderMemorySeparate(extent, extents.slots)
    && loaderMemorySeparate(extent, extents.layout)
}

/// Whether the instance state and process record a load mutates are pairwise
/// disjoint. A shared attachment table is valid; sharing any byte of it with
/// one of the states is not.
func imageInstancePinnedMemoryOwnership(
  storage: ImageInstanceStorage, target: ImageProcessTarget
) -> Bool {
  guard let extents = imageInstancePinnedMemoryExtents(storage: storage, target: target)
  else { return false }
  return loaderMemorySeparate(extents.code, extents.data)
    && loaderMemorySeparate(extents.code, extents.record)
    && loaderMemorySeparate(extents.code, extents.process)
    && loaderMemorySeparate(extents.code, extents.attachments)
    && loaderMemorySeparate(extents.data, extents.record)
    && loaderMemorySeparate(extents.data, extents.process)
    && loaderMemorySeparate(extents.data, extents.attachments)
    && loaderMemorySeparate(extents.record, extents.process)
    && loaderMemorySeparate(extents.record, extents.attachments)
    && loaderMemorySeparate(extents.process, extents.attachments)
}

/// The whole memory contract of `loadProcess`: the byte inputs and outputs
/// proved by `imageProcessLoadMemoryOwnership`, plus the pinned instance and
/// process states mutated across the operation and its rollback.
func imageProcessLoadPinnedMemoryOwnership(
  file: UnsafeRawBufferPointer, protections: UnsafeBufferPointer<UInt8>,
  staging: UnsafeMutableRawBufferPointer, frame: UnsafeMutableBufferPointer<UInt8>,
  storage: ImageInstanceStorage, target: ImageProcessTarget
) -> Bool {
  guard imageProcessLoadMemoryOwnership(
    file: file, protections: protections, staging: staging, frame: frame),
    imageInstancePinnedMemoryOwnership(storage: storage, target: target),
    let extents = imageInstancePinnedMemoryExtents(storage: storage, target: target),
    let fileExtent = loaderMemoryExtent(file.baseAddress, file.count),
    let protectionsExtent = loaderMemoryTypedExtent(protections),
    let stagingExtent = loaderMemoryExtent(staging.baseAddress, staging.count),
    let frameExtent = loaderMemoryTypedExtent(frame)
  else { return false }

  func separateFromState(_ input: Range<UInt>?) -> Bool {
    loaderMemorySeparate(input, extents.code)
      && loaderMemorySeparate(input, extents.data)
      && loaderMemorySeparate(input, extents.record)
      && loaderMemorySeparate(input, extents.process)
      && loaderMemorySeparate(input, extents.attachments)
  }
  return separateFromState(fileExtent) && separateFromState(protectionsExtent)
    && separateFromState(stagingExtent) && separateFromState(frameExtent)
}

/// Whether page-in scratch and evidence are exactly separate from the mutable
/// instance state population advances. Witness generation and the storage read
/// happen before verification, so either writable extent overlapping the code
/// state or attachment table could rewrite the bookkeeping the same page-in
/// then acts on. The immutable chaining values must be outside those mutable
/// extents too: publishing a page advances `populatedPages`, and a later
/// attachment withdrawal rewrites table links.
func imageInstancePageInMemoryOwnership(
  frame: UnsafeMutableBufferPointer<UInt8>,
  witnessScratch: UnsafeMutableRawBufferPointer,
  nodes: UnsafeBufferPointer<BlakeCv>,
  state: UnsafeMutablePointer<ImageCodeState>,
  attachments: UnsafeMutableBufferPointer<ImageAttachment>
) -> Bool {
  guard imagePageInMemoryOwnership(
    frame: frame, witnessScratch: witnessScratch, nodes: nodes),
    let frameExtent = loaderMemoryTypedExtent(frame),
    let witnessExtent = loaderMemoryExtent(witnessScratch.baseAddress, witnessScratch.count),
    let nodesExtent = loaderMemoryTypedExtent(nodes),
    let stateExtent = loaderMemoryPointerExtent(UnsafePointer(state)),
    let attachmentsExtent = loaderMemoryTypedExtent(attachments)
  else { return false }

  return loaderMemorySeparate(stateExtent, attachmentsExtent)
    && loaderMemorySeparate(frameExtent, stateExtent)
    && loaderMemorySeparate(frameExtent, attachmentsExtent)
    && loaderMemorySeparate(witnessExtent, stateExtent)
    && loaderMemorySeparate(witnessExtent, attachmentsExtent)
    && loaderMemorySeparate(nodesExtent, stateExtent)
    && loaderMemorySeparate(nodesExtent, attachmentsExtent)
}

/// The memory contract of `unloadProcess`: the final protection plan and the
/// page frame must survive the whole unload, and neither may be part of the
/// pinned instance or process state the unload rewrites.
func imageProcessUnloadPinnedMemoryOwnership(
  protections: UnsafeBufferPointer<UInt8>, frame: UnsafeMutableBufferPointer<UInt8>,
  storage: ImageInstanceStorage, target: ImageProcessTarget
) -> Bool {
  guard imageInstancePinnedMemoryOwnership(storage: storage, target: target),
    let extents = imageInstancePinnedMemoryExtents(storage: storage, target: target),
    let protectionsExtent = loaderMemoryTypedExtent(protections),
    let frameExtent = loaderMemoryTypedExtent(frame),
    loaderMemorySeparate(protectionsExtent, frameExtent)
  else { return false }

  func separateFromState(_ input: Range<UInt>?) -> Bool {
    loaderMemorySeparate(input, extents.code)
      && loaderMemorySeparate(input, extents.data)
      && loaderMemorySeparate(input, extents.record)
      && loaderMemorySeparate(input, extents.process)
      && loaderMemorySeparate(input, extents.attachments)
  }
  return separateFromState(protectionsExtent) && separateFromState(frameExtent)
}
