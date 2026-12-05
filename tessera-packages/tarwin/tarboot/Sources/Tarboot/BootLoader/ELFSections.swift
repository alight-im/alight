enum LoaderSection {
  case absent, invalid
  case found(Range<Int>)
}

enum SectionUse { case metadata, unloaded, relro }

struct ELFSection {
  let file: Range<Int>
  let address: UInt64
  let flags: UInt64
}

enum SectionLookup {
  case absent, invalid
  case found(ELFSection)
}

extension ELFReader {
  func tesseraSectionBit(_ name: Range<Int>) -> UInt32? {
    if nameEquals(name, ".text.startup") { return UInt32(1) << 0 }
    if nameEquals(name, ".text") { return UInt32(1) << 1 }
    if nameEquals(name, ".text.cold") { return UInt32(1) << 2 }
    if nameEquals(name, ".rodata") { return UInt32(1) << 3 }
    if nameEquals(name, ".eh_frame_hdr") { return UInt32(1) << 4 }
    if nameEquals(name, ".eh_frame") { return UInt32(1) << 5 }
    if nameEquals(name, ".tirlsda") { return UInt32(1) << 6 }
    if nameEquals(name, ".tirtrap") { return UInt32(1) << 7 }
    if nameEquals(name, ".data.rel.ro") { return UInt32(1) << 8 }
    if nameEquals(name, ".tirimport") { return UInt32(1) << 9 }
    if nameEquals(name, ".tirfeat") { return UInt32(1) << 10 }
    if nameEquals(name, ".data") { return UInt32(1) << 11 }
    if nameEquals(name, ".bss") { return UInt32(1) << 12 }
    if nameEquals(name, ".tdata") { return UInt32(1) << 13 }
    if nameEquals(name, ".tbss") { return UInt32(1) << 14 }
    if nameEquals(name, ".tirgpu") { return UInt32(1) << 15 }
    if nameEquals(name, ".ridlmeta") { return UInt32(1) << 16 }
    if nameEquals(name, ".tirdeps") { return UInt32(1) << 17 }
    if nameEquals(name, ".tirbridge") { return UInt32(1) << 18 }
    if nameEquals(name, ".tirrt") { return UInt32(1) << 19 }
    if nameEquals(name, ".tirload") { return UInt32(1) << 20 }
    if nameEquals(name, ".note.tessera") { return UInt32(1) << 21 }
    if nameEquals(name, ".dynsym") { return UInt32(1) << 22 }
    if nameEquals(name, ".dynstr") { return UInt32(1) << 23 }
    if nameEquals(name, ".tirinit") { return UInt32(1) << 24 }
    return nil
  }

  /// TVISA 18.2's mandatory relative order for the sections it names.
  /// `.tirimport` and `.tirfeat` are part of the `.data.rel.ro` ordering
  /// position. ELF metadata sections that TVISA does not order (`.tirload`,
  /// `.tirinit`, dynamic-string tables and notes) do not participate here;
  /// the rest of the inventory validator constrains their form and placement.
  func tesseraSectionOrder(_ bit: UInt32) -> UInt8? {
    switch bit {
    case UInt32(1) << 0: return 0  // .text.startup
    case UInt32(1) << 1: return 1  // .text
    case UInt32(1) << 2: return 2  // .text.cold
    case UInt32(1) << 3: return 3  // .rodata
    case UInt32(1) << 4: return 4  // .eh_frame_hdr
    case UInt32(1) << 5: return 5  // .eh_frame
    case UInt32(1) << 6: return 6  // .tirlsda
    case UInt32(1) << 7: return 7  // .tirtrap
    case UInt32(1) << 8, UInt32(1) << 9, UInt32(1) << 10: return 8  // rel-ro position
    case UInt32(1) << 11: return 9  // .data
    case UInt32(1) << 12: return 10  // .bss
    case UInt32(1) << 13: return 11  // .tdata
    case UInt32(1) << 14: return 12  // .tbss
    case UInt32(1) << 15: return 13  // .tirgpu
    case UInt32(1) << 16: return 14  // .ridlmeta
    case UInt32(1) << 17: return 15  // .tirdeps
    case UInt32(1) << 18: return 16  // .tirbridge
    case UInt32(1) << 19: return 17  // .tirrt
    default: return nil
    }
  }

