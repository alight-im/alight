import Foundation
import TarwinFAT
import TarwinFsWire
import TarwinReadOnlyFS
import TarwinUpdate

// Bootable recovery volume images. The carried-media directory contract is
// what recovery reads, but release automation ships one artifact rather than a
// directory tree it must copy with host-specific tools. This file formats a
// raw FAT volume natively, writes only the authenticated recovery boot set
// and whole-image train into it, and validates such an image with the FAT
// implementations Tarwin uses. The format chosen is FAT16
// for media whose payload fits its geometry and FAT32 beyond that; the type
// is always the one the format's cluster-count rule states. Every variable
// that host tools commonly insert - timestamps, serial numbers, disk
// geometry, ordering and allocation - is fixed or derived only from the
// authenticated input, so one input image produces one byte sequence on every
// host.

private let recoveryVolumeSectorBytes = 512
private let recoveryVolumeSerial: UInt32 = 0x5457_5231

enum RecoveryVolumeImageFormat: Equatable {
  case fat16
  case fat32
}

struct RecoveryVolumeImageGeometry: Equatable {
  var format: RecoveryVolumeImageFormat
  var sectorsPerCluster: Int
  var reservedSectors: Int
  var rootEntries: Int
  var fatSectors: Int
  var totalSectors: Int
  var dataStartSector: Int
  var clusters: Int

  var clusterBytes: Int { sectorsPerCluster * recoveryVolumeSectorBytes }
  var totalBytes: UInt64 { UInt64(totalSectors * recoveryVolumeSectorBytes) }
}

private func putVolumeWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count { bytes[offset + index] = UInt8((value >> UInt64(index * 8)) & 0xff) }
}

private func volumeFixedBytes(_ text: String, count: Int) -> [UInt8] {
  var bytes = Array(text.utf8)
  if bytes.count > count { bytes.removeSubrange(count..<bytes.count) }
  while bytes.count < count { bytes.append(0x20) }
  return bytes
}

private func clustersNeeded(for fileSizes: [UInt64], clusterBytes: Int, directories: Int) -> Int {
  var clusters = directories
  for size in fileSizes where size != 0 {
    clusters += Int((size + UInt64(clusterBytes) - 1) / UInt64(clusterBytes))
  }
  return clusters
}

private func fat16Geometry(fileSizes: [UInt64], directories: Int = 3) -> RecoveryVolumeImageGeometry? {
  for sectorsPerCluster in [1, 2, 4, 8, 16, 32, 64] {
    let clusterBytes = sectorsPerCluster * recoveryVolumeSectorBytes
    let needed = clustersNeeded(for: fileSizes, clusterBytes: clusterBytes, directories: directories)
    // The whole-structure reader admits the conservative FAT16 bound it
    // validates everywhere else; staying inside it keeps every image readable
    // by both Tarwin FAT implementations.
    guard needed <= 65_518 else { continue }
    let clusters = max(4085, needed)
    let fatSectors = ((clusters + 2) * 2 + recoveryVolumeSectorBytes - 1) / recoveryVolumeSectorBytes
    let rootSectors = 512 * 32 / recoveryVolumeSectorBytes
    let dataStart = 1 + 2 * fatSectors + rootSectors
    let total = dataStart + clusters * sectorsPerCluster
    guard total <= 0xffff_ffff else { continue }
    return RecoveryVolumeImageGeometry(
      format: .fat16, sectorsPerCluster: sectorsPerCluster, reservedSectors: 1,
      rootEntries: 512, fatSectors: fatSectors, totalSectors: total,
      dataStartSector: dataStart, clusters: clusters)
  }
  return nil
}

private func fat32Geometry(fileSizes: [UInt64], directories: Int = 4) -> RecoveryVolumeImageGeometry? {
  for sectorsPerCluster in [8, 16, 32, 64] {
    let clusterBytes = sectorsPerCluster * recoveryVolumeSectorBytes
    let needed = clustersNeeded(for: fileSizes, clusterBytes: clusterBytes, directories: directories)
    let clusters = max(65_525, needed)
    // Keeping below this bound lets every Tarwin FAT reader scan the volume,
    // including the bounded whole-image reader, while still covering the two
    // largest whole images FAT can carry.
    guard clusters <= 1_048_576, clusters <= 0x0fff_fff5 else { continue }
    let fatSectors = ((clusters + 2) * 4 + recoveryVolumeSectorBytes - 1) / recoveryVolumeSectorBytes
    let dataStart = 32 + 2 * fatSectors
    let total = dataStart + clusters * sectorsPerCluster
    guard total <= 0xffff_ffff else { continue }
    return RecoveryVolumeImageGeometry(
      format: .fat32, sectorsPerCluster: sectorsPerCluster, reservedSectors: 32,
      rootEntries: 0, fatSectors: fatSectors, totalSectors: total,
      dataStartSector: dataStart, clusters: clusters)
  }
  return nil
}

