import Foundation

public struct SeedError: Error, Sendable {
  public let message: String
  public init(_ message: String) { self.message = message }
}

/// One file carried on the seed image.
public struct SeedEntry: Sendable {
  public var name: String
  public var data: Data
  public init(name: String, data: Data) { self.name = name; self.data = data }
}

/// Builds a cloud-init NoCloud seed as a FAT12 superfloppy labelled
/// `volumeLabel` (`CIDATA` — what ds-identify probes for). Filenames ride as
/// VFAT long-name entries: `user-data`/`meta-data` are nine characters, past
/// an 8.3 short name, and Linux vfat surfaces the LFN instead.
///
/// Layout: boot sector · FAT1 · FAT2 · root directory (224 entries) · data
/// clusters. No partition table — cloud-localds produces the same shape.
public func makeNoCloudImage(
  volumeLabel: String = "CIDATA", files: [SeedEntry]
) throws -> Data {
  let label = shortLabel(volumeLabel)
  var used: Set<String> = [String(decoding: label, as: UTF8.self)]
  let entries = try files.map { file in (file, try shortName(file.name, used: &used)) }
  let lfnCount = entries.reduce(0) { $0 + lfnEntries(for: $1.0.name) }
  guard entries.count + lfnCount + 1 <= 224 else {
    throw SeedError("seed exceeds the 224-entry root directory")
  }

  // Smallest sectors-per-cluster keeping the volume in FAT12 range.
  var spc = 0, dataClusters = 0, fatSectors = 0
  for candidate in [1, 2, 4, 8, 16, 32, 64] {
    let clusters = entries.reduce(0) { $0 + clusterCount($1.0.data.count, bytesPerCluster: 512 * candidate) }
    guard clusters <= 4084 else { continue }
    let fat = ((clusters + 2) * 3 / 2 + 511) / 512
    spc = candidate
    dataClusters = clusters
    fatSectors = fat
    break
  }
  guard spc != 0 else { throw SeedError("seed exceeds the FAT12 capacity") }
  let totalSectors = 1 + 2 * fatSectors + 14 + dataClusters * spc
  guard totalSectors < 65536 else { throw SeedError("seed exceeds 32 MiB") }

  var image = Data(count: totalSectors * 512)
  image.withUnsafeMutableBytes { raw in
    let b = raw.baseAddress!.assumingMemoryBound(to: UInt8.self)
    // Boot sector + BPB + extended boot record.
    b[0] = 0xEB; b[1] = 0x3C; b[2] = 0x90
    for (i, c) in "MSDOS5.0".utf8.enumerated() { b[3 + i] = c }
    put16(b, 11, 512)
    b[13] = UInt8(spc)
    put16(b, 14, 1)
    b[16] = 2
    put16(b, 17, 224)
    put16(b, 19, totalSectors)
    b[21] = 0xF8
    put16(b, 22, fatSectors)
    put16(b, 24, 32)
    put16(b, 26, 2)
    put32(b, 28, 0)
    put32(b, 32, 0)
    b[36] = 0x80
    b[38] = 0x29
    put32(b, 39, 0x54435345)  // "TCSE"
    for i in 0..<11 { b[43 + i] = label[i] }
    for (i, c) in "FAT12   ".utf8.enumerated() { b[54 + i] = c }
    b[510] = 0x55; b[511] = 0xAA

    let fat1 = b + 512
    let fat2 = fat1 + fatSectors * 512
    let root = fat2 + fatSectors * 512
    let data = root + 14 * 512

    // FAT[0] = media | EOC marker → F8 FF FF.
    for fat in [fat1, fat2] { fat[0] = 0xF8; fat[1] = 0xFF; fat[2] = 0xFF }

    var slot = 0
    func putDir(_ bytes: [UInt8]) {
      for i in 0..<32 { root[slot * 32 + i] = bytes[i] }
      slot += 1
    }
    // Volume label entry.
    var labelEntry = [UInt8](repeating: 0, count: 32)
    for i in 0..<11 { labelEntry[i] = label[i] }
    labelEntry[11] = 0x08
    putDir(labelEntry)

    var nextCluster = 2
    for (file, short) in entries {
      for entry in lfnDirectoryEntries(name: file.name, short: short) { putDir(entry) }
      let clusters = clusterCount(file.data.count, bytesPerCluster: 512 * spc)
      var short32 = [UInt8](repeating: 0, count: 32)
      for i in 0..<11 { short32[i] = short[i] }
      short32[11] = 0x20
      short32[22] = 0x21  // 1980-01-01 — a fixed, valid date
      put16(&short32, 26, clusters > 0 ? nextCluster : 0)
      put32(&short32, 28, file.data.count)
      putDir(short32)

      // Chain the file's clusters in both FATs and copy its bytes.
      for c in 0..<clusters {
        let cluster = nextCluster + c
        let value = c == clusters - 1 ? 0xFFF : cluster + 1
        for fat in [fat1, fat2] { setFat12(fat, cluster, value) }
      }
      if clusters > 0 {
        file.data.copyBytes(to: data + (nextCluster - 2) * spc * 512, count: file.data.count)
      }
      nextCluster += clusters
    }
  }
  return image
}

/// The 11-byte volume label: uppercased, space-padded, legal short-name
/// characters only.
private func shortLabel(_ label: String) -> [UInt8] {
  var out = [UInt8](repeating: 0x20, count: 11)
  for (i, c) in label.uppercased().utf8.prefix(11).enumerated() { out[i] = c }
  return out
}

