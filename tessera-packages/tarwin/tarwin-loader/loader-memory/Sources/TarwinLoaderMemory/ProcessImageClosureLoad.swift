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

private func closureInstallExtent(_ base: UnsafeRawPointer?, _ bytes: Int) -> Range<UInt>? {
  guard bytes >= 0 else { return nil }
  if bytes == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(bytes) <= UInt.max - start else { return nil }
  return start..<(start + UInt(bytes))
}

private func closureInstallTypedExtent<T>(_ buffer: UnsafeBufferPointer<T>) -> Range<UInt>? {
  guard buffer.count <= Int.max / MemoryLayout<T>.stride else { return nil }
  return closureInstallExtent(
    UnsafeRawPointer(buffer.baseAddress), buffer.count * MemoryLayout<T>.stride)
}

private func closureInstallMutableTypedExtent<T>(
  _ buffer: UnsafeMutableBufferPointer<T>
) -> Range<UInt>? {
  closureInstallTypedExtent(UnsafeBufferPointer(buffer))
}

private func closureInstallRawExtent(_ buffer: UnsafeRawBufferPointer) -> Range<UInt>? {
  closureInstallExtent(buffer.baseAddress, buffer.count)
}

private func closureInstallSeparate(_ left: Range<UInt>?, _ right: Range<UInt>?) -> Bool {
  guard let left, let right else { return false }
  return !left.overlaps(right)
}