/// Geometry of the smallest standards-conforming volume that carries these
/// objects. FAT16 is preferred where its cluster bound admits the payload;
/// FAT32 is required for larger recovery media.
func recoveryVolumeImageGeometry(fileSizes: [UInt64]) -> RecoveryVolumeImageGeometry? {
  fat16Geometry(fileSizes: fileSizes) ?? fat32Geometry(fileSizes: fileSizes)
}

/// Geometry of a volume whose files live directly in its root directory.
/// FAT16 has a fixed root directory area while FAT32 spends one cluster on
/// its root, so only the FAT32 root itself is part of the allocation count.
func rootFileVolumeImageGeometry(fileSizes: [UInt64]) -> RecoveryVolumeImageGeometry? {
  fat16Geometry(fileSizes: fileSizes, directories: 0)
    ?? fat32Geometry(fileSizes: fileSizes, directories: 1)
}

/// A raw volume image file as positional mutable media. Creation sizes the
/// file once; filesystem metadata and object payload writes then remain exact
/// positional writes, and untouched data blocks stay zero in the sparse image.
final class RecoveryVolumeImageFile: MutableVolumeMedia {
  let byteCount: UInt64
  private let file: FileHandle
  private let path: String
  private let lock = NSLock()
  private var closed = false

  init?(creatingAt path: String, byteCount: UInt64) {
    guard !FileManager.default.fileExists(atPath: path),
      FileManager.default.createFile(atPath: path, contents: nil),
      let file = FileHandle(forUpdatingAtPath: path)
    else { return nil }
    self.file = file
    self.path = path
    self.byteCount = byteCount
    do {
      try file.truncate(atOffset: byteCount)
      try file.seek(toOffset: 0)
    } catch {
      try? file.close()
      try? FileManager.default.removeItem(atPath: path)
      return nil
    }
  }

  init?(updatingAt path: String) {
    // Validation is positional reading even though the same type can back a
    // mutable image; a read-only artifact must still validate. Writes through
    // such a handle simply fail and remain fail-closed.
    guard let file = FileHandle(forUpdatingAtPath: path) ?? FileHandle(forReadingAtPath: path),
      let byteCount = try? file.seekToEnd()
    else { return nil }
    self.file = file
    self.path = path
    self.byteCount = byteCount
  }

  deinit { try? file.close() }

  func close() throws {
    lock.lock()
    defer { lock.unlock() }
    guard !closed else { return }
    closed = true
    try file.close()
  }

