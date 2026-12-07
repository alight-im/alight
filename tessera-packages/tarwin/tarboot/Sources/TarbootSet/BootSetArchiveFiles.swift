import Foundation
#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Bionic)
  import Bionic
#endif
import KCore
import Tarboot

// Streaming production of the same TIRA bytes packBootSetArchive defines.
// Member payloads pass through bounded chunks exactly once for output and
// digesting, so a production boot set's size is not the producer's resident
// memory size. Before replacement the synchronized archive is read back as a
// complete TIRA and every carried member digest is verified.

public struct BootSetFileMember: Sendable {
  public var path: String
  public var file: String

  public init(path: String, file: String) {
    self.path = path
    self.file = file
  }
}

public enum BootSetArchiveFileError: Error, Equatable, Sendable {
  /// The member set or canonical configuration is not packable; the archive
  /// error is the same one the in-memory producer reports.
  case archive(BootSetArchiveError)
  /// A member file is not a readable regular file of the size its metadata
  /// first reported, or could not be read while packing.
  case unreadableMember(file: String, archivePath: String)
  /// The temporary archive could not be written, flushed, validated or moved
  /// into place. No partial archive is left at the requested destination.
  case unwritableArchive(String)
  /// The replacement rename succeeded, but the directory entry could not be
  /// proven durable. The destination may already name the new archive; the
  /// caller must treat the installation as unproven rather than assuming the
  /// old archive remains.
  case undurableArchive(String)
}

private struct InputMember {
  var path: String
  var file: String
  var size: UInt64
  /// Bounded fixed-role bytes captured when their complete-set meaning was
  /// validated. Packing writes this snapshot rather than re-reading a mutable
  /// file and silently installing a configuration different from the one
  /// that passed validation.
  var validatedBytes: [UInt8]?
}

private struct BufferBytes: BootBulkByteSource {
  let bytes: UnsafeRawBufferPointer

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }

  func copyBytes(at offset: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard offset <= UInt64(bytes.count),
      UInt64(output.count) <= UInt64(bytes.count) - offset,
      output.count == 0 || output.baseAddress != nil,
      bytes.count == 0 || bytes.baseAddress != nil
    else { return false }
    if output.count != 0 {
      output.baseAddress!.copyMemory(
        from: bytes.baseAddress!.advanced(by: Int(offset)), byteCount: output.count)
    }
    return true
  }
}

private func inputMember(
  _ member: BootSetFileMember
) throws(BootSetArchiveFileError) -> InputMember {
  let path = Array(member.path.utf8)
  let validPath = path.withUnsafeBytes { validBootArchivePath(BufferBytes(bytes: $0)) }
  guard validPath else { throw .archive(.invalidPath(member.path)) }
  let attributes: [FileAttributeKey: Any]
  do {
    attributes = try FileManager.default.attributesOfItem(atPath: member.file)
  } catch {
    throw .unreadableMember(file: member.file, archivePath: member.path)
  }
  guard let type = attributes[.type] as? FileAttributeType, type == .typeRegular,
    let size = attributes[.size] as? NSNumber
  else { throw .unreadableMember(file: member.file, archivePath: member.path) }
  let bytes = size.uint64Value
  guard bytes > 0 else { throw .archive(.emptyMember(member.path)) }
  return InputMember(path: member.path, file: member.file, size: bytes, validatedBytes: nil)
}

private func inputMembers(
  _ members: [BootSetFileMember]
) throws(BootSetArchiveFileError) -> [InputMember] {
  guard !members.isEmpty else { throw .archive(.noMembers) }
  var inputs: [InputMember] = []
  inputs.reserveCapacity(members.count)
  for member in members { inputs.append(try inputMember(member)) }
  inputs.sort { $0.path.utf8.lexicographicallyPrecedes($1.path.utf8) }
  for index in inputs.indices.dropFirst() where inputs[index].path == inputs[index - 1].path {
    throw .archive(.duplicatePath(inputs[index].path))
  }
  guard UInt64(inputs.count) <= UInt64(UInt32.max) else { throw .archive(.archiveTooLarge) }
  return inputs
}

private func readSmallMember(
  _ input: InputMember, maximumBytes: UInt64
) throws(BootSetArchiveFileError) -> [UInt8] {
  guard input.size <= maximumBytes, input.size <= UInt64(Int.max) else {
    throw .archive(.invalidConfiguration)
  }
  let data: Data
  do {
    data = try Data(contentsOf: URL(fileURLWithPath: input.file), options: .mappedIfSafe)
  } catch {
    throw .unreadableMember(file: input.file, archivePath: input.path)
  }
  guard UInt64(data.count) == input.size else {
    throw .unreadableMember(file: input.file, archivePath: input.path)
  }
  return [UInt8](data)
}

