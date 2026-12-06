import TRFS
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinUpdate

// The recovery program asked over its link (`RecoveryProgram.serve`, Tarwin
// §30.3). What crosses the link must stay in proportion to what is moved: a
// train fetched from the host and an export sent to it cost one byte on the
// link per byte moved plus a header per frame, whatever the size of the
// device, and a status request costs the same on any device.

/// The host: it serves train reads from memory, takes artifacts without
/// keeping them, and counts every byte in either direction.
final class BenchHost: RecoveryLink {
  var pending: [UInt8] = []
  var taken = 0
  var trains: [UInt8: BenchSource] = [:]
  var bytesToDevice: UInt64 = 0
  var bytesFromDevice: UInt64 = 0
  var trainBytes: UInt64 = 0
  var artifactBytes: UInt64 = 0
  var answer: (kind: UInt8, payload: [UInt8]) = (0, [])
  private var chunk = [UInt8](repeating: 0, count: 1 << 16)

  private func queue(_ kind: RecoveryFrameKind, _ payload: UnsafeRawBufferPointer) {
    if taken == pending.count {
      pending.removeAll(keepingCapacity: true)
      taken = 0
    }
    var header = [UInt8](repeating: 0, count: recoveryFrameHeaderBytes)
    guard header.withUnsafeMutableBytes({ writeRecoveryFrameHeader(kind, payload: payload, into: $0) })
    else { fail("frame") }
    pending.append(contentsOf: header)
    pending.append(contentsOf: payload)
  }

  func ask(_ kind: RecoveryFrameKind, _ payload: [UInt8] = []) {
    payload.withUnsafeBytes { queue(kind, $0) }
  }

  func receive(into buffer: UnsafeMutableRawBufferPointer) -> Bool {
    guard pending.count - taken >= buffer.count else { return false }
    pending.withUnsafeBytes {
      buffer.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[taken..<(taken + buffer.count)]))
    }
    taken += buffer.count
    bytesToDevice += UInt64(buffer.count)
    return true
  }

  /// The device sends each frame as one piece.
  func send(_ bytes: UnsafeRawBufferPointer) -> Bool {
    bytesFromDevice += UInt64(bytes.count)
    guard bytes.count >= recoveryFrameHeaderBytes,
      let header = readRecoveryFrameHeader(
        UnsafeRawBufferPointer(rebasing: bytes[0..<recoveryFrameHeaderBytes])),
      let kind = RecoveryFrameKind(rawValue: header.kind)
    else { return false }
    let payload = UnsafeRawBufferPointer(rebasing: bytes[recoveryFrameHeaderBytes...])
    switch kind {
    case .trainRead:
      var count = 0
      var offset: UInt64 = 0
      for index in 0..<4 { count |= Int(payload[4 + index]) << (index * 8) }
      for index in 0..<8 { offset |= UInt64(payload[8 + index]) << (UInt64(index) * 8) }
      if chunk.count < count { chunk = [UInt8](repeating: 0, count: count) }
      var got = 0
      if var source = trains[payload[0]], let artifact = TrainArtifact(rawValue: payload[1]) {
        got = chunk.withUnsafeMutableBytes {
          source.read(artifact, at: offset, into: UnsafeMutableRawBufferPointer(rebasing: $0[0..<count]))
        } ?? 0
      }
      trainBytes += UInt64(got)
      chunk.withUnsafeBytes { queue(.trainData, UnsafeRawBufferPointer(rebasing: $0[0..<got])) }
    case .artifactData:
      artifactBytes += UInt64(payload.count)
    case .artifactEnd:
      ask(.artifactVerdict, [1])
    case .artifactBegin, .artifactAbandon:
      break
    default:
      answer = (header.kind, Array(payload))
    }
    return true
  }
}

struct BenchElement: EraseDevice {
  mutating func checkCredential(_ credential: UnsafeRawBufferPointer) -> CredentialVerdict {
    .rejected
  }
  mutating func destroyKeys() -> Bool { false }
  mutating func removeCredential() -> Bool { false }
  mutating func discardUserData() -> Bool { false }
}

