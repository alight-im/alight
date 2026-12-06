import KCore
import Tarboot
import Testing

struct InventoryMember {
  var path: String
  var payload: [UInt8]
  var compressed: Bool = false
}

private func putInventory32(_ value: UInt32, at offset: Int, into bytes: inout [UInt8]) {
  for i in 0..<4 { bytes[offset + i] = UInt8((value >> (8 * i)) & 255) }
}

private func putInventory64(_ value: UInt64, at offset: Int, into bytes: inout [UInt8]) {
  for i in 0..<8 { bytes[offset + i] = UInt8((value >> (8 * i)) & 255) }
}

func inventoryDigest(_ bytes: [UInt8]) -> [UInt8] {
  // Test-only checksum for the injected cryptographic boundary. Production
  // compositions supply constant-time BLAKE3-256; these tests check exact
  // inventory composition and ordering.
  var digest = Array(repeating: UInt8(0), count: 32)
  var sum = UInt8(0)
  for byte in bytes { sum ^= byte }
  digest[0] = sum
  return digest
}

private func appendULEB(_ value: Int, to bytes: inout [UInt8]) {
  var remaining = value
  while true {
    let byte = UInt8(remaining & 127)
    remaining >>= 7
    if remaining == 0 {
      bytes.append(byte)
      return
    }
    bytes.append(byte | 128)
  }
}

func inventoryArchive(
  extraMembers: [InventoryMember] = [], omit: Set<String> = [], slot: String = "A",
  securityVersion: Int = 7
) -> ArchiveBytes {
  let configuration = Array(
    "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":\(securityVersion),\"slot\":\"\(slot)\"}".utf8)
  var members = [
    InventoryMember(path: "kernel", payload: [1, 2, 3, 4]),
    InventoryMember(path: "boot.json", payload: configuration),
    InventoryMember(path: "tessera.init", payload: [5, 6, 7]),
    InventoryMember(path: "devicekit.manager", payload: [8, 9]),
    InventoryMember(path: "LibTessera", payload: [10, 11]),
    InventoryMember(path: "system.trfs.root", payload: [1] + Array(repeating: 0, count: 31)),
  ]
  for replacement in extraMembers {
    members.removeAll { $0.path == replacement.path }
    members.append(replacement)
  }
  members.removeAll { omit.contains($0.path) }
  members.sort { a, b in
    let aa = Array(a.path.utf8)
    let bb = Array(b.path.utf8)
    return aa.lexicographicallyPrecedes(bb)
  }

  var bytes = Array(repeating: UInt8(0), count: 24)
  bytes[0] = 84
  bytes[1] = 73
  bytes[2] = 82
  bytes[3] = 65
  bytes[4] = 1
  var offsets: [Int] = []
  for member in members {
    offsets.append(bytes.count)
    bytes.append(contentsOf: member.payload)
  }
  let table = bytes.count
  putInventory32(UInt32(members.count), at: 8, into: &bytes)
  putInventory64(UInt64(table), at: 16, into: &bytes)
  for (index, member) in members.enumerated() {
    appendULEB(member.path.utf8.count, to: &bytes)
    bytes.append(contentsOf: member.path.utf8)
    var record = Array(repeating: UInt8(0), count: 57)
    putInventory64(UInt64(offsets[index]), at: 0, into: &record)
    putInventory64(UInt64(member.payload.count), at: 8, into: &record)
    putInventory64(UInt64(member.payload.count), at: 16, into: &record)
    record[24] = member.compressed ? 1 : 0
    record.replaceSubrange(25..<57, with: inventoryDigest(member.payload))
    bytes.append(contentsOf: record)
  }
  return ArchiveBytes(data: bytes, size: UInt64(bytes.count))
}

