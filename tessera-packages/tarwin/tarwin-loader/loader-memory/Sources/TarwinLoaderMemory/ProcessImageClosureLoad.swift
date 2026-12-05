import TarwinLoader
import TarwinLoaderLinking

// Installing a whole dependency closure as one batch (Tarwin.md section 7.2
// step 3, decisions LD-156 to LD-159): placements first, then one atomic
// symbol resolution against the process's module table, then the installs
// in dependency order.
//
// The batch order is what eager binding means for a closure: resolution
// binds every framework at its fixed load bias before any image of the
// closure is written, so a link failure (`TIR-RT-0200`) is decided before
// memory is staged, never after half the closure is bound. Because import
// addresses resolve against fixed biases, every placement must be drawn
// before `resolveLinkClosure` runs; `placeOpen` fixes them and `install`
// consumes them.
//
// A failure anywhere in the batch leaves nothing of it in the process:
// images already installed are removed newest first (a dependent before
// what it was bound against), the bindings resolution took are withdrawn
// in the reverse of the order that bound them, placements nothing was
// installed into are withdrawn, and every image the batch opened is
// closed exactly once. Images the plan marked as already loaded are the
// process's own modules: they are neither placed, installed nor closed.

/// What installing one closure batch came to.
public enum ProcessImageClosureInstall: Equatable {
  /// Every image of the closure is installed; `installed` holds each
  /// image's evidence at its closure index (nil for a reused module).
  case installed
  /// Inputs disagree: counts, a reused step with a slot, a new step without
  /// an open uninstalled image, or evidence that is not the slot image's.
  /// Nothing was touched.
  case invalid
  /// The process's address space had no room for the image. Nothing of the
  /// closure remains in the process.
  case noPlacement(image: UInt32)
  /// Batch resolution refused the closure; the result says why. Nothing of
  /// the closure remains in the process.
  case resolution(LinkClosureResolution)
  /// The installer refused to bind and seal the image. Nothing of the
  /// closure remains in the process; `lastRefusal` says why.
  case installRefused(image: UInt32)
}

extension ProcessImageMemoryInstaller {
  /// Install a whole validated, dependency-planned closure as one batch.
  ///
  /// `images` is the closure in the planner's strictly ascending
  /// module-name order, parallel to `slots`: the installer slot of each
  /// image this load opened, or a negative number for an image the plan
  /// marked as already loaded (the process's own module, which the batch
  /// never touches). For an open image the closure evidence must be the
  /// slot's own: same file, same `.tirload` bytes, same reservation size
  /// and same module name as the pinned resources. `images` is in-out
  /// scratch: the base of every newly loaded image is overwritten with the
  /// placement this call draws. `order` is the planned dependency order
  /// over the same indexing. `addresses`, `handles` and `orderMarks` are
  /// the pinned flat resolution storage `resolveLinkClosure` specifies, and
  /// `modules` the process's module table. `installed`, parallel to
  /// `images`, receives each image's install evidence on success.
  ///
  /// On `.invalid` nothing was touched. On every other refusal the batch
  /// is rolled back completely: installed images removed newest first, the
  /// resolution's bindings withdrawn newest first through
  /// `withdrawLinkClosureBindings`, and every image the batch opened closed
  /// exactly once (which withdraws the placement of one never installed).
  /// The caller then holds nothing of the closure; a retried load opens
  /// every image again.
  public mutating func installLinkClosure(
    images: UnsafeMutableBufferPointer<LinkClosureImage>,
    slots: UnsafeBufferPointer<Int>,
    order: UnsafeBufferPointer<LoaderImageLoadStep>,
    addresses: LinkClosureImportAddresses,
    handles: UnsafeMutableBufferPointer<ImageModuleHandle?>,
    orderMarks: UnsafeMutableBufferPointer<UInt32>,
    modules: inout ImageModuleTable,
    installed: UnsafeMutableBufferPointer<ProcessImageInstalled?>
  ) -> ProcessImageClosureInstall {
    let count = images.count
    guard count > 0, slots.count == count, order.count == count,
      installed.count == count, handles.count == count, orderMarks.count == count
    else { return .invalid }

    // Every step must name one closure image exactly as the batch expects:
    // a reused module has no slot, and every other image is open,
    // uninstalled, unplaced and carries the evidence the closure claims.
    for step in order {
      let index = Int(step.image)
      guard index < count else { return .invalid }
      let slot = slots[index]
      if step.reuseExisting {
        guard slot < 0 else { return .invalid }
        continue
      }
      guard let open = opened(slot), open.bound == nil, open.placement == nil else {
        return .invalid
      }
      let evidence = images[index]
      guard evidence.validated.file.baseAddress == open.resources.file.baseAddress,
        evidence.validated.file.count == open.resources.file.count,
        evidence.validated.section.baseAddress == open.section.baseAddress,
        evidence.validated.section.count == open.section.count,
        evidence.validated.reservationBytes == UInt64(open.resources.staging.count),
        evidence.name.count == open.resources.name.count
      else { return .invalid }
      for at in 0..<evidence.name.count {
        guard evidence.name[at] == open.resources.name[at] else { return .invalid }
      }
    }

    // The rollback of everything the batch can have done, in the reverse
    // of the order it was done: images out newest first, then the module
    // bindings, then the closes. `remove` of an image never installed and
    // withdrawal of a handle never bound are no-ops, so one form covers a
    // failure at every phase.
    func withdrawBatch() {
      var at = order.count
      while at > 0 {
        at -= 1
        let slot = slots[Int(order[at].image)]
        if slot >= 0 { remove(slot) }
      }
      withdrawLinkClosureBindings(handles: handles, order: order, modules: &modules)
      for step in order {
        let slot = slots[Int(step.image)]
        if slot >= 0 { close(slot) }
      }
    }

    // Placements first, in dependency order: resolution binds each module
    // at the fixed load bias its placement draws, so every base is fixed
    // before any symbol is resolved.
    for step in order {
      if step.reuseExisting { continue }
      let index = Int(step.image)
      let slot = slots[index]
      guard placeOpen(slot), let placement = placement(of: slot) else {
        withdrawBatch()
        return .noPlacement(image: step.image)
      }
      images[index].base = placement.range.lowerBound
    }

    // One atomic resolution of the whole closure. A refusal withdraws the
    // batch's own reservations inside the call; the batch withdraws the
    // placements and closes the images.
    let resolution = resolveLinkClosure(
      images: UnsafeBufferPointer(images), order: order, addresses: addresses,
      handles: handles, orderMarks: orderMarks, modules: &modules)
    guard resolution == .resolved else {
      withdrawBatch()
      return .resolution(resolution)
    }

    for index in 0..<count { installed[index] = nil }

    // Installs in dependency order. Resolution wrote every import address,
    // so no install reads the module table again; each image's slice of
    // the flat storage is its install's import input.
    for step in order {
      if step.reuseExisting { continue }
      let index = Int(step.image)
      let imports = UnsafeBufferPointer(addresses.list(at: index))
      guard let made = install(slots[index], imports: imports) else {
        withdrawBatch()
        return .installRefused(image: step.image)
      }
      installed[index] = made
    }
    return .installed
  }
}
