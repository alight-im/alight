import Foundation
import TRFS
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinRecoveryHost
import TarwinUpdate

// The host's end of the cable (`RecoveryHost`, Tarwin §30.3) against the
// recovery program, each on its end of a socket pair. What the host costs
// must stay in proportion to what is moved: a restoration costs one byte on
// the cable per byte of train plus a header per frame and the host reads each
// train byte once; an export costs one byte per byte exported and the host
// hands each byte to its store once, whatever the size.

#if canImport(Darwin)
  private let streamSocket = SOCK_STREAM
#else
  private let streamSocket = Int32(SOCK_STREAM.rawValue)
#endif

/// The device: the program serving its end of the pair on its own thread
/// until the host's end closes.
final class BenchDevice: @unchecked Sendable {
  var program: RecoveryProgram<BenchMachine, FileDescriptorStream>
  private let deviceEnd: Int32
  private var hostEnd: Int32
  private let finished = DispatchSemaphore(value: 0)

  init(
    machine: BenchMachine, staging: UnsafeMutableRawBufferPointer,
    frame: UnsafeMutableRawBufferPointer
  ) {
    var ends: [Int32] = [0, 0]
    guard socketpair(AF_UNIX, streamSocket, 0, &ends) == 0 else { fail("socket pair") }
    deviceEnd = ends[0]
    hostEnd = ends[1]
    guard
      let made = RecoveryProgram(
        bootSlot: .recovery, image: .release, machine: machine,
        link: FileDescriptorStream(descriptor: deviceEnd, waitMilliseconds: 100),
        staging: staging, frame: frame)
    else { fail("program") }
    program = made
  }

  func start() -> FileDescriptorStream {
    Thread.detachNewThread { [self] in
      while !program.link.ended { _ = program.serve() }
      finished.signal()
    }
    return FileDescriptorStream(descriptor: hostEnd, waitMilliseconds: 60_000)
  }

  /// Close the host's end and wait for the program to see it.
  func stop() {
    close(hostEnd)
    finished.wait()
    close(deviceEnd)
  }
}

/// Each slot's train from memory, counting what the host reads of it.
struct BenchHostTrains: HostTrainSource {
  var trains: [UInt8: BenchSource]
  var bytesRead: UInt64 = 0

  mutating func read(
    _ artifact: TrainArtifact, slot: UInt8, at offset: UInt64,
    into buffer: UnsafeMutableRawBufferPointer
  ) -> Int? {
    guard var source = trains[slot] else { return 0 }
    let count = source.read(artifact, at: offset, into: buffer)
    bytesRead += UInt64(count ?? 0)
    return count
  }
}

/// A store that keeps every artifact and none of its bytes.
struct BenchStore: HostArtifactStore {
  var bytesWritten: UInt64 = 0
  var kept = 0

  mutating func begin(_ artifact: DiagnosticArtifact, size: UInt64) -> Bool { true }
  mutating func write(_ bytes: UnsafeRawBufferPointer) -> Bool {
    bytesWritten += UInt64(bytes.count)
    return true
  }
  mutating func keep(_ artifact: DiagnosticArtifact) -> Bool {
    kept += 1
    return true
  }
  mutating func discard(_ artifact: DiagnosticArtifact) {}
}

