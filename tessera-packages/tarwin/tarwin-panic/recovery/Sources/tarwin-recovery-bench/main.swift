import Foundation
import TRFS
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinRecoveryInspect
import TarwinTrace
import TarwinUpdate

// Scrubs system images of growing size (`scrubSystemSnapshot`, Tarwin §30.3
// repair) and prints what each cost. A scrub must cost in proportion to what
// the image holds: each directory enumerated once, each page read once. The
// media counts its reads, so the proportion shows without a clock.
//
// Then restores slots of growing size from their train (`restoreSlot`): a
// slot that holds the train costs one read per sector of the image, a slot
// that does not costs one write per sector more, whatever the size.

final class CountingDisk: TrfsMedia, SectorMedia {
  let blocks: UInt64
  var bytes: [UInt8]
  var reads: UInt64 = 0
  var writes: UInt64 = 0
  /// The highest block written: the image's size, history included.
  var top: UInt64 = 0

  init(blocks: Int) {
    self.blocks = UInt64(blocks)
    bytes = [UInt8](repeating: 0, count: blocks * 4096)
  }

  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, into.count == 4096 else { return false }
    reads += 1
    let start = Int(block) * 4096
    bytes.withUnsafeBytes { into.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[start..<(start + 4096)])) }
    return true
  }

  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, from.count == 4096 else { return false }
    top = max(top, block)
    writes += 1
    let start = Int(block) * 4096
    bytes.withUnsafeMutableBytes {
      UnsafeMutableRawBufferPointer(rebasing: $0[start..<(start + 4096)]).copyMemory(from: from)
    }
    return true
  }

  func flush() -> Bool { true }
}

func fail(_ message: String) -> Never {
  print("tarwin-recovery-bench: \(message)")
  exit(1)
}

func digest256(_ digest: TrfsDigest) -> Digest256 {
  var raw = [UInt8](repeating: 0, count: 32)
  guard raw.withUnsafeMutableBytes({ digest.encode(into: $0) }) else { fail("digest") }
  return raw.withUnsafeBytes { Digest256($0, at: 0) }
}


/// An image of `directories` directories under the root, each holding
/// `files` files of `pages` pages, and its root.
func build(
  directories: Int, files: Int, pages: Int, scratch: UnsafeMutableRawBufferPointer
) -> (CountingDisk, Digest256) {
  let disk = CountingDisk(blocks: 8192 + directories * files * pages * 12)
  return (disk, populate(disk, directories: directories, files: files, pages: pages, scratch: scratch))
}

/// Fill `disk`, formatting it unless it holds a volume, and return the root.
func populate(
  _ disk: CountingDisk, directories: Int, files: Int, pages: Int,
  scratch: UnsafeMutableRawBufferPointer
) -> Digest256 {
  guard var volume = TrfsVolume(media: disk, scratch: scratch),
    volume.mount() || volume.formatBlank()
  else { fail("format") }
  var content = [UInt8](repeating: 0, count: 4096)
  for directory in 0..<directories {
    guard let parent = volume.create(1, name: Array("d\(directory)".utf8), kind: .directory) else {
      fail("the image does not fit: directory \(directory)")
    }
    for file in 0..<files {
      guard let node = volume.create(parent, name: Array("f\(file)".utf8), kind: .file) else {
        fail("the image does not fit: file \(file) of directory \(directory)")
      }
      for index in 0..<pages {
        for at in 0..<8 { content[at] = UInt8(truncatingIfNeeded: (directory &* 31 &+ file &* 7 &+ index) >> at) }
        guard content.withUnsafeBytes({ volume.writePage(node, index: UInt64(index), bytes: $0) })
        else { fail("the image does not fit: page") }
      }
    }
  }
  guard let head = volume.snapshot else { fail("no snapshot") }
  return digest256(head.digest)
}

