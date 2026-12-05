#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Bionic)
  import Bionic
#endif
import Foundation
import TarwinReadOnlyFS
import TarwinUpdate

/// Flush one hosted file or directory as far toward persistent media as the
/// platform orders it. macOS's power-cut barrier is `F_FULLFSYNC`; where a
/// volume cannot perform it, `fsync` is still the strongest operation the
/// platform exposes, as it is on the other hosted platforms.
private func synchronizeHostedFileDescriptor(_ descriptor: Int32) -> Bool {
  #if canImport(Darwin)
    if fcntl(descriptor, F_FULLFSYNC) == 0 { return true }
  #endif
  return fsync(descriptor) == 0
}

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
/// seek with another operation. The file or device itself is locked
/// exclusively for the medium's life: two release tools writing one volume
/// image would interleave whole-file-system updates whose order each tool
/// reasons about alone.
public final class MutableVolumeImageFile: MutableVolumeMedia {
  public let byteCount: UInt64
  private let file: FileHandle
  private let lock = NSLock()

  /// Nil when the file cannot be opened for update, its end cannot be
  /// found, or another hosted user already holds it. The file is never
  /// created, truncated or formatted here: release tooling chooses the
  /// existing recovery or removable volume it writes. The exclusion is
  /// nonblocking rather than a wait, because a contested volume is a release
  /// operator's conflict to resolve, not work this tool may interleave with.
  public init?(path: String) {
    guard let file = FileHandle(forUpdatingAtPath: path) else { return nil }
    guard flock(file.fileDescriptor, LOCK_EX | LOCK_NB) == 0 else {
      try? file.close()
      return nil
    }
    guard let size = try? file.seekToEnd() else {
      _ = flock(file.fileDescriptor, LOCK_UN)
      try? file.close()
      return nil
    }
    self.file = file
    byteCount = size
  }

  deinit {
    _ = flock(file.fileDescriptor, LOCK_UN)
    try? file.close()
  }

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
    return synchronizeHostedFileDescriptor(file.fileDescriptor)
  }
}

/// The hosted mutual exclusion of one publication directory. The lock is an
/// advisory lock of the directory itself, so it adds no object a server of the
/// directory could mistake for train content. Opening it creates the directory
/// when the first publication has not made it yet. A platform or volume that
/// cannot take the lock, or a directory another publisher holds, admits no
/// publication operation: without mutual exclusion two publishers can interleave
/// withdrawals and replacement renames into a train neither one wrote.
private final class TrainPublicationLock {
  private let descriptor: Int32

  init?(directory: URL) {
    do {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    } catch { return nil }
    let opened = directory.withUnsafeFileSystemRepresentation { name -> Int32 in
      guard let name else { return -1 }
      return open(name, O_RDONLY | O_CLOEXEC)
    }
    guard opened >= 0 else { return nil }
    guard flock(opened, LOCK_EX | LOCK_NB) == 0 else {
      _ = close(opened)
      return nil
    }
    descriptor = opened
  }

  deinit { _ = close(descriptor) }
}

/// A directory as the sink of a publication. An object is written beside its
/// name and takes the name when it is whole, so a server that serves the
/// directory never serves part of an object, and publishing a train again
/// replaces each object in one step. The replacement is durable in the same
/// order: object bytes first, then the rename and every directory entry that
/// leads to it. Withdrawal of the previous train is durable before it answers,
/// so a power cut cannot resurrect a signed stale edition beside replacement
/// boot sets. A partial object left by an interrupted publication is unlinked
/// before streaming starts, never overwritten in place where a short new object
/// could inherit trailing bytes of the interrupted one. One directory has one
/// publisher at a time: the sink holds an advisory lock of the publication
/// directory for its life and refuses every operation when another hosted
/// publisher holds it.
public struct TrainDirectory: TrainPublishSink {
  let directory: URL
  private let objectSynchronizer: (URL) -> Bool
  private let publicationLock: TrainPublicationLock?
  private var currentObject: (file: FileHandle, partial: URL, final: URL)? = nil

  public init(path: String) {
    self.init(path: path, objectSynchronizer: Self.synchronizeFileSystemObject)
  }

  /// The synchronizer is the durability barrier of production; tests use this
  /// seam to prove operation ordering without power-cycling the host.
  init(path: String, objectSynchronizer: @escaping (URL) -> Bool) {
    directory = URL(fileURLWithPath: path, isDirectory: true)
    self.objectSynchronizer = objectSynchronizer
    publicationLock = TrainPublicationLock(directory: self.directory)
  }

  private var exclusivelyHeld: Bool { publicationLock != nil }

  /// Remove a file or symbolic link without following it. Publication
  /// temporary names are never directories; unlike `removeItem`, `unlink`
  /// cannot recursively remove one if damage or interference put one there.
  @discardableResult
  private func unlinkObject(at url: URL) -> Bool {
    url.withUnsafeFileSystemRepresentation { name in
      guard let name else { return false }
      return unlink(name) == 0
    }
  }

  /// Synchronize one file-system object already present at `url`. Directories
  /// use the same call as files: after a rename or unlink this is what makes
  /// the directory entry itself durable, not only the bytes it names.
  private static func synchronizeFileSystemObject(_ url: URL) -> Bool {
    url.withUnsafeFileSystemRepresentation { name in
      guard let name else { return false }
      let descriptor = open(name, O_RDONLY)
      guard descriptor >= 0 else { return false }
      defer { _ = close(descriptor) }
      return synchronizeHostedFileDescriptor(descriptor)
    }
  }

  private func synchronizeObject(at url: URL) -> Bool {
    objectSynchronizer(url)
  }

