import Foundation
import TarwinFAT
import TarwinFsWire
import TarwinReadOnlyFS
import TarwinUpdate

// macOS release disk images. ZIP64 is the transparent transport archive;
// this artifact is the macOS-native form an operator can attach directly:
// one read-only uncompressed UDIF image whose media bytes are a deterministic
// MBR-partitioned FAT volume carrying the complete release layout at its root.
// No host disk-image, partitioning or formatting tool enters production, so
// the bytes are identical on every host. The UDIF checksums are transport
// integrity only; installation trust remains the release layout validation
// performed after extraction.

/// What staging a macOS release disk image established.
public struct MacOSReleaseDiskImageReport: Equatable {
  public var release: TrainReleaseLayoutReport
  public var imageBytes: UInt64

  public init(release: TrainReleaseLayoutReport, imageBytes: UInt64) {
    self.release = release
    self.imageBytes = imageBytes
  }
}

/// What end-to-end validation of a macOS release disk image established about
/// the artifact itself in addition to the authenticated release it carries.
/// `imageDigest` is accumulated while exact validation compares the presented
/// artifact with the deterministic reproduction of its authenticated release,
/// so audit evidence never reopens the mutable image after validation to
/// rediscover its subject.
public struct MacOSReleaseDiskImageValidationReport: Equatable {
  public var release: TrainReleaseLayoutReport
  public var imageBytes: UInt64
  public var imageDigest: Digest256

  public init(
    release: TrainReleaseLayoutReport, imageBytes: UInt64, imageDigest: Digest256
  ) {
    self.release = release
    self.imageBytes = imageBytes
    self.imageDigest = imageDigest
  }
}

/// The first way staging or checking a macOS release disk image fails.
public enum MacOSReleaseDiskImageError: Error, Equatable, CustomStringConvertible {
  case unreadable(String)
  case unwritable(String)
  case outputConflict(String)
  case malformedImage(String)
  case objectMismatch(String)
  case objectTooLarge(String)

  public var description: String {
    switch self {
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .outputConflict(let path): return "macOS disk image output exists: \(path)"
    case .malformedImage(let detail): return "malformed macOS release disk image: \(detail)"
    case .objectMismatch(let path): return "release object changed while imaging: \(path)"
    case .objectTooLarge(let path): return "release object does not fit FAT media: \(path)"
    }
  }
}

private let macOSDiskSectorBytes = 512
private let macOSDiskPartitionFirstLBA: UInt64 = 2048
private let macOSDiskCopyChunkBytes = 1024 * 1024
private let macOSUDIFTrailerBytes = 512
private let macOSUDIFChecksumFieldBytes = 136
private let macOSUDIFCRC32Type: UInt32 = 2
private let macOSUDIFCRC32Bits: UInt32 = 32

private struct MacOSDiskImageLayout: Equatable {
  var volumeGeometry: RecoveryVolumeImageGeometry
  var totalSectors: UInt64

  var partitionByteOffset: UInt64 {
    macOSDiskPartitionFirstLBA * UInt64(macOSDiskSectorBytes)
  }
  var partitionBytes: UInt64 {
    UInt64(volumeGeometry.totalSectors * macOSDiskSectorBytes)
  }
  var totalBytes: UInt64 { totalSectors * UInt64(macOSDiskSectorBytes) }

  init?(fileSizes: [UInt64]) {
    guard let geometry = rootFileVolumeImageGeometry(fileSizes: fileSizes) else { return nil }
    let (total, overflow) = macOSDiskPartitionFirstLBA
      .addingReportingOverflow(UInt64(geometry.totalSectors))
    guard !overflow else { return nil }
    volumeGeometry = geometry
    totalSectors = total
  }
}

private let macOSDiskCRC32Table: [UInt32] = (0..<256).map { seed in
  var crc = UInt32(seed)
  for _ in 0..<8 {
    crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1
  }
  return crc
}

private struct MacOSDiskCRC32 {
  private var state: UInt32 = 0xffff_ffff

  mutating func update(_ bytes: UnsafeRawBufferPointer) {
    for byte in bytes {
      state = macOSDiskCRC32Table[Int((state ^ UInt32(byte)) & 0xff)] ^ (state >> 8)
    }
  }

  func finish() -> UInt32 { ~state }
}

private func macOSDiskCRC32(_ bytes: [UInt8]) -> UInt32 {
  var crc = MacOSDiskCRC32()
  bytes.withUnsafeBytes { crc.update($0) }
  return crc.finish()
}

private func putMacOSDiskWord(
  _ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int
) {
  for index in 0..<count { bytes[offset + index] = UInt8((value >> UInt64(index * 8)) & 0xff) }
}

private func putMacOSDiskBigWord(
  _ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int
) {
  for index in 0..<count {
    bytes[offset + index] = UInt8((value >> UInt64((count - index - 1) * 8)) & 0xff)
  }
}

private func macOSDiskBigWord(_ bytes: [UInt8], at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value = (value << 8) | UInt64(bytes[offset + index]) }
  return value
}