private func validateCompleteInputs(
  _ inputs: inout [InputMember], driverNames: [String]
) throws(BootSetArchiveFileError) {
  guard validDriverPolicy(driverNames) else { throw .archive(.missingMember("drivers")) }
  func memberIndex(_ path: String) -> Int? {
    inputs.firstIndex { $0.path == path }
  }
  for path in ["kernel", "boot.json", "tessera.init", "devicekit.manager", "LibTessera"] {
    guard memberIndex(path) != nil else { throw .archive(.missingMember(path)) }
  }
  guard let rootIndex = memberIndex("system.trfs.root") else {
    throw .archive(.missingMember("system.trfs.root"))
  }
  guard inputs[rootIndex].size == 32 else { throw .archive(.malformedMember("system.trfs.root")) }
  let rootBytes = try readSmallMember(inputs[rootIndex], maximumBytes: 32)
  guard rootBytes.contains(where: { $0 != 0 }) else {
    throw .archive(.malformedMember("system.trfs.root"))
  }
  inputs[rootIndex].validatedBytes = rootBytes
  for driver in driverNames {
    guard memberIndex(driver) != nil else { throw .archive(.missingMember(driver)) }
  }
  guard let configurationIndex = memberIndex("boot.json"), inputs[configurationIndex].size <= 4096
  else { throw .archive(.invalidConfiguration) }
  let configurationBytes = try readSmallMember(inputs[configurationIndex], maximumBytes: 4096)
  let validConfiguration = configurationBytes.withUnsafeBytes {
    guard let parsed = parseBootConfiguration(
      $0, allowedKernelOptions: bootCommandOptionAssignmentMask,
      flagBit: constructionFlagBit)
    else { return false }
    return validBootCommandOptionSecurityRelation(
      flags: parsed.flags, kernelOptions: parsed.kernelOptions)
  }
  guard validConfiguration else { throw .archive(.invalidConfiguration) }
  inputs[configurationIndex].validatedBytes = configurationBytes
  let overlayCount = inputs.reduce(0) { $0 + (pathHasPrefix($1.path, "dtoverlays/") ? 1 : 0) }
  guard overlayCount <= 16 else { throw .archive(.tooManyDeviceTreeOverlays) }
}

private func writeBytes(
  _ bytes: [UInt8], to output: FileHandle, archivePath: String
) throws(BootSetArchiveFileError) {
  do {
    try output.write(contentsOf: bytes)
  } catch {
    throw .unwritableArchive(archivePath)
  }
}

private func copyMember(
  _ input: InputMember, to output: FileHandle, archivePath: String
) throws(BootSetArchiveFileError) -> InlineArray<32, UInt8> {
  if let snapshot = input.validatedBytes {
    guard UInt64(snapshot.count) == input.size else {
      throw .unreadableMember(file: input.file, archivePath: input.path)
    }
    try writeBytes(snapshot, to: output, archivePath: archivePath)
    var stream = BootBlake3Stream()
    let accepted = snapshot.withUnsafeBytes { stream.append($0) }
    guard accepted, let digest = stream.finish() else {
      throw .unreadableMember(file: input.file, archivePath: input.path)
    }
    return digest
  }
  let handle: FileHandle
  do {
    handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: input.file))
  } catch {
    throw .unreadableMember(file: input.file, archivePath: input.path)
  }
  defer { handle.closeFile() }

  var stream = BootBlake3Stream()
  var remaining = input.size
  while remaining > 0 {
    let amount = Int(min(UInt64(1 << 20), remaining))
    let data: Data?
    do {
      data = try handle.read(upToCount: amount)
    } catch {
      throw .unreadableMember(file: input.file, archivePath: input.path)
    }
    guard let data, !data.isEmpty else {
      throw .unreadableMember(file: input.file, archivePath: input.path)
    }
    do {
      try output.write(contentsOf: data)
    } catch {
      throw .unwritableArchive(archivePath)
    }
    let accepted = data.withUnsafeBytes { stream.append($0) }
    guard accepted else {
      throw .unreadableMember(file: input.file, archivePath: input.path)
    }
    remaining -= UInt64(data.count)
  }
  let extra: Data?
  do {
    extra = try handle.read(upToCount: 1)
  } catch {
    throw .unreadableMember(file: input.file, archivePath: input.path)
  }
  guard extra?.isEmpty != false else {
    throw .unreadableMember(file: input.file, archivePath: input.path)
  }
  guard let digest = stream.finish() else {
    throw .unreadableMember(file: input.file, archivePath: input.path)
  }
  return digest
}

