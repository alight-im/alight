import Foundation
import TarwinFAT
import TarwinReadOnlyFS
import TarwinUpdate

// Bootable recovery disk images. A bare FAT volume is the layout tarboot's
// QEMU recovery disk uses, but physical removable media are partitioned:
// firmware discovers an EFI system partition through the disk's GPT. This
// file wraps the same deterministic recovery volume in one deterministic
// protective-MBR/GPT disk image. The image contains one EFI System Partition
// starting on a 1 MiB boundary, exactly large enough for the volume, with no
// host partition tool, timestamps, random identifiers or machine-specific
// disk serials involved. The disk and partition identifiers are derived from
// the train's authenticated target system root: reproducible artifacts of
// one train intentionally reproduce one identity, while different system
// contents do not share one.
//
// GPT facts reproduced here are the ordinary 512-byte-sector form: protective
// MBR at LBA 0, primary header at LBA 1, 128 entries of 128 bytes in sectors
// 2...33, backup entries immediately before the backup header in the final
// sector, header size 92, revision 1.0 and CRC-32 over both the entry array
// and the zeroed-CRC header prefix. The partition starts at LBA 2048. Because
// the partition ends exactly where the backup entry array begins, every byte
// outside it is either a deterministic structure or zero.

private let recoveryDiskSectorBytes = 512
private let recoveryDiskGPTEntryCount: UInt64 = 128
private let recoveryDiskGPTEntryBytes: UInt64 = 128
private let recoveryDiskGPTEntrySectors: UInt64 = 32
private let recoveryDiskGPTHeaderBytes = 92
private let recoveryDiskPartitionFirstLBA: UInt64 = 2048
private let recoveryDiskFirstUsableLBA: UInt64 = 34
private let recoveryDiskEFIType: [UInt8] = [
  0x28, 0x73, 0x2a, 0xc1, 0x1f, 0xf8, 0xd2, 0x11,
  0xba, 0x4b, 0x00, 0xa0, 0xc9, 0x3e, 0xc9, 0x3b,
]

struct RecoveryDiskImageLayout: Equatable {
  var volumeGeometry: RecoveryVolumeImageGeometry
  var partitionFirstLBA: UInt64
  var partitionSectors: UInt64
  var backupEntriesFirstLBA: UInt64
  var backupHeaderLBA: UInt64
  var totalSectors: UInt64
  var firstUsableLBA: UInt64
  var lastUsableLBA: UInt64

  var partitionByteOffset: UInt64 { partitionFirstLBA * UInt64(recoveryDiskSectorBytes) }
  var partitionBytes: UInt64 { partitionSectors * UInt64(recoveryDiskSectorBytes) }
  var totalBytes: UInt64 { totalSectors * UInt64(recoveryDiskSectorBytes) }

  init?(volumeGeometry: RecoveryVolumeImageGeometry) {
    guard volumeGeometry.totalSectors > 0 else { return nil }
    let partitionSectors = UInt64(volumeGeometry.totalSectors)
    let (entriesStart, entriesOverflow) = recoveryDiskPartitionFirstLBA
      .addingReportingOverflow(partitionSectors)
    let (backupHeader, headerOverflow) = entriesStart
      .addingReportingOverflow(recoveryDiskGPTEntrySectors)
    let (totalSectors, totalOverflow) = backupHeader.addingReportingOverflow(1)
    let (totalBytes, byteOverflow) = totalSectors
      .multipliedReportingOverflow(by: UInt64(recoveryDiskSectorBytes))
    guard !entriesOverflow, !headerOverflow, !totalOverflow, !byteOverflow,
      entriesStart > recoveryDiskFirstUsableLBA,
      totalBytes / UInt64(recoveryDiskSectorBytes) == totalSectors
    else { return nil }
    self.volumeGeometry = volumeGeometry
    partitionFirstLBA = recoveryDiskPartitionFirstLBA
    self.partitionSectors = partitionSectors
    backupEntriesFirstLBA = entriesStart
    backupHeaderLBA = backupHeader
    self.totalSectors = totalSectors
    firstUsableLBA = recoveryDiskFirstUsableLBA
    lastUsableLBA = entriesStart - 1
  }
}