func run() {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let clock = ContinuousClock()
  print("entries   pages   blocks    sector reads   reads/page   ms       result")
  var perPage: [Double] = []
  for directories in [8, 64, 256] {
    let files = 16
    let pages = 4
    let (disk, root) = build(directories: directories, files: files, pages: pages, scratch: scratch)
    let entries = directories * (files + 1)
    let work = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: systemScrubWorkWords(entries: entries + 1))
    defer { work.deallocate() }
    disk.reads = 0
    var result = SystemScrub.damaged
    let took = clock.measure {
      result = scrubSystemSnapshot(media: disk, root: root, scratch: scratch, page: page, work: work)
    }
    guard result == .intact else { fail("an intact image of \(entries) entries scrubbed as \(result)") }
    let total = directories * files * pages
    let ratio = Double(disk.reads) / Double(total)
    perPage.append(ratio)
    let ms = Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15
    print("\(entries)\t  \(total)\t  \(disk.top + 1)\t    \(disk.reads)\t   \((ratio * 100).rounded() / 100)\t\((ms * 10).rounded() / 10)\t\(result)")
  }
  // Thirty-two times the image must not cost much more per page than the
  // smallest: tree depth grows with the logarithm, nothing grows with the size.
  guard let first = perPage.first, let last = perPage.last, last <= first * 3 else {
    fail("the cost per page grew with the image: \(perPage)")
  }
  print("cost per page from the smallest image to the largest: x\(((perPage.last! / perPage.first!) * 100).rounded() / 100)")
}

// The bench's key chain: a signature is the digest of what it signs, and a
// boot set's archive is its claims (security version, system root, slot).
struct BenchAuthority: TrainAuthority {
  func manifestAuthentic(_ manifest: UnsafeRawBufferPointer, signature: UnsafeRawBufferPointer)
    -> Bool
  {
    signature.count == 32 && Digest256(signature, at: 0) == SHA256.hash(manifest)
  }

  func authenticateBootSet(_ bootSet: BootSetObjects) -> BootSetClaims? {
    let archive = bootSet.archive
    guard archive.count >= 41, bootSet.signature.count == 32,
      Digest256(bootSet.signature, at: 0) == SHA256.hash(archive),
      let slot = TarwinBoot.BootSlot(rawValue: archive[40])
    else { return nil }
    return BootSetClaims(
      securityVersion: archive.loadUnaligned(as: UInt64.self).littleEndian,
      systemRoot: Digest256(archive, at: 8), slot: slot)
  }

  func securityFloor() -> UInt64 { 1 }
}

struct NoDrivers: RequiredDriverInventory {
  var requiredDriverCount: Int { 0 }
  func requiredDriver(at index: Int) -> RequiredDriver { fail("no driver \(index)") }
}

struct BenchBootSets: BootSetStore {
  var archive: [UInt8] = []
  var signature: [UInt8] = []

  mutating func write(_ bootSet: BootSetObjects, slot: TarwinBoot.BootSlot) -> Bool {
    archive = Array(bootSet.archive)
    signature = Array(bootSet.signature)
    return true
  }

  mutating func read(slot: TarwinBoot.BootSlot, _ body: (BootSetObjects) -> Bool) -> Bool {
    guard !archive.isEmpty else { return false }
    return archive.withUnsafeBytes { archive in
      signature.withUnsafeBytes { body(BootSetObjects(archive: archive, signature: $0)) }
    }
  }
}

/// Each slot's boot set.
struct BenchSlotBootSets: BootSetStore {
  var a: BenchBootSets
  var b: BenchBootSets

  mutating func write(_ bootSet: BootSetObjects, slot: TarwinBoot.BootSlot) -> Bool {
    slot == .a ? a.write(bootSet, slot: slot) : b.write(bootSet, slot: slot)
  }

  mutating func read(slot: TarwinBoot.BootSlot, _ body: (BootSetObjects) -> Bool) -> Bool {
    slot == .a ? a.read(slot: slot, body) : b.read(slot: slot, body)
  }
}

/// The trains recovery carries, one per slot.
struct BenchSlotTrains: SlotTrainSource {
  var a: BenchSource
  var b: BenchSource
  var bytesRead: UInt64 = 0

  mutating func read(
    _ artifact: TrainArtifact, for slot: TarwinBoot.BootSlot, at offset: UInt64,
    into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    let count = slot == .a ? a.read(artifact, at: offset, into: buffer)
      : b.read(artifact, at: offset, into: buffer)
    bytesRead += UInt64(count ?? 0)
    return count
  }
}

