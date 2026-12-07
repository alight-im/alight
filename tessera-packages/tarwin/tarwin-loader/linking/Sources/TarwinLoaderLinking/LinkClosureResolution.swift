import TarwinLoader

/// One closure image taking part in batch symbol resolution: the validated
/// linkage half of section 7.2 step 3, the name other images import it by,
/// the export index of its instance and the load bias its placement fixed.
///
/// The root executable has an empty name and no export index; nothing imports
/// it. A framework image must carry the export index built from the same
/// authenticated file, or its dependents have nothing to resolve against.
public struct LinkClosureImage {
  public let validated: LinkValidatedImage
  /// Pinned immutable module-name bytes; empty for the executable.
  public let name: UnsafeRawBufferPointer
  /// The export index of the image's instance. A placement-first consumer
  /// that holds the image's authoritative instance resources (as
  /// `ProcessImageMemoryInstaller.installLinkClosure` does) overwrites it
  /// before resolution so caller-held closure assembly storage cannot
  /// substitute another image's exports.
  public var exports: ImageExportIndex?
  /// The image's load bias in the process: where its first byte is mapped.
  /// A placement-first consumer (one that fixes every base before
  /// resolving, as `ProcessImageMemoryInstaller.installLinkClosure` does)
  /// overwrites it once the image's placement is drawn.
  public var base: UInt64

  public init(
    validated: LinkValidatedImage, name: UnsafeRawBufferPointer,
    exports: ImageExportIndex?, base: UInt64
  ) {
    self.validated = validated
    self.name = name
    self.exports = exports
    self.base = base
  }
}

/// Lexicographic ordering of two pinned module names: negative, zero or
/// positive as `left` sorts before, with or after `right`. Empty names sort
/// before every nonempty name; closure validation uses that to admit at most
/// the root executable first.
public func compareLinkClosureModuleNames(
  _ left: UnsafeRawBufferPointer, _ right: UnsafeRawBufferPointer
) -> Int {
  let count = min(left.count, right.count)
  for index in 0..<count {
    let a = left[index]
    let b = right[index]
    if a != b { return a < b ? -1 : 1 }
  }
  if left.count == right.count { return 0 }
  return left.count < right.count ? -1 : 1
}

/// Flat, caller-pinned import-address storage for one closure.
///
/// `starts` has one element more than the closure has images. For image `i`,
/// `starts[i]..<starts[i + 1]` is its slice of `words`, in import record
/// order. Keeping the output in one validated extent makes overlap between
/// per-image address lists impossible to miss without a quadratic proof:
/// resolution checks that the starts are zero-based, monotone and end exactly
/// at the word count before writing anything.
public struct LinkClosureImportAddresses {
  public let words: UnsafeMutableBufferPointer<UInt64>
  public let starts: UnsafeBufferPointer<UInt64>

  public init(
    words: UnsafeMutableBufferPointer<UInt64>, starts: UnsafeBufferPointer<UInt64>
  ) {
    self.words = words
    self.starts = starts
  }

  /// Image `image`'s slice of the flat word storage. The index must be one
  /// of the closure the starts describe; resolution reproves the contract
  /// before writing through it.
  public func list(at image: Int) -> UnsafeMutableBufferPointer<UInt64> {
    let lower = Int(starts[image])
    let upper = Int(starts[image + 1])
    return UnsafeMutableBufferPointer(rebasing: words[lower..<upper])
  }
}

private func resolutionExtent(_ base: UnsafeRawPointer?, _ bytes: Int) -> Range<UInt>? {
  guard bytes >= 0 else { return nil }
  if bytes == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(bytes) <= UInt.max - start else { return nil }
  return start..<(start + UInt(bytes))
}

private func resolutionTypedExtent<T>(_ buffer: UnsafeBufferPointer<T>) -> Range<UInt>? {
  guard buffer.count <= Int.max / MemoryLayout<T>.stride else { return nil }
  return resolutionExtent(
    UnsafeRawPointer(buffer.baseAddress), buffer.count * MemoryLayout<T>.stride)
}

