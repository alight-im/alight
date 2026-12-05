import Foundation
import Tarboot
import TarwinBoot
import TarwinFAT
import TarwinReadOnlyFS
import TarwinUpdate
import Testing

/// An EFI system partition in memory with a write cache: a write is lost at
/// a power cut unless a flush completed after it.
final class EspDisk: EspMedia, FatMedia, MutableVolumeMedia {
  let blockBytes: Int
  var stable: [UInt8]
  var live: [UInt8]
  /// Writes and flushes still allowed before the power goes; nil for no cut.
  var operationsBeforeCut: Int?
  var dead = false
  var writes = 0
  /// Reads still served before the media stops answering; nil for no limit.
  var readsBeforeFailure: Int?

  init(_ image: [UInt8], blockBytes: Int = 512) {
    self.blockBytes = blockBytes
    stable = image
    live = image
  }

  var blocks: UInt64 { UInt64(live.count / blockBytes) }
  var byteCount: UInt64 { UInt64(live.count) }

  private func proceed() -> Bool {
    if dead { return false }
    if let left = operationsBeforeCut {
      if left == 0 {
        dead = true
        return false
      }
      operationsBeforeCut = left - 1
    }
    return true
  }

  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    guard !dead, block < blocks, into.count == blockBytes else { return false }
    if let left = readsBeforeFailure {
      if left == 0 { return false }
      readsBeforeFailure = left - 1
    }
    let start = Int(block) * blockBytes
    live.withUnsafeBytes { into.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[start..<(start + blockBytes)])) }
    return true
  }

  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, from.count == blockBytes, proceed() else { return false }
    live.replaceSubrange((Int(block) * blockBytes)..<((Int(block) + 1) * blockBytes), with: from)
    writes += 1
    return true
  }

  func write(at: UInt64, bytes: [UInt8]) -> Bool {
    guard at + UInt64(bytes.count) <= byteCount, proceed() else { return false }
    live.replaceSubrange(Int(at)..<(Int(at) + bytes.count), with: bytes)
    writes += 1
    return true
  }

  func flush() -> Bool {
    guard proceed() else { return false }
    stable = live
    return true
  }

  func read(at: UInt64, count: Int) -> [UInt8]? {
    guard at + UInt64(count) <= byteCount else { return nil }
    return Array(live[Int(at)..<(Int(at) + count)])
  }
}

private func tool(_ name: String) -> String? {
  (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
    .map { "\($0)/\(name)" }.first { FileManager.default.isExecutableFile(atPath: $0) }
}

@discardableResult
private func run(_ name: String, _ arguments: [String]) -> Int32 {
  let process = Process()
  process.executableURL = URL(fileURLWithPath: tool(name)!)
  process.arguments = arguments
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  try! process.run()
  process.waitUntilExit()
  return process.terminationStatus
}

let haveTools = ["mformat", "mmd", "mcopy"].allSatisfy { tool($0) != nil }

/// A volume another implementation formatted and populated.
struct Formatted {
  let folder: URL
  var path: String { folder.appendingPathComponent("esp.img").path }

  /// `wide` is FAT32 with one-sector clusters; otherwise FAT16.
  init(
    wide: Bool, megabytes: Int = 40, clusterSectors: Int = 4, files: [(String, [UInt8])] = [],
    bootFolder: Bool = true
  ) {
    folder = FileManager.default.temporaryDirectory
      .appendingPathComponent("tarwin-update-esp-\(UUID().uuidString)")
    try! FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let sectors = String(megabytes * 2048)
    precondition(
      run("mformat", ["-i", path, "-C", "-T", sectors] + (wide ? ["-F", "-c", "1"] : ["-c", String(clusterSectors)]) + ["::"]) == 0)
    precondition(run("mmd", ["-i", path, "::/EFI"]) == 0)
    if bootFolder { precondition(run("mmd", ["-i", path, "::/EFI/TARWIN"]) == 0) }
    for (name, content) in files { put(name, content) }
  }

  func put(_ name: String, _ content: [UInt8]) {
    let source = folder.appendingPathComponent("in").path
    try! Data(content).write(to: URL(fileURLWithPath: source))
    precondition(run("mcopy", ["-i", path, "-o", source, "::/\(name)"]) == 0)
  }

  func makeFolder(_ name: String) { precondition(run("mmd", ["-i", path, "::/\(name)"]) == 0) }

  func delete(_ name: String) { precondition(run("mdel", ["-i", path, "::/\(name)"]) == 0) }

  var disk: EspDisk { EspDisk(Array(FileManager.default.contents(atPath: path)!)) }

  /// The file as mtools reads it from `image`; nil when it is not there.
  func extract(_ name: String, from image: [UInt8]) -> [UInt8]? {
    let copy = folder.appendingPathComponent("check.img").path
    let out = folder.appendingPathComponent("out").path
    try? FileManager.default.removeItem(atPath: out)
    try! Data(image).write(to: URL(fileURLWithPath: copy))
    guard run("mcopy", ["-i", copy, "::/\(name)", out]) == 0 else { return nil }
    return FileManager.default.contents(atPath: out).map { Array($0) }
  }

  /// Whether the file-system checker finds nothing to repair; nil without it.
  func sound(_ image: [UInt8]) -> Bool? {
    guard tool("fsck.fat") != nil else { return nil }
    let copy = folder.appendingPathComponent("check.img").path
    try! Data(image).write(to: URL(fileURLWithPath: copy))
    return run("fsck.fat", ["-n", copy]) == 0
  }

  func remove() { try? FileManager.default.removeItem(at: folder) }
}

final class Room {
  let memory: UnsafeMutableRawBufferPointer
  init(_ bytes: Int) { memory = .allocate(byteCount: bytes, alignment: 8) }
  deinit { memory.deallocate() }
}

private func pattern(_ count: Int, _ seed: UInt8) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: $0 &* 131 &+ $0 >> 9) ^ seed }
}