struct BenchSlots: ProtectedSlotStore {
  var configuration: ProtectedSlotConfiguration?
  mutating func read() -> ProtectedSlotConfiguration? { configuration }
  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool {
    self.configuration = configuration
    return true
  }
}

/// A train's five objects in memory.
struct BenchSource: TrainTransport {
  var objects: [UInt8: [UInt8]]

  /// The source holds one edition, the whole image recovery asks for.
  mutating func ask(for edition: TrainEdition) {}

  mutating func read(
    _ artifact: TrainArtifact, at offset: UInt64, into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard let all = objects[artifact.rawValue] else { return 0 }
    let count = min(buffer.count, all.count - Int(offset))
    guard count > 0 else { return 0 }
    all.withUnsafeBytes {
      buffer.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[Int(offset)..<(Int(offset) + count)]))
    }
    return count
  }
}

func bytes(of digest: Digest256) -> [UInt8] { (0..<32).map { digest.byte($0) } }

func milliseconds(_ took: Duration) -> Double {
  let ms = Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15
  return (ms * 10).rounded() / 10
}

/// A release's train for one slot and the image it installs.
struct BenchTrain {
  let directories: Int
  let blocks: Int
  /// The slot's volume as the train leaves it.
  let whole: CountingDisk
  let archive: [UInt8]
  let detached: [UInt8]
  let source: BenchSource
  /// Sectors the image holds.
  let sectors: Int
  /// Staging memory that holds the train.
  let stagingBytes: Int

  /// A volume holding the image, with one bit of a file flipped if `damaged`.
  func volume(damaged: Bool) -> CountingDisk {
    let slot = CountingDisk(blocks: blocks)
    let used = (Int(whole.top) + 1) * 4096
    slot.bytes.withUnsafeMutableBytes { to in
      whole.bytes.withUnsafeBytes {
        to.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[0..<used]))
      }
    }
    if damaged { slot.bytes[used / 2 + 9] ^= 0x04 }
    return slot
  }

  /// A volume holding the image with one bit flipped in the last page of
  /// its last file: damage a scrub of the snapshot has to reach.
  func volumeWithADamagedFile() -> CountingDisk {
    let slot = volume(damaged: false)
    let value = (directories - 1) &* 31 &+ 15 &* 7 &+ 3
    let start = (0..<8).map { UInt8(truncatingIfNeeded: value >> $0) }
    var block = Int(whole.top)
    while block > 0 {
      let at = block * 4096
      if Array(slot.bytes[at..<(at + 8)]) == start,
        slot.bytes[(at + 8)..<(at + 4096)].allSatisfy({ $0 == 0 })
      {
        slot.bytes[at + 9] ^= 0x04
        return slot
      }
      block -= 1
    }
    fail("the image's last page was not found")
  }
}