  /// Synchronize the directory holding `file` and then every ancestor. A
  /// rename inside a newly made edition directory is durable only when that
  /// directory's own entry is durable as well, and the publication root can
  /// itself be one of the directories `begin` made. Ancestors that already
  /// existed are clean after the first synchronization, so this is a constant
  /// path-depth cost rather than one that grows with the publication.
  private func synchronizePublicationDirectories(at directory: URL) -> Bool {
    var current = directory.standardizedFileURL
    while true {
      guard synchronizeObject(at: current) else { return false }
      let parent = current.deletingLastPathComponent().standardizedFileURL
      guard parent.path != current.path else { return true }
      current = parent
    }
  }

  private func synchronizePublicationDirectories(for file: URL) -> Bool {
    synchronizePublicationDirectories(at: file.deletingLastPathComponent())
  }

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
    guard let current = currentObject else { return }
    try? current.file.close()
    unlinkObject(at: current.partial)
    currentObject = nil
  }

  public mutating func withdrawTrain() -> Bool {
    abandon()
    guard exclusivelyHeld else { return false }
    let manager = FileManager.default
    var withdrew = false
    for name in ["TRAIN-A.MAN", "TRAIN-B.MAN"] {
      guard let file = location(name) else { return false }
      if manager.fileExists(atPath: file.path) {
        // A manifest is a file or a symbolic link. A directory at its name is
        // foreign damage and may hold unrelated objects, so it refuses the
        // publication rather than being recursively removed.
        guard unlinkObject(at: file) else { return false }
        withdrew = true
      }
    }
    var isDirectory = ObjCBool(false)
    guard manager.fileExists(atPath: directory.path, isDirectory: &isDirectory) else { return true }
    guard isDirectory.boolValue,
      let names = try? manager.contentsOfDirectory(atPath: directory.path)
    else { return false }
    for name in names where isTrainEditionDirectoryName(name) {
      guard let edition = location(name) else { return false }
      // An edition name is only ever a directory the publisher made. The
      // classification must not follow a symbolic link: `fileExists` would
      // report the link's target, and writing an edition through one would
      // place signed objects outside the publication. A file or symbolic
      // link at an edition name is foreign damage and refuses the
      // publication, exactly as at a manifest name, rather than being
      // silently kept or recursively removed.
      var refused = true
      edition.withUnsafeFileSystemRepresentation { path in
        guard let path else { return }
        var info = stat()
        guard lstat(path, &info) == 0 else {
          // Vanished between the listing and the inspection: nothing stands
          // at the name, so there is nothing to withdraw. Any other answer
          // is damage evidence, not absence.
          refused = errno != ENOENT
          return
        }
        guard info.st_mode & S_IFMT == S_IFDIR else { return }
        do {
          try manager.removeItem(at: edition)
          withdrew = true
          refused = false
        } catch {}
      }
      guard !refused else { return false }
    }
    // The removal of a stale signed edition must be ordered before the first
    // replacement boot-set rename. Without this barrier a power cut can keep
    // the old manifest durable while the new boot set is, mixing two trains.
    if withdrew, !synchronizePublicationDirectories(at: directory) { return false }
    return true
  }

  public mutating func begin(_ path: String) -> Bool {
    abandon()
    guard exclusivelyHeld, let final = location(path) else { return false }
    let partial = final.appendingPathExtension("partial")
    do {
      try FileManager.default.createDirectory(
        at: final.deletingLastPathComponent(), withIntermediateDirectories: true)
      // A crash-interrupted publication can leave this name behind. Remove it
      // before streaming: overwriting a longer partial in place would leave
      // bytes after the new object's end, and those bytes are not part of the
      // signed object.
      unlinkObject(at: partial)
      guard !FileManager.default.fileExists(atPath: partial.path),
        FileManager.default.createFile(atPath: partial.path, contents: nil)
      else { return false }
      currentObject = (try FileHandle(forWritingTo: partial), partial, final)
      return true
    } catch {
      unlinkObject(at: partial)
      return false
    }
  }

  public mutating func append(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard exclusivelyHeld, let current = currentObject else { return false }
    do {
      try current.file.write(contentsOf: Data(bytes))
      return true
    } catch {
      abandon()
      return false
    }
  }

  public mutating func end() -> Bool {
    guard exclusivelyHeld, let current = currentObject else { return false }
    do {
      guard synchronizeHostedFileDescriptor(current.file.fileDescriptor) else {
        abandon()
        return false
      }
      try current.file.close()
      currentObject = nil
      guard rename(current.partial.path, current.final.path) == 0 else {
        unlinkObject(at: current.partial)
        return false
      }
      guard synchronizePublicationDirectories(for: current.final) else {
        unlinkObject(at: current.final)
        return false
      }
      return true
    } catch {
      abandon()
      return false
    }
  }

  public mutating func alias(_ path: String, of existing: String) -> Bool {
    guard exclusivelyHeld, let final = location(path), let source = location(existing)
    else { return false }
    let partial = final.appendingPathExtension("partial")
    unlinkObject(at: partial)
    guard !FileManager.default.fileExists(atPath: partial.path) else { return false }
    do {
      // The same bytes under a second name; a copy where the file system
      // has no links.
      do { try FileManager.default.linkItem(at: source, to: partial) } catch {
        try FileManager.default.copyItem(at: source, to: partial)
      }
      // A copied object is not durable because its source was. A hard link is
      // synchronized as well: the inode's bytes are shared, but the temporary
      // directory entry is not yet ordered before the rename below.
      guard synchronizeObject(at: partial), rename(partial.path, final.path) == 0 else {
        unlinkObject(at: partial)
        return false
      }
      guard synchronizePublicationDirectories(for: final) else {
        unlinkObject(at: final)
        return false
      }
      return true
    } catch {
      unlinkObject(at: partial)
      return false
    }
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