private func putDiskWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count { bytes[offset + index] = UInt8((value >> UInt64(index * 8)) & 0xff) }
}

private func putDiskBytes(_ bytes: inout [UInt8], at offset: Int, contents: [UInt8]) {
  bytes.replaceSubrange(offset..<(offset + contents.count), with: contents)
}

private func diskCRC32(_ bytes: [UInt8]) -> UInt32 {
  var crc: UInt32 = 0xffff_ffff
  for byte in bytes {
    crc ^= UInt32(byte)
    for _ in 0..<8 {
      crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1
    }
  }
  return ~crc
}

private func recoveryDiskGUID(systemRoot: Digest256, partition: Bool) -> [UInt8] {
  let first = partition ? 16 : 0
  return (0..<16).map { systemRoot.byte(first + $0) }
}

private func recoveryDiskEntries(
  layout: RecoveryDiskImageLayout, systemRoot: Digest256
) -> [UInt8] {
  var entries = [UInt8](
    repeating: 0, count: Int(recoveryDiskGPTEntryCount * recoveryDiskGPTEntryBytes))
  putDiskBytes(&entries, at: 0, contents: recoveryDiskEFIType)
  putDiskBytes(&entries, at: 16, contents: recoveryDiskGUID(systemRoot: systemRoot, partition: true))
  putDiskWord(&entries, at: 32, value: layout.partitionFirstLBA, count: 8)
  putDiskWord(&entries, at: 40, value: layout.partitionFirstLBA + layout.partitionSectors - 1, count: 8)
  let name = Array("TARWIN-RECOVERY".utf16)
  for (index, scalar) in name.enumerated() {
    putDiskWord(&entries, at: 56 + index * 2, value: UInt64(scalar), count: 2)
  }
  return entries
}

private func recoveryDiskHeader(
  layout: RecoveryDiskImageLayout, systemRoot: Digest256,
  entriesCRC: UInt32, primary: Bool
) -> [UInt8] {
  var header = [UInt8](repeating: 0, count: recoveryDiskSectorBytes)
  putDiskBytes(&header, at: 0, contents: Array("EFI PART".utf8))
  putDiskWord(&header, at: 8, value: 0x1_0000, count: 4)
  putDiskWord(&header, at: 12, value: UInt64(recoveryDiskGPTHeaderBytes), count: 4)
  putDiskWord(
    &header, at: 24,
    value: primary ? 1 : layout.backupHeaderLBA, count: 8)
  putDiskWord(
    &header, at: 32,
    value: primary ? layout.backupHeaderLBA : 1, count: 8)
  putDiskWord(&header, at: 40, value: layout.firstUsableLBA, count: 8)
  putDiskWord(&header, at: 48, value: layout.lastUsableLBA, count: 8)
  putDiskBytes(&header, at: 56, contents: recoveryDiskGUID(systemRoot: systemRoot, partition: false))
  putDiskWord(
    &header, at: 72,
    value: primary ? 2 : layout.backupEntriesFirstLBA, count: 8)
  putDiskWord(&header, at: 80, value: recoveryDiskGPTEntryCount, count: 4)
  putDiskWord(&header, at: 84, value: recoveryDiskGPTEntryBytes, count: 4)
  putDiskWord(&header, at: 88, value: UInt64(entriesCRC), count: 4)
  let crc = diskCRC32(Array(header[0..<recoveryDiskGPTHeaderBytes]))
  putDiskWord(&header, at: 16, value: UInt64(crc), count: 4)
  return header
}

private func recoveryDiskProtectiveMBR(layout: RecoveryDiskImageLayout) -> [UInt8] {
  var mbr = [UInt8](repeating: 0, count: recoveryDiskSectorBytes)
  mbr[447] = 0x00
  mbr[448] = 0x02
  mbr[449] = 0x00
  mbr[450] = 0xee
  mbr[451] = 0xff
  mbr[452] = 0xff
  mbr[453] = 0xff
  putDiskWord(&mbr, at: 454, value: 1, count: 4)
  putDiskWord(&mbr, at: 458, value: min(layout.totalSectors - 1, 0xffff_ffff), count: 4)
  mbr[510] = 0x55
  mbr[511] = 0xaa
  return mbr
}