private func legalShort(_ c: UInt8) -> Bool {
  switch c {
  case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "0")...UInt8(ascii: "9"),
       UInt8(ascii: "-"), UInt8(ascii: "_"), UInt8(ascii: "~"), UInt8(ascii: "!"),
       UInt8(ascii: "#"), UInt8(ascii: "$"), UInt8(ascii: "%"), UInt8(ascii: "&"),
       UInt8(ascii: "'"), UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "@"),
       UInt8(ascii: "^"), UInt8(ascii: "`"), UInt8(ascii: "{"), UInt8(ascii: "}"):
    return true
  default: return false
  }
}

/// An 8.3 short name for `name` — uppercased, illegal characters folded to
/// `_`, stems over eight characters cut to `STEM~n`. `used` dedupes.
private func shortName(_ name: String, used: inout Set<String>) throws -> [UInt8] {
  guard !name.isEmpty, !name.hasPrefix("."), name != "." && name != ".." else {
    throw SeedError("illegal seed filename '\(name)'")
  }
  let dot = name.lastIndex(of: ".")
  let base = dot.map { String(name[..<$0]) } ?? name
  let ext = dot.map { String(name[name.index(after: $0)...]) } ?? ""
  func clean(_ s: String) -> [UInt8] {
    s.uppercased().utf8.map { legalShort($0) ? $0 : UInt8(ascii: "_") }
  }
  let b = clean(base), e = clean(ext)
  guard !b.isEmpty else { throw SeedError("illegal seed filename '\(name)'") }

  for n in 1...999 {
    var stem = b
    if stem.count > 8 || n > 1 {
      let suffix = "~\(n)".utf8
      stem = Array(stem.prefix(max(1, 8 - suffix.count))) + suffix
    }
    var short = [UInt8](repeating: 0x20, count: 11)
    for i in 0..<stem.count { short[i] = stem[i] }
    for i in 0..<min(e.count, 3) { short[8 + i] = e[i] }
    let key = String(decoding: short, as: UTF8.self)
    if !used.contains(key) { used.insert(key); return short }
  }
  throw SeedError("cannot uniquify seed filename '\(name)'")
}

/// LFN entries needed for `name` — the short entry gets one 13-char slot per
/// LFN record preceding it.
private func lfnEntries(for name: String) -> Int {
  max(1, (name.utf16.count + 12) / 13)
}

/// The VFAT long-name records for `name`, in directory order (last part
/// first, flagged 0x40), each checksummed against the file's short name.
private func lfnDirectoryEntries(name: String, short: [UInt8]) -> [[UInt8]] {
  var units = name.utf16.map { $0 }
  let count = max(1, (units.count + 12) / 13)
  let named = units.count
  while units.count < count * 13 { units.append(0xFFFF) }
  // Room in the final record → a NUL terminator ahead of the 0xFFFF fill.
  if named % 13 != 0 { units[named] = 0x0000 }
  var checksum = 0
  for c in short {
    checksum = (((checksum & 1) << 7) + (checksum >> 1) + Int(c)) & 0xFF
  }
  var out: [[UInt8]] = []
  for n in (1...count).reversed() {
    var e = [UInt8](repeating: 0xFF, count: 32)
    e[0] = UInt8(n) | (n == count ? 0x40 : 0)
    e[11] = 0x0F
    e[13] = UInt8(checksum & 0xFF)
    put16(&e, 26, 0)
    let chars = Array(units[((n - 1) * 13)...][..<13])
    for (i, u) in chars.enumerated() {
      let off = i < 5 ? 1 + i * 2 : i < 11 ? 14 + (i - 5) * 2 : 28 + (i - 11) * 2
      e[off] = UInt8(u & 0xFF)
      e[off + 1] = UInt8(u >> 8)
    }
    out.append(e)
  }
  return out
}

private func clusterCount(_ bytes: Int, bytesPerCluster: Int) -> Int {
  bytes == 0 ? 0 : (bytes + bytesPerCluster - 1) / bytesPerCluster
}

private func put16(_ b: UnsafeMutablePointer<UInt8>, _ o: Int, _ v: Int) {
  b[o] = UInt8(v & 0xFF); b[o + 1] = UInt8((v >> 8) & 0xFF)
}
private func put32(_ b: UnsafeMutablePointer<UInt8>, _ o: Int, _ v: Int) {
  for i in 0..<4 { b[o + i] = UInt8((v >> (i * 8)) & 0xFF) }
}
private func put16(_ a: inout [UInt8], _ o: Int, _ v: Int) {
  a[o] = UInt8(v & 0xFF); a[o + 1] = UInt8((v >> 8) & 0xFF)
}
private func put32(_ a: inout [UInt8], _ o: Int, _ v: Int) {
  for i in 0..<4 { a[o + i] = UInt8((v >> (i * 8)) & 0xFF) }
}

private func setFat12(_ fat: UnsafeMutablePointer<UInt8>, _ cluster: Int, _ value: Int) {
  let o = cluster * 3 / 2
  if cluster % 2 == 0 {
    fat[o] = UInt8(value & 0xFF)
    fat[o + 1] = (fat[o + 1] & 0xF0) | UInt8((value >> 8) & 0x0F)
  } else {
    fat[o] = (fat[o] & 0x0F) | UInt8((value & 0x0F) << 4)
    fat[o + 1] = UInt8((value >> 4) & 0xFF)
  }
}