/// The train of an image of `directories` directories, published for `slot`.
func makeTrain(
  directories: Int, slot: TarwinBoot.BootSlot, scratch: UnsafeMutableRawBufferPointer
) -> BenchTrain {
  let sector = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<4096])
  let files = 16
  let pages = 4
  let blocks = 8192 + directories * files * pages * 12
  // The release's whole image: a delta from a formatted volume.
  let blank = CountingDisk(blocks: blocks)
  var formatter = TrfsSlotVolumes(a: blank, b: CountingDisk(blocks: 4), scratch: sector)!
  guard formatter.format(slot: .a) else { fail("format") }
  let whole = CountingDisk(blocks: blocks)
  whole.bytes.withUnsafeMutableBytes { to in
    blank.bytes.withUnsafeBytes {
      to.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[0..<8192]))
    }
  }
  let root = populate(whole, directories: directories, files: files, pages: pages, scratch: sector)
  guard let extent = systemDeltaExtent(base: blank, target: whole, scratch: sector),
    let size = extent.byteCount
  else { fail("the image is not a whole image") }
  var image = [UInt8](repeating: 0, count: size)
  guard image.withUnsafeMutableBytes({
    packSystemDelta(base: blank, target: whole, scratch: scratch, output: $0)
  }) else { fail("pack") }

  var archive = [UInt8](repeating: 0, count: 41 + 4096)
  archive[0] = 7
  archive.replaceSubrange(8..<40, with: bytes(of: root))
  archive[40] = slot.rawValue
  let detached = bytes(of: archive.withUnsafeBytes { SHA256.hash($0) })
  let trains = [
    TarwinTrainVersion(year: 26, month: 11, week: 1)!,
    TarwinTrainVersion(year: 26, month: 11, week: 2)!,
  ]
  let unchanged = SHA256.hash(UnsafeRawBufferPointer(rebasing: scratch[0..<0]))
  guard
    let manifest = TrainManifest(
      window: trains.withUnsafeBufferPointer { TrainWindow(history: $0)! }, slot: slot,
      kernelChanged: true, firmwareChanged: false, tarbootChanged: false, securityVersion: 7,
      bootSetSize: UInt64(archive.count),
      bootSetDigest: archive.withUnsafeBytes { SHA256.hash($0) },
      bootSetSignatureSize: UInt64(detached.count),
      bootSetSignatureDigest: detached.withUnsafeBytes { SHA256.hash($0) },
      kernelDigest: unchanged, systemCallTable: unchanged, baseRoot: .zero, targetRoot: root,
      deltaSize: UInt64(image.count), deltaDigest: image.withUnsafeBytes { SHA256.hash($0) })
  else { fail("manifest") }
  var encoded = [UInt8](repeating: 0, count: trainManifestBytes)
  guard encoded.withUnsafeMutableBytes({ manifest.encode(into: $0) }) else { fail("encode") }
  let source = BenchSource(objects: [
    TrainArtifact.manifest.rawValue: encoded,
    TrainArtifact.signature.rawValue: bytes(of: encoded.withUnsafeBytes { SHA256.hash($0) }),
    TrainArtifact.bootSet.rawValue: archive,
    TrainArtifact.bootSetSignature.rawValue: detached,
    TrainArtifact.delta.rawValue: image,
  ])
  return BenchTrain(
    directories: directories, blocks: blocks, whole: whole, archive: archive, detached: detached, source: source,
    sectors: Int(whole.top) - 1,
    stagingBytes: trainManifestBytes + trainSignatureCapacity + archive.count + detached.count
      + image.count + 1)
}

func runRestore() {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 8)
  let sector = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<4096])
  let clock = ContinuousClock()
  print("")
  print("image sectors   slot      reads    writes   reads/sector   writes/sector   ms")
  var keptReads: [Double] = []
  var rewrittenWrites: [Double] = []
  for directories in [8, 64] {
    let train = makeTrain(directories: directories, slot: .b, scratch: scratch)
    let (archive, detached, source, sectors) =
      (train.archive, train.detached, train.source, train.sectors)
    let staging = UnsafeMutableRawBufferPointer.allocate(
      byteCount: train.stagingBytes, alignment: 8)
    defer { staging.deallocate() }

    for damaged in [false, true] {
      // The device: slot B holds the image, its boot set, and no tries.
      let slot = train.volume(damaged: damaged)
      var volumes = TrfsSlotVolumes(a: CountingDisk(blocks: 4), b: slot, scratch: sector)!
      var bootSets = BenchBootSets(archive: archive, signature: detached)
      var slots = BenchSlots(
        configuration: ProtectedSlotConfiguration(
          active: 0, a: SlotState(tries: 0, confirmed: false),
          b: SlotState(tries: 0, confirmed: false), recoveryRequested: false))
      guard var session = RecoverySession(bootSlot: .recovery, image: .release),
        var download = TrainDownload(staging: staging)
      else { fail("session") }
      var from = source
      slot.reads = 0
      slot.writes = 0
      var result = SlotRestoreResult.refused(.slotStateUncertain)
      let took = clock.measure {
        result = restoreSlot(
          session: &session, slot: .b, fetching: &from, into: &download, chunk: 1 << 16,
          repair: true, authority: BenchAuthority(), drivers: NoDrivers(), snapshots: &volumes,
          bootSets: &bootSets, slots: &slots)
      }
      var expected = SlotRepairWork()
      expected.systemImage = damaged
      guard result == .restored(slot: .b, rewrote: expected, slotStateRebuilt: false) else {
        fail("a \(damaged ? "damaged" : "kept") slot of \(sectors) sectors restored as \(result)")
      }
      let reads = Double(slot.reads) / Double(sectors)
      let writes = Double(slot.writes) / Double(sectors)
      if damaged { rewrittenWrites.append(writes) } else { keptReads.append(reads) }
      print(
        "\(sectors)\t\t\(damaged ? "damaged" : "kept   ")   \(slot.reads)\t   \(slot.writes)\t    \((reads * 100).rounded() / 100)\t\t   \((writes * 100).rounded() / 100)\t\t   \(milliseconds(took))")
    }
  }
  // Eight times the image costs the same per sector.
  guard keptReads[1] <= keptReads[0] * 1.5, rewrittenWrites[1] <= rewrittenWrites[0] * 1.5 else {
    fail("the cost per sector grew with the image: \(keptReads) \(rewrittenWrites)")
  }
}