func inventoryMemberDigest<S: ByteSource>(
  _ archive: S, offset: UInt64, size: UInt64, expected: UnsafeRawBufferPointer
) -> Bool {
  guard expected.count == 32 else { return false }
  var sum = UInt8(0)
  for i in 0..<size { sum ^= archive.byteAt(offset + i) }
  if expected[0] != sum { return false }
  for i in 1..<32 where expected[i] != 0 { return false }
  return true
}

func inventoryFlagBit(_ bytes: UnsafeRawBufferPointer) -> UInt8? { nil }

private func authenticateInventory<S: ByteSource>(
  _ archive: S,
  driverA: inout [UInt8],
  driverB: inout [UInt8],
  digestCount: inout Int,
  signatureValid: Bool = true,
  allowedKernelOptions: UInt64 = 0
) -> BootSetAuthentication {
  return driverA.withUnsafeBytes { first in
    return driverB.withUnsafeBytes { second in
      let names = [first, second]
      return names.withUnsafeBufferPointer { drivers in
        var scratch = Array(repeating: UInt8(0), count: 4096)
        return scratch.withUnsafeMutableBytes { scratchBytes in
          authenticateBootSet(
            archive: archive,
            driverNames: drivers,
            scratch: scratchBytes,
            allowedKernelOptions: { allowedKernelOptions },
            flagBit: inventoryFlagBit,
            archiveSignature: { source in
              signatureValid && source.byteCount() == archive.byteCount()
            },
            memberDigest: { source, offset, size, expected in
              digestCount += 1
              return inventoryMemberDigest(source, offset: offset, size: size, expected: expected)
            })
        }
      }
    }
  }
}

func validInventoryDrivers() -> (nvme: [UInt8], ufs: [UInt8], members: [InventoryMember]) {
  (
    Array("drivers/nvme".utf8), Array("drivers/ufs".utf8),
    [InventoryMember(path: "drivers/nvme", payload: [21, 22]),
     InventoryMember(path: "drivers/ufs", payload: [23, 24, 25])]
  )
}

@Test func bootSetInventoryAuthenticatesEveryRequiredRoleAndDriver() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  var driverB = fixture.ufs
  let archive = inventoryArchive(extraMembers: fixture.members)
  var digestCount = 0
  let result = authenticateInventory(
    archive, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)

  guard case .authenticated(let bootSet) = result else {
    Issue.record("expected a completely authenticated boot set")
    return
  }
  #expect(bootSet.configuration == BootConfiguration(slot: 0, flags: 0, kernelOptions: 0, securityVersion: 7))
  #expect(digestCount == 8)
  #expect(bootSet.inventory.kernel.size == 4 && bootSet.inventory.kernel.validArchive)
  #expect(bootSet.inventory.configuration.size > 0)
  #expect(bootSet.inventory.initProcess.size == 3)
  #expect(bootSet.inventory.deviceKitManager.size == 2)
  #expect(bootSet.inventory.libTessera.size == 2)
  #expect(bootSet.inventory.systemImageRoot.size == 32)
  #expect(bootSet.inventory.systemImageRootHash[0] == 1)
  #expect(bootSet.inventory.driverCount == 2)
  #expect(bootSet.inventory.bootDriver(0)?.size == 2)
  #expect(bootSet.inventory.bootDriver(1)?.size == 3)
  #expect(bootSet.inventory.bootDriver(2) == nil)
}

@Test func bootSetInventoryRefusesDebugOnlyOptionsOnANonDebugImageExactly() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  var driverB = fixture.ufs
  let configuration = Array(
    "{\"flags\":[],\"kernelOptions\":[2],\"securityVersion\":7,\"slot\":\"A\"}".utf8)
  let archive = inventoryArchive(
    extraMembers: fixture.members + [InventoryMember(path: "boot.json", payload: configuration)])
  var digestCount = 0
  let result = authenticateInventory(
    archive, driverA: &driverA, driverB: &driverB, digestCount: &digestCount,
    allowedKernelOptions: 4)
  guard case .refused(let refusal) = result else {
    Issue.record("expected debug-only kernel-option refusal")
    return
  }
  #expect(refusal == .debugOnlyKernelOptionsOnNonDebugImage)
  #expect(digestCount == 8)
}

