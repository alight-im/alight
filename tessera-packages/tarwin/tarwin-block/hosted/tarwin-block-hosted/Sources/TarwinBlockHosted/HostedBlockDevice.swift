#if os(macOS)
import Darwin
#else
import CHostBlockLinux
import Glibc
#endif
import Synchronization
import TarwinBlockWire

public enum HostedDiskError: Error, Equatable {
  case exists, notFound, locked, badGeometry, io(Int32)
}

/// The result of a zoned-control operation. Unsupported is a deterministic
/// media-shape or state refusal; media means the host could not make the
/// operation's data or control state durable.
public enum HostedZoneUpdate: Equatable, Sendable {
  case ok, unsupported, media
}

/// How one sequential write-like operation meets a zone's current write
/// pointer. `duplicate` is the exact end-of-write-pointer case produced when
/// a completed write's completion was lost and the scheduler replays the
/// same command under a new epoch: the write is already media truth, so the
/// replay must be acknowledged without moving the pointer twice.
public enum HostedZoneWriteIntent: Equatable, Sendable {
  case write, duplicate, unsupported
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
  /// Blocks in one zone, zero for an ordinary random-write image. The state
  /// of every zone is kept in the `<image>.zones` sidecar, never in the
  /// guest-visible medium.
  public let zoneBlocks: UInt64
  /// The durable zoned-device model. `hostManaged` enforces exact sequential
  /// write-pointer use; `hostAware` accepts conventional writes elsewhere in
  /// a zone while keeping the same durable management state and sequential
  /// pointer advancement for writes that do begin at the pointer.
  public let zoneModel: BlockZoneModel
  private let fd: Int32
  private let journalFd: Int32
  private let zonesFd: Int32
  /// Durable zone control state cached under one lock. The sidecar remains
  /// authoritative after a restart; the cache exists so the data path does
  /// not read a file record for every write. Zone operations of one zone are
  /// already range-ordered by the block scheduler, while this lock serializes
  /// independent hosted workers touching different zones.
  private let zoneState: Mutex<[HostedZoneRecord]>
  /// Serializes the one-transaction journal and carries its generation. The
  /// image's data operations are independent `pread`/`pwrite` calls, but two
  /// atomic units share the sidecar even when their target ranges do not
  /// overlap; without this serialization concurrent hosted workers could
  /// interleave one transaction's data with another's commit header.
  private let journalState: Mutex<UInt64>