  func read(at: UInt64, count: Int) -> [UInt8]? {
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

  func write(at: UInt64, bytes: [UInt8]) -> Bool {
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

  func flush() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return synchronizeAtomicFileSystemObject(URL(fileURLWithPath: path))
  }
}

private func writeFat16Geometry<M: MutableVolumeMedia>(
  _ geometry: RecoveryVolumeImageGeometry, to medium: inout M
) -> Bool {
  var boot = [UInt8](repeating: 0, count: recoveryVolumeSectorBytes)
  boot[0] = 0xeb
  boot[1] = 0x3c
  boot[2] = 0x90
  boot.replaceSubrange(3..<11, with: volumeFixedBytes("TARWIN", count: 8))
  putVolumeWord(&boot, at: 11, value: UInt64(recoveryVolumeSectorBytes), count: 2)
  boot[13] = UInt8(geometry.sectorsPerCluster)
  putVolumeWord(&boot, at: 14, value: UInt64(geometry.reservedSectors), count: 2)
  boot[16] = 2
  putVolumeWord(&boot, at: 17, value: UInt64(geometry.rootEntries), count: 2)
  if geometry.totalSectors < 65_536 {
    putVolumeWord(&boot, at: 19, value: UInt64(geometry.totalSectors), count: 2)
  } else {
    putVolumeWord(&boot, at: 32, value: UInt64(geometry.totalSectors), count: 4)
  }
  boot[21] = 0xf8
  putVolumeWord(&boot, at: 22, value: UInt64(geometry.fatSectors), count: 2)
  putVolumeWord(&boot, at: 24, value: 63, count: 2)
  putVolumeWord(&boot, at: 26, value: 255, count: 2)
  boot[36] = 0x80
  boot[37] = 0
  boot[38] = 0x29
  putVolumeWord(&boot, at: 39, value: UInt64(recoveryVolumeSerial), count: 4)
  boot.replaceSubrange(43..<54, with: volumeFixedBytes("TARWIN", count: 11))
  boot.replaceSubrange(55..<63, with: volumeFixedBytes("FAT16", count: 8))
  boot[510] = 0x55
  boot[511] = 0xaa
  guard medium.write(at: 0, bytes: boot) else { return false }

  var table = [UInt8](repeating: 0, count: geometry.fatSectors * recoveryVolumeSectorBytes)
  putVolumeWord(&table, at: 0, value: 0xfff8, count: 2)
  putVolumeWord(&table, at: 2, value: 0xffff, count: 2)
  for copy in 0..<2 {
    let at = UInt64((geometry.reservedSectors + copy * geometry.fatSectors) * recoveryVolumeSectorBytes)
    guard medium.write(at: at, bytes: table) else { return false }
  }
  return true
}

private func writeFat32Geometry<M: MutableVolumeMedia>(
  _ geometry: RecoveryVolumeImageGeometry, to medium: inout M
) -> Bool {
  var boot = [UInt8](repeating: 0, count: recoveryVolumeSectorBytes)
  boot[0] = 0xeb
  boot[1] = 0x58
  boot[2] = 0x90
  boot.replaceSubrange(3..<11, with: volumeFixedBytes("TARWIN", count: 8))
  putVolumeWord(&boot, at: 11, value: UInt64(recoveryVolumeSectorBytes), count: 2)
  boot[13] = UInt8(geometry.sectorsPerCluster)
  putVolumeWord(&boot, at: 14, value: UInt64(geometry.reservedSectors), count: 2)
  boot[16] = 2
  boot[21] = 0xf8
  putVolumeWord(&boot, at: 24, value: 63, count: 2)
  putVolumeWord(&boot, at: 26, value: 255, count: 2)
  putVolumeWord(&boot, at: 32, value: UInt64(geometry.totalSectors), count: 4)
  putVolumeWord(&boot, at: 36, value: UInt64(geometry.fatSectors), count: 4)
  putVolumeWord(&boot, at: 44, value: 2, count: 4)
  putVolumeWord(&boot, at: 48, value: 1, count: 2)
  putVolumeWord(&boot, at: 50, value: 6, count: 2)
  boot[64] = 0x80
  boot[65] = 0
  boot[66] = 0x29
  putVolumeWord(&boot, at: 67, value: UInt64(recoveryVolumeSerial), count: 4)
  boot.replaceSubrange(71..<82, with: volumeFixedBytes("TARWIN", count: 11))
  boot.replaceSubrange(82..<90, with: volumeFixedBytes("FAT32", count: 8))
  boot[510] = 0x55
  boot[511] = 0xaa

  var information = [UInt8](repeating: 0, count: recoveryVolumeSectorBytes)
  putVolumeWord(&information, at: 0, value: 0x4161_5252, count: 4)
  putVolumeWord(&information, at: 484, value: 0x6141_7272, count: 4)
  putVolumeWord(&information, at: 488, value: UInt64(geometry.clusters - 1), count: 4)
  putVolumeWord(&information, at: 492, value: 3, count: 4)
  putVolumeWord(&information, at: 508, value: 0xaa55_0000, count: 4)

  for sector in [0, 6] {
    guard medium.write(at: UInt64(sector * recoveryVolumeSectorBytes), bytes: boot) else { return false }
  }
  for sector in [1, 7] {
    guard medium.write(at: UInt64(sector * recoveryVolumeSectorBytes), bytes: information) else { return false }
  }

  var table = [UInt8](repeating: 0, count: geometry.fatSectors * recoveryVolumeSectorBytes)
  putVolumeWord(&table, at: 0, value: 0x0fff_fff8, count: 4)
  putVolumeWord(&table, at: 4, value: 0x0fff_ffff, count: 4)
  putVolumeWord(&table, at: 8, value: 0x0fff_ffff, count: 4)
  for copy in 0..<2 {
    let at = UInt64((geometry.reservedSectors + copy * geometry.fatSectors) * recoveryVolumeSectorBytes)
    guard medium.write(at: at, bytes: table) else { return false }
  }
  return true
}

func formatRecoveryVolumeImage<M: MutableVolumeMedia>(
  _ medium: inout M, geometry: RecoveryVolumeImageGeometry
) -> Bool {
  switch geometry.format {
  case .fat16: return writeFat16Geometry(geometry, to: &medium)
  case .fat32: return writeFat32Geometry(geometry, to: &medium)
  }
}

private func readExactChunk(_ handle: FileHandle, count: Int) throws -> Data {
  var result = Data()
  while result.count < count {
    guard let piece = try handle.read(upToCount: count - result.count), !piece.isEmpty else { break }
    result.append(piece)
  }
  return result
}

func writeVolumeBytes<M: MutableVolumeMedia>(
  _ bytes: [UInt8], to file: UInt64, mediaPath: String,
  volume: FatFileSystem<M>
) throws {
  var offset = 0
  while offset < bytes.count {
    let amount = min(1 << 20, bytes.count - offset)
    let piece = Array(bytes[offset..<(offset + amount)])
    let written: Int
    do { written = try volume.write(file, offset: UInt64(offset), bytes: piece) }
    catch { throw TrainRecoveryMediaError.unwritable(mediaPath) }
    guard written == piece.count else { throw TrainRecoveryMediaError.objectTooLarge(mediaPath) }
    offset += amount
  }
}

func writeVolumeObject<M: MutableVolumeMedia>(
  from source: URL, size: UInt64, to file: UInt64, mediaPath: String,
  volume: FatFileSystem<M>
) throws {
  guard let input = try? FileHandle(forReadingFrom: source)
  else { throw TrainRecoveryMediaError.unreadable(mediaPath) }
  defer { try? input.close() }
  var offset: UInt64 = 0
  while offset < size {
    let amount = min(UInt64(1 << 20), size - offset)
    guard let piece = try? readExactChunk(input, count: Int(amount)), UInt64(piece.count) == amount
    else { throw TrainRecoveryMediaError.unreadable(mediaPath) }
    let written: Int
    do { written = try volume.write(file, offset: offset, bytes: [UInt8](piece)) }
    catch { throw TrainRecoveryMediaError.unwritable(mediaPath) }
    guard written == piece.count else { throw TrainRecoveryMediaError.objectTooLarge(mediaPath) }
    offset += amount
  }
}

func makeVolumeDirectory<M: MutableVolumeMedia>(
  _ name: String, parent: UInt64, mediaPath: String,
  volume: FatFileSystem<M>
) throws -> UInt64 {
  do { return try volume.create(parent: parent, name: Array(name.utf8), directory: true) }
  catch { throw TrainRecoveryMediaError.unwritable(mediaPath) }
}

func makeVolumeFile<M: MutableVolumeMedia>(
  _ name: String, parent: UInt64, mediaPath: String,
  volume: FatFileSystem<M>
) throws -> UInt64 {
  do { return try volume.create(parent: parent, name: Array(name.utf8), directory: false) }
  catch { throw TrainRecoveryMediaError.unwritable(mediaPath) }
}

func volumeImageObjectSize(_ url: URL) -> UInt64? {
  guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
    values.isRegularFile == true, values.isSymbolicLink != true,
    let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
    let size = attributes[.size] as? NSNumber
  else { return nil }
  return size.uint64Value
}

/// The exact object sizes that select a recovery volume's deterministic
/// geometry. Both bare volume images and partitioned disk images must use
/// this one measurement of the authenticated extraction.
func recoveryVolumeObjectSizes(
  publication: URL, recoveryBootSet: (archive: [UInt8], signature: [UInt8])
) throws -> (trainSizes: [UInt64], fileSizes: [UInt64]) {
  var trainSizes: [UInt64] = []
  for name in trainRecoveryMediaObjectNames {
    let path = trainRecoveryMediaDirectory + "/" + name
    guard let size = volumeImageObjectSize(publication.appendingPathComponent(name))
    else { throw TrainRecoveryMediaError.unreadable(path) }
    guard size <= trainRecoveryMediaMaximumFileBytes else {
      throw TrainRecoveryMediaError.objectTooLarge(path)
    }
    trainSizes.append(size)
  }
  for (bytes, path) in [
    (recoveryBootSet.archive, recoveryBootSetArchiveMediaPath),
    (recoveryBootSet.signature, recoveryBootSetSignatureMediaPath),
  ] {
    guard UInt64(bytes.count) <= trainRecoveryMediaMaximumFileBytes else {
      throw TrainRecoveryMediaError.objectTooLarge(path)
    }
  }
  return (
    trainSizes,
    trainSizes + [UInt64(recoveryBootSet.archive.count), UInt64(recoveryBootSet.signature.count)]
  )
}

/// Populate a freshly formatted volume with exactly the authenticated
/// recovery namespace. Creation order is fixed, so allocation order is part
/// of the artifact's reproducibility contract.
func populateRecoveryVolume<M: MutableVolumeMedia>(
  from publication: URL, trainSizes: [UInt64],
  recoveryBootSet: (archive: [UInt8], signature: [UInt8]),
  volume: FatFileSystem<M>
) throws {
  let efi = try makeVolumeDirectory(
    "EFI", parent: volume.root, mediaPath: "EFI", volume: volume)
  let tarwin = try makeVolumeDirectory(
    "TARWIN", parent: efi, mediaPath: recoveryMediaTarwinDirectory, volume: volume)
  let train = try makeVolumeDirectory(
    "TRAIN", parent: tarwin, mediaPath: trainRecoveryMediaDirectory, volume: volume)

  for (index, name) in trainRecoveryMediaObjectNames.enumerated() {
    let mediaPath = trainRecoveryMediaDirectory + "/" + name
    let file = try makeVolumeFile(name, parent: train, mediaPath: mediaPath, volume: volume)
    try writeVolumeObject(
      from: publication.appendingPathComponent(name), size: trainSizes[index], to: file,
      mediaPath: mediaPath, volume: volume)
  }
  let archiveFile = try makeVolumeFile(
    "BOOT-RECOVERY.TIR", parent: tarwin, mediaPath: recoveryBootSetArchiveMediaPath,
    volume: volume)
  try writeVolumeBytes(
    recoveryBootSet.archive, to: archiveFile, mediaPath: recoveryBootSetArchiveMediaPath,
    volume: volume)
  let signatureFile = try makeVolumeFile(
    "BOOT-RECOVERY.SIG", parent: tarwin, mediaPath: recoveryBootSetSignatureMediaPath,
    volume: volume)
  try writeVolumeBytes(
    recoveryBootSet.signature, to: signatureFile, mediaPath: recoveryBootSetSignatureMediaPath,
    volume: volume)
}

/// Stage the authenticated layout into one formatted raw FAT volume image.
/// The staging image has a random temporary name, while every byte inside it
/// is deterministic; it is renamed only after the filesystem is synchronized.
func stageRecoveryVolumeImage(
  from publication: URL, output: String,
  recoveryBootSet: (archive: [UInt8], signature: [UInt8])
) throws {
  let sizes = try recoveryVolumeObjectSizes(
    publication: publication, recoveryBootSet: recoveryBootSet)
  guard let geometry = recoveryVolumeImageGeometry(fileSizes: sizes.fileSizes) else {
    throw TrainRecoveryMediaError.invalidVolumeImage("no FAT geometry carries the authenticated objects")
  }

  let finalImage = URL(fileURLWithPath: output, isDirectory: false)
  guard !FileManager.default.fileExists(atPath: finalImage.path) else {
    throw TrainRecoveryMediaError.outputConflict(output)
  }
  let parent = finalImage.deletingLastPathComponent()
  do { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
  catch { throw TrainRecoveryMediaError.unwritable(output) }
  let staging = parent.appendingPathComponent(
    finalImage.lastPathComponent + ".partial-" + UUID().uuidString, isDirectory: false)
  var moved = false
  defer { if !moved { try? FileManager.default.removeItem(at: staging) } }

  guard let medium = RecoveryVolumeImageFile(creatingAt: staging.path, byteCount: geometry.totalBytes)
  else { throw TrainRecoveryMediaError.unwritable(output) }
  var closed = false
  defer { if !closed { try? medium.close() } }
  var writableMedium = medium
  guard formatRecoveryVolumeImage(&writableMedium, geometry: geometry) else {
    throw TrainRecoveryMediaError.unwritable(output)
  }

  let volume: FatFileSystem<RecoveryVolumeImageFile>
  do { volume = try FatFileSystem(writableMedium) }
  catch {
    throw TrainRecoveryMediaError.invalidVolumeImage(
      "freshly formatted volume does not mount: \(error)")
  }
  try populateRecoveryVolume(
    from: publication, trainSizes: sizes.trainSizes,
    recoveryBootSet: recoveryBootSet, volume: volume)

  do { try volume.sync() } catch { throw TrainRecoveryMediaError.unwritable(output) }
  try medium.close()
  closed = true
  guard !FileManager.default.fileExists(atPath: finalImage.path) else {
    throw TrainRecoveryMediaError.outputConflict(output)
  }
  guard moveAtomicOutputIntoPlace(staging: staging, final: finalImage) else {
    throw TrainRecoveryMediaError.unwritable(output)
  }
  moved = true
}

private func entryName(_ entry: FsEntry) -> String {
  entry.withNameBytes { String(decoding: $0, as: UTF8.self) }
}

func volumeChildren<M: MutableVolumeMedia>(
  _ volume: FatFileSystem<M>, parent: UInt64, path: String,
  expected: [(name: String, directory: Bool)]
) throws -> [String: UInt64] {
  var children: [String: UInt64] = [:]
  var index: UInt64 = 0
  while true {
    let entry: FsEntry?
    do { entry = try volume.entry(parent: parent, index: index) }
    catch { throw TrainRecoveryMediaError.invalidVolumeImage("cannot scan \(path)") }
    guard let entry else { break }
    let name = entryName(entry)
    let childPath = path + "/" + name
    guard let expectation = expected.first(where: { $0.name == name }) else {
      throw TrainRecoveryMediaError.unexpectedObject(childPath)
    }
    guard entry.directory == expectation.directory else {
      throw TrainRecoveryMediaError.nonRegularObject(childPath)
    }
    children[name] = entry.id
    index += 1
  }
  for expectation in expected where children[expectation.name] == nil {
    throw TrainRecoveryMediaError.missingObject(path + "/" + expectation.name)
  }
  return children
}

func checkVolumeObject<M: MutableVolumeMedia>(
  _ volume: FatFileSystem<M>, file: UInt64, mediaPath: String,
  expectedSize: UInt64, nextBytes: (UInt64, Int) throws -> [UInt8]
) throws {
  let attributes: FsEntry
  do { attributes = try volume.attributes(file) }
  catch { throw TrainRecoveryMediaError.unreadable(mediaPath) }
  guard !attributes.directory, attributes.size == expectedSize else {
    throw TrainRecoveryMediaError.objectMismatch(mediaPath)
  }
  var offset: UInt64 = 0
  while offset < expectedSize {
    let amount = min(UInt64(1 << 20), expectedSize - offset)
    let expected: [UInt8]
    do { expected = try nextBytes(offset, Int(amount)) }
    catch { throw TrainRecoveryMediaError.unreadable(mediaPath) }
    guard expected.count == Int(amount) else { throw TrainRecoveryMediaError.unreadable(mediaPath) }
    let actual: [UInt8]
    do { actual = try volume.read(file, offset: offset, count: Int(amount)) }
    catch { throw TrainRecoveryMediaError.invalidVolumeImage("cannot read \(mediaPath)") }
    guard actual == expected else { throw TrainRecoveryMediaError.objectMismatch(mediaPath) }
    offset += amount
  }
}

func checkVolumeObject<M: MutableVolumeMedia>(
  _ volume: FatFileSystem<M>, file: UInt64, mediaPath: String,
  source: URL, size: UInt64
) throws {
  guard let input = try? FileHandle(forReadingFrom: source)
  else { throw TrainRecoveryMediaError.unreadable(mediaPath) }
  defer { try? input.close() }
  var position: UInt64 = 0
  try checkVolumeObject(volume, file: file, mediaPath: mediaPath, expectedSize: size) { offset, count in
    guard offset == position else { throw TrainRecoveryMediaError.unreadable(mediaPath) }
    let data = try readExactChunk(input, count: count)
    position += UInt64(data.count)
    return [UInt8](data)
  }
}

func checkBootableVolumeImage<M: MutableVolumeMedia>(
  medium: M, image: String, against publication: URL,
  recoveryArchive: [UInt8], recoverySignature: [UInt8]
) throws {
  // The read-only volume validates the whole allocation structure and tree
  // before serving one node. Checking it as well as opening the writable
  // implementation below keeps validation from depending on the same lazy
  // reader that produced the image.
  do { _ = try FatVolume(medium) }
  catch { throw TrainRecoveryMediaError.invalidVolumeImage("malformed FAT structure") }
  let volume: FatFileSystem<M>
  do { volume = try FatFileSystem(medium) }
  catch { throw TrainRecoveryMediaError.invalidVolumeImage("not a FAT recovery volume") }
  // Validation never writes, but mounting without the read-only request is
  // what exposes whether the image itself was left marked in use or damaged:
  // the filesystem forces such a volume read-only during the mount.
  guard !volume.readOnly else {
    throw TrainRecoveryMediaError.invalidVolumeImage("volume is marked in use or damaged")
  }

  let rootChildren = try volumeChildren(
    volume, parent: volume.root, path: "", expected: [("EFI", true)])
  guard let efi = rootChildren["EFI"] else {
    throw TrainRecoveryMediaError.missingObject("EFI")
  }
  let efiChildren = try volumeChildren(
    volume, parent: efi, path: "EFI", expected: [("TARWIN", true)])
  guard let tarwin = efiChildren["TARWIN"] else {
    throw TrainRecoveryMediaError.missingObject(recoveryMediaTarwinDirectory)
  }
  let tarwinChildren = try volumeChildren(
    volume, parent: tarwin, path: recoveryMediaTarwinDirectory,
    expected: [("TRAIN", true), ("BOOT-RECOVERY.TIR", false), ("BOOT-RECOVERY.SIG", false)])
  guard let train = tarwinChildren["TRAIN"],
    let archiveFile = tarwinChildren["BOOT-RECOVERY.TIR"],
    let signatureFile = tarwinChildren["BOOT-RECOVERY.SIG"]
  else { throw TrainRecoveryMediaError.invalidVolumeImage("incomplete recovery namespace") }

  try checkVolumeObject(
    volume, file: archiveFile, mediaPath: recoveryBootSetArchiveMediaPath,
    expectedSize: UInt64(recoveryArchive.count)
  ) { offset, count in
    Array(recoveryArchive[Int(offset)..<(Int(offset) + count)])
  }
  try checkVolumeObject(
    volume, file: signatureFile, mediaPath: recoveryBootSetSignatureMediaPath,
    expectedSize: UInt64(recoverySignature.count)
  ) { offset, count in
    Array(recoverySignature[Int(offset)..<(Int(offset) + count)])
  }

  let trainChildren = try volumeChildren(
    volume, parent: train, path: trainRecoveryMediaDirectory,
    expected: trainRecoveryMediaObjectNames.map { ($0, false) })
  for name in trainRecoveryMediaObjectNames {
    let mediaPath = trainRecoveryMediaDirectory + "/" + name
    guard let file = trainChildren[name],
      let size = volumeImageObjectSize(publication.appendingPathComponent(name))
    else { throw TrainRecoveryMediaError.unreadable(mediaPath) }
    try checkVolumeObject(
      volume, file: file, mediaPath: mediaPath,
      source: publication.appendingPathComponent(name), size: size)
  }
}

func checkBootableVolumeImage(
  _ image: String, against publication: URL,
  recoveryArchive: [UInt8], recoverySignature: [UInt8]
) throws {
  guard let medium = RecoveryVolumeImageFile(updatingAt: image) else {
    throw TrainRecoveryMediaError.unreadable(image)
  }
  defer { try? medium.close() }
  try checkBootableVolumeImage(
    medium: medium, image: image, against: publication,
    recoveryArchive: recoveryArchive, recoverySignature: recoverySignature)
}

/// What end-to-end validation of a deterministic recovery volume image
/// established about the artifact itself in addition to the authenticated
/// train and recovery boot set it carries. The digest is accumulated by the
/// exact reproduction comparison pass, so validation evidence never needs a
/// second unbound read of the mutable image path.
public struct BootableRecoveryVolumeImageValidationReport: Equatable {
  public var media: BootableRecoveryMediaReport
  public var imageBytes: UInt64
  public var imageDigest: Digest256

  public init(
    media: BootableRecoveryMediaReport, imageBytes: UInt64, imageDigest: Digest256
  ) {
    self.media = media
    self.imageBytes = imageBytes
    self.imageDigest = imageDigest
  }
}

/// Reproduce the deterministic volume image implied by authenticated inputs
/// and require the presented artifact to be exactly those bytes. Semantic FAT
/// validation proves the image can be consumed; this pass proves it is the
/// canonical release artifact rather than a merely equivalent container with
/// foreign slack, allocation-order or metadata bytes. Comparison is streaming
/// and bounded even though reproduction necessarily writes one temporary
/// artifact image.
private func checkExactRecoveryVolumeImage(
  _ image: String, against publication: URL,
  recoveryBootSet: (archive: [UInt8], signature: [UInt8])
) throws -> (bytes: UInt64, digest: Digest256) {
  let work = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: work) }
  do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) }
  catch { throw TrainRecoveryMediaError.unwritable(work.path) }
  let reproduced = work.appendingPathComponent("recovery.img")
  try stageRecoveryVolumeImage(
    from: publication, output: reproduced.path, recoveryBootSet: recoveryBootSet)
  guard let facts = exactPackagingFileBytesAndDigest(
    reproduced, URL(fileURLWithPath: image, isDirectory: false))
  else { throw TrainRecoveryMediaError.invalidVolumeImage("non-canonical deterministic bytes") }
  return facts
}