@Test func bootSetInventoryRefusesMissingRequiredMembersBeforeDigests() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  var driverB = fixture.ufs
  let archive = inventoryArchive(extraMembers: fixture.members, omit: ["tessera.init"])
  var digestCount = 0
  let result = authenticateInventory(
    archive, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)
  guard case .refused(let refusal) = result else {
    Issue.record("expected missing init refusal")
    return
  }
  #expect(refusal == .missing(.initProcess))
  #expect(digestCount == 0)
}

@Test func bootSetInventoryRefusesCompressedDriversAndTamperedDigestsByRole() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  var driverB = fixture.ufs
  var compressedDrivers = fixture.members
  compressedDrivers[0].compressed = true
  let compressed = inventoryArchive(extraMembers: compressedDrivers)
  var digestCount = 0
  let compressedResult = authenticateInventory(
    compressed, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)
  guard case .refused(let compressedRefusal) = compressedResult else {
    Issue.record("expected compressed driver refusal")
    return
  }
  #expect(compressedRefusal == .compressed(.bootDriver(0)))
  #expect(digestCount == 0)

  var tampered = inventoryArchive(extraMembers: fixture.members)
  let kernelName = ArchiveBytes(data: Array("kernel".utf8), size: 6)
  let kernel = findBootMember(tampered, name: kernelName)
  #expect(kernel.found)
  tampered.set(kernel.offset, value: tampered.byteAt(kernel.offset) ^ 1)
  digestCount = 0
  let digestResult = authenticateInventory(
    tampered, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)
  guard case .refused(let digestRefusal) = digestResult else {
    Issue.record("expected kernel digest refusal")
    return
  }
  #expect(digestRefusal == .digestInvalid(.kernel))
  #expect(digestCount == 1)
}

@Test func bootSetInventoryRejectsMalformedDriverPolicy() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  let archive = inventoryArchive(extraMembers: fixture.members)
  var digestCount = 0

  var duplicate = driverA
  let duplicateResult = authenticateInventory(
    archive, driverA: &driverA, driverB: &duplicate, digestCount: &digestCount)
  guard case .refused(let duplicateRefusal) = duplicateResult else {
    Issue.record("expected duplicate policy refusal")
    return
  }
  #expect(duplicateRefusal == .invalidDriverPolicy)

  var roleCollision = Array("kernel".utf8)
  let collisionResult = authenticateInventory(
    archive, driverA: &driverA, driverB: &roleCollision, digestCount: &digestCount)
  guard case .refused(let collisionRefusal) = collisionResult else {
    Issue.record("expected role-collision refusal")
    return
  }
  #expect(collisionRefusal == .invalidDriverPolicy)

  var traversal = Array("drivers/../x".utf8)
  let traversalResult = authenticateInventory(
    archive, driverA: &driverA, driverB: &traversal, digestCount: &digestCount)
  guard case .refused(let traversalRefusal) = traversalResult else {
    Issue.record("expected path refusal")
    return
  }
  #expect(traversalRefusal == .invalidDriverPolicy)
  #expect(digestCount == 0)
}

@Test func bootSetInventoryRejectsZeroOrShortSystemRootAfterAuthentication() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  var driverB = fixture.ufs
  let zeroRoot = InventoryMember(path: "system.trfs.root", payload: Array(repeating: 0, count: 32))
  let members = fixture.members + [zeroRoot]
  let archive = inventoryArchive(extraMembers: members)
  var digestCount = 0
  let result = authenticateInventory(
    archive, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)
  guard case .refused(let refusal) = result else {
    Issue.record("expected zero root refusal")
    return
  }
  #expect(refusal == .malformed(.systemImageRoot))
  #expect(digestCount == 8)
}