private func macOSReleaseInventoryObject(
  _ inventory: TrainReleaseInventory, name: String
) -> TrainReleaseObjectInventory? {
  switch name {
  case trainReleasePackageObjectName: return inventory.package
  case trainReleaseMetadataObjectName: return inventory.metadata
  case trainReleaseRecoveryImageObjectName: return inventory.recoveryImage
  case trainReleaseRecoveryDiskImageObjectName: return inventory.recoveryDiskImage
  case trainReleaseRecoveryArchiveObjectName: return inventory.recoveryArchive
  case trainReleaseRecoverySignatureObjectName: return inventory.recoverySignature
  default: return nil
  }
}

private func macOSReleaseVolumeFileSizes(
  _ inventory: TrainReleaseInventory
) throws -> [UInt64] {
  try macOSTrainReleaseArchiveEntryNames.map { name in
    if name == trainReleaseInventoryObjectName {
      return UInt64(encodeTrainReleaseInventory(inventory).count)
    }
    guard let object = macOSReleaseInventoryObject(inventory, name: name) else {
      throw MacOSReleaseDiskImageError.malformedImage("inventory entry order")
    }
    guard object.size <= trainRecoveryMediaMaximumFileBytes else {
      throw MacOSReleaseDiskImageError.objectTooLarge(name)
    }
    return object.size
  }
}

private func macOSReleaseMBR(layout: MacOSDiskImageLayout) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: macOSDiskSectorBytes)
  bytes[447] = 0xfe
  bytes[448] = 0xff
  bytes[449] = 0xff
  bytes[450] = layout.volumeGeometry.format == .fat16 ? 0x0e : 0x0c
  bytes[451] = 0xfe
  bytes[452] = 0xff
  bytes[453] = 0xff
  putMacOSDiskWord(
    &bytes, at: 454, value: macOSDiskPartitionFirstLBA, count: 4)
  putMacOSDiskWord(
    &bytes, at: 458, value: UInt64(layout.volumeGeometry.totalSectors), count: 4)
  bytes[510] = 0x55
  bytes[511] = 0xaa
  return bytes
}

private func macOSUDIFChecksumBytes(_ crc: UInt32) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: macOSUDIFChecksumFieldBytes)
  putMacOSDiskBigWord(&bytes, at: 0, value: UInt64(macOSUDIFCRC32Type), count: 4)
  putMacOSDiskBigWord(&bytes, at: 4, value: UInt64(macOSUDIFCRC32Bits), count: 4)
  putMacOSDiskBigWord(&bytes, at: 8, value: UInt64(crc), count: 4)
  return bytes
}

/// The one block table of the canonical image. It covers the entire MBR
/// disk in a single uncompressed run; sparse or compressed alternatives are
/// transport spellings this artifact deliberately does not use.
private func macOSUDIFBlockTable(
  sectorCount: UInt64, mediaBytes: UInt64, crc: UInt32
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: 284)
  bytes[0] = 0x6d
  bytes[1] = 0x69
  bytes[2] = 0x73
  bytes[3] = 0x68
  putMacOSDiskBigWord(&bytes, at: 4, value: 1, count: 4)
  putMacOSDiskBigWord(&bytes, at: 8, value: 0, count: 8)
  putMacOSDiskBigWord(&bytes, at: 16, value: sectorCount, count: 8)
  putMacOSDiskBigWord(&bytes, at: 24, value: 0, count: 8)
  putMacOSDiskBigWord(&bytes, at: 32, value: 0, count: 4)
  putMacOSDiskBigWord(&bytes, at: 36, value: 0, count: 4)
  bytes.replaceSubrange(64..<200, with: macOSUDIFChecksumBytes(crc))
  putMacOSDiskBigWord(&bytes, at: 200, value: 2, count: 4)

  putMacOSDiskBigWord(&bytes, at: 204, value: 1, count: 4)
  putMacOSDiskBigWord(&bytes, at: 208, value: 13, count: 4)
  putMacOSDiskBigWord(&bytes, at: 212, value: 0, count: 8)
  putMacOSDiskBigWord(&bytes, at: 220, value: sectorCount, count: 8)
  putMacOSDiskBigWord(&bytes, at: 228, value: 0, count: 8)
  putMacOSDiskBigWord(&bytes, at: 236, value: mediaBytes, count: 8)

  putMacOSDiskBigWord(&bytes, at: 244, value: 0xffff_ffff, count: 4)
  putMacOSDiskBigWord(&bytes, at: 248, value: 0, count: 4)
  putMacOSDiskBigWord(&bytes, at: 252, value: sectorCount, count: 8)
  putMacOSDiskBigWord(&bytes, at: 260, value: 0, count: 8)
  putMacOSDiskBigWord(&bytes, at: 268, value: mediaBytes, count: 8)
  putMacOSDiskBigWord(&bytes, at: 276, value: 0, count: 8)
  return bytes
}

