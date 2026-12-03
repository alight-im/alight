// Tarwin §6.5 rule 1 and §29.1: the slots' boot sets where `tarboot` reads
// them. On a UEFI platform `tarboot` loads the selected slot's archive and
// detached signature as `\EFI\TARWIN\BOOT-A.TIR` and `BOOT-A.SIG` (`-B` for
// the other slot) from the FAT volume it was started from. `EspBootSets` is
// the update's `BootSetStore` over that volume: it replaces exactly those
// two files of the slot that is not running, in an order in which a power
// cut at any write leaves a FAT volume every reader accepts (decision
// UP-027).

import TarwinBoot

/// The blocks of the EFI system partition. A block is one logical sector of
/// the volume; `read` and `write` move exactly one. A completed `flush`
/// means every earlier write is on stable storage.
public protocol EspMedia {
  var blockBytes: Int { get }
  var blocks: UInt64 { get }
  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool
  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool
  func flush() -> Bool
}

/// The layout of a FAT16 or FAT32 volume, from its boot sector.
struct FatLayout {
  var sectorBytes = 0
  var clusterSectors: UInt64 = 0
  var fatStart: UInt64 = 0
  var fatSectors: UInt64 = 0
  /// How many FAT copies a change is written to, and the first of them.
  var fatCopies: UInt64 = 0
  var fatFirstCopy: UInt64 = 0
  /// The fixed root directory of FAT16; no sectors on FAT32.
  var rootStart: UInt64 = 0
  var rootSectors: UInt64 = 0
  /// The root directory's first cluster on FAT32; zero on FAT16.
  var rootCluster: UInt32 = 0
  var dataStart: UInt64 = 0
  /// Data clusters; they are numbered from 2.
  var clusters: UInt32 = 0
  var wide = false
  /// The FAT32 information sector, or zero.
  var informationSector: UInt64 = 0

  var clusterBytes: Int { sectorBytes * Int(clusterSectors) }
  var endOfChain: UInt32 { wide ? 0x0fff_ffff : 0xffff }
  var badCluster: UInt32 { wide ? 0x0fff_fff7 : 0xfff7 }

  func sector(of cluster: UInt32) -> UInt64 { dataStart + UInt64(cluster - 2) * clusterSectors }
  func isData(_ value: UInt32) -> Bool { value >= 2 && value - 2 < clusters }
  func isEnd(_ value: UInt32) -> Bool { value >= (wide ? 0x0fff_fff8 : 0xfff8) }

  /// Nil for anything but a FAT16 or FAT32 volume that lies within `blocks`
  /// blocks of `sectorBytes` bytes.
  init?(bootSector b: UnsafeRawBufferPointer, blocks: UInt64) {
    func word(_ at: Int, _ count: Int) -> UInt64 { littleWord(b, at: at, count: count) }
    let size = b.count
    guard size >= 512, size <= 4096, size & (size - 1) == 0, b[510] == 0x55, b[511] == 0xaa,
      word(11, 2) == UInt64(size)
    else { return nil }
    let perCluster = word(13, 1)
    let reserved = word(14, 2)
    let copies = word(16, 1)
    let rootEntries = word(17, 2)
    let total = word(19, 2) != 0 ? word(19, 2) : word(32, 4)
    let fat = word(22, 2) != 0 ? word(22, 2) : word(36, 4)
    guard perCluster != 0, perCluster & (perCluster - 1) == 0, reserved != 0, copies != 0, fat != 0,
      total <= blocks
    else { return nil }
    let root = (rootEntries * 32 + UInt64(size) - 1) / UInt64(size)
    let data = reserved + copies * fat + root
    guard total > data else { return nil }
    let count = (total - data) / perCluster
    // Fewer clusters is FAT12, which packs entries across sectors.
    guard count >= 4085, count < 0x0fff_fff5 else { return nil }
    sectorBytes = size
    clusterSectors = perCluster
    fatStart = reserved
    fatSectors = fat
    fatCopies = copies
    dataStart = data
    clusters = UInt32(count)
    wide = count >= 65525
    if wide {
      // FAT32 has no fixed root and names the root's first cluster.
      guard rootEntries == 0, word(22, 2) == 0, word(42, 2) == 0 else { return nil }
      rootCluster = UInt32(word(44, 4))
      guard isData(rootCluster) else { return nil }
      let flags = word(40, 2)
      if flags & 0x80 != 0 {
        // Mirroring is off: one FAT is live and the only one written.
        guard flags & 0x0f < copies else { return nil }
        fatFirstCopy = flags & 0x0f
        fatCopies = 1
      }
      let information = word(48, 2)
      informationSector = information != 0 && information < reserved ? information : 0
    } else {
      guard rootEntries != 0 else { return nil }
      rootStart = reserved + copies * fat
      rootSectors = root
    }
    let entryBytes: UInt64 = wide ? 4 : 2
    guard (UInt64(count) + 2) * entryBytes <= fat * UInt64(size) else { return nil }
  }
}

