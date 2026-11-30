#if os(macOS)
import Darwin
#else
import CHostBlockLinux
import Glibc
#endif
import Synchronization

public enum HostedDiskError: Error, Equatable {
  case exists, notFound, locked, badGeometry, io(Int32)
}

/// A sparse disk image on the Mac used as one Tarwin block device (HS-011).
/// Blocks are 4096 bytes. One process holds the image at a time (flock);
/// flush is F_FULLFSYNC so acknowledged data survives power loss.
public final class HostedBlockDevice: @unchecked Sendable {
  public static let blockBytes = 4096
  public let path: String, blocks: UInt64, readOnly: Bool
  /// The atomic write unit in blocks, zero when the image carries no
  /// journal. A nonzero unit is fixed at creation and recorded in the
  /// journal identity; opening validates the two agree.
  public let atomicUnit: UInt32
  private let fd: Int32
  private let journalFd: Int32
  /// Serializes the one-transaction journal and carries its generation. The
  /// image's data operations are independent `pread`/`pwrite` calls, but two
  /// atomic units share the sidecar even when their target ranges do not
  /// overlap; without this serialization concurrent hosted workers could
  /// interleave one transaction's data with another's commit header.
  private let journalState: Mutex<UInt64>

  private init(
    fd: Int32, path: String, blocks: UInt64, readOnly: Bool, atomicUnit: UInt32 = 0,
    journalFd: Int32 = -1, generation: UInt64 = 0
  ) {
    self.fd = fd
    self.path = path
    self.blocks = blocks
    self.readOnly = readOnly
    self.atomicUnit = atomicUnit
    self.journalFd = journalFd
    journalState = Mutex(generation)
  }
  deinit {
    close(fd)
    if journalFd >= 0 { close(journalFd) }
  }

  /// `~/Library/Application Support/Tessera/Disks`, created on demand.
  public static func disksDirectory(home: String? = nil) throws -> String {
    let base = home ?? getenv("HOME").map { String(cString: $0) } ?? "/tmp"
    var dir = base
    for part in ["Library", "Application Support", "Tessera", "Disks"] {
      dir += "/" + part
      if mkdir(dir, 0o700) != 0 && errno != EEXIST { throw HostedDiskError.io(errno) }
    }
    return dir
  }