private func macOSUDIFXML(
  sectorCount: UInt64, mediaBytes: UInt64, crc: UInt32
) -> [UInt8] {
  let table = macOSUDIFBlockTable(sectorCount: sectorCount, mediaBytes: mediaBytes, crc: crc)
  let unwrapped = Data(table).base64EncodedString()
  var encodedLines: [String] = []
  var encodedPosition = unwrapped.startIndex
  while encodedPosition < unwrapped.endIndex {
    let end = unwrapped.index(encodedPosition, offsetBy: 68, limitedBy: unwrapped.endIndex)
      ?? unwrapped.endIndex
    encodedLines.append(String(unwrapped[encodedPosition..<end]))
    encodedPosition = end
  }
  let encoded = encodedLines.joined(separator: "\n\t\t\t\t")
  // The single block run describes the whole partitioned device rather than
  // the filesystem inside it; macOS accepts that device-covering table in its
  // MBR spelling. The mounted volume still carries its own FAT volume label.
  let name = "Master Boot Record (MBR : 0)"
  let text = """
    <?xml version="1.0" encoding="UTF-8"?>
    <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
    <plist version="1.0">
    <dict>
    \t<key>resource-fork</key>
    \t<dict>
    \t\t<key>blkx</key>
    \t\t<array>
    \t\t\t<dict>
    \t\t\t\t<key>Attributes</key>
    \t\t\t\t<string>0x0050</string>
    \t\t\t\t<key>CFName</key>
    \t\t\t\t<string>\(name)</string>
    \t\t\t\t<key>Data</key>
    \t\t\t\t<data>
    \t\t\t\t\(encoded)
    \t\t\t\t</data>
    \t\t\t\t<key>ID</key>
    \t\t\t\t<string>-1</string>
    \t\t\t\t<key>Name</key>
    \t\t\t\t<string>\(name)</string>
    \t\t\t</dict>
    \t\t</array>
    \t\t<key>plst</key>
    \t\t<array/>
    \t</dict>
    </dict>
    </plist>
    """
  return Array(text.utf8)
}

private func macOSUDIFMasterCRC(_ blockCRC: UInt32) -> UInt32 {
  var bytes = [UInt8](repeating: 0, count: 4)
  putMacOSDiskBigWord(&bytes, at: 0, value: UInt64(blockCRC), count: 4)
  return macOSDiskCRC32(bytes)
}

private func macOSUDIFTrailer(
  mediaBytes: UInt64, sectorCount: UInt64, xmlOffset: UInt64, xmlLength: UInt64,
  dataCRC: UInt32, masterCRC: UInt32
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: macOSUDIFTrailerBytes)
  bytes[0] = 0x6b
  bytes[1] = 0x6f
  bytes[2] = 0x6c
  bytes[3] = 0x79
  putMacOSDiskBigWord(&bytes, at: 4, value: 4, count: 4)
  putMacOSDiskBigWord(&bytes, at: 8, value: UInt64(macOSUDIFTrailerBytes), count: 4)
  putMacOSDiskBigWord(&bytes, at: 12, value: 1, count: 4)
  putMacOSDiskBigWord(&bytes, at: 24, value: 0, count: 8)
  putMacOSDiskBigWord(&bytes, at: 32, value: mediaBytes, count: 8)
  bytes.replaceSubrange(80..<216, with: macOSUDIFChecksumBytes(dataCRC))
  putMacOSDiskBigWord(&bytes, at: 216, value: xmlOffset, count: 8)
  putMacOSDiskBigWord(&bytes, at: 224, value: xmlLength, count: 8)
  bytes.replaceSubrange(352..<488, with: macOSUDIFChecksumBytes(masterCRC))
  putMacOSDiskBigWord(&bytes, at: 488, value: 1, count: 4)
  putMacOSDiskBigWord(&bytes, at: 492, value: sectorCount, count: 8)
  return bytes
}

private func readMacOSDiskChunk(_ input: FileHandle, count: Int) throws -> Data {
  var result = Data()
  while result.count < count {
    guard let piece = try input.read(upToCount: count - result.count), !piece.isEmpty else {
      break
    }
    result.append(piece)
  }
  return result
}

private func writeMacOSVolumeBytes<M: MutableVolumeMedia>(
  _ bytes: [UInt8], to file: UInt64, name: String, volume: FatFileSystem<M>
) throws {
  var offset = 0
  while offset < bytes.count {
    let amount = min(macOSDiskCopyChunkBytes, bytes.count - offset)
    let piece = Array(bytes[offset..<(offset + amount)])
    let written: Int
    do { written = try volume.write(file, offset: UInt64(offset), bytes: piece) }
    catch { throw MacOSReleaseDiskImageError.unwritable(name) }
    guard written == piece.count else { throw MacOSReleaseDiskImageError.unwritable(name) }
    offset += amount
  }
}

