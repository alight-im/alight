import Foundation
import TarbootSet
import TarwinBoot
import TarwinCallTableSource
import TarwinUpdate
import TarwinUpdateAuthority
import Testing

private func tableDigest(_ calls: [(UInt64, String)]) -> Digest256? {
  systemCallTableDigest(calls.map { NumberedSystemCall(number: $0.0, name: $0.1) })
}

private func archive(kernel: [UInt8]?, others: [(String, [UInt8])] = [("boot.json", [1, 2])])
  -> [UInt8]
{
  var members = others.map { BootSetMember(path: $0.0, bytes: $0.1) }
  if let kernel { members.append(BootSetMember(path: "kernel", bytes: kernel)) }
  return try! packBootSetArchive(members)
}

private func kernelDigest(_ archive: [UInt8]) -> Digest256? {
  archive.withUnsafeBytes { kernelImageDigest(ofBootSet: $0) }
}

@Suite struct RunningSystemTests {
  // §29.2: the table a train records is the assignment of numbers to calls.

  @Test func aTableIsTheSameOnlyWhenEveryCallHasTheSameNumberAndName() {
    let table: [(UInt64, String)] = [(1, "channelCreate"), (2, "channelRead"), (65536, "probe")]
    let digest = tableDigest(table)
    #expect(digest != nil)
    #expect(tableDigest(table) == digest)
    #expect(tableDigest([(1, "channelCreate"), (2, "channelRead")]) != digest)
    #expect(tableDigest([(1, "channelCreate"), (3, "channelRead"), (65536, "probe")]) != digest)
    #expect(tableDigest([(1, "channelCreate"), (2, "channelPeek"), (65536, "probe")]) != digest)
    // Two calls exchanging numbers is a different table.
    #expect(tableDigest([(1, "channelRead"), (2, "channelCreate"), (65536, "probe")]) != digest)
  }

  // §29.3 step 3: the next kernel is placed from the boot set's kernel member.