  /// Creates a new, all-zero sparse image. Never reuses an existing file.
  /// A nonzero `atomicUnit` also creates the write-ahead journal beside the
  /// image that makes a unit-sized aligned write crash-atomic; the unit is
  /// a permanent property of the image.
  public static func create(path: String, blocks: UInt64, atomicUnit: UInt32 = 0) throws
    -> HostedBlockDevice
  {
    guard blocks >= 4, blocks <= UInt64(Int64.max) / UInt64(blockBytes),
      atomicUnit == 0
        || (atomicUnit <= HostedAtomicJournal.maxUnitBlocks && UInt64(atomicUnit) <= blocks)
    else {
      throw HostedDiskError.badGeometry
    }
    #if os(macOS)
    let fd = Darwin.open(path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    #else
    let fd = Glibc.open(path, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
    #endif
    guard fd >= 0 else { throw errno == EEXIST ? HostedDiskError.exists : .io(errno) }
    func abandon(_ error: HostedDiskError) throws -> Never {
      close(fd)
      unlink(path)
      throw error
    }
    guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
      try abandon(.locked)
    }
    guard ftruncate(fd, off_t(blocks) * off_t(blockBytes)) == 0, fullSync(fd) else {
      try abandon(.io(errno))
    }
    var journalFd: Int32 = -1
    if atomicUnit != 0 {
      let journalPath = HostedAtomicJournal.path(forImage: path)
      #if os(macOS)
      journalFd = Darwin.open(journalPath, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
      #else
      journalFd = Glibc.open(journalPath, O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
      #endif
      guard journalFd >= 0 else {
        try abandon(errno == EEXIST ? .exists : .io(errno))
      }
      let journalBytes = HostedAtomicJournal.journalBlocks(atomicUnit) * UInt64(blockBytes)
      let header = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 16)
      let identity = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 16)
      HostedAtomicJournal.writeHeaderBlock(
        into: header, unit: atomicUnit, state: HostedAtomicJournal.clean, lba: 0, generation: 0,
        dataCRC: 0)
      HostedAtomicJournal.writeIdentityBlock(into: identity, unit: atomicUnit)
      let identityOffset = off_t(UInt64(atomicUnit + 1) * UInt64(blockBytes))
      let written = HostedAtomicJournal.writeFully(journalFd, .init(header), at: 0)
        && HostedAtomicJournal.writeFully(journalFd, .init(identity), at: identityOffset)
      header.deallocate()
      identity.deallocate()
      guard
        ftruncate(journalFd, off_t(journalBytes)) == 0, written, fullSync(journalFd)
      else {
        let e = errno
        close(journalFd)
        unlink(journalPath)
        try abandon(.io(e))
      }
    }
    syncDirectory(of: path)
    return HostedBlockDevice(
      fd: fd, path: path, blocks: blocks, readOnly: false, atomicUnit: atomicUnit,
      journalFd: journalFd)
  }

  /// Opens an existing image. Its size must be a whole number of blocks.
  public static func open(path: String, readOnly: Bool = false) throws -> HostedBlockDevice {
    #if os(macOS)
    let fd = Darwin.open(path, (readOnly ? O_RDONLY : O_RDWR) | O_CLOEXEC | O_NOFOLLOW)
    #else
    let fd = Glibc.open(path, (readOnly ? O_RDONLY : O_RDWR) | O_CLOEXEC | O_NOFOLLOW)
    #endif
    guard fd >= 0 else { throw errno == ENOENT ? HostedDiskError.notFound : .io(errno) }
    guard flock(fd, (readOnly ? LOCK_SH : LOCK_EX) | LOCK_NB) == 0 else {
      close(fd)
      throw HostedDiskError.locked
    }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG, st.st_size > 0,
      st.st_size % off_t(blockBytes) == 0, st.st_size / off_t(blockBytes) >= 4
    else {
      close(fd)
      throw HostedDiskError.badGeometry
    }
    let blocks = UInt64(st.st_size) / UInt64(blockBytes)
    if readOnly {
      // A read-only open cannot replay an interrupted transaction, so it
      // does not open the journal at all and advertises no atomic unit.
      // Read-only opens are inspection, never the serving backend.
      return HostedBlockDevice(fd: fd, path: path, blocks: blocks, readOnly: true)
    }
    let journalPath = HostedAtomicJournal.path(forImage: path)
    #if os(macOS)
    let journalFd = Darwin.open(journalPath, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
    #else
    let journalFd = Glibc.open(journalPath, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
    #endif
    guard journalFd >= 0 else {
      let error = errno
      if error == ENOENT || error == ENOTDIR {
        return HostedBlockDevice(fd: fd, path: path, blocks: blocks, readOnly: false)
      }
      close(fd)
      throw HostedDiskError.io(error)
    }
    do {
      // The file size fixes a journal's geometry but is not its identity:
      // the rewriteable transaction header can tear, so version 2 carries a
      // written-once identity trailer after the data area. Version-1 files
      // predate that trailer and are admitted only through their intact
      // checksummed header; an unauthenticated fragment is foreign data,
      // never a clean atomic journal.
      var stf = stat()
      guard fstat(journalFd, &stf) == 0, (stf.st_mode & S_IFMT) == S_IFREG,
        stf.st_size >= off_t(blockBytes)
      else { throw HostedDiskError.badGeometry }
      let journalSize = UInt64(stf.st_size)
      let block = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 16)
      defer { block.deallocate() }
      guard HostedAtomicJournal.readFully(journalFd, block, at: 0)
      else { throw HostedDiskError.badGeometry }
      let firstHeader = HostedAtomicJournal.readHeaderBlock(.init(block))

      var identifiedUnit: UInt32?
      if journalSize % UInt64(blockBytes) == 0 {
        let journalBlockCount = journalSize / UInt64(blockBytes)
        if journalBlockCount >= 3 {
          let trailerOffset = off_t((journalBlockCount - 1) * UInt64(blockBytes))
          guard HostedAtomicJournal.readFully(journalFd, block, at: trailerOffset)
          else { throw HostedDiskError.badGeometry }
          identifiedUnit = HostedAtomicJournal.readIdentityUnit(.init(block))
        }
      }

      let unit: UInt32
      var generation: UInt64 = 0
      var needsIdentityMigration = false
      if let identityUnit = identifiedUnit {
        guard HostedAtomicJournal.journalBlocks(identityUnit) * UInt64(blockBytes) == journalSize,
          UInt64(identityUnit) <= blocks
        else { throw HostedDiskError.badGeometry }
        unit = identityUnit
        if let header = firstHeader {
          guard header.unit == unit,
            header.state == HostedAtomicJournal.clean || header.state == HostedAtomicJournal.committed
          else { throw HostedDiskError.badGeometry }
          generation = header.generation
          if header.state == HostedAtomicJournal.committed {
            try replayJournal(fd: fd, journalFd: journalFd, header: header, blocks: blocks)
          }
        }
      } else {
        // A legacy journal has no identity apart from its intact header.
        // Requiring that header keeps a foreign or partially created
        // sidecar from being mistaken for the torn header of a real
        // transaction. The size may be anywhere from the legacy end through
        // the identified end: migration extends the file before overwriting
        // the identity block, so a crash inside migration leaves a partial
        // or zero trailer beside the untouched legacy header and the next
        // open retries the same migration.
        guard let header = firstHeader, UInt64(header.unit) <= blocks,
          header.state == HostedAtomicJournal.clean || header.state == HostedAtomicJournal.committed
        else { throw HostedDiskError.badGeometry }
        let legacyBytes = HostedAtomicJournal.legacyJournalBlocks(header.unit) * UInt64(blockBytes)
        let identifiedBytes = HostedAtomicJournal.journalBlocks(header.unit) * UInt64(blockBytes)
        guard journalSize >= legacyBytes, journalSize <= identifiedBytes
        else { throw HostedDiskError.badGeometry }
        unit = header.unit
        generation = header.generation
        needsIdentityMigration = true
        if header.state == HostedAtomicJournal.committed {
          try replayJournal(fd: fd, journalFd: journalFd, header: header, blocks: blocks)
        }
      }

      if needsIdentityMigration {
        let legacyBytes = HostedAtomicJournal.legacyJournalBlocks(unit) * UInt64(blockBytes)
        let identifiedBytes = HostedAtomicJournal.journalBlocks(unit) * UInt64(blockBytes)
        let identity = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 16)
        HostedAtomicJournal.writeIdentityBlock(into: identity, unit: unit)
        guard ftruncate(journalFd, off_t(identifiedBytes)) == 0 else {
          identity.deallocate()
          throw HostedDiskError.io(errno)
        }
        let written = HostedAtomicJournal.writeFully(
          journalFd, .init(identity), at: off_t(legacyBytes))
        identity.deallocate()
        guard written, fullSync(journalFd) else { throw HostedDiskError.io(errno) }
      }
      return HostedBlockDevice(
        fd: fd, path: path, blocks: blocks, readOnly: false, atomicUnit: unit,
        journalFd: journalFd, generation: generation)
    } catch {
      close(fd)
      close(journalFd)
      throw error
    }
  }

  /// Finish one committed transaction the crash interrupted: copy the
  /// journaled unit into the image, make it durable and mark the journal
  /// clean. The copy is exactly the bytes the committed header covers, so
  /// replay after a second crash inside recovery is the same copy again.
  private static func replayJournal(
    fd: Int32, journalFd: Int32, header: HostedAtomicJournal.Header, blocks: UInt64
  ) throws {
    let unitBytes = HostedAtomicJournal.dataBytes(header.unit, blockBytes: blockBytes)
    guard header.lba < blocks, header.lba % UInt64(header.unit) == 0,
      UInt64(header.unit) <= blocks - header.lba
    else { throw HostedDiskError.badGeometry }
    let data = UnsafeMutableRawBufferPointer.allocate(byteCount: unitBytes, alignment: 4096)
    defer { data.deallocate() }
    guard HostedAtomicJournal.readFully(journalFd, data, at: off_t(blockBytes)),
      HostedCRC32.checksum(.init(data)) == header.dataCRC
    else { throw HostedDiskError.badGeometry }
    guard HostedAtomicJournal.writeFully(fd, .init(data), at: off_t(header.lba) * off_t(blockBytes)),
      fullSync(fd)
    else { throw HostedDiskError.io(errno) }
    let clean = UnsafeMutableRawBufferPointer.allocate(byteCount: blockBytes, alignment: 16)
    defer { clean.deallocate() }
    HostedAtomicJournal.writeHeaderBlock(
      into: clean, unit: header.unit, state: HostedAtomicJournal.clean, lba: 0,
      generation: header.generation, dataCRC: 0)
    guard HostedAtomicJournal.writeFully(journalFd, .init(clean), at: 0), fullSync(journalFd)
    else { throw HostedDiskError.io(errno) }
  }

  private func range(_ block: UInt64, _ bytes: Int) -> off_t? {
    guard bytes > 0, bytes % Self.blockBytes == 0, block < blocks,
      UInt64(bytes / Self.blockBytes) <= blocks - block
    else { return nil }
    return off_t(block) * off_t(Self.blockBytes)
  }

  /// Reads whole blocks. A short read or error fails the whole call.
  public func read(_ block: UInt64, into dst: UnsafeMutableRawBufferPointer) -> Bool {
    guard let base = dst.baseAddress, let off = range(block, dst.count) else { return false }
    var done = 0
    while done < dst.count {
      let n = pread(fd, base + done, dst.count - done, off + off_t(done))
      if n < 0 && errno == EINTR { continue }
      guard n > 0 else { return false }
      done += n
    }
    return true
  }

  public func write(_ block: UInt64, from src: UnsafeRawBufferPointer) -> Bool {
    guard !readOnly, let base = src.baseAddress, let off = range(block, src.count) else {
      return false
    }
    var done = 0
    while done < src.count {
      let n = pwrite(fd, base + done, src.count - done, off + off_t(done))
      if n < 0 && errno == EINTR { continue }
      guard n > 0 else { return false }
      done += n
    }
    return true
  }

  /// One crash-atomic unit write: either every block of the unit reaches
  /// stable storage or none does, however the host dies mid-sequence. The
  /// unit is the write-ahead journal's one transaction: journal the data,
  /// sync, commit the header, sync, copy into the image, sync the image and
  /// only then mark the journal clean. Torn or half-finished sequences are
  /// finished or discarded by the replay at the next open, never served as
  /// data. `src` is exactly one unit; the target must be unit-aligned,
  /// matching the wire's atomic shape rule.
  public func writeAtomic(_ block: UInt64, from src: UnsafeRawBufferPointer) -> Bool {
    guard !readOnly, atomicUnit != 0, journalFd >= 0,
      src.count == HostedAtomicJournal.dataBytes(atomicUnit, blockBytes: Self.blockBytes),
      block % UInt64(atomicUnit) == 0, block < blocks,
      UInt64(atomicUnit) <= blocks - block
    else { return false }
    return journalState.withLock { generation -> Bool in
      generation += 1
      let dataOffset = off_t(Self.blockBytes)
      guard HostedAtomicJournal.writeFully(journalFd, src, at: dataOffset),
        Self.fullSync(journalFd)
      else { return false }
      let header = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.blockBytes, alignment: 16)
      defer { header.deallocate() }
      HostedAtomicJournal.writeHeaderBlock(
        into: header, unit: atomicUnit, state: HostedAtomicJournal.committed, lba: block,
        generation: generation, dataCRC: HostedCRC32.checksum(src))
      guard HostedAtomicJournal.writeFully(journalFd, .init(header), at: 0),
        Self.fullSync(journalFd)
      else { return false }
      guard HostedAtomicJournal.writeFully(
        fd, src, at: off_t(block) * off_t(Self.blockBytes)), Self.fullSync(fd)
      else { return false }
      HostedAtomicJournal.writeHeaderBlock(
        into: header, unit: atomicUnit, state: HostedAtomicJournal.clean, lba: 0,
        generation: generation, dataCRC: 0)
      guard HostedAtomicJournal.writeFully(journalFd, .init(header), at: 0),
        Self.fullSync(journalFd)
      else { return false }
      return true
    }
  }