private func writeRecoveryDiskGPT(
  to medium: RecoveryVolumeImageFile,
  layout: RecoveryDiskImageLayout, systemRoot: Digest256
) -> Bool {
  let entries = recoveryDiskEntries(layout: layout, systemRoot: systemRoot)
  let entriesCRC = diskCRC32(entries)
  let sector = UInt64(recoveryDiskSectorBytes)
  let writes: [(UInt64, [UInt8])] = [
    (layout.backupEntriesFirstLBA * sector, entries),
    (layout.backupHeaderLBA * sector,
      recoveryDiskHeader(layout: layout, systemRoot: systemRoot, entriesCRC: entriesCRC, primary: false)),
    (2 * sector, entries),
    (sector,
      recoveryDiskHeader(layout: layout, systemRoot: systemRoot, entriesCRC: entriesCRC, primary: true)),
    (0, recoveryDiskProtectiveMBR(layout: layout)),
  ]
  for (offset, bytes) in writes where !medium.write(at: offset, bytes: bytes) {
    return false
  }
  return true
}

/// A partition view into the whole-disk image. The FAT implementation sees
/// exactly the partition's byte extent while its positional writes land at
/// the partition's LBA in the disk file.
final class RecoveryDiskPartitionMedia: MutableVolumeMedia {
  let byteCount: UInt64
  private let medium: RecoveryVolumeImageFile
  private let base: UInt64

  init(medium: RecoveryVolumeImageFile, base: UInt64, byteCount: UInt64) {
    self.medium = medium
    self.base = base
    self.byteCount = byteCount
  }

  func read(at: UInt64, count: Int) -> [UInt8]? {
    guard count >= 0, at <= byteCount, UInt64(count) <= byteCount - at else { return nil }
    return medium.read(at: base + at, count: count)
  }

  func write(at: UInt64, bytes: [UInt8]) -> Bool {
    guard at <= byteCount, UInt64(bytes.count) <= byteCount - at else { return false }
    return medium.write(at: base + at, bytes: bytes)
  }

  func flush() -> Bool {
    medium.flush()
  }
}

/// One formatted recovery volume written simultaneously to the bare volume
/// artifact and the EFI partition of its whole-disk artifact. Release layout
/// staging uses this tee because the two artifacts must carry exactly the same
/// volume bytes. Their output writes physically duplicate the volume, but
/// formatting it or reading the train twice would add avoidable cost beyond
/// those required writes.
final class RecoveryVolumeDiskPairMedia: MutableVolumeMedia {
  let byteCount: UInt64
  private let volume: RecoveryVolumeImageFile
  private let partition: RecoveryDiskPartitionMedia

  init(volume: RecoveryVolumeImageFile, partition: RecoveryDiskPartitionMedia) {
    self.volume = volume
    self.partition = partition
    byteCount = volume.byteCount
  }

  func read(at: UInt64, count: Int) -> [UInt8]? {
    volume.read(at: at, count: count)
  }

  func write(at: UInt64, bytes: [UInt8]) -> Bool {
    volume.write(at: at, bytes: bytes) && partition.write(at: at, bytes: bytes)
  }

  func flush() -> Bool {
    let volumeFlushed = volume.flush()
    let partitionFlushed = partition.flush()
    return volumeFlushed && partitionFlushed
  }
}

