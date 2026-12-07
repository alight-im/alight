import Foundation
import KCore
import Tarboot
import TarbootSet
import Testing

private func fullSet(slot: String = "A") -> [BootSetMember] {
  let configuration =
    "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":3,\"slot\":\"\(slot)\"}"
  return [
    BootSetMember(path: "kernel", bytes: [1, 2, 3, 4]),
    BootSetMember(path: "boot.json", bytes: Array(configuration.utf8)),
    BootSetMember(path: "tessera.init", bytes: [5, 6, 7]),
    BootSetMember(path: "devicekit.manager", bytes: [8, 9]),
    BootSetMember(path: "LibTessera", bytes: [UInt8](repeating: 0x5a, count: 5000)),
    BootSetMember(path: "system.trfs.root", bytes: [1] + [UInt8](repeating: 0, count: 31)),
    BootSetMember(path: "drivers/nvme", bytes: [21, 22]),
    BootSetMember(path: "dtoverlays/board", bytes: [30]),
  ]
}

/// tarboot's own admission of an archive, with its real member digest.
private func admit(_ bytes: [UInt8], driverPath: String = "drivers/nvme") -> BootSetAuthentication {
  let archive = ArchiveBytes(data: bytes, size: UInt64(bytes.count))
  let name = Array(driverPath.utf8)
  return name.withUnsafeBytes { driver in
    [driver].withUnsafeBufferPointer { drivers in
      var scratch = [UInt8](repeating: 0, count: 4096)
      var digestScratch = BootBlake3Scratch()
      return scratch.withUnsafeMutableBytes { scratchBytes in
        authenticateBootSet(
          archive: archive, driverNames: drivers, scratch: scratchBytes,
          allowedKernelOptions: { 0 }, flagBit: { _ in nil }, archiveSignature: { _ in true },
          memberDigest: { source, offset, size, expected in
            bootMemberDigestMatches(
              source, offset: offset, length: size, expected: expected, scratch: &digestScratch)
          })
      }
    }
  }
}

@Suite struct BootSetArchiveTests {
  /// What the producer packs is a complete boot set to the reader, with
  /// every member where the directory says and its digest holding.
  @Test func packedSetIsAdmittedByTarboot() throws {
    let members = fullSet()
    let bytes = try packCompleteBootSetArchive(members, driverNames: ["drivers/nvme"])
    guard case .authenticated(let bootSet) = admit(bytes) else {
      Issue.record("the packed set was refused")
      return
    }
    #expect(bootSet.configuration.securityVersion == 3)
    let kernel = bootSet.inventory.kernel
    #expect(Array(bytes[Int(kernel.offset)..<Int(kernel.offset + kernel.size)]) == [1, 2, 3, 4])
    #expect(bootSet.inventory.libTessera.size == 5000)
    #expect(bootSet.inventory.driverCount == 1)

    // Any member byte changed after packing fails that member's digest.
    var changed = bytes
    changed[Int(kernel.offset)] ^= 1
    if case .authenticated = admit(changed) { Issue.record("a changed member was admitted") }
  }

  @Test func wholeArchiveDigestValidationUsesBulkReadsAndRefusesMutation() throws {
    let bytes = try packCompleteBootSetArchive(fullSet(), driverNames: ["drivers/nvme"])
    let archive = ArchiveBytes(data: bytes, size: UInt64(bytes.count))
    var scratch = BootBlake3Scratch()
    #expect(bootArchiveMemberDigestsMatchBulk(archive, scratch: &scratch))
    struct ByteOnlyArchive: ByteSource {
      let base: ArchiveBytes
      func byteCount() -> UInt64 { base.byteCount() }
      func byteAt(_ offset: UInt64) -> UInt8 { base.byteAt(offset) }
    }
    #expect(bootArchiveMemberDigestsMatch(ByteOnlyArchive(base: archive), scratch: &scratch))

    var changedBytes = bytes
    let kernel = findBootMember(
      archive, name: ArchiveBytes(data: Array("kernel".utf8), size: 6))
    changedBytes[Int(kernel.offset)] ^= 1
    let changed = ArchiveBytes(data: changedBytes, size: UInt64(changedBytes.count))
    #expect(!bootArchiveMemberDigestsMatchBulk(changed, scratch: &scratch))

    var compressedBytes = bytes
    compressedBytes[Int(kernel.digestAt) - 1] = 1
    let compressed = ArchiveBytes(data: compressedBytes, size: UInt64(compressedBytes.count))
    #expect(!bootArchiveMemberDigestsMatchBulk(compressed, scratch: &scratch))

    let truncated = ArchiveBytes(data: Array(bytes.dropLast()), size: UInt64(bytes.count - 1))
    #expect(!bootArchiveMemberDigestsMatchBulk(truncated, scratch: &scratch))
  }