private func resolutionMutableTypedExtent<T>(
  _ buffer: UnsafeMutableBufferPointer<T>
) -> Range<UInt>? {
  resolutionTypedExtent(UnsafeBufferPointer(buffer))
}

private func resolutionRawExtent(_ buffer: UnsafeRawBufferPointer) -> Range<UInt>? {
  resolutionExtent(buffer.baseAddress, buffer.count)
}

private func resolutionSeparate(_ left: Range<UInt>?, _ right: Range<UInt>?) -> Bool {
  guard let left, let right else { return false }
  return !left.overlaps(right)
}

public enum LinkClosureResolution: Equatable {
  /// Every image's address list is written in import record order, and every
  /// closure module is bound in the process's module table at its base, its
  /// handle recorded in `handles` at the image's index.
  case resolved
  /// Storage sizes or extents disagree, the order is not a permutation of the
  /// images, an image's records are malformed or a module the plan marked as
  /// already loaded is not loaded in the table.
  case invalid
  /// Two closure images share a module name, or a closure module's name is
  /// already the name of another loaded module in the process.
  case duplicateModule(image: UInt32)
  /// A framework image has no export index or its metadata names another
  /// module.
  case malformedImage(image: UInt32)
  /// An import of the image could not be bound (`TIR-RT-0200`). Nothing is
  /// left bound in the module table.
  case linkFailure(image: UInt32, ImageLinkFailure)
}

/// Withdraw every binding a successful closure resolution left in a process's
/// module table, in the reverse of the dependency order that bound them, and
/// clear the parallel handle storage.
///
/// Resolution binds modules before their images are installed so dependents
/// can resolve eagerly. If staging, installation, protection or registration
/// of the closure fails before those images become reachable, the whole load
/// has failed and every newly bound closure module must be withdrawn before
/// the process can observe or reuse the names. Reused modules have nil handles
/// and are not touched. `order` is the same planned order passed to
/// `resolveLinkClosure`; reversing it withdraws dependents before the closure
/// dependencies they were resolved against. A final sweep keeps the operation
/// exactly-once even if the caller hands back a malformed order: no handle is
/// left behind, and a second withdrawal of one handle is never attempted.
/// Malformed overlapping ownership storage makes safe withdrawal
/// impossible, so the proof fails before any write instead.
///
/// `moduleRecords` must be the exact pinned backing storage with which
/// `modules` was initialized. It is passed separately because the table keeps
/// that storage private; the withdrawal writes records while reading handles
/// and order, so their extents must be disjoint before the first record write.
public func withdrawLinkClosureBindings(
  handles: UnsafeMutableBufferPointer<ImageModuleHandle?>,
  order: UnsafeBufferPointer<LoaderImageLoadStep>,
  moduleRecords: UnsafeMutableBufferPointer<ImageModuleRecord>,
  modules: inout ImageModuleTable
) {
  guard modules.usesBacking(moduleRecords),
    let handlesExtent = resolutionMutableTypedExtent(handles),
    let orderExtent = resolutionTypedExtent(order),
    let recordsExtent = resolutionMutableTypedExtent(moduleRecords),
    resolutionSeparate(recordsExtent, handlesExtent),
    resolutionSeparate(recordsExtent, orderExtent),
    resolutionSeparate(handlesExtent, orderExtent)
  else { return }
  if order.count == handles.count {
    var at = order.count
    while at > 0 {
      at -= 1
      let image = Int(order[at].image)
      if image < handles.count, let handle = handles[image] {
        _ = modules.withdraw(handle)
        handles[image] = nil
      }
    }
  }
  var at = handles.count
  while at > 0 {
    at -= 1
    if let handle = handles[at] {
      _ = modules.withdraw(handle)
      handles[at] = nil
    }
  }
}