/// A position in a directory: where the next entry is read from.
struct FatDirectoryCursor {
  /// The cluster being read; zero in FAT16's fixed root.
  var cluster: UInt32
  var sector: UInt64
  var sectorsLeft: UInt64
  var offset = 0
  var visited: UInt32 = 0
  /// The chain is damaged; nothing after this point can be trusted.
  var damaged = false
}

/// One 32-byte directory entry and where it is.
struct FatEntry {
  var sector: UInt64
  var offset: Int
  var first: UInt8
  var attributes: UInt8
  var cluster: UInt32
  var size: UInt32

  /// Never used, and so is everything after it in the directory.
  var isEnd: Bool { first == 0 }
  var isFree: Bool { first == 0 || first == 0xe5 }
  /// A file or directory, not a long-name part or the volume label.
  var isObject: Bool { !isFree && attributes & 0x08 == 0 }
  var isDirectory: Bool { attributes & 0x10 != 0 }
}

/// The two objects of a slot's boot set as 8.3 directory names.
func bootSetNames(_ slot: BootSlot) -> (archive: StaticString, signature: StaticString) {
  slot == .a ? ("BOOT-A  TIR", "BOOT-A  SIG") : ("BOOT-B  TIR", "BOOT-B  SIG")
}

/// The file of a train carried on a FAT volume, as an 8.3 directory name in
/// `\EFI\TARWIN\TRAIN` (decision UP-036).
func trainFileName(_ artifact: TrainArtifact, slot: BootSlot) -> StaticString {
  switch (artifact, slot) {
  case (.manifest, .a): return "TRAIN-A MAN"
  case (.manifest, .b): return "TRAIN-B MAN"
  case (.signature, .a): return "TRAIN-A SIG"
  case (.signature, .b): return "TRAIN-B SIG"
  case (.bootSet, .a): return "BOOT-A  TIR"
  case (.bootSet, .b): return "BOOT-B  TIR"
  case (.bootSetSignature, .a): return "BOOT-A  SIG"
  case (.bootSetSignature, .b): return "BOOT-B  SIG"
  case (.delta, .a): return "IMAGE-A TDL"
  case (.delta, .b): return "IMAGE-B TDL"
  }
}

/// A file found on the volume and how far a reader has followed its chain.
public struct EspFile {
  let first: UInt32
  public let size: UInt64
  /// The cluster holding the bytes from `index` clusters into the file.
  var index: UInt64 = 0
  var cluster: UInt32

  init(first: UInt32, size: UInt64) {
    self.first = first
    self.size = size
    cluster = first
  }
}

public enum EspFileOpen {
  case file(EspFile)
  /// The volume holds no such file.
  case absent
  /// The volume could not be read, or the directory's chain is damaged.
  case unreadable
}

/// The most nested a directory may be for lost clusters to be reclaimed.
let fatReclaimDepth = 16

/// The slots' boot sets on the EFI system partition, as the update's
/// `BootSetStore`.
///
/// `scratch` holds two sectors of working memory and, after them, the room
/// a boot set is read back into; that room bounds the archive and signature
/// together, and must hold one bit per cluster for lost clusters to be
/// reclaimed when the volume is full.
public struct EspBootSets<M: EspMedia>: BootSetStore {
  let media: M
  let layout: FatLayout
  let scratch: UnsafeMutableRawBufferPointer
  var fatSector: UInt64? = nil
  var fatDirty = false
  var directorySector: UInt64? = nil

