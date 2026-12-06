import KCore
import Tarboot

// The producer of the boot-set archive tarboot reads (Tarwin §6.3; decision
// BO-048): members stored uncompressed in bytewise path order, then the
// directory with each member's extent and BLAKE3-256 digest. The archive is
// signed afterwards, as a whole, by the release signer.

public struct BootSetMember: Sendable {
  public var path: String
  public var bytes: [UInt8]
  public init(path: String, bytes: [UInt8]) {
    self.path = path
    self.bytes = bytes
  }
}

public enum BootSetArchiveError: Error, Equatable, Sendable {
  case noMembers
  case emptyMember(String)
  /// A path the archive reader does not accept; the path named is the one
  /// found at fault, or the first member when the reader refused the whole.
  case invalidPath(String)
  case duplicatePath(String)
  /// A complete boot set lacks the fixed-role or policy-selected member.
  case missingMember(String)
  /// A member exists but cannot carry the role the boot reader requires.
  case malformedMember(String)
  /// `boot.json` is not a canonical configuration of this train.
  case invalidConfiguration
  /// More than the bounded inventory's sixteen overlay positions are present.
  case tooManyDeviceTreeOverlays
  /// The archive extent or member count cannot be represented by TIRA.
  case archiveTooLarge
}

private struct Bytes: ByteSource {
  let bytes: UnsafeRawBufferPointer
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

func archiveLittleEndian(_ value: UInt64, _ count: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: value >> UInt64(8 * $0)) }
}

func archiveVarint(_ value: UInt64) -> [UInt8] {
  var remaining = value
  var out: [UInt8] = []
  repeat {
    var byte = UInt8(remaining & 0x7f)
    remaining >>= 7
    if remaining != 0 { byte |= 0x80 }
    out.append(byte)
  } while remaining != 0
  return out
}

/// Pack `members` into one archive. The result depends only on the set of
/// members, not on the order they are given in.
public func packBootSetArchive(_ members: [BootSetMember]) throws(BootSetArchiveError) -> [UInt8] {
  guard !members.isEmpty else { throw .noMembers }
  let ordered = members.sorted {
    $0.path.utf8.lexicographicallyPrecedes($1.path.utf8)
  }
  for (index, member) in ordered.enumerated() {
    let path = Array(member.path.utf8)
    guard !path.isEmpty, !path.contains(0), path.first != 0x2f, path.last != 0x2f
    else { throw .invalidPath(member.path) }
    guard !member.bytes.isEmpty else { throw .emptyMember(member.path) }
    if index > 0, ordered[index - 1].path == member.path { throw .duplicatePath(member.path) }
  }
  var total = 24
  for member in ordered { total += member.bytes.count }
  var out: [UInt8] = []
  out.reserveCapacity(total + ordered.count * 192)
  out += Array("TIRA".utf8) + archiveLittleEndian(1, 4)
    + archiveLittleEndian(UInt64(ordered.count), 8)
  out += archiveLittleEndian(UInt64(total), 8)
  var directory: [UInt8] = []
  var scratch = BootBlake3Scratch()
  for member in ordered {
    let offset = out.count
    out += member.bytes
    let digest = member.bytes.withUnsafeBytes {
      bootBlake3(Bytes(bytes: $0), offset: 0, length: UInt64($0.count), scratch: &scratch)
    }
    // The extent is the member itself, so the digest always exists.
    guard let digest else { throw .emptyMember(member.path) }
    let path = Array(member.path.utf8)
    directory += archiveVarint(UInt64(path.count))
    directory += path
    directory += archiveLittleEndian(UInt64(offset), 8) + archiveLittleEndian(UInt64(member.bytes.count), 8)
    directory += archiveLittleEndian(UInt64(member.bytes.count), 8) + [0]
    for index in 0..<32 { directory.append(digest[index]) }
  }
  out += directory
  // The reader is the judge of what an archive is: one lookup scans all of it.
  let first = Array(ordered[0].path.utf8)
  let readable = out.withUnsafeBytes { archive in
    first.withUnsafeBytes { name in
      let member = findBootMember(Bytes(bytes: archive), name: Bytes(bytes: name))
      return member.validArchive && member.found
    }
  }
  guard readable else { throw .invalidPath(ordered[0].path) }
  return out
}