/// Stage the bare and GPT-partitioned recovery images of one release from one
/// format-and-populate pass. The outputs are the final paths inside the
/// caller's private release staging tree; failure removes both partial files,
/// while the tree's own atomic rename is what publishes them together.
func stageRecoveryVolumeAndDiskImages(
  from publication: URL, volumeOutput: String, diskOutput: String,
  recoveryBootSet: (archive: [UInt8], signature: [UInt8]),
  systemRoot: Digest256
) throws {
  let sizes = try recoveryVolumeObjectSizes(
    publication: publication, recoveryBootSet: recoveryBootSet)
  guard let geometry = recoveryVolumeImageGeometry(fileSizes: sizes.fileSizes),
    let layout = RecoveryDiskImageLayout(volumeGeometry: geometry)
  else {
    throw TrainRecoveryMediaError.invalidDiskImage("no GPT geometry carries the authenticated objects")
  }
  let volumeImage = URL(fileURLWithPath: volumeOutput, isDirectory: false)
  let diskImage = URL(fileURLWithPath: diskOutput, isDirectory: false)
  guard volumeImage.path != diskImage.path else {
    throw TrainRecoveryMediaError.outputConflict(diskOutput)
  }
  guard !FileManager.default.fileExists(atPath: volumeImage.path) else {
    throw TrainRecoveryMediaError.outputConflict(volumeOutput)
  }
  guard !FileManager.default.fileExists(atPath: diskImage.path) else {
    throw TrainRecoveryMediaError.outputConflict(diskOutput)
  }
  for output in [volumeImage, diskImage] {
    do {
      try FileManager.default.createDirectory(
        at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    } catch { throw TrainRecoveryMediaError.unwritable(output.path) }
  }

  guard let volumeMedium = RecoveryVolumeImageFile(
    creatingAt: volumeImage.path, byteCount: geometry.totalBytes)
  else { throw TrainRecoveryMediaError.unwritable(volumeOutput) }
  guard let diskMedium = RecoveryVolumeImageFile(
    creatingAt: diskImage.path, byteCount: layout.totalBytes)
  else {
    try? volumeMedium.close()
    try? FileManager.default.removeItem(at: volumeImage)
    throw TrainRecoveryMediaError.unwritable(diskOutput)
  }
  var complete = false
  defer {
    try? volumeMedium.close()
    try? diskMedium.close()
    if !complete {
      try? FileManager.default.removeItem(at: volumeImage)
      try? FileManager.default.removeItem(at: diskImage)
    }
  }

  let partition = RecoveryDiskPartitionMedia(
    medium: diskMedium, base: layout.partitionByteOffset, byteCount: layout.partitionBytes)
  var pair = RecoveryVolumeDiskPairMedia(volume: volumeMedium, partition: partition)
  guard formatRecoveryVolumeImage(&pair, geometry: geometry) else {
    throw TrainRecoveryMediaError.unwritable(diskOutput)
  }
  let volume: FatFileSystem<RecoveryVolumeDiskPairMedia>
  do { volume = try FatFileSystem(pair) }
  catch {
    throw TrainRecoveryMediaError.invalidDiskImage(
      "freshly formatted recovery pair does not mount: \(error)")
  }
  try populateRecoveryVolume(
    from: publication, trainSizes: sizes.trainSizes,
    recoveryBootSet: recoveryBootSet, volume: volume)
  do { try volume.sync() } catch { throw TrainRecoveryMediaError.unwritable(diskOutput) }

  guard writeRecoveryDiskGPT(to: diskMedium, layout: layout, systemRoot: systemRoot),
    volumeMedium.flush(), diskMedium.flush()
  else { throw TrainRecoveryMediaError.unwritable(diskOutput) }
  do {
    try volumeMedium.close()
    try diskMedium.close()
  } catch { throw TrainRecoveryMediaError.unwritable(diskOutput) }
  complete = true
}

/// Stage the authenticated recovery layout as a GPT-partitioned whole-disk
/// image. The inner volume is synchronized before either GPT is written, so
/// a truncated staging image never exposes a partition whose contents are
/// incomplete; the completed staging file is synchronized again before the
/// atomic rename.
func stageRecoveryDiskImage(
  from publication: URL, output: String,
  recoveryBootSet: (archive: [UInt8], signature: [UInt8]),
  systemRoot: Digest256
) throws {
  let sizes = try recoveryVolumeObjectSizes(
    publication: publication, recoveryBootSet: recoveryBootSet)
  guard let geometry = recoveryVolumeImageGeometry(fileSizes: sizes.fileSizes),
    let layout = RecoveryDiskImageLayout(volumeGeometry: geometry)
  else {
    throw TrainRecoveryMediaError.invalidDiskImage("no GPT geometry carries the authenticated objects")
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

  guard let medium = RecoveryVolumeImageFile(creatingAt: staging.path, byteCount: layout.totalBytes)
  else { throw TrainRecoveryMediaError.unwritable(output) }
  var closed = false
  defer { if !closed { try? medium.close() } }
  var partition = RecoveryDiskPartitionMedia(
    medium: medium, base: layout.partitionByteOffset, byteCount: layout.partitionBytes)
  guard formatRecoveryVolumeImage(&partition, geometry: geometry) else {
    throw TrainRecoveryMediaError.unwritable(output)
  }

  let volume: FatFileSystem<RecoveryDiskPartitionMedia>
  do { volume = try FatFileSystem(partition) }
  catch {
    throw TrainRecoveryMediaError.invalidDiskImage(
      "freshly formatted recovery partition does not mount: \(error)")
  }
  try populateRecoveryVolume(
    from: publication, trainSizes: sizes.trainSizes,
    recoveryBootSet: recoveryBootSet, volume: volume)

  do { try volume.sync() } catch { throw TrainRecoveryMediaError.unwritable(output) }
  guard writeRecoveryDiskGPT(to: medium, layout: layout, systemRoot: systemRoot),
    medium.flush()
  else { throw TrainRecoveryMediaError.unwritable(output) }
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

private func requireDiskBytes(
  _ medium: RecoveryVolumeImageFile, at offset: UInt64, expected: [UInt8], detail: String
) throws {
  guard let actual = medium.read(at: offset, count: expected.count), actual == expected else {
    throw TrainRecoveryMediaError.invalidDiskImage(detail)
  }
}

private func requireZeroDiskBytes(
  _ medium: RecoveryVolumeImageFile, from offset: UInt64, count: UInt64, detail: String
) throws {
  var position = offset
  var remaining = count
  while remaining != 0 {
    let amount = min(remaining, 1 << 20)
    guard let bytes = medium.read(at: position, count: Int(amount)),
      UInt64(bytes.count) == amount
    else { throw TrainRecoveryMediaError.invalidDiskImage(detail) }
    guard bytes.allSatisfy({ $0 == 0 }) else {
      throw TrainRecoveryMediaError.invalidDiskImage(detail)
    }
    position += amount
    remaining -= amount
  }
}

/// Validate the complete deterministic disk structure, then validate the
/// partition's FAT recovery namespace. Comparing the GPT bytes rather than
/// merely accepting any parseable partition table rejects foreign boot code,
/// additional partitions, changed identifiers and nonzero padding before the
/// partition.
func checkBootableDiskImage(
  medium: RecoveryVolumeImageFile, image: String, against publication: URL,
  recoveryArchive: [UInt8], recoverySignature: [UInt8],
  recoveryBootSet: (archive: [UInt8], signature: [UInt8]),
  systemRoot: Digest256
) throws {
  let sizes = try recoveryVolumeObjectSizes(
    publication: publication, recoveryBootSet: recoveryBootSet)
  guard let geometry = recoveryVolumeImageGeometry(fileSizes: sizes.fileSizes),
    let layout = RecoveryDiskImageLayout(volumeGeometry: geometry)
  else {
    throw TrainRecoveryMediaError.invalidDiskImage("no GPT geometry carries the authenticated objects")
  }
  guard medium.byteCount == layout.totalBytes else {
    throw TrainRecoveryMediaError.invalidDiskImage("disk image size")
  }

  let entries = recoveryDiskEntries(layout: layout, systemRoot: systemRoot)
  let entriesCRC = diskCRC32(entries)
  let sector = UInt64(recoveryDiskSectorBytes)
  try requireDiskBytes(
    medium, at: 0, expected: recoveryDiskProtectiveMBR(layout: layout),
    detail: "protective MBR")
  try requireDiskBytes(
    medium, at: sector,
    expected: recoveryDiskHeader(
      layout: layout, systemRoot: systemRoot, entriesCRC: entriesCRC, primary: true),
    detail: "primary GPT header")
  try requireDiskBytes(
    medium, at: 2 * sector, expected: entries,
    detail: "primary GPT entries")
  try requireDiskBytes(
    medium, at: layout.backupEntriesFirstLBA * sector, expected: entries,
    detail: "backup GPT entries")
  try requireDiskBytes(
    medium, at: layout.backupHeaderLBA * sector,
    expected: recoveryDiskHeader(
      layout: layout, systemRoot: systemRoot, entriesCRC: entriesCRC, primary: false),
    detail: "backup GPT header")
  try requireZeroDiskBytes(
    medium, from: layout.firstUsableLBA * sector,
    count: layout.partitionByteOffset - layout.firstUsableLBA * sector,
    detail: "nonzero bytes before the recovery partition")

  let partition = RecoveryDiskPartitionMedia(
    medium: medium, base: layout.partitionByteOffset, byteCount: layout.partitionBytes)
  try checkBootableVolumeImage(
    medium: partition, image: image, against: publication,
    recoveryArchive: recoveryArchive, recoverySignature: recoverySignature)
}

/// What end-to-end validation of a deterministic physical recovery disk
/// image established about the artifact itself in addition to the
/// authenticated train and recovery boot set it carries. The digest is
/// accumulated by the exact reproduction comparison pass rather than by a
/// later unbound read of the mutable image path.
public struct BootableRecoveryDiskImageValidationReport: Equatable {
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

/// Reproduce the deterministic GPT disk image implied by authenticated
/// inputs and require the presented artifact to be exactly those bytes. The
/// structural GPT/FAT check proves consumability; this comparison closes the
/// remaining namespace for foreign slack, allocation-order or metadata bytes
/// that a merely equivalent filesystem image could carry.
private func checkExactRecoveryDiskImage(
  _ image: String, against publication: URL,
  recoveryBootSet: (archive: [UInt8], signature: [UInt8]), systemRoot: Digest256
) throws -> (bytes: UInt64, digest: Digest256) {
  let work = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: work) }
  do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) }
  catch { throw TrainRecoveryMediaError.unwritable(work.path) }
  let reproduced = work.appendingPathComponent("recovery-disk.img")
  try stageRecoveryDiskImage(
    from: publication, output: reproduced.path, recoveryBootSet: recoveryBootSet,
    systemRoot: systemRoot)
  guard let facts = exactPackagingFileBytesAndDigest(
    reproduced, URL(fileURLWithPath: image, isDirectory: false))
  else { throw TrainRecoveryMediaError.invalidDiskImage("non-canonical deterministic bytes") }
  return facts
}

