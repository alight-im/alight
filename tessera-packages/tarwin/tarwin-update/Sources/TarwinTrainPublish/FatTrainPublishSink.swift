import TarwinFAT
import TarwinReadOnlyFS
import TarwinUpdate

// A train publication on the FAT volume of recovery or removable media
// (decisions UP-036 and UP-057). `EspTrainSource` reads the objects back
// from the same directory. Every object is written under a temporary name
// of the directory it belongs in, synchronized, and given its final name
// only when it is whole; replacing one final name is the FAT volume's
// one-sector entry replacement. Temporary names are never train objects.

/// A `TrainPublishSink` rooted at the `TRAIN` directory of a FAT volume.
/// The volume and directory are the release tool's; the sink owns no mount.
/// Paths are the publication's relative paths, with one optional edition
/// directory component. Other paths are refused rather than allowed to
/// escape the train directory or invent a deeper layout.
public struct FatTrainPublishSink<M: MutableVolumeMedia>: TrainPublishSink {
  public let volume: FatFileSystem<M>
  public let trainDirectory: UInt64

  private var open: (
    file: UInt64, parent: UInt64, temporary: [UInt8], final: [UInt8], offset: UInt64
  )?

  /// Nil when `trainDirectory` is not a directory of `volume`.
  public init?(volume: FatFileSystem<M>, trainDirectory: UInt64) {
    guard let entry = try? volume.attributes(trainDirectory), entry.directory else { return nil }
    self.volume = volume
    self.trainDirectory = trainDirectory
  }

  /// Find or make `\EFI\TARWIN\TRAIN` below the volume's root. Existing
  /// entries must be directories; media whose boot folder is wrong for a
  /// carried train are refused rather than rearranged.
  public static func prepareTrainDirectory(in volume: FatFileSystem<M>) -> UInt64? {
    func directory(_ parent: UInt64, _ name: [UInt8]) -> UInt64? {
      if let existing = try? volume.lookup(parent: parent, name: name) {
        guard let entry = try? volume.attributes(existing), entry.directory else { return nil }
        return existing
      }
      return try? volume.create(parent: parent, name: name, directory: true)
    }
    guard let efi = directory(volume.root, Array("EFI".utf8)),
      let tarwin = directory(efi, Array("TARWIN".utf8)),
      let train = directory(tarwin, Array("TRAIN".utf8))
    else { return nil }
    do { try volume.sync() } catch { return nil }
    return train
  }

  /// Lookup with absence separated from medium failure: withdrawal must not
  /// mistake one for the other when it promises no signed edition remains.
  private func lookupIfPresent(parent: UInt64, name: [UInt8]) throws -> UInt64? {
    do { return try volume.lookup(parent: parent, name: name) }
    catch let failure as FatFailure {
      guard failure != FatFailure(.notFound) else { return nil }
      throw failure
    }
  }

  private static func validComponent(_ bytes: [UInt8]) -> Bool {
    guard !bytes.isEmpty, bytes.count <= 255, !bytes.contains(0) else { return false }
    return bytes != [0x2e] && bytes != [0x2e, 0x2e]
  }

  /// Resolve the publication object `path`. A two-component path's first
  /// component is an edition directory, made when `createDirectories` and
  /// absent. Nothing else is created, and no path may leave the train
  /// directory.
  private func destination(
    _ path: String, createDirectories: Bool
  ) -> (parent: UInt64, name: [UInt8])? {
    let parts = path.split(separator: "/", omittingEmptySubsequences: false)
    guard parts.count == 1 || parts.count == 2 else { return nil }
    var parent = trainDirectory
    if parts.count == 2 {
      let edition = Array(parts[0].utf8)
      guard Self.validComponent(edition), isTrainEditionDirectoryName(edition) else { return nil }
      if let found = try? volume.lookup(parent: trainDirectory, name: edition) {
        guard let entry = try? volume.attributes(found), entry.directory else { return nil }
        parent = found
      } else {
        guard createDirectories,
          let made = try? volume.create(parent: trainDirectory, name: edition, directory: true)
        else { return nil }
        parent = made
      }
    }
    let name = Array(parts[parts.count - 1].utf8)
    guard Self.validComponent(name) else { return nil }
    return (parent, name)
  }

  /// Drop the object begun and not ended. Removal is best-effort because
  /// this is also the cleanup path after the medium has failed; what matters
  /// is that the object never takes its final name.
  public mutating func abandon() {
    guard let current = open else { return }
    try? volume.remove(parent: current.parent, name: current.temporary)
    open = nil
  }

  private mutating func failOpen() -> Bool {
    abandon()
    return false
  }