func runHost() {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 8)
  let sector = UnsafeMutableRawBufferPointer(rebasing: scratch[0..<4096])
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let frameBytes = (1 << 16) + 80
  let frame = UnsafeMutableRawBufferPointer.allocate(byteCount: frameBytes, alignment: 8)
  let clock = ContinuousClock()
  let noState = ProtectedSlotConfiguration(
    active: 0, a: SlotState(tries: 0, confirmed: false),
    b: SlotState(tries: 0, confirmed: false), recoveryRequested: false)

  print("")
  print("recovery host over a socket pair, payloads of \(frameBytes - 80) bytes")
  print(
    "image sectors   train bytes   host read   cable bytes   cable/train   MiB/s   status us   status cable bytes")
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
    let device = BenchDevice(
      machine: BenchMachine(
        images: images, snapshots: volumes,
        bootSets: BenchSlotBootSets(
          a: BenchBootSets(archive: forA.archive, signature: forA.detached),
          b: BenchBootSets(archive: forB.archive, signature: forB.detached)),
        slots: BenchSlots(configuration: noState)),
      staging: staging, frame: frame)
    var host = RecoveryHost(stream: device.start())
    var trains = BenchHostTrains(trains: [0: forA.source, 1: forB.source])
    let trainBytes = UInt64(forB.source.objects.values.reduce(0) { $0 + $1.count })

    var outcome: HostRecovery?
    let took = clock.measure { outcome = try? host.recover(trains: &trains) }
    guard case .finished(a: .repaired, b: .restored, next: _, slotStateRebuilt: _)? = outcome
    else { fail("recover through the host: \(String(describing: outcome))") }
    // The intact slot's train is not read, and the damaged slot's is read
    // once: nothing is fetched twice.
    guard diskA.writes == 0, trains.bytesRead > 0, trains.bytesRead <= trainBytes else {
      fail("the host read \(trains.bytesRead) train bytes of \(trainBytes)")
    }
    let cable = host.bytesSent + host.bytesReceived
    let ratio = Double(cable) / Double(trains.bytesRead)
    perTrainByte.append(ratio)
    let rate = Double(trains.bytesRead) / 1_048_576 / (milliseconds(took) / 1000)

    let before = host.bytesSent + host.bytesReceived
    let rounds = 5_000
    let statusTook = clock.measure {
      for _ in 0..<rounds {
        guard (try? host.readStatus()) != nil else { fail("status through the host") }
      }
    }
    let each = (host.bytesSent + host.bytesReceived - before) / UInt64(rounds)
    statusBytes.append(each)
    let micro = milliseconds(statusTook) * 1000 / Double(rounds)
    device.stop()
    print(
      "\(forA.sectors + forB.sectors)\t\t\(trainBytes)\t      \(trains.bytesRead)\t  \(cable)\t\((ratio * 1000).rounded() / 1000)\t      \((rate * 10).rounded() / 10)\t  \((micro * 100).rounded() / 100)\t      \(each)")
  }
  guard perTrainByte[1] <= perTrainByte[0] * 1.05, perTrainByte[1] < 1.1 else {
    fail("the cable's cost per train byte grew with the device: \(perTrainByte)")
  }
  guard statusBytes[0] == statusBytes[1] else { fail("status cost grew: \(statusBytes)") }

  print("")
  print("record bytes   cable bytes   cable/record byte   store bytes   MiB/s")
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
      slots: BenchSlots(configuration: noState))
    machine.diagnostics.recordBytes = recordBytes
    let device = BenchDevice(machine: machine, staging: staging, frame: frame)
    var host = RecoveryHost(stream: device.start())
    var store = BenchStore()
    var report: HostExport?
    let took = clock.measure { report = try? host.export(into: &store) }
    guard let report, report.contains(report.kept, .panicRecord), report.failed == 0 else {
      fail("export through the host: \(String(describing: report))")
    }
    let cable = host.bytesSent + host.bytesReceived
    device.stop()
    // Each byte is read from the device once and handed to the store once.
    guard device.program.machine.diagnostics.bytesRead == recordBytes,
      store.bytesWritten >= recordBytes, store.bytesWritten < recordBytes + (1 << 20)
    else {
      fail("the record of \(recordBytes) bytes was stored as \(store.bytesWritten)")
    }
    let ratio = Double(cable) / Double(store.bytesWritten)
    perRecordByte.append(ratio)
    let rate = Double(recordBytes) / 1_048_576 / (milliseconds(took) / 1000)
    print(
      "\(recordBytes)\t  \(cable)\t  \((ratio * 10000).rounded() / 10000)\t\t  \(store.bytesWritten)\t  \((rate * 10).rounded() / 10)")
  }
  guard perRecordByte.last! <= perRecordByte.first!, perRecordByte.last! < 1.01 else {
    fail("the cable's cost per exported byte grew with the export: \(perRecordByte)")
  }
}
