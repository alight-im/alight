import TarwinLoader
import TarwinLoaderKernel
import TarwinMM
import TarwinSecurity

// An image instance's data in the kernel's memory manager (Tarwin.md section
// 7.2 step 3 and its last paragraph). Everything of an instance that is not
// code is held once, in the instance's template object, as the authenticated
// file has it. Each process that loads the instance gets a copy-on-write
// clone of the template mapped over its reservation: a page the loader or
// the process writes becomes that process's own, every other page stays the
// template's frame, shared by all of them. The loader's writes (relocations,
// imports, slots) are made in a staging buffer the loader core already
// understands, and only pages they changed are written to the clone.
// `ImageInstanceMapping.sealData` then gives each page its final protection.

/// What the composition does under an instance's data, besides what it does
/// under its code.
public protocol ImageDataMachine: ImageMemoryMachine {
  /// `object` is mapped nowhere and named by nothing: destroy it, with
  /// whatever compressed or swapped pages it has.
  mutating func destroyDataObject(_ object: MemoryObjectHandle)
}

/// The data of one instance, shared by the processes that load it. Pinned by
/// the image cache, which serializes every use of it, beside the instance's
/// `ImageCodeState`.
public struct ImageDataState {
  var template: MemoryObjectHandle?
  var pages = 0
  var identity = CodeSigningIdentity(0, 0, 0, 0)
  var clones = 0
  public init() {}

  /// Whether the template exists.
  public var hasTemplate: Bool { template != nil }
  /// Processes holding a clone of the template.
  public var processes: Int { clones }
}

/// The data of one instance in one process. Pinned with the process's record
/// of the image; used under the same exclusion as the process's address
/// space.
public struct ImageProcessData {
  var object: MemoryObjectHandle?
  var base: UInt64 = 0
  var pages = 0
  var written = false
  public init() {}

  /// Whether the process has its clone mapped.
  public var isAttached: Bool { object != nil }
  /// Whether the loader's writes are in.
  public var isWritten: Bool { written }
}

public enum ImageDataAttachment: Equatable {
  /// The clone is mapped read-write over every data page of the plan.
  case attached
  /// There is no template, or the plan is not this template's size.
  case noTemplate
  /// The process already has this record attached.
  case alreadyAttached
  /// No object slot or frame for the clone.
  case outOfMemory
  /// A run of the plan could not be mapped (no mapping record, or the
  /// reservation does not cover it). Nothing stays mapped.
  case mapFailed
}

public enum ImageDataWrites: Equatable {
  /// The loader's writes are in the process's clone.
  case written
  /// No clone, writes already made, a file that is not the template's, or
  /// a staging buffer that is not the reservation's size.
  case refused
  /// The loader refused the image; the clone holds the template's bytes.
  case loaderRefused
  /// A page could not be written to the clone (no frame for the process's
  /// own copy). The caller detaches: the clone may hold part of the writes.
  case memoryFailed
}

private func buildIdentity(_ file: UnsafeRawBufferPointer, _ note: Range<Int>) -> CodeSigningIdentity? {
  guard note.count == 32, note.lowerBound >= 0, note.upperBound <= file.count else { return nil }
  func word(_ at: Int) -> UInt64 {
    var value: UInt64 = 0
    for byte in 0..<8 { value |= UInt64(file[note.lowerBound + at + byte]) << UInt64(byte * 8) }
    return value
  }
  return CodeSigningIdentity(word(0), word(8), word(16), word(24))
}

private let executableFlag: UInt32 = 1
private let writableFlag: UInt32 = 2

private func imageDataExtent(_ base: UnsafeRawPointer?, _ bytes: Int) -> Range<UInt>? {
  guard bytes >= 0 else { return nil }
  if bytes == 0 { return 0..<0 }
  guard let base else { return nil }
  let start = UInt(bitPattern: base)
  guard UInt(bytes) <= UInt.max - start else { return nil }
  return start..<(start + UInt(bytes))
}

private func imageDataSeparate(_ left: Range<UInt>?, _ right: Range<UInt>?) -> Bool {
  guard let left, let right else { return false }
  return !left.overlaps(right)
}