private func copyMacOSReleaseObjectToVolume<M: MutableVolumeMedia>(
  from source: URL, object: TrainReleaseObjectInventory, to file: UInt64,
  name: String, volume: FatFileSystem<M>
) throws {
  guard let values = try? source.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
    values.isRegularFile == true, values.isSymbolicLink != true,
    let input = try? FileHandle(forReadingFrom: source)
  else { throw MacOSReleaseDiskImageError.unreadable(name) }
  defer { try? input.close() }
  var copied: UInt64 = 0
  var digest = SHA256()
  while copied < object.size {
    let amount = min(UInt64(macOSDiskCopyChunkBytes), object.size - copied)
    guard let piece = try? readMacOSDiskChunk(input, count: Int(amount)),
      UInt64(piece.count) == amount
    else { throw MacOSReleaseDiskImageError.objectMismatch(name) }
    piece.withUnsafeBytes { digest.update($0) }
    let written: Int
    do { written = try volume.write(file, offset: copied, bytes: [UInt8](piece)) }
    catch { throw MacOSReleaseDiskImageError.unwritable(name) }
    guard written == piece.count else { throw MacOSReleaseDiskImageError.unwritable(name) }
    copied += amount
  }
  if let extra = try? input.read(upToCount: 1), !extra.isEmpty {
    throw MacOSReleaseDiskImageError.objectMismatch(name)
  }
  guard digest.finish() == object.digest else {
    throw MacOSReleaseDiskImageError.objectMismatch(name)
  }
}

func writeMacOSReleaseDiskImage(
  release root: URL, inventory: TrainReleaseInventory, output: String
) throws -> UInt64 {
  let fileSizes = try macOSReleaseVolumeFileSizes(inventory)
  guard let layout = MacOSDiskImageLayout(fileSizes: fileSizes) else {
    throw MacOSReleaseDiskImageError.malformedImage("no FAT geometry carries the release")
  }
  let placeholderXML = macOSUDIFXML(
    sectorCount: layout.totalSectors, mediaBytes: layout.totalBytes, crc: 0)
  let imageBytes = layout.totalBytes + UInt64(placeholderXML.count + macOSUDIFTrailerBytes)

  let finalImage = URL(fileURLWithPath: output, isDirectory: false)
  guard !FileManager.default.fileExists(atPath: finalImage.path) else {
    throw MacOSReleaseDiskImageError.outputConflict(output)
  }
  let parent = finalImage.deletingLastPathComponent()
  do { try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true) }
  catch { throw MacOSReleaseDiskImageError.unwritable(output) }
  let staging = parent.appendingPathComponent(
    finalImage.lastPathComponent + ".partial-" + UUID().uuidString, isDirectory: false)
  var moved = false
  defer { if !moved { try? FileManager.default.removeItem(at: staging) } }
  guard let medium = RecoveryVolumeImageFile(creatingAt: staging.path, byteCount: imageBytes)
  else { throw MacOSReleaseDiskImageError.unwritable(output) }
  var closed = false
  defer { if !closed { try? medium.close() } }

  var partition = RecoveryDiskPartitionMedia(
    medium: medium, base: layout.partitionByteOffset, byteCount: layout.partitionBytes)
  guard formatRecoveryVolumeImage(&partition, geometry: layout.volumeGeometry) else {
    throw MacOSReleaseDiskImageError.unwritable(output)
  }
  let volume: FatFileSystem<RecoveryDiskPartitionMedia>
  do { volume = try FatFileSystem(partition) }
  catch { throw MacOSReleaseDiskImageError.malformedImage("fresh volume does not mount") }

  for name in macOSTrainReleaseArchiveEntryNames {
    let file: UInt64
    do { file = try volume.create(parent: volume.root, name: Array(name.utf8), directory: false) }
    catch { throw MacOSReleaseDiskImageError.unwritable(name) }
    if name == trainReleaseInventoryObjectName {
      try writeMacOSVolumeBytes(
        encodeTrainReleaseInventory(inventory), to: file, name: name, volume: volume)
    } else {
      guard let object = macOSReleaseInventoryObject(inventory, name: name) else {
        throw MacOSReleaseDiskImageError.malformedImage("inventory entry order")
      }
      try copyMacOSReleaseObjectToVolume(
        from: root.appendingPathComponent(name, isDirectory: false), object: object,
        to: file, name: name, volume: volume)
    }
  }
  do { try volume.sync() } catch { throw MacOSReleaseDiskImageError.unwritable(output) }
  guard medium.write(at: 0, bytes: macOSReleaseMBR(layout: layout)) else {
    throw MacOSReleaseDiskImageError.unwritable(output)
  }

  var crc = MacOSDiskCRC32()
  var position: UInt64 = 0
  while position < layout.totalBytes {
    let amount = min(UInt64(macOSDiskCopyChunkBytes), layout.totalBytes - position)
    guard let bytes = medium.read(at: position, count: Int(amount)), UInt64(bytes.count) == amount
    else { throw MacOSReleaseDiskImageError.unreadable(output) }
    bytes.withUnsafeBytes { crc.update($0) }
    position += amount
  }
  let mediaCRC = crc.finish()
  let xml = macOSUDIFXML(
    sectorCount: layout.totalSectors, mediaBytes: layout.totalBytes, crc: mediaCRC)
  let trailer = macOSUDIFTrailer(
    mediaBytes: layout.totalBytes, sectorCount: layout.totalSectors,
    xmlOffset: layout.totalBytes, xmlLength: UInt64(xml.count), dataCRC: mediaCRC,
    masterCRC: macOSUDIFMasterCRC(mediaCRC))
  guard xml.count == placeholderXML.count,
    medium.write(at: layout.totalBytes, bytes: xml),
    medium.write(at: layout.totalBytes + UInt64(xml.count), bytes: trailer),
    medium.flush()
  else { throw MacOSReleaseDiskImageError.unwritable(output) }

  do { try medium.close() } catch { throw MacOSReleaseDiskImageError.unwritable(output) }
  closed = true
  guard !FileManager.default.fileExists(atPath: finalImage.path) else {
    throw MacOSReleaseDiskImageError.outputConflict(output)
  }
  guard moveAtomicOutputIntoPlace(staging: staging, final: finalImage) else {
    throw MacOSReleaseDiskImageError.unwritable(output)
  }
  moved = true
  return imageBytes
}

