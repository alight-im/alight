import Foundation
import TarwinReadOnlyFS
import TarwinUpdate

// The files a release publishes from and into: a system volume image as
// sector media, a directory as the sink of a publication, and a raw FAT
// volume image or device as writable volume media.

/// A TRFS volume image in a file, read only. Sectors are read through a
/// window of the file, so publishing reads an image front to back in large
/// pieces and holds none of it.
public final class VolumeImageFile: TarwinUpdate.SectorMedia {
  public let blocks: UInt64
  private let file: FileHandle
  private var window: Data = Data()
  private var windowStart: UInt64 = 0
  private let windowSectors: UInt64 = 256

  /// Nil when the file cannot be opened or is not a whole number of sectors.
  public init?(path: String) {
    guard let file = FileHandle(forReadingAtPath: path),
      let size = try? file.seekToEnd(), size % UInt64(systemSectorBytes) == 0
    else { return nil }
    self.file = file
    blocks = size / UInt64(systemSectorBytes)
  }

  deinit { try? file.close() }

  public func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, into.count == systemSectorBytes else { return false }
    let held = UInt64(window.count / systemSectorBytes)
    if block < windowStart || block >= windowStart + held {
      let count = min(windowSectors, blocks - block)
      do {
        try file.seek(toOffset: block * UInt64(systemSectorBytes))
        guard let data = try file.read(upToCount: Int(count) * systemSectorBytes),
          data.count == Int(count) * systemSectorBytes
        else { return false }
        window = data
        windowStart = block
      } catch { return false }
    }
    let start = Int(block - windowStart) * systemSectorBytes
    window.withUnsafeBytes { bytes in
      into.copyMemory(
        from: UnsafeRawBufferPointer(rebasing: bytes[start..<(start + systemSectorBytes)]))
    }
    return true
  }

  /// An image a release publishes from is never written.
  public func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool { false }
  public func flush() -> Bool { false }
}

/// A raw FAT volume image or device in a file, writable. Reads and writes
/// are exact positional ranges of the file; the file itself supplies no
/// partition or volume-format interpretation. One lock orders every use of
/// the handle's file position, so sharing the medium cannot interleave a
/// seek with another operation.
public final class MutableVolumeImageFile: MutableVolumeMedia {
  public let byteCount: UInt64
  private let file: FileHandle
  private let lock = NSLock()

  /// Nil when the file cannot be opened for update or its end cannot be
  /// found. The file is never created, truncated or formatted here: release
  /// tooling chooses the existing recovery or removable volume it writes.
  public init?(path: String) {
    guard let file = FileHandle(forUpdatingAtPath: path),
      let size = try? file.seekToEnd()
    else { return nil }
    self.file = file
    byteCount = size
  }

  deinit { try? file.close() }

  public func read(at: UInt64, count: Int) -> [UInt8]? {
    guard count >= 0, at <= byteCount, UInt64(count) <= byteCount - at else { return nil }
    if count == 0 { return [] }
    lock.lock()
    defer { lock.unlock() }
    do {
      try file.seek(toOffset: at)
      guard let data = try file.read(upToCount: count), data.count == count else { return nil }
      return [UInt8](data)
    } catch { return nil }
  }

  public func write(at: UInt64, bytes: [UInt8]) -> Bool {
    guard at <= byteCount, UInt64(bytes.count) <= byteCount - at else { return false }
    if bytes.isEmpty { return true }
    lock.lock()
    defer { lock.unlock() }
    do {
      try file.seek(toOffset: at)
      try file.write(contentsOf: Data(bytes))
      return true
    } catch { return false }
  }

  public func flush() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    do {
      try file.synchronize()
      return true
    } catch { return false }
  }
}

/// A directory as the sink of a publication. An object is written beside its
/// name and takes the name when it is whole, so a server that serves the
/// directory never serves part of an object, and publishing a train again
/// replaces each object in one step.
public struct TrainDirectory: TrainPublishSink {
  let directory: URL
  private var open: (file: FileHandle, partial: URL, final: URL)? = nil

  public init(path: String) { directory = URL(fileURLWithPath: path, isDirectory: true) }

  private func location(_ path: String) -> URL? {
    // Object names are the publisher's: plain components, never a way out
    // of the directory.
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
      return nil
    }
    var url = directory
    for part in parts { url.appendPathComponent(String(part)) }
    return url
  }

  public mutating func abandon() {
    guard let current = open else { return }
    try? current.file.close()
    try? FileManager.default.removeItem(at: current.partial)
    open = nil
  }

  public mutating func withdrawTrain() -> Bool {
    abandon()
    let manager = FileManager.default
    for name in ["TRAIN-A.MAN", "TRAIN-B.MAN"] {
      guard let file = location(name) else { return false }
      if manager.fileExists(atPath: file.path) {
        do { try manager.removeItem(at: file) } catch { return false }
      }
    }
    var isDirectory = ObjCBool(false)
    guard manager.fileExists(atPath: directory.path, isDirectory: &isDirectory) else { return true }
    guard isDirectory.boolValue,
      let names = try? manager.contentsOfDirectory(atPath: directory.path)
    else { return false }
    for name in names where isTrainEditionDirectoryName(name) {
      guard let edition = location(name) else { return false }
      var directoryEntry = ObjCBool(false)
      guard manager.fileExists(atPath: edition.path, isDirectory: &directoryEntry),
        directoryEntry.boolValue
      else { continue }
      do { try manager.removeItem(at: edition) } catch { return false }
    }
    return true
  }

  public mutating func begin(_ path: String) -> Bool {
    abandon()
    guard let final = location(path) else { return false }
    let partial = final.appendingPathExtension("partial")
    do {
      try FileManager.default.createDirectory(
        at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
      guard FileManager.default.createFile(atPath: partial.path, contents: nil) else { return false }
      open = (try FileHandle(forWritingTo: partial), partial, final)
      return true
    } catch { return false }
  }

  public mutating func append(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard let current = open else { return false }
    do {
      try current.file.write(contentsOf: Data(bytes))
      return true
    } catch {
      abandon()
      return false
    }
  }

  public mutating func end() -> Bool {
    guard let current = open else { return false }
    do {
      try current.file.synchronize()
      try current.file.close()
      open = nil
      return rename(current.partial.path, current.final.path) == 0
    } catch {
      abandon()
      return false
    }
  }

  public mutating func alias(_ path: String, of existing: String) -> Bool {
    guard let final = location(path), let source = location(existing) else { return false }
    let partial = final.appendingPathExtension("partial")
    try? FileManager.default.removeItem(at: partial)
    do {
      // The same bytes under a second name; a copy where the file system
      // has no links.
      do { try FileManager.default.linkItem(at: source, to: partial) } catch {
        try FileManager.default.copyItem(at: source, to: partial)
      }
      return rename(partial.path, final.path) == 0
    } catch { return false }
  }
}

/// Whether `name` is exactly one edition directory's name: `FROM-` and the
/// root as 64 lowercase hexadecimal digits. Other entries of a publication
/// directory are not the publisher's to remove.
func isTrainEditionDirectoryName(_ name: String) -> Bool {
  isTrainEditionDirectoryName(Array(name.utf8))
}

/// Whether `bytes` are exactly one edition directory name.
func isTrainEditionDirectoryName(_ bytes: [UInt8]) -> Bool {
  guard bytes.count == 5 + 64, bytes.starts(with: Array("FROM-".utf8)) else { return false }
  for byte in bytes[5...] {
    guard (byte >= 0x30 && byte <= 0x39) || (byte >= 0x61 && byte <= 0x66) else { return false }
  }
  return true
}
