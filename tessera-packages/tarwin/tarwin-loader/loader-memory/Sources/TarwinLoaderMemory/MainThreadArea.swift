import TarwinLoader
import TarwinMM

// The main thread's thread control block and static thread-local storage
// (Tarwin.md section 7.2 step 3, "lays out static TLS"; section 11.2 step 1;
// TVISA.md section 19). LibTessera builds this area for every thread it
// creates, but the main thread exists before any code of the process has
// run, and code compiled from TVISA reads its thread pointer from its first
// instruction, so the kernel builds the main thread's:
//
//   1. the area is one anonymous object, sized from the process's
//      `StaticTLSLayout` once its initial images are reserved and the
//      surplus for later images is closed over them;
//   2. each image's block is filled from that image's template as the
//      process holds it, after the loader's writes, so a relocated word of
//      a template is the process's own value;
//   3. the control block's first field is its own address; the rest of the
//      block and of the area is zero;
//   4. the object is mapped read-write, never executable, with an
//      inaccessible page on each side.
//
// Everything is written to the object before it is mapped, so the process
// never sees part of an area, and a refusal leaves no object and no mapping.

/// One initial image of a process, for its main thread's area.
public struct ProcessTLSImage {
  /// The image's reservation in the process's layout; the one its binder
  /// was given.
  public let reservation: ImageTLSReservation
  /// The process's data of the image, written (`ImageInstanceData.write`).
  public let data: UnsafePointer<ImageProcessData>
  /// The final protections the image was mapped with, a byte a page.
  public let protections: UnsafeBufferPointer<UInt8>

  public init(
    reservation: ImageTLSReservation, data: UnsafePointer<ImageProcessData>,
    protections: UnsafeBufferPointer<UInt8>
  ) {
    self.reservation = reservation
    self.data = data
    self.protections = protections
  }
}

/// A process's main-thread area. Pinned with the process; used under the
/// same exclusion as its address space.
public struct ProcessThreadArea {
  var object: MemoryObjectHandle?
  var base: UInt64 = 0
  var bytes: UInt64 = 0
  var pointer: UInt64 = 0
  public init() {}

  /// Whether the area exists.
  public var isMade: Bool { object != nil }
  /// The main thread's thread pointer: the address of its control block.
  public var threadPointer: UInt64 { pointer }
  /// The mapped extent, without its guard pages.
  public var range: Range<UInt64> { base..<base + bytes }
}

public enum ProcessThreadAreaResult: Equatable {
  /// The area is mapped; the value is the main thread's thread pointer
  /// (`ThreadLaunch.threadControlBlock`).
  case made(UInt64)
  /// The process already has its area.
  case alreadyMade
  /// The layout has no surplus yet, `base` does not give a thread pointer
  /// of the layout's alignment, or the image, scratch and area extents are
  /// not exactly separate.
  case layoutRefused
  /// An image's block is not inside the layout, not after the previous
  /// image's, its template is not in data the process holds written, or its
  /// data and protection extents overlap memory this call writes.
  case imageRefused
  /// No object or frame for the area.
  case outOfMemory
  /// A template could not be read from the process's data.
  case templateUnreadable
  /// The address is taken or outside the user range. Nothing stays.
  case mapFailed
}

/// The size of a main-thread area and where its thread pointer lies in it.
public struct ProcessThreadAreaGeometry: Equatable {
  /// Whole pages.
  public let bytes: UInt64
  /// Offset of the thread pointer from the area's first byte.
  public let pointerOffset: UInt64
  /// The alignment the area's base needs: the larger of the page size and
  /// the thread pointer's alignment.
  public let baseAlignment: UInt64
}

private func threadAreaExtent(_ base: UnsafeRawPointer?, _ bytes: Int) -> Range<UInt>? {
  guard bytes >= 0 else { return nil }
  if bytes == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(bytes) <= UInt.max - start else { return nil }
  return start..<(start + UInt(bytes))
}

private func threadAreaTypedExtent<T>(_ buffer: UnsafeBufferPointer<T>) -> Range<UInt>? {
  guard buffer.count <= Int.max / MemoryLayout<T>.stride else { return nil }
  return threadAreaExtent(
    UnsafeRawPointer(buffer.baseAddress), buffer.count * MemoryLayout<T>.stride)
}

private func threadAreaSeparate(_ left: Range<UInt>?, _ right: Range<UInt>?) -> Bool {
  guard let left, let right else { return false }
  return !left.overlaps(right)
}

public enum ProcessMainThreadArea {
  /// The inaccessible bytes kept on each side of an area.
  public static func guardBytes(pageSize: UInt64) -> UInt64 { pageSize }

