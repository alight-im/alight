import TarwinLoader

// Exact slot placement of TLD1 linkage writes (IMAGE-WIRE sections "TLD1"
// and "TLD1 version 2"). Structural record decoding proves that a cursor
// consumes its table; this pass ties the slots those records name back to
// the immutable ELF sections that receive them. Import, runtime and dispatch
// slots are the contiguous zero-initialized slots of `.tirimport`, feature
// records are exactly the bytes of `.tirfeat`, dispatch data fields are in
// `.data.rel.ro`, and every one of those sections is file-backed at the same
// displacement by both its writable PT_LOAD and its PT_GNU_RELRO. No foreign
// relocation table may write the `.tirimport` header or slots.

private func placement32(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt32 {
  UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt32.self))
}

private func placement64(_ bytes: UnsafeRawBufferPointer, _ at: Int) -> UInt64 {
  UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: at, as: UInt64.self))
}

private struct LinkPlacedSection {
  let file: Range<Int>
  let address: UInt64
  let flags: UInt64
}

private enum LinkPlacedSectionLookup {
  case absent
  case invalid
  case found(LinkPlacedSection)
}

private func sectionNameEquals(
  _ file: UnsafeRawBufferPointer, _ range: Range<Int>, _ literal: StaticString
) -> Bool {
  guard range.count == literal.utf8CodeUnitCount else { return false }
  for index in 0..<range.count where file[range.lowerBound + index] != literal.utf8Start[index] {
    return false
  }
  return true
}

private func sectionFileExtent(
  _ file: UnsafeRawBufferPointer, at: Int
) -> Range<Int>? {
  let start = placement64(file, at)
  let size = placement64(file, at + 8)
  guard imageContains(UInt64(file.count), start, size) else { return nil }
  return Int(start)..<Int(start + size)
}

/// Find one RELRO-capable named PROGBITS section and prove its file/image
/// displacement is contained identically in a writable non-executable load
/// and in a RELRO header. `image` has already passed inventory inspection;
/// the bounds are reproved here because the section bytes are evidence for
/// relocation placement.
private func linkPlacedSection(
  _ name: StaticString, image: InspectedImage, file: UnsafeRawBufferPointer
) -> LinkPlacedSectionLookup {
  let programs = image.programHeaders
  let offset = placement64(file, 40)
  let count = Int(placement32(file, 60) & 0xffff)
  let strings = Int(placement32(file, 62) & 0xffff)
  if offset == 0 { return count == 0 && strings == 0 ? .absent : .invalid }
  guard (1..<0xff00).contains(count), placement32(file, 58) & 0xffff == 64,
    offset >= 64, offset & 7 == 0,
    imageContains(UInt64(file.count), offset, UInt64(count) * 64),
    strings > 0, strings < count
  else { return .invalid }
  let tableStart = Int(offset)
  let table = tableStart..<(tableStart + count * 64)
  guard !table.overlaps(programs), placement32(file, table.lowerBound + 4) == 0
  else { return .invalid }
  let stringHeader = table.lowerBound + strings * 64
  guard placement32(file, stringHeader + 4) == 3,
    placement64(file, stringHeader + 8) & 0x800 == 0,
    let names = sectionFileExtent(file, at: stringHeader + 24),
    !names.isEmpty, file[names.lowerBound] == 0, file[names.upperBound - 1] == 0
  else { return .invalid }

  var found: LinkPlacedSection?
  for at in stride(from: table.lowerBound + 64, to: table.upperBound, by: 64) {
    let nameOffset = Int(placement32(file, at))
    guard nameOffset < names.count else { return .invalid }
    let start = names.lowerBound + nameOffset
    let length = name.utf8CodeUnitCount
    guard names.count - nameOffset > length else { continue }
    guard file[start + length] == 0,
      sectionNameEquals(file, start..<(start + length), name)
    else { continue }
    let flags = placement64(file, at + 8)
    guard found == nil, placement32(file, at + 4) == 1,
      flags == 3 || flags == 2,
      let data = sectionFileExtent(file, at: at + 24),
      !data.isEmpty, data.lowerBound >= 64,
      !data.overlaps(table), !data.overlaps(names), !data.overlaps(programs)
    else { return .invalid }
    found = LinkPlacedSection(file: data, address: placement64(file, at + 16), flags: flags)
  }
  guard let result = found else { return .absent }

  var loaded = false
  var sealed = false
  let sectionFile = UInt64(result.file.lowerBound)
  let sectionBytes = UInt64(result.file.count)
  for at in stride(from: programs.lowerBound, to: programs.upperBound, by: 56) {
    let kind = placement32(file, at)
    guard kind == 1 || kind == 0x6474_e552 else { continue }
    let segmentFile = placement64(file, at + 8)
    let segmentAddress = placement64(file, at + 16)
    let segmentFileBytes = placement64(file, at + 32)
    let segmentMemoryBytes = placement64(file, at + 40)
    guard imageContains(UInt64(file.count), segmentFile, segmentFileBytes),
      segmentFileBytes <= segmentMemoryBytes,
      imageContains(UInt64.max, segmentAddress, segmentMemoryBytes)
    else { return .invalid }
    guard sectionFile >= segmentFile, result.address >= segmentAddress else { continue }
    let fileDisplacement = sectionFile - segmentFile
    let addressDisplacement = result.address - segmentAddress
    guard fileDisplacement == addressDisplacement,
      imageContains(segmentFileBytes, addressDisplacement, sectionBytes),
      imageContains(segmentMemoryBytes, addressDisplacement, sectionBytes)
    else { continue }
    if kind == 1 && placement32(file, at + 4) == 6 { loaded = true }
    if kind == 0x6474_e552 { sealed = true }
  }
  return loaded && sealed ? .found(result) : .invalid
}