  @Test func theKernelImageOfABootSetIsTheBytesOfItsKernelMember() {
    let kernel = (0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 1) }
    let set = archive(kernel: kernel, others: [("boot.json", [1, 2]), ("zz.last", [9, 9, 9])])
    let image = set.withUnsafeBytes { kernelImage(ofBootSet: $0) }
    #expect(image.map { Array(set[$0.offset..<$0.offset + $0.size]) } == kernel)
    #expect(archive(kernel: nil).withUnsafeBytes { kernelImage(ofBootSet: $0) } == nil)
    // A cut archive names no image, wherever it is cut.
    for count in stride(from: 0, to: set.count, by: 97) {
      let cut = Array(set[..<count])
      let found = cut.withUnsafeBytes { kernelImage(ofBootSet: $0) }
      #expect(found == nil)
    }
  }

  @Test func namesDoNotRunTogether() {
    #expect(tableDigest([(1, "ab"), (2, "c")]) != tableDigest([(1, "a"), (2, "bc")]))
  }

  @Test func callsOutOfOrderRepeatedUnnamedOrAbsentAreNotATable() {
    #expect(tableDigest([]) == nil)
    #expect(tableDigest([(2, "a"), (1, "b")]) == nil)
    #expect(tableDigest([(1, "a"), (1, "b")]) == nil)
    #expect(tableDigest([(1, "a"), (2, "")]) == nil)
    // A spoiled table stays spoiled whatever follows.
    #expect(tableDigest([(2, "a"), (1, "b"), (3, "c")]) == nil)
  }

  @Test func theGeneratedTableIsReadInNumberOrderWhateverItsLineOrder() throws {
    let forward = """
      public enum TarwinCall {
          public static let alpha: UInt64 = 1
          public static let beta: UInt64 = 2
          public static func isAssigned(_ number: UInt64) -> Bool { number <= 2 }
      }
      """
    let backward = """
      public enum TarwinCall {
          public static let beta: UInt64 = 2
          public static let alpha: UInt64 = 1
      }
      """
    let calls = try systemCalls(inGeneratedSource: forward)
    #expect(calls.map(\.name) == ["alpha", "beta"])
    #expect(try systemCalls(inGeneratedSource: backward) == calls)
    #expect(systemCallTableDigest(calls) == tableDigest([(1, "alpha"), (2, "beta")]))
  }

  @Test func aDeclarationTheReaderCannotReadIsRefusedRatherThanLeftOut() {
    #expect(throws: CallTableSourceError.unreadableDeclaration(line: 2)) {
      try systemCalls(
        inGeneratedSource: "public static let a: UInt64 = 1\npublic static let b: UInt32 = 2")
    }
    #expect(throws: CallTableSourceError.unreadableDeclaration(line: 1)) {
      try systemCalls(inGeneratedSource: "static let a: UInt64 = 1 << 4")
    }
    #expect(throws: CallTableSourceError.repeatedNumber(7)) {
      try systemCalls(
        inGeneratedSource: "static let a: UInt64 = 7\nstatic let b: UInt64 = 7")
    }
    #expect(throws: CallTableSourceError.noCalls) {
      try systemCalls(inGeneratedSource: "public enum TarwinCall {}")
    }
  }

  /// The digest the kernel reports is the digest of the table the system-call
  /// package holds now.
  @Test func theKernelReportsTheTableTheSystemCallPackageGenerates() throws {
    let table = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("tarwin-syscall/Sources/TarwinSyscall/CallNumbers.swift")
    let calls = try systemCalls(inGeneratedSource: String(contentsOf: table, encoding: .utf8))
    #expect(systemCallTableDigest(calls) == runningSystemCallTable)
  }

  // The running kernel's image.

  @Test func theKernelDigestIsOfTheKernelMemberAlone() {
    let kernel = (0..<5000).map { UInt8(truncatingIfNeeded: $0 &* 13) }
    let digest = kernelDigest(archive(kernel: kernel))
    #expect(digest != nil)
    // The slot's configuration differs between a train's two boot sets; the
    // kernel they carry is one kernel.
    #expect(
      kernelDigest(archive(kernel: kernel, others: [("boot.json", Array("slot B".utf8))]))
        == digest)
    #expect(kernelDigest(archive(kernel: kernel, others: [("zz/later", [1]), ("a", [2])])) == digest)
    #expect(kernelDigest(archive(kernel: kernel + [0])) != digest)
    var flipped = kernel
    flipped[4999] ^= 1
    #expect(kernelDigest(archive(kernel: flipped)) != digest)
  }

  @Test func aBootSetWithoutAKernelOrCutShortHasNoKernelDigest() {
    #expect(kernelDigest(archive(kernel: nil)) == nil)
    let whole = archive(kernel: [UInt8](repeating: 9, count: 3000))
    for cut in [0, 1, 23, whole.count / 2, whole.count - 1] {
      #expect(kernelDigest(Array(whole[..<cut])) == nil)
    }
  }

  @Test func aTrainThatKeepsTheRunningKernelAndTableActivatesLive() {
    let kernel = (0..<700).map { UInt8(truncatingIfNeeded: $0) }
    let booted = archive(kernel: kernel)
    var fixture = makeFixture(kernelChanged: false)
    let running = booted.withUnsafeBytes {
      runningSystem(
        train: fixture.running.train, slot: .a, bootSet: $0, softRebootAvailable: true)
    }!
    #expect(running.kernelDigest == kernelDigest(booted))
    #expect(running.systemCallTable == runningSystemCallTable)

    fixture.remanifest {
      $0.kernelDigest = running.kernelDigest
      $0.systemCallTable = running.systemCallTable
    }
    #expect(updatePath(manifest: fixture.decoded, running: running) == .liveActivation)
    // The same record held against a kernel that is not the train's.
    let other = archive(kernel: kernel + [1]).withUnsafeBytes {
      runningSystem(
        train: fixture.running.train, slot: .a, bootSet: $0, softRebootAvailable: true)
    }!
    #expect(updatePath(manifest: fixture.decoded, running: other) == .softReboot)
    // And against another table.
    fixture.remanifest { $0.systemCallTable = digest("a table with one more call") }
    #expect(updatePath(manifest: fixture.decoded, running: running) == .softReboot)
  }

  @Test func aBootSetWithoutAKernelNamesNoRunningSystem() {
    let none = archive(kernel: nil).withUnsafeBytes {
      runningSystem(train: train(26, 11, 1), slot: .a, bootSet: $0, softRebootAvailable: true)
    }
    #expect(none == nil)
  }
}