/// Whether the staging output of `write` is exactly separate from the
/// immutable image it copies and compares. The copy is not merely able to
/// lose bytes when the extents overlap: writing staging can rewrite the
/// authenticated input before the same pass consumes it as evidence.
func imageDataWriteMemoryOwnership(
  file: UnsafeRawBufferPointer, staging: UnsafeMutableRawBufferPointer
) -> Bool {
  imageDataSeparate(
    imageDataExtent(file.baseAddress, file.count),
    imageDataExtent(staging.baseAddress, staging.count))
}

/// Whether the two writable extents of `loadProcess` are exactly separate
/// from one another and from every input that must remain stable across the
/// load and its rollback. Staging receives the loader writes; the page frame
/// later receives verified code bytes. Neither may rewrite the immutable
/// file or the protection plan that sealing, detachment and unload read.
func imageProcessLoadMemoryOwnership(
  file: UnsafeRawBufferPointer, protections: UnsafeBufferPointer<UInt8>,
  staging: UnsafeMutableRawBufferPointer, frame: UnsafeMutableBufferPointer<UInt8>
) -> Bool {
  guard protections.count <= Int.max / MemoryLayout<UInt8>.stride,
    imageDataWriteMemoryOwnership(file: file, staging: staging),
    let fileExtent = imageDataExtent(file.baseAddress, file.count),
    let protectionsExtent = imageDataExtent(
      UnsafeRawPointer(protections.baseAddress),
      protections.count * MemoryLayout<UInt8>.stride),
    let stagingExtent = imageDataExtent(staging.baseAddress, staging.count),
    let frameExtent = imageDataExtent(
      UnsafeRawPointer(frame.baseAddress), frame.count * MemoryLayout<UInt8>.stride)
  else { return false }
  return imageDataSeparate(protectionsExtent, stagingExtent)
    && imageDataSeparate(fileExtent, frameExtent)
    && imageDataSeparate(protectionsExtent, frameExtent)
    && imageDataSeparate(stagingExtent, frameExtent)
}

/// The runs of data pages in a plan: present, and not executable.
private func forEachDataRun(
  _ protections: UnsafeBufferPointer<UInt8>, _ body: (Int, Int) -> Bool
) -> Bool {
  let execute = ImagePageProtection.execute.rawValue
  var page = 0
  while page < protections.count {
    guard protections[page] != 0, protections[page] & execute == 0 else {
      page += 1
      continue
    }
    var end = page + 1
    while end < protections.count, protections[end] != 0, protections[end] & execute == 0 {
      end += 1
    }
    guard body(page, end - page) else { return false }
    page = end
  }
  return true
}

public enum ImageInstanceData {
  /// Make the instance's template from `file`, the immutable image that
  /// passed admission (section 7.2 steps 1 and 2) and that `image` and
  /// `code` were made from: every load segment that is not executable, at
  /// its place in a reservation of `reservationBytes`, with zeros where the
  /// file has none. True when the template exists afterwards; a second call
  /// for the same instance changes nothing. False leaves no object.
  public static func makeTemplate(
    _ image: InspectedImage, file: UnsafeRawBufferPointer, code: NativeExecutableSegment,
    reservationBytes: UInt64, objects: UnsafePointer<MemoryObjectSpace>,
    state: UnsafeMutablePointer<ImageDataState>
  ) -> Bool {
    let pageSize = UInt64(objects.pointee.pageSize)
    guard pageSize == code.pageSize, reservationBytes != 0, reservationBytes % pageSize == 0,
      reservationBytes / pageSize <= UInt64(Int.max) / pageSize,
      let note = image.notes.buildID, let identity = buildIdentity(file, note),
      identity == code.codeSigningIdentity
    else { return false }
    let pages = Int(reservationBytes / pageSize)
    if state.pointee.template != nil {
      return state.pointee.identity == identity && state.pointee.pages == pages
    }
    // Every segment is checked before the first byte is copied.
    guard var segments = ImageLoadCursor(image, file: file, addressLimit: reservationBytes),
      let template = objects.pointee.create(kind: .anonymous, pages: pages)
    else { return false }
    while let segment = segments.next() {
      guard segment.flags & executableFlag == 0, segment.fileBytes != 0 else { continue }
      let source = UnsafeRawBufferPointer(
        rebasing: file[Int(segment.fileOffset)..<Int(segment.fileOffset + segment.fileBytes)])
      guard objects.pointee.write(template, offset: Int(segment.virtualAddress), from: source)
      else {
        _ = objects.pointee.destroy(template)
        return false
      }
    }
    state.pointee.template = template
    state.pointee.pages = pages
    state.pointee.identity = identity
    state.pointee.clones = 0
    return true
  }

