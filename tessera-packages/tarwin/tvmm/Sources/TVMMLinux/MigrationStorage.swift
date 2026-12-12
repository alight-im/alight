#if os(Linux) && arch(x86_64)
import Glibc
import TVMM

/// `fallocate(2)`, which Glibc's module does not declare.
@_silgen_name("fallocate")
private func migrationStorageFallocate(
  _ descriptor: Int32, _ mode: Int32, _ offset: off_t, _ length: off_t
) -> Int32

/// One local backing object in a live migration's explicit storage plan.
/// The object owns a duplicate of the backing descriptor, so the migration
/// control plane can hold it independently of the device object that opened
/// the image. Byte count and object identity are immutable once constructed:
/// resizing or replacing backing storage is a different machine object, not
/// a state of this one.
///
/// Linux sparse-file evidence is exact when the file system answers
/// `SEEK_DATA`/`SEEK_HOLE`. Where it cannot answer, the extent list
/// conservatively degenerates to one whole-object data extent. That is less
/// efficient but never changes storage semantics: holes then migrate as
/// literal zero bytes rather than as zero records. Individual I/O operations
/// are bounded to the migration wire's one-MiB frame quantum.
public final class HostMigrationStorageObject: MigrationStorageBacking, @unchecked Sendable {
  public let object: MigrationStorageObject
  private let descriptor: Int32

  private init(object: MigrationStorageObject, adopting descriptor: Int32) {
    self.object = object
    self.descriptor = descriptor
  }

  deinit { close(descriptor) }

  /// Adopt an already open descriptor. The caller gives up ownership either
  /// way: failure closes it rather than leaving an ambiguous second owner.
  private static func adopt(
    object: MigrationStorageObject, descriptor: Int32
  ) -> HostMigrationStorageObject? {
    guard object.byteCount <= UInt64(Int64.max) else {
      close(descriptor)
      return nil
    }
    return HostMigrationStorageObject(object: object, adopting: descriptor)
  }

  /// Make an independently owned migration view of an already open backing
  /// descriptor. Device implementations use this while they keep their own
  /// descriptor for the virtio data plane.
  static func borrowing(
    object: MigrationStorageObject, descriptor: Int32
  ) -> HostMigrationStorageObject? {
    let duplicate = fcntl(descriptor, F_DUPFD_CLOEXEC, 0)
    guard duplicate >= 0 else { return nil }
    return adopt(object: object, descriptor: duplicate)
  }

  /// Open an existing writable backing object whose exact byte count is
  /// already the admitted object's count. Both regular files and block
  /// devices are accepted; the control plane remains responsible for path
  /// provenance and for ensuring that this is the backing object named by
  /// the machine offer.
  public static func open(
    path: String, object: MigrationStorageObject
  ) -> HostMigrationStorageObject? {
    guard object.byteCount <= UInt64(Int64.max) else { return nil }
    let descriptor = Glibc.open(path, O_RDWR | O_CLOEXEC)
    guard descriptor >= 0 else { return nil }
    let end = lseek(descriptor, 0, SEEK_END)
    guard end >= 0, UInt64(end) == object.byteCount else {
      close(descriptor)
      return nil
    }
    return adopt(object: object, descriptor: descriptor)
  }