  public mutating func begin(_ path: String) -> Bool {
    abandon()
    guard let target = destination(path, createDirectories: true) else { return false }
    var temporary = target.name
    temporary.append(contentsOf: Array(".partial".utf8))
    guard Self.validComponent(temporary) else { return false }
    do {
      if try lookupIfPresent(parent: target.parent, name: temporary) != nil {
        try volume.remove(parent: target.parent, name: temporary)
      }
    } catch { return false }
    guard let file = try? volume.create(
      parent: target.parent, name: temporary, directory: false)
    else { return false }
    open = (file, target.parent, temporary, target.name, 0)
    return true
  }

  public mutating func append(_ bytes: UnsafeRawBufferPointer) -> Bool {
    guard var current = open, !bytes.isEmpty else { return open != nil }
    let written: Int
    do {
      written = try volume.write(current.file, offset: current.offset, bytes: Array(bytes))
    } catch {
      return failOpen()
    }
    guard written == bytes.count else { return failOpen() }
    current.offset += UInt64(written)
    open = current
    return true
  }

  public mutating func end() -> Bool {
    guard let current = open else { return false }
    do {
      // The bytes and the temporary entry must be stable before the final
      // name may point at them; the replacement is then the volume's
      // single-entry rename, after which the clean mark is written again.
      try volume.sync()
      try volume.rename(
        parent: current.parent, name: current.temporary,
        to: current.parent, newName: current.final, mode: .replace)
      open = nil
      try volume.sync()
      return true
    } catch {
      return failOpen()
    }
  }

  public mutating func alias(_ path: String, of existing: String) -> Bool {
    guard let sourcePath = destination(existing, createDirectories: false),
      let source = try? volume.lookup(parent: sourcePath.parent, name: sourcePath.name),
      let entry = try? volume.attributes(source), !entry.directory
    else { return false }
    guard begin(path) else { return false }
    var offset: UInt64 = 0
    while offset < entry.size {
      let count = min(UInt64(1 << 20), entry.size - offset)
      let bytes: [UInt8]
      do { bytes = try volume.read(source, offset: offset, count: Int(count)) }
      catch {
        abandon()
        return false
      }
      guard bytes.count == Int(count) else {
        abandon()
        return false
      }
      let written = bytes.withUnsafeBytes { append($0) }
      guard written else { return false }
      offset += count
    }
    return end()
  }

  private func removeContents(of directory: UInt64) throws {
    // Removal compacts the directory order, so index zero is the next
    // child until the directory is empty.
    while let child = try volume.entry(parent: directory, index: 0) {
      let name = child.withNameBytes { Array($0) }
      if child.directory { try removeContents(of: child.id) }
      try volume.remove(parent: directory, name: name)
    }
  }

  /// Withdraw every train manifest and edition directory before the first
  /// object of the new train is replaced. Exactly the publisher's edition
  /// directory names are removed; recovery media often carry other files
  /// beside the train and those are not the publisher's to delete.
  public mutating func withdrawTrain() -> Bool {
    abandon()
    do {
      for name in [Array("TRAIN-A.MAN".utf8), Array("TRAIN-B.MAN".utf8)] {
        if try lookupIfPresent(parent: trainDirectory, name: name) != nil {
          try volume.remove(parent: trainDirectory, name: name)
        }
      }
      var editions: [(id: UInt64, name: [UInt8])] = []
      var index: UInt64 = 0
      while let entry = try volume.entry(parent: trainDirectory, index: index) {
        if entry.directory {
          let name = entry.withNameBytes { Array($0) }
          if isTrainEditionDirectoryName(name) { editions.append((entry.id, name)) }
        }
        index += 1
      }
      for edition in editions {
        try removeContents(of: edition.id)
        try volume.remove(parent: trainDirectory, name: edition.name)
      }
      try volume.sync()
      return true
    } catch { return false }
  }
}

/// Mount `media` and make the publication sink rooted at its train
/// directory. Nil when the bytes are not a writable FAT volume or its boot
/// folder cannot be prepared; a volume found dirty or otherwise read-only is
/// never written. Formatting, partitioning and choosing the device remain
/// the release tool's explicit operations outside this convenience boundary.
public func makeFatTrainPublishSink<M: MutableVolumeMedia>(
  media: M
) -> FatTrainPublishSink<M>? {
  guard let volume = try? FatFileSystem(media), !volume.readOnly,
    let trainDirectory = FatTrainPublishSink<M>.prepareTrainDirectory(in: volume),
    let sink = FatTrainPublishSink(volume: volume, trainDirectory: trainDirectory)
  else { return nil }
  return sink
}