  private init(
    fd: Int32, path: String, blocks: UInt64, readOnly: Bool, atomicUnit: UInt32 = 0,
    journalFd: Int32 = -1, generation: UInt64 = 0, zoneBlocks: UInt64 = 0,
    zoneModel: BlockZoneModel = .none, zonesFd: Int32 = -1, zones: [HostedZoneRecord] = []
  ) {
    self.fd = fd
    self.path = path
    self.blocks = blocks
    self.readOnly = readOnly
    self.atomicUnit = atomicUnit
    self.zoneBlocks = zoneBlocks
    self.zoneModel = zoneModel
    self.journalFd = journalFd
    self.zonesFd = zonesFd
    journalState = Mutex(generation)
    zoneState = Mutex(zones)
  }
  deinit {
    close(fd)
    if journalFd >= 0 { close(journalFd) }
    if zonesFd >= 0 { close(zonesFd) }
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

  /// The hosted control-state cache is fixed at creation but proportional
  /// to the number of zones. This ceiling keeps a hostile or nonsensical
  /// tiny-zone geometry from turning image creation into unbounded host
  /// memory allocation; one million zones still cover large hosted images at
  /// ordinary zone sizes.
  public static let maxZones: UInt64 = 1 << 20

  /// Creates a new, all-zero sparse image. Never reuses an existing file.
  /// A nonzero `atomicUnit` also creates the write-ahead journal beside the
  /// image that makes a unit-sized aligned write crash-atomic; the unit is
  /// a permanent property of the image. A nonzero `zoneBlocks` likewise
  /// creates the durable zone-state sidecar; the last zone may be short,
  /// matching the wire's whole-zone shape rule. A zoned image's model is a
  /// permanent property too: omit `zoneModel` for the existing host-managed
  /// sequential-write-required device, or explicitly choose `hostAware` for
  /// one that accepts conventional writes away from the write pointer.
  public static func create(
    path: String, blocks: UInt64, atomicUnit: UInt32 = 0, zoneBlocks: UInt64 = 0,
    zoneModel: BlockZoneModel? = nil
  ) throws -> HostedBlockDevice {
    let durableZoneModel = zoneBlocks == 0 ? BlockZoneModel.none : (zoneModel ?? .hostManaged)
    let zoneCount = zoneBlocks == 0 ? 0 : HostedZoneMetadata.count(blocks: blocks, zoneBlocks: zoneBlocks)
    guard blocks >= 4, blocks <= UInt64(Int64.max) / UInt64(blockBytes),
      atomicUnit == 0
        || (atomicUnit <= HostedAtomicJournal.maxUnitBlocks && UInt64(atomicUnit) <= blocks),
      zoneBlocks == 0 || (zoneBlocks <= blocks && zoneCount != nil && zoneCount! <= maxZones),
      (zoneBlocks == 0) == (durableZoneModel == .none),
      durableZoneModel != .none || zoneBlocks == 0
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
    var zonesFd: Int32 = -1
    var zones: [HostedZoneRecord] = []
    if zoneBlocks != 0, let count = zoneCount {
      do {
        let created = try createZoneMetadata(
          forImage: path, zoneBlocks: zoneBlocks, count: count, model: durableZoneModel)
        zonesFd = created.fd
        zones = created.zones
      } catch {
        if journalFd >= 0 {
          close(journalFd)
          unlink(HostedAtomicJournal.path(forImage: path))
        }
        try abandon(error as? HostedDiskError ?? .badGeometry)
      }
    }
    if let error = syncDirectory(of: path) {
      if journalFd >= 0 {
        close(journalFd)
        unlink(HostedAtomicJournal.path(forImage: path))
      }
      if zonesFd >= 0 {
        close(zonesFd)
        unlink(HostedZoneMetadata.path(forImage: path))
      }
      try abandon(error)
    }
    return HostedBlockDevice(
      fd: fd, path: path, blocks: blocks, readOnly: false, atomicUnit: atomicUnit,
      journalFd: journalFd, zoneBlocks: zoneBlocks, zoneModel: durableZoneModel,
      zonesFd: zonesFd, zones: zones)
  }

  /// Create and initialize the immutable geometry header plus both copies of
  /// every zone's first empty record. One sync covers creation; later record
  /// mutations carry their own sync before acknowledgement.
  private static func createZoneMetadata(
    forImage image: String, zoneBlocks: UInt64, count: UInt64, model: BlockZoneModel
  ) throws -> (fd: Int32, zones: [HostedZoneRecord]) {
    let path = HostedZoneMetadata.path(forImage: image)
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
    let bytes = UInt64(HostedZoneMetadata.headerBytes)
      + count * UInt64(HostedZoneMetadata.recordStride)
    guard bytes <= UInt64(Int64.max), ftruncate(fd, off_t(bytes)) == 0 else {
      try abandon(.io(errno))
    }
    let header = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedZoneMetadata.headerBytes, alignment: 16)
    HostedZoneMetadata.writeHeader(
      into: header, zoneBlocks: zoneBlocks, count: count, model: model)
    let headerWritten = HostedAtomicJournal.writeFully(fd, .init(header), at: 0)
    header.deallocate()
    guard headerWritten else { try abandon(.io(errno)) }
    let record = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedZoneMetadata.recordBytes, alignment: 16)
    var zones: [HostedZoneRecord] = []
    zones.reserveCapacity(Int(count))
    var written = true
    for zone in 0..<count {
      let initial = HostedZoneRecord(
        condition: .empty, writePointer: 0, generation: 1, writeID: 0, writeEpoch: 0)
      HostedZoneMetadata.writeRecord(into: record, zone: zone, value: initial)
      written = written
        && HostedAtomicJournal.writeFully(
          fd, .init(record), at: HostedZoneMetadata.recordOffset(zone, copy: 0))
        && HostedAtomicJournal.writeFully(
          fd, .init(record), at: HostedZoneMetadata.recordOffset(zone, copy: 1))
      zones.append(initial)
    }
    record.deallocate()
    guard written, fullSync(fd) else { try abandon(.io(errno)) }
    return (fd, zones)
  }

  /// Open and validate the zone sidecar when one exists. Absence is the
  /// ordinary random-write image format; presence makes zoned geometry a
  /// permanent property of the image, exactly as the atomic journal identity
  /// does for atomic units.
  private static func openZoneMetadata(
    forImage image: String, blocks: UInt64, readOnly: Bool
  ) throws -> (fd: Int32, zoneBlocks: UInt64, model: BlockZoneModel, zones: [HostedZoneRecord]) {
    let path = HostedZoneMetadata.path(forImage: image)
    #if os(macOS)
    let fd = Darwin.open(path, (readOnly ? O_RDONLY : O_RDWR) | O_CLOEXEC | O_NOFOLLOW)
    #else
    let fd = Glibc.open(path, (readOnly ? O_RDONLY : O_RDWR) | O_CLOEXEC | O_NOFOLLOW)
    #endif
    guard fd >= 0 else {
      let error = errno
      if error == ENOENT || error == ENOTDIR { return (-1, 0, .none, []) }
      throw HostedDiskError.io(error)
    }
    func fail(_ error: HostedDiskError) throws -> Never {
      close(fd)
      throw error
    }
    var st = stat()
    guard fstat(fd, &st) == 0, (st.st_mode & S_IFMT) == S_IFREG,
      st.st_size >= off_t(HostedZoneMetadata.headerBytes)
    else { try fail(.badGeometry) }
    let header = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedZoneMetadata.headerBytes, alignment: 16)
    let headerRead = HostedAtomicJournal.readFully(fd, header, at: 0)
    var geometry: (zoneBlocks: UInt64, count: UInt64, model: BlockZoneModel)?
    if headerRead { geometry = HostedZoneMetadata.readHeader(.init(header)) }
    header.deallocate()
    guard let geometry,
      HostedZoneMetadata.count(blocks: blocks, zoneBlocks: geometry.zoneBlocks) == geometry.count,
      geometry.count <= maxZones
    else { try fail(.badGeometry) }
    let expected = UInt64(HostedZoneMetadata.headerBytes)
      + geometry.count * UInt64(HostedZoneMetadata.recordStride)
    guard st.st_size == off_t(expected) else { try fail(.badGeometry) }

    let record = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedZoneMetadata.recordBytes, alignment: 16)
    defer { record.deallocate() }
    var zones: [HostedZoneRecord] = []
    zones.reserveCapacity(Int(geometry.count))
    for zone in 0..<geometry.count {
      let zoneStart = zone * geometry.zoneBlocks
      let zoneLength = min(geometry.zoneBlocks, blocks - zoneStart)
      var copies: [HostedZoneRecord?] = [nil, nil]
      for copy in 0..<2 {
        if HostedAtomicJournal.readFully(
          fd, record, at: HostedZoneMetadata.recordOffset(zone, copy: copy))
        {
          copies[copy] = HostedZoneMetadata.readRecord(
            .init(record), zone: zone, zoneLength: zoneLength)
        }
      }
      guard copies[0] != nil || copies[1] != nil else { try fail(.badGeometry) }
      let selected: HostedZoneRecord
      if let first = copies[0], let second = copies[1] {
        selected = second.generation >= first.generation ? second : first
      } else {
        selected = copies[0] ?? copies[1]!
      }
      zones.append(selected)
    }
    return (fd, geometry.zoneBlocks, geometry.model, zones)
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
    let zoneInfo: (fd: Int32, zoneBlocks: UInt64, model: BlockZoneModel, zones: [HostedZoneRecord])
    do {
      zoneInfo = try openZoneMetadata(forImage: path, blocks: blocks, readOnly: readOnly)
    } catch {
      close(fd)
      throw error
    }
    if readOnly {
      // A read-only open cannot replay an interrupted transaction, so it
      // does not open the journal at all and advertises no atomic unit.
      // Read-only opens are inspection, never the serving backend. Zone
      // state is still authenticated so inspection reports the real media
      // geometry without being able to mutate it.
      return HostedBlockDevice(
        fd: fd, path: path, blocks: blocks, readOnly: true,
        zoneBlocks: zoneInfo.zoneBlocks, zoneModel: zoneInfo.model,
        zonesFd: zoneInfo.fd, zones: zoneInfo.zones)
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
        return HostedBlockDevice(
          fd: fd, path: path, blocks: blocks, readOnly: false,
          zoneBlocks: zoneInfo.zoneBlocks, zoneModel: zoneInfo.model,
          zonesFd: zoneInfo.fd, zones: zoneInfo.zones)
      }
      close(fd)
      if zoneInfo.fd >= 0 { close(zoneInfo.fd) }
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
        journalFd: journalFd, generation: generation, zoneBlocks: zoneInfo.zoneBlocks,
        zoneModel: zoneInfo.model, zonesFd: zoneInfo.fd, zones: zoneInfo.zones)
    } catch {
      close(fd)
      close(journalFd)
      if zoneInfo.fd >= 0 { close(zoneInfo.fd) }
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

  /// Locate one write-like range inside exactly one zone. Zoned writes may
  /// be partial zones, but they may not cross a zone boundary: the write
  /// pointer belongs to the zone and a crossed record would otherwise have
  /// two contradictory orderings. Reads are deliberately not constrained by
  /// this helper.
  private func zoneLocation(
    _ lba: UInt64, count: UInt64
  ) -> (zone: UInt64, offset: UInt64, count: UInt64, length: UInt64)? {
    guard zoneBlocks != 0, count != 0, lba < blocks, count <= blocks - lba else { return nil }
    let zone = lba / zoneBlocks
    let zoneStart = zone * zoneBlocks
    let length = min(zoneBlocks, blocks - zoneStart)
    let offset = lba - zoneStart
    guard count <= length - offset else { return nil }
    return (zone, offset, count, length)
  }

  /// The current durable control state of the zone containing `lba`, for
  /// composition diagnostics and tests. The serving path uses the same lock;
  /// it never trusts a cached caller-side copy.
  public func zoneSnapshot(containing lba: UInt64) -> HostedZoneState? {
    guard zoneBlocks != 0, lba < blocks else { return nil }
    let zone = Int(lba / zoneBlocks)
    return zoneState.withLock { zones in
      guard zone < zones.count else { return nil }
      let record = zones[zone]
      return HostedZoneState(condition: record.condition, writePointer: record.writePointer)
    }
  }

  /// Decide how one write-like operation meets the target zone. On a
  /// host-managed device a first attempt starts exactly at the write pointer;
  /// a restart replay of an already finished operation ends exactly at it and
  /// carries the same scheduler identity under a new epoch. The persistent
  /// original identity distinguishes that replay from an unrelated rewrite at
  /// the same edge. A host-aware device instead admits conventional writes
  /// anywhere in a zone, even when full: rewriting the same bytes is a valid
  /// write there, so it needs no duplicate edge and never has to compare payloads
  /// merely to avoid moving the pointer twice.
  public func zoneWriteIntent(
    lba: UInt64, count: UInt64, requestID: UInt64, epoch: UInt64
  ) -> HostedZoneWriteIntent {
    guard !readOnly, let location = zoneLocation(lba, count: count) else { return .unsupported }
    let zone = Int(location.zone)
    return zoneState.withLock { zones in
      guard zone < zones.count else { return .unsupported }
      let record = zones[zone]
      if zoneModel == .hostAware { return .write }
      let pointer = record.writePointer
      if pointer == location.offset { return .write }
      if pointer == location.offset + location.count, record.writeID == requestID,
        record.writeEpoch != epoch
      { return .duplicate }
      return .unsupported
    }
  }

  /// Persist one verified zone record copy and synchronize it before the
  /// operation is acknowledged. Generation parity selects the copy, so a
  /// power loss tearing the new copy leaves the previous acknowledged copy
  /// intact for the next open.
  private func writeZoneRecord(_ zone: UInt64, record: HostedZoneRecord) -> Bool {
    guard zonesFd >= 0 else { return false }
    let encoded = UnsafeMutableRawBufferPointer.allocate(
      byteCount: HostedZoneMetadata.recordBytes, alignment: 16)
    defer { encoded.deallocate() }
    HostedZoneMetadata.writeRecord(into: encoded, zone: zone, value: record)
    return HostedAtomicJournal.writeFully(
      zonesFd, .init(encoded), at: HostedZoneMetadata.recordOffset(zone, copy: Int(record.generation & 1)))
      && Self.fullSync(zonesFd)
  }

  /// Commit the write-pointer effect of a successful transfer. The image is
  /// synchronized before the control record so the durable control plane can
  /// never say data was sequential-media truth while the data itself is not
  /// durable. That makes zoned writes stronger than ordinary writes (flush
  /// still exists for callers and for non-zoned images); correctness of the
  /// pointer depends on it.
  ///
  /// Host-managed writes must begin at the pointer and advance it. Host-aware
  /// conventional writes may begin elsewhere: they open an empty or closed
  /// zone implicitly, but only a write beginning exactly at the pointer
  /// advances it. A replay of that sequential write begins behind the
  /// advanced pointer and therefore remains an ordinary idempotent rewrite
  /// rather than a second advance.
  public func finishZoneWrite(
    lba: UInt64, count: UInt64, requestID: UInt64, epoch: UInt64
  ) -> Bool {
    guard !readOnly, let location = zoneLocation(lba, count: count), Self.fullSync(fd)
    else { return false }
    let zone = Int(location.zone)
    return zoneState.withLock { zones in
      guard zone < zones.count else { return false }
      let old = zones[zone]
      if zoneModel == .hostManaged,
        old.writePointer != location.offset || old.condition == .full
      { return false }

      let sequential = old.writePointer == location.offset
      let end = sequential ? location.offset + location.count : old.writePointer
      let condition: HostedZoneCondition
      if sequential, end == location.length {
        condition = .full
      } else if old.condition == .full {
        condition = .full
      } else if old.condition == .explicitOpen {
        condition = .explicitOpen
      } else {
        condition = .implicitOpen
      }
      let unchanged = condition == old.condition && end == old.writePointer
      if unchanged { return true }
      let record = HostedZoneRecord(
        condition: condition, writePointer: end, generation: old.generation + 1,
        writeID: sequential ? requestID : old.writeID,
        writeEpoch: sequential ? epoch : old.writeEpoch)
      guard writeZoneRecord(location.zone, record: record) else { return false }
      zones[zone] = record
      return true
    }
  }

  private func commitZoneState(
    _ zone: UInt64, condition: HostedZoneCondition, writePointer: UInt64,
    clearWriteIdentity: Bool = false
  ) -> Bool {
    let index = Int(zone)
    return zoneState.withLock { zones in
      guard index < zones.count else { return false }
      let record = HostedZoneRecord(
        condition: condition, writePointer: writePointer, generation: zones[index].generation + 1,
        writeID: clearWriteIdentity ? 0 : zones[index].writeID,
        writeEpoch: clearWriteIdentity ? 0 : zones[index].writeEpoch)
      guard writeZoneRecord(zone, record: record) else { return false }
      zones[index] = record
      return true
    }
  }

  /// Execute one whole-zone management command. The state machine is the
  /// active zoned-device machine: open makes an empty or closed zone
  /// explicitly open, close parks an open zone, finish makes it full by
  /// moving the pointer to the end, and reset empties it for reuse. Replays
  /// are idempotent: repeating an already achieved open, close or finish is
  /// success, and reset may zero the same zone again. Reset returns zeroed
  /// bytes; stale bytes would also be a legal undefined post-reset value,
  /// but zeroing keeps the hosted medium deterministic and avoids serving
  /// secrets from a previous use of the zone.
  public func zone(_ lba: UInt64, count: UInt64, action: ZoneAction) -> HostedZoneUpdate {
    guard !readOnly, zoneBlocks != 0, action != .none, count != 0, lba < blocks,
      lba % zoneBlocks == 0, count == min(zoneBlocks, blocks - lba)
    else { return .unsupported }
    let zone = lba / zoneBlocks
    let zoneIndex = Int(zone)
    let length = count
    let current = zoneState.withLock { zones -> HostedZoneRecord? in
      zoneIndex < zones.count ? zones[zoneIndex] : nil
    }
    guard let current else { return .unsupported }

    var targetCondition = current.condition
    var targetPointer = current.writePointer
    var changesState = false
    switch action {
    case .open:
      guard current.condition != .full else { return .unsupported }
      targetCondition = .explicitOpen
      changesState = current.condition != .explicitOpen
    case .close:
      if current.condition == .implicitOpen || current.condition == .explicitOpen {
        targetCondition = .closed
        changesState = true
      }
    case .finish:
      targetCondition = .full
      targetPointer = length
      changesState = current.condition != .full || current.writePointer != length
    case .reset:
      guard zero(lba, count: count) else { return .media }
      targetCondition = .empty
      targetPointer = 0
      changesState = true
    case .none:
      return .unsupported
    }
    if action == .reset, !Self.fullSync(fd) { return .media }
    guard changesState else { return .ok }
    return commitZoneState(
      zone, condition: targetCondition, writePointer: targetPointer,
      clearWriteIdentity: action == .finish || action == .reset)
      ? .ok : .media
  }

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

  /// Synchronize the directory entry creation itself. The image and its
  /// sidecars can be individually durable while a power loss still drops
  /// their names from the parent directory; create is not allowed to report
  /// that state as a new durable disk. A relative image path has the current
  /// directory as its parent, not no parent at all.
  private static func syncDirectory(of path: String) -> HostedDiskError? {
    let dir: String
    if let slash = path.lastIndex(of: "/") {
      dir = slash == path.startIndex ? "/" : String(path[..<slash])
    } else {
      dir = "."
    }
    #if os(macOS)
    let d = Darwin.open(dir, O_RDONLY | O_CLOEXEC)
    #else
    let d = Glibc.open(dir, O_RDONLY | O_CLOEXEC)
    #endif
    guard d >= 0 else { return .io(errno) }
    let synced = fullSync(d)
    let error = errno
    close(d)
    return synced ? nil : .io(error)
  }
}
