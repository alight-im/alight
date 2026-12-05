#if os(macOS)
import Darwin
#else
import Glibc
#endif
import Synchronization
import TRFS
import TarwinBlockHosted

#if os(macOS)
@_silgen_name("renameatx_np")
private func macRenameatxnp(
  _ fromFD: Int32, _ from: UnsafePointer<CChar>, _ toFD: Int32, _ to: UnsafePointer<CChar>,
  _ flags: UInt32
) -> Int32
#else
@_silgen_name("renameat2")
private func linuxRenameat2(
  _ fromFD: Int32, _ from: UnsafePointer<CChar>, _ toFD: Int32, _ to: UnsafePointer<CChar>,
  _ flags: UInt32
) -> Int32
#endif

/// TRFS media over a hosted disk image: 4096-byte TRFS blocks map 1:1 to
/// image blocks, flush is F_FULLFSYNC, and the format's advisory discards
/// reach the image's hole-punching/zeroing block discard.
public struct HostedTrfsMedia: TrfsMedia {
  public let device: HostedBlockDevice
  public init(device: HostedBlockDevice) { self.device = device }
  public var blocks: UInt64 { device.blocks }
  public func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    device.read(block, into: into)
  }
  public func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    device.write(block, from: from)
  }
  public func flush() -> Bool { device.flush() }
  @discardableResult public func discard(_ first: UInt64, count: UInt64) -> Bool {
    device.discard(first, count: count)
  }
}

public enum HostedTrfsError: Error, Equatable {
  case disk(HostedDiskError), format, mount, measure
}

/// One live TRFS volume on a hosted disk image. All access goes through
/// `withVolume`, which serializes callers; the volume owns one private
/// 4096-byte scratch page for its whole life.
public final class HostedTrfsDisk: @unchecked Sendable {
  public let device: HostedBlockDevice
  private let scratch: UnsafeMutableRawBufferPointer
  private let lock = Mutex(())
  private var volume: TrfsVolume<HostedTrfsMedia>

  private init(device: HostedBlockDevice) {
    self.device = device
    scratch = .allocate(byteCount: 4096, alignment: 4096)
    scratch.initializeMemory(as: UInt8.self, repeating: 0)
    volume = TrfsVolume(media: HostedTrfsMedia(device: device), scratch: scratch)!
  }
  deinit { scratch.deallocate() }

  enum ImagePublication {
    case published, exists, failed(Int32)
  }
  private enum TemporaryImageState {
    case cleared, locked, failed(Int32)
  }

  private static func openMountedData(path: String) throws -> HostedTrfsDisk {
    let disk: HostedTrfsDisk
    do { disk = HostedTrfsDisk(device: try HostedBlockDevice.open(path: path)) }
    catch let error as HostedDiskError { throw HostedTrfsError.disk(error) }
    guard disk.withVolume({ $0.mount() }) else { throw HostedTrfsError.mount }
    return disk
  }

