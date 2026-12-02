import Foundation

/// Directory identity that survives case-insensitive filesystems (where
/// `SDKs` and `sdks` are one directory) and differing URL spellings.
enum Directories {
  /// Whether `a` and `b` name the same directory on disk. A nonexistent
  /// directory is not the same as any other.
  static func same(_ a: URL, _ b: URL) -> Bool {
    if a.standardizedFileURL.path == b.standardizedFileURL.path { return true }
    do {
      let first = try FileManager.default.attributesOfItem(atPath: a.path)
      let second = try FileManager.default.attributesOfItem(atPath: b.path)
      guard let device1 = first[.systemNumber] as? NSNumber,
            let device2 = second[.systemNumber] as? NSNumber,
            let inode1 = first[.systemFileNumber] as? NSNumber,
            let inode2 = second[.systemFileNumber] as? NSNumber
      else { return false }
      return device1 == device2 && inode1 == inode2
    } catch {
      return false
    }
  }
}
