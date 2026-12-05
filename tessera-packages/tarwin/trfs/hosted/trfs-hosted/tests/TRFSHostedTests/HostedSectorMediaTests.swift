#if os(macOS)
import Darwin
#else
import Glibc
#endif
import TRFS
import TarwinBlockHosted
import TarwinDevice
import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS
import XCTest

@testable import TRFSHosted

private final class NoShares: ReadOnlyShares {
  func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? { nil }
  func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool { false }
}

private enum HotplugEvent: Equatable {
  case start(epoch: UInt64, incarnation: UInt64, ordinal: UInt64)
  case stop(epoch: UInt64, reason: HostedRemovableHotplugStopReason)
}

private final class HotplugEvents {
  var values: [HotplugEvent] = []
}

private final class WorkerShares: @unchecked Sendable {
  private let lock = NSLock()
  private var storedOutput: [UInt8] = []

  func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? { nil }

  func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool {
    guard share == 2, bytes.count <= capacity else { return false }
    lock.lock()
    storedOutput = bytes
    lock.unlock()
    return true
  }

  func output() -> [UInt8] {
    lock.lock()
    defer { lock.unlock() }
    return storedOutput
  }
}

private final class HotplugRingMemory {
  private var raws: [UnsafeMutableRawBufferPointer] = []

  func endpoints() -> HostedRemovableRingEndpoints? {
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    guard let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64),
      let requests = mapping.endpoint(completion: false, producer: false),
      let replies = mapping.endpoint(completion: true, producer: true)
    else {
      raw.deallocate()
      return nil
    }
    raws.append(raw)
    return HostedRemovableRingEndpoints(requests: requests, replies: replies)
  }

  func releaseAll() {
    for raw in raws { raw.deallocate() }
    raws.removeAll()
  }
}

/// Issue one statistics request through an in-process composition and wait
/// for its reply. Returning the reply rather than asserting inside the helper
/// lets each test decide which incarnation and epoch it expects.
private func statisticsReply(
  service: HostedRemovableInProcess, ordinal: UInt64, id: UInt64
) -> FsReply? {
  let request = FsRecord(
    op: .statFileSystem, id: id, node: 1, other: 0, offset: 0,
    input: 0, output: 2, inputBytes: 0, outputBytes: 64)
  guard case .transferred? = service.pushClient(ordinal: ordinal, record: request.record())
  else { return nil }
  for _ in 0..<1000 {
    var wire = RingRecord()
    if case .transferred? = service.popClient(ordinal: ordinal, into: &wire),
      let answer = FsReply(record: wire)
    {
      return answer
    }
    usleep(1000)
  }
  return nil
}

/// Wait for one server worker's own terminal protocol end. The composition
/// deliberately does not convert that end into a healthy detach by itself;
/// the test chooses whether to withdraw it explicitly or let the next client
/// access do so.
private func terminalServerEnd(
  service: HostedRemovableInProcess, ordinal: UInt64
) -> HostedRemovableServerWorkerEnd? {
  for _ in 0..<1000 {
    if case .ended(let end) = service.serverState(ordinal: ordinal) { return end }
    usleep(1000)
  }
  return nil
}

final class HostedSectorMediaTests: XCTestCase {
  var dir = ""
  override func setUp() { dir = tempDir() }
  override func tearDown() { removeTree(dir) }

  func testWholeSectorsRoundTripThroughAReopenedHostedImage() throws {
    let path = dir + "/sectors.img"
    let written = [UInt8](0..<16).flatMap { seed in
      [UInt8](repeating: UInt8(seed * 17), count: 256)
    }
    do {
      let device = try HostedBlockDevice.create(path: path, blocks: 4)
      var media = HostedBlockSectorMedia(device: device)
      XCTAssertEqual(media.sectorBytes, 4096)
      XCTAssertEqual(media.sectorCount, 4)
      XCTAssertTrue(media.writeSector(2, bytes: written[...]))
      XCTAssertTrue(media.flush())
      XCTAssertEqual(media.readSector(2), written)
    }

    let reopened = try HostedBlockDevice.open(path: path)
    let media = HostedBlockSectorMedia(device: reopened)
    XCTAssertEqual(media.readSector(2), written)
    XCTAssertEqual(media.readSector(3), [UInt8](repeating: 0, count: 4096))
  }

  func testByteRangeWritesMergeOnlyPartialHostedSectors() throws {
    let path = dir + "/bytes.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 4)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    var initial = [UInt8](repeating: 0, count: 8192)
    for index in initial.indices { initial[index] = UInt8(truncatingIfNeeded: index / 16) }
    XCTAssertTrue(media.write(at: 0, bytes: initial))

    let replacement = [UInt8](repeating: 0xa5, count: 3000)
    XCTAssertTrue(media.write(at: 1000, bytes: replacement))
    var expected = initial
    expected.replaceSubrange(1000..<4000, with: replacement)
    XCTAssertEqual(media.read(at: 0, count: 8192), expected)
    XCTAssertTrue(media.flush())
  }