func constructionFlagBit(_ name: UnsafeRawBufferPointer) -> UInt8? {
  let debug: StaticString = "debug"
  guard name.count == debug.utf8CodeUnitCount else { return nil }
  for index in 0..<name.count where name[index] != debug.utf8Start[index] { return nil }
  return 0
}

func pathHasPrefix(_ path: String, _ prefix: StaticString) -> Bool {
  let bytes = Array(path.utf8)
  guard bytes.count > prefix.utf8CodeUnitCount else { return false }
  for index in 0..<prefix.utf8CodeUnitCount where bytes[index] != prefix.utf8Start[index] {
    return false
  }
  return true
}

private func fixedBootSetRole(_ path: String) -> Bool {
  ["kernel", "boot.json", "tessera.init", "devicekit.manager", "LibTessera", "system.trfs.root"]
    .contains(path)
}

func validDriverPolicy(_ driverNames: [String]) -> Bool {
  guard !driverNames.isEmpty, driverNames.count <= 16 else { return false }
  var names: [[UInt8]] = []
  for name in driverNames {
    let bytes = Array(name.utf8)
    guard !bytes.isEmpty, bytes.count <= 256, !fixedBootSetRole(name),
      !pathHasPrefix(name, "dtoverlays/"), !names.contains(bytes)
    else { return false }
    names.append(bytes)
  }
  return true
}

/// Pack one complete boot set whose inventory and configuration are already
/// shaped for tarboot's admission reader.
///
/// `driverNames` is the installation policy in load order: one to sixteen
/// distinct archive paths naming the boot-device drivers this set carries.
/// The packer proves the six fixed members, a nonzero 32-byte system-image
/// root hash, every policy-selected driver, the bounded overlay inventory and
/// a canonical `boot.json` whose flags and options are inside this train's
/// assignments and whose debug-only options are consistent with the debug
/// flag before writing archive bytes. Signature-class policy is still
/// enforced by tarboot when the detached signature is verified; packing uses
/// the train-wide maxima here because the signer is chosen after packing.
/// Unknown additional members remain permitted signed payload.
public func packCompleteBootSetArchive(
  _ members: [BootSetMember], driverNames: [String]
) throws(BootSetArchiveError) -> [UInt8] {
  guard validDriverPolicy(driverNames) else { throw .missingMember("drivers") }
  func member(_ path: String) -> BootSetMember? {
    members.first { $0.path == path }
  }
  for path in ["kernel", "boot.json", "tessera.init", "devicekit.manager", "LibTessera"] {
    guard member(path) != nil else { throw .missingMember(path) }
  }
  guard let root = member("system.trfs.root") else { throw .missingMember("system.trfs.root") }
  guard root.bytes.count == 32, root.bytes.contains(where: { $0 != 0 })
  else { throw .malformedMember("system.trfs.root") }
  for driver in driverNames {
    guard member(driver) != nil else { throw .missingMember(driver) }
  }
  guard let configuration = member("boot.json"), configuration.bytes.count <= 4096,
    configuration.bytes.withUnsafeBytes({
      guard let parsed = parseBootConfiguration(
        $0, allowedKernelOptions: bootCommandOptionAssignmentMask,
        flagBit: constructionFlagBit)
      else { return false }
      return validBootCommandOptionSecurityRelation(
        flags: parsed.flags, kernelOptions: parsed.kernelOptions)
    })
  else { throw .invalidConfiguration }
  let overlayCount = members.reduce(0) { $0 + (pathHasPrefix($1.path, "dtoverlays/") ? 1 : 0) }
  guard overlayCount <= 16 else { throw .tooManyDeviceTreeOverlays }
  return try packBootSetArchive(members)
}