/// Find one non-loaded metadata PROGBITS section exactly. `.tirgpu` is
/// signed image evidence but never loadable memory: it must not overlap any
/// PT_LOAD or PT_NOTE byte extent, however the rest of the image lays those
/// extents out.
private func linkMetadataSection(
  _ name: StaticString, image: InspectedImage, file: UnsafeRawBufferPointer
) -> LinkPlacedSectionLookup {
  let programs = image.programHeaders
  let offset = placement64(file, 40)
  let count = Int(placement32(file, 60) & 0xffff)
  let strings = Int(placement32(file, 62) & 0xffff)
  if offset == 0 { return count == 0 && strings == 0 ? .absent : .invalid }
  guard (1..<0xff00).contains(count), placement32(file, 58) & 0xffff == 64,
    offset >= 64, offset & 7 == 0,
    imageContains(UInt64(file.count), offset, UInt64(count) * 64),
    strings > 0, strings < count
  else { return .invalid }
  let tableStart = Int(offset)
  let table = tableStart..<(tableStart + count * 64)
  guard !table.overlaps(programs), placement32(file, table.lowerBound + 4) == 0
  else { return .invalid }
  let stringHeader = table.lowerBound + strings * 64
  guard placement32(file, stringHeader + 4) == 3,
    placement64(file, stringHeader + 8) & 0x800 == 0,
    let names = sectionFileExtent(file, at: stringHeader + 24),
    !names.isEmpty, file[names.lowerBound] == 0, file[names.upperBound - 1] == 0
  else { return .invalid }

  var found: LinkPlacedSection?
  for at in stride(from: table.lowerBound + 64, to: table.upperBound, by: 64) {
    let nameOffset = Int(placement32(file, at))
    guard nameOffset < names.count else { return .invalid }
    let start = names.lowerBound + nameOffset
    let length = name.utf8CodeUnitCount
    guard names.count - nameOffset > length else { continue }
    guard file[start + length] == 0,
      sectionNameEquals(file, start..<(start + length), name)
    else { continue }
    guard found == nil, placement32(file, at + 4) == 1,
      placement64(file, at + 8) == 0,
      let data = sectionFileExtent(file, at: at + 24),
      !data.isEmpty, data.lowerBound >= 64,
      !data.overlaps(table), !data.overlaps(names), !data.overlaps(programs)
    else { return .invalid }
    found = LinkPlacedSection(file: data, address: 0, flags: 0)
  }
  guard let result = found else { return .absent }

  for at in stride(from: programs.lowerBound, to: programs.upperBound, by: 56) {
    let kind = placement32(file, at)
    guard kind == 1 || kind == 4 else { continue }
    let segmentFile = placement64(file, at + 8)
    let segmentBytes = placement64(file, at + 32)
    guard imageContains(UInt64(file.count), segmentFile, segmentBytes) else { return .invalid }
    if segmentBytes != 0 {
      let first = Int(segmentFile)
      if result.file.overlaps(first..<(first + Int(segmentBytes))) { return .invalid }
    }
  }
  return .found(result)
}