// Recovers both slots of devices of growing size (`recoverSlots`). An intact
// slot costs its scrub and no write and takes nothing from the train source;
// a damaged one costs its scrub, its restoration and its train, and nothing
// for the slot beside it. Per sector, none of it grows with the image.
func runRecoverBoth() {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 8)
  let sector = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<4096])
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let clock = ContinuousClock()
  print("")
  print("image sectors   slots (A, B)        reads    writes   train bytes   reads/sector   ms")
  var intactReads: [Double] = []
  var damagedReads: [Double] = []
  for directories in [8, 64] {
    let forA = makeTrain(directories: directories, slot: .a, scratch: scratch)
    let forB = makeTrain(directories: directories, slot: .b, scratch: scratch)
    let staging = UnsafeMutableRawBufferPointer.allocate(
      byteCount: max(forA.stagingBytes, forB.stagingBytes), alignment: 8)
    defer { staging.deallocate() }
    let work = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: systemScrubWorkWords(entries: directories * 17 + 1))
    defer { work.deallocate() }

    for damagedB in [false, true] {
      let diskA = forA.volume(damaged: false)
      let diskB = damagedB ? forB.volumeWithADamagedFile() : forB.volume(damaged: false)
      guard
        var images = TrfsSlotImages(a: diskA, b: diskB, scratch: sector, page: page, work: work),
        var volumes = TrfsSlotVolumes(a: diskA, b: diskB, scratch: sector),
        var session = RecoverySession(bootSlot: .recovery, image: .release),
        var download = TrainDownload(staging: staging)
      else { fail("device") }
      var bootSets = BenchSlotBootSets(
        a: BenchBootSets(archive: forA.archive, signature: forA.detached),
        b: BenchBootSets(archive: forB.archive, signature: forB.detached))
      var slots = BenchSlots(
        configuration: ProtectedSlotConfiguration(
          active: 0, a: SlotState(tries: 0, confirmed: false),
          b: SlotState(tries: 0, confirmed: false), recoveryRequested: false))
      var trains = BenchSlotTrains(a: forA.source, b: forB.source)
      var progress = DeviceRecovery()
      var result = DeviceRecoveryResult.refused(.busy)
      let took = clock.measure {
        result = recoverSlots(
          &progress, session: &session, trains: &trains, download: &download, chunk: 1 << 16,
          authority: BenchAuthority(), drivers: NoDrivers(), images: &images,
          snapshots: &volumes, bootSets: &bootSets, slots: &slots)
      }
      var rewrote = SlotRepairWork()
      rewrote.systemImage = true
      let expected = DeviceRecoveryResult.finished(
        a: .repaired, b: damagedB ? .restored(rewrote: rewrote) : .repaired, bootsNext: .a,
        slotStateRebuilt: false)
      guard result == expected else { fail("a device of \(forA.sectors) sectors a slot: \(result)") }
      guard diskA.writes == 0 else { fail("the intact slot was written to") }
      if !damagedB {
        guard diskB.writes == 0, trains.bytesRead == 0 else {
          fail("an intact device was written to or its trains read")
        }
      }
      let reads = Double(diskA.reads + diskB.reads) / Double(forA.sectors + forB.sectors)
      if damagedB { damagedReads.append(reads) } else { intactReads.append(reads) }
      print(
        "\(forA.sectors + forB.sectors)\t\tintact, \(damagedB ? "damaged" : "intact ")   \(diskA.reads + diskB.reads)\t   \(diskA.writes + diskB.writes)\t    \(trains.bytesRead)\t   \((reads * 100).rounded() / 100)\t\t  \(milliseconds(took))")
    }
  }
  guard intactReads[1] <= intactReads[0] * 1.5, damagedReads[1] <= damagedReads[0] * 1.5 else {
    fail("the cost per sector grew with the device: \(intactReads) \(damagedReads)")
  }
}

