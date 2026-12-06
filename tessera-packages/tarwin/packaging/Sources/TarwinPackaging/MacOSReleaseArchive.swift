import Foundation
import TarwinUpdate

// macOS transport archives. A complete release layout is already the
// self-contained install contract; this artifact is the form in which that
// contract is convenient to move through macOS user-mode tools. Finder,
// Archive Utility and `ditto` all unpack ZIP64, so the package writes one
// canonical uncompressed ZIP64 archive rather than relying on a host zip
// tool. Stored objects keep the transport byte-for-byte transparent: the
// bytes unpacked are exactly the authenticated release artifacts, never a
// recompression or host-dependent encoding of them.
//
// The canonical profile is deliberately narrower than ZIP in general:
// entries are the six release artifacts followed by `release.trl`, in that
// order, at the root of the archive. There are no directories, padding,
// comments, timestamps beyond the fixed ZIP epoch, permissions, extra
// fields other than ZIP64 sizing, data descriptors, disks or compression.
// Every entry uses version-needed 45, ZIP64 size and local-offset fields and
// the fixed DOS date 1980-01-01. Entry order and canonical record spelling
// are part of the artifact contract, so the same authenticated release
// layout produces the same archive bytes on every host.
//
// Local headers carry their CRC-32 in the header rather than a data
// descriptor. The writer streams each object once, patches the small header
// in its private staging file after the object's checksum is known, and
// renames the result only after the complete central directory and ZIP64
// end records are synchronized. Readers validate the exact canonical record
// layout before extraction and then check every streamed object against the
// CRC-32 its central and local records both carry. Content trust still comes
// from validating the extracted release layout end to end; ZIP checksums are
// transport integrity, not installation authentication.

/// The release object names carried by a macOS transport archive, in entry
/// order. Unlike a general-purpose zip of a directory, there are no directory
/// entries and the inventory is a normal final member.
public let macOSTrainReleaseArchiveEntryNames =
  trainReleaseLayoutObjectNames + [trainReleaseInventoryObjectName]

/// What staging a macOS transport archive established.
public struct MacOSReleaseArchiveReport: Equatable {
  public var release: TrainReleaseLayoutReport
  public var archiveBytes: UInt64

  public init(release: TrainReleaseLayoutReport, archiveBytes: UInt64) {
    self.release = release
    self.archiveBytes = archiveBytes
  }
}

/// What end-to-end validation of a macOS transport archive established about
/// the artifact itself in addition to the authenticated release it carries.
/// `archiveDigest` is the SHA-256 of the complete byte object as that object
/// was structurally checked and extracted, so validation evidence never needs
/// to reopen the mutable artifact path to learn what was validated.
public struct MacOSReleaseArchiveValidationReport: Equatable {
  public var release: TrainReleaseLayoutReport
  public var archiveBytes: UInt64
  public var archiveDigest: Digest256

  public init(
    release: TrainReleaseLayoutReport, archiveBytes: UInt64, archiveDigest: Digest256
  ) {
    self.release = release
    self.archiveBytes = archiveBytes
    self.archiveDigest = archiveDigest
  }
}

/// The first way staging or checking a macOS transport archive fails its
/// contract.
public enum MacOSReleaseArchiveError: Error, Equatable, CustomStringConvertible {
  case unreadable(String)
  case unwritable(String)
  case outputConflict(String)
  case malformedArchive(String)
  case objectMismatch(String)
  case entryChecksumMismatch(String)

  public var description: String {
    switch self {
    case .unreadable(let path): return "cannot read \(path)"
    case .unwritable(let path): return "cannot write \(path)"
    case .outputConflict(let path): return "macOS archive output exists: \(path)"
    case .malformedArchive(let detail): return "malformed macOS release archive: \(detail)"
    case .objectMismatch(let path): return "release object changed while archiving: \(path)"
    case .entryChecksumMismatch(let path): return "macOS archive entry checksum mismatch: \(path)"
    }
  }
}

private let zipLocalHeaderBytes = 30
private let zipCentralHeaderBytes = 46
private let zip64EndRecordBytes = 56
private let zip64LocatorBytes = 20
private let zipEndRecordBytes = 22
private let zipEndStructureBytes =
  zip64EndRecordBytes + zip64LocatorBytes + zipEndRecordBytes
private let zipLocalExtraBytes = 20
private let zipCentralExtraBytes = 28
private let zipVersionNeeded: UInt64 = 45
private let zipModifiedDate: UInt64 = 33
private let zip32Sentinel: UInt64 = 0xffff_ffff
private let zip16Sentinel: UInt64 = 0xffff
private let zipCopyChunkBytes = 1024 * 1024

private let zipCRC32Table: [UInt32] = (0..<256).map { seed in
  var crc = UInt32(seed)
  for _ in 0..<8 {
    crc = (crc & 1) == 1 ? (crc >> 1) ^ 0xedb8_8320 : crc >> 1
  }
  return crc
}

