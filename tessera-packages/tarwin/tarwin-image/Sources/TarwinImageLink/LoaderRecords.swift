import TarwinLoader

/// The architecture-neutral ELF relocation type of a source DISPATCH64 data
/// field fixup. Values in the `0x5400_0000` source-relocation namespace are
/// consumed by the image converter rather than relocated in place; the low
/// ordinal names the binding kind. A DISPATCH64 entry has a zero addend and
/// no explicit type tag: the field's immutable word already names the
/// dispatch set's featureless fallback entry, which is the exact binding
/// evidence. Its ELF symbol index is static-link bookkeeping, not authority.
public let tarwinSourceDispatch64RelocationType: UInt32 = 0x5400_0001

/// ELF RELR packing of ascending, 8-aligned, distinct slot RVAs: an even
/// word names one slot, each following odd word is a bitmap of the next 63
/// slots.
func packRelativeSlots(_ slots: [UInt64]) -> [UInt64] {
  var words: [UInt64] = []
  var index = 0
  while index < slots.count {
    words.append(slots[index])
    var base = slots[index] + 8
    index += 1
    while true {
      var bitmap: UInt64 = 0
      while index < slots.count, slots[index] - base < 63 * 8 {
        bitmap |= 1 << ((slots[index] - base) / 8)
        index += 1
      }
      guard bitmap != 0 else { break }
      words.append(bitmap << 1 | 1)
      base += 63 * 8
    }
  }
  return words
}

/// One TLD1 table payload and the record count its directory entry carries.
/// Variable-width tables cannot derive that count from byte length.
struct LoaderRecordPayload {
  var bytes: [UInt8]
  var count: UInt32
}

/// The non-relative loader evidence a static link carries in its input
/// `.tirload` section. The converter is the single authority for the
/// relative table because that evidence comes from the input ELF's RELA
/// dynamic table; every other table is carried exactly after the complete
/// input directory passes the consumer's structural reader. Dispatch-field
/// records may instead be generated from consumed source fixups, but never
/// from both authorities in one image.
struct InputLoaderRecordTables {
  /// The featureless fallback RVA of each input dispatch set, mapped to the
  /// `.tirimport` slot RVAs of the sets that use it. Keeping every claimant
  /// makes an ambiguous source fixup refuse the link rather than guessing.
  var fallbackSlots: [UInt64: [UInt64]] {
    var position = 0
    var result: [UInt64: [UInt64]] = [:]
    func u16(_ at: Int) -> UInt16 {
      UInt16(dispatch.bytes[at]) | UInt16(dispatch.bytes[at + 1]) << 8
    }
    func u64(_ at: Int) -> UInt64 {
      (0..<8).reduce(0) { $0 | UInt64(dispatch.bytes[at + $1]) << ($1 * 8) }
    }
    for _ in 0..<Int(dispatch.count) {
      guard dispatch.bytes.count - position >= 14 else { return [:] }
      let slot = u64(position)
      let candidates = Int(u16(position + 12))
      position += 14
      var fallback: UInt64?
      for _ in 0..<candidates {
        guard dispatch.bytes.count - position >= 10 else { return [:] }
        let entry = u64(position)
        let featureCount = Int(u16(position + 8))
        position += 10
        for _ in 0..<featureCount {
          guard dispatch.bytes.count - position >= 2 else { return [:] }
          let bytes = Int(u16(position))
          position += 2
          guard bytes != 0, dispatch.bytes.count - position >= bytes else { return [:] }
          position += bytes
        }
        if featureCount == 0 && fallback == nil { fallback = entry }
      }
      guard let fallback else { return [:] }
      result[fallback, default: []].append(slot)
    }
    guard position == dispatch.bytes.count else { return [:] }
    return result
  }

  var authenticated: LoaderRecordPayload
  var imports: LoaderRecordPayload
  var runtime: LoaderRecordPayload
  var dispatch: LoaderRecordPayload
  var tls: LoaderRecordPayload
  var gpu: LoaderRecordPayload
  var features: LoaderRecordPayload
  var dispatchFields: LoaderRecordPayload?

  static func parse(_ bytes: [UInt8], addressLimit: UInt64) -> InputLoaderRecordTables? {
    bytes.withUnsafeBytes { raw in
      guard let directory = inspectLoaderRecords(raw, addressLimit: addressLimit),
        directory[.relative].count == 0, directory[.relative].bytes.isEmpty
      else { return nil }
      func payload(_ kind: LoaderTableKind) -> LoaderRecordPayload {
        let table = directory[kind]
        return LoaderRecordPayload(bytes: Array(bytes[table.bytes]), count: table.count)
      }
      let fields = directory[.dispatchFields]
      return InputLoaderRecordTables(
        authenticated: payload(.authenticated), imports: payload(.imports),
        runtime: payload(.runtime), dispatch: payload(.dispatch), tls: payload(.tls),
        gpu: payload(.gpu), features: payload(.features),
        dispatchFields: fields.count == 0 ? nil : payload(.dispatchFields))
    }
  }
}

/// Emit the image's `.tirload` directory. Relative slots are the RELR
/// encoding of the input dynamic link's relative relocations. Non-relative
/// tables are byte-exact payloads of the validated input `.tirload`, apart
/// from a dispatch-field table generated from consumed source fixups when the
/// input carries none; without input they are empty apart from the required
/// zero GPU scalar. Version 2 is used exactly when dispatch-field records
/// exist.
func imageLoaderRecords(
  relativeSlots: [UInt64], input: InputLoaderRecordTables?,
  generatedDispatchFields: LoaderRecordPayload? = nil
) throws(KernelLinkError) -> [UInt8] {
  let words = packRelativeSlots(relativeSlots)
  var relative: [UInt8] = []
  for word in words { relative += le64(word) }
  let empty = LoaderRecordPayload(bytes: [], count: 0)
  var tables = [
    LoaderRecordPayload(bytes: relative, count: UInt32(words.count)),
    input?.authenticated ?? empty,
    input?.imports ?? empty,
    input?.runtime ?? empty,
    input?.dispatch ?? empty,
    input?.tls ?? empty,
    input?.gpu ?? LoaderRecordPayload(bytes: le32(0), count: 1),
    input?.features ?? empty,
  ]
  if let dispatchFields = input?.dispatchFields ?? generatedDispatchFields {
    tables.append(dispatchFields)
  }
  let tableCount = tables.count
  let header = 16 + 16 * tableCount
  let payloadBytes = tables.reduce(UInt64(0)) { $0 + UInt64($1.bytes.count) }
  let total64 = UInt64(header) + payloadBytes
  guard total64 <= UInt64(UInt32.max), total64 <= UInt64(Int.max) else {
    throw .relocation("loader record table too large")
  }
  let total = Int(total64)
  var out: [UInt8] = [0x54, 0x4c, 0x44, 0x31]
  out += le16(tableCount == 9 ? 2 : 1) + le16(UInt16(tableCount)) + le32(UInt32(total)) + le32(0)
  var start = UInt64(header)
  for table in tables {
    guard start <= UInt64(UInt32.max) else { throw .relocation("loader record table too large") }
    out += le32(UInt32(start)) + le32(UInt32(table.bytes.count)) + le32(table.count) + le32(0)
    start += UInt64(table.bytes.count)
  }
  out.reserveCapacity(total)
  for table in tables { out += table.bytes }
  return out
}