  /// The implementation-private staging name of one not yet published image.
  /// It is deterministic so a crash cannot strand an unbounded number of
  /// sparse images beside the real volume.
  static func temporaryImagePath(for path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "." + path + ".create" }
    let name = String(path[path.index(after: slash)...])
    if slash == path.startIndex { return "/." + name + ".create" }
    return String(path[..<slash]) + "/." + name + ".create"
  }

  private static func parentDirectory(of path: String) -> String {
    guard let slash = path.lastIndex(of: "/") else { return "." }
    return slash == path.startIndex ? "/" : String(path[..<slash])
  }

  private static func withImagePaths<R>(
    _ temporary: String, _ path: String,
    _ body: (UnsafePointer<CChar>, UnsafePointer<CChar>) -> R
  ) -> R {
    temporary.withCString { temporaryBytes in
      path.withCString { pathBytes in body(temporaryBytes, pathBytes) }
    }
  }

  /// Publish the formatted image atomically without replacing a volume that
  /// another tarwind published first. The no-replace rename is exact on both
  /// hosted platforms; a hard link is the same atomic no-replace publication
  /// where the rename form is unavailable.
  static func publishImageNoReplace(
    from temporary: String, to path: String
  ) -> ImagePublication {
    let renamed = withImagePaths(temporary, path) { temporaryBytes, pathBytes in
      #if os(macOS)
      macRenameatxnp(AT_FDCWD, temporaryBytes, AT_FDCWD, pathBytes, 4)
      #else
      linuxRenameat2(AT_FDCWD, temporaryBytes, AT_FDCWD, pathBytes, 1)
      #endif
    }
    if renamed == 0 { return .published }
    let renameError = errno
    if renameError == EEXIST { return .exists }
    guard renameError == ENOSYS || renameError == EINVAL || renameError == ENOTSUP
      || renameError == EOPNOTSUPP
    else { return .failed(renameError) }
    return withImagePaths(temporary, path) { temporaryBytes, pathBytes in
      guard link(temporaryBytes, pathBytes) == 0 else {
        let linkError = errno
        return linkError == EEXIST ? .exists : .failed(linkError)
      }
      // The volume is already reachable at its final name. Removing the
      // staging hard link is not part of the publication's correctness.
      _ = unlink(temporaryBytes)
      return .published
    }
  }

  /// Remove the deterministic staging image only while holding its file lock.
  /// An active creator always holds that lock, so an unlocked staging image is
  /// proof that its creator went away before publication. The unlink happens
  /// before the lock is dropped, so another opener cannot mistake this cleaner
  /// for a live creator and no new image can be deleted under it.
  private static func clearStaleTemporaryImage(_ temporary: String) -> TemporaryImageState {
    let fd = temporary.withCString { open($0, O_RDWR | O_CLOEXEC | O_NOFOLLOW) }
    guard fd >= 0 else {
      let openError = errno
      return openError == ENOENT ? .cleared : .failed(openError)
    }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      let lockError = errno
      close(fd)
      return lockError == EWOULDBLOCK ? .locked : .failed(lockError)
    }
    let removed = temporary.withCString { unlink($0) }
    let removeError = errno
    close(fd)
    guard removed == 0 else {
      return removeError == ENOENT ? .cleared : .failed(removeError)
    }
    return .cleared
  }

  private static func syncParentDirectory(of path: String) -> Int32? {
    let directory = parentDirectory(of: path)
    let fd = directory.withCString { open($0, O_RDONLY | O_CLOEXEC) }
    guard fd >= 0 else { return errno }
    defer { close(fd) }
    #if os(macOS)
    if fcntl(fd, F_FULLFSYNC) == 0 { return nil }
    #endif
    return fsync(fd) == 0 ? nil : errno
  }

  /// Create, format and publish a missing data image as one host-storage
  /// transaction. A crash before publication leaves only the private staging
  /// name; a later opener reclaims it when its creator's lock is gone. A crash
  /// after publication has already produced a complete formatted image.
  private static func createDataAtomically(path: String, blocks: UInt64) throws -> HostedTrfsDisk {
    let temporary = temporaryImagePath(for: path)
    for _ in 0..<240 {
      var device: HostedBlockDevice?
      do {
        device = try HostedBlockDevice.create(path: temporary, blocks: blocks)
      } catch HostedDiskError.exists {
        switch clearStaleTemporaryImage(temporary) {
        case .cleared:
          // If the staging name vanished because another creator published,
          // join that volume rather than formatting a losing image first.
          do {
            return try openMountedData(path: path)
          } catch let error as HostedTrfsError {
            guard error == .disk(.notFound) else { throw error }
          }
          continue
        case .failed(let error):
          throw HostedTrfsError.disk(.io(error))
        case .locked:
          // The creator publishes only a fully formatted image. If the final
          // name is already there, this starter joins it; otherwise wait for
          // the live creator or for a crash to release the staging lock.
          do {
            return try openMountedData(path: path)
          } catch let error as HostedTrfsError {
            guard error == .disk(.notFound) else { throw error }
          }
          usleep(10_000)
          continue
        }
      } catch let error as HostedDiskError {
        throw HostedTrfsError.disk(error)
      }

      var candidate: HostedTrfsDisk? = HostedTrfsDisk(device: device!)
      device = nil
      guard candidate!.withVolume({ $0.formatBlank() }) else {
        _ = temporary.withCString { unlink($0) }
        candidate = nil
        throw HostedTrfsError.format
      }

      switch publishImageNoReplace(from: temporary, to: path) {
      case .published:
        candidate = nil
        if let error = syncParentDirectory(of: path) {
          throw HostedTrfsError.disk(.io(error))
        }
        return try openMountedData(path: path)
      case .exists:
        _ = temporary.withCString { unlink($0) }
        candidate = nil
        return try openMountedData(path: path)
      case .failed(let error):
        _ = temporary.withCString { unlink($0) }
        candidate = nil
        throw HostedTrfsError.disk(.io(error))
      }
    }
    throw HostedTrfsError.disk(.locked)
  }

  /// The writable data volume. A missing image is created sparse and
  /// formatted behind an atomic no-replace publication; an existing image is
  /// only mounted and never reformatted, so a damaged disk fails instead of
  /// losing data.
  public static func openData(path: String, blocks: UInt64) throws -> HostedTrfsDisk {
    do {
      return try openMountedData(path: path)
    } catch let error as HostedTrfsError {
      guard error == .disk(.notFound) else { throw error }
      return try createDataAtomically(path: path, blocks: blocks)
    }
  }

  /// The signed system volume, read-only. `bootSetRoot` is the verifier's
  /// raw 32-byte root; mounting fails closed, with no fallback.
  public static func openSystem(
    path: String, bootSetRoot: UnsafeRawBufferPointer, measure: (TrfsDigest) -> Bool
  ) throws -> HostedTrfsDisk {
    let d: HostedTrfsDisk
    do { d = HostedTrfsDisk(device: try HostedBlockDevice.open(path: path, readOnly: true)) }
    catch let e as HostedDiskError { throw HostedTrfsError.disk(e) }
    guard d.withVolume({ $0.mountSystem(bootSetRoot: bootSetRoot, measure: measure) }) else {
      throw HostedTrfsError.measure
    }
    return d
  }

  public func withVolume<R>(_ body: (inout TrfsVolume<HostedTrfsMedia>) throws -> R) rethrows -> R {
    try lock.withLock { _ in try body(&volume) }
  }

  /// `<Disks>/<name>.trfs`, with the directory created on demand.
  public static func imagePath(name: String, home: String? = nil) throws -> String {
    try HostedBlockDevice.disksDirectory(home: home) + "/" + name + ".trfs"
  }
}