private final class RandomAccessFileBytes: BootBulkByteSource {
  private let handle: FileHandle
  private let size: UInt64
  private var cacheBase: UInt64 = UInt64.max
  private var cache = Data()
  fileprivate var failed = false

  init?(path: String, size: UInt64) {
    guard let handle = try? FileHandle(forReadingFrom: URL(fileURLWithPath: path)) else {
      return nil
    }
    self.handle = handle
    self.size = size
  }

  deinit { handle.closeFile() }

  func byteCount() -> UInt64 { size }

  func byteAt(_ offset: UInt64) -> UInt8 {
    guard offset < size else { return 0 }
    let base = offset - offset % 4096
    if cacheBase != base {
      let count = Int(min(UInt64(4096), size - base))
      do {
        try handle.seek(toOffset: base)
        guard let data = try handle.read(upToCount: count), data.count == count else {
          failed = true
          return 0
        }
        cache = data
        cacheBase = base
      } catch {
        failed = true
        return 0
      }
    }
    return cache[Int(offset - base)]
  }

  /// Read exactly `output.count` bytes at a random file offset. POSIX reads
  /// may legitimately return short extents, so exactness is established by
  /// continuing bounded reads until the destination is full; EOF, an error
  /// or an oversized result is failure rather than padded input.
  func copyBytes(at offset: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
    guard offset <= size, UInt64(output.count) <= size - offset,
      output.count == 0 || output.baseAddress != nil
    else {
      failed = true
      return false
    }
    guard output.count != 0 else { return true }
    do {
      try handle.seek(toOffset: offset)
      var written = 0
      while written < output.count {
        let data = try handle.read(upToCount: output.count - written)
        guard let data, !data.isEmpty, data.count <= output.count - written else {
          failed = true
          return false
        }
        data.withUnsafeBytes { bytes in
          output.baseAddress!.advanced(by: written).copyMemory(
            from: bytes.baseAddress!, byteCount: data.count)
        }
        written += data.count
      }
      return true
    } catch {
      failed = true
      return false
    }
  }
}

/// Prove the synchronized temporary archive can be read back as one complete
/// TIRA and that every member payload still matches the digest written in its
/// directory. Structural validity alone is not enough publication evidence:
/// a short write, media corruption or short read must be discovered before
/// the atomic rename, not after a later boot depends on the artifact.
private func writtenArchiveReadable(path: String, bytes: UInt64) -> Bool {
  guard let source = RandomAccessFileBytes(path: path, size: bytes) else { return false }
  var scratch = BootBlake3Scratch()
  return bootArchiveMemberDigestsMatchBulk(source, scratch: &scratch) && !source.failed
}

#if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Bionic)
  /// Persist the directory entry installed by `rename`. File data was already
  /// synchronized before this point; without the directory synchronization a
  /// power cut can still roll the name back to the old archive or to no
  /// archive even though the new bytes are on disk.
  private func synchronizeArchiveDirectory(of destination: String) -> Bool {
    let parent = URL(fileURLWithPath: destination).deletingLastPathComponent().path
    return parent.withCString { path in
      let descriptor = open(path, O_RDONLY)
      guard descriptor >= 0 else { return false }
      defer { close(descriptor) }
      return fsync(descriptor) == 0
    }
  }
#endif

private func installArchive(
  temporary: String, destination: String
) throws(BootSetArchiveFileError) {
  #if canImport(Darwin) || canImport(Glibc) || canImport(Musl) || canImport(Bionic)
    // POSIX rename is the atomic replacement primitive this artifact needs:
    // readers at the destination see either the whole old archive or the
    // whole new archive, never a partially copied destination. Keeping the
    // temporary in the same directory (as writeArchive does) makes the rename
    // one filesystem operation rather than a copy.
    let renamed = temporary.withCString { temporaryPath in
      destination.withCString { destinationPath in
        rename(temporaryPath, destinationPath)
      }
    }
    guard renamed == 0 else { throw .unwritableArchive(destination) }
    guard synchronizeArchiveDirectory(of: destination)
    else { throw .undurableArchive(destination) }
  #else
    let manager = FileManager.default
    let temporaryURL = URL(fileURLWithPath: temporary)
    let destinationURL = URL(fileURLWithPath: destination)
    do {
      if manager.fileExists(atPath: destination) {
        _ = try manager.replaceItemAt(destinationURL, withItemAt: temporaryURL)
      } else {
        try manager.moveItem(at: temporaryURL, to: destinationURL)
      }
    } catch {
      throw .unwritableArchive(destination)
    }
  #endif
}