/// Stage a complete physical recovery disk image. The partition is the
/// authenticated recovery volume of `bootimage`, but firmware reaches it as
/// an EFI system partition of a whole disk rather than as a bare volume.
@discardableResult
public func stageBootableRecoveryDiskImage(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, output: String,
  options: TrainPublicationValidationOptions
) throws -> BootableRecoveryMediaReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  return try withValidatedTrainPackage(path: path, options: options) { extraction, report in
    let bootSet = try authenticateRecoveryBootSet(
      archive: input.archive, signature: input.signature, options: options, train: report.train)
    try requireMatchingRecoveryArchitecture(train: report, bootSet: bootSet)
    try stageRecoveryDiskImage(
      from: extraction, output: output, recoveryBootSet: input,
      systemRoot: report.systemRoot)
    return BootableRecoveryMediaReport(train: report, bootSet: bootSet)
  }
}

/// Validate a complete physical recovery disk image end to end and return
/// the artifact facts established by validation. Besides authenticating the
/// inputs and checking the GPT, partition and recovery namespace, validation
/// requires the presented image to reproduce the exact deterministic bytes
/// those authenticated inputs imply.
@discardableResult
public func validateBootableRecoveryDiskImageArtifact(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, image: String,
  options: TrainPublicationValidationOptions
) throws -> BootableRecoveryDiskImageValidationReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  return try withValidatedTrainPackage(path: path, options: options) { extraction, report in
    let bootSet = try authenticateRecoveryBootSet(
      archive: input.archive, signature: input.signature, options: options, train: report.train)
    try requireMatchingRecoveryArchitecture(train: report, bootSet: bootSet)
    guard let medium = RecoveryVolumeImageFile(updatingAt: image) else {
      throw TrainRecoveryMediaError.unreadable(image)
    }
    defer { try? medium.close() }
    try checkBootableDiskImage(
      medium: medium, image: image, against: extraction,
      recoveryArchive: input.archive, recoverySignature: input.signature,
      recoveryBootSet: input, systemRoot: report.systemRoot)
    let artifact = try checkExactRecoveryDiskImage(
      image, against: extraction, recoveryBootSet: input, systemRoot: report.systemRoot)
    return BootableRecoveryDiskImageValidationReport(
      media: BootableRecoveryMediaReport(train: report, bootSet: bootSet),
      imageBytes: artifact.bytes, imageDigest: artifact.digest)
  }
}