/// Resolve the imports of a whole dependency-ordered closure against the
/// process's module table, binding each framework in turn.
///
/// This is the batch form of section 7.2 step 3's "binds imports eagerly
/// against the images already loaded or the frameworks it loads in turn" for
/// a closure whose order `planModuleDependencyOrder` proved: dependencies
/// bind before the dependents that import them, so each image's resolution
/// is one pass over its import records — the closure never costs the product
/// of images and imports. `images` are the planner's input array, still in
/// strictly ascending module-name order with at most one empty root first;
/// `order` indexes that array. Images the plan marked
/// `alreadyLoaded` must already be bound in the table and are neither
/// resolved again nor bound again.
///
/// `addresses` is the closure's flat pinned import-address output. Its starts
/// must be zero-based, monotone, one longer than `images` and end exactly at
/// the word count; image `i` then has exactly the import count recorded in its
/// directory. `handles` is parallel to `images` and `orderMarks` is pinned
/// scratch parallel to `images`; mark contents are unspecified after the call.
/// `moduleRecords` must be the exact pinned backing storage with which
/// `modules` was initialized; it is an explicit ownership witness because the
/// table keeps the storage private.
/// All three output extents are proved disjoint from the image, order and
/// start inputs, from the module-table record backing, from each other, and
/// from every immutable image file and module-name extent before anything is
/// written. The record backing is likewise proved disjoint from every input
/// and output: reserving, binding or rolling back a module must never rewrite
/// closure memory, and clearing resolution output must never rewrite a record.
/// The flat representation is
/// deliberate: it gives exact memory ownership in linear time, where a table
/// of independent nested buffers cannot prove pairwise overlap without a
/// quadratic scan. Export indexes remain caller-pinned immutable objects and
/// must not share storage with loader outputs.
///
/// Before any module is reserved or any address written, the order must be
/// proved to contain every image exactly once: a duplicated reusable or
/// empty-named step must not let resolution omit another closure image. The
/// proof is linear in the closure and uses the scratch the dependency planner
/// already requires. On `.resolved` the handles of the modules this call bound
/// are written at their image index (nil elsewhere): the images are not
/// installed yet, so an install failure before the image is mapped must
/// withdraw every handle at and past the failing step, newest first. On every
/// other result the call has withdrawn everything it reserved, newest first,
/// and the module table is as it was.
public func resolveLinkClosure(
  images: UnsafeBufferPointer<LinkClosureImage>,
  order: UnsafeBufferPointer<LoaderImageLoadStep>,
  addresses: LinkClosureImportAddresses,
  handles: UnsafeMutableBufferPointer<ImageModuleHandle?>,
  orderMarks: UnsafeMutableBufferPointer<UInt32>,
  moduleRecords: UnsafeMutableBufferPointer<ImageModuleRecord>,
  modules: inout ImageModuleTable
) -> LinkClosureResolution {
  let count = images.count
  guard count != 0, count <= Int(UInt32.max), order.count == count,
    handles.count == count, orderMarks.count == count,
    addresses.starts.count == count + 1, addresses.starts[0] == 0,
    addresses.starts[count] == UInt64(addresses.words.count),
    modules.usesBacking(moduleRecords)
  else { return .invalid }
  for at in 0..<count {
    guard addresses.starts[at] <= addresses.starts[at + 1] else { return .invalid }
  }

  guard
    let imageExtent = resolutionTypedExtent(images),
    let orderExtent = resolutionTypedExtent(order),
    let startsExtent = resolutionTypedExtent(addresses.starts),
    let wordsExtent = resolutionMutableTypedExtent(addresses.words),
    let handlesExtent = resolutionMutableTypedExtent(handles),
    let marksExtent = resolutionMutableTypedExtent(orderMarks),
    let recordsExtent = resolutionMutableTypedExtent(moduleRecords)
  else { return .invalid }

  func outputSeparate(from input: Range<UInt>?) -> Bool {
    resolutionSeparate(input, wordsExtent)
      && resolutionSeparate(input, handlesExtent)
      && resolutionSeparate(input, marksExtent)
  }
  // The module table's pinned records are mutable input/output state even
  // though the table type keeps them private. Reserving, binding or rolling
  // back records must never rewrite the closure inputs, the immutable image
  // evidence, or the outputs resolution is producing; conversely, clearing
  // those outputs must never rewrite a module record. The caller supplies
  // the same backing buffer it used to initialize `modules` as ownership
  // evidence because `ImageModuleTable` does not expose it.
  func recordsSeparate(from input: Range<UInt>?) -> Bool {
    resolutionSeparate(input, recordsExtent)
  }
  guard outputSeparate(from: imageExtent), outputSeparate(from: orderExtent),
    outputSeparate(from: startsExtent),
    recordsSeparate(from: imageExtent), recordsSeparate(from: orderExtent),
    recordsSeparate(from: startsExtent), recordsSeparate(from: wordsExtent),
    recordsSeparate(from: handlesExtent), recordsSeparate(from: marksExtent),
    resolutionSeparate(wordsExtent, handlesExtent),
    resolutionSeparate(wordsExtent, marksExtent),
    resolutionSeparate(handlesExtent, marksExtent)
  else { return .invalid }

  for index in 0..<count {
    let image = images[index]
    guard outputSeparate(from: resolutionRawExtent(image.validated.file)),
      outputSeparate(from: resolutionRawExtent(image.validated.section)),
      outputSeparate(from: resolutionRawExtent(image.name)),
      recordsSeparate(from: resolutionRawExtent(image.validated.file)),
      recordsSeparate(from: resolutionRawExtent(image.validated.section)),
      recordsSeparate(from: resolutionRawExtent(image.name))
    else { return .invalid }
    // A slice of the flat output is the image's import-address list by
    // contract. Prove that shape before the first scratch write rather than
    // letting a later per-image resolution discover it after earlier modules
    // were bound and rolled back. The validated directory's count is exact:
    // `validateLinkImage` has already made the table consume its bytes.
    guard UInt64(image.validated.directory[.imports].count)
      == addresses.starts[index + 1] - addresses.starts[index]
    else { return .invalid }
  }

  for at in 0..<count { orderMarks[at] = 0 }
  for step in order {
    let index = Int(step.image)
    guard index < count, orderMarks[index] == 0 else { return .invalid }
    orderMarks[index] = 1
  }

  func withdrawBound() {
    withdrawLinkClosureBindings(
      handles: handles, order: order, moduleRecords: moduleRecords, modules: &modules)
  }

  for at in 0..<count { handles[at] = nil }

  // `images` are the same strictly name-ordered closure the dependency
  // planner proved. Check that order here as well: resolution is a kernel
  // entry point, not a second caller of the planner's private precondition,
  // and duplicate module identity must be refused before any reservation is
  // taken. The scan is linear in the closure.
  for index in 1..<count {
    let ordering = compareLinkClosureModuleNames(images[index - 1].name, images[index].name)
    if ordering == 0 { return .duplicateModule(image: UInt32(index)) }
    guard ordering < 0 else { return .invalid }
  }

  for step in order {
    let index = Int(step.image)
    guard index < count else {
      withdrawBound()
      return .invalid
    }
    let image = images[index]
    if step.reuseExisting {
      if case .loaded = modules.state(of: image.name) {} else {
        withdrawBound()
        return .invalid
      }
      continue
    }
    let section = image.validated.section
    let imageAddresses = addresses.list(at: index)
    switch modules.resolve(
      image.validated.directory, section: section, addresses: imageAddresses)
    {
    case .resolved: break
    case .invalid:
      withdrawBound()
      return .invalid
    case .linkFailure(let failure):
      withdrawBound()
      return .linkFailure(image: step.image, failure)
    }
    guard !image.name.isEmpty else { continue }
    guard let exports = image.exports else {
      withdrawBound()
      return .malformedImage(image: step.image)
    }
    switch modules.reserve(name: image.name) {
    case .reserved(let handle):
      switch modules.bind(handle, exports: exports, base: image.base) {
      case .bound:
        handles[index] = handle
      case .misnamed:
        _ = modules.withdraw(handle)
        withdrawBound()
        return .malformedImage(image: step.image)
      case .unknown, .invalid:
        _ = modules.withdraw(handle)
        withdrawBound()
        return .invalid
      }
    case .present:
      withdrawBound()
      return .duplicateModule(image: step.image)
    case .full, .invalid:
      withdrawBound()
      return .invalid
    }
  }
  return .resolved
}
