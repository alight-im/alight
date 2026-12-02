import TRFS
import TarwinReadOnlyFS

/// A block device in memory. Reads of blocks the script marked unreadable
/// fail, as a dying disk's would.
final class FuzzDisk: TrfsMedia {
  var storage: [UInt8]
  var unreadable: Set<UInt64> = []
  let blocks: UInt64
  init(_ storage: [UInt8]) {
    self.storage = storage
    blocks = UInt64(storage.count / 4096)
  }
  func read(_ block: UInt64, into destination: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, destination.count == 4096, !unreadable.contains(block) else { return false }
    storage.withUnsafeBytes {
      destination.copyMemory(from: .init(rebasing: $0[Int(block) * 4096..<Int(block + 1) * 4096]))
    }
    return true
  }
  func write(_ block: UInt64, from source: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, source.count == 4096 else { return false }
    storage.replaceSubrange(Int(block) * 4096..<Int(block + 1) * 4096, with: source)
    return true
  }
  func flush() -> Bool { true }
}

/// An immutable image with a sparse overlay, so a script can tamper with a
/// megabyte-sized volume without copying it for every execution.
struct PatchedImage: VolumeMedia {
  let base: [UInt8]
  var overlay: [Int: UInt8] = [:]
  var byteCount: UInt64 { UInt64(base.count) }
  func read(at: UInt64, count: Int) -> [UInt8]? {
    guard count >= 0, at <= byteCount, UInt64(count) <= byteCount - at else { return nil }
    let start = Int(at)
    var out = Array(base[start..<start + count])
    if overlay.count < count {
      for (offset, value) in overlay where offset >= start && offset < start + count {
        out[offset - start] = value
      }
    } else {
      for index in 0..<count { if let value = overlay[start + index] { out[index] = value } }
    }
    return out
  }
}

struct PlainImage: VolumeMedia {
  let data: [UInt8]
  var byteCount: UInt64 { UInt64(data.count) }
  func read(at: UInt64, count: Int) -> [UInt8]? {
    guard count >= 0, at <= byteCount, UInt64(count) <= byteCount - at else { return nil }
    return Array(data[Int(at)..<Int(at) + count])
  }
}

func octalField(_ value: Int, digits: Int) -> [UInt8] {
  let text = String(value, radix: 8)
  return Array(String(repeating: "0", count: max(0, digits - text.count)).utf8) + Array(text.utf8)
}
func writeTarChecksum(_ b: inout [UInt8], at header: Int) {
  for index in 148..<156 { b[header + index] = 32 }
  let sum = b[header..<header + 512].reduce(0) { $0 + Int($1) }
  b.replaceSubrange(header + 148..<header + 154, with: octalField(sum, digits: 6))
  b[header + 154] = 0
}
func tarRecord(_ name: String, type: UInt8 = 48, data: [UInt8] = [], target: [UInt8] = []) -> [UInt8] {
  var b = [UInt8](repeating: 0, count: 512)
  b.replaceSubrange(0..<name.utf8.count, with: name.utf8)
  b.replaceSubrange(124..<135, with: octalField(data.count, digits: 11))
  b[156] = type
  b.replaceSubrange(157..<157 + target.count, with: target)
  b.replaceSubrange(257..<265, with: [117, 115, 116, 97, 114, 0, 48, 48])
  writeTarChecksum(&b, at: 0)
  return b + data + [UInt8](repeating: 0, count: (512 - data.count % 512) % 512)
}

/// A FAT16 volume holding one fragmented file, built from the published
/// on-disk layout (boot sector, two table copies, fixed root, data area).
func fat16Image() -> [UInt8] {
  let root = 35 * 512
  let first = 36 * 512
  var b = [UInt8](repeating: 0, count: 4200 * 512)
  func put(_ at: Int, _ value: Int) {
    b[at] = UInt8(truncatingIfNeeded: value)
    b[at + 1] = UInt8(truncatingIfNeeded: value >> 8)
  }
  b[510] = 0x55
  b[511] = 0xaa
  put(11, 512)
  b[13] = 1
  put(14, 1)
  b[16] = 2
  put(17, 16)
  put(19, 4200)
  b[21] = 0xf8
  put(22, 17)
  for table in [512, 18 * 512] {
    put(table, 0xfff8)
    put(table + 2, 0xffff)
    put(table + 4, 4)
    put(table + 6, 0xffff)
    put(table + 8, 0xfff8)
  }
  b.replaceSubrange(root..<root + 11, with: "README  TXT".utf8)
  b[root + 11] = 32
  put(root + 26, 2)
  put(root + 28, 518)
  b.replaceSubrange(root + 32..<root + 43, with: "SUB        ".utf8)
  b[root + 32 + 11] = 16
  put(root + 32 + 26, 3)
  b[first + 511] = 44
  b.replaceSubrange(first + 1024..<first + 1030, with: [1, 2, 3, 4, 5, 6])
  return b
}