  /// What an area for `layout` occupies, for the caller to choose its
  /// address with. Nil before the surplus is reserved or when the layout is
  /// too large for an address space.
  public static func geometry(_ layout: StaticTLSLayout, pageSize: UInt64)
    -> ProcessThreadAreaGeometry?
  {
    let alignment = layout.threadPointerAlignment
    let below = layout.bytesBelowThreadPointer
    let above = layout.bytesAboveThreadPointer
    let limit = UInt64(1) << 40
    guard layout.hasSurplus, pageSize != 0, pageSize & (pageSize - 1) == 0,
      alignment <= limit, below <= limit, above <= limit
    else { return nil }
    let pointerOffset = (below + alignment - 1) & ~(alignment - 1)
    let bytes = (pointerOffset + above + pageSize - 1) & ~(pageSize - 1)
    return ProcessThreadAreaGeometry(
      bytes: bytes, pointerOffset: pointerOffset, baseAlignment: max(pageSize, alignment))
  }

  /// Make the main thread's area of a process whose initial images are
  /// `images`, in process load order (dependencies before their dependents),
  /// at `base`, an address
  /// the caller drew for it (section 13.9) with room for the geometry and a
  /// guard on each side. `layout` is the process's layout with every one of
  /// those images reserved and the surplus reserved after them. `scratch`
  /// is any nonempty buffer, the call's alone. `area` is the process's
  /// record, unmade.
  public static func make(
    layout: StaticTLSLayout, images: UnsafeBufferPointer<ProcessTLSImage>,
    space: UnsafePointer<UserAddressSpace>, base: UInt64,
    objects: UnsafePointer<MemoryObjectSpace>, area: UnsafeMutablePointer<ProcessThreadArea>,
    scratch: UnsafeMutableRawBufferPointer
  ) -> ProcessThreadAreaResult {
    guard area.pointee.object == nil else { return .alreadyMade }
    let pageSize = UInt64(objects.pointee.pageSize)
    guard pageSize == space.pointee.pageSize, scratch.count != 0,
      let geometry = geometry(layout, pageSize: pageSize),
      base % geometry.baseAlignment == 0, base <= UInt64.max - geometry.bytes,
      geometry.bytes / pageSize <= UInt64(Int.max) / pageSize
    else { return .layoutRefused }
    let pointerOffset = geometry.pointerOffset
    let above = layout.blocksAboveThreadPointer

    // The image list, process records, protection slices, copy scratch and
    // output record are exact extents. Copying through scratch must not
    // corrupt metadata still to be read, and publishing the output record
    // must not overwrite either input or scratch memory.
    guard
      let imagesExtent = threadAreaTypedExtent(images),
      let scratchExtent = threadAreaExtent(scratch.baseAddress, scratch.count),
      let areaExtent = threadAreaExtent(
        UnsafeRawPointer(area), MemoryLayout<ProcessThreadArea>.stride),
      threadAreaSeparate(imagesExtent, scratchExtent),
      threadAreaSeparate(imagesExtent, areaExtent),
      threadAreaSeparate(scratchExtent, areaExtent)
    else { return .layoutRefused }

    // Every block is checked before anything is made. Blocks come in load
    // order, each farther from the control block than the one before, which
    // also keeps them apart from each other and from the control block.
    var edge: UInt64 = above ? 64 : 0
    for image in images {
      guard case .template(let template) = image.reservation.tls else { continue }
      let offset = image.reservation.blockOffset
      if above {
        guard offset >= 0, UInt64(offset) >= edge,
          UInt64(offset) <= layout.bytesAboveThreadPointer,
          template.memoryBytes <= layout.bytesAboveThreadPointer - UInt64(offset)
        else { return .imageRefused }
        edge = UInt64(offset) + template.memoryBytes
      } else {
        guard offset < 0, offset != Int64.min else { return .imageRefused }
        let distance = UInt64(-offset)
        guard distance <= layout.bytesBelowThreadPointer, template.memoryBytes <= distance,
          distance - template.memoryBytes >= edge
        else { return .imageRefused }
        edge = distance
      }
      guard
        let dataExtent = threadAreaExtent(
          UnsafeRawPointer(image.data), MemoryLayout<ImageProcessData>.stride),
        let protectionsExtent = threadAreaTypedExtent(image.protections),
        threadAreaSeparate(dataExtent, scratchExtent),
        threadAreaSeparate(dataExtent, areaExtent),
        threadAreaSeparate(protectionsExtent, scratchExtent),
        threadAreaSeparate(protectionsExtent, areaExtent)
      else { return .imageRefused }

      // The template's file-backed bytes are in data pages the process
      // holds: present, not executable, and written by the loader.
      let count = UInt64(template.fileRange.count)
      guard image.data.pointee.object != nil, image.data.pointee.written,
        image.protections.count == image.data.pointee.pages,
        count <= template.memoryBytes
      else { return .imageRefused }
      if count != 0 {
        let pages = UInt64(image.protections.count)
        guard template.imageAddress / pageSize < pages,
          count <= pages * pageSize - template.imageAddress
        else { return .imageRefused }
        let first = Int(template.imageAddress / pageSize)
        let last = Int((template.imageAddress + count - 1) / pageSize)
        for page in first...last {
          let protection = ImagePageProtection(rawValue: image.protections[page])
          guard protection.contains(.present), !protection.contains(.execute) else {
            return .imageRefused
          }
        }
      }
    }

    guard let object = objects.pointee.create(kind: .anonymous, pages: Int(geometry.bytes / pageSize))
    else { return .outOfMemory }
    func fail(_ result: ProcessThreadAreaResult) -> ProcessThreadAreaResult {
      _ = objects.pointee.destroy(object)
      return result
    }

    for image in images {
      guard case .template(let template) = image.reservation.tls,
        let clone = image.data.pointee.object
      else { continue }
      // Checked above: the block lies inside the area.
      let block = UInt64(Int64(pointerOffset) + image.reservation.blockOffset)
      var done = 0
      let count = template.fileRange.count
      while done < count {
        let part = min(count - done, scratch.count)
        let bytes = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<part])
        guard objects.pointee.read(clone, offset: Int(template.imageAddress) + done, into: bytes)
        else {
          scratch.initializeMemory(as: UInt8.self, repeating: 0)
          return fail(.templateUnreadable)
        }
        guard objects.pointee.write(
          object, offset: Int(block) + done, from: UnsafeRawBufferPointer(bytes))
        else {
          scratch.initializeMemory(as: UInt8.self, repeating: 0)
          return fail(.outOfMemory)
        }
        done += part
      }
    }
    scratch.initializeMemory(as: UInt8.self, repeating: 0)

    // The control block's own address (TVISA.md section 19.1, offset 0).
    let pointer = base + pointerOffset
    var word = pointer.littleEndian
    let stored = withUnsafeBytes(of: &word) {
      objects.pointee.write(object, offset: Int(pointerOffset), from: $0)
    }
    guard stored else { return fail(.outOfMemory) }

    let guardBytes = guardBytes(pageSize: pageSize)
    let mapped = space.pointee.map(
      space: objects.pointee, object: object, objectOffset: 0, size: geometry.bytes,
      fixedBase: nil, dynamicBase: base, protection: .readWrite, writeRight: true,
      executeRight: false, guardBefore: guardBytes, guardAfter: guardBytes)
    guard mapped == base else {
      // Placed elsewhere than the address the thread pointer was written
      // for: that mapping goes before its object does.
      if let mapped { _ = space.pointee.unmapRange(base: mapped, size: geometry.bytes) }
      return fail(.mapFailed)
    }
    objects.pointee.noteMapping(object)
    area.pointee.object = object
    area.pointee.base = base
    area.pointee.bytes = geometry.bytes
    area.pointee.pointer = pointer
    return .made(pointer)
  }

  /// The process was not made, or has ended: its main-thread area goes.
  /// True when there is none afterwards. Because removal of an already empty
  /// address interval is idempotent in the address space, this operation first
  /// proves that the exact object and extent startup published are still the
  /// live mapping; if that ownership fact is absent it answers false and
  /// leaves the pinned area record as explicit partial-teardown evidence.
  public static func discard<Machine: ImageDataMachine>(
    space: UnsafePointer<UserAddressSpace>, area: UnsafeMutablePointer<ProcessThreadArea>,
    machine: inout Machine
  ) -> Bool {
    guard let object = area.pointee.object else { return true }
    // As with the initial stack, an already absent mapping is not proof that
    // this object was withdrawn. Keep the pinned record and report partial
    // teardown unless the exact startup mapping is still present.
    guard let mapping = space.pointee.queryMapping(area.pointee.base),
      mapping.base == area.pointee.base, mapping.size == area.pointee.bytes,
      mapping.object == object, mapping.objectOffset == 0,
      space.pointee.unmapRange(base: area.pointee.base, size: area.pointee.bytes)
    else { return false }
    machine.revokeTranslations(space: space, base: area.pointee.base, size: area.pointee.bytes)
    machine.destroyDataObject(object)
    area.pointee = ProcessThreadArea()
    return true
  }
}