@Test func bootSetInventoryRejectsMalformedConfigurationOnlyAfterMemberAuthentication() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  var driverB = fixture.ufs
  var members = fixture.members
  members.append(InventoryMember(
    path: "boot.json",
    payload: Array(#"{"flags":[],"kernelOptions":[],"securityVersion":7,"slot":"A"} "#.utf8)))
  // Replace rather than duplicate the required configuration member.
  let archive = inventoryArchive(extraMembers: members)
  var digestCount = 0
  let result = authenticateInventory(
    archive, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)
  guard case .refused(let refusal) = result else {
    Issue.record("expected malformed configuration refusal")
    return
  }
  #expect(refusal == .malformed(.configuration))
  #expect(digestCount == 8)
}

@Test func bootSetInventoryNeverInterpretsAnUnsignedOrMalformedArchive() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  var driverB = fixture.ufs
  let archive = inventoryArchive(extraMembers: fixture.members)
  var digestCount = 0
  let unsigned = authenticateInventory(
    archive, driverA: &driverA, driverB: &driverB, digestCount: &digestCount,
    signatureValid: false)
  guard case .refused(let unsignedRefusal) = unsigned else {
    Issue.record("expected signature refusal")
    return
  }
  #expect(unsignedRefusal == .archiveSignatureInvalid)
  #expect(digestCount == 0)

  var trailing = archive
  trailing.data.append(0)
  trailing.size = UInt64(trailing.data.count)
  let malformed = authenticateInventory(
    trailing, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)
  guard case .refused(let malformedRefusal) = malformed else {
    Issue.record("expected malformed archive refusal")
    return
  }
  #expect(malformedRefusal == .invalidArchive)
  #expect(digestCount == 0)
}

private final class HeaderCountingArchive: ByteSource {
  let archive: ArchiveBytes
  var firstByteReads = 0

  init(_ archive: ArchiveBytes) { self.archive = archive }

  func byteCount() -> UInt64 { archive.byteCount() }

  func byteAt(_ offset: UInt64) -> UInt8 {
    if offset == 0 { firstByteReads += 1 }
    return archive.byteAt(offset)
  }
}

@Test func bootSetInventoryScansAArchiveWithManyOptionalMembersOnce() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  var driverB = fixture.ufs
  var members = fixture.members
  for index in 0..<64 {
    members.append(InventoryMember(path: "zz-overlay-\(index)", payload: [UInt8(index)]))
  }
  let counting = HeaderCountingArchive(inventoryArchive(extraMembers: members))
  var digestCount = 0
  let result = authenticateInventory(
    counting, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)
  guard case .authenticated = result else {
    Issue.record("expected archive with optional members to authenticate")
    return
  }
  // Header byte zero is read once by the single archive-structure pass. The
  // digest boundary may read member payloads, never the archive header again.
  #expect(counting.firstByteReads == 1)
  #expect(digestCount == 8)
}

@Test func bootSetInventoryAuthenticatesDeviceTreeOverlaysInArchiveOrder() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  var driverB = fixture.ufs
  let members = fixture.members + [
    InventoryMember(path: "dtoverlays/aa-final", payload: [35, 36, 37]),
    InventoryMember(path: "dtoverlays/10-second", payload: [33, 34]),
    InventoryMember(path: "dtoverlays/02-first", payload: [32]),
    InventoryMember(path: "zz-not-an-overlay", payload: [99]),
  ]
  let archive = inventoryArchive(extraMembers: members)
  var digestCount = 0
  let result = authenticateInventory(
    archive, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)

  guard case .authenticated(let bootSet) = result else {
    Issue.record("expected device-tree overlays to authenticate")
    return
  }
  #expect(bootSet.inventory.deviceTreeOverlayCount == 3)
  #expect(bootSet.inventory.deviceTreeOverlay(3) == nil)
  #expect(digestCount == 11)
  archive.data.withUnsafeBytes { bytes in
    func payload(_ index: Int) -> [UInt8] {
      guard let member = bootSet.inventory.deviceTreeOverlay(index),
        let view = authenticatedBootMemberBytes(member, in: bytes)
      else { return [] }
      return Array(view)
    }
    #expect(payload(0) == [32])
    #expect(payload(1) == [33, 34])
    #expect(payload(2) == [35, 36, 37])
  }
}