private func put(
  _ store: inout EspBootSets<EspDisk>, _ slot: BootSlot, _ archive: [UInt8], _ signature: [UInt8]
) -> Bool {
  archive.withUnsafeBytes { a in
    signature.withUnsafeBytes { store.write(BootSetObjects(archive: a, signature: $0), slot: slot) }
  }
}

private func stored(_ store: inout EspBootSets<EspDisk>, _ slot: BootSlot) -> ([UInt8], [UInt8])? {
  var result: ([UInt8], [UInt8])?
  _ = store.read(slot: slot) {
    result = (Array($0.archive), Array($0.signature))
    return true
  }
  return result
}

/// The file `tarboot` would open for `selection`, read from `image` by the
/// TRFS package's FAT reader, which refuses a volume whose chains are
/// crossed, cyclic or cut short. `signature` picks the detached signature.
private func tarbootObject(_ slot: BootSlot, signature: Bool, in disk: EspDisk) -> [UInt8]? {
  var units = [UInt16](repeating: 0, count: maximumBootSetPathUTF16Count)
  let count = units.withUnsafeMutableBufferPointer {
    signature
      ? writeBootSetSignaturePath(.slot(slot), into: $0) : writeBootSetPath(.slot(slot), into: $0)
  }
  guard let count, let volume = try? FatVolume(disk) else { return nil }
  let path = String(decoding: units[0..<(count - 1)], as: UTF16.self)
  var node = volume.root
  for part in path.split(separator: "\\") {
    guard let next = try? volume.lookup(parent: node, name: Array(part.utf8)) else { return nil }
    node = next
  }
  guard let size = try? volume.node(node).size else { return nil }
  var content: [UInt8] = []
  while content.count < size {
    guard let more = try? volume.bytes(node: node, offset: UInt64(content.count), count: 1 << 20),
      !more.isEmpty
    else { return nil }
    content += more
  }
  return content
}

