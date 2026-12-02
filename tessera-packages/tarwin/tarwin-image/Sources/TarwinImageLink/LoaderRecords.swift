import TarwinLoader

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
/// input directory passes the consumer's structural reader.
struct InputLoaderRecordTables {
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
/// tables are byte-exact payloads of the validated input `.tirload`; without
/// that input they are empty apart from the required zero GPU scalar. Version
/// 2 is used exactly when dispatch-field records exist.
func imageLoaderRecords(
  relativeSlots: [UInt64], input: InputLoaderRecordTables?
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
  if let dispatchFields = input?.dispatchFields {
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