/// What installing one closure batch came to.
public enum ProcessImageClosureInstall: Equatable {
  /// Every image of the closure is installed; `installed` holds each
  /// image's evidence at its closure index (nil for a reused module).
  case installed
  /// Inputs disagree: counts or ordering, resolution storage that is
  /// malformed or overlaps what the batch reads and writes, a reused step
  /// with a slot, a new step without an open uninstalled image, or evidence
  /// that is not the slot image's. Nothing was touched.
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
  /// Every image was bound and sealed but the process-wide completion of
  /// the closure (the static-TLS late-load surplus of an initial load)
  /// could not be published. Nothing of the closure remains in the
  /// process: the batch is rolled back exactly as an install refusal is,
  /// before any initializer of it can run.
  case finishRefused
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
  /// the pinned flat resolution storage `resolveLinkClosure` specifies,
  /// `moduleRecords` the exact pinned backing storage with which `modules`
  /// was initialized, and `modules` the process's module table. `installed`,
  /// parallel to `images`, receives each image's install evidence on success.
  /// Each
  /// image's slice of the flat import storage must have exactly the
  /// import-record count its validated directory describes. The batch
  /// replaces the export index of every newly opened image with the index
  /// pinned in that slot's authoritative instance resources before
  /// resolution; caller-assembled closure records cannot substitute another
  /// image's exports. All caller-pinned storage the batch writes — the image
  /// records, flat import words, handles, order marks, module-table record
  /// backing and install evidence — must be disjoint from one another and
  /// from the slot, order, start, file, record and module-name input extents.
  /// They must also be disjoint from the installer's pinned slots, static-TLS
  /// layout and page frame: the batch
  /// writes that state while reading these inputs and writes it again while
  /// rolling back. Ownership is proved before the first placement, so
  /// malformed storage cannot turn a refused batch into a partial one.
  ///
  /// On `.invalid` nothing was touched. On every other refusal the batch
  /// is rolled back completely: installed images removed newest first, the
  /// resolution's bindings withdrawn newest first through
  /// `withdrawLinkClosureBindings`, and every image the batch opened closed
  /// exactly once (which withdraws the placement of one never installed).
  /// A successful batch finishes the load before answering: the static-TLS
  /// late-load surplus of an initial closure is process state the batch
  /// publishes once every image is installed, and a finish that cannot be
  /// published rolls the whole batch back (`.finishRefused`).
  /// `installed` is cleared before the first placement and again as rollback
  /// starts, so no refusal leaves evidence of memory the process no longer
  /// holds. The caller then holds nothing of the closure; a retried load
  /// opens every image again.
  public mutating func installLinkClosure(
    images: UnsafeMutableBufferPointer<LinkClosureImage>,
    slots: UnsafeBufferPointer<Int>,
    order: UnsafeBufferPointer<LoaderImageLoadStep>,
    addresses: LinkClosureImportAddresses,
    handles: UnsafeMutableBufferPointer<ImageModuleHandle?>,
    orderMarks: UnsafeMutableBufferPointer<UInt32>,
    moduleRecords: UnsafeMutableBufferPointer<ImageModuleRecord>,
    modules: inout ImageModuleTable,
    installed: UnsafeMutableBufferPointer<ProcessImageInstalled?>
  ) -> ProcessImageClosureInstall {
    guard pinnedMemoryIsOwned else { return .invalid }
    let count = images.count
    guard count > 0, count <= Int(UInt32.max), slots.count == count, order.count == count,
      installed.count == count, handles.count == count, orderMarks.count == count,
      addresses.starts.count == count + 1, addresses.starts[0] == 0,
      addresses.starts[count] == UInt64(addresses.words.count)
    else { return .invalid }
    for at in 0..<count {
      guard addresses.starts[at] <= addresses.starts[at + 1] else { return .invalid }
    }

    // Resolution reproves its own storage contract when it runs, but the
    // batch writes bases and draws placements before then. Prove the whole
    // ownership contract first: no output may rewrite the order, slots or
    // starts being read, the image records whose bases are written, the
    // immutable image evidence, or another output. `installed` is part of
    // that proof even though resolution never sees it: clearing it must not
    // be able to overwrite an import address before the installs read it.
    guard
      let imagesExtent = closureInstallMutableTypedExtent(images),
      let slotsExtent = closureInstallTypedExtent(slots),
      let orderExtent = closureInstallTypedExtent(order),
      let startsExtent = closureInstallTypedExtent(addresses.starts),
      let wordsExtent = closureInstallMutableTypedExtent(addresses.words),
      let handlesExtent = closureInstallMutableTypedExtent(handles),
      let marksExtent = closureInstallMutableTypedExtent(orderMarks),
      let recordsExtent = closureInstallMutableTypedExtent(moduleRecords),
      let installedExtent = closureInstallMutableTypedExtent(installed)
    else { return .invalid }

    func outputSeparate(from input: Range<UInt>?) -> Bool {
      closureInstallSeparate(input, imagesExtent)
        && closureInstallSeparate(input, wordsExtent)
        && closureInstallSeparate(input, handlesExtent)
        && closureInstallSeparate(input, marksExtent)
        && closureInstallSeparate(input, installedExtent)
    }
    // The process module table's backing records are mutable state shared
    // across the whole batch: placements can be rolled back after bindings,
    // and binding rollback writes records while it is still directed by the
    // same slots, order and closure inputs. They must therefore be disjoint
    // from every caller-pinned input and output extent before the first
    // placement is drawn. The exact backing buffer is caller-supplied because
    // `ImageModuleTable` keeps it private.
    func recordsSeparate(from input: Range<UInt>?) -> Bool {
      closureInstallSeparate(input, recordsExtent)
    }
    guard outputSeparate(from: slotsExtent), outputSeparate(from: orderExtent),
      outputSeparate(from: startsExtent),
      recordsSeparate(from: imagesExtent), recordsSeparate(from: slotsExtent),
      recordsSeparate(from: orderExtent), recordsSeparate(from: startsExtent),
      recordsSeparate(from: wordsExtent), recordsSeparate(from: handlesExtent),
      recordsSeparate(from: marksExtent), recordsSeparate(from: installedExtent),
      closureInstallSeparate(imagesExtent, wordsExtent),
      closureInstallSeparate(imagesExtent, handlesExtent),
      closureInstallSeparate(imagesExtent, marksExtent),
      closureInstallSeparate(imagesExtent, installedExtent),
      closureInstallSeparate(wordsExtent, handlesExtent),
      closureInstallSeparate(wordsExtent, marksExtent),
      closureInstallSeparate(wordsExtent, installedExtent),
      closureInstallSeparate(handlesExtent, marksExtent),
      closureInstallSeparate(handlesExtent, installedExtent),
      closureInstallSeparate(marksExtent, installedExtent)
    else { return .invalid }

    // The batch may write the image bases, resolution outputs and install
    // evidence while it reads the slot indexes, order and immutable image
    // evidence. None of that caller storage may share memory with the
    // installer's pinned slots, TLS layout or page frame: rollback writes
    // those extents too, so aliasing would let rollback rewrite the input
    // that directs it or the output it is producing.
    guard separateFromPinnedMemory(imagesExtent), separateFromPinnedMemory(slotsExtent),
      separateFromPinnedMemory(orderExtent), separateFromPinnedMemory(startsExtent),
      separateFromPinnedMemory(wordsExtent), separateFromPinnedMemory(handlesExtent),
      separateFromPinnedMemory(marksExtent), separateFromPinnedMemory(recordsExtent),
      separateFromPinnedMemory(installedExtent)
    else { return .invalid }

    for image in images {
      guard outputSeparate(from: closureInstallRawExtent(image.validated.file)),
        outputSeparate(from: closureInstallRawExtent(image.validated.section)),
        outputSeparate(from: closureInstallRawExtent(image.name)),
        recordsSeparate(from: closureInstallRawExtent(image.validated.file)),
        recordsSeparate(from: closureInstallRawExtent(image.validated.section)),
        recordsSeparate(from: closureInstallRawExtent(image.name)),
        separateFromPinnedMemory(closureInstallRawExtent(image.validated.file)),
        separateFromPinnedMemory(closureInstallRawExtent(image.validated.section)),
        separateFromPinnedMemory(closureInstallRawExtent(image.name))
      else { return .invalid }
    }

    // The closure array itself is part of the input contract. Resolution
    // reproves its strict module-name order, but by then a placement-first
    // batch would already have consumed address-space reservations. Reject
    // descending input as malformed before any scratch or placement is
    // touched. A duplicate cannot be strictly ascending either, so it is the
    // same malformed-input refusal here; resolution's duplicate result remains
    // for a collision with a module the process already holds.
    for index in 1..<count {
      let ordering = compareLinkClosureModuleNames(images[index - 1].name, images[index].name)
      guard ordering < 0 else { return .invalid }
    }

    // Placements are drawn before resolution, so the order must be proved
    // to be a permutation here rather than by resolution after a malformed
    // duplicate has already consumed a placement. `orderMarks` is scratch;
    // resolution reinitializes it for its own proof.
    for at in 0..<count { orderMarks[at] = 0 }
    for step in order {
      let index = Int(step.image)
      guard index < count, orderMarks[index] == 0 else { return .invalid }
      orderMarks[index] = 1
    }

    // Every step must name one closure image exactly as the batch expects:
    // a reused module has no slot, and every other image is open,
    // uninstalled, unplaced and carries the evidence the closure claims.
    for step in order {
      let index = Int(step.image)
      guard index < count else { return .invalid }
      let slot = slots[index]
      let evidence = images[index]
      // The flat output slice is part of the input contract, not something
      // resolution may discover after placements have been drawn. The
      // validated directory's count is exact: linkage validation has already
      // made the table consume its bytes.
      guard UInt64(evidence.validated.directory[.imports].count)
        == addresses.starts[index + 1] - addresses.starts[index]
      else { return .invalid }
      if step.reuseExisting {
        guard slot < 0 else { return .invalid }
        continue
      }
      guard let open = opened(slot), open.bound == nil, open.placement == nil else {
        return .invalid
      }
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

    // Resolution binds the instance the process actually opened. The export
    // index pinned with that instance is authoritative; the index carried by
    // caller-assembled closure scratch is not evidence against it. This is
    // a separate pass so every `.invalid` input refusal above leaves even the
    // caller's scratch closure exactly as it was handed in.
    for step in order where !step.reuseExisting {
      let index = Int(step.image)
      if let open = opened(slots[index]) {
        images[index].exports = open.resources.exports
      }
    }

    // Every input refusal is behind us. Install evidence is output of a
    // successful batch alone: clear stale caller storage before the first
    // placement, and clear it again in rollback after any partial install.
    for index in 0..<count { installed[index] = nil }

    // The rollback of everything the batch can have done, in the reverse
    // of the order it was done: images out newest first, then the module
    // bindings, then the closes. `remove` of an image never installed and
    // withdrawal of a handle never bound are no-ops, so one form covers a
    // failure at every phase. Evidence of an image rolled back is not output
    // of the failed batch: a caller must not retain a registration or export
    // index for memory that no longer exists.
    func withdrawBatch() {
      for index in 0..<count { installed[index] = nil }
      var at = order.count
      while at > 0 {
        at -= 1
        let slot = slots[Int(order[at].image)]
        if slot >= 0 { remove(slot) }
      }
      withdrawLinkClosureBindings(
        handles: handles, order: order, moduleRecords: moduleRecords, modules: &modules)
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
      handles: handles, orderMarks: orderMarks, moduleRecords: moduleRecords,
      modules: &modules)
    guard resolution == .resolved else {
      withdrawBatch()
      return .resolution(resolution)
    }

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

    // The closure is complete only when its process-wide state is: the
    // static-TLS late-load surplus of an initial load closes the set of
    // initial images, and it must exist before any initializer of the
    // closure can run, exactly as `ProcessImageSet.load` finishes its own
    // closure (TVISA.md section 19.2). The finish is idempotent process
    // state, so a batch made only of reused modules still completes it,
    // and a loading-thread batch finishes trivially. A refusal here is a
    // refusal of the whole closure: everything installed is rolled back
    // newest first, before evidence of the batch can be given out.
    guard finishLoad(context: context) else {
      withdrawBatch()
      return .finishRefused
    }
    return .installed
  }
}
