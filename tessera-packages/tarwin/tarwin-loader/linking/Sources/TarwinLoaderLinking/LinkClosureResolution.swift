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
  public let exports: ImageExportIndex?
  /// The image's load bias in the process: where its first byte is mapped.
  public let base: UInt64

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

private func compareClosureModuleNames(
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

public enum LinkClosureResolution: Equatable {
  /// Every image's address list is written in import record order, and every
  /// closure module is bound in the process's module table at its base, its
  /// handle recorded in `handles` at the image's index.
  case resolved
  /// Storage sizes disagree, the order is not a permutation of the images,
  /// an image's records are malformed or a module the plan marked as already
  /// loaded is not loaded in the table.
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
public func withdrawLinkClosureBindings(
  handles: UnsafeMutableBufferPointer<ImageModuleHandle?>,
  order: UnsafeBufferPointer<LoaderImageLoadStep>,
  modules: inout ImageModuleTable
) {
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
/// `addressLists` and `handles` are parallel to `images` and pinned, disjoint
/// from every image section. `addressLists[i]` has exactly the import count
/// of image `i`; for images without imports it may be empty. `orderMarks` is
/// pinned scratch parallel to `images`; its contents are unspecified after the
/// call. Before any module is reserved or any address written, the order must
/// be proved to contain every image exactly once: a duplicated reusable or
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
  addressLists: UnsafeMutableBufferPointer<UnsafeMutableBufferPointer<UInt64>>,
  handles: UnsafeMutableBufferPointer<ImageModuleHandle?>,
  orderMarks: UnsafeMutableBufferPointer<UInt32>,
  modules: inout ImageModuleTable
) -> LinkClosureResolution {
  let count = images.count
  guard order.count == count, addressLists.count == count, handles.count == count,
    orderMarks.count == count
  else { return .invalid }

  for at in 0..<count { orderMarks[at] = 0 }
  for step in order {
    let index = Int(step.image)
    guard index < count, orderMarks[index] == 0 else { return .invalid }
    orderMarks[index] = 1
  }

  func withdrawBound() {
    withdrawLinkClosureBindings(handles: handles, order: order, modules: &modules)
  }

  for at in 0..<count { handles[at] = nil }

  // `images` are the same strictly name-ordered closure the dependency
  // planner proved. Check that order here as well: resolution is a kernel
  // entry point, not a second caller of the planner's private precondition,
  // and duplicate module identity must be refused before any reservation is
  // taken. The scan is linear in the closure.
  for index in 1..<count {
    let ordering = compareClosureModuleNames(images[index - 1].name, images[index].name)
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
    let addresses = addressLists[index]
    switch modules.resolve(
      image.validated.directory, section: section, addresses: addresses)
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
      case .unknown:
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