// MARK: The previous kernel's panic record (BootDiagnosticSource)

/// A stopped machine whose kernel log tail is `logBytes` long. Both tails
/// are canonical end-aligned records: the benchmark measures evidence
/// validation and export, not accidental malformed-byte rejection.
struct BenchStopped: PanicSnapshots {
  var cpuCount: UInt32 = 8
  var logBytes: UInt64
  var traceBytes: UInt64 = 4032
  private let logRecord = BenchStopped.makeLogRecord()
  private let traceRecord = BenchStopped.makeTraceRecord()

  init(logBytes: UInt64) { self.logBytes = logBytes }

  private static func makeLogRecord() -> [UInt8] {
    var record = [UInt8](repeating: 0, count: Int(KernelLogWireLayout.recordBytes))
    encodeKernelLogRecord(
      KernelLogEntry(monotonicNanos: 1, category: .boot, level: .info, length: 0, truncated: false)
    ) { record[Int($0)] = $1 }
    return record
  }

  private static func makeTraceRecord() -> [UInt8] {
    var record = [UInt8](repeating: 0, count: Int(KernelTraceWireLayout.recordBytes))
    let encoded = encodeKernelTraceRecord(
      TraceRecord(monotonicNanos: 1, kind: .contextSwitch, subject: 1, value: 2)
    ) { record[Int($0)] = $1 }
    precondition(encoded)
    return record
  }

  func registerByteCount(cpu: UInt32) -> UInt32 { 264 }
  func registerByte(cpu: UInt32, offset: UInt32) -> UInt8 {
    if offset == 0 { return UInt8(truncatingIfNeeded: (cpu % 4) + 1) }
    return UInt8(truncatingIfNeeded: cpu &+ offset)
  }
  func frameCount(cpu: UInt32) -> UInt16 { 32 }
  func frame(cpu: UInt32, index: UInt16) -> UInt64 { 0xffff_8000_0000_0000 + UInt64(index) * 8 }
  func logByte(_ offset: UInt64) -> UInt8 {
    let recordBytes = KernelLogWireLayout.recordBytes
    let leading = logBytes % recordBytes
    guard offset >= leading else { return 0 }
    let index = (logBytes - offset - 1) / recordBytes
    let start = logBytes - (index + 1) * recordBytes
    return logRecord[Int(offset - start)]
  }
  func traceByte(_ offset: UInt64) -> UInt8 {
    let itemBytes = PanicTraceTailLayout.itemBytes
    let leading = traceBytes % itemBytes
    guard offset >= leading else { return 0 }
    let index = (traceBytes - offset - 1) / itemBytes
    let start = traceBytes - (index + 1) * itemBytes
    let within = offset - start
    let cpu = UInt64(cpuCount) - 1 - (index % UInt64(cpuCount))
    if within < PanicTraceTailLayout.cpuBytes {
      return UInt8(truncatingIfNeeded: cpu >> (within * 8))
    }
    return traceRecord[Int(within - PanicTraceTailLayout.cpuBytes)]
  }
}

/// Physical memory holding a memory map and a panic-record extent, counting
/// what is read of it.
final class BenchMemory {
  let mapBase: UInt64 = 0x1_0000
  let regionBase: UInt64 = 0x4000_0000
  var map: [UInt8] = []
  var region: [UInt8]
  var reads = 0
  var bytesRead = 0
  init(region: [UInt8]) { self.region = region }
}

struct BenchDirectMap: DiagnosticMemory {
  let memory: BenchMemory
  mutating func read(physical address: UInt64, into bytes: UnsafeMutableRawBufferPointer) -> Bool {
    memory.reads += 1
    memory.bytesRead += bytes.count
    let (from, base) =
      address >= memory.regionBase ? (memory.region, memory.regionBase) : (memory.map, memory.mapBase)
    guard address >= base, Int(address - base) + bytes.count <= from.count else { return false }
    let start = Int(address - base)
    bytes.copyBytes(from: from[start..<(start + bytes.count)])
    return true
  }
}

