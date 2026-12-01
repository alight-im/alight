/// Members whose presence Tarwin §6.3 requires in a boot set. Driver paths are
/// platform policy because the boot device differs between machines; the other
/// spellings are fixed so the signer, packer and loader cannot disagree.
public enum BootSetMemberRole: UInt8, Equatable, Sendable {
  case kernel
  case bootConfiguration
  case initialProcess
  case deviceKitManager
  case library
  case systemRoot
  case bootDriver
}

public enum BootSetInventoryRefusal: Equatable, Sendable {
  case invalidArchive
  case missing(BootSetMemberRole)
  case compressed(BootSetMemberRole)
  case digestMismatch(BootSetMemberRole)
  case empty(BootSetMemberRole)
  case invalidSystemRootHash
  case malformedBootDriverPath
  case duplicateBootDriver
  case tooManyBootDrivers
  case bootDriverNotAccepted
}

/// Ranges are archive-relative payload extents. Successful inspection proves
/// integrity against the archive directory only; the caller still must verify
/// the archive signature, signer chain, image notes, policy and rollback floor
/// before using any member.
public enum BootSetInventory {
  case refused(BootSetInventoryRefusal)
  case complete(
    kernel: Range<Int>, configuration: Range<Int>, initialProcess: Range<Int>,
    deviceKitManager: Range<Int>, library: Range<Int>, systemRoot: Range<Int>)
}

private enum BootSetMemberInspection {
  case intact(Range<Int>)
  case refused(BootSetInventoryRefusal)
}

private func inspectRequired(
  _ archive: UnsafeRawBufferPointer, path: UnsafeRawBufferPointer,
  role: BootSetMemberRole, scratch: inout DigestScratch
) -> BootSetMemberInspection {
  switch inspectRawMember(archive, path: path, scratch: &scratch) {
  case .intact(let range):
    guard !range.isEmpty else { return .refused(.empty(role)) }
    return .intact(range)
  case .invalidArchive: return .refused(.invalidArchive)
  case .notFound: return .refused(.missing(role))
  case .compressed: return .refused(.compressed(role))
  case .digestMismatch: return .refused(.digestMismatch(role))
  }
}

private func fixedPath(_ path: StaticString) -> UnsafeRawBufferPointer {
  UnsafeRawBufferPointer(start: path.utf8Start, count: path.utf8CodeUnitCount)
}

private func sameBytes(_ a: UnsafeRawBufferPointer, _ b: UnsafeRawBufferPointer) -> Bool {
  guard a.count == b.count else { return false }
  for i in 0..<a.count where a[i] != b[i] { return false }
  return true
}

private func validUTF8(_ bytes: UnsafeRawBufferPointer) -> Bool {
  var at = 0
  while at < bytes.count {
    let first = bytes[at]
    if first < 128 {
      at += 1
      continue
    }
    if first < 194 || first > 244 { return false }
    var count = 2
    if first >= 240 { count = 4 } else if first >= 224 { count = 3 }
    if count > bytes.count - at { return false }
    let second = bytes[at + 1]
    if (first == 224 && second < 160) || (first == 237 && second >= 160)
      || (first == 240 && second < 144) || (first == 244 && second >= 144)
    {
      return false
    }
    for i in 1..<count where (bytes[at + i] & 192) != 128 { return false }
    at += count
  }
  return true
}

private func plausibleDriverPath(_ path: UnsafeRawBufferPointer) -> Bool {
  guard !path.isEmpty, path.count <= 256, validUTF8(path) else { return false }
  var componentStart = 0
  for i in 0...path.count {
    if i != path.count && path[i] != 47 { continue }
    let count = i - componentStart
    guard count != 0 else { return false }
    if path[componentStart] == 46 {
      if count == 1 { return false }
      if count == 2 && path[componentStart + 1] == 46 { return false }
    }
    componentStart = i + 1
  }
  for byte in path where byte == 0 || byte == 92 { return false }
  return true
}

/// Inspect the complete required inventory of one immutable boot-set archive.
///
/// `bootDriverPath` is platform installation policy, not data read from the
/// archive. Index zero onward name the boot-device storage drivers in load
/// order and the first nil ends the list. At least one and at most sixteen
/// drivers are required; sixteen is the bounded no-allocation inventory limit.
/// Each driver is uncompressed, digest-checked, non-empty and distinct. For a
/// validated driver `acceptBootDriver` receives its index and payload extent;
/// returning false refuses the inventory before any member is used.
///
/// Device-tree overlays are optional platform members and are therefore not
/// required here. `system.trfs.root` must be a nonzero raw 32-byte TRFS root
/// hash. Additional members may exist for platform use, but they never satisfy
/// or replace a required role.
public func inspectBootSetInventory(
  _ archive: UnsafeRawBufferPointer,
  scratch: inout DigestScratch,
  bootDriverPath: (UInt32) -> UnsafeRawBufferPointer?,
  acceptBootDriver: (UInt32, Range<Int>) -> Bool
) -> BootSetInventory {
  func required(
    _ path: StaticString, _ role: BootSetMemberRole
  ) -> BootSetMemberInspection {
    inspectRequired(archive, path: fixedPath(path), role: role, scratch: &scratch)
  }

  let kernel: Range<Int>
  switch required("kernel", .kernel) {
  case .intact(let range): kernel = range
  case .refused(let why): return .refused(why)
  }

  let configuration: Range<Int>
  switch required("boot.json", .bootConfiguration) {
  case .intact(let range): configuration = range
  case .refused(let why): return .refused(why)
  }

  let initialProcess: Range<Int>
  switch required("tessera.init", .initialProcess) {
  case .intact(let range): initialProcess = range
  case .refused(let why): return .refused(why)
  }

  let deviceKitManager: Range<Int>
  switch required("devicekit.manager", .deviceKitManager) {
  case .intact(let range): deviceKitManager = range
  case .refused(let why): return .refused(why)
  }

  let library: Range<Int>
  switch required("LibTessera", .library) {
  case .intact(let range): library = range
  case .refused(let why): return .refused(why)
  }

  let systemRoot: Range<Int>
  switch required("system.trfs.root", .systemRoot) {
  case .intact(let range): systemRoot = range
  case .refused(let why): return .refused(why)
  }
  guard systemRoot.count == 32 else { return .refused(.invalidSystemRootHash) }
  var nonzeroRoot = false
  for byte in archive[systemRoot] where byte != 0 { nonzeroRoot = true }
  guard nonzeroRoot else { return .refused(.invalidSystemRootHash) }

  var index: UInt32 = 0
  var drivers = 0
  while index < 16 {
    guard let path = bootDriverPath(index) else { break }
    guard plausibleDriverPath(path) else { return .refused(.malformedBootDriverPath) }
    var prior: UInt32 = 0
    while prior < index {
      guard let old = bootDriverPath(prior), !sameBytes(path, old) else {
        return .refused(.duplicateBootDriver)
      }
      prior += 1
    }
    switch inspectRequired(archive, path: path, role: .bootDriver, scratch: &scratch) {
    case .intact(let range):
      guard acceptBootDriver(index, range) else { return .refused(.bootDriverNotAccepted) }
      drivers += 1
    case .refused(let why): return .refused(why)
    }
    index += 1
  }
  if drivers == 0 { return .refused(.missing(.bootDriver)) }
  if index == 16, bootDriverPath(16) != nil { return .refused(.tooManyBootDrivers) }

  return .complete(
    kernel: kernel, configuration: configuration, initialProcess: initialProcess,
    deviceKitManager: deviceKitManager, library: library, systemRoot: systemRoot)
}
