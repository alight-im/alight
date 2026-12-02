/// The TLD1 structural reader has already checked all cursor extents and
/// tags. Here RVAs are checked against the *same* complete file. This does
/// not bind a symbol, authenticate the file or install a function pointer.
extension ELFReader {
  func validImportSlots(
    _ image: InspectedImage, directory: LoaderDirectory, section: Range<Int>, machine: UInt16,
    scratch: UnsafeMutableRawBufferPointer
  ) -> Bool {
    let imports = directory[.imports]
    let runtime = directory[.runtime]
    let dispatch = directory[.dispatch]
    let fields = directory[.dispatchFields]
    let hasFields = fields.count != 0
    guard !hasFields || (dispatch.count > 0 && Int(dispatch.count) <= scratch.count / 8)
    else { return false }
    let total = UInt64(imports.count) + UInt64(runtime.count) + UInt64(dispatch.count)
    func cursor(_ t: LoaderTable) -> WireCursor {
      WireCursor(
        reader: self, pos: section.lowerBound + t.bytes.lowerBound,
        end: section.lowerBound + t.bytes.upperBound)
    }
    func storeScratch(_ value: UInt64, at offset: Int) {
      for byte in 0..<8 {
        scratch[offset + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
      }
    }
    func loadScratch(at offset: Int) -> UInt64 {
      UInt64(littleEndian: scratch.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
    }
    var tlsMemoryBytes: UInt64?
    for h in stride(
      from: image.programHeaders.lowerBound, to: image.programHeaders.upperBound, by: 56)
    where u32(h) == 7 {
      let file = u64(h + 8), va = u64(h + 16), size = u64(h + 32), mem = u64(h + 40)
      let alignment = max(1, u64(h + 48))
      guard tlsMemoryBytes == nil, mem != 0, size <= mem,
        imageContains(UInt64(bytes.count), file, size), imageContains(UInt64.max, va, mem),
        alignment.nonzeroBitCount == 1, file % alignment == va % alignment,
        tlsLoadContainmentCount(
          programs: image.programHeaders, fileOffset: file, address: va,
          fileBytes: size, memoryBytes: mem) == 1
      else { return false }
      tlsMemoryBytes = mem
    }
    let tls = directory[.tls]
    if let tlsMemoryBytes {
      var c = cursor(tls)
      while c.pos < c.end {
        guard let h = c.take(16), u64(h + 8) < tlsMemoryBytes else { return false }
      }
    } else {
      guard tls.count == 0 else { return false }
    }
    let features = directory[.features]
    switch findSection(".tirfeat", programs: image.programHeaders, use: .relro) {
    case .invalid: return false
    case .absent:
      guard features.count == 0 else { return false }
    case .found(let featureBytes):
      guard UInt64(featureBytes.file.count) == UInt64(features.count),
        imageContains(UInt64.max, featureBytes.address, UInt64(featureBytes.file.count))
      else { return false }
      var c = cursor(features)
      for i in 0..<featureBytes.file.count {
        guard let h = c.take(8), u64(h) == featureBytes.address + UInt64(i), c.text() != nil
        else { return false }
      }
    }
    let area: ELFSection?
    let slots: UInt64
    let functions: UInt64
    let data: UInt64
    let reserved: Range<UInt64>
    switch findSection(".tirimport", programs: image.programHeaders, use: .relro) {
    case .invalid: return false
    case .absent:
      guard total == 0 else { return false }
      area = nil
      slots = 0
      functions = 0
      data = 0
      reserved = 0..<0
    case .found(let located):
      let start = located.file.lowerBound
      guard !located.file.overlaps(section), located.address & 7 == 0,
        UInt64(located.file.count) == 16 + total * 8
      else { return false }
      let functionCount = UInt64(u32(start))
      let dataCount = UInt64(u32(start + 4))
      guard functionCount + dataCount == UInt64(imports.count), u32(start + 8) == runtime.count,
        u32(start + 12) == dispatch.count
      else { return false }
      for p in stride(from: start + 16, to: located.file.upperBound, by: 8) where u64(p) != 0 {
        return false
      }
      area = located
      slots = located.address + 16
      functions = functionCount
      data = dataCount
      reserved = located.address..<(located.address + UInt64(located.file.count))
    }
    let run = slots + 8 * functions
    let choices = run + 8 * UInt64(runtime.count)
    let values = choices + 8 * UInt64(dispatch.count)
    let firstField = section.lowerBound + fields.bytes.lowerBound
    // Field RVAs are sorted and eight-byte aligned. Other writes are
    // aligned words or single feature bytes, so check their containing word.
    func fieldConflict(_ address: UInt64) -> Bool {
      var lo = 0, hi = Int(fields.count)
      let word = address & ~UInt64(7)
      while lo < hi {
        let mid = lo + (hi - lo) / 2
        let field = u64(firstField + 16 * mid)
        if field == word { return true }
        if field < word { lo = mid + 1 } else { hi = mid }
      }
      return false
    }
    var f = slots
    var d = values
    var c = cursor(imports)
    while c.pos < c.end {
      guard let h = c.take(30) else { return false }
      if bytes[h + 8] == 0 {
        guard f < run, u64(h) == f else { return false }
        f += 8
      } else {
        guard f == run, d < values + data * 8, u64(h) == d else { return false }
        d += 8
      }
      guard c.text() != nil, c.text() != nil else { return false }
    }
    c = cursor(runtime)
    var slot = run
    while c.pos < c.end {
      guard let h = c.take(10), u64(h) == slot else { return false }
      slot += 8
    }
    c = cursor(dispatch)
    var hint: Int?
    while c.pos < c.end {
      guard let h = c.take(14), u64(h) == slot else { return false }
      var fallback: UInt64 = 0
      for _ in 0..<u16(h + 12) {
        guard let p = c.take(8),
          validLocalEntry(
            u64(p), tag: u32(h + 8), machine: machine, programs: image.programHeaders, hint: &hint),
          c.end - c.pos >= 2
        else { return false }
        if fallback == 0 && u16(c.pos) == 0 { fallback = u64(p) }
        guard c.features() else { return false }
      }
      guard fallback != 0 else { return false }
      if hasFields {
        storeScratch(fallback, at: Int(slot - choices))
      }
      slot += 8
    }
    if hasFields {
      guard let area,
        case .found(let data) = findSection(".data.rel.ro", programs: image.programHeaders, use: .relro),
        !data.file.overlaps(area.file), !data.file.overlaps(section),
        privateDispatchData(data, programs: image.programHeaders)
      else { return false }
      c = cursor(fields)
      while let h = c.take(16) {
        let field = u64(h), source = u64(h + 8)
        guard source >= choices, source < values, field >= data.address,
          imageContains(UInt64(data.file.count), field - data.address, 8) else { return false }
        let fallback = loadScratch(at: Int(source - choices))
        guard u64(data.file.lowerBound + Int(field - data.address)) == fallback else { return false }
      }
    }
    var writeCount = 0
    func relocationFileOffset(_ address: UInt64) -> Int? {
      for h in stride(
        from: image.programHeaders.lowerBound, to: image.programHeaders.upperBound, by: 56)
      where u32(h) == 1 && u32(h + 4) == 6 {
        let va = u64(h + 16)
        let size = u64(h + 32)
        let file = u64(h + 8)
        guard address >= va else { continue }
        if imageContains(UInt64(bytes.count), file, size),
          imageContains(size, address - va, 8)
        {
          return Int(file + (address - va))
        }
      }
      return nil
    }
    func storeWrite(_ address: UInt64, count: inout Int) -> Bool {
      guard count < scratch.count / 8 else { return false }
      storeScratch(address, at: count * 8)
      count += 1
      return true
    }
    // No other table may alter the header or a slot (including via RELR).
    // Relative, authenticated and TLS destinations must be file-backed
    // writable data; their original bytes are inputs to the relocation.
    var relr = RelativeCursor(anchorSeen: false, nextBase: 0, bits: 0, at: 0, imageSize: .max)
    c = cursor(directory[.relative])
    while let h = c.take(8) {
      guard relr.accept(u64(h)) else { return false }
      while relr.bits != 0 {
        let address = relr.take()
        if reserved.contains(address) || fieldConflict(address) || relocationFileOffset(address) == nil
          || !storeWrite(address, count: &writeCount)
        { return false }
      }
    }
    for k in 0..<3 {
      c = cursor(directory[k == 0 ? .authenticated : (k == 1 ? .tls : .features)])
      while c.pos < c.end {
        guard let h = c.take(8), !reserved.contains(u64(h)), !fieldConflict(u64(h)) else { return false }
        if k == 2 {
          guard c.text() != nil else { return false }
        } else {
          guard let file = relocationFileOffset(u64(h)),
            storeWrite(u64(h), count: &writeCount),
            let operand = c.take(k == 0 ? 4 : 8)
          else { return false }
          if k == 0 {
            var targetHint: Int?
            guard validLocalEntry(
              u64(file), tag: u32(operand), machine: machine, programs: image.programHeaders,
              hint: &targetHint)
            else { return false }
          }
        }
      }
    }
    func write(at index: Int) -> UInt64 {
      loadScratch(at: index * 8)
    }
    func put(_ value: UInt64, at index: Int) {
      storeScratch(value, at: index * 8)
    }
    func siftDown(_ root: Int, _ count: Int) {
      var at = root
      while true {
        let left = at * 2 + 1
        guard left < count else { return }
        var large = left
        if left + 1 < count, write(at: left + 1) > write(at: left) { large = left + 1 }
        guard write(at: large) > write(at: at) else { return }
        let v = write(at: at)
        put(write(at: large), at: at)
        put(v, at: large)
        at = large
      }
    }
    var heap = writeCount / 2
    while heap > 0 {
      heap -= 1
      siftDown(heap, writeCount)
    }
    var sorted = writeCount
    while sorted > 1 {
      sorted -= 1
      let v = write(at: 0)
      put(write(at: sorted), at: 0)
      put(v, at: sorted)
      siftDown(0, sorted)
    }
    if writeCount > 1 {
      for i in 1..<writeCount where write(at: i - 1) == write(at: i) { return false }
    }
    func wordWritePresent(_ word: UInt64, count: Int) -> Bool {
      var lo = 0, hi = count
      while lo < hi {
        let mid = lo + (hi - lo) / 2
        let v = write(at: mid)
        if v == word { return true }
        if v < word { lo = mid + 1 } else { hi = mid }
      }
      return false
    }
    c = cursor(features)
    while c.pos < c.end {
      guard let h = c.take(8), !wordWritePresent(u64(h) & ~UInt64(7), count: writeCount),
        c.text() != nil
      else { return false }
    }
    return true
  }

  private func privateDispatchData(_ data: ELFSection, programs: Range<Int>) -> Bool {
    let range = data.address..<(data.address + UInt64(data.file.count))
    for h in stride(from: programs.lowerBound, to: programs.upperBound, by: 56) where u32(h) == 7 {
      let file = u64(h + 8), va = u64(h + 16), size = u64(h + 32), mem = u64(h + 40)
      guard imageContains(UInt64(bytes.count), file, size), imageContains(UInt64.max, va, mem),
        !data.file.overlaps(Int(file)..<Int(file + size)), !range.overlaps(va..<(va + mem))
      else { return false }
    }
    return true
  }

  func validLocalEntry(
    _ entry: UInt64, tag: UInt32, machine: UInt16, programs: Range<Int>, hint: inout Int?
  ) -> Bool {
    let before: UInt64 = machine == ElfMachine.x64 ? 5 : 4
    guard entry & 15 == 0, entry >= before else { return false }
    func fileAddress(_ h: Int) -> Int? {
      let va = u64(h + 16)
      let start = entry - before
      guard u32(h) == 1, u32(h + 4) == 5, start >= va,
        imageContains(u64(h + 32), start - va, before + 4)
      else { return nil }
      return Int(u64(h + 8) + (entry - va))
    }
    var at = hint.flatMap { fileAddress($0) }
    if at == nil {
      for h in stride(from: programs.lowerBound, to: programs.upperBound, by: 56) {
        if let p = fileAddress(h) {
          at = p
          hint = h
          break
        }
      }
    }
    guard let at, u32(at - 4) == tag else { return false }
    switch machine {
    case ElfMachine.aarch64: return u32(at) == 0xd503_245f
    case ElfMachine.x64: return bytes[at - 5] == 0xb8 && u32(at) == 0xfa1e_0ff3
    case ElfMachine.rv64: return u32(at) == (tag << 12 | 0x17)
    default: return false
    }
  }
}