  /// Nil when `media` does not hold a FAT16 or FAT32 volume, or `scratch`
  /// is smaller than three sectors.
  public init?(media: M, scratch: UnsafeMutableRawBufferPointer) {
    let size = media.blockBytes
    guard size >= 512, size <= 4096, scratch.baseAddress != nil, scratch.count >= 3 * size,
      media.blocks > 0
    else { return nil }
    let first = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<size])
    guard media.read(0, into: first),
      let layout = FatLayout(bootSector: UnsafeRawBufferPointer(first), blocks: media.blocks)
    else { return nil }
    self.media = media
    self.layout = layout
    self.scratch = scratch
  }

  private var fatPage: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(rebasing: scratch[0..<layout.sectorBytes])
  }
  private var page: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(rebasing: scratch[layout.sectorBytes..<(2 * layout.sectorBytes)])
  }
  private var room: UnsafeMutableRawBufferPointer {
    UnsafeMutableRawBufferPointer(rebasing: scratch[(2 * layout.sectorBytes)...])
  }

  /// The largest archive and signature, together, that can be read back.
  public var readCapacity: Int { room.count }

  // MARK: The allocation table

  /// Write the cached FAT sector to every copy that mirrors it.
  private mutating func settleTable() -> Bool {
    guard fatDirty, let sector = fatSector else { return true }
    var copy: UInt64 = 0
    while copy < layout.fatCopies {
      let at = layout.fatStart + (layout.fatFirstCopy + copy) * layout.fatSectors + sector
      guard media.write(at, from: UnsafeRawBufferPointer(fatPage)) else { return false }
      copy += 1
    }
    fatDirty = false
    return true
  }

  /// Make every mirrored copy of the FAT equal to the first. A power cut
  /// between the writes of one sector's copies leaves them different; the
  /// first is written first, so it is the newer, and either is sound.
  private mutating func mirrorTable() -> Bool {
    guard layout.fatCopies > 1 else { return true }
    let size = layout.sectorBytes
    let other = UnsafeMutableRawBufferPointer(rebasing: room[0..<size])
    directorySector = nil
    var changed = false
    var sector: UInt64 = 0
    while sector < layout.fatSectors {
      guard media.read(layout.fatStart + sector, into: page) else { return false }
      var copy: UInt64 = 1
      while copy < layout.fatCopies {
        let at = layout.fatStart + copy * layout.fatSectors + sector
        guard media.read(at, into: other) else { return false }
        var same = true
        var word = 0
        while word < size {
          if page.loadUnaligned(fromByteOffset: word, as: UInt64.self)
            != other.loadUnaligned(fromByteOffset: word, as: UInt64.self)
          {
            same = false
            break
          }
          word += 8
        }
        if !same {
          guard media.write(at, from: UnsafeRawBufferPointer(page)) else { return false }
          changed = true
        }
        copy += 1
      }
      sector += 1
    }
    return !changed || media.flush()
  }

  private mutating func tablePage(for cluster: UInt32) -> Int? {
    let width: UInt64 = layout.wide ? 4 : 2
    let byte = UInt64(cluster) * width
    let sector = byte / UInt64(layout.sectorBytes)
    if fatSector != sector {
      guard settleTable() else { return nil }
      fatSector = nil
      guard
        media.read(
          layout.fatStart + layout.fatFirstCopy * layout.fatSectors + sector, into: fatPage)
      else { return nil }
      fatSector = sector
    }
    return Int(byte % UInt64(layout.sectorBytes))
  }

  /// What the table records for `cluster`: zero when it is free.
  private mutating func link(_ cluster: UInt32) -> UInt32? {
    guard let at = tablePage(for: cluster) else { return nil }
    let raw = UnsafeRawBufferPointer(fatPage)
    return layout.wide
      ? UInt32(littleWord(raw, at: at, count: 4)) & 0x0fff_ffff
      : UInt32(littleWord(raw, at: at, count: 2))
  }

  private mutating func setLink(_ cluster: UInt32, _ value: UInt32) -> Bool {
    guard let at = tablePage(for: cluster) else { return false }
    if layout.wide {
      // The top four bits of a FAT32 entry are not the writer's.
      let kept = UInt64(fatPage[at + 3] & 0xf0) << 24
      putLittle(fatPage, at: at, count: 4, value: kept | UInt64(value & 0x0fff_ffff))
    } else {
      putLittle(fatPage, at: at, count: 2, value: UInt64(value))
    }
    fatDirty = true
    return true
  }

  // MARK: Directories

  private func rootCursor() -> FatDirectoryCursor {
    layout.wide
      ? cursor(at: layout.rootCluster)
      : FatDirectoryCursor(cluster: 0, sector: layout.rootStart, sectorsLeft: layout.rootSectors)
  }

  private func cursor(at cluster: UInt32) -> FatDirectoryCursor {
    FatDirectoryCursor(
      cluster: cluster, sector: layout.sector(of: cluster), sectorsLeft: layout.clusterSectors)
  }

  private mutating func loadDirectory(_ sector: UInt64) -> Bool {
    if directorySector == sector { return true }
    directorySector = nil
    guard media.read(sector, into: page) else { return false }
    directorySector = sector
    return true
  }

  /// The next entry of a directory, used or not; nil at the end of its
  /// sectors, on a read error and on a damaged chain (`cursor.damaged`).
  private mutating func next(_ cursor: inout FatDirectoryCursor) -> FatEntry? {
    if cursor.damaged { return nil }
    if cursor.offset == layout.sectorBytes {
      if cursor.sectorsLeft > 1 {
        cursor.sectorsLeft -= 1
        cursor.sector += 1
      } else {
        guard cursor.cluster != 0 else { return nil }
        guard let following = link(cursor.cluster) else {
          cursor.damaged = true
          return nil
        }
        if layout.isEnd(following) { return nil }
        guard layout.isData(following) else {
          cursor.damaged = true
          return nil
        }
        cursor.cluster = following
        cursor.sector = layout.sector(of: following)
        cursor.sectorsLeft = layout.clusterSectors
      }
      cursor.offset = 0
    }
    // A directory holds at most 65,536 entries; more is a cycle.
    guard cursor.visited < 65536, loadDirectory(cursor.sector) else {
      cursor.damaged = true
      return nil
    }
    cursor.visited += 1
    let at = cursor.offset
    cursor.offset += 32
    let raw = UnsafeRawBufferPointer(page)
    var cluster = UInt32(littleWord(raw, at: at + 26, count: 2))
    if layout.wide { cluster |= UInt32(littleWord(raw, at: at + 20, count: 2)) << 16 }
    return FatEntry(
      sector: cursor.sector, offset: at, first: raw[at], attributes: raw[at + 11],
      cluster: cluster, size: UInt32(littleWord(raw, at: at + 28, count: 4)))
  }

  /// Whether the entry last returned by `next` has the 8.3 name `name`.
  private func named(_ entry: FatEntry, _ name: StaticString) -> Bool {
    guard entry.isObject, name.utf8CodeUnitCount == 11 else { return false }
    for i in 0..<11 where page[entry.offset + i] != name.utf8Start[i] { return false }
    return true
  }

  private struct Lookup {
    var found: FatEntry? = nil
    /// The first unused entry, for a name that is not there.
    var free: FatEntry? = nil
    /// The directory's last cluster, when it ends without an unused entry.
    var lastCluster: UInt32 = 0
    var damaged = false
  }

  private mutating func look(for name: StaticString, in start: FatDirectoryCursor) -> Lookup {
    var cursor = start
    var result = Lookup()
    while let entry = next(&cursor) {
      if entry.isFree {
        if result.free == nil { result.free = entry }
        if entry.isEnd { return result }
      } else if named(entry, name) {
        result.found = entry
        return result
      }
    }
    result.damaged = cursor.damaged
    result.lastCluster = cursor.cluster
    return result
  }

  /// The directory `tarboot` reads the slots' boot sets from.
  private mutating func bootDirectory() -> FatDirectoryCursor? {
    guard let efi = look(for: "EFI        ", in: rootCursor()).found, efi.isDirectory,
      layout.isData(efi.cluster),
      let tarwin = look(for: "TARWIN     ", in: cursor(at: efi.cluster)).found,
      tarwin.isDirectory, layout.isData(tarwin.cluster)
    else { return nil }
    return cursor(at: tarwin.cluster)
  }

  // MARK: Reading a carried train

  /// The directory `name` of the directory at `cursor`; `cursor` is left
  /// unchanged and `unreadable` set when it could not be searched.
  private mutating func descend(
    _ name: StaticString, _ cursor: inout FatDirectoryCursor, unreadable: inout Bool
  ) -> Bool {
    let found = look(for: name, in: cursor)
    if found.damaged {
      unreadable = true
      return false
    }
    guard let entry = found.found, entry.isDirectory, layout.isData(entry.cluster) else {
      return false
    }
    cursor = self.cursor(at: entry.cluster)
    return true
  }

  /// Find the file that holds `artifact` of the train carried for `slot`,
  /// in `\EFI\TARWIN\TRAIN`.
  public mutating func open(_ artifact: TrainArtifact, slot: BootSlot) -> EspFileOpen {
    var directory = rootCursor()
    var unreadable = false
    guard descend("EFI        ", &directory, unreadable: &unreadable),
      descend("TARWIN     ", &directory, unreadable: &unreadable),
      descend("TRAIN      ", &directory, unreadable: &unreadable)
    else { return unreadable ? .unreadable : .absent }
    let found = look(for: trainFileName(artifact, slot: slot), in: directory)
    if found.damaged { return .unreadable }
    guard let entry = found.found, !entry.isDirectory else { return .absent }
    if entry.size == 0 { return .file(EspFile(first: 0, size: 0)) }
    guard layout.isData(entry.cluster) else { return .absent }
    return .file(EspFile(first: entry.cluster, size: UInt64(entry.size)))
  }

  /// Copy bytes of `file` from `offset` into `buffer`: how many, zero at the
  /// end of the file or of a chain shorter than its size, nil when the media
  /// could not be read before any byte was delivered. Reading onward from
  /// where the last read ended follows one link for each cluster crossed.
  public mutating func read(
    _ file: inout EspFile, at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard offset < file.size, buffer.count > 0 else { return 0 }
    let count = Int(min(UInt64(buffer.count), file.size - offset))
    let unit = UInt64(layout.clusterBytes)
    let sector = layout.sectorBytes
    let wanted = offset / unit
    if wanted < file.index {
      file.index = 0
      file.cluster = file.first
    }
    while file.index < wanted {
      guard let following = link(file.cluster) else { return nil }
      guard layout.isData(following) else { return 0 }
      file.cluster = following
      file.index += 1
    }
    var done = 0
    var position = offset
    while done < count {
      if position / unit != file.index {
        guard let following = link(file.cluster) else { return done == 0 ? nil : done }
        guard layout.isData(following) else { return done }
        file.cluster = following
        file.index += 1
      }
      let within = Int(position % unit)
      let block = layout.sector(of: file.cluster) + UInt64(within / sector)
      let skip = within % sector
      let take = min(sector - skip, count - done)
      if take == sector {
        guard
          media.read(
            block, into: UnsafeMutableRawBufferPointer(rebasing: buffer[done..<(done + sector)]))
        else { return done == 0 ? nil : done }
      } else {
        directorySector = nil
        guard media.read(block, into: page) else { return done == 0 ? nil : done }
        UnsafeMutableRawBufferPointer(rebasing: buffer[done..<(done + take)])
          .copyMemory(from: UnsafeRawBufferPointer(rebasing: page[skip..<(skip + take)]))
      }
      done += take
      position += UInt64(take)
    }
    return done
  }

  /// Rewrite an entry's first cluster and size: one sector write.
  private mutating func point(_ entry: FatEntry, to cluster: UInt32, size: UInt32) -> Bool {
    guard loadDirectory(entry.sector) else { return false }
    let at = entry.offset
    if layout.wide { putLittle(page, at: at + 20, count: 2, value: UInt64(cluster >> 16)) }
    putLittle(page, at: at + 26, count: 2, value: UInt64(cluster & 0xffff))
    putLittle(page, at: at + 28, count: 4, value: UInt64(size))
    guard media.write(entry.sector, from: UnsafeRawBufferPointer(page)) else {
      directorySector = nil
      return false
    }
    return true
  }

  // MARK: Replacing a file

  /// Make `name` an empty file and free what it held. The entry is emptied
  /// durably first: a cut while the chain is being freed leaves clusters no
  /// file names, which no reader sees and `reclaim` returns.
  private mutating func empty(_ name: StaticString, in directory: FatDirectoryCursor) -> Bool {
    let found = look(for: name, in: directory)
    guard !found.damaged else { return false }
    guard let entry = found.found else { return true }
    guard !entry.isDirectory else { return false }
    if entry.cluster == 0 && entry.size == 0 { return true }
    guard point(entry, to: 0, size: 0), media.flush() else { return false }
    var cluster = entry.cluster
    var freed: UInt32 = 0
    while layout.isData(cluster), freed < layout.clusters {
      guard let following = link(cluster) else { return false }
      // A free entry inside a chain: the rest is not this file's to free.
      if following == 0 { break }
      guard setLink(cluster, 0) else { return false }
      freed += 1
      cluster = following
    }
    return settleTable()
  }

  private enum Stored { case done, full, failed }

  /// Give `name` the content `bytes`. The data goes into free clusters, then
  /// the table links them, and the directory entry names them last.
  private mutating func store(
    _ bytes: UnsafeRawBufferPointer, as name: StaticString, in directory: FatDirectoryCursor
  ) -> Stored {
    let unit = layout.clusterBytes
    let sector = layout.sectorBytes
    guard bytes.count > 0, UInt64(bytes.count) <= UInt64(UInt32.max) else { return .failed }
    let wanted = (bytes.count + unit - 1) / unit
    let limit = layout.clusters + 2

    // The data, into the free clusters in ascending order. Nothing on the
    // volume refers to them yet.
    var cluster: UInt32 = 2
    var written = 0
    var first: UInt32 = 0
    while written < wanted {
      guard cluster < limit else { return .full }
      guard let value = link(cluster) else { return .failed }
      if value == 0 {
        if first == 0 { first = cluster }
        var block = layout.sector(of: cluster)
        var offset = written * unit
        let end = min(offset + unit, bytes.count)
        while offset < end {
          if end - offset >= sector {
            guard media.write(block, from: UnsafeRawBufferPointer(rebasing: bytes[offset..<(offset + sector)]))
            else { return .failed }
          } else {
            directorySector = nil
            page.initializeMemory(as: UInt8.self, repeating: 0)
            page.copyMemory(from: UnsafeRawBufferPointer(rebasing: bytes[offset..<end]))
            guard media.write(block, from: UnsafeRawBufferPointer(page)) else { return .failed }
          }
          offset += sector
          block += 1
        }
        written += 1
      }
      cluster += 1
    }
    guard media.flush() else { return .failed }

    // The same clusters again, now linked. Until the entry below names the
    // first of them they are clusters no file names.
    cluster = first
    var previous: UInt32 = 0
    var linked = 0
    while linked < wanted {
      guard cluster < limit, let value = link(cluster) else { return .failed }
      if value == 0 {
        if previous != 0 { guard setLink(previous, cluster) else { return .failed } }
        previous = cluster
        linked += 1
      }
      cluster += 1
    }
    guard setLink(previous, layout.endOfChain), settleTable(), media.flush() else { return .failed }

    let found = look(for: name, in: directory)
    guard !found.damaged else { return .failed }
    if let entry = found.found {
      guard point(entry, to: first, size: UInt32(bytes.count)) else { return .failed }
    } else {
      var slot = found.free
      if slot == nil {
        switch extend(directoryEndingAt: found.lastCluster) {
        case .done: slot = look(for: name, in: directory).free
        case .full: return .full
        case .failed: return .failed
        }
      }
      guard let slot, loadDirectory(slot.sector) else { return .failed }
      let at = slot.offset
      for i in 0..<32 { page[at + i] = i < 11 ? name.utf8Start[i] : 0 }
      page[at + 11] = 0x20
      // 1 January 1980, the first date the format can express.
      putLittle(page, at: at + 16, count: 2, value: 0x21)
      putLittle(page, at: at + 18, count: 2, value: 0x21)
      putLittle(page, at: at + 24, count: 2, value: 0x21)
      guard media.write(slot.sector, from: UnsafeRawBufferPointer(page)) else {
        directorySector = nil
        return .failed
      }
      guard
        point(
          FatEntry(
            sector: slot.sector, offset: at, first: page[at], attributes: 0x20, cluster: 0, size: 0),
          to: first, size: UInt32(bytes.count))
      else { return .failed }
    }
    return media.flush() ? .done : .failed
  }

  /// Add one zeroed cluster to a directory that has no unused entry.
  private mutating func extend(directoryEndingAt last: UInt32) -> Stored {
    // FAT16's fixed root cannot grow; `\EFI\TARWIN` is never the root.
    guard layout.isData(last) else { return .failed }
    var cluster: UInt32 = 2
    while true {
      guard cluster < layout.clusters + 2 else { return .full }
      guard let value = link(cluster) else { return .failed }
      if value == 0 { break }
      cluster += 1
    }
    directorySector = nil
    page.initializeMemory(as: UInt8.self, repeating: 0)
    var block = layout.sector(of: cluster)
    for _ in 0..<layout.clusterSectors {
      guard media.write(block, from: UnsafeRawBufferPointer(page)) else { return .failed }
      block += 1
    }
    guard media.flush(), setLink(cluster, layout.endOfChain), settleTable(), media.flush(),
      setLink(last, cluster), settleTable(), media.flush()
    else { return .failed }
    return .done
  }

  /// Stop the FAT32 information sector from stating a free count this
  /// writer does not maintain; readers then count for themselves.
  private mutating func disownFreeCount() -> Bool {
    guard layout.informationSector != 0 else { return true }
    directorySector = nil
    guard media.read(layout.informationSector, into: page) else { return false }
    let raw = UnsafeRawBufferPointer(page)
    guard littleWord(raw, at: 0, count: 4) == 0x4161_5252,
      littleWord(raw, at: 484, count: 4) == 0x6141_7272
    else { return true }
    if littleWord(raw, at: 488, count: 4) == 0xffff_ffff
      && littleWord(raw, at: 492, count: 4) == 0xffff_ffff
    {
      return true
    }
    putLittle(page, at: 488, count: 4, value: 0xffff_ffff)
    putLittle(page, at: 492, count: 4, value: 0xffff_ffff)
    return media.write(layout.informationSector, from: UnsafeRawBufferPointer(page))
      && media.flush()
  }

  // MARK: Lost clusters

  private func marked(_ cluster: UInt32) -> Bool {
    room[Int(cluster >> 3)] & (1 << UInt8(cluster & 7)) != 0
  }

  /// Mark a chain; false when it is damaged or shares a cluster with a
  /// chain already marked.
  private mutating func mark(chainAt start: UInt32) -> Bool {
    var cluster = start
    while true {
      guard layout.isData(cluster), !marked(cluster) else { return false }
      room[Int(cluster >> 3)] |= 1 << UInt8(cluster & 7)
      guard let following = link(cluster) else { return false }
      if layout.isEnd(following) { return true }
      cluster = following
    }
  }

  /// Free every cluster the table holds allocated that no file or directory
  /// names: what an interrupted replacement leaves behind. The whole tree is
  /// read, so this runs only when the volume has no room. Nothing is changed
  /// unless every chain on the volume is sound. Returns the clusters freed,
  /// or nil when the volume cannot be judged.
  public mutating func reclaim() -> UInt32? {
    let limit = layout.clusters + 2
    guard room.count >= Int(limit + 7) / 8 else { return nil }
    for i in 0..<(Int(limit + 7) / 8) { room[i] = 0 }
    var stack = InlineArray<16, FatDirectoryCursor>(
      repeating: FatDirectoryCursor(cluster: 0, sector: 0, sectorsLeft: 0))
    var depth = 0
    if layout.wide { guard mark(chainAt: layout.rootCluster) else { return nil } }
    stack[0] = rootCursor()
    while true {
      var cursor = stack[depth]
      let entry = next(&cursor)
      stack[depth] = cursor
      guard !cursor.damaged else { return nil }
      guard let entry, !entry.isEnd else {
        if depth == 0 { break }
        depth -= 1
        continue
      }
      // The entries for a directory itself and its parent name no new chain.
      guard entry.isObject, entry.first != 0x2e else { continue }
      if entry.cluster == 0 {
        guard !entry.isDirectory else { return nil }
        continue
      }
      guard mark(chainAt: entry.cluster) else { return nil }
      if entry.isDirectory {
        guard depth + 1 < fatReclaimDepth else { return nil }
        depth += 1
        stack[depth] = self.cursor(at: entry.cluster)
      }
    }
    var freed: UInt32 = 0
    var cluster: UInt32 = 2
    while cluster < limit {
      guard let value = link(cluster) else { return nil }
      if value != 0, value != layout.badCluster, !marked(cluster) {
        guard setLink(cluster, 0) else { return nil }
        freed += 1
      }
      cluster += 1
    }
    guard settleTable(), media.flush() else { return nil }
    return freed
  }

  // MARK: BootSetStore

  public mutating func write(_ bootSet: BootSetObjects, slot: BootSlot) -> Bool {
    let ok = replace(bootSet, slot: slot)
    if !ok {
      // Nothing cached is trusted after a failure.
      fatSector = nil
      fatDirty = false
      directorySector = nil
    }
    return ok
  }

  private mutating func replace(_ bootSet: BootSetObjects, slot: BootSlot) -> Bool {
    let names = bootSetNames(slot)
    guard bootSet.archive.count > 0, bootSet.signature.count > 0,
      mirrorTable(), let directory = bootDirectory(), disownFreeCount(),
      // Both old objects go first: from here until both new ones are in
      // place the slot holds no boot set that authenticates.
      empty(names.signature, in: directory), empty(names.archive, in: directory), media.flush()
    else { return false }
    var reclaimed = false
    var archiveStored = false
    while true {
      var result = archiveStored ? Stored.done : store(bootSet.archive, as: names.archive, in: directory)
      if result == .done {
        archiveStored = true
        result = store(bootSet.signature, as: names.signature, in: directory)
      }
      switch result {
      case .done: return true
      case .failed: return false
      case .full:
        guard !reclaimed, let freed = reclaim(), freed != 0 else { return false }
        reclaimed = true
      }
    }
  }

  /// Read one file's chain into `output`, which is exactly its size.
  private mutating func load(_ entry: FatEntry, into output: UnsafeMutableRawBufferPointer) -> Bool {
    let sector = layout.sectorBytes
    var cluster = entry.cluster
    var offset = 0
    while offset < output.count {
      guard layout.isData(cluster) else { return false }
      var block = layout.sector(of: cluster)
      let end = min(offset + layout.clusterBytes, output.count)
      while offset < end {
        if end - offset >= sector {
          guard
            media.read(
              block, into: UnsafeMutableRawBufferPointer(rebasing: output[offset..<(offset + sector)]))
          else { return false }
        } else {
          directorySector = nil
          guard media.read(block, into: page) else { return false }
          UnsafeMutableRawBufferPointer(rebasing: output[offset..<end])
            .copyMemory(from: UnsafeRawBufferPointer(rebasing: page[0..<(end - offset)]))
        }
        offset += sector
        block += 1
      }
      guard let following = link(cluster) else { return false }
      cluster = following
    }
    // The chain ends where the size says the file does.
    return layout.isEnd(cluster)
  }

  public mutating func read(slot: BootSlot, _ body: (BootSetObjects) -> Bool) -> Bool {
    let names = bootSetNames(slot)
    guard let directory = bootDirectory(),
      let archive = look(for: names.archive, in: directory).found,
      let signature = look(for: names.signature, in: directory).found,
      !archive.isDirectory, !signature.isDirectory, archive.size != 0, signature.size != 0,
      UInt64(archive.size) + UInt64(signature.size) <= UInt64(room.count)
    else { return false }
    let split = Int(archive.size)
    let archiveRoom = UnsafeMutableRawBufferPointer(rebasing: room[0..<split])
    let signatureRoom = UnsafeMutableRawBufferPointer(
      rebasing: room[split..<(split + Int(signature.size))])
    guard load(archive, into: archiveRoom), load(signature, into: signatureRoom) else {
      return false
    }
    return body(
      BootSetObjects(
        archive: UnsafeRawBufferPointer(archiveRoom),
        signature: UnsafeRawBufferPointer(signatureRoom)))
  }
}

