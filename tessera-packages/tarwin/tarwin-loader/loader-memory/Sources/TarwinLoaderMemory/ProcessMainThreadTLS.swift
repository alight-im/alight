import TarwinLoader
import TarwinMM

/// The outcome of composing process image evidence into the main thread's
/// static-TLS area.
public enum ProcessMainThreadAreaPreparation: Equatable {
  /// The area was created; the value is the main thread's thread pointer.
  case made(UInt64)
  /// The process already had its main-thread area.
  case alreadyMade
  /// The installer is not the exclusive owner of its pinned slots, layout
  /// and frame storage. No process evidence can be trusted across that edge.
  case installerMemoryInvalid
  /// `imageScratch` cannot hold one evidence record for every image in the
  /// process. Nothing is written or mapped.
  case scratchTooSmall(required: Int)
  /// A process entry has no installer image or no bound thread-local
  /// evidence. For initial startup this is inconsistent process composition,
  /// not an image problem to repair by skipping the entry.
  case imageUnavailable(index: Int)
  /// The underlying area construction refused; its exact cause is retained.
  case refused(ProcessThreadAreaResult)
}

extension ProcessImageMemoryInstaller {
  /// Make the initial main-thread TLS and control-block area from exactly
  /// the images registered in `process`, in process load order.
  ///
  /// This is the composition edge between process image installation and the
  /// first initializer. It deliberately uses this installer's own static-TLS
  /// layout rather than accepting a second copy: the layout that reserved
  /// each image's block is the only layout whose offsets can interpret the
  /// process's `ProcessTLSImage` evidence. The surplus must already have
  /// been published by `finishLoad(context: .processMainThread)`, closing
  /// the initial-image set before any initializer or entry code needs TLS.
  ///
  /// `imageScratch` is caller-pinned parallel storage with capacity for the
  /// TLS-bearing startup images frozen when the surplus was first published,
  /// not simply the process's current count. That distinction keeps a
  /// late-loaded image out of the initial area if this edge is retried after
  /// one. Images without a static-TLS reservation have no block to copy and
  /// are not evidence elements. The storage is filled in process order and
  /// passed directly to `ProcessMainThreadArea.make`; no copy or allocation
  /// is made. The evidence scratch, output area record and copy scratch must
  /// also be disjoint from the installer's pinned slots, TLS layout and frame
  /// and from every pinned process table: they are write-capable inputs to
  /// this edge, so overlap could corrupt the state that gathers or proves
  /// the evidence while it is being used. Every
  /// image must still be open and bound in this installer. A nil entry is not
  /// skipped, because skipping an initial image would build a thread area for
  /// a different process than the registered one.
  ///
  /// The underlying constructor proves image order and block placement,
  /// template-page presence and non-executability, exact memory separation,
  /// object creation, template copying, control-block initialization and the
  /// guarded non-executable mapping. On any refusal after object creation it
  /// withdraws what it made; this wrapper adds no second ownership domain.
  ///
  /// The cost is linear in the process's initial images plus template bytes,
  /// which is unavoidable because every template must be copied once. It does
  /// not inspect images of other processes or recalculate already relocated
  /// template contents from the signed file.
  public func makeMainThreadArea(
    process: borrowing ProcessImageSet<Self>,
    imageScratch: UnsafeMutableBufferPointer<ProcessTLSImage>,
    space: UnsafePointer<UserAddressSpace>, base: UInt64,
    objects: UnsafePointer<MemoryObjectSpace>, area: UnsafeMutablePointer<ProcessThreadArea>,
    scratch: UnsafeMutableRawBufferPointer
  ) -> ProcessMainThreadAreaPreparation {
    guard pinnedMemoryIsOwned else { return .installerMemoryInvalid }
    let imageScratchExtent = loaderMemoryTypedExtent(imageScratch)
    let areaExtent = loaderMemoryExtent(
      UnsafeRawPointer(area), MemoryLayout<ProcessThreadArea>.stride)
    let scratchExtent = loaderMemoryExtent(scratch.baseAddress, scratch.count)
    guard
      separateFromPinnedMemory(imageScratchExtent),
      separateFromPinnedMemory(areaExtent),
      separateFromPinnedMemory(scratchExtent),
      process.extentIsOutsideProcessStorage(imageScratchExtent),
      process.extentIsOutsideProcessStorage(areaExtent),
      process.extentIsOutsideProcessStorage(scratchExtent)
    else { return .refused(.layoutRefused) }
    guard let initialCount = initialImageCount, initialCount <= process.count
    else { return .refused(.layoutRefused) }
    var required = 0
    for index in 0..<initialCount {
      guard let installed = process.image(at: index) else {
        return .imageUnavailable(index: index)
      }
      if threadLocals(of: installed) != nil { required += 1 }
    }
    guard imageScratch.count >= required else {
      return .scratchTooSmall(required: required)
    }
    var used = 0
    for index in 0..<initialCount {
      guard let installed = process.image(at: index) else {
        return .imageUnavailable(index: index)
      }
      if let image = threadLocals(of: installed) {
        imageScratch[used] = image
        used += 1
      }
    }
    let images = UnsafeBufferPointer(start: imageScratch.baseAddress, count: used)
    switch ProcessMainThreadArea.make(
      layout: layout.pointee, images: images, space: space, base: base,
      objects: objects, area: area, scratch: scratch)
    {
    case .made(let pointer): return .made(pointer)
    case .alreadyMade: return .alreadyMade
    case .layoutRefused: return .refused(.layoutRefused)
    case .imageRefused: return .refused(.imageRefused)
    case .outOfMemory: return .refused(.outOfMemory)
    case .templateUnreadable: return .refused(.templateUnreadable)
    case .mapFailed: return .refused(.mapFailed)
    }
  }
}
