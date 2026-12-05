import Foundation
import TarwinFAT
import TarwinReadOnlyFS
import TarwinTrainPublish
import TarwinUpdate
import Testing

// UP-067: a release tool can publish straight onto the FAT volume recovery
// media carries, and the objects are the ones `EspTrainSource` installs.

@Suite struct FatTrainPublishTests {
  /// A small blank FAT32 volume. The fixture is deliberately independent of
  /// mtools so this publication contract is exercised on hosts without them.
  private func blankFat32Disk() -> EspDisk {
    let sectorBytes = 512, sectors = 81920, reserved = 32, fatSectors = 640, copies = 2
    var bytes = [UInt8](repeating: 0, count: sectors * sectorBytes)
    func put(_ at: Int, _ count: Int, _ value: Int) {
      for index in 0..<count { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (8 * index)) }
    }
    // Boot sector: one-sector clusters, two tables, FAT32 root cluster 2,
    // information sector 1, and a clean state byte.
    put(11, 2, sectorBytes)
    bytes[13] = 1
    put(14, 2, reserved)
    bytes[16] = UInt8(copies)
    bytes[21] = 0xf8
    put(32, 4, sectors)
    put(36, 4, fatSectors)
    put(44, 4, 2)
    put(48, 2, 1)
    bytes[510] = 0x55
    bytes[511] = 0xaa

    let dataSectors = sectors - (reserved + copies * fatSectors)
    let clusters = dataSectors
    put(sectorBytes, 4, 0x4161_5252)
    put(sectorBytes + 484, 4, 0x6141_7272)
    put(sectorBytes + 488, 4, clusters - 1)
    put(sectorBytes + 492, 4, 3)
    put(sectorBytes + 508, 4, 0xaa55_0000)