private func checkedMacOSDiskImageRange(
  medium: RecoveryVolumeImageFile, path: String
) throws -> (mediaBytes: UInt64, sectorCount: UInt64, xmlLength: UInt64) {
  guard medium.byteCount > UInt64(macOSUDIFTrailerBytes + 1024),
    let trailer = medium.read(
      at: medium.byteCount - UInt64(macOSUDIFTrailerBytes), count: macOSUDIFTrailerBytes),
    trailer.count == macOSUDIFTrailerBytes,
    Array(trailer[0..<4]) == Array("koly".utf8)
  else { throw MacOSReleaseDiskImageError.malformedImage("UDIF trailer") }
  let mediaBytes = macOSDiskBigWord(trailer, at: 32, count: 8)
  let xmlOffset = macOSDiskBigWord(trailer, at: 216, count: 8)
  let xmlLength = macOSDiskBigWord(trailer, at: 224, count: 8)
  let sectorCount = macOSDiskBigWord(trailer, at: 492, count: 8)
  guard mediaBytes == xmlOffset,
    mediaBytes % UInt64(macOSDiskSectorBytes) == 0,
    mediaBytes / UInt64(macOSDiskSectorBytes) == sectorCount,
    xmlOffset <= medium.byteCount,
    xmlLength <= medium.byteCount - xmlOffset,
    xmlOffset + xmlLength == medium.byteCount - UInt64(macOSUDIFTrailerBytes)
  else { throw MacOSReleaseDiskImageError.malformedImage("UDIF layout") }
  return (mediaBytes, sectorCount, xmlLength)
}

private func validateMacOSUDIFContainer(
  medium: RecoveryVolumeImageFile, path: String
) throws -> (mediaBytes: UInt64, sectorCount: UInt64, xmlLength: UInt64) {
  let range = try checkedMacOSDiskImageRange(medium: medium, path: path)
  var crc = MacOSDiskCRC32()
  var position: UInt64 = 0
  while position < range.mediaBytes {
    let amount = min(UInt64(macOSDiskCopyChunkBytes), range.mediaBytes - position)
    guard let bytes = medium.read(at: position, count: Int(amount)), UInt64(bytes.count) == amount
    else { throw MacOSReleaseDiskImageError.unreadable(path) }
    bytes.withUnsafeBytes { crc.update($0) }
    position += amount
  }
  let mediaCRC = crc.finish()

  let xmlLength = range.xmlLength
  guard let xml = medium.read(at: range.mediaBytes, count: Int(xmlLength)),
    UInt64(xml.count) == xmlLength
  else { throw MacOSReleaseDiskImageError.malformedImage("UDIF XML") }
  let expectedXML = macOSUDIFXML(
    sectorCount: range.sectorCount, mediaBytes: range.mediaBytes, crc: mediaCRC)
  guard xml == expectedXML else {
    throw MacOSReleaseDiskImageError.malformedImage("noncanonical UDIF block table")
  }
  let trailer = medium.read(
    at: medium.byteCount - UInt64(macOSUDIFTrailerBytes), count: macOSUDIFTrailerBytes) ?? []
  let expectedTrailer = macOSUDIFTrailer(
    mediaBytes: range.mediaBytes, sectorCount: range.sectorCount,
    xmlOffset: range.mediaBytes, xmlLength: xmlLength, dataCRC: mediaCRC,
    masterCRC: macOSUDIFMasterCRC(mediaCRC))
  guard trailer == expectedTrailer else {
    throw MacOSReleaseDiskImageError.malformedImage("UDIF checksums or trailer")
  }
  return (range.mediaBytes, range.sectorCount, range.xmlLength)
}

private func requireZeroMacOSDiskBytes(
  _ medium: RecoveryVolumeImageFile, from offset: UInt64, count: UInt64
) throws {
  var position = offset
  var remaining = count
  while remaining != 0 {
    let amount = min(UInt64(macOSDiskCopyChunkBytes), remaining)
    guard let bytes = medium.read(at: position, count: Int(amount)), UInt64(bytes.count) == amount,
      bytes.allSatisfy({ $0 == 0 })
    else { throw MacOSReleaseDiskImageError.malformedImage("nonzero bytes before partition") }
    position += amount
    remaining -= amount
  }
}

