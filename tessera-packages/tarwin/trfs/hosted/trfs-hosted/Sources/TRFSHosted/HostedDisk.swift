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
/// image blocks, flush is the hosted block device's full stable-storage sync,
/// and the format's advisory discards reach the image's hole-punching/zeroing
/// block discard.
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
  /// TRFS anchors are exactly one block. Where the hosted image carries a
  /// one-block crash-atomic unit, publication uses it rather than a write
  /// whose torn prefix could reach the image; older images without the unit
  /// keep the format's write-and-flush durable publication rule.
  public func writeDurable(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    if device.atomicUnit == 1 { return device.writeAtomic(block, from: from) }
    return device.write(block, from: from) && device.flush()
  }
  public func flush() -> Bool { device.flush() }
  @discardableResult public func discard(_ first: UInt64, count: UInt64) -> Bool {
    device.discard(first, count: count)
  }
}

public enum HostedTrfsError: Error, Equatable {
  case disk(HostedDiskError), format, mount, measure, badImageName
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

  /// The hosted block layer's sidecar name. The image publish operation
  /// carries this file with the image; it is never guest-visible data.
  static func atomicJournalPath(forImage path: String) -> String { path + ".journal" }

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
    // Remove the paired journal first. Until the image name itself goes,
    // another creator cannot start at this staging name and give the journal
    // name a new meaning; removing in the opposite order would race one.
    let journalRemoved = atomicJournalPath(forImage: temporary).withCString { unlink($0) }
    let journalError = errno
    guard journalRemoved == 0 || journalError == ENOENT else {
      close(fd)
      return .failed(journalError)
    }
    let removed = temporary.withCString { unlink($0) }
    let removeError = errno
    close(fd)
    guard removed == 0 else {
      return removeError == ENOENT ? .cleared : .failed(removeError)
    }
    return .cleared
  }

  /// Best-effort removal of a staging pair whose creator is already known
  /// not to publish it. The journal goes first for the same ordering reason
  /// as stale reclamation; errors are the caller's to report where they
  /// matter, never a reason to delete data at the final image name.
  private static func removeTemporaryPair(_ temporary: String) {
    _ = atomicJournalPath(forImage: temporary).withCString { unlink($0) }
    _ = temporary.withCString { unlink($0) }
  }

  private static func syncParentDirectory(of path: String) -> Int32? {
    let directory = parentDirectory(of: path)
    let fd = directory.withCString { open($0, O_RDONLY | O_CLOEXEC) }
    guard fd >= 0 else { return errno }
    defer { close(fd) }
    while true {
      #if os(macOS)
      // A directory fsync that does not flush the drive's volatile cache is
      // not publication durability. Darwin's full operation is the only sync
      // answer this image transaction may accept as success.
      if fcntl(fd, F_FULLFSYNC) == 0 { return nil }
      #else
      if fsync(fd) == 0 { return nil }
      #endif
      if errno != EINTR { return errno }
    }
  }

  /// Open an image whose publication this creation transaction observed.
  /// The winner may still be between its atomic rename and its own directory
  /// synchronization. A joining creator synchronizes the same directory
  /// itself rather than reporting a volume whose namespace lifetime still
  /// depends on another process surviving.
  private static func openPublishedData(path: String) throws -> HostedTrfsDisk {
    if let error = syncParentDirectory(of: path) {
      throw HostedTrfsError.disk(.io(error))
    }
    return try openMountedData(path: path)
  }

  /// Serialize creation transactions in the image's parent directory. The
  /// lock is held across the close/reopen handoff from staging inode to final
  /// image, so another opener cannot acquire the published inode in between
  /// and turn the creator's own open into an availability race. Directory
  /// flock state is process-lifetime evidence: a crashed creator releases it
  /// without leaving a lock file behind to clean up.
  private static func withCreationLock<R>(of path: String, _ body: () throws -> R) throws -> R {
    let directory = parentDirectory(of: path)
    let fd = directory.withCString { open($0, O_RDONLY | O_CLOEXEC) }
    guard fd >= 0 else { throw HostedTrfsError.disk(.io(errno)) }
    defer { close(fd) }
    while flock(fd, LOCK_EX) != 0 {
      guard errno == EINTR else { throw HostedTrfsError.disk(.io(errno)) }
    }
    return try body()
  }

  /// Create, format and publish a missing data image as one host-storage
  /// transaction. A crash before publication leaves only the private staging
  /// name; a later opener reclaims it when its creator's lock is gone. A crash
  /// after publication has already produced a complete formatted image.
  private static func createDataAtomicallyLocked(path: String, blocks: UInt64) throws -> HostedTrfsDisk {
    let temporary = temporaryImagePath(for: path)
    for _ in 0..<240 {
      var device: HostedBlockDevice?
      do {
        device = try HostedBlockDevice.create(path: temporary, blocks: blocks, atomicUnit: 1)
      } catch HostedDiskError.exists {
        switch clearStaleTemporaryImage(temporary) {
        case .cleared:
          // If the staging name vanished because another creator published,
          // join that volume rather than formatting a losing image first.
          do {
            return try openPublishedData(path: path)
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
            return try openPublishedData(path: path)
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
        removeTemporaryPair(temporary)
        candidate = nil
        throw HostedTrfsError.format
      }

      // Carry the clean one-transaction journal with the image. Publishing
      // it first is safe because every completed atomic write has already
      // been cleared and because no final image exists for an opener to
      // attach it to yet. If creation died here before, the orphaned final
      // journal is clean and unused exactly because there is still no image;
      // replace it before publishing this image.
      let temporaryJournal = atomicJournalPath(forImage: temporary)
      let finalJournal = atomicJournalPath(forImage: path)
      var journalPublished = false
      for _ in 0..<2 {
        switch publishImageNoReplace(from: temporaryJournal, to: finalJournal) {
        case .published:
          journalPublished = true
        case .exists:
          do {
            let winner = try openPublishedData(path: path)
            removeTemporaryPair(temporary)
            candidate = nil
            return winner
          } catch let error as HostedTrfsError {
            guard error == .disk(.notFound) else {
              removeTemporaryPair(temporary)
              candidate = nil
              throw error
            }
          }
          let removed = finalJournal.withCString { unlink($0) }
          let removeError = errno
          guard removed == 0 || removeError == ENOENT else {
            removeTemporaryPair(temporary)
            candidate = nil
            throw HostedTrfsError.disk(.io(removeError))
          }
        case .failed(let error):
          removeTemporaryPair(temporary)
          candidate = nil
          throw HostedTrfsError.disk(.io(error))
        }
        if journalPublished { break }
      }
      guard journalPublished else {
        removeTemporaryPair(temporary)
        candidate = nil
        throw HostedTrfsError.disk(.io(EEXIST))
      }

      switch publishImageNoReplace(from: temporary, to: path) {
      case .published:
        // Keep the image lock across publication durability. Until the
        // directory sync returns the rename is not yet creation evidence;
        // after it returns every later open begins from durable namespace
        // evidence. The containing-directory creation lock keeps callers of
        // openData out of the close/reopen handoff that follows.
        if let error = syncParentDirectory(of: path) {
          candidate = nil
          throw HostedTrfsError.disk(.io(error))
        }
        candidate = nil
        return try openMountedData(path: path)
      case .exists:
        // The clean journal already at the final sidecar name is valid for
        // the winner too: no committed transaction can belong to this losing
        // image after formatting completed and cleared it.
        removeTemporaryPair(temporary)
        candidate = nil
        return try openPublishedData(path: path)
      case .failed(let error):
        // The image was not published, so the sidecar cannot have users.
        _ = finalJournal.withCString { unlink($0) }
        removeTemporaryPair(temporary)
        candidate = nil
        throw HostedTrfsError.disk(.io(error))
      }
    }
    throw HostedTrfsError.disk(.locked)
  }

  /// Enter the parent-directory creation critical section. An opener that
  /// loses the race waits rather than formatting a second candidate; after it
  /// enters, the final image is either present and answered on its own lock,
  /// or still absent and this opener becomes the creator.
  private static func createDataAtomically(path: String, blocks: UInt64) throws -> HostedTrfsDisk {
    try withCreationLock(of: path) {
      do {
        return try openPublishedData(path: path)
      } catch let error as HostedTrfsError {
        guard error == .disk(.notFound) else { throw error }
        return try createDataAtomicallyLocked(path: path, blocks: blocks)
      }
    }
  }

  /// The writable data volume. A missing image is created sparse and
  /// formatted behind an atomic no-replace publication; an existing image is
  /// only mounted and never reformatted, so a damaged disk fails instead of
  /// losing data.
  public static func openData(path: String, blocks: UInt64) throws -> HostedTrfsDisk {
    do {
      // The creation lock is uncontended whenever no creation transaction is
      // running. Taking it keeps this open out of the winner's close/reopen
      // publication handoff, but it cannot prove that a crashed winner had
      // already synchronized the directory: a process death drops flock state
      // without recording how far publication reached. Opening an existing
      // image therefore repeats the directory synchronization. That is one
      // bounded host sync at volume open, not media work per file operation,
      // and it is the only answer that does not depend on another process
      // having survived long enough to finish the transaction.
      return try withCreationLock(of: path) { try openPublishedData(path: path) }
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

  /// A hosted volume name is one exact file-name component. It is never a
  /// host path fragment: accepting separators or control bytes here would let
  /// a volume label choose bytes outside `<Disks>` or a different byte string
  /// after the host C-string boundary. The rule is the byte grammar of one
  /// TRFS name, bounded further so the fixed `.trfs` extension still fits one
  /// 255-byte host file-name component.
  private static func validImageName(_ name: String) -> Bool {
    guard !name.isEmpty, name != ".", name != "..", name.utf8.count <= 250 else { return false }
    for byte in name.utf8 where byte < 32 || byte == 47 { return false }
    return true
  }

  /// `<Disks>/<name>.trfs`, with the directory created on demand. Bad names
  /// fail before the directory or any image path is made.
  public static func imagePath(name: String, home: String? = nil) throws -> String {
    guard validImageName(name) else { throw HostedTrfsError.badImageName }
    return try HostedBlockDevice.disksDirectory(home: home) + "/" + name + ".trfs"
  }
}