/// Validate a complete physical recovery disk image end to end. This is the
/// media report form of `validateBootableRecoveryDiskImageArtifact` for
/// callers that do not retain artifact-validation evidence.
@discardableResult
public func validateBootableRecoveryDiskImage(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, image: String,
  options: TrainPublicationValidationOptions
) throws -> BootableRecoveryMediaReport {
  try validateBootableRecoveryDiskImageArtifact(
    package: path, recoveryBootSet: archivePath, recoverySignature: signaturePath,
    image: image, options: options).media
}

/// Disk-image staging with an already composed train authority and
/// authentication boundary, used by tests and release automation that compose
/// trust once.
@discardableResult
func stageBootableRecoveryDiskImage(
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
    try stageRecoveryDiskImage(
      from: extraction, output: output, recoveryBootSet: input,
      systemRoot: report.systemRoot)
    return BootableRecoveryMediaReport(train: report, bootSet: bootSet)
  }
}

/// Disk-image artifact validation with an already composed train authority
/// and authentication boundary.
@discardableResult
func validateBootableRecoveryDiskImageArtifact(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, image: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> BootableRecoveryDiskImageValidationReport {
  let input = try recoveryInputBytes(archivePath: archivePath, signaturePath: signaturePath)
  return try withValidatedTrainPackage(
    path: path, authority: authority, securityFloor: securityFloor
  ) { extraction, report in
    let bootSet = recoveryBootSetReportWithObjectEvidence(
      try authenticateRecovery(input.archive, input.signature, report.train),
      archive: input.archive, signature: input.signature)
    guard let medium = RecoveryVolumeImageFile(updatingAt: image) else {
      throw TrainRecoveryMediaError.unreadable(image)
    }
    defer { try? medium.close() }
    try checkBootableDiskImage(
      medium: medium, image: image, against: extraction,
      recoveryArchive: input.archive, recoverySignature: input.signature,
      recoveryBootSet: input, systemRoot: report.systemRoot)
    let artifact = try checkExactRecoveryDiskImage(
      image, against: extraction, recoveryBootSet: input, systemRoot: report.systemRoot)
    return BootableRecoveryDiskImageValidationReport(
      media: BootableRecoveryMediaReport(train: report, bootSet: bootSet),
      imageBytes: artifact.bytes, imageDigest: artifact.digest)
  }
}

/// Disk-image validation with an already composed train authority and
/// authentication boundary.
@discardableResult
func validateBootableRecoveryDiskImage(
  package path: String, recoveryBootSet archivePath: String,
  recoverySignature signaturePath: String, image: String,
  authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> BootableRecoveryMediaReport {
  try validateBootableRecoveryDiskImageArtifact(
    package: path, recoveryBootSet: archivePath, recoverySignature: signaturePath,
    image: image, authority: authority, securityFloor: securityFloor,
    authenticateRecovery: authenticateRecovery).media
}