private func scanMacOSReleaseVolume<M: MutableVolumeMedia>(
  _ volume: FatFileSystem<M>
) throws -> [String: UInt64] {
  var children: [String: UInt64] = [:]
  var index: UInt64 = 0
  let expected = Set(macOSTrainReleaseArchiveEntryNames)
  while true {
    let entry: FsEntry?
    do { entry = try volume.entry(parent: volume.root, index: index) }
    catch { throw MacOSReleaseDiskImageError.malformedImage("cannot scan release volume") }
    guard let entry else { break }
    let name = entry.withNameBytes { String(decoding: $0, as: UTF8.self) }
    guard index < UInt64(macOSTrainReleaseArchiveEntryNames.count),
      name == macOSTrainReleaseArchiveEntryNames[Int(index)], children[name] == nil,
      !entry.directory
    else {
      throw MacOSReleaseDiskImageError.malformedImage("foreign or duplicate volume entry \(name)")
    }
    children[name] = entry.id
    index += 1
  }
  guard children.count == expected.count else {
    throw MacOSReleaseDiskImageError.malformedImage("incomplete release volume namespace")
  }
  return children
}

private func extractMacOSReleaseVolume<M: MutableVolumeMedia>(
  _ volume: FatFileSystem<M>, into directory: URL
) throws {
  do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
  catch { throw MacOSReleaseDiskImageError.unwritable(directory.path) }
  let children = try scanMacOSReleaseVolume(volume)
  for name in macOSTrainReleaseArchiveEntryNames {
    guard let file = children[name] else {
      throw MacOSReleaseDiskImageError.malformedImage("missing \(name)")
    }
    let attributes: FsEntry
    do { attributes = try volume.attributes(file) }
    catch { throw MacOSReleaseDiskImageError.unreadable(name) }
    let outputURL = directory.appendingPathComponent(name, isDirectory: false)
    guard FileManager.default.createFile(atPath: outputURL.path, contents: nil),
      let output = try? FileHandle(forWritingTo: outputURL)
    else { throw MacOSReleaseDiskImageError.unwritable(name) }
    var written: UInt64 = 0
    var failed = false
    while written < attributes.size {
      let amount = min(UInt64(macOSDiskCopyChunkBytes), attributes.size - written)
      let bytes: [UInt8]
      do { bytes = try volume.read(file, offset: written, count: Int(amount)) }
      catch {
        failed = true
        break
      }
      guard UInt64(bytes.count) == amount else {
        failed = true
        break
      }
      do { try output.write(contentsOf: Data(bytes)) }
      catch {
        failed = true
        break
      }
      written += amount
    }
    do {
      try output.synchronize()
      try output.close()
    } catch { failed = true }
    if failed {
      try? FileManager.default.removeItem(at: outputURL)
      throw MacOSReleaseDiskImageError.unreadable(name)
    }
  }
}

private func validateMacOSDiskVolumeAndExtract(
  medium: RecoveryVolumeImageFile, mediaBytes: UInt64, extraction: URL
) throws {
  guard mediaBytes >= (macOSDiskPartitionFirstLBA + 1) * UInt64(macOSDiskSectorBytes),
    mediaBytes % UInt64(macOSDiskSectorBytes) == 0,
    let mbr = medium.read(at: 0, count: macOSDiskSectorBytes), mbr.count == macOSDiskSectorBytes,
    mbr[510] == 0x55, mbr[511] == 0xaa
  else { throw MacOSReleaseDiskImageError.malformedImage("MBR") }
  guard mbr[446] == 0,
    mbr[447] == 0xfe, mbr[448] == 0xff, mbr[449] == 0xff,
    mbr[451] == 0xfe, mbr[452] == 0xff, mbr[453] == 0xff,
    mbr[450] == 0x0e || mbr[450] == 0x0c
  else { throw MacOSReleaseDiskImageError.malformedImage("partition entry") }
  for offset in [462, 478, 494] {
    guard mbr[offset..<(offset + 16)].allSatisfy({ $0 == 0 }) else {
      throw MacOSReleaseDiskImageError.malformedImage("foreign partition")
    }
  }
  let startBytes = [UInt8](mbr[454..<458])
  let countBytes = [UInt8](mbr[458..<462])
  let firstLBA = UInt32(startBytes[0]) | UInt32(startBytes[1]) << 8
    | UInt32(startBytes[2]) << 16 | UInt32(startBytes[3]) << 24
  let sectorCount = UInt32(countBytes[0]) | UInt32(countBytes[1]) << 8
    | UInt32(countBytes[2]) << 16 | UInt32(countBytes[3]) << 24
  guard UInt64(firstLBA) == macOSDiskPartitionFirstLBA,
    (UInt64(firstLBA) + UInt64(sectorCount)) * UInt64(macOSDiskSectorBytes) == mediaBytes
  else { throw MacOSReleaseDiskImageError.malformedImage("partition extent") }
  try requireZeroMacOSDiskBytes(
    medium, from: UInt64(macOSDiskSectorBytes),
    count: macOSDiskPartitionFirstLBA * UInt64(macOSDiskSectorBytes)
      - UInt64(macOSDiskSectorBytes))

  let partition = RecoveryDiskPartitionMedia(
    medium: medium,
    base: macOSDiskPartitionFirstLBA * UInt64(macOSDiskSectorBytes),
    byteCount: UInt64(sectorCount) * UInt64(macOSDiskSectorBytes))
  do { _ = try FatVolume(partition) }
  catch { throw MacOSReleaseDiskImageError.malformedImage("malformed FAT structure") }
  let volume: FatFileSystem<RecoveryDiskPartitionMedia>
  do { volume = try FatFileSystem(partition) }
  catch { throw MacOSReleaseDiskImageError.malformedImage("not a FAT release volume") }
  guard !volume.readOnly else {
    throw MacOSReleaseDiskImageError.malformedImage("volume is marked in use or damaged")
  }
  try extractMacOSReleaseVolume(volume, into: extraction)
}