private struct ZipCRC32 {
  private var state: UInt32 = 0xffff_ffff

  mutating func update(_ bytes: UnsafeRawBufferPointer) {
    for byte in bytes {
      state = zipCRC32Table[Int((state ^ UInt32(byte)) & 0xff)] ^ (state >> 8)
    }
  }

  func finish() -> UInt32 { ~state }
}

private struct ZipEntry: Equatable {
  var name: String
  var size: UInt64
  var crc: UInt32
  var localOffset: UInt64
  var dataOffset: UInt64
}

private struct ParsedMacOSArchive {
  var entries: [ZipEntry]
  var centralOffset: UInt64
  var centralBytes: UInt64
  var archiveBytes: UInt64
}

private enum ZipCopyFailure: Error {
  case read
  case write
}

private func putZipWord(_ bytes: inout [UInt8], at offset: Int, value: UInt64, count: Int) {
  for index in 0..<count { bytes[offset + index] = UInt8((value >> UInt64(index * 8)) & 0xff) }
}

private func zipWord(_ bytes: UnsafeRawBufferPointer, at offset: Int, count: Int) -> UInt64 {
  var value: UInt64 = 0
  for index in 0..<count { value |= UInt64(bytes[offset + index]) << UInt64(index * 8) }
  return value
}

private func zipFixedTimeFields(_ bytes: inout [UInt8], timeOffset: Int, dateOffset: Int) {
  putZipWord(&bytes, at: timeOffset, value: 0, count: 2)
  putZipWord(&bytes, at: dateOffset, value: zipModifiedDate, count: 2)
}

private func zipLocalHeader(name: String, size: UInt64, crc: UInt32) -> [UInt8] {
  let nameBytes = Array(name.utf8)
  var bytes = [UInt8](
    repeating: 0, count: zipLocalHeaderBytes + nameBytes.count + zipLocalExtraBytes)
  putZipWord(&bytes, at: 0, value: 0x0403_4b50, count: 4)
  putZipWord(&bytes, at: 4, value: zipVersionNeeded, count: 2)
  zipFixedTimeFields(&bytes, timeOffset: 10, dateOffset: 12)
  putZipWord(&bytes, at: 14, value: UInt64(crc), count: 4)
  putZipWord(&bytes, at: 18, value: zip32Sentinel, count: 4)
  putZipWord(&bytes, at: 22, value: zip32Sentinel, count: 4)
  putZipWord(&bytes, at: 26, value: UInt64(nameBytes.count), count: 2)
  putZipWord(&bytes, at: 28, value: UInt64(zipLocalExtraBytes), count: 2)
  bytes.replaceSubrange(
    zipLocalHeaderBytes..<(zipLocalHeaderBytes + nameBytes.count), with: nameBytes)
  let extra = zipLocalHeaderBytes + nameBytes.count
  putZipWord(&bytes, at: extra, value: 1, count: 2)
  putZipWord(&bytes, at: extra + 2, value: 16, count: 2)
  putZipWord(&bytes, at: extra + 4, value: size, count: 8)
  putZipWord(&bytes, at: extra + 12, value: size, count: 8)
  return bytes
}

private func zipCentralHeader(entry: ZipEntry) -> [UInt8] {
  let nameBytes = Array(entry.name.utf8)
  var bytes = [UInt8](
    repeating: 0, count: zipCentralHeaderBytes + nameBytes.count + zipCentralExtraBytes)
  putZipWord(&bytes, at: 0, value: 0x0201_4b50, count: 4)
  putZipWord(&bytes, at: 4, value: zipVersionNeeded, count: 2)
  putZipWord(&bytes, at: 6, value: zipVersionNeeded, count: 2)
  zipFixedTimeFields(&bytes, timeOffset: 12, dateOffset: 14)
  putZipWord(&bytes, at: 16, value: UInt64(entry.crc), count: 4)
  putZipWord(&bytes, at: 20, value: zip32Sentinel, count: 4)
  putZipWord(&bytes, at: 24, value: zip32Sentinel, count: 4)
  putZipWord(&bytes, at: 28, value: UInt64(nameBytes.count), count: 2)
  putZipWord(&bytes, at: 30, value: UInt64(zipCentralExtraBytes), count: 2)
  putZipWord(&bytes, at: 42, value: zip32Sentinel, count: 4)
  bytes.replaceSubrange(
    zipCentralHeaderBytes..<(zipCentralHeaderBytes + nameBytes.count), with: nameBytes)
  let extra = zipCentralHeaderBytes + nameBytes.count
  putZipWord(&bytes, at: extra, value: 1, count: 2)
  putZipWord(&bytes, at: extra + 2, value: 24, count: 2)
  putZipWord(&bytes, at: extra + 4, value: entry.size, count: 8)
  putZipWord(&bytes, at: extra + 12, value: entry.size, count: 8)
  putZipWord(&bytes, at: extra + 20, value: entry.localOffset, count: 8)
  return bytes
}