  /// Create a new zero-filled sparse backing object of exactly the admitted
  /// byte count. Creation is exclusive: replacing an existing path is never
  /// part of migration installation. Failure removes the incomplete name so
  /// a later retry cannot mistake it for a prepared destination object.
  public static func create(
    path: String, object: MigrationStorageObject
  ) -> HostMigrationStorageObject? {
    guard object.byteCount <= UInt64(Int64.max) else { return nil }
    let descriptor = Glibc.open(
      path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    guard descriptor >= 0 else { return nil }
    guard ftruncate(descriptor, off_t(object.byteCount)) == 0 else {
      close(descriptor)
      _ = unlink(path)
      return nil
    }
    return adopt(object: object, descriptor: descriptor)
  }

  private func seek(_ offset: off_t, _ whence: Int32) -> off_t {
    while true {
      let result = lseek(descriptor, offset, whence)
      if result >= 0 || errno != EINTR { return result }
    }
  }

  /// The whole object as one data extent. This is the conservative answer
  /// for a backing whose file system has no sparse-file evidence. Zero bytes
  /// then cross as data frames, preserving exact contents without relying on
  /// unsupported hole information.
  private func conservativeExtents() -> [MigrationStorageExtent]? {
    guard let whole = MigrationStorageExtent(offset: 0, length: object.byteCount)
    else { return nil }
    return [whole]
  }

  /// Canonical data extents of the backing object. Holes are absent from
  /// the result and therefore migrate as zero coverage. Unsupported or
  /// inconsistent sparse evidence degenerates to the conservative whole-data
  /// form; malformed object arithmetic itself remains definite failure.
  public func extents() -> [MigrationStorageExtent]? {
    var extents: [MigrationStorageExtent] = []
    var position: UInt64 = 0
    while position < object.byteCount {
      let data = seek(off_t(position), 3)  // SEEK_DATA
      if data < 0 {
        if errno == ENXIO { break }
        return conservativeExtents()
      }
      let start = UInt64(data)
      guard start < object.byteCount else {
        return start == object.byteCount ? extents : nil
      }
      let hole = seek(data, 4)  // SEEK_HOLE
      let end: UInt64
      if hole >= 0 {
        end = min(object.byteCount, UInt64(hole))
      } else if errno == ENXIO {
        end = object.byteCount
      } else {
        return conservativeExtents()
      }
      guard end > start, end <= object.byteCount else { return nil }
      guard let extent = MigrationStorageExtent(offset: start, length: end - start)
      else { return nil }
      extents.append(extent)
      position = end
    }
    return extents
  }

  /// Exactly `count` backing bytes at `offset`, or nil. The count is bounded
  /// by one migration frame even though the backing operation itself is a
  /// simple positional read; larger callers must use the wire's bounded loop
  /// rather than allocate unbounded memory here.
  public func read(offset: UInt64, count: Int) -> [UInt8]? {
    guard count > 0, UInt64(count) <= MigrationStorageWireLimit.bytes,
      offset <= object.byteCount, UInt64(count) <= object.byteCount - offset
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

  /// Write one complete migration frame payload. False means the object did
  /// not accept the complete frame at its storage position; a correct
  /// retransmission writes the same bytes over any partial host I/O. The
  /// receiver's sequence position still moves only after true, so uncertainty
  /// never becomes a migration position.
  public func write(offset: UInt64, bytes: [UInt8]) -> Bool {
    guard !bytes.isEmpty, UInt64(bytes.count) <= MigrationStorageWireLimit.bytes,
      offset <= object.byteCount, UInt64(bytes.count) <= object.byteCount - offset
    else { return false }
    return bytes.withUnsafeBytes { raw in
      var done = 0
      while done < raw.count {
        let written = pwrite(
          descriptor, raw.baseAddress! + done, raw.count - done, off_t(offset) + off_t(done))
        if written < 0 && errno == EINTR { continue }
        guard written > 0 else { return false }
        done += written
      }
      return true
    }
  }

  private func writeZeroes(offset: UInt64, length: UInt64) -> Bool {
    write(offset: offset, bytes: [UInt8](repeating: 0, count: Int(length)))
  }

  /// Make one zero frame's coverage read as zero. A hole punch preserves the
  /// object's exact length and is used where the file system has one;
  /// otherwise bounded zero bytes are written. A newly created destination
  /// object is already zero-filled, so callers may also pass the receiver's
  /// default zero closure; this method exists for precreated destination
  /// backing whose prior contents must not survive uncovered holes.
  public func zero(offset: UInt64, length: UInt64) -> Bool {
    guard length != 0, length <= MigrationStorageWireLimit.bytes,
      offset <= object.byteCount, length <= object.byteCount - offset
    else { return false }
    // FALLOC_FL_PUNCH_HOLE | FALLOC_FL_KEEP_SIZE.
    var punched = false
    while true {
      let result = migrationStorageFallocate(descriptor, 0x03, off_t(offset), off_t(length))
      if result == 0 {
        punched = true
        break
      }
      if errno != EINTR { break }
    }
    return punched || writeZeroes(offset: offset, length: length)
  }

  /// Make every byte already accepted into this backing object durable.
  /// Migration commit durability remains a control-plane decision; this is
  /// only the local backing operation that evidence can be based on.
  public func synchronize() -> Bool {
    while true {
      if fdatasync(descriptor) == 0 { return true }
      if errno != EINTR { return false }
    }
  }
}

/// The Linux spelling of the host-independent backing set.
public typealias HostMigrationStorageSet = MigrationStorageBackingSet

extension MigrationStorageBackingSet {
  /// Open one backing object for every object in `plan`, all or none. Paths
  /// and backing provenance remain control-plane inputs; this helper enforces
  /// only exact object count, canonical identity coverage and exact sizes.
  public static func openSet(
    plan: MigrationStoragePlan, path: (MigrationStorageObject) -> String
  ) -> MigrationStorageBackingSet? {
    var objects: [any MigrationStorageBacking] = []
    for object in plan.objects {
      guard let backing = HostMigrationStorageObject.open(path: path(object), object: object)
      else { return nil }
      objects.append(backing)
    }
    return MigrationStorageBackingSet(objects: objects)
  }

  /// Create zero-filled destination backing for every object in `plan`, all
  /// or none. If a later object cannot be created, every name this operation
  /// created is unlinked before nil; preexisting names are never removed.
  public static func createSet(
    plan: MigrationStoragePlan, path: (MigrationStorageObject) -> String
  ) -> MigrationStorageBackingSet? {
    var objects: [any MigrationStorageBacking] = []
    var created: [String] = []
    for object in plan.objects {
      let name = path(object)
      guard let backing = HostMigrationStorageObject.create(path: name, object: object)
      else {
        for name in created { _ = unlink(name) }
        return nil
      }
      objects.append(backing)
      created.append(name)
    }
    return MigrationStorageBackingSet(objects: objects)
  }
}
#endif