private func checkMacOSDiskImageGeometry(
  medium: RecoveryVolumeImageFile, mediaBytes: UInt64, inventory: TrainReleaseInventory
) throws {
  let fileSizes = try macOSReleaseVolumeFileSizes(inventory)
  guard let layout = MacOSDiskImageLayout(fileSizes: fileSizes),
    layout.totalBytes == mediaBytes,
    let actual = medium.read(at: 0, count: macOSDiskSectorBytes),
    actual == macOSReleaseMBR(layout: layout)
  else { throw MacOSReleaseDiskImageError.malformedImage("noncanonical disk geometry") }
}

/// Reproduce the deterministic UDIF image implied by the authenticated
/// release tree and require the presented artifact to be exactly those bytes.
/// Container, partition, FAT and namespace validation prove consumability;
/// this comparison closes the remaining namespace for foreign slack,
/// allocation-order or metadata bytes that a merely equivalent filesystem
/// image could carry. The digest returned by the comparison is therefore the
/// digest of the artifact validation itself accepted.
private func checkExactMacOSReleaseDiskImage(
  _ image: String, release root: URL, inventory: TrainReleaseInventory
) throws -> (bytes: UInt64, digest: Digest256) {
  let work = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: work) }
  do { try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true) }
  catch { throw MacOSReleaseDiskImageError.unwritable(work.path) }
  let reproduced = work.appendingPathComponent("release.dmg")
  _ = try writeMacOSReleaseDiskImage(release: root, inventory: inventory, output: reproduced.path)
  guard let facts = exactPackagingFileBytesAndDigest(
    reproduced, URL(fileURLWithPath: image, isDirectory: false))
  else { throw MacOSReleaseDiskImageError.malformedImage("non-canonical deterministic bytes") }
  return facts
}

/// Stage a complete release layout as a canonical read-only macOS UDIF
/// disk image. Validation of the release finishes before the staging file is
/// created, and each artifact's digest is recomputed in the same pass that
/// writes it into the volume.
@discardableResult
public func stageMacOSTrainReleaseDiskImage(
  release: String, output: String, options: TrainPublicationValidationOptions
) throws -> MacOSReleaseDiskImageReport {
  let report = try validateTrainReleaseLayout(release: release, options: options)
  let bytes = try writeMacOSReleaseDiskImage(
    release: URL(fileURLWithPath: release, isDirectory: true),
    inventory: report.inventory, output: output)
  return MacOSReleaseDiskImageReport(release: report, imageBytes: bytes)
}

/// Disk-image staging with an already composed authority and recovery
/// authentication boundary, used by tests and automation that compose trust once.
@discardableResult
func stageMacOSTrainReleaseDiskImage(
  release: String, output: String, authority: TrainPackageAuthority,
  securityFloor: UInt64 = 0, authenticateRecovery: RecoveryBootSetAuthentication
) throws -> MacOSReleaseDiskImageReport {
  let report = try validateTrainReleaseLayout(
    release: release, authority: authority, securityFloor: securityFloor,
    authenticateRecovery: authenticateRecovery)
  let bytes = try writeMacOSReleaseDiskImage(
    release: URL(fileURLWithPath: release, isDirectory: true),
    inventory: report.inventory, output: output)
  return MacOSReleaseDiskImageReport(release: report, imageBytes: bytes)
}