/// Stage a complete bootable recovery medium as one raw FAT volume image.
/// The image starts at the volume's boot sector (the whole-disk layout
/// tarboot's UEFI recovery media uses), contains exactly the authenticated
/// recovery pair and train, and must not already exist.
@discardableResult
public func stageBootableRecoveryVolumeImage(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, output: String,
  options: TrainPublicationValidationOptions
) throws -> BootableRecoveryMediaReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  return try withValidatedTrainPackage(path: path, options: options) { extraction, report in
    let bootSet = try authenticateRecoveryBootSet(
      archive: input.archive, signature: input.signature, options: options, train: report.train)
    try requireMatchingRecoveryArchitecture(train: report, bootSet: bootSet)
    try stageRecoveryVolumeImage(
      from: extraction, output: output, recoveryBootSet: input)
    return BootableRecoveryMediaReport(train: report, bootSet: bootSet)
  }
}

/// Validate a bootable recovery volume image end to end and return the
/// complete artifact facts established by validation. The package and
/// recovery pair authenticate first; the image then has to mount as a clean
/// FAT volume, carry exactly the recovery namespace, return every object
/// byte-for-byte equal to its authenticated input and reproduce the exact
/// deterministic artifact bytes those inputs imply.
@discardableResult
public func validateBootableRecoveryVolumeImageArtifact(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, image: String,
  options: TrainPublicationValidationOptions
) throws -> BootableRecoveryVolumeImageValidationReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  return try withValidatedTrainPackage(path: path, options: options) { extraction, report in
    let bootSet = try authenticateRecoveryBootSet(
      archive: input.archive, signature: input.signature, options: options, train: report.train)
    try requireMatchingRecoveryArchitecture(train: report, bootSet: bootSet)
    try checkBootableVolumeImage(
      image, against: extraction,
      recoveryArchive: input.archive, recoverySignature: input.signature)
    let artifact = try checkExactRecoveryVolumeImage(
      image, against: extraction, recoveryBootSet: input)
    return BootableRecoveryVolumeImageValidationReport(
      media: BootableRecoveryMediaReport(train: report, bootSet: bootSet),
      imageBytes: artifact.bytes, imageDigest: artifact.digest)
  }
}