/// Validate and read out committed records of growing length, behind memory
/// maps of growing length: the cost for each record byte must not grow with
/// either.
func runDiagnosticSource() {
  print("")
  print("record bytes   map entries   memory reads   bytes read   bytes read/record byte   ms")
  var perByte: [Double] = []
  for (logBytes, mapEntries) in [(UInt64(16) << 10, 64), (UInt64(900) << 10, 4096)] {
    let capacity = Int(PanicLayout.maxBytes)
    var region = [UInt8](repeating: 0, count: capacity)
    let captured = capturePanic(
      .lockupDetected, BenchStopped(logBytes: logBytes), capacity: UInt64(capacity),
      put: { region[Int($0)] = $1 }, persist: {}, mirrorCommitted: { _ in false })
    guard captured == .ramOnly else { fail("a record of \(logBytes) log bytes was not captured") }
    let memory = BenchMemory(region: region)
    func entry(_ base: UInt64, _ length: UInt64, _ type: UInt32) -> [UInt8] {
      [base, length, UInt64(type), 0].flatMap { word in
        (0..<8).map { UInt8(truncatingIfNeeded: word >> ($0 * 8)) }
      }
    }
    // The panic-record extent is the map's last entry.
    for index in 0..<(mapEntries - 1) {
      memory.map += entry(0x10_0000 + UInt64(index) * 0x1000, 0x1000, 0)
    }
    memory.map += entry(memory.regionBase, UInt64(capacity), 9)
    var info = emptyBootInfo()
    info.mapAddress = memory.mapBase
    info.mapCount = UInt64(mapEntries)
    info.panicRecord = memory.regionBase
    let clock = ContinuousClock()
    var length: UInt64 = 0
    var mapBytes = 0
    let took = clock.measure {
      var source = BootDiagnosticSource(
        info: info, memory: BenchDirectMap(memory: memory), recoveryLog: NoDiagnosticBytes(),
        kernelDump: NoDiagnosticBytes())
      mapBytes = memory.bytesRead
      guard let size = source.size(of: .panicRecord) else { fail("the record was not found") }
      length = size
      let chunk = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
      defer { chunk.deallocate() }
      var offset: UInt64 = 0
      while offset < size {
        let count = Int(min(4096, size - offset))
        guard
          source.read(
            .panicRecord, at: offset, into: UnsafeMutableRawBufferPointer(rebasing: chunk[0..<count]))
        else { fail("the record could not be read at \(offset)") }
        guard chunk[0] == region[Int(offset)] else { fail("the record read differs at \(offset)") }
        offset += UInt64(count)
      }
    }
    guard mapBytes == mapEntries * 32 else { fail("the map was read more than once: \(mapBytes)") }
    let ratio = Double(memory.bytesRead - mapBytes) / Double(length)
    perByte.append(ratio)
    print(
      "\(length)\t       \(mapEntries)\t     \(memory.reads)\t    \(memory.bytesRead)\t      \((ratio * 100).rounded() / 100)\t\t\t\((milliseconds(took) * 10).rounded() / 10)"
    )
  }
  guard perByte[1] <= perByte[0] * 1.5 else {
    fail("the cost per record byte grew with the record: \(perByte)")
  }
}


/// A recovery log artifact whose ring is exactly full.
func inspectionLogArtifact(entries: Int) -> [UInt8] {
  var backing = [UInt8](
    repeating: 0, count: recoveryLogHeaderBytes + entries * recoveryLogEntryBytes)
  var artifact: [UInt8] = []
  backing.withUnsafeMutableBytes { memory in
    guard var log = MemoryRecoveryLog(memory: memory) else { fail("inspection log memory") }
    for index in 0..<entries {
      log.note(
        RecoveryAuditEvent(
          kind: .status, outcome: .answered, subject: UInt64(index), detail: 0x5a))
    }
    guard let count = log.byteCount() else { fail("inspection log header") }
    artifact = [UInt8](repeating: 0, count: Int(count))
    artifact.withUnsafeMutableBytes { output in
      guard log.read(at: 0, into: output) else { fail("inspection log read") }
    }
  }
  return artifact
}