  /// Validate that every nonzero, non-string-table section belongs to the
  /// Tessera native-image inventory and that the sections TVISA names are in
  /// TVISA 18.2 order. The string-table and Tessera note sections are ELF
  /// structural metadata; the string-table section is exempt by index. A
  /// missing section table is empty.
  func validSectionInventory(programs: Range<Int>) -> Bool {
    let offset = u64(40)
    let count = Int(u16(60))
    let strings = Int(u16(62))
    if offset == 0 { return count == 0 && strings == 0 }
    guard (1..<0xff00).contains(count), u16(58) == 64, offset >= 64, offset & 7 == 0,
      imageContains(UInt64(bytes.count), offset, UInt64(count) * 64),
      strings > 0, strings < count
    else { return false }
    let table = Int(offset)..<(Int(offset) + count * 64)
    guard !table.overlaps(programs), u32(table.lowerBound + 4) == 0 else { return false }
    let shstr = table.lowerBound + strings * 64
    guard u32(shstr + 4) == 3, u64(shstr + 8) & 0x800 == 0, let names = extent(at: shstr + 24),
      !names.isEmpty, bytes[names.lowerBound] == 0, bytes[names.upperBound - 1] == 0
    else { return false }
    var seen: UInt32 = 0
    var lastTvisaOrder: UInt8 = 0
    var dynsymAt: Int?
    var dynstrAt: Int?
    var dynstrIndex = 0
    var noteAt: Int?
    for index in 1..<count where index != strings {
      let at = table.lowerBound + index * 64
      let name = Int(u32(at))
      guard name < names.count else { return false }
      let start = names.lowerBound + name
      let limit = min(names.upperBound, start + 14)
      var end = start
      while end < limit && bytes[end] != 0 { end += 1 }
      guard end < limit, end != start, let bit = tesseraSectionBit(start..<end),
        seen & bit == 0
      else { return false }
      if let order = tesseraSectionOrder(bit) {
        guard order >= lastTvisaOrder else { return false }
        lastTvisaOrder = order
      }
      if bit == UInt32(1) << 22 {
        dynsymAt = at
      }
      if bit == UInt32(1) << 23 {
        dynstrAt = at
        dynstrIndex = index
      }
      if bit == UInt32(1) << 21 {
        noteAt = at
      }
      seen |= bit
    }
    guard (dynsymAt == nil) == (dynstrAt == nil) else { return false }
    if let noteAt {
      guard u32(noteAt + 4) == 7, u64(noteAt + 8) == 0, u64(noteAt + 16) == 0,
        let noteBytes = extent(at: noteAt + 24), !noteBytes.isEmpty
      else { return false }
      var matchesNoteProgram = false
      for program in stride(from: programs.lowerBound, to: programs.upperBound, by: 56)
      where u32(program) == 4 {
        if u64(program + 8) == UInt64(noteBytes.lowerBound),
          u64(program + 32) == UInt64(noteBytes.count)
        {
          matchesNoteProgram = true
          break
        }
      }
      guard matchesNoteProgram else { return false }
    }
    guard let symAt = dynsymAt, let strAt = dynstrAt else { return true }
    guard u32(symAt + 4) == 11, u32(strAt + 4) == 3,
      u64(symAt + 8) & ~2 == 0, u64(strAt + 8) & ~2 == 0,
      Int(u32(symAt + 40)) == dynstrIndex, u32(symAt + 44) == 1,
      u64(symAt + 48) == 8, u64(symAt + 56) == 24,
      let symbols = extent(at: symAt + 24), let dynamicStrings = extent(at: strAt + 24),
      symbols.count >= 24, symbols.count % 24 == 0,
      !symbols.overlaps(table), !symbols.overlaps(names), !symbols.overlaps(programs),
      !dynamicStrings.overlaps(table), !dynamicStrings.overlaps(names),
      !dynamicStrings.overlaps(programs), !symbols.overlaps(dynamicStrings),
      dynamicStrings.count >= 2, bytes[dynamicStrings.lowerBound] == 0,
      bytes[dynamicStrings.upperBound - 1] == 0
    else { return false }
    func validDynamicPlacement(_ header: Int, _ extent: Range<Int>) -> Bool {
      let flags = u64(header + 8)
      let address = u64(header + 16)
      let start = UInt64(extent.lowerBound)
      let length = UInt64(extent.count)
      if flags == 0 {
        guard address == 0 else { return false }
        for program in stride(from: programs.lowerBound, to: programs.upperBound, by: 56)
        where u32(program) == 1 {
          let fileOffset = u64(program + 8)
          let fileSize = u64(program + 32)
          if start < fileOffset + fileSize && fileOffset < start + length { return false }
        }
        return true
      }
      for program in stride(from: programs.lowerBound, to: programs.upperBound, by: 56)
      where u32(program) == 1 && u32(program + 4) == 4 {
        let fileOffset = u64(program + 8)
        let virtual = u64(program + 16)
        guard start >= fileOffset, address >= virtual else { continue }
        let fileDisplacement = start - fileOffset
        let virtualDisplacement = address - virtual
        if fileDisplacement == virtualDisplacement,
          imageContains(u64(program + 32), fileDisplacement, length),
          imageContains(u64(program + 40), virtualDisplacement, length)
        {
          return true
        }
      }
      return false
    }
    guard validDynamicPlacement(symAt, symbols), validDynamicPlacement(strAt, dynamicStrings)
    else { return false }
    for i in 0..<24 where bytes[symbols.lowerBound + i] != 0 { return false }
    func sectionName(_ header: Int) -> Range<Int>? {
      let name = Int(u32(header))
      guard name < names.count else { return nil }
      let start = names.lowerBound + name
      let limit = min(names.upperBound, start + 14)
      var end = start
      while end < limit && bytes[end] != 0 { end += 1 }
      guard end < limit, end != start else { return nil }
      return start..<end
    }
    for at in stride(from: symbols.lowerBound + 24, to: symbols.upperBound, by: 24) {
      let name = Int(u32(at))
      let targetIndex = Int(u16(at + 6))
      let info = bytes[at + 4]
      guard name < dynamicStrings.count, bytes[at + 5] == 0,
        info == 0x12 || info == 0x11, targetIndex > 0, targetIndex < count
      else { return false }
      let target = table.lowerBound + targetIndex * 64
      let targetType = u32(target + 4)
      let targetFlags = u64(target + 8)
      let targetAddress = u64(target + 16)
      let targetSize = u64(target + 32)
      let targetFile = u64(target + 24)
      let value = u64(at + 8)
      guard value >= targetAddress,
        imageContains(targetSize, value - targetAddress, u64(at + 16)),
        let targetName = sectionName(target)
      else { return false }
      if info == 0x12 {
        guard targetType == 1, targetFlags == 6, value & 15 == 0 else { return false }
        var inExecutableLoad = false
        for program in stride(from: programs.lowerBound, to: programs.upperBound, by: 56)
        where u32(program) == 1 && u32(program + 4) == 5 {
          let fileOffset = u64(program + 8)
          let virtual = u64(program + 16)
          guard targetFile >= fileOffset, targetAddress >= virtual else { continue }
          let fileDisplacement = targetFile - fileOffset
          let virtualDisplacement = targetAddress - virtual
          if fileDisplacement == virtualDisplacement,
            imageContains(u64(program + 32), fileDisplacement, targetSize),
            imageContains(u64(program + 40), virtualDisplacement, targetSize)
          {
            inExecutableLoad = true
            break
          }
        }
        guard inExecutableLoad else { return false }
      } else {
        let readOnly = nameEquals(targetName, ".rodata")
        let relocated = nameEquals(targetName, ".data.rel.ro")
        let writable = nameEquals(targetName, ".data")
        let zeroed = nameEquals(targetName, ".bss")
        guard (readOnly && targetType == 1 && targetFlags == 2)
          || (relocated && targetType == 1 && targetFlags == 3)
          || (writable && targetType == 1 && targetFlags == 3)
          || (zeroed && targetType == 8 && targetFlags == 3)
        else { return false }
        let loadFlags: UInt32 = readOnly ? 4 : 6
        var inDataLoad = false
        for program in stride(from: programs.lowerBound, to: programs.upperBound, by: 56)
        where u32(program) == 1 && u32(program + 4) == loadFlags {
          let fileOffset = u64(program + 8)
          let virtual = u64(program + 16)
          guard targetAddress >= virtual else { continue }
          let virtualDisplacement = targetAddress - virtual
          if targetType == 8 {
            if imageContains(u64(program + 40), virtualDisplacement, targetSize) {
              inDataLoad = true
              break
            }
          } else {
            guard targetFile >= fileOffset else { continue }
            let fileDisplacement = targetFile - fileOffset
            if fileDisplacement == virtualDisplacement,
              imageContains(u64(program + 32), fileDisplacement, targetSize),
              imageContains(u64(program + 40), virtualDisplacement, targetSize)
            {
              inDataLoad = true
              break
            }
          }
        }
        guard inDataLoad else { return false }
      }
      let start = dynamicStrings.lowerBound + name
      guard start < dynamicStrings.upperBound - 1, bytes[start] != 0 else { return false }
      var end = start
      while end < dynamicStrings.upperBound && bytes[end] != 0 { end += 1 }
      guard end < dynamicStrings.upperBound else { return false }
    }
    return true
  }