private func zipEndRecords(
  centralOffset: UInt64, centralBytes: UInt64, entryCount: UInt64, zip64Offset: UInt64
) -> [UInt8] {
  var bytes = [UInt8](repeating: 0, count: zipEndStructureBytes)
  putZipWord(&bytes, at: 0, value: 0x0606_4b50, count: 4)
  putZipWord(&bytes, at: 4, value: 44, count: 8)
  putZipWord(&bytes, at: 12, value: zipVersionNeeded, count: 2)
  putZipWord(&bytes, at: 14, value: zipVersionNeeded, count: 2)
  putZipWord(&bytes, at: 24, value: entryCount, count: 8)
  putZipWord(&bytes, at: 32, value: entryCount, count: 8)
  putZipWord(&bytes, at: 40, value: centralBytes, count: 8)
  putZipWord(&bytes, at: 48, value: centralOffset, count: 8)

  let locator = zip64EndRecordBytes
  putZipWord(&bytes, at: locator, value: 0x0706_4b50, count: 4)
  putZipWord(&bytes, at: locator + 8, value: zip64Offset, count: 8)
  putZipWord(&bytes, at: locator + 16, value: 1, count: 4)

  let end = zip64EndRecordBytes + zip64LocatorBytes
  putZipWord(&bytes, at: end, value: 0x0605_4b50, count: 4)
  putZipWord(&bytes, at: end + 8, value: zip16Sentinel, count: 2)
  putZipWord(&bytes, at: end + 10, value: zip16Sentinel, count: 2)
  putZipWord(&bytes, at: end + 12, value: zip32Sentinel, count: 4)
  putZipWord(&bytes, at: end + 16, value: zip32Sentinel, count: 4)
  return bytes
}

private func writeZipBytes(_ handle: FileHandle, _ bytes: [UInt8]) throws {
  do { try handle.write(contentsOf: Data(bytes)) }
  catch { throw ZipCopyFailure.write }
}

private func patchZipCRC(_ handle: FileHandle, localOffset: UInt64, crc: UInt32) throws {
  var patch = [UInt8](repeating: 0, count: 4)
  putZipWord(&patch, at: 0, value: UInt64(crc), count: 4)
  do {
    try handle.seek(toOffset: localOffset + 14)
    try handle.write(contentsOf: Data(patch))
    _ = try handle.seekToEnd()
  } catch { throw ZipCopyFailure.write }
}

private func copyZipEntryData(
  source: FileHandle, output: FileHandle, expectedSize: UInt64,
  crc: inout ZipCRC32, sha256: inout SHA256
) throws -> UInt64 {
  var copied: UInt64 = 0
  while true {
    let piece: Data?
    do { piece = try source.read(upToCount: zipCopyChunkBytes) }
    catch { throw ZipCopyFailure.read }
    guard let piece, !piece.isEmpty else { break }
    do { try output.write(contentsOf: piece) }
    catch { throw ZipCopyFailure.write }
    piece.withUnsafeBytes { raw in
      crc.update(raw)
      sha256.update(raw)
    }
    copied += UInt64(piece.count)
    if copied > expectedSize { break }
  }
  return copied
}

private func checkedZipOffset(_ value: UInt64, adding increment: UInt64) -> UInt64? {
  let (sum, overflow) = value.addingReportingOverflow(increment)
  return overflow ? nil : sum
}

private func regularMacOSArchiveFile(_ url: URL) -> Bool {
  guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
  else { return false }
  return values.isRegularFile == true && values.isSymbolicLink != true
}