/// Whether the one TLD1 GPU scalar is exactly the entry count of the signed
/// `.tirgpu` container. TVISA defines the empty container completely: zero
/// entries means zero binaries and no trailing bytes. The nonempty binary
/// table remains its own consumer proof, so this check binds only the count
/// and encoding revision the loader is specified to know.
func linkGPUEntryCountValid(
  image: InspectedImage, file: UnsafeRawBufferPointer, directory: LoaderDirectory,
  section: UnsafeRawBufferPointer
) -> Bool {
  let table = directory[.gpu]
  guard table.count == 1, table.bytes.count == 4,
    table.bytes.lowerBound >= 0, table.bytes.upperBound <= section.count
  else { return false }
  let count = placement32(section, table.bytes.lowerBound)
  switch linkMetadataSection(".tirgpu", image: image, file: file) {
  case .invalid:
    return false
  case .absent:
    return count == 0
  case .found(let gpu):
    let start = gpu.file.lowerBound
    guard gpu.file.count >= 16, placement32(file, start) == 0x5550_4754,
      let train = image.notes.train, train.count == 9,
      file[start + 4] == file[train.lowerBound + 3],
      file[start + 5] == file[train.lowerBound + 4],
      file[start + 6] == file[train.lowerBound + 5],
      file[start + 7] == 0, placement32(file, start + 8) == count
    else { return false }
    if count == 0 {
      guard placement32(file, start + 12) == 0, gpu.file.count == 16 else { return false }
    }
    return true
  }
}

private func placedTextEnd(
  _ section: UnsafeRawBufferPointer, at position: Int, end: Int
) -> Int? {
  guard position >= 0, position <= end, end <= section.count, end - position >= 2
  else { return nil }
  let count = Int(placement32(section, position) & 0xffff)
  let start = position + 2
  guard count <= end - start else { return nil }
  return start + count
}

private func placedFeatureSetEnd(
  _ section: UnsafeRawBufferPointer, at position: Int, end: Int
) -> Int? {
  guard position >= 0, position <= end, end <= section.count, end - position >= 2
  else { return nil }
  let count = Int(placement32(section, position) & 0xffff)
  var at = position + 2
  for _ in 0..<count {
    guard let next = placedTextEnd(section, at: at, end: end) else { return nil }
    at = next
  }
  return at
}

private func placedAdd(_ base: UInt64, _ slots: UInt64) -> UInt64? {
  guard slots <= (UInt64.max - base) / 8 else { return nil }
  return base + slots * 8
}

private func placedRangeOverlap(_ start: UInt64, _ bytes: UInt64, range: Range<UInt64>) -> Bool {
  guard bytes <= UInt64.max - start else { return true }
  return start < range.upperBound && start + bytes > range.lowerBound
}

private func placedSectionsSeparate(_ left: LinkPlacedSection, _ right: LinkPlacedSection) -> Bool {
  let leftFile = UInt64(left.file.lowerBound)
  let rightFile = UInt64(right.file.lowerBound)
  guard imageContains(UInt64.max, leftFile, UInt64(left.file.count)),
    imageContains(UInt64.max, rightFile, UInt64(right.file.count)),
    imageContains(UInt64.max, left.address, UInt64(left.file.count)),
    imageContains(UInt64.max, right.address, UInt64(right.file.count))
  else { return false }
  return !left.file.overlaps(right.file)
    && (left.address + UInt64(left.file.count) <= right.address
      || right.address + UInt64(right.file.count) <= left.address)
}