@Test func bootSetInventoryRejectsMalformedOverlayInventoryBeforeDigests() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  var driverB = fixture.ufs
  var members = fixture.members + [
    InventoryMember(path: "dtoverlays/00-first", payload: [32]),
    InventoryMember(path: "dtoverlays/01-compressed", payload: [33], compressed: true),
  ]
  var archive = inventoryArchive(extraMembers: members)
  var digestCount = 0
  let compressedResult = authenticateInventory(
    archive, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)
  guard case .refused(let compressedRefusal) = compressedResult else {
    Issue.record("expected compressed overlay refusal")
    return
  }
  #expect(compressedRefusal == .compressed(.deviceTreeOverlay(1)))
  #expect(digestCount == 0)

  members.append(InventoryMember(path: "dtoverlays/01-compressed", payload: [33]))
  members.append(InventoryMember(path: "dtoverlays/02-empty", payload: []))
  archive = inventoryArchive(extraMembers: members)
  let emptyResult = authenticateInventory(
    archive, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)
  guard case .refused(let emptyRefusal) = emptyResult else {
    Issue.record("expected empty overlay refusal")
    return
  }
  #expect(emptyRefusal == .malformed(.deviceTreeOverlay(2)))
  #expect(digestCount == 0)
}

@Test func bootSetInventoryRejectsOverlayDigestDamageInApplicationOrder() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  var driverB = fixture.ufs
  let members = fixture.members + [
    InventoryMember(path: "dtoverlays/00-first", payload: [32]),
    InventoryMember(path: "dtoverlays/01-second", payload: [33]),
  ]
  var archive = inventoryArchive(extraMembers: members)
  let overlayName = ArchiveBytes(data: Array("dtoverlays/01-second".utf8), size: 20)
  let overlay = findBootMember(archive, name: overlayName)
  #expect(overlay.found)
  archive.set(overlay.offset, value: archive.byteAt(overlay.offset) ^ 1)
  var digestCount = 0
  let result = authenticateInventory(
    archive, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)
  guard case .refused(let refusal) = result else {
    Issue.record("expected overlay digest refusal")
    return
  }
  #expect(refusal == .digestInvalid(.deviceTreeOverlay(1)))
  #expect(digestCount == 10)
}

@Test func bootSetInventoryRejectsExcessOverlaysAndDriverNamespaceCollision() {
  let fixture = validInventoryDrivers()
  var driverA = fixture.nvme
  var overlayCollision = Array("dtoverlays/not-a-driver".utf8)
  let archive = inventoryArchive(extraMembers: fixture.members)
  var digestCount = 0
  let collision = authenticateInventory(
    archive, driverA: &driverA, driverB: &overlayCollision, digestCount: &digestCount)
  guard case .refused(let collisionRefusal) = collision else {
    Issue.record("expected overlay namespace collision refusal")
    return
  }
  #expect(collisionRefusal == .invalidDriverPolicy)

  var members = fixture.members
  for index in 0..<17 {
    let name = "dtoverlays/\(index < 10 ? "0" : "")\(index)"
    members.append(InventoryMember(path: name, payload: [UInt8(index)]))
  }
  let crowded = inventoryArchive(extraMembers: members)
  var driverB = fixture.ufs
  let result = authenticateInventory(
    crowded, driverA: &driverA, driverB: &driverB, digestCount: &digestCount)
  guard case .refused(let refusal) = result else {
    Issue.record("expected excess overlay refusal")
    return
  }
  #expect(refusal == .tooManyDeviceTreeOverlays)
  #expect(digestCount == 0)
}
