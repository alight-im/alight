import Foundation
import TarwinExFAT
import TarwinFsWire
import TarwinReadOnlyFS
import XCTest

typealias ExFatMount = WritableMount<ExFatFileSystem<ImageMedia>>
extension WritableMount where V == ExFatFileSystem<ImageMedia> {
  convenience init(exfat image: String, readOnly: Bool = false) throws {
    try self.init(image: image, stage: 1 << 20) { try ExFatFileSystem($0, readOnly: readOnly) }
  }
}

/// exfatprogs, which did not come from this code: its `mkfs.exfat` makes
/// the volumes and its `fsck.exfat` judges what we wrote to them.
struct ExFatTools {
  let tools: FatTools
  init() throws {
    tools = try FatTools(["mkfs.exfat", "fsck.exfat"], package: "exfatprogs")
  }
  func remove() { tools.remove() }
  func path(_ name: String) -> String { tools.path(name) }

  /// A fresh volume of `bytes` with the given cluster size.
  func format(_ name: String, cluster: String, bytes: Int) throws -> String {
    let image = tools.path(name)
    try? FileManager.default.removeItem(atPath: image)
    guard FileManager.default.createFile(atPath: image, contents: nil),
      let handle = FileHandle(forWritingAtPath: image)
    else { throw XCTSkip("no room for an image") }
    try handle.truncate(atOffset: UInt64(bytes))
    try handle.close()
    let (status, out) = try tools.run("mkfs.exfat", ["-c", cluster, image])
    guard status == 0 else {
      throw XCTSkip("mkfs.exfat failed: \(String(decoding: out, as: UTF8.self))")
    }
    return image
  }
  /// Whether exfatprogs finds the volume consistent, and what it said.
  func check(_ image: String) throws -> (clean: Bool, report: String) {
    let (status, out) = try tools.run("fsck.exfat", ["-n", image])
    return (status == 0, String(decoding: out, as: UTF8.self))
  }
  func repair(_ image: String) throws -> (status: Int32, report: String) {
    let (status, out) = try tools.run("fsck.exfat", ["-y", image])
    return (status, String(decoding: out, as: UTF8.self))
  }
}

/// A whole image in memory for the eager reader.
struct ImageBytes: VolumeMedia {
  let bytes: [UInt8]
  init(path: String) throws { bytes = Array(try Data(contentsOf: URL(fileURLWithPath: path))) }
  var byteCount: UInt64 { UInt64(bytes.count) }
  func read(at: UInt64, count: Int) -> [UInt8]? {
    guard at <= UInt64(bytes.count), count <= bytes.count - Int(at) else { return nil }
    return Array(bytes[Int(at)..<(Int(at) + count)])
  }
}

/// The tree of a volume as `ExFatVolume` reads it: the reader that takes
/// the whole volume at once and refuses any it finds inconsistent, written
/// separately from the writable file system. Directories map to nil.
func exfatTree(_ image: String) throws -> [String: [UInt8]?] {
  let volume = try ExFatVolume(ImageBytes(path: image))
  var found: [String: [UInt8]?] = [:]
  func visit(_ directory: UInt64, _ prefix: String) throws {
    var index: UInt64 = 0
    while let node = try volume.entry(parent: directory, index: index) {
      index += 1
      let path = prefix + node.name
      if node.directory {
        found[path] = .some(nil)
        try visit(node.id, path + "/")
      } else {
        var bytes: [UInt8] = []
        while bytes.count < node.size {
          bytes += try volume.bytes(
            node: node.id, offset: UInt64(bytes.count), count: min(1 << 20, node.size - bytes.count))
        }
        found[path] = bytes
      }
    }
  }
  try visit(volume.root, "")
  return found
}

/// The tree as the writable file system reads it.
func exfatTree<M: MutableVolumeMedia>(_ fs: ExFatFileSystem<M>) throws -> [String: [UInt8]?] {
  var found: [String: [UInt8]?] = [:]
  func visit(_ directory: UInt64, _ prefix: String) throws {
    var index: UInt64 = 0
    while let entry = try fs.entry(parent: directory, index: index) {
      index += 1
      let path = prefix + String(decoding: entry.name, as: UTF8.self)
      if entry.type == .directory {
        found[path] = .some(nil)
        try visit(entry.id, path + "/")
      } else {
        var bytes: [UInt8] = []
        while UInt64(bytes.count) < entry.size {
          bytes += try fs.read(entry.id, offset: UInt64(bytes.count), count: 1 << 20)
        }
        found[path] = bytes
      }
    }
  }
  try visit(1, "")
  return found
}