  /// Give the process whose reservation for the image starts at `base` its
  /// copy of the instance's data: a clone of the template, mapped read-write
  /// over every data page of `protections` (one `ImagePageProtection` byte a
  /// page, as `planImageLoadProtections` wrote them). No frame is copied by
  /// this. The pages stay writable until `ImageInstanceMapping.sealData`.
  public static func attach<Machine: ImageDataMachine>(
    protections: UnsafeBufferPointer<UInt8>, space: UnsafePointer<UserAddressSpace>,
    base: UInt64, objects: UnsafePointer<MemoryObjectSpace>,
    state: UnsafeMutablePointer<ImageDataState>,
    process: UnsafeMutablePointer<ImageProcessData>, machine: inout Machine
  ) -> ImageDataAttachment {
    let pageSize = UInt64(objects.pointee.pageSize)
    guard let template = state.pointee.template, protections.count == state.pointee.pages,
      pageSize == space.pointee.pageSize, base % pageSize == 0,
      UInt64(protections.count) <= (UInt64.max - base) / pageSize
    else { return .noTemplate }
    guard process.pointee.object == nil else { return .alreadyAttached }
    guard let clone = objects.pointee.clone(template) else { return .outOfMemory }
    var mappedPages = 0
    let mapped = forEachDataRun(protections) { first, count in
      let start = base + UInt64(first) * pageSize
      guard
        space.pointee.map(
          space: objects.pointee, object: clone, objectOffset: UInt64(first) * pageSize,
          size: UInt64(count) * pageSize, fixedBase: start, dynamicBase: 0,
          protection: .readWrite, writeRight: true, executeRight: false) != nil
      else { return false }
      mappedPages = first + count
      return true
    }
    guard mapped else {
      _ = forEachDataRun(protections) { first, count in
        guard first + count <= mappedPages else { return false }
        let start = base + UInt64(first) * pageSize
        _ = space.pointee.unmapRange(base: start, size: UInt64(count) * pageSize)
        machine.revokeTranslations(space: space, base: start, size: UInt64(count) * pageSize)
        return true
      }
      machine.destroyDataObject(clone)
      return .mapFailed
    }
    objects.pointee.noteMapping(clone)
    process.pointee.object = clone
    process.pointee.base = base
    process.pointee.pages = protections.count
    process.pointee.written = false
    state.pointee.clones += 1
    return .attached
  }