@Suite(.enabled(if: haveTools, "needs mtools on PATH"))
struct EspBootSetsTests {
  @Test(arguments: [true, false])
  func aWrittenBootSetIsWhatTarbootAndOtherReadersFindAtItsPath(wide: Bool) {
    let other = pattern(70_000, 9)
    let formatted = Formatted(wide: wide, files: [("EFI/TARWIN/BOOT-A.TIR", other)])
    defer { formatted.remove() }
    let disk = formatted.disk
    let room = Room(1 << 20)
    var store = EspBootSets(media: disk, scratch: room.memory)!
    // Sizes on, below and above a cluster and a sector.
    for (round, size) in [300_001, 512, 4096, 1, 131_072].enumerated() {
      let archive = pattern(size, UInt8(round))
      let signature = pattern(3373 + round, 0x77)
      #expect(put(&store, .b, archive, signature))
      #expect(tarbootObject(.b, signature: false, in: disk) == archive)
      #expect(tarbootObject(.b, signature: true, in: disk) == signature)
      #expect(formatted.extract("EFI/TARWIN/BOOT-B.TIR", from: disk.stable) == archive)
      #expect(formatted.extract("EFI/TARWIN/BOOT-B.SIG", from: disk.stable) == signature)
      #expect(formatted.sound(disk.stable) != false)
      let back = stored(&store, .b)
      #expect(back?.0 == archive && back?.1 == signature)
    }
    // The other slot's object was never touched.
    #expect(formatted.extract("EFI/TARWIN/BOOT-A.TIR", from: disk.stable) == other)
    #expect(stored(&store, .a) == nil, "slot A has no signature, so no boot set")
  }

  @Test func objectsAnotherWriterLeftFragmentedAreReplacedAndTheirClustersReturn() {
    // Small files deleted between larger ones leave holes the provisioned
    // boot set is spread over.
    var files: [(String, [UInt8])] = []
    for i in 0..<12 { files.append(("EFI/F\(i).BIN", pattern(3000, UInt8(i)))) }
    let formatted = Formatted(wide: false, megabytes: 16, files: files)
    defer { formatted.remove() }
    for i in stride(from: 0, to: 12, by: 2) { formatted.delete("EFI/F\(i).BIN") }
    formatted.put("EFI/TARWIN/BOOT-B.TIR", pattern(40_000, 1))
    formatted.put("EFI/TARWIN/BOOT-B.SIG", pattern(5000, 2))
    let disk = formatted.disk
    let room = Room(16 << 20)
    var store = EspBootSets(media: disk, scratch: room.memory)!
    #expect(stored(&store, .b)?.0 == pattern(40_000, 1))
    // Each boot set takes most of the volume: one cluster not returned by
    // the round before and the next round has no room.
    for round in 0..<6 {
      let archive = pattern((12 << 20) + round * 4097, UInt8(round))
      let signature = pattern(4000, UInt8(round + 40))
      #expect(put(&store, .b, archive, signature), "round \(round)")
      #expect(tarbootObject(.b, signature: false, in: disk) == archive)
      #expect(tarbootObject(.b, signature: true, in: disk) == signature)
    }
    #expect(formatted.sound(disk.stable) != false)
    for i in stride(from: 1, to: 12, by: 2) {
      #expect(formatted.extract("EFI/F\(i).BIN", from: disk.stable) == pattern(3000, UInt8(i)))
    }
  }