  func testHostedPartitionWindowIsConfinedToItsByteRange() throws {
    let path = dir + "/partition.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 4)
    let sectors = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    var window = VolumeMediaWindow(medium: sectors, offset: 4096, byteCount: 4096)!
    let byte = [UInt8(0x5c)]
    XCTAssertTrue(window.write(at: 4095, bytes: byte))
    XCTAssertFalse(window.write(at: 4096, bytes: byte))
    XCTAssertEqual(window.read(at: 4095, count: 1), byte)
    XCTAssertNil(window.read(at: 4096, count: 1))
  }

  /// A minimal empty FAT volume, written as bytes over the hosted sector
  /// medium. Its first allocation-table entries carry the media descriptor
  /// and the format's clean state; every other root and data byte is the zero
  /// state of the fresh hosted image. The default geometry is FAT12, while
  /// 4,200 sectors with a 17-sector allocation table is the FAT16 fixture.
  private func writeEmptyFat(
    to media: inout SectorVolumeMedia<HostedBlockSectorMedia>, at: UInt64 = 0,
    totalSectors: Int = 100, fatSectors: Int = 1
  ) {
    func put(_ bytes: inout [UInt8], _ at: Int, _ value: Int, _ count: Int) {
      for index in 0..<count {
        bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8))
      }
    }
    var boot = [UInt8](repeating: 0, count: 512)
    boot[0] = 0xeb
    boot[1] = 0x3c
    boot[2] = 0x90
    put(&boot, 11, 512, 2)
    boot[13] = 1
    put(&boot, 14, 1, 2)
    boot[16] = 1
    put(&boot, 17, 16, 2)
    put(&boot, 19, totalSectors, 2)
    boot[21] = 0xf8
    put(&boot, 22, fatSectors, 2)
    boot[510] = 0x55
    boot[511] = 0xaa
    XCTAssertTrue(media.write(at: at, bytes: boot))
    var table = [UInt8](repeating: 0, count: 512)
    table[0] = 0xf8
    table[1] = 0xff
    table[2] = 0xff
    let dataSectors = totalSectors - fatSectors - 2
    if dataSectors >= 4085 { table[3] = 0xff }
    XCTAssertTrue(media.write(at: at + 512, bytes: table))
  }

  func testWritableFatServerMountsAVolumeOnTheHostedBlockImage() throws {
    let path = dir + "/fat.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 16)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat(to: &media)

    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    let requests = mapping.endpoint(completion: false, producer: false)!
    let replies = mapping.endpoint(completion: true, producer: true)!
    guard var server = HostedRemovableServer.fat(
      device: device, epoch: 17, requests: requests, replies: replies)
    else {
      XCTFail("a valid FAT12 volume on a hosted image did not mount")
      return
    }
    var shares = NoShares()
    XCTAssertEqual(
      server.step(shares: &shares, signalSpace: {}, signalReply: {}), .waitRequest)
  }

  private func writeMBR(
    to media: inout SectorVolumeMedia<HostedBlockSectorMedia>, entries: [(UInt8, UInt32, UInt32)]
  ) {
    func put32(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) {
      for index in 0..<4 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }
    var sector = media.read(at: 0, count: 512) ?? [UInt8](repeating: 0, count: 512)
    for (index, entry) in entries.prefix(4).enumerated() {
      let at = 446 + index * 16
      sector[at + 4] = entry.0
      put32(&sector, at + 8, entry.1)
      put32(&sector, at + 12, entry.2)
    }
    sector[510] = 0x55
    sector[511] = 0xaa
    XCTAssertTrue(media.write(at: 0, bytes: sector))
  }

  private func requestStatistics<H>(
    server: inout FsRequestServer<H>, kernel: inout FsRingSession, shares: inout Shares
  ) -> FsVolumeStatistics? {
    let pending = kernel.submit(
      .statFileSystem, node: VolumeNode(volume: 9, node: 1),
      other: VolumeNode(volume: 0, node: 0), offset: 0,
      input: 0, inputBytes: 0, output: 2, outputBytes: 64,
      resolveShare: { id in
        FsShare(volume: 9, id: id, backing: 10, offset: id * 100, length: 64, writable: true)
      })
    guard case .ring(.transferred) = pending else {
      XCTFail("the statistics request did not reach the ring")
      return nil
    }
    guard server.step(shares: &shares, signalSpace: {}, signalReply: {}) == .replied,
      kernel.poll(signalSpace: {}, revoke: { _ in false }, deliver: { _, _ in }) == .retiring
    else {
      XCTFail("the removable server did not answer statistics")
      return nil
    }
    var status: FsStatus?
    var produced: UInt32 = 0
    guard kernel.poll(
      signalSpace: {}, revoke: { _ in true },
      deliver: { _, reply in
        status = reply.status
        produced = reply.produced
      }) == .completed,
      status == .ok, produced == 64
    else {
      XCTFail("the statistics completion did not retire")
      return nil
    }
    return FsVolumeStatistics(bytes: shares.output)
  }

  func testAutomaticServerMountsTheFATPartitionOfAnMBRHostedImage() throws {
    let path = dir + "/partitioned-fat.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 16)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat(to: &media, at: 4096)
    writeMBR(to: &media, entries: [(0x0b, 1, 13)])

    let probed = HostedRemovableProbe.volumes(device: device)
    XCTAssertEqual(probed.map(\.format), [.fat])
    XCTAssertEqual(probed.first?.range.source, .mbr(1))
    XCTAssertEqual(probed.first?.range.offset, 4096)

    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    let requests = mapping.endpoint(completion: false, producer: false)!
    let replies = mapping.endpoint(completion: true, producer: true)!
    guard let mounted = HostedRemovableServer.mount(
      device: device, epoch: 17, requests: requests, replies: replies)
    else {
      XCTFail("a valid FAT partition did not mount automatically")
      return
    }
    XCTAssertEqual(mounted.format, .fat)
  }

  func testExactVolumeMountSelectsTheSecondMBRPartition() throws {
    let path = dir + "/two-partitions.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 32)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat(to: &media, at: 4096, totalSectors: 100)
    writeEmptyFat(to: &media, at: 15 * 4096, totalSectors: 80)
    writeMBR(to: &media, entries: [(0x0b, 1, 13), (0x0c, 15, 13)])

    let probed = HostedRemovableProbe.volumes(device: device)
    XCTAssertEqual(probed.map(\.format), [.fat, .fat])
    XCTAssertEqual(probed.map(\.range.source), [.mbr(1), .mbr(2)])
    let second = try XCTUnwrap(probed.last)

    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 8)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var kernel = FsRingSession(
      volume: 9, epoch: 17, slots: slots,
      requests: mapping.endpoint(completion: false, producer: true)!,
      replies: mapping.endpoint(completion: true, producer: false)!)!
    var shares = Shares()
    guard let mounted = HostedRemovableServer.mount(
      device: device, volume: second, epoch: 17,
      requests: mapping.endpoint(completion: false, producer: false)!,
      replies: mapping.endpoint(completion: true, producer: true)!)
    else {
      XCTFail("an exact valid second partition did not mount")
      return
    }

    var statistics: FsVolumeStatistics?
    switch mounted {
    case .fat(var server):
      statistics = requestStatistics(server: &server, kernel: &kernel, shares: &shares)
    case .exFat(var server):
      statistics = requestStatistics(server: &server, kernel: &kernel, shares: &shares)
    }
    XCTAssertEqual(statistics?.totalBlocks, 77)
  }

  func testBatchLauncherStartsEveryValidPartitionInDiskOrder() throws {
    let path = dir + "/batch-partitions.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 32)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat(to: &media, at: 4096, totalSectors: 100)
    writeEmptyFat(to: &media, at: 15 * 4096, totalSectors: 80)
    writeMBR(to: &media, entries: [(0x0b, 1, 13), (0x0c, 15, 13)])

    var raws: [UnsafeMutableRawBufferPointer] = []
    var mappings: [IoRingMapping] = []
    var slabBuffers: [UnsafeMutableBufferPointer<FsPendingSlot>] = []
    for _ in 0..<2 {
      let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
      raws.append(raw)
      mappings.append(IoRingMapping(initializing: raw, count: 64, stride: 64)!)
      let slab = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 8)
      slab.initialize(repeating: FsPendingSlot())
      slabBuffers.append(slab)
    }
    defer {
      for slab in slabBuffers { slab.deallocate() }
      for raw in raws { raw.deallocate() }
    }

    var endpointIndex = 0
    var sources: [RemovableVolumeRange.Source] = []
    var totals: [UInt64] = []
    let epochs: [UInt64] = [41, 42]
    let report = try XCTUnwrap(
      HostedRemovableServer.mountEach(
        device: device,
        epoch: { volume in volume.range.source == .mbr(1) ? epochs[0] : epochs[1] },
        endpoints: { _ in
          let mapping = mappings[endpointIndex]
          endpointIndex += 1
          return HostedRemovableRingEndpoints(
            requests: mapping.endpoint(completion: false, producer: false)!,
            replies: mapping.endpoint(completion: true, producer: true)!)
        },
        start: { volume, mounted in
          let index = sources.count
          sources.append(volume.range.source)
          let mapping = mappings[index]
          var kernel = FsRingSession(
            volume: 9, epoch: epochs[index], slots: slabBuffers[index],
            requests: mapping.endpoint(completion: false, producer: true)!,
            replies: mapping.endpoint(completion: true, producer: false)!)!
          var shares = Shares()
          let statistics: FsVolumeStatistics?
          switch mounted {
          case .fat(var server):
            statistics = requestStatistics(server: &server, kernel: &kernel, shares: &shares)
          case .exFat(var server):
            statistics = requestStatistics(server: &server, kernel: &kernel, shares: &shares)
          }
          guard let statistics else { return false }
          totals.append(statistics.totalBlocks)
          return true
        }))

    XCTAssertEqual(sources, [.mbr(1), .mbr(2)])
    XCTAssertEqual(totals, [97, 77])
    XCTAssertEqual(report, HostedRemovableLaunchReport(candidates: 2, started: 2, failures: []))
  }

  func testBatchLauncherValidatesAVolumeBeforeAllocatingItsRing() throws {
    let path = dir + "/invalid-batch-partition.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 16)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat(to: &media, at: 4096, totalSectors: 120)
    writeMBR(to: &media, entries: [(0x0b, 1, 13)])
    let volume = try XCTUnwrap(HostedRemovableProbe.volumes(device: device).first)

    var endpointCalls = 0
    let report = try XCTUnwrap(
      HostedRemovableServer.mountEach(
        device: device,
        epoch: { _ in 17 },
        endpoints: { _ in
          endpointCalls += 1
          return nil
        },
        start: { _, _ in true }))

    XCTAssertEqual(endpointCalls, 0)
    XCTAssertEqual(
      report.failures,
      [HostedRemovableLaunchFailure(volume: volume, reason: .invalidVolume)])
  }

  func testExactVolumeMountRefusesAChangedIdentity() throws {
    let path = dir + "/identity-partition.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 16)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat(to: &media, at: 4096)
    writeMBR(to: &media, entries: [(0x0b, 1, 13)])
    let probed = try XCTUnwrap(HostedRemovableProbe.volumes(device: device).first)
    let wrongFormat = HostedRemovableVolume(range: probed.range, format: .exFat)

    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    let requests = mapping.endpoint(completion: false, producer: false)!
    let replies = mapping.endpoint(completion: true, producer: true)!
    if case .some = HostedRemovableServer.mount(
      device: device, volume: wrongFormat, epoch: 17, requests: requests, replies: replies)
    {
      XCTFail("a changed file-system identity mounted")
    }
  }

  func testAutomaticServerDoesNotFallThroughAMalformedMBRToWholeMediaBytes() throws {
    let path = dir + "/malformed-partitioned-fat.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 16)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat(to: &media)
    writeMBR(to: &media, entries: [(0x0b, 1, 8), (0x0c, 7, 8)])

    XCTAssertEqual(HostedRemovableProbe.volumes(device: device), [])
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    let requests = mapping.endpoint(completion: false, producer: false)!
    let replies = mapping.endpoint(completion: true, producer: true)!
    if case .some = HostedRemovableServer.mount(
      device: device, epoch: 17, requests: requests, replies: replies)
    {
      XCTFail("overlapping MBR partitions exposed the whole medium as FAT")
    }
  }

  func testRemovableServerRefusesABlankHostedImage() throws {
    let path = dir + "/blank.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 4)
    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    let fatRequests = mapping.endpoint(completion: false, producer: false)!
    let fatReplies = mapping.endpoint(completion: true, producer: true)!
    if case .some = HostedRemovableServer.fat(
      device: device, epoch: 17, requests: fatRequests, replies: fatReplies)
    {
      XCTFail("a blank image mounted as FAT")
    }

    let exFatRequests = mapping.endpoint(completion: false, producer: false)!
    let exFatReplies = mapping.endpoint(completion: true, producer: true)!
    if case .some = HostedRemovableServer.exFat(
      device: device, epoch: 17, requests: exFatRequests, replies: exFatReplies)
    {
      XCTFail("a blank image mounted as exFAT")
    }
  }

  private func twoPartitionDevice(_ path: String) throws -> HostedBlockDevice {
    let device = try HostedBlockDevice.create(path: path, blocks: 32)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat(to: &media, at: 4096, totalSectors: 100)
    writeEmptyFat(to: &media, at: 15 * 4096, totalSectors: 80)
    writeMBR(to: &media, entries: [(0x0b, 1, 13), (0x0c, 15, 13)])
    return device
  }

  private func hotplug(
    memory: HotplugRingMemory,
    events: HotplugEvents
  ) -> HostedRemovableHotplug {
    var nextEpoch: UInt64 = 100
    return HostedRemovableHotplug(
      epoch: { _ in
        nextEpoch += 1
        return nextEpoch
      },
      endpoints: { _ in memory.endpoints() },
      start: { launch, _ in
        events.values.append(
          .start(epoch: launch.epoch, incarnation: launch.incarnation, ordinal: launch.ordinal))
        return true
      },
      stop: { launch, reason in
        events.values.append(.stop(epoch: launch.epoch, reason: reason))
      })
  }

  func testHotplugAttachStartsEveryPartitionOnce() throws {
    let device = try twoPartitionDevice(dir + "/hotplug.img")
    let memory = HotplugRingMemory()
    defer { memory.releaseAll() }
    let events = HotplugEvents()
    let supervisor = hotplug(memory: memory, events: events)

    let cycle = try XCTUnwrap(supervisor.attach(device: device))
    XCTAssertEqual(cycle.launch, HostedRemovableLaunchReport(candidates: 2, started: 2, failures: []))
    XCTAssertEqual(supervisor.activeLaunches.map(\.epoch), [101, 102])
    XCTAssertEqual(
      events.values,
      [
        .start(epoch: 101, incarnation: 1, ordinal: 1),
        .start(epoch: 102, incarnation: 1, ordinal: 2),
      ])
    XCTAssertNil(supervisor.attach(device: device))
    XCTAssertEqual(supervisor.activeLaunches.count, 2)
  }

  func testHotplugDetachStopsReverseOrderExactlyOnce() throws {
    let device = try twoPartitionDevice(dir + "/hotplug-detach.img")
    let memory = HotplugRingMemory()
    defer { memory.releaseAll() }
    let events = HotplugEvents()
    let supervisor = hotplug(memory: memory, events: events)
    _ = try XCTUnwrap(supervisor.attach(device: device))
    events.values.removeAll()

    let stopped = try XCTUnwrap(supervisor.detach())

    XCTAssertEqual(stopped.map(\.epoch), [102, 101])
    XCTAssertEqual(
      events.values,
      [
        .stop(epoch: 102, reason: .mediumRemoved),
        .stop(epoch: 101, reason: .mediumRemoved),
      ])
    XCTAssertTrue(supervisor.activeLaunches.isEmpty)
    XCTAssertNil(supervisor.detach())
    XCTAssertEqual(events.values.count, 2)
  }

  func testHotplugChangeStopsBeforeRescanningEvenIdenticalBytes() throws {
    let device = try twoPartitionDevice(dir + "/hotplug-change.img")
    let memory = HotplugRingMemory()
    defer { memory.releaseAll() }
    let events = HotplugEvents()
    let supervisor = hotplug(memory: memory, events: events)
    _ = try XCTUnwrap(supervisor.attach(device: device))
    events.values.removeAll()

    let cycle = try XCTUnwrap(supervisor.change(device: device))

    XCTAssertEqual(cycle.incarnation, 2)
    XCTAssertEqual(cycle.stopped.map(\.epoch), [102, 101])
    XCTAssertEqual(cycle.stopReason, .mediumChanged)
    XCTAssertEqual(cycle.launch?.started, 2)
    XCTAssertEqual(
      events.values,
      [
        .stop(epoch: 102, reason: .mediumChanged),
        .stop(epoch: 101, reason: .mediumChanged),
        .start(epoch: 103, incarnation: 2, ordinal: 3),
        .start(epoch: 104, incarnation: 2, ordinal: 4),
      ])
  }

  func testHotplugRefusesRepeatedEpochsBeforeConsumingTheirRing() throws {
    let device = try twoPartitionDevice(dir + "/hotplug-epochs.img")
    let memory = HotplugRingMemory()
    defer { memory.releaseAll() }
    let events = HotplugEvents()
    var endpointCalls = 0
    let supervisor = HostedRemovableHotplug(
      epoch: { _ in 77 },
      endpoints: { _ in
        endpointCalls += 1
        return memory.endpoints()
      },
      start: { launch, _ in
        events.values.append(
          .start(epoch: launch.epoch, incarnation: launch.incarnation, ordinal: launch.ordinal))
        return true
      },
      stop: { launch, reason in
        events.values.append(.stop(epoch: launch.epoch, reason: reason))
      })

    let cycle = try XCTUnwrap(supervisor.attach(device: device))

    XCTAssertEqual(cycle.launch?.started, 1)
    XCTAssertEqual(cycle.launch?.failures.map(\.reason), [.invalidEpoch])
    XCTAssertEqual(endpointCalls, 1)
    XCTAssertEqual(supervisor.activeLaunches.map(\.epoch), [77])
  }

  func testHotplugMalformedScanHoldsTheMediumUntilAChange() throws {
    let path = dir + "/hotplug malformed.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 16)
    let memory = HotplugRingMemory()
    defer { memory.releaseAll() }
    let events = HotplugEvents()
    let supervisor = hotplug(memory: memory, events: events)

    let malformed = try XCTUnwrap(supervisor.attach(device: device))
    XCTAssertNil(malformed.launch)
    XCTAssertTrue(supervisor.mediumPresent)
    XCTAssertNil(supervisor.attach(device: device))

    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat(to: &media, at: 4096)
    writeMBR(to: &media, entries: [(0x0b, 1, 13)])
    let recovered = try XCTUnwrap(supervisor.change(device: device))

    XCTAssertEqual(recovered.incarnation, 2)
    XCTAssertEqual(recovered.launch?.candidates, 1)
    XCTAssertEqual(supervisor.activeLaunches.count, 1)
  }

  func testWorkerServesARealRingRequestAndStopsSynchronously() throws {
    let path = dir + "/worker.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 16)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat(to: &media)

    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    guard let mounted = HostedRemovableServer.mount(
      device: device, epoch: 71,
      requests: mapping.endpoint(completion: false, producer: false)!,
      replies: mapping.endpoint(completion: true, producer: true)!)
    else {
      XCTFail("a valid FAT volume did not mount for its worker")
      return
    }
    let shares = WorkerShares()
    let worker = HostedRemovableServerWorker(
      server: mounted,
      loadShare: shares.load, storeShare: shares.store)

    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 8)
    slots.initialize(repeating: FsPendingSlot())
    defer { slots.deallocate() }
    var kernel = FsRingSession(
      volume: 9, epoch: 71, slots: slots,
      requests: mapping.endpoint(completion: false, producer: true)!,
      replies: mapping.endpoint(completion: true, producer: false)!)!
    guard case .ring(.transferred) = kernel.submit(
      .statFileSystem, node: VolumeNode(volume: 9, node: 1),
      other: VolumeNode(volume: 0, node: 0), offset: 0,
      input: 0, inputBytes: 0, output: 2, outputBytes: 64,
      resolveShare: { id in
        FsShare(volume: 9, id: id, backing: 10, offset: id * 100, length: 64, writable: true)
      })
    else {
      XCTFail("the worker statistics request did not reach the ring")
      worker.stop()
      return
    }
    worker.wake()

    var sawRetiring = false
    var invalidFirstPoll = false
    for _ in 0..<1000 {
      switch kernel.poll(signalSpace: {}, revoke: { _ in false }, deliver: { _, _ in }) {
      case .wait:
        usleep(1000)
      case .retiring:
        sawRetiring = true
      default:
        invalidFirstPoll = true
      }
      if sawRetiring || invalidFirstPoll { break }
    }
    XCTAssertFalse(invalidFirstPoll)
    XCTAssertTrue(sawRetiring)

    var status: FsStatus?
    var produced: UInt32 = 0
    XCTAssertEqual(
      kernel.poll(
        signalSpace: {}, revoke: { _ in true },
        deliver: { _, reply in
          status = reply.status
          produced = reply.produced
        }),
      .completed)
    XCTAssertEqual(status, .ok)
    XCTAssertEqual(produced, 64)
    XCTAssertNotNil(FsVolumeStatistics(bytes: shares.output()))

    worker.stop()
    XCTAssertTrue(worker.isFinished)
    XCTAssertEqual(worker.end, .compositionStop)
    worker.stop()
    XCTAssertEqual(worker.end, .compositionStop)
  }

  func testWorkerEndsItselfWhenTheServerProtocolStops() throws {
    let path = dir + "/worker-protocol-stop.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 16)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat(to: &media)

    let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
    defer { raw.deallocate() }
    let mapping = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    guard let mounted = HostedRemovableServer.mount(
      device: device, epoch: 72,
      requests: mapping.endpoint(completion: false, producer: false)!,
      replies: mapping.endpoint(completion: true, producer: true)!)
    else {
      XCTFail("a valid FAT volume did not mount for its worker")
      return
    }
    var clientRequests = mapping.endpoint(completion: false, producer: true)!
    guard case .transferred = clientRequests.push(RingRecord()) else {
      XCTFail("the malformed request did not reach the ring")
      return
    }

    let shares = WorkerShares()
    let worker = HostedRemovableServerWorker(
      server: mounted,
      loadShare: shares.load, storeShare: shares.store)

    for _ in 0..<1000 where !worker.isFinished { usleep(1000) }

    XCTAssertTrue(worker.isFinished)
    XCTAssertEqual(worker.end, .serverStopped)
  }

  func testHotplugCanOwnWorkersAndDetachWaitsForTheirWithdrawal() throws {
    let device = try twoPartitionDevice(dir + "/hotplug-workers.img")
    let memory = HotplugRingMemory()
    defer { memory.releaseAll() }
    let shares = WorkerShares()
    var nextEpoch: UInt64 = 200
    var workers: [UInt64: HostedRemovableServerWorker] = [:]
    var stoppedEnds: [HostedRemovableServerWorkerEnd?] = []
    let supervisor = HostedRemovableHotplug(
      epoch: { _ in
        nextEpoch += 1
        return nextEpoch
      },
      endpoints: { _ in memory.endpoints() },
      start: { launch, mounted in
        workers[launch.ordinal] = HostedRemovableServerWorker(
          server: mounted,
          loadShare: shares.load, storeShare: shares.store)
        return true
      },
      stop: { launch, _ in
        let worker = workers.removeValue(forKey: launch.ordinal)
        worker?.stop()
        stoppedEnds.append(worker?.end)
      })

    let cycle = try XCTUnwrap(supervisor.attach(device: device))
    XCTAssertEqual(cycle.launch?.started, 2)
    XCTAssertEqual(workers.count, 2)

    let stopped = try XCTUnwrap(supervisor.detach())

    XCTAssertEqual(stopped.count, 2)
    XCTAssertTrue(workers.isEmpty)
    XCTAssertEqual(stoppedEnds, [.compositionStop, .compositionStop])
  }

  func testInProcessCompositionServesFreshWorkersAcrossMediumChange() throws {
    let device = try twoPartitionDevice(dir + "/in-process.img")
    let shares = WorkerShares()
    let service = try XCTUnwrap(HostedRemovableInProcess(
      loadShare: shares.load, storeShare: shares.store))

    let attached = try XCTUnwrap(service.attach(device: device))
    XCTAssertEqual(attached.launch?.started, 2)
    let firstLaunch = try XCTUnwrap(service.activeLaunches.first)
    let secondLaunch = try XCTUnwrap(service.activeLaunches.last)
    XCTAssertEqual(service.serverState(ordinal: firstLaunch.ordinal), .running)

    let firstReply = try XCTUnwrap(statisticsReply(
      service: service, ordinal: firstLaunch.ordinal, id: 1))
    XCTAssertEqual(firstReply.epoch, firstLaunch.epoch)
    XCTAssertEqual(firstReply.status, .ok)
    XCTAssertEqual(firstReply.produced, 64)
    XCTAssertNotNil(FsVolumeStatistics(bytes: shares.output()))

    let changed = try XCTUnwrap(service.change(device: device))
    XCTAssertEqual(changed.stopped.map(\.ordinal), [secondLaunch.ordinal, firstLaunch.ordinal])
    XCTAssertEqual(changed.launch?.started, 2)
    XCTAssertNil(service.launch(ordinal: firstLaunch.ordinal))
    XCTAssertNil(service.pushClient(ordinal: firstLaunch.ordinal, record: RingRecord()))
    XCTAssertEqual(service.serverState(ordinal: firstLaunch.ordinal), .inactive)

    let relaunched = try XCTUnwrap(service.activeLaunches.first)
    XCTAssertNotEqual(relaunched.ordinal, firstLaunch.ordinal)
    XCTAssertNotEqual(relaunched.epoch, firstLaunch.epoch)

    // Request identifiers restart at one because both the ring and server
    // are fresh for this incarnation. Reusing either across the medium
    // change would reject this otherwise valid request as a duplicate.
    let secondReply = try XCTUnwrap(statisticsReply(
      service: service, ordinal: relaunched.ordinal, id: 1))
    XCTAssertEqual(secondReply.epoch, relaunched.epoch)
    XCTAssertEqual(secondReply.status, .ok)

    let stopped = try XCTUnwrap(service.detach())
    XCTAssertEqual(stopped.count, 2)
    XCTAssertTrue(service.activeLaunches.isEmpty)
    XCTAssertNil(service.pushClient(ordinal: relaunched.ordinal, record: RingRecord()))
  }

  func testInProcessCompositionEjectsOnlyAfterRepliesAreConsumed() throws {
    let path = dir + "/in-process-eject.img"
    let device = try HostedBlockDevice.create(path: path, blocks: 525)
    var media = SectorVolumeMedia(medium: HostedBlockSectorMedia(device: device))!
    writeEmptyFat(to: &media, totalSectors: 4200, fatSectors: 17)

    let name = Array("ejected.txt".utf8)
    let output = WorkerShares()
    let service = try XCTUnwrap(HostedRemovableInProcess(
      loadShare: { _, share, length in
        guard share == 1, Int(length) == name.count else { return nil }
        return name
      },
      storeShare: output.store))
    _ = try XCTUnwrap(service.attach(device: device))
    let launch = try XCTUnwrap(service.activeLaunches.first)

    // A creation marks a FAT16 volume in use. Until its reply is consumed the
    // client still owns part of the operation and eject must not begin.
    let create = FsRecord(
      op: .create, id: 1, node: 1, other: 0, offset: 1,
      input: 1, output: 2, inputBytes: UInt32(name.count), outputBytes: 8)
    guard case .transferred? = service.pushClient(
      ordinal: launch.ordinal, record: create.record())
    else {
      XCTFail("the create request did not reach the server ring")
      return
    }
    XCTAssertEqual(service.eject(ordinal: launch.ordinal), .busy)

    var answer: FsReply?
    for _ in 0..<1000 {
      var wire = RingRecord()
      if case .transferred? = service.popClient(ordinal: launch.ordinal, into: &wire),
        let parsed = FsReply(record: wire)
      {
        answer = parsed
        break
      }
      usleep(1000)
    }
    XCTAssertEqual(try XCTUnwrap(answer).status, .ok)
    XCTAssertEqual(output.output().count, 8)
    XCTAssertEqual(media.read(at: 512, count: 4), [0xf8, 0xff, 0xff, 0x7f])

    switch service.eject(ordinal: launch.ordinal) {
    case .withdrawn(let ended):
      XCTAssertEqual(ended.launch, launch)
      XCTAssertEqual(ended.end, .ejected)
    default:
      XCTFail("an idle server did not complete its administrative eject")
    }

    // Sync restored the FAT16 clean bit before the server was withdrawn.
    XCTAssertEqual(media.read(at: 512, count: 4), [0xf8, 0xff, 0xff, 0xff])
    XCTAssertEqual(service.serverState(ordinal: launch.ordinal), .inactive)
    XCTAssertTrue(service.activeLaunches.isEmpty)
    XCTAssertNil(service.pushClient(ordinal: launch.ordinal, record: create.record()))
    XCTAssertEqual(service.eject(ordinal: launch.ordinal), .unavailable)
    XCTAssertEqual(try XCTUnwrap(service.detach()), [])
  }

  func testInProcessCompositionWithdrawsEndedServersExactlyOnce() throws {
    let device = try twoPartitionDevice(dir + "/in-process-ended.img")
    let shares = WorkerShares()
    let service = try XCTUnwrap(HostedRemovableInProcess(
      loadShare: shares.load, storeShare: shares.store))
    _ = try XCTUnwrap(service.attach(device: device))
    let first = try XCTUnwrap(service.activeLaunches.first)
    let second = try XCTUnwrap(service.activeLaunches.last)

    // A malformed record is a terminal protocol stop. The first server is
    // withdrawn explicitly once its worker reports that end.
    guard case .transferred? = service.pushClient(
      ordinal: first.ordinal, record: RingRecord())
    else {
      XCTFail("the first malformed request did not reach the server ring")
      return
    }
    XCTAssertEqual(
      terminalServerEnd(service: service, ordinal: first.ordinal), .serverStopped)
    XCTAssertEqual(service.serverState(ordinal: first.ordinal), .ended(.serverStopped))

    let withdrawn = try XCTUnwrap(service.withdrawEnded(ordinal: first.ordinal))
    XCTAssertEqual(withdrawn.launch, first)
    XCTAssertEqual(withdrawn.end, .serverStopped)
    XCTAssertNil(service.launch(ordinal: first.ordinal))
    XCTAssertEqual(service.activeLaunches.map(\.ordinal), [second.ordinal])
    XCTAssertEqual(service.serverState(ordinal: first.ordinal), .inactive)
    XCTAssertNil(service.withdrawEnded(ordinal: first.ordinal))
    XCTAssertNil(service.pushClient(ordinal: first.ordinal, record: RingRecord()))
    var abandonedReply = RingRecord()
    XCTAssertNil(service.popClient(ordinal: first.ordinal, into: &abandonedReply))

    // The second server proves the fail-closed client path: once its worker
    // has ended, another request is not committed to a silent ring and that
    // access withdraws the already-terminal ownership exactly once.
    guard case .transferred? = service.pushClient(
      ordinal: second.ordinal, record: RingRecord())
    else {
      XCTFail("the second malformed request did not reach the server ring")
      return
    }
    XCTAssertEqual(
      terminalServerEnd(service: service, ordinal: second.ordinal), .serverStopped)
    XCTAssertNil(service.pushClient(ordinal: second.ordinal, record: RingRecord()))
    XCTAssertEqual(service.serverState(ordinal: second.ordinal), .inactive)
    XCTAssertTrue(service.activeLaunches.isEmpty)

    // Both terminal servers were already withdrawn. Removing the medium is
    // still a valid slot event, but it has no server left to stop or report.
    let stopped = try XCTUnwrap(service.detach())
    XCTAssertTrue(stopped.isEmpty)
    XCTAssertNil(service.detach())
  }

}