private func macOSArchiveObject(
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

/// Write the canonical transport archive of an already validated release
/// layout. Artifacts are copied in one streaming pass each while SHA-256 is
/// recomputed; the bytes must still be the inventory's authenticated bytes
/// when they are read for output, so validation and emission cannot be
/// separated by replacement with a different artifact.
func writeMacOSReleaseArchive(
  release root: URL, inventory: TrainReleaseInventory, output: String
) throws -> UInt64 {
  var atomicOutput: AtomicFileOutput
  do { atomicOutput = try openAtomicFileOutput(output) }
  catch AtomicOutputError.conflict { throw MacOSReleaseArchiveError.outputConflict(output) }
  catch { throw MacOSReleaseArchiveError.unwritable(output) }
  var finished = false
  defer { if !finished { atomicOutput.abandon() } }
  let outputHandle = atomicOutput.handle

  do {
    var entries: [ZipEntry] = []
    entries.reserveCapacity(macOSTrainReleaseArchiveEntryNames.count)
    var offset: UInt64 = 0
    for name in macOSTrainReleaseArchiveEntryNames {
      let inventoryObject = macOSArchiveObject(inventory, name: name)
      let inventoryBytes = name == trainReleaseInventoryObjectName
        ? encodeTrainReleaseInventory(inventory) : []
      let expectedSize = inventoryObject?.size ?? UInt64(inventoryBytes.count)
      let headerSize = UInt64(zipLocalHeaderBytes + name.utf8.count + zipLocalExtraBytes)
      guard let dataOffset = checkedZipOffset(offset, adding: headerSize),
        let nextOffset = checkedZipOffset(dataOffset, adding: expectedSize)
      else { throw MacOSReleaseArchiveError.unwritable(output) }

      try writeZipBytes(outputHandle, zipLocalHeader(name: name, size: expectedSize, crc: 0))
      var crc = ZipCRC32()
      if name == trainReleaseInventoryObjectName {
        do { try outputHandle.write(contentsOf: Data(inventoryBytes)) }
        catch { throw MacOSReleaseArchiveError.unwritable(output) }
        inventoryBytes.withUnsafeBytes { crc.update($0) }
      } else {
        guard let inventoryObject else {
          throw MacOSReleaseArchiveError.malformedArchive("entry order")
        }
        let inputURL = root.appendingPathComponent(name, isDirectory: false)
        guard regularMacOSArchiveFile(inputURL),
          let input = try? FileHandle(forReadingFrom: inputURL)
        else { throw MacOSReleaseArchiveError.unreadable(name) }
        var hash = SHA256()
        let copied: UInt64
        do {
          copied = try copyZipEntryData(
            source: input, output: outputHandle, expectedSize: inventoryObject.size,
            crc: &crc, sha256: &hash)
          try input.close()
        } catch ZipCopyFailure.read {
          try? input.close()
          throw MacOSReleaseArchiveError.unreadable(name)
        } catch ZipCopyFailure.write {
          try? input.close()
          throw MacOSReleaseArchiveError.unwritable(output)
        } catch {
          try? input.close()
          throw MacOSReleaseArchiveError.unreadable(name)
        }
        guard copied == inventoryObject.size, hash.finish() == inventoryObject.digest else {
          throw MacOSReleaseArchiveError.objectMismatch(name)
        }
      }
      let finishedCRC = crc.finish()
      do { try patchZipCRC(outputHandle, localOffset: offset, crc: finishedCRC) }
      catch { throw MacOSReleaseArchiveError.unwritable(output) }
      entries.append(
        ZipEntry(
          name: name, size: expectedSize, crc: finishedCRC,
          localOffset: offset, dataOffset: dataOffset))
      offset = nextOffset
    }

    let centralOffset = offset
    var centralBytes: UInt64 = 0
    for entry in entries {
      let record = zipCentralHeader(entry: entry)
      try writeZipBytes(outputHandle, record)
      guard let next = checkedZipOffset(centralBytes, adding: UInt64(record.count))
      else { throw MacOSReleaseArchiveError.unwritable(output) }
      centralBytes = next
    }
    guard let zip64Offset = checkedZipOffset(centralOffset, adding: centralBytes)
    else { throw MacOSReleaseArchiveError.unwritable(output) }
    let end = zipEndRecords(
      centralOffset: centralOffset, centralBytes: centralBytes,
      entryCount: UInt64(entries.count), zip64Offset: zip64Offset)
    try writeZipBytes(outputHandle, end)
    guard let archiveBytes = checkedZipOffset(zip64Offset, adding: UInt64(end.count))
    else { throw MacOSReleaseArchiveError.unwritable(output) }

    do { try atomicOutput.finish() }
    catch { throw MacOSReleaseArchiveError.unwritable(output) }
    finished = true
    return archiveBytes
  } catch let error as MacOSReleaseArchiveError {
    throw error
  } catch {
    throw MacOSReleaseArchiveError.unwritable(output)
  }
}

private func readZipAt(_ handle: FileHandle, offset: UInt64, count: Int) throws -> Data {
  do {
    try handle.seek(toOffset: offset)
    var result = Data()
    while result.count < count {
      guard let piece = try handle.read(upToCount: count - result.count), !piece.isEmpty else {
        break
      }
      result.append(piece)
    }
    return result
  } catch { throw ZipCopyFailure.read }
}

private func malformedZip(_ detail: String) -> MacOSReleaseArchiveError {
  .malformedArchive(detail)
}

private func validateZipEnd(
  _ data: Data, centralOffset: UInt64, centralBytes: UInt64, entries: Int,
  zip64Offset: UInt64
) -> Bool {
  guard data.count == zipEndStructureBytes else { return false }
  return data.withUnsafeBytes { bytes in
    zipWord(bytes, at: 0, count: 4) == 0x0606_4b50
      && zipWord(bytes, at: 4, count: 8) == 44
      && zipWord(bytes, at: 12, count: 2) == zipVersionNeeded
      && zipWord(bytes, at: 14, count: 2) == zipVersionNeeded
      && zipWord(bytes, at: 16, count: 4) == 0
      && zipWord(bytes, at: 20, count: 4) == 0
      && zipWord(bytes, at: 24, count: 8) == UInt64(entries)
      && zipWord(bytes, at: 32, count: 8) == UInt64(entries)
      && zipWord(bytes, at: 40, count: 8) == centralBytes
      && zipWord(bytes, at: 48, count: 8) == centralOffset
      && zipWord(bytes, at: zip64EndRecordBytes, count: 4) == 0x0706_4b50
      && zipWord(bytes, at: zip64EndRecordBytes + 4, count: 4) == 0
      && zipWord(bytes, at: zip64EndRecordBytes + 8, count: 8) == zip64Offset
      && zipWord(bytes, at: zip64EndRecordBytes + 16, count: 4) == 1
      && zipWord(bytes, at: zip64EndRecordBytes + zip64LocatorBytes, count: 4) == 0x0605_4b50
      && zipWord(bytes, at: zip64EndRecordBytes + zip64LocatorBytes + 4, count: 2) == 0
      && zipWord(bytes, at: zip64EndRecordBytes + zip64LocatorBytes + 6, count: 2) == 0
      && zipWord(bytes, at: zip64EndRecordBytes + zip64LocatorBytes + 8, count: 2) == zip16Sentinel
      && zipWord(bytes, at: zip64EndRecordBytes + zip64LocatorBytes + 10, count: 2) == zip16Sentinel
      && zipWord(bytes, at: zip64EndRecordBytes + zip64LocatorBytes + 12, count: 4) == zip32Sentinel
      && zipWord(bytes, at: zip64EndRecordBytes + zip64LocatorBytes + 16, count: 4) == zip32Sentinel
      && zipWord(bytes, at: zip64EndRecordBytes + zip64LocatorBytes + 20, count: 2) == 0
  }
}

private func parseCentralEntry(
  _ data: Data, expectedName: String, expectedOffset: UInt64
) -> ZipEntry? {
  let nameBytes = Array(expectedName.utf8)
  let total = zipCentralHeaderBytes + nameBytes.count + zipCentralExtraBytes
  guard data.count == total else { return nil }
  return data.withUnsafeBytes { bytes in
    guard zipWord(bytes, at: 0, count: 4) == 0x0201_4b50,
      zipWord(bytes, at: 4, count: 2) == zipVersionNeeded,
      zipWord(bytes, at: 6, count: 2) == zipVersionNeeded,
      zipWord(bytes, at: 8, count: 2) == 0,
      zipWord(bytes, at: 10, count: 2) == 0,
      zipWord(bytes, at: 12, count: 2) == 0,
      zipWord(bytes, at: 14, count: 2) == zipModifiedDate,
      zipWord(bytes, at: 20, count: 4) == zip32Sentinel,
      zipWord(bytes, at: 24, count: 4) == zip32Sentinel,
      zipWord(bytes, at: 28, count: 2) == UInt64(nameBytes.count),
      zipWord(bytes, at: 30, count: 2) == UInt64(zipCentralExtraBytes),
      zipWord(bytes, at: 32, count: 2) == 0,
      zipWord(bytes, at: 34, count: 2) == 0,
      zipWord(bytes, at: 36, count: 2) == 0,
      zipWord(bytes, at: 38, count: 4) == 0,
      zipWord(bytes, at: 42, count: 4) == zip32Sentinel
    else { return nil }
    for index in 0..<nameBytes.count
    where bytes[zipCentralHeaderBytes + index] != nameBytes[index] {
      return nil
    }
    let extra = zipCentralHeaderBytes + nameBytes.count
    guard zipWord(bytes, at: extra, count: 2) == 1,
      zipWord(bytes, at: extra + 2, count: 2) == 24,
      zipWord(bytes, at: extra + 20, count: 8) == expectedOffset
    else { return nil }
    let size = zipWord(bytes, at: extra + 4, count: 8)
    guard zipWord(bytes, at: extra + 12, count: 8) == size else { return nil }
    return ZipEntry(
      name: expectedName, size: size, crc: UInt32(zipWord(bytes, at: 16, count: 4)),
      localOffset: expectedOffset, dataOffset: 0)
  }
}

private func validateLocalEntry(
  _ data: Data, entry: ZipEntry
) -> UInt64? {
  let nameBytes = Array(entry.name.utf8)
  let total = zipLocalHeaderBytes + nameBytes.count + zipLocalExtraBytes
  guard data.count == total else { return nil }
  let valid = data.withUnsafeBytes { bytes in
    guard zipWord(bytes, at: 0, count: 4) == 0x0403_4b50,
      zipWord(bytes, at: 4, count: 2) == zipVersionNeeded,
      zipWord(bytes, at: 6, count: 2) == 0,
      zipWord(bytes, at: 8, count: 2) == 0,
      zipWord(bytes, at: 10, count: 2) == 0,
      zipWord(bytes, at: 12, count: 2) == zipModifiedDate,
      zipWord(bytes, at: 14, count: 4) == UInt64(entry.crc),
      zipWord(bytes, at: 18, count: 4) == zip32Sentinel,
      zipWord(bytes, at: 22, count: 4) == zip32Sentinel,
      zipWord(bytes, at: 26, count: 2) == UInt64(nameBytes.count),
      zipWord(bytes, at: 28, count: 2) == UInt64(zipLocalExtraBytes)
    else { return false }
    for index in 0..<nameBytes.count where bytes[zipLocalHeaderBytes + index] != nameBytes[index] {
      return false
    }
    let extra = zipLocalHeaderBytes + nameBytes.count
    return zipWord(bytes, at: extra, count: 2) == 1
      && zipWord(bytes, at: extra + 2, count: 2) == 16
      && zipWord(bytes, at: extra + 4, count: 8) == entry.size
      && zipWord(bytes, at: extra + 12, count: 8) == entry.size
  }
  return valid ? entry.localOffset + UInt64(total) : nil
}

/// Parse the exact canonical ZIP64 profile. This is structural validation,
/// not merely central-directory decoding: every byte before the end records
/// must be the fixed sequence of local entries and central records, in the
/// layout object order, with no padding, comments or multi-disk fields.
private func parseMacOSReleaseArchive(path: String) throws -> ParsedMacOSArchive {
  let url = URL(fileURLWithPath: path)
  guard regularMacOSArchiveFile(url),
    let attributes = try? FileManager.default.attributesOfItem(atPath: path),
    let sizeNumber = attributes[.size] as? NSNumber
  else { throw MacOSReleaseArchiveError.unreadable(path) }
  let totalBytes = sizeNumber.uint64Value
  guard totalBytes >= UInt64(zipEndStructureBytes),
    let handle = try? FileHandle(forReadingFrom: url)
  else { throw MacOSReleaseArchiveError.malformedArchive("short archive") }
  defer { try? handle.close() }

  let zip64Offset = totalBytes - UInt64(zipEndStructureBytes)
  let endData: Data
  do { endData = try readZipAt(handle, offset: zip64Offset, count: zipEndStructureBytes) }
  catch { throw MacOSReleaseArchiveError.unreadable(path) }
  // The central directory length is inside the end record. Read it once for
  // placement, then validate the complete fixed end structure after parsing.
  var centralOffset: UInt64 = 0
  var centralBytes: UInt64 = 0
  guard endData.count == zipEndStructureBytes else { throw malformedZip("short end records") }
  let endShapeValid = endData.withUnsafeBytes { bytes -> Bool in
    guard zipWord(bytes, at: 0, count: 4) == 0x0606_4b50,
      zipWord(bytes, at: 4, count: 8) == 44
    else { return false }
    centralBytes = zipWord(bytes, at: 40, count: 8)
    centralOffset = zipWord(bytes, at: 48, count: 8)
    return true
  }
  guard endShapeValid else { throw malformedZip("end records") }
  guard let centralEnd = checkedZipOffset(centralOffset, adding: centralBytes),
    centralEnd == zip64Offset
  else { throw malformedZip("central directory placement") }

  var entries: [ZipEntry] = []
  entries.reserveCapacity(macOSTrainReleaseArchiveEntryNames.count)
  var centralCursor = centralOffset
  var expectedLocalOffset: UInt64 = 0
  for name in macOSTrainReleaseArchiveEntryNames {
    let recordBytes = zipCentralHeaderBytes + name.utf8.count + zipCentralExtraBytes
    let record: Data
    do { record = try readZipAt(handle, offset: centralCursor, count: recordBytes) }
    catch { throw MacOSReleaseArchiveError.unreadable(path) }
    guard var entry = parseCentralEntry(
      record, expectedName: name, expectedOffset: expectedLocalOffset)
    else { throw malformedZip("central entry \(name)") }

    let localBytes = zipLocalHeaderBytes + name.utf8.count + zipLocalExtraBytes
    let local: Data
    do { local = try readZipAt(handle, offset: entry.localOffset, count: localBytes) }
    catch { throw MacOSReleaseArchiveError.unreadable(path) }
    guard let dataOffset = validateLocalEntry(local, entry: entry)
    else { throw malformedZip("local entry \(name)") }
    entry.dataOffset = dataOffset
    guard let nextLocal = checkedZipOffset(dataOffset, adding: entry.size),
      let nextCentral = checkedZipOffset(centralCursor, adding: UInt64(recordBytes))
    else { throw malformedZip("overflow") }
    entries.append(entry)
    expectedLocalOffset = nextLocal
    centralCursor = nextCentral
  }
  guard centralCursor == zip64Offset, expectedLocalOffset == centralOffset,
    validateZipEnd(
      endData, centralOffset: centralOffset, centralBytes: centralBytes,
      entries: entries.count, zip64Offset: zip64Offset)
  else { throw malformedZip("canonical layout") }
  return ParsedMacOSArchive(
    entries: entries, centralOffset: centralOffset, centralBytes: centralBytes,
    archiveBytes: totalBytes)
}

private func readMacOSArchiveRecord(
  input: FileHandle, archive: String, offset: UInt64, expected: [UInt8], kind: String,
  hash: inout SHA256
) throws {
  let actual: Data
  do { actual = try readZipAt(input, offset: offset, count: expected.count) }
  catch { throw MacOSReleaseArchiveError.unreadable(archive) }
  guard actual.count == expected.count, actual == Data(expected) else {
    throw MacOSReleaseArchiveError.malformedArchive(kind)
  }
  actual.withUnsafeBytes { hash.update($0) }
}

private func extractMacOSReleaseArchive(
  parsed: ParsedMacOSArchive, archive: String, directory: URL
) throws -> Digest256 {
  do { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
  catch { throw MacOSReleaseArchiveError.unwritable(directory.path) }
  guard let input = FileHandle(forReadingAtPath: archive) else {
    throw MacOSReleaseArchiveError.unreadable(archive)
  }
  defer { try? input.close() }
  var archiveHash = SHA256()
  var position: UInt64 = 0
  for entry in parsed.entries {
    guard entry.localOffset == position else {
      throw MacOSReleaseArchiveError.malformedArchive("canonical layout")
    }
    let localHeader = zipLocalHeader(name: entry.name, size: entry.size, crc: entry.crc)
    try readMacOSArchiveRecord(
      input: input, archive: archive, offset: position, expected: localHeader,
      kind: "local entry bytes \(entry.name)", hash: &archiveHash)
    position = entry.dataOffset

    let outputURL = directory.appendingPathComponent(entry.name, isDirectory: false)
    guard FileManager.default.createFile(atPath: outputURL.path, contents: nil),
      let output = try? FileHandle(forWritingTo: outputURL)
    else { throw MacOSReleaseArchiveError.unwritable(entry.name) }
    var crc = ZipCRC32()
    var remaining = entry.size
    var complete = false
    do {
      try input.seek(toOffset: entry.dataOffset)
      while remaining > 0 {
        let count = min(UInt64(zipCopyChunkBytes), remaining)
        guard let piece = try input.read(upToCount: Int(count)), !piece.isEmpty else {
          throw ZipCopyFailure.read
        }
        piece.withUnsafeBytes { raw in
          crc.update(raw)
          archiveHash.update(raw)
        }
        try output.write(contentsOf: piece)
        remaining -= UInt64(piece.count)
      }
      try output.synchronize()
      try output.close()
      complete = true
    } catch ZipCopyFailure.read {
      try? output.close()
      try? FileManager.default.removeItem(at: outputURL)
      throw MacOSReleaseArchiveError.unreadable(archive)
    } catch {
      try? output.close()
      try? FileManager.default.removeItem(at: outputURL)
      throw MacOSReleaseArchiveError.unwritable(entry.name)
    }
    guard complete, crc.finish() == entry.crc else {
      throw MacOSReleaseArchiveError.entryChecksumMismatch(entry.name)
    }
    guard let nextPosition = checkedZipOffset(position, adding: entry.size) else {
      throw MacOSReleaseArchiveError.malformedArchive("overflow")
    }
    position = nextPosition
  }
  guard position == parsed.centralOffset else {
    throw MacOSReleaseArchiveError.malformedArchive("canonical layout")
  }
  for entry in parsed.entries {
    let record = zipCentralHeader(entry: entry)
    try readMacOSArchiveRecord(
      input: input, archive: archive, offset: position, expected: record,
      kind: "central entry bytes \(entry.name)", hash: &archiveHash)
    position += UInt64(record.count)
  }
  let end = zipEndRecords(
    centralOffset: parsed.centralOffset, centralBytes: parsed.centralBytes,
    entryCount: UInt64(parsed.entries.count), zip64Offset: position)
  try readMacOSArchiveRecord(
    input: input, archive: archive, offset: position, expected: end,
    kind: "end record bytes", hash: &archiveHash)
  position += UInt64(end.count)
  guard position == parsed.archiveBytes else {
    throw MacOSReleaseArchiveError.malformedArchive("canonical layout")
  }
  return archiveHash.finish()
}

/// Stage the canonical macOS transport archive of a complete release layout.
/// The release validates end to end before one archive byte is emitted; every
/// artifact is then digest-checked in the same streaming pass that copies it,
/// so output bytes remain bound to the authenticated inventory.
@discardableResult
public func stageMacOSTrainReleaseArchive(
  release: String, output: String, options: TrainPublicationValidationOptions
) throws -> MacOSReleaseArchiveReport {
  let report = try validateTrainReleaseLayout(release: release, options: options)
  let bytes = try writeMacOSReleaseArchive(
    release: URL(fileURLWithPath: release, isDirectory: true),
    inventory: report.inventory, output: output)
  return MacOSReleaseArchiveReport(release: report, archiveBytes: bytes)
}

/// Transport staging with an already composed authority and recovery
/// authentication boundary, used by tests and automation that compose trust
/// once.
@discardableResult
func stageMacOSTrainReleaseArchive(
  release: String, output: String, authority: TrainPackageAuthority,
  securityFloor: UInt64 = 0, authenticateRecovery: RecoveryBootSetAuthentication
) throws -> MacOSReleaseArchiveReport {
  let report = try validateTrainReleaseLayout(
    release: release, authority: authority, securityFloor: securityFloor,
    authenticateRecovery: authenticateRecovery)
  let bytes = try writeMacOSReleaseArchive(
    release: URL(fileURLWithPath: release, isDirectory: true),
    inventory: report.inventory, output: output)
  return MacOSReleaseArchiveReport(release: report, archiveBytes: bytes)
}

/// Validate a macOS transport archive end to end. The canonical ZIP64
/// structure and every entry CRC are checked while extracting into a private
/// temporary directory, then the extraction is validated exactly as a served
/// release layout. Foreign entries, noncanonical ZIP spellings and truncated
/// or substituted bytes fail before authentication starts.
@discardableResult
public func validateMacOSTrainReleaseArchive(
  path: String, options: TrainPublicationValidationOptions
) throws -> MacOSReleaseArchiveValidationReport {
  let parsed = try parseMacOSReleaseArchive(path: path)
  let extraction = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: extraction) }
  let archiveDigest = try extractMacOSReleaseArchive(
    parsed: parsed, archive: path, directory: extraction)
  let report = try validateTrainReleaseLayout(release: extraction.path, options: options)
  return MacOSReleaseArchiveValidationReport(
    release: report, archiveBytes: parsed.archiveBytes, archiveDigest: archiveDigest)
}