  @Test(arguments: [true, false])
  func aPowerCutAtAnyWriteLeavesAVolumeReadersAcceptAndARetryCompletes(cacheSurvived: Bool) {
    let keep = pattern(9000, 3)
    let old = (pattern(3 << 19, 5), pattern(700, 6))
    let formatted = Formatted(
      wide: false, megabytes: 4, clusterSectors: 1,
      files: [
        ("EFI/TARWIN/BOOT-A.TIR", keep), ("EFI/TARWIN/BOOT-A.SIG", pattern(700, 4)),
        ("EFI/TARWIN/BOOT-B.TIR", old.0), ("EFI/TARWIN/BOOT-B.SIG", old.1),
      ])
    defer { formatted.remove() }
    let image = formatted.disk.live
    // Larger than half the volume: clusters a cut left unnamed must be
    // found again for the retry to fit.
    let archive = pattern(9 << 18, 7)
    let signature = pattern(900, 8)
    let room = Room(4 << 20)
    let whole = EspDisk(image)
    var counter = EspBootSets(media: whole, scratch: room.memory)!
    #expect(put(&counter, .b, archive, signature))
    let operations = whole.writes + 40
    // Every operation near the metadata changes, and a sample of the data.
    var cuts = Array(0..<60) + Array(stride(from: 60, to: operations, by: 211))
    cuts += Array((operations - 120)..<operations)
    var completedAt: Int? = nil
    for cut in cuts {
      let disk = EspDisk(image)
      disk.operationsBeforeCut = cut
      var store = EspBootSets(media: disk, scratch: room.memory)!
      if put(&store, .b, archive, signature) {
        completedAt = completedAt ?? cut
        continue
      }
      let after = EspDisk(cacheSurvived ? disk.live : disk.stable)
      // Slot A is whole for a reader that follows the first FAT, as
      // firmware does. With the cache lost the volume is at a flush, where
      // a reader that compares the FAT's copies accepts it too.
      #expect(formatted.extract("EFI/TARWIN/BOOT-A.TIR", from: after.live) == keep, "cut \(cut)")
      if !cacheSurvived {
        #expect(tarbootObject(.a, signature: false, in: after) == keep, "cut \(cut)")
      }
      var reopened = EspBootSets(media: after, scratch: room.memory)!
      #expect(stored(&reopened, .a)?.0 == keep, "cut \(cut)")
      // Slot B is one whole boot set or none, never parts of two: the old
      // one, when the cut came before its removal was on stable storage,
      // or the new one.
      if let found = stored(&reopened, .b) {
        let isNew = found.0 == archive && found.1 == signature
        let isOld = found.0 == old.0 && found.1 == old.1
        #expect(isNew || isOld, "cut \(cut)")
      }
      #expect(put(&reopened, .b, archive, signature), "retry after cut \(cut)")
      #expect(tarbootObject(.b, signature: false, in: after) == archive, "cut \(cut)")
      #expect(tarbootObject(.b, signature: true, in: after) == signature, "cut \(cut)")
      #expect(tarbootObject(.a, signature: false, in: after) == keep, "cut \(cut)")
    }
    #expect(completedAt != nil, "the cut never moved past the last write")
  }

  @Test func clustersNoFileNamesAreReclaimedAndNothingElse() {
    let formatted = Formatted(
      wide: true, files: [("EFI/KEEP.BIN", pattern(50_000, 1)), ("STARTUP.NSH", pattern(100, 2))])
    defer { formatted.remove() }
    let room = Room(1 << 20)
    let archive = pattern(200_000, 3)
    // The first cut that leaves clusters no file names: the archive's chain
    // is linked and its entry does not name it yet.
    let image = formatted.disk.live
    var lost: EspDisk? = nil
    for cut in 0..<2000 {
      let disk = EspDisk(image)
      disk.operationsBeforeCut = cut
      var store = EspBootSets(media: disk, scratch: room.memory)!
      if put(&store, .b, archive, [1]) { break }
      var probe = EspBootSets(media: EspDisk(disk.stable), scratch: room.memory)!
      if probe.reclaim() != 0 {
        lost = EspDisk(disk.stable)
        break
      }
    }
    guard let lost else {
      Issue.record("no cut left unnamed clusters")
      return
    }
    #expect(formatted.sound(lost.live) != true, "another checker sees the unnamed clusters")
    var store = EspBootSets(media: lost, scratch: room.memory)!
    let freed = store.reclaim()
    #expect(freed == UInt32((archive.count + 511) / 512))
    #expect(formatted.sound(lost.stable) == true)
    #expect(formatted.extract("EFI/KEEP.BIN", from: lost.stable) == pattern(50_000, 1))
    #expect(formatted.extract("STARTUP.NSH", from: lost.stable) == pattern(100, 2))
    #expect(store.reclaim() == 0)
  }

  @Test func aFullBootFolderGrowsByACluster() {
    // One-sector clusters hold sixteen entries; two are the folder's own.
    let files = (0..<14).map { ("EFI/TARWIN/FILL\($0).BIN", pattern(10, UInt8($0))) }
    let formatted = Formatted(wide: true, files: files)
    defer { formatted.remove() }
    let disk = formatted.disk
    let room = Room(1 << 20)
    var store = EspBootSets(media: disk, scratch: room.memory)!
    #expect(put(&store, .a, pattern(2000, 1), pattern(64, 2)))
    #expect(tarbootObject(.a, signature: false, in: disk) == pattern(2000, 1))
    #expect(tarbootObject(.a, signature: true, in: disk) == pattern(64, 2))
    #expect(formatted.extract("EFI/TARWIN/FILL13.BIN", from: disk.stable) == pattern(10, 13))
    #expect(formatted.sound(disk.stable) != false)
  }