  func extent(at: Int) -> Range<Int>? {
    let start = u64(at)
    let size = u64(at + 8)
    guard imageContains(UInt64(bytes.count), start, size) else { return nil }
    return Int(start)..<Int(start + size)
  }

  /// Only ordinary ELF64 section numbering is supported. On this path do
  /// not allocate or scan string lengths proportional to attacker input.
  func findMetadataSection(_ sectionName: StaticString, programs: Range<Int>, unloaded: Bool)
    -> LoaderSection
  {
    switch findSection(sectionName, programs: programs, use: unloaded ? .unloaded : .metadata) {
    case .absent: return .absent
    case .invalid: return .invalid
    case .found(let section): return .found(section.file)
    }
  }

  func findSection(_ sectionName: StaticString, programs: Range<Int>, use: SectionUse)
    -> SectionLookup
  {
    let offset = u64(40)
    let count = Int(u16(60))
    let strings = Int(u16(62))
    if offset == 0 { return count == 0 && strings == 0 ? .absent : .invalid }
    guard (1..<0xff00).contains(count), u16(58) == 64, offset >= 64, offset & 7 == 0,
      imageContains(UInt64(bytes.count), offset, UInt64(count) * 64),
      strings > 0, strings < count
    else { return .invalid }
    let table = Int(offset)..<(Int(offset) + count * 64)
    guard !table.overlaps(programs), u32(table.lowerBound + 4) == 0 else { return .invalid }
    let shstr = table.lowerBound + strings * 64
    guard u32(shstr + 4) == 3, u64(shstr + 8) & 0x800 == 0, let names = extent(at: shstr + 24),
      !names.isEmpty, bytes[names.lowerBound] == 0, bytes[names.upperBound - 1] == 0
    else { return .invalid }
    var result: ELFSection?
    for at in stride(from: table.lowerBound + 64, to: table.upperBound, by: 64) {
      let name = Int(u32(at))
      guard name < names.count else { return .invalid }
      let n = sectionName.utf8CodeUnitCount
      guard names.count - name > n else { continue }
      let p = names.lowerBound + name
      guard bytes[p + n] == 0, nameEquals(p..<(p + n), sectionName) else { continue }
      let flags = u64(at + 8)
      guard result == nil, u32(at + 4) == 1,
        use == .relro
          ? (flags == 3 || flags == 2) : (flags == 0 || (use == .metadata && flags == 2)),
        let data = extent(at: at + 24),
        !data.isEmpty, data.lowerBound >= 64, !data.overlaps(table), !data.overlaps(names),
        !data.overlaps(programs)
      else { return .invalid }
      result = ELFSection(file: data, address: u64(at + 16), flags: flags)
    }
    guard let result else { return .absent }
    var loaded = false
    var sealed = false
    var readOnlyLoaded = false
    for at in stride(from: programs.lowerBound, to: programs.upperBound, by: 56) {
      let kind = u32(at)
      if use == .metadata && kind == 1 && u32(at + 4) == 4 {
        let file = u64(at + 8)
        let virtual = u64(at + 16)
        let n = UInt64(result.file.count)
        let sectionFile = UInt64(result.file.lowerBound)
        if sectionFile >= file, result.address >= virtual {
          let fileDisplacement = sectionFile - file
          let virtualDisplacement = result.address - virtual
          if fileDisplacement == virtualDisplacement,
            imageContains(u64(at + 32), fileDisplacement, n),
            imageContains(u64(at + 40), virtualDisplacement, n)
          {
            readOnlyLoaded = true
          }
        }
      }
      if use == .relro && (kind == 1 || kind == 0x6474_e552) {
        let file = u64(at + 8)
        let v = u64(at + 16)
        let n = UInt64(result.file.count)
        guard imageContains(UInt64(bytes.count), file, u64(at + 32)), u64(at + 32) <= u64(at + 40),
          imageContains(UInt64.max, v, u64(at + 40))
        else { return .invalid }
        if UInt64(result.file.lowerBound) >= file, result.address >= v,
          result.address - v == UInt64(result.file.lowerBound) - file,
          imageContains(u64(at + 32), result.address - v, n),
          imageContains(u64(at + 40), result.address - v, n)
        {
          if kind == 1 && u32(at + 4) == 6 { loaded = true }
          if kind != 1 { sealed = true }
        }
      }
      if kind == 4 || (kind == 1 && use != .relro && (use == .unloaded || u32(at + 4) & 3 != 0)) {
        let file = u64(at + 8)
        let size = u64(at + 32)
        // PT_NOTE and PT_LOAD extents have already passed imageContains.
        if size != 0, result.file.overlaps(Int(file)..<Int(file + size)) { return .invalid }
      }
    }
    if use == .metadata && result.flags == 2 && !readOnlyLoaded { return .invalid }
    return use == .relro && !(loaded && sealed) ? .invalid : .found(result)
  }
}