/// Validate the exact receiving sections and slot ordering of every linkage
/// record class. The caller has already proved record structure and the
/// complete disjoint write set; this proof is the immutable-image placement
/// half of the same contract.
func linkSlotPlacementsValid(
  _ image: InspectedImage, file: UnsafeRawBufferPointer, directory: LoaderDirectory,
  section: UnsafeRawBufferPointer, reservationBytes: UInt64
) -> Bool {
  guard let loaderRecords = image.loaderRecords,
    loaderRecords.lowerBound >= 0, loaderRecords.upperBound <= file.count
  else { return false }

  let imports = directory[.imports]
  let runtime = directory[.runtime]
  let dispatch = directory[.dispatch]
  let fields = directory[.dispatchFields]
  let features = directory[.features]
  let totalSlots = UInt64(imports.count) + UInt64(runtime.count) + UInt64(dispatch.count)

  var importArea: LinkPlacedSection?
  var importReserved = UInt64(0)..<UInt64(0)
  var functionSlots = UInt64(0)
  var dataSlots = UInt64(0)
  var functionSlotBase = UInt64(0)
  var runtimeSlotBase = UInt64(0)
  var dispatchSlotBase = UInt64(0)
  var dataSlotBase = UInt64(0)

  switch linkPlacedSection(".tirimport", image: image, file: file) {
  case .invalid:
    return false
  case .absent:
    guard totalSlots == 0 else { return false }
  case .found(let area):
    guard area.address & 7 == 0, !area.file.overlaps(loaderRecords),
      totalSlots <= (UInt64.max - 16) / 8,
      UInt64(area.file.count) == 16 + totalSlots * 8,
      let slotBase = placedAdd(area.address, 2)
    else { return false }
    let header = area.file.lowerBound
    functionSlots = UInt64(placement32(file, header))
    dataSlots = UInt64(placement32(file, header + 4))
    guard functionSlots + dataSlots == UInt64(imports.count),
      placement32(file, header + 8) == runtime.count,
      placement32(file, header + 12) == dispatch.count
    else { return false }
    for at in stride(from: header + 16, to: area.file.upperBound, by: 8) {
      guard placement64(file, at) == 0 else { return false }
    }
    guard let runtimeBase = placedAdd(slotBase, functionSlots),
      let dispatchBase = placedAdd(runtimeBase, UInt64(runtime.count)),
      let dataBase = placedAdd(dispatchBase, UInt64(dispatch.count)),
      placedAdd(dataBase, dataSlots) != nil
    else { return false }
    functionSlotBase = slotBase
    runtimeSlotBase = runtimeBase
    dispatchSlotBase = dispatchBase
    dataSlotBase = dataBase
    importArea = area
    guard imageContains(UInt64.max, area.address, UInt64(area.file.count)) else { return false }
    importReserved = area.address..<(area.address + UInt64(area.file.count))
  }

  // Import records are function imports first and data imports after them;
  // each class names its own contiguous slots in `.tirimport`.
  var position = imports.bytes.lowerBound
  let importsEnd = imports.bytes.upperBound
  var functionsSeen = UInt64(0)
  var dataSeen = UInt64(0)
  for _ in 0..<Int(imports.count) {
    guard importsEnd - position >= 30 else { return false }
    let slot = placement64(section, position)
    let kind = section[position + 8]
    if kind == 0 {
      guard dataSeen == 0, functionsSeen < functionSlots,
        let expected = placedAdd(functionSlotBase, functionsSeen), slot == expected
      else { return false }
      functionsSeen += 1
    } else {
      guard kind == 1, functionsSeen == functionSlots, dataSeen < dataSlots,
        let expected = placedAdd(dataSlotBase, dataSeen), slot == expected
      else { return false }
      dataSeen += 1
    }
    position += 30
    guard let afterModule = placedTextEnd(section, at: position, end: importsEnd)
    else { return false }
    position = afterModule
    guard let afterSymbol = placedTextEnd(section, at: position, end: importsEnd)
    else { return false }
    position = afterSymbol
  }
  guard position == importsEnd, functionsSeen == functionSlots, dataSeen == dataSlots
  else { return false }

  position = runtime.bytes.lowerBound
  let runtimeEnd = runtime.bytes.upperBound
  for index in 0..<UInt64(runtime.count) {
    guard runtimeEnd - position >= 10,
      let expected = placedAdd(runtimeSlotBase, index),
      placement64(section, position) == expected
    else { return false }
    position += 10
  }
  guard position == runtimeEnd else { return false }

  position = dispatch.bytes.lowerBound
  let dispatchEnd = dispatch.bytes.upperBound
  for index in 0..<UInt64(dispatch.count) {
    guard dispatchEnd - position >= 14,
      let expected = placedAdd(dispatchSlotBase, index),
      placement64(section, position) == expected
    else { return false }
    let candidates = Int(placement32(section, position + 12) & 0xffff)
    position += 14
    for _ in 0..<candidates {
      guard dispatchEnd - position >= 10 else { return false }
      position += 8
      guard let after = placedFeatureSetEnd(section, at: position, end: dispatchEnd)
      else { return false }
      position = after
    }
  }
  guard position == dispatchEnd else { return false }

  var featureArea: LinkPlacedSection?
  switch linkPlacedSection(".tirfeat", image: image, file: file) {
  case .invalid:
    return false
  case .absent:
    guard features.count == 0 else { return false }
  case .found(let area):
    guard UInt64(area.file.count) == UInt64(features.count),
      !area.file.overlaps(loaderRecords)
    else { return false }
    if let importArea {
      guard placedSectionsSeparate(area, importArea) else { return false }
    }
    position = features.bytes.lowerBound
    let featuresEnd = features.bytes.upperBound
    for index in 0..<UInt64(features.count) {
      guard featuresEnd - position >= 10,
        index <= UInt64.max - area.address,
        placement64(section, position) == area.address + index
      else { return false }
      position += 8
      guard let after = placedTextEnd(section, at: position, end: featuresEnd)
      else { return false }
      position = after
    }
    guard position == featuresEnd else { return false }
    featureArea = area
  }

  var fieldArea: LinkPlacedSection?
  if fields.count != 0 {
    guard case .found(let area) = linkPlacedSection(".data.rel.ro", image: image, file: file),
      !area.file.overlaps(loaderRecords)
    else { return false }
    if let importArea {
      guard placedSectionsSeparate(area, importArea) else { return false }
    }
    if let featureArea {
      guard placedSectionsSeparate(area, featureArea) else { return false }
    }
    position = fields.bytes.lowerBound
    let fieldsEnd = fields.bytes.upperBound
    for _ in 0..<Int(fields.count) {
      guard fieldsEnd - position >= 16 else { return false }
      let field = placement64(section, position)
      guard field & 7 == 0, field >= area.address,
        imageContains(UInt64(area.file.count), field - area.address, 8)
      else { return false }
      position += 16
    }
    guard position == fieldsEnd else { return false }
    fieldArea = area
  }
  _ = fieldArea

  // Nothing outside the import/runtime/dispatch record classes may write any
  // byte of `.tirimport`: not its header, padding or another slot. Exact-slot
  // duplicates are already impossible through the disjoint write-set proof;
  // this scan is what keeps header and unused-slot bytes immutable too.
  func outsideImportArea(_ start: UInt64, bytes: UInt64) -> Bool {
    importReserved.isEmpty || !placedRangeOverlap(start, bytes, range: importReserved)
  }

  let relative = directory[.relative]
  guard relative.bytes.lowerBound >= 0, relative.bytes.upperBound <= section.count,
    relative.bytes.count == Int(relative.count) * 8
  else { return false }
  var relr = RelativeCursor(
    anchorSeen: false, nextBase: 0, bits: 0, at: 0, imageSize: reservationBytes)
  for index in 0..<Int(relative.count) {
    let word = placement64(section, relative.bytes.lowerBound + index * 8)
    guard relr.accept(word) else { return false }
    while relr.bits != 0 {
      guard outsideImportArea(relr.take(), bytes: 8) else { return false }
    }
  }

  let authenticated = directory[.authenticated]
  guard authenticated.bytes.lowerBound >= 0, authenticated.bytes.upperBound <= section.count,
    authenticated.bytes.count == Int(authenticated.count) * 12
  else { return false }
  for index in 0..<Int(authenticated.count) {
    let slot = placement64(section, authenticated.bytes.lowerBound + index * 12)
    guard outsideImportArea(slot, bytes: 8) else { return false }
  }

  let tls = directory[.tls]
  guard tls.bytes.lowerBound >= 0, tls.bytes.upperBound <= section.count,
    tls.bytes.count == Int(tls.count) * 16
  else { return false }
  for index in 0..<Int(tls.count) {
    let slot = placement64(section, tls.bytes.lowerBound + index * 16)
    guard outsideImportArea(slot, bytes: 8) else { return false }
  }

  position = features.bytes.lowerBound
  let featuresEnd = features.bytes.upperBound
  for _ in 0..<Int(features.count) {
    guard featuresEnd - position >= 10,
      outsideImportArea(placement64(section, position), bytes: 1)
    else { return false }
    position += 8
    guard let after = placedTextEnd(section, at: position, end: featuresEnd)
    else { return false }
    position = after
  }

  guard fields.bytes.lowerBound >= 0, fields.bytes.upperBound <= section.count,
    fields.bytes.count == Int(fields.count) * 16
  else { return false }
  for index in 0..<Int(fields.count) {
    let field = placement64(section, fields.bytes.lowerBound + index * 16)
    guard outsideImportArea(field, bytes: 8) else { return false }
  }
  return true
}