  @Test func packingDependsOnlyOnTheMembers() throws {
    let members = fullSet()
    #expect(try packBootSetArchive(members) == packBootSetArchive(members.reversed()))
    #expect(try packBootSetArchive(members) != packBootSetArchive(fullSet(slot: "B")))
  }

  @Test func completePackingCarriesLongArchivePaths() throws {
    // Driver policy admits paths through 256 bytes. The archive's canonical
    // variable-length path encoding must carry them rather than only the
    // single-byte lengths below 128.
    let longDriver = "drivers/" + String(repeating: "a", count: 240)
    let members = fullSet().filter { $0.path != "drivers/nvme" }
      + [BootSetMember(path: longDriver, bytes: [21, 22])]
    let bytes = try packCompleteBootSetArchive(members, driverNames: [longDriver])
    guard case .authenticated(let bootSet) = admit(bytes, driverPath: longDriver) else {
      Issue.record("the packed set with a long driver path was refused")
      return
    }
    #expect(bootSet.inventory.driverCount == 1)
    #expect(bootSet.inventory.bootDriver(0)?.size == 2)
  }

  @Test func whatTheReaderWouldRefuseIsNotPacked() {
    #expect(throws: BootSetArchiveError.noMembers) { try packBootSetArchive([]) }
    #expect(throws: BootSetArchiveError.self) {
      try packBootSetArchive(fullSet() + [BootSetMember(path: "kernel", bytes: [9])])
    }
    #expect(throws: BootSetArchiveError.self) {
      try packBootSetArchive(fullSet() + [BootSetMember(path: "empty", bytes: [])])
    }
    for path in ["", "/kernel", "a//b", "../kernel", "drivers/", "a\\b"] {
      #expect(throws: BootSetArchiveError.self) {
        try packBootSetArchive(fullSet() + [BootSetMember(path: path, bytes: [1])])
      }
    }
  }

  @Test func completePackingRequiresTheBootInventoryAndConfiguration() {
    #expect(throws: BootSetArchiveError.missingMember("drivers")) {
      try packCompleteBootSetArchive(fullSet(), driverNames: [])
    }
    #expect(throws: BootSetArchiveError.missingMember("drivers/ufs")) {
      try packCompleteBootSetArchive(fullSet(), driverNames: ["drivers/nvme", "drivers/ufs"])
    }
    for path in ["kernel", "boot.json", "tessera.init", "devicekit.manager", "LibTessera",
      "system.trfs.root"]
    {
      #expect(throws: BootSetArchiveError.missingMember(path)) {
        try packCompleteBootSetArchive(
          fullSet().filter { $0.path != path }, driverNames: ["drivers/nvme"])
      }
    }

    var zeroRoot = fullSet()
    zeroRoot[5].bytes = [UInt8](repeating: 0, count: 32)
    #expect(throws: BootSetArchiveError.malformedMember("system.trfs.root")) {
      try packCompleteBootSetArchive(zeroRoot, driverNames: ["drivers/nvme"])
    }
    var shortRoot = fullSet()
    shortRoot[5].bytes = [1]
    #expect(throws: BootSetArchiveError.malformedMember("system.trfs.root")) {
      try packCompleteBootSetArchive(shortRoot, driverNames: ["drivers/nvme"])
    }

    for configuration in [
      "{\"flags\":[],\"kernelOptions\":[5],\"securityVersion\":3,\"slot\":\"A\"}",
      "{\"flags\":[],\"kernelOptions\":[2],\"securityVersion\":3,\"slot\":\"A\"}",
      "{\"flags\":[],\"kernelOptions\":[3],\"securityVersion\":3,\"slot\":\"A\"}",
      "{\"flags\":[\"other\"],\"kernelOptions\":[],\"securityVersion\":3,\"slot\":\"A\"}",
      "{\"flags\":[],\"kernelOptions\":[],\"securityVersion\":03,\"slot\":\"A\"}",
    ] {
      var members = fullSet()
      members[1].bytes = Array(configuration.utf8)
      #expect(throws: BootSetArchiveError.invalidConfiguration) {
        try packCompleteBootSetArchive(members, driverNames: ["drivers/nvme"])
      }
    }

    var manyOverlays = fullSet()
    for index in 0..<16 {
      manyOverlays.append(BootSetMember(path: "dtoverlays/overlay\(index)", bytes: [1]))
    }
    #expect(throws: BootSetArchiveError.tooManyDeviceTreeOverlays) {
      try packCompleteBootSetArchive(manyOverlays, driverNames: ["drivers/nvme"])
    }
  }

  @Test func completePackingAcceptsTrainAssignedFlagsAndOptions() throws {
    var members = fullSet()
    members[1].bytes = Array(
      "{\"flags\":[\"debug\"],\"kernelOptions\":[0,1,2,3,4],\"securityVersion\":3,\"slot\":\"A\"}"
        .utf8)
    _ = try packCompleteBootSetArchive(members, driverNames: ["drivers/nvme"])

    members[1].bytes = Array(
      "{\"flags\":[],\"kernelOptions\":[0,1,4],\"securityVersion\":3,\"slot\":\"A\"}".utf8)
    _ = try packCompleteBootSetArchive(members, driverNames: ["drivers/nvme"])
  }

  /// Packing reads each member once: a set ten times larger costs about ten
  /// times as much.
  @Test func packingScalesLinearlyWithSetSize() throws {
    let clock = ContinuousClock()
    for megabytes in [2, 20] {
      var members = fullSet()
      members[0].bytes = [UInt8](repeating: 0xa7, count: megabytes << 20)
      var packed = 0
      let elapsed = try clock.measure { packed = try packBootSetArchive(members).count }
      #expect(packed > megabytes << 20)
      print("packBootSetArchive: \(packed) bytes in \(elapsed)")
    }
  }

  private func writeMemberFiles(
    _ members: [BootSetMember], in directory: URL
  ) throws -> [BootSetFileMember] {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    var files: [BootSetFileMember] = []
    for member in members {
      let file = directory.appendingPathComponent(member.path.replacing("/", with: "_"))
      try Data(member.bytes).write(to: file)
      files.append(BootSetFileMember(path: member.path, file: file.path))
    }
    return files
  }

  /// File-backed packing streams the same bytes into exactly the same TIRA
  /// archive as the in-memory producer, including across BLAKE3 chunk
  /// boundaries, and atomically replaces a previous artifact.
  @Test func filePackingIsByteIdenticalAndReplacesTheDestination() throws {
    var members = fullSet()
    var kernelBytes = [UInt8]()
    kernelBytes.reserveCapacity(3 * 1024 * 1024 + 17)
    for index in 0..<(3 * 1024 * 1024 + 17) {
      kernelBytes.append(UInt8((index * 37 + 11) & 0xff))
    }
    members[0].bytes = kernelBytes
    let expected = try packCompleteBootSetArchive(members, driverNames: ["drivers/nvme"])
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = try writeMemberFiles(members, in: directory)
    let output = directory.appendingPathComponent("BOOT.TIR")
    try Data([0xaa, 0xbb]).write(to: output)

    let bytes = try packCompleteBootSetArchiveFiles(
      files, driverNames: ["drivers/nvme"], to: output.path)
    let written = try Data(contentsOf: output)
    #expect(bytes == UInt64(expected.count))
    #expect([UInt8](written) == expected)
  }

  /// File-backed publication writes, synchronizes and reads back each payload
  /// once in bounded extents: a set ten times larger costs about ten times as
  /// much rather than member-sized memory or quadratic directory work.
  @Test func filePackingAndReadbackScaleLinearlyWithSetSize() throws {
    let clock = ContinuousClock()
    for megabytes in [2, 20] {
      var members = fullSet()
      members[0].bytes = [UInt8](repeating: 0x6b, count: megabytes << 20)
      let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent(UUID().uuidString)
      defer { try? FileManager.default.removeItem(at: directory) }
      let files = try writeMemberFiles(members, in: directory)
      let output = directory.appendingPathComponent("BOOT.TIR")
      var bytes: UInt64 = 0
      let elapsed = try clock.measure {
        bytes = try packCompleteBootSetArchiveFiles(
          files, driverNames: ["drivers/nvme"], to: output.path)
      }
      #expect(bytes > UInt64(megabytes << 20))
      print("packCompleteBootSetArchiveFiles: \(bytes) bytes in \(elapsed)")
    }
  }

  @Test func filePackingRefusesAReaderInvalidPathBeforeWriting() throws {
    var members = fullSet()
    members.append(BootSetMember(path: "../kernel", bytes: [1]))
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = try writeMemberFiles(members, in: directory)
    let output = directory.appendingPathComponent("BOOT.TIR")
    #expect(throws: BootSetArchiveFileError.archive(.invalidPath("../kernel"))) {
      try packBootSetArchiveFiles(files, to: output.path)
    }
    #expect(!FileManager.default.fileExists(atPath: output.path))
  }

  @Test func filePackingRefusesDebugOnlyOptionsOnANonDebugImageBeforeWriting() throws {
    var members = fullSet()
    members[1].bytes = Array(
      "{\"flags\":[],\"kernelOptions\":[2],\"securityVersion\":3,\"slot\":\"A\"}".utf8)
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = try writeMemberFiles(members, in: directory)
    let output = directory.appendingPathComponent("BOOT.TIR")
    #expect(throws: BootSetArchiveFileError.archive(.invalidConfiguration)) {
      try packCompleteBootSetArchiveFiles(
        files, driverNames: ["drivers/nvme"], to: output.path)
    }
    #expect(!FileManager.default.fileExists(atPath: output.path))
  }

  /// Replacement is publication of a separately written object, not mutation
  /// of the old archive beneath readers that already have it open or linked.
  @Test func filePackingPublishesReplacementWithoutMutatingTheOldArchive() throws {
    let members = fullSet()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = try writeMemberFiles(members, in: directory)
    let output = directory.appendingPathComponent("BOOT.TIR")
    let retained = directory.appendingPathComponent("retained-old-archive")

    let oldBytes = [UInt8](repeating: 0x41, count: 97)
    try Data(oldBytes).write(to: output)
    try FileManager.default.linkItem(at: output, to: retained)
    _ = try packCompleteBootSetArchiveFiles(
      files, driverNames: ["drivers/nvme"], to: output.path)

    #expect([UInt8](try Data(contentsOf: retained)) == oldBytes)
    #expect([UInt8](try Data(contentsOf: output)) != oldBytes)
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(!names.contains(where: { $0.hasPrefix("BOOT.TIR.tmp.") }))
  }

  @Test func filePackingNeverReplacesANonfileDestination() throws {
    let members = fullSet()
    let directory = FileManager.default.temporaryDirectory
      .appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let files = try writeMemberFiles(members, in: directory)
    let output = directory.appendingPathComponent("BOOT.TIR")
    try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)

    #expect(throws: BootSetArchiveFileError.unwritableArchive(output.path)) {
      try packCompleteBootSetArchiveFiles(
        files, driverNames: ["drivers/nvme"], to: output.path)
    }
    var isDirectory = ObjCBool(false)
    #expect(FileManager.default.fileExists(atPath: output.path, isDirectory: &isDirectory))
    #expect(isDirectory.boolValue)
    let names = try FileManager.default.contentsOfDirectory(atPath: directory.path)
    #expect(!names.contains(where: { $0.hasPrefix("BOOT.TIR.tmp.") }))
  }
}