/// Validate a canonical macOS UDIF release disk image end to end. The UDIF
/// structure and checksums are exact, the MBR and zero padding are canonical,
/// the FAT structure and root namespace are exact, the extracted release
/// passes the complete installation-trust release validation, and the whole
/// presented artifact byte-for-byte equals the deterministic image that
/// authenticated release implies.
@discardableResult
public func validateMacOSTrainReleaseDiskImage(
  path: String, options: TrainPublicationValidationOptions
) throws -> MacOSReleaseDiskImageValidationReport {
  guard let medium = RecoveryVolumeImageFile(updatingAt: path) else {
    throw MacOSReleaseDiskImageError.unreadable(path)
  }
  defer { try? medium.close() }
  let range = try validateMacOSUDIFContainer(medium: medium, path: path)
  let extraction = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: extraction) }
  try validateMacOSDiskVolumeAndExtract(
    medium: medium, mediaBytes: range.mediaBytes, extraction: extraction)
  let report = try validateTrainReleaseLayout(release: extraction.path, options: options)
  try checkMacOSDiskImageGeometry(
    medium: medium, mediaBytes: range.mediaBytes, inventory: report.inventory)
  let artifact = try checkExactMacOSReleaseDiskImage(
    path, release: extraction, inventory: report.inventory)
  return MacOSReleaseDiskImageValidationReport(
    release: report, imageBytes: artifact.bytes, imageDigest: artifact.digest)
}

/// Disk-image validation with an already composed authority and recovery
/// authentication boundary.
@discardableResult
func validateMacOSTrainReleaseDiskImage(
  path: String, authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> MacOSReleaseDiskImageValidationReport {
  guard let medium = RecoveryVolumeImageFile(updatingAt: path) else {
    throw MacOSReleaseDiskImageError.unreadable(path)
  }
  defer { try? medium.close() }
  let range = try validateMacOSUDIFContainer(medium: medium, path: path)
  let extraction = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: extraction) }
  try validateMacOSDiskVolumeAndExtract(
    medium: medium, mediaBytes: range.mediaBytes, extraction: extraction)
  let report = try validateTrainReleaseLayout(
    release: extraction.path, authority: authority, securityFloor: securityFloor,
    authenticateRecovery: authenticateRecovery)
  try checkMacOSDiskImageGeometry(
    medium: medium, mediaBytes: range.mediaBytes, inventory: report.inventory)
  let artifact = try checkExactMacOSReleaseDiskImage(
    path, release: extraction, inventory: report.inventory)
  return MacOSReleaseDiskImageValidationReport(
    release: report, imageBytes: artifact.bytes, imageDigest: artifact.digest)
}

/// Materialize a canonical macOS UDIF release disk image as its release
/// layout. The image's container, partition, FAT volume and object namespace
/// are validated while it is copied into a private sibling of `output`; that
/// exact tree then authenticates end to end, the canonical disk geometry is
/// checked against its authenticated inventory, and the presented artifact
/// must reproduce the deterministic bytes that tree implies before the tree
/// is synchronized and renamed into place.
@discardableResult
public func materializeMacOSTrainReleaseDiskImage(
  path: String, output: String, options: TrainPublicationValidationOptions
) throws -> TrainReleaseLayoutReport {
  guard let medium = RecoveryVolumeImageFile(updatingAt: path) else {
    throw MacOSReleaseDiskImageError.unreadable(path)
  }
  defer { try? medium.close() }
  let range = try validateMacOSUDIFContainer(medium: medium, path: path)
  return try materializeValidatedReleaseTree(
    output: output,
    extract: {
      try validateMacOSDiskVolumeAndExtract(
        medium: medium, mediaBytes: range.mediaBytes, extraction: $0)
    },
    validate: {
      let report = try validateTrainReleaseLayout(release: $0, options: options)
      try checkMacOSDiskImageGeometry(
        medium: medium, mediaBytes: range.mediaBytes, inventory: report.inventory)
      _ = try checkExactMacOSReleaseDiskImage(
        path, release: URL(fileURLWithPath: $0, isDirectory: true), inventory: report.inventory)
      return report
    })
}

/// Disk-image materialization with an already composed authority and recovery
/// authentication boundary.
@discardableResult
func materializeMacOSTrainReleaseDiskImage(
  path: String, output: String, authority: TrainPackageAuthority,
  securityFloor: UInt64 = 0, authenticateRecovery: RecoveryBootSetAuthentication
) throws -> TrainReleaseLayoutReport {
  guard let medium = RecoveryVolumeImageFile(updatingAt: path) else {
    throw MacOSReleaseDiskImageError.unreadable(path)
  }
  defer { try? medium.close() }
  let range = try validateMacOSUDIFContainer(medium: medium, path: path)
  return try materializeValidatedReleaseTree(
    output: output,
    extract: {
      try validateMacOSDiskVolumeAndExtract(
        medium: medium, mediaBytes: range.mediaBytes, extraction: $0)
    },
    validate: {
      let report = try validateTrainReleaseLayout(
        release: $0, authority: authority, securityFloor: securityFloor,
        authenticateRecovery: authenticateRecovery)
      try checkMacOSDiskImageGeometry(
        medium: medium, mediaBytes: range.mediaBytes, inventory: report.inventory)
      _ = try checkExactMacOSReleaseDiskImage(
        path, release: URL(fileURLWithPath: $0, isDirectory: true), inventory: report.inventory)
      return report
    })
}