  /// Stable-storage barrier: all earlier completed writes are durable. A
  /// read-only image has no writes to commit, so its flush is a successful
  /// no-op exactly as the block wire's read-only media rule allows.
  public func flush() -> Bool { readOnly || Self.fullSync(fd) }

  /// Returns blocks to the host file system; they read back as zeros.
  public func discard(_ block: UInt64, count: UInt64) -> Bool {
    guard !readOnly, count > 0, count <= UInt64(Int.max / Self.blockBytes),
      let off = range(block, Int(count) * Self.blockBytes)
    else { return false }
    #if os(macOS)
    var arg = fpunchhole_t(fp_flags: 0, reserved: 0, fp_offset: off,
      fp_length: off_t(count) * off_t(Self.blockBytes))
    if fcntl(fd, F_PUNCHHOLE, &arg) == 0 { return true }
    #else
    if tarwin_punch_hole(fd, off, off_t(count) * off_t(Self.blockBytes)) == 0 { return true }
    #endif
    return zeroFill(block, count: count)
  }

  public func zero(_ block: UInt64, count: UInt64) -> Bool { discard(block, count: count) }

  private func zeroFill(_ block: UInt64, count: UInt64) -> Bool {
    let chunk = UnsafeMutableRawBufferPointer.allocate(byteCount: Self.blockBytes, alignment: 16)
    defer { chunk.deallocate() }
    chunk.initializeMemory(as: UInt8.self, repeating: 0)
    for b in block..<(block + count) where !write(b, from: .init(chunk)) { return false }
    return true
  }

  static func fullSync(_ fd: Int32) -> Bool {
    #if os(macOS)
    if fcntl(fd, F_FULLFSYNC) == 0 { return true }
    #endif
    return fsync(fd) == 0
  }

  private static func syncDirectory(of path: String) {
    guard let slash = path.lastIndex(of: "/") else { return }
    let dir = slash == path.startIndex ? "/" : String(path[..<slash])
    #if os(macOS)
    let d = Darwin.open(dir, O_RDONLY | O_CLOEXEC)
    #else
    let d = Glibc.open(dir, O_RDONLY | O_CLOEXEC)
    #endif
    if d >= 0 {
      _ = fullSync(d)
      close(d)
    }
  }
}