/// A train carried on a FAT volume, as the source of a download: the
/// recovery partition or removable media holding, in `\EFI\TARWIN\TRAIN`,
/// the manifest, its signature, the boot set's two objects and the system
/// image published for `slot` (decision UP-036). The volume is as untrusted
/// as any transport: the download checks every byte against the signed
/// manifest.
public struct EspTrainSource<M: EspMedia>: TrainTransport {
  var volume: EspBootSets<M>
  let slot: BootSlot
  var artifact: TrainArtifact = .manifest
  var file: EspFile? = nil
  var whole = true

  public init(volume: consuming EspBootSets<M>, slot: BootSlot) {
    self.volume = volume
    self.slot = slot
  }

  /// Carried media hold a train's whole system image and no delta: the
  /// manifest, its signature and the image of any other edition are absent.
  public mutating func ask(for edition: TrainEdition) { whole = edition == .wholeImage }

  public mutating func read(
    _ artifact: TrainArtifact, at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    if !whole, artifact == .manifest || artifact == .signature || artifact == .delta {
      return 0
    }
    if file == nil || self.artifact != artifact {
      file = nil
      switch volume.open(artifact, slot: slot) {
      case .file(let found): file = found
      // A file that is not there has no bytes: the download refuses the
      // train as truncated or unsigned.
      case .absent: return 0
      case .unreadable: return nil
      }
      self.artifact = artifact
    }
    guard var open = file else { return nil }
    let count = volume.read(&open, at: offset, into: buffer)
    file = open
    return count
  }
}