    for copy in 0..<copies {
      let fat = (reserved + copy * fatSectors) * sectorBytes
      put(fat, 4, 0x0fff_fff8)
      put(fat + 4, 4, 0x0fff_ffff)
      put(fat + 8, 4, 0x0fff_ffff)
    }
    return EspDisk(bytes)
  }

  private func object<M: MutableVolumeMedia>(
    in volume: FatFileSystem<M>, below root: UInt64, path: String
  ) -> UInt64? {
    var parent = root
    for part in path.split(separator: "/") {
      guard let next = try? volume.lookup(parent: parent, name: Array(part.utf8)) else {
        return nil
      }
      parent = next
    }
    return parent
  }

  private func bytes<M: MutableVolumeMedia>(
    in volume: FatFileSystem<M>, object id: UInt64, size: UInt64
  ) throws -> [UInt8] {
    var found: [UInt8] = []
    while UInt64(found.count) < size {
      let count = min(UInt64(1 << 20), size - UInt64(found.count))
      let more = try volume.read(id, offset: UInt64(found.count), count: Int(count))
      guard more.count == Int(count) else { return found }
      found += more
    }
    return found
  }

  private func expectObjects<M: MutableVolumeMedia>(
    _ expected: [String: [UInt8]], in volume: FatFileSystem<M>, below root: UInt64
  ) throws {
    for (path, objectBytes) in expected {
      let id = try #require(object(in: volume, below: root, path: path))
      let entry = try volume.attributes(id)
      #expect(!entry.directory)
      #expect(entry.size == UInt64(objectBytes.count))
      #expect(try bytes(in: volume, object: id, size: entry.size) == objectBytes)
    }
  }

  @Test func aTrainPublishedToFatIsWhatEspTrainSourceReadsAndReplacesCleanly() throws {
    let world = ReleaseWorld()
    guard case .published = world.publish() else {
      Issue.record("memory publication was not published")
      return
    }
    let expected = world.sink.objects
    let disk = blankFat32Disk()
    let volume = try FatFileSystem(disk)
    let trainDirectory = try #require(FatTrainPublishSink<EspDisk>.prepareTrainDirectory(in: volume))
    var sink = try #require(FatTrainPublishSink(volume: volume, trainDirectory: trainDirectory))

    // The full publication, including every delta edition, lands at the
    // paths of the in-memory publication.
    let full = publishTrain(
      world.release, system: world.targetDisk, bases: [world.baseDisk], signer: releaseSigner,
      into: &sink)
    guard case .published = full else {
      Issue.record("FAT publication was not published: \(full)")
      return
    }
    try expectObjects(expected, in: volume, below: trainDirectory)

    // The installed side reads that volume back as carried media.
    let room = Room(1 << 20)
    let bootSets = try #require(EspBootSets(media: disk, scratch: room.memory))
    var source = EspTrainSource(volume: bootSets, slot: .b)
    var manifest = [UInt8](repeating: 0, count: trainManifestBytes)
    let count = manifest.withUnsafeMutableBytes { source.read(.manifest, at: 0, into: $0) }
    #expect(count == trainManifestBytes)
    #expect(manifest == expected["TRAIN-B.MAN"])

    // Publishing a whole-image-only train over it withdraws the stale signed
    // edition directories rather than leaving them beside the replacement.
    var wholeOnly = PublishedObjects()
    guard
      case .published = publishTrain(
        world.release, system: world.targetDisk, bases: [RamDisk](), signer: releaseSigner,
        into: &wholeOnly)
    else {
      Issue.record("whole-only memory publication was not published")
      return
    }
    let replacement = publishTrain(
      world.release, system: world.targetDisk, bases: [RamDisk](), signer: releaseSigner,
      into: &sink)
    guard case .published = replacement else {
      Issue.record("replacement FAT publication was not published: \(replacement)")
      return
    }
    try expectObjects(wholeOnly.objects, in: volume, below: trainDirectory)

    var names: [String] = []
    var index: UInt64 = 0
    while let entry = try volume.entry(parent: trainDirectory, index: index) {
      entry.withNameBytes { names.append(String(decoding: $0, as: UTF8.self)) }
      index += 1
    }
    #expect(names.allSatisfy { !$0.hasPrefix("FROM-") && !$0.hasSuffix(".partial") })
    let outside = sink.begin("../outside")
    let deep = sink.begin("one/two/three")
    let foreign = sink.begin("OTHER/TRAIN-A.MAN")
    #expect(!outside)
    #expect(!deep)
    #expect(!foreign)
  }

  @Test func aFileBackedFatVolumePublishesThroughTheReleaseMedium() throws {
    let world = ReleaseWorld()
    guard case .published = world.publish() else {
      Issue.record("memory publication was not published")
      return
    }
    let expected = world.sink.objects
    let blank = blankFat32Disk()
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-train-publish-\(UUID().uuidString)")
    guard FileManager.default.createFile(atPath: output.path, contents: Data(blank.stable)) else {
      Issue.record("could not create the FAT volume image")
      return
    }
    defer { try? FileManager.default.removeItem(at: output) }

    let publication: TrainPublication? = {
      guard let medium = MutableVolumeImageFile(path: output.path),
        var sink = makeFatTrainPublishSink(media: medium)
      else { return nil }
      return publishTrain(
        world.release, system: world.targetDisk, bases: [world.baseDisk], signer: releaseSigner,
        into: &sink)
    }()
    guard let publication, case .published = publication else {
      Issue.record("file-backed FAT publication was not published: \(String(describing: publication))")
      return
    }

    // The publishing medium's exclusive file lock ends when that medium does,
    // so the verification mount can open the finished image here.
    let checkMedium = try #require(MutableVolumeImageFile(path: output.path))
    let checkVolume = try FatFileSystem(checkMedium)
    let trainDirectory = try #require(
      object(in: checkVolume, below: checkVolume.root, path: "EFI/TARWIN/TRAIN"))
    let manifestID = try #require(object(in: checkVolume, below: trainDirectory, path: "TRAIN-B.MAN"))
    let entry = try checkVolume.attributes(manifestID)
    #expect(try bytes(in: checkVolume, object: manifestID, size: entry.size) == expected["TRAIN-B.MAN"])
  }

  @Test func oneFileBackedVolumeAdmitsOnePublisherAtATime() throws {
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-volume-lock-\(UUID().uuidString)")
    guard FileManager.default.createFile(
      atPath: output.path, contents: Data([UInt8](repeating: 0, count: 1024)))
    else {
      Issue.record("could not create the volume image")
      return
    }
    defer { try? FileManager.default.removeItem(at: output) }

    var first: MutableVolumeImageFile? = try #require(
      MutableVolumeImageFile(path: output.path))
    withExtendedLifetime(first as Any) {
      #expect(MutableVolumeImageFile(path: output.path) == nil)
    }
    first = nil
    #expect(MutableVolumeImageFile(path: output.path) != nil)
  }

  @Test func mutableVolumeImageFileReadsAndWritesExactRanges() throws {
    let output = FileManager.default.temporaryDirectory.appendingPathComponent(
      "tarwin-volume-medium-\(UUID().uuidString)")
    guard FileManager.default.createFile(
      atPath: output.path, contents: Data([UInt8](repeating: 0, count: 1027)))
    else {
      Issue.record("could not create the volume image")
      return
    }
    defer { try? FileManager.default.removeItem(at: output) }

    let medium = try #require(MutableVolumeImageFile(path: output.path))
    #expect(medium.write(at: 1023, bytes: [9, 8, 7, 6]))
    #expect(!medium.write(at: 1026, bytes: [1, 2]))
    #expect(medium.flush())
    #expect(medium.read(at: 1020, count: 7) == [0, 0, 0, 9, 8, 7, 6])
    #expect(medium.read(at: medium.byteCount, count: 0) == [])
    #expect(medium.read(at: medium.byteCount, count: 1) == nil)
  }
}