  @Test func volumesThatCannotBeTrustedAreLeftAlone() {
    let room = Room(1 << 20)
    #expect(EspBootSets(media: EspDisk([UInt8](repeating: 0, count: 1 << 20)), scratch: room.memory) == nil)

    let bare = Formatted(wide: true, bootFolder: false)
    defer { bare.remove() }
    let disk = bare.disk
    var store = EspBootSets(media: disk, scratch: room.memory)!
    #expect(!put(&store, .b, [1, 2, 3], [4]))
    #expect(disk.writes == 0)

    // A boot set that cannot fit changes nothing but the slot it replaces.
    let small = Formatted(wide: false, megabytes: 16, files: [("EFI/TARWIN/BOOT-A.TIR", [7, 7])])
    defer { small.remove() }
    let full = small.disk
    let wide = Room(40 << 20)
    var tight = EspBootSets(media: full, scratch: wide.memory)!
    #expect(!put(&tight, .b, pattern(17 << 20, 1), [1]))
    #expect(small.extract("EFI/TARWIN/BOOT-A.TIR", from: full.stable) == [7, 7])
    #expect(small.sound(full.stable) != false)
    #expect(put(&tight, .b, pattern(1 << 20, 1), [1]))

    // Two files sharing a cluster: reclaiming would have to guess.
    let crossed = Formatted(
      wide: false, megabytes: 16,
      files: [("EFI/ONE.BIN", pattern(5000, 1)), ("EFI/TWO.BIN", pattern(5000, 2))])
    defer { crossed.remove() }
    var image = crossed.disk.live
    // Find both entries and make the second start where the first does.
    let one = Array("ONE     BIN".utf8), two = Array("TWO     BIN".utf8)
    var first: Int?, second: Int?
    for at in stride(from: 0, to: image.count - 32, by: 32) {
      if Array(image[at..<(at + 11)]) == one { first = at }
      if Array(image[at..<(at + 11)]) == two { second = at }
    }
    image[second! + 26] = image[first! + 26]
    image[second! + 27] = image[first! + 27]
    let damaged = EspDisk(image)
    var judge = EspBootSets(media: damaged, scratch: room.memory)!
    #expect(judge.reclaim() == nil)
    #expect(damaged.writes == 0)
  }

  @Test func anInstalledTrainIsOnTheSystemPartitionWhereTarbootLooks() {
    let fixture = makeFixture()
    let world = InstallWorld(fixture)
    let formatted = Formatted(wide: true)
    defer { formatted.remove() }
    let disk = formatted.disk
    let room = Room(1 << 20)
    var bootSets = EspBootSets(media: disk, scratch: room.memory)!
    var snapshots = world.volumes
    let result = fixture.manifest.withUnsafeBytes { manifest in
      fixture.signature.withUnsafeBytes { signature in
        fixture.bootSet.withUnsafeBytes { archive in
          fixture.bootSetSignature.withUnsafeBytes { bootSetSignature in
            fixture.delta.withUnsafeBytes { delta in
              installTrain(
                manifest: manifest, signature: signature,
                bootSet: BootSetObjects(archive: archive, signature: bootSetSignature),
                delta: delta, running: fixture.running, authority: world.authority,
                drivers: world.drivers, snapshots: &snapshots, bootSets: &bootSets,
                slots: &world.slots)
            }
          }
        }
      }
    }
    #expect(result == .installed(slot: .b, path: .softReboot))
    #expect(tarbootObject(.b, signature: false, in: disk) == fixture.bootSet)
    #expect(tarbootObject(.b, signature: true, in: disk) == fixture.bootSetSignature)
    #expect(tarbootObject(.a, signature: false, in: disk) == nil)
    #expect(world.slots.configuration?.active == BootSlot.b.rawValue)
  }
}
