#if os(Linux) && arch(x86_64)
import Glibc
import TVMM

/// A machine's snapshot directory on a Linux host (§24.4, VM-044): the
/// volume operations of `TvmmSnapshotStore` as the host's own file calls.
/// A clone is the file system's reflink, so an incremental snapshot needs a
/// file system that has one; where it has none the clone is refused rather
/// than replaced by a copy whose cost grows with guest memory.
public final class LinuxSnapshotDirectory: TvmmSnapshotVolume {
  private let directory: Int32
  /// Files held open between calls, so a run of writes opens its file once.
  private var open: [String: Int32] = [:]

  /// `path` names an existing directory.
  public init?(path: String) {
    let descriptor = Glibc.open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    directory = descriptor
  }

  deinit {
    for descriptor in open.values { close(descriptor) }
    close(directory)
  }

  private static let reflink: UInt = 0x4004_9409  // FICLONE

  private func plain(_ name: String) -> Bool {
    !name.isEmpty && name != "." && name != ".." && !name.utf8.contains(0x2f)
      && !name.utf8.contains(0)
  }

  private func file(_ name: String) -> Int32? {
    if let descriptor = open[name] { return descriptor }
    guard plain(name) else { return nil }
    let descriptor = openat(directory, name, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
    guard descriptor >= 0 else { return nil }
    open[name] = descriptor
    return descriptor
  }

  private func forget(_ name: String) {
    if let descriptor = open.removeValue(forKey: name) { close(descriptor) }
  }

  public func create(_ name: String) -> Bool {
    guard plain(name) else { return false }
    let descriptor = openat(
      directory, name, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else { return false }
    open[name] = descriptor
    return true
  }

  public func clone(_ source: String, as name: String) -> Bool {
    guard let from = file(source), create(name), let to = open[name] else { return false }
    guard ioctl(to, Self.reflink, from) == 0 else {
      _ = remove(name)
      return false
    }
    return true
  }

  /// The file system's clone of the open file `descriptor`, which is not
  /// one of the directory's, under the new name `name`. False, with no such
  /// name, where the file system cannot clone it.
  func clone(descriptor: Int32, as name: String) -> Bool {
    guard create(name), let to = open[name] else { return false }
    guard ioctl(to, Self.reflink, descriptor) == 0 else {
      _ = remove(name)
      return false
    }
    return true
  }

  /// Make the open file `descriptor` hold what `name` holds, by the file
  /// system's clone. False, with the file untouched, where it cannot.
  func clone(_ name: String, onto descriptor: Int32) -> Bool {
    guard let from = file(name) else { return false }
    return ioctl(descriptor, Self.reflink, from) == 0
  }

  /// The first run of data in `name` at or after `position`, which is in
  /// the file: nil when the rest of the file is a hole. A file system that
  /// cannot tell holes from data answers that all of the rest is data.
  func data(in name: String, from position: UInt64) -> (start: UInt64, end: UInt64)? {
    guard let descriptor = file(name), let size = size(name), position < size else { return nil }
    let start = lseek(descriptor, off_t(position), 3)  // SEEK_DATA
    if start < 0 { return errno == ENXIO ? nil : (position, size) }
    let end = lseek(descriptor, start, 4)  // SEEK_HOLE
    return (UInt64(start), end > start ? UInt64(end) : size)
  }

  public func resize(_ name: String, bytes: UInt64) -> Bool {
    guard let descriptor = file(name), bytes <= UInt64(Int64.max) else { return false }
    return ftruncate(descriptor, off_t(bytes)) == 0
  }

  public func write(_ name: String, offset: UInt64, _ bytes: [UInt8]) -> Bool {
    guard let descriptor = file(name), offset <= UInt64(Int64.max) - UInt64(bytes.count) else {
      return false
    }
    return bytes.withUnsafeBytes { raw in
      var done = 0
      while done < raw.count {
        let count = pwrite(
          descriptor, raw.baseAddress! + done, raw.count - done, off_t(offset) + off_t(done))
        if count < 0 && errno == EINTR { continue }
        guard count > 0 else { return false }
        done += count
      }
      return true
    }
  }

  public func read(_ name: String, offset: UInt64, count: Int) -> [UInt8]? {
    guard count >= 0, let descriptor = file(name), let size = size(name), offset <= size,
      UInt64(count) <= size - offset
    else { return nil }
    var bytes = [UInt8](repeating: 0, count: count)
    let whole = bytes.withUnsafeMutableBytes { raw in
      var done = 0
      while done < raw.count {
        let got = pread(
          descriptor, raw.baseAddress! + done, raw.count - done, off_t(offset) + off_t(done))
        if got < 0 && errno == EINTR { continue }
        guard got > 0 else { return false }
        done += got
      }
      return true
    }
    return whole ? bytes : nil
  }

  public func size(_ name: String) -> UInt64? {
    guard let descriptor = file(name) else { return nil }
    var status = stat()
    guard fstat(descriptor, &status) == 0, status.st_size >= 0 else { return nil }
    return UInt64(status.st_size)
  }

  public func synchronize(_ name: String) -> Bool {
    guard let descriptor = file(name) else { return false }
    return fsync(descriptor) == 0
  }

  public func rename(_ from: String, to: String) -> Bool {
    guard plain(from), plain(to) else { return false }
    forget(from)
    forget(to)
    // A link never replaces an existing name, which a plain rename would.
    guard linkat(directory, from, directory, to, 0) == 0 else { return false }
    guard unlinkat(directory, from, 0) == 0 else { return false }
    // The new name is part of the snapshot only once the directory is.
    return fsync(directory) == 0
  }

  public func remove(_ name: String) -> Bool {
    guard plain(name) else { return false }
    forget(name)
    return unlinkat(directory, name, 0) == 0 || errno == ENOENT
  }
}
#endif