/// Transport validation with an already composed authority and recovery
/// authentication boundary.
@discardableResult
func validateMacOSTrainReleaseArchive(
  path: String, authority: TrainPackageAuthority, securityFloor: UInt64 = 0,
  authenticateRecovery: RecoveryBootSetAuthentication
) throws -> MacOSReleaseArchiveValidationReport {
  let parsed = try parseMacOSReleaseArchive(path: path)
  let extraction = FileManager.default.temporaryDirectory
    .appendingPathComponent(UUID().uuidString, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: extraction) }
  let archiveDigest = try extractMacOSReleaseArchive(
    parsed: parsed, archive: path, directory: extraction)
  let report = try validateTrainReleaseLayout(
    release: extraction.path, authority: authority, securityFloor: securityFloor,
    authenticateRecovery: authenticateRecovery)
  return MacOSReleaseArchiveValidationReport(
    release: report, archiveBytes: parsed.archiveBytes, archiveDigest: archiveDigest)
}

/// Materialize a canonical macOS transport archive as its release layout.
/// The archive is decoded directly into a private sibling of `output`, that
/// exact tree authenticates end to end under installation trust, and only the
/// authenticated tree is synchronized and renamed into place. A malformed,
/// tampered or unauthentic transport therefore leaves no operator-visible
/// release directory behind.
@discardableResult
public func materializeMacOSTrainReleaseArchive(
  path: String, output: String, options: TrainPublicationValidationOptions
) throws -> TrainReleaseLayoutReport {
  let parsed = try parseMacOSReleaseArchive(path: path)
  return try materializeValidatedReleaseTree(
    output: output,
    extract: { _ = try extractMacOSReleaseArchive(parsed: parsed, archive: path, directory: $0) },
    validate: { try validateTrainReleaseLayout(release: $0, options: options) })
}

/// Transport materialization with an already composed authority and recovery
/// authentication boundary.
@discardableResult
func materializeMacOSTrainReleaseArchive(
  path: String, output: String, authority: TrainPackageAuthority,
  securityFloor: UInt64 = 0, authenticateRecovery: RecoveryBootSetAuthentication
) throws -> TrainReleaseLayoutReport {
  let parsed = try parseMacOSReleaseArchive(path: path)
  return try materializeValidatedReleaseTree(
    output: output,
    extract: { _ = try extractMacOSReleaseArchive(parsed: parsed, archive: path, directory: $0) },
    validate: {
      try validateTrainReleaseLayout(
        release: $0, authority: authority, securityFloor: securityFloor,
        authenticateRecovery: authenticateRecovery)
    })
}