/// A panic record of a given size, generated as it is read.
struct BenchDiagnostics: DiagnosticSource {
  var recordBytes: UInt64 = 0
  var bytesRead: UInt64 = 0

  mutating func size(of artifact: DiagnosticArtifact) -> UInt64? {
    artifact == .panicRecord && recordBytes > 0 ? recordBytes : nil
  }

  mutating func read(
    _ artifact: DiagnosticArtifact, at offset: UInt64, into bytes: UnsafeMutableRawBufferPointer
  ) -> Bool {
    for index in 0..<bytes.count {
      bytes[index] = UInt8(truncatingIfNeeded: (offset &+ UInt64(index)) &* 31)
    }
    bytesRead += UInt64(bytes.count)
    return true
  }
}

struct BenchMachine: RecoveryMachine {
  var authority = BenchAuthority()
  var drivers = NoDrivers()
  var images: TrfsSlotImages<CountingDisk>
  var snapshots: TrfsSlotVolumes<CountingDisk>
  var bootSets: BenchSlotBootSets
  var slots: BenchSlots
  var element = BenchElement()
  var diagnostics = BenchDiagnostics()
  var carried = NoCarriedTrains()
  var audit = DiscardingRecoveryAudit()
}

func runLink() {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 8)
  let sector = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<4096])
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let frameBytes = (1 << 16) + 80
  let frame = UnsafeMutableRawBufferPointer.allocate(byteCount: frameBytes, alignment: 8)
  let clock = ContinuousClock()
  print("")
  print("recovery program over its link, payloads of \(frameBytes - 80) bytes")
  print(
    "image sectors   train bytes   link bytes   link/train   status us   status link bytes   status reads")
  var perTrainByte: [Double] = []
  var statusBytes: [UInt64] = []
  for directories in [8, 64] {
    let forA = makeTrain(directories: directories, slot: .a, scratch: scratch)
    let forB = makeTrain(directories: directories, slot: .b, scratch: scratch)
    let staging = UnsafeMutableRawBufferPointer.allocate(
      byteCount: max(forA.stagingBytes, forB.stagingBytes), alignment: 8)
    defer { staging.deallocate() }
    let work = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: systemScrubWorkWords(entries: directories * 17 + 1))
    defer { work.deallocate() }
    let diskA = forA.volume(damaged: false)
    let diskB = forB.volumeWithADamagedFile()
    guard
      let images = TrfsSlotImages(a: diskA, b: diskB, scratch: sector, page: page, work: work),
      let volumes = TrfsSlotVolumes(a: diskA, b: diskB, scratch: sector)
    else { fail("device") }
    let machine = BenchMachine(
      images: images, snapshots: volumes,
      bootSets: BenchSlotBootSets(
        a: BenchBootSets(archive: forA.archive, signature: forA.detached),
        b: BenchBootSets(archive: forB.archive, signature: forB.detached)),
      slots: BenchSlots(
        configuration: ProtectedSlotConfiguration(
          active: 0, a: SlotState(tries: 0, confirmed: false),
          b: SlotState(tries: 0, confirmed: false), recoveryRequested: false)))
    let host = BenchHost()
    host.trains = [0: forA.source, 1: forB.source]
    guard
      var program = RecoveryProgram(
        bootSlot: .recovery, image: .release, machine: machine, link: host, staging: staging,
        frame: frame)
    else { fail("program") }

    host.ask(.recover)
    guard program.serve() == .answered(.recover),
      host.answer.kind == RecoveryFrameKind.recoverAnswer.rawValue,
      host.answer.payload[0] == 0, host.answer.payload[4] == 0, host.answer.payload[12] == 1
    else { fail("recover over the link: \(host.answer)") }
    guard diskA.writes == 0, host.trainBytes > 0 else { fail("the intact slot or no train") }
    let link = host.bytesToDevice + host.bytesFromDevice
    let ratio = Double(link) / Double(host.trainBytes)
    perTrainByte.append(ratio)

    // Status, on a device of this size.
    let readsBefore = diskA.reads + diskB.reads
    let linkBefore = host.bytesToDevice + host.bytesFromDevice
    let rounds = 20_000
    let took = clock.measure {
      for _ in 0..<rounds {
        host.ask(.status)
        guard program.serve() == .answered(.status) else { fail("status") }
      }
    }
    let each = (host.bytesToDevice + host.bytesFromDevice - linkBefore) / UInt64(rounds)
    let reads = diskA.reads + diskB.reads - readsBefore
    guard reads == 0 else { fail("status read the slots' volumes") }
    statusBytes.append(each)
    let micro = milliseconds(took) * 1000 / Double(rounds)
    print(
      "\(forA.sectors + forB.sectors)\t\t\(host.trainBytes)\t      \(link)\t   \((ratio * 1000).rounded() / 1000)\t\((micro * 100).rounded() / 100)\t    \(each)\t\t\t\(reads)")
  }
  guard perTrainByte[1] <= perTrainByte[0] * 1.05, perTrainByte[1] < 1.1 else {
    fail("the link's cost per train byte grew with the device: \(perTrainByte)")
  }
  guard statusBytes[0] == statusBytes[1] else { fail("status cost grew: \(statusBytes)") }

  // An export of growing size.
  print("")
  print("record bytes   link bytes   link/record byte   source bytes read   MiB/s")
  var perRecordByte: [Double] = []
  let forA = makeTrain(directories: 8, slot: .a, scratch: scratch)
  let work = UnsafeMutableBufferPointer<UInt64>.allocate(
    capacity: systemScrubWorkWords(entries: 8 * 17 + 1))
  let staging = UnsafeMutableRawBufferPointer.allocate(byteCount: forA.stagingBytes, alignment: 8)
  for recordBytes: UInt64 in [1 << 20, 16 << 20, 128 << 20] {
    let disk = forA.volume(damaged: false)
    guard
      let images = TrfsSlotImages(a: disk, b: disk, scratch: sector, page: page, work: work),
      let volumes = TrfsSlotVolumes(a: disk, b: disk, scratch: sector)
    else { fail("device") }
    var machine = BenchMachine(
      images: images, snapshots: volumes,
      bootSets: BenchSlotBootSets(
        a: BenchBootSets(archive: forA.archive, signature: forA.detached),
        b: BenchBootSets(archive: forA.archive, signature: forA.detached)),
      slots: BenchSlots(
        configuration: ProtectedSlotConfiguration(
          active: 0, a: SlotState(tries: 0, confirmed: false),
          b: SlotState(tries: 0, confirmed: false), recoveryRequested: false)))
    machine.diagnostics.recordBytes = recordBytes
    let host = BenchHost()
    guard
      var program = RecoveryProgram(
        bootSlot: .recovery, image: .release, machine: machine, link: host, staging: staging,
        frame: frame)
    else { fail("program") }
    host.ask(.export)
    var served = RecoveryServed.linkLost
    let took = clock.measure { served = program.serve() }
    guard served == .answered(.export), host.answer.payload.count == 4,
      host.answer.payload[0] & 1 == 1, host.answer.payload[3] == 0,
      host.artifactBytes >= recordBytes
    else { fail("export over the link: \(served) \(host.answer)") }
    let link = host.bytesToDevice + host.bytesFromDevice
    let ratio = Double(link) / Double(recordBytes)
    perRecordByte.append(ratio)
    // Each byte is read from the device once: nothing is buffered and reread.
    guard program.machine.diagnostics.bytesRead == recordBytes else {
      fail("the record was read \(program.machine.diagnostics.bytesRead) bytes for \(recordBytes)")
    }
    let rate = Double(recordBytes) / 1_048_576 / (milliseconds(took) / 1000)
    print(
      "\(recordBytes)\t  \(link)\t  \((ratio * 10000).rounded() / 10000)\t\t  \(program.machine.diagnostics.bytesRead)\t\t\((rate * 10).rounded() / 10)")
  }
  guard perRecordByte.last! <= perRecordByte.first!, perRecordByte.last! < 1.01 else {
    fail("the link's cost per exported byte grew with the export: \(perRecordByte)")
  }
}