private func writeArchive(
  inputs: [InputMember], destination: String
) throws(BootSetArchiveFileError) -> UInt64 {
  var directoryOffset = UInt64(24)
  var directoryBytes: UInt64 = 0
  for input in inputs {
    guard input.size <= UInt64.max - directoryOffset else { throw .archive(.archiveTooLarge) }
    directoryOffset += input.size
    let pathBytes = UInt64(input.path.utf8.count)
    let entryBytes = UInt64(archiveVarint(pathBytes).count) + pathBytes + 57
    guard entryBytes <= UInt64.max - directoryBytes else { throw .archive(.archiveTooLarge) }
    directoryBytes += entryBytes
  }
  guard directoryBytes <= UInt64.max - directoryOffset else { throw .archive(.archiveTooLarge) }
  let archiveBytes = directoryOffset + directoryBytes

  let temporary = destination + ".tmp." + UUID().uuidString
  var installed = false
  defer {
    if !installed { try? FileManager.default.removeItem(atPath: temporary) }
  }
  guard FileManager.default.createFile(atPath: temporary, contents: nil) else {
    throw .unwritableArchive(destination)
  }
  let output: FileHandle
  do {
    output = try FileHandle(forWritingTo: URL(fileURLWithPath: temporary))
  } catch {
    throw .unwritableArchive(destination)
  }

  var header = Array("TIRA".utf8) + archiveLittleEndian(1, 4)
  header += archiveLittleEndian(UInt64(inputs.count), 8)
  header += archiveLittleEndian(directoryOffset, 8)
  try writeBytes(header, to: output, archivePath: destination)

  var directory: [UInt8] = []
  var offset = UInt64(24)
  for input in inputs {
    let digest = try copyMember(input, to: output, archivePath: destination)
    let path = Array(input.path.utf8)
    directory += archiveVarint(UInt64(path.count))
    directory += path
    directory += archiveLittleEndian(offset, 8)
    directory += archiveLittleEndian(input.size, 8)
    directory += archiveLittleEndian(input.size, 8) + [0]
    for index in 0..<32 { directory.append(digest[index]) }
    offset += input.size
  }
  try writeBytes(directory, to: output, archivePath: destination)
  do {
    try output.synchronize()
  } catch {
    throw .unwritableArchive(destination)
  }
  output.closeFile()
  guard writtenArchiveReadable(path: temporary, bytes: archiveBytes)
  else { throw .unwritableArchive(destination) }
  try installArchive(temporary: temporary, destination: destination)
  installed = true
  return archiveBytes
}

/// Pack member files into one archive at `destination`, streaming every
/// payload through bounded memory. The resulting bytes and ordering are the
/// same canonical archive `packBootSetArchive` returns for equal contents.
/// Before publication the synchronized temporary file is read back as a
/// complete TIRA and every member digest is verified through bounded bulk
/// reads, so write or readback damage cannot be renamed into the destination.
/// On POSIX, replacement is one atomic rename followed by synchronization of
/// the containing directory. A failed pack never installs a partial
/// destination; `undurableArchive` is the exact outcome in which the atomic
/// replacement itself succeeded but durability of that name is unproven.
@discardableResult
public func packBootSetArchiveFiles(
  _ members: [BootSetFileMember], to destination: String
) throws(BootSetArchiveFileError) -> UInt64 {
  let inputs = try inputMembers(members)
  return try writeArchive(inputs: inputs, destination: destination)
}

/// Streaming file-backed form of `packCompleteBootSetArchive`. Fixed small
/// members are read only for their bounded validation; kernel, driver,
/// overlay and other payload bytes are never materialized as one archive or
/// member-sized copy.
@discardableResult
public func packCompleteBootSetArchiveFiles(
  _ members: [BootSetFileMember], driverNames: [String], to destination: String
) throws(BootSetArchiveFileError) -> UInt64 {
  var inputs = try inputMembers(members)
  try validateCompleteInputs(&inputs, driverNames: driverNames)
  return try writeArchive(inputs: inputs, destination: destination)
}