/// Validate a bootable recovery volume image end to end. This is the media
/// report form of `validateBootableRecoveryVolumeImageArtifact` for callers
/// that do not retain artifact-validation evidence.
@discardableResult
public func validateBootableRecoveryVolumeImage(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, image: String,
  options: TrainPublicationValidationOptions
) throws -> BootableRecoveryMediaReport {
  try validateBootableRecoveryVolumeImageArtifact(
    package: path, recoveryBootSet: archivePath, recoverySignature: signaturePath,
    image: image, options: options).media
}

/// Image staging with an already composed train authority and authentication
/// boundary, used by tests and release automation that compose trust once.
@discardableResult
func stageBootableRecoveryVolumeImage(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, output: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> BootableRecoveryMediaReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  return try withValidatedTrainPackage(
    path: path, authority: authority, securityFloor: securityFloor
  ) { extraction, report in
    let bootSet = recoveryBootSetReportWithObjectEvidence(
      try authenticateRecovery(input.archive, input.signature, report.train),
      archive: input.archive, signature: input.signature)
    try stageRecoveryVolumeImage(
      from: extraction, output: output, recoveryBootSet: input)
    return BootableRecoveryMediaReport(train: report, bootSet: bootSet)
  }
}

/// Image artifact validation with an already composed train authority and
/// authentication boundary.
@discardableResult
func validateBootableRecoveryVolumeImageArtifact(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, image: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> BootableRecoveryVolumeImageValidationReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  return try withValidatedTrainPackage(
    path: path, authority: authority, securityFloor: securityFloor
  ) { extraction, report in
    let bootSet = recoveryBootSetReportWithObjectEvidence(
      try authenticateRecovery(input.archive, input.signature, report.train),
      archive: input.archive, signature: input.signature)
    try checkBootableVolumeImage(
      image, against: extraction,
      recoveryArchive: input.archive, recoverySignature: input.signature)
    let artifact = try checkExactRecoveryVolumeImage(
      image, against: extraction, recoveryBootSet: input)
    return BootableRecoveryVolumeImageValidationReport(
      media: BootableRecoveryMediaReport(train: report, bootSet: bootSet),
      imageBytes: artifact.bytes, imageDigest: artifact.digest)
  }
}

/// Image validation with an already composed train authority and
/// authentication boundary.
@discardableResult
func validateBootableRecoveryVolumeImage(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, image: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> BootableRecoveryMediaReport {
  try validateBootableRecoveryVolumeImageArtifact(
    package: path, recoveryBootSet: archivePath, recoverySignature: signaturePath,
    image: image, authority: authority, securityFloor: securityFloor,
    authenticateRecovery: authenticateRecovery).media
}