func inspectionLE32(_ value: UInt32) -> [UInt8] {
  (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

/// A complete SHA-256-only crypto-agile measurement log of `entries` small
/// events. Event bytes differ so validation cannot skip them.
func inspectionMeasurementArtifact(entries: Int) -> [UInt8] {
  let banks: [UInt8] = [11, 0, 32, 0]
  let spec = Array("Spec ID Event03".utf8) + [0] + inspectionLE32(0) + [0, 2, 0, 2]
    + inspectionLE32(1) + banks + [0]
  var log = inspectionLE32(0) + inspectionLE32(3) + Array(repeating: UInt8(0), count: 20)
    + inspectionLE32(UInt32(spec.count)) + spec
  log.reserveCapacity(log.count + entries * 66)
  for index in 0..<entries {
    let seed = UInt8(truncatingIfNeeded: index)
    log += inspectionLE32(UInt32(8 + index % 2)) + inspectionLE32(13) + inspectionLE32(1)
      + [11, 0] + (0..<32).map { seed &+ UInt8($0) }
      + inspectionLE32(8) + (0..<8).map { seed &+ UInt8($0 * 3) }
  }
  return log
}

/// Rendering diagnostics is a host operation over artifacts whose size grows
/// with retained evidence. Validation may inspect every byte once and the
/// renderer may inspect entries once more, but nothing may scan history per
/// entry. Measure both growing canonical artifact formats at a sixteen-fold
/// size step; quadratic behavior would dwarf the noise of the shared host.
func runInspect() {
  print("")
  print("artifact          entries   artifact bytes   output bytes   output/input   ms/byte")
  let clock = ContinuousClock()
  var ratios: [Double] = []
  let rows: [(String, [Int], (Int) -> [UInt8], ([UInt8]) -> String?)] = [
    (
      "recovery-log", [4096, 65536], { inspectionLogArtifact(entries: $0) },
      { bytes in bytes.withUnsafeBytes { renderRecoveryLogArtifact($0) } }
    ),
    (
      "measurement-log", [4096, 65536], { inspectionMeasurementArtifact(entries: $0) },
      { bytes in bytes.withUnsafeBytes { renderMeasurementLogArtifact($0) } }
    ),
  ]
  for (name, entries, make, render) in rows {
    var perByte: [Double] = []
    for count in entries {
      let artifact = make(count)
      var rendered: String?
      let took = clock.measure { rendered = render(artifact) }
      guard let rendered else { fail("\(name) did not validate at \(count) entries") }
      let millisecondsPerByte = milliseconds(took) / Double(artifact.count)
      perByte.append(millisecondsPerByte)
      print(
        "\(name)   \(count)\t   \(artifact.count)\t    \(rendered.utf8.count)\t   \((Double(rendered.utf8.count) / Double(artifact.count) * 100).rounded() / 100)\t\(millisecondsPerByte)")
    }
    ratios.append(perByte[1] / perByte[0])
  }
  guard ratios.allSatisfy({ $0 <= 2.5 }) else {
    fail("inspection cost per byte grew with evidence size: \(ratios)")
  }
}

// `probe-media <directory> <RAM base>` and `probe-check <directory>
// <kept|erased>` serve `LiveRecoveryProbe/run.sh`; without arguments the
// benchmarks run.
let arguments = CommandLine.arguments
if arguments.count == 4, arguments[1] == "probe-media",
  let base = UInt64(arguments[3].dropFirst(arguments[3].hasPrefix("0x") ? 2 : 0), radix: 16)
{
  writeProbeMedia(directory: arguments[2], ramBase: base)
} else if arguments.count == 4, arguments[1] == "probe-check" {
  checkProbeMemory(directory: arguments[2], expect: arguments[3])
} else if arguments.count == 1 {
  run()
  runRestore()
  runRecoverBoth()
  runDiagnosticSource()
  runInspect()
  runLink()
  runSerial()
  runUsb()
  runHost()
} else {
  fail("usage: tarwin-recovery-bench [probe-media <directory> <RAM base, hexadecimal> | probe-check <directory> <kept|erased>]")
}