  /// Make the loader's writes to the process's data (section 7.2 step 3:
  /// relocations, imports, runtime and dispatch slots, the feature table,
  /// thread-local offsets). `file` is the image the template was made from;
  /// `staging` is the reservation's size, indexed by image offset, all
  /// zero, and nothing else reaches it during the call. The writable
  /// file-backed bytes of the image are copied into `staging`, which is
  /// what the process's clone holds there before its first write; `body`
  /// runs the loader's appliers over it with the process's base, and each
  /// page `body` changed is written to the clone, which makes that page the
  /// process's own. A page it left alone stays the template's frame, and
  /// the clone is never read. `staging` is all zero again on return, so
  /// nothing of one process is left for the next. Once per attachment,
  /// before `sealData` and before the process runs.
  public static func write(
    _ image: InspectedImage, file: UnsafeRawBufferPointer,
    objects: UnsafePointer<MemoryObjectSpace>, state: UnsafePointer<ImageDataState>,
    process: UnsafeMutablePointer<ImageProcessData>, staging: UnsafeMutableRawBufferPointer,
    body: (UnsafeMutableRawBufferPointer, UInt64) -> Bool
  ) -> ImageDataWrites {
    let pageSize = objects.pointee.pageSize
    guard imageDataWriteMemoryOwnership(file: file, staging: staging),
      let clone = process.pointee.object, !process.pointee.written,
      state.pointee.template != nil, process.pointee.pages == state.pointee.pages,
      process.pointee.pages <= Int.max / pageSize,
      staging.count == process.pointee.pages * pageSize,
      let note = image.notes.buildID, buildIdentity(file, note) == state.pointee.identity
    else { return .refused }
    let limit = UInt64(staging.count)

    // Each writable file-backed range, page by page: `visit(offset, source,
    // count)` is one page's part of a range and where the file has it.
    func forEachWritablePart(_ visit: (Int, Int, Int) -> Bool) -> Bool {
      guard var segments = ImageLoadCursor(image, file: file, addressLimit: limit) else {
        return false
      }
      while let segment = segments.next() {
        guard segment.flags & executableFlag == 0, segment.flags & writableFlag != 0,
          segment.fileBytes != 0
        else { continue }
        var at = Int(segment.virtualAddress)
        let end = at + Int(segment.fileBytes)
        let delta = Int(segment.fileOffset) - at
        while at < end {
          let count = min(end - at, pageSize - at % pageSize)
          guard visit(at, at + delta, count) else { return false }
          at += count
        }
      }
      return true
    }
    func erase() {
      _ = forEachWritablePart { at, _, count in
        UnsafeMutableRawBufferPointer(rebasing: staging[at..<at + count])
          .initializeMemory(as: UInt8.self, repeating: 0)
        return true
      }
    }

    let loaded = forEachWritablePart { at, source, count in
      UnsafeMutableRawBufferPointer(rebasing: staging[at..<at + count])
        .copyMemory(from: UnsafeRawBufferPointer(rebasing: file[source..<source + count]))
      return true
    }
    guard loaded else { return .refused }
    guard body(staging, process.pointee.base) else {
      erase()
      return .loaderRefused
    }
    let stored = forEachWritablePart { at, source, count in
      var changed = false
      for i in 0..<count where file[source + i] != staging[at + i] {
        changed = true
        break
      }
      guard changed else { return true }
      return objects.pointee.write(
        clone, offset: at, from: UnsafeRawBufferPointer(rebasing: staging[at..<at + count]))
    }
    erase()
    guard stored else { return .memoryFailed }
    process.pointee.written = true
    return .written
  }

  /// The process is done with the instance, or its load failed: the data
  /// mappings of `protections` go and the clone is destroyed. True when no
  /// process holds a clone any more, which is when the caller may call
  /// `discardTemplate`. The code is `ImageInstanceMapping.detach`'s.
  public static func detach<Machine: ImageDataMachine>(
    protections: UnsafeBufferPointer<UInt8>, space: UnsafePointer<UserAddressSpace>,
    objects: UnsafePointer<MemoryObjectSpace>, state: UnsafeMutablePointer<ImageDataState>,
    process: UnsafeMutablePointer<ImageProcessData>, machine: inout Machine
  ) -> Bool {
    guard let clone = process.pointee.object else { return state.pointee.clones == 0 }
    let pageSize = UInt64(objects.pointee.pageSize)
    let base = process.pointee.base
    if protections.count == process.pointee.pages {
      _ = forEachDataRun(protections) { first, count in
        let start = base + UInt64(first) * pageSize
        _ = space.pointee.unmapRange(base: start, size: UInt64(count) * pageSize)
        machine.revokeTranslations(space: space, base: start, size: UInt64(count) * pageSize)
        return true
      }
    } else {
      // A plan that is not the one attached with: everything of the
      // reservation goes.
      let size = UInt64(process.pointee.pages) * pageSize
      _ = space.pointee.unmapRange(base: base, size: size)
      machine.revokeTranslations(space: space, base: base, size: size)
    }
    machine.destroyDataObject(clone)
    process.pointee = ImageProcessData()
    if state.pointee.clones > 0 { state.pointee.clones -= 1 }
    return state.pointee.clones == 0
  }

  /// The instance is unloaded: its template goes. False while a process
  /// still holds a clone.
  public static func discardTemplate<Machine: ImageDataMachine>(
    state: UnsafeMutablePointer<ImageDataState>, machine: inout Machine
  ) -> Bool {
    guard state.pointee.clones == 0 else { return false }
    if let template = state.pointee.template { machine.destroyDataObject(template) }
    state.pointee = ImageDataState()
    return true
  }
}
