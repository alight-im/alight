import FuzzCore
import TarwinLoader

/// A minimal image the Tessera ELF profile (Tarwin section 7.1) accepts: one
/// read-execute PT_LOAD holding the entry, one PT_NOTE after the last loaded
/// file page with the Tessera notes, and a section table naming `.tirload`.
func profileImage(machine: UInt16, finalizer: Bool, sections: Bool) -> [UInt8] {
  let page = Int(imagePage(machine))
  var w = FuzzWriter(count: max(1024, page + 512))
  w.put(0x464c_457f, at: 0, width: 4)
  w.bytes[4] = 2
  w.bytes[5] = 1
  w.bytes[6] = 1
  w.put(3, at: 16, width: 2)
  w.put(UInt64(machine), at: 18, width: 2)
  w.put(1, at: 20, width: 4)
  w.put(0x4100, at: 24, width: 8)
  w.put(64, at: 32, width: 8)
  w.put(64, at: 52, width: 2)
  w.put(56, at: 54, width: 2)
  w.put(2, at: 56, width: 2)
  w.put(1, at: 64, width: 4)
  w.put(5, at: 68, width: 4)
  w.put(0x4000, at: 80, width: 8)
  w.put(0x120, at: 96, width: 8)
  w.put(0x200, at: 104, width: 8)
  w.put(UInt64(page), at: 112, width: 8)
  w.put(4, at: 120, width: 4)
  w.put(UInt64(page), at: 128, width: 8)
  var pos = page
  for kind in 1...7 where kind != 6 || finalizer {
    let n = kind == 1 ? 32 : 1
    w.put(8, at: pos, width: 4)
    w.put(UInt64(n), at: pos + 4, width: 4)
    w.put(UInt64(kind), at: pos + 8, width: 4)
    for (i, byte) in "Tessera\0".utf8.enumerated() { w.bytes[pos + 12 + i] = byte }
    pos += 20 + ((n + 3) & ~3)
  }
  w.put(UInt64(pos - page), at: 152, width: 8)
  w.bytes.removeSubrange(pos...)
  guard sections, page == 4096 else { return w.bytes }
  // Section table in the file gap between the program headers and the notes.
  w.put(1024, at: 40, width: 8)
  w.put(64, at: 58, width: 2)
  w.put(4, at: 60, width: 2)
  w.put(1, at: 62, width: 2)
  let names = Array("\0.shstrtab\0.tirload\0.tirdeps\0".utf8)
  for (i, byte) in names.enumerated() { w.bytes[1344 + i] = byte }
  w.put(1, at: 1088, width: 4)
  w.put(3, at: 1092, width: 4)
  w.put(1344, at: 1112, width: 8)
  w.put(UInt64(names.count), at: 1120, width: 8)
  w.put(11, at: 1152, width: 4)
  w.put(1, at: 1156, width: 4)
  w.put(1440, at: 1176, width: 8)
  w.put(24, at: 1184, width: 8)
  w.put(20, at: 1216, width: 4)
  w.put(1, at: 1220, width: 4)
  w.put(1520, at: 1240, width: 8)
  w.put(1, at: 1248, width: 8)
  return w.bytes
}

/// A well-formed version-1 loader-record section (Tarwin section 7.3) with
/// one populated record in each of the eight tables.
func loaderRecordSection() -> [UInt8] {
  func le(_ value: UInt64, _ n: Int) -> [UInt8] {
    (0..<n).map { UInt8(truncatingIfNeeded: value >> UInt64($0 * 8)) }
  }
  func text(_ bytes: [UInt8]) -> [UInt8] { le(UInt64(bytes.count), 2) + bytes }
  let slot = le(8, 8)
  let tag = le(0x1234_5678, 4)
  let name = text([0x41, 0xc3, 0xa9])
  let uuid = [UInt8](repeating: 1, count: 16)
  let candidate = le(32, 8) + le(2, 2) + text([0x61]) + text([0x62])
  let fallback = le(64, 8) + le(0, 2)
  let tables: [[UInt8]] = [
    slot + le(3, 8), slot + tag, slot + [0, 0] + uuid + tag + name + name,
    slot + le(0x0010, 2), slot + tag + le(2, 2) + candidate + fallback,
    slot + le(128, 8), le(0, 4), le(15, 8) + name,
  ]
  let counts: [UInt64] = [2, 1, 1, 1, 1, 1, 1, 1]
  var pos = 16 + 16 * tables.count
  let total = pos + tables.reduce(0) { $0 + $1.count }
  var b: [UInt8] = [84, 76, 68, 49, 1, 0, UInt8(tables.count), 0]
  b += le(UInt64(total), 4) + [0, 0, 0, 0]
  for (i, table) in tables.enumerated() {
    b += le(UInt64(pos), 4) + le(UInt64(table.count), 4) + le(counts[i], 4) + [0, 0, 0, 0]
    pos += table.count
  }
  for table in tables { b += table }
  return b
}

/// DER TLV with a minimal length, used to build structured seeds.
func der(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
  var out = [tag]
  if content.count < 128 {
    out.append(UInt8(content.count))
  } else if content.count < 256 {
    out += [0x81, UInt8(content.count)]
  } else {
    out += [0x82, UInt8(content.count >> 8), UInt8(content.count & 0xff)]
  }
  return out + content
}

/// A certificate-shaped DER tree (RFC 5280 field order). It need not verify:
/// it puts the mutator inside the structure the certificate parser walks.
func certificateShapedDER() -> [UInt8] {
  let algorithm = der(0x30, der(0x06, [0x2b, 0x65, 0x70]))
  let name = der(0x30, der(0x31, der(0x30, der(0x06, [0x55, 0x04, 0x03]) + der(0x0c, Array("T".utf8)))))
  let validity = der(0x30, der(0x17, Array("250101000000Z".utf8)) + der(0x17, Array("350101000000Z".utf8)))
  let key = der(0x30, algorithm + der(0x03, [0] + [UInt8](repeating: 7, count: 32)))
  let tbs = der(
    0x30,
    der(0xa0, der(0x02, [2])) + der(0x02, [1]) + algorithm + name + validity + name + key)
  return der(0x30, tbs + algorithm + der(0x03, [0] + [UInt8](repeating: 9, count: 64)))
}
