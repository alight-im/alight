import TarwinDebugImage
import Testing

// §28.4 rule 3: a debug image writes a full kernel memory dump to the dump
// partition of the boot device through a polled writer. Every test runs the
// real writer against a model of the device and reads the partition back.

enum BootDevice: CaseIterable, Sendable {
  case nvmeSmallBlocks, nvmeLargeBlocks, virtioMmio, virtioPci, virtioLargeBlocks, ufs
}

enum DeviceFault: Sendable {
  case none
  /// The n-th I/O request completes with an error.
  case error(Int)
  /// Power is lost at the n-th I/O request: it is never answered and what
  /// the device had not been told to flush is not all on the medium.
  case silent(Int)
  /// The device reports itself broken at the n-th I/O request.
  case broken(Int)
}

struct DumpRun {
  /// Nil when the device was refused at bring-up.
  var result: KernelDumpResult?
  var blockBytes: UInt64 = 0
  var transferBytes: UInt64 = 0
  var writes = 0
  var flushes = 0
  var requests = 0
  var largestWrite: UInt64 = 0
  var stalled: UInt64 = 0
  var retryAccepted = false
  var requestsAfterRetry = 0
}

struct DumpSetup {
  var device: BootDevice
  var partition: DumpPartition
  var extents: [DumpExtent]
  var debugImage = true
  var fault = DeviceFault.none
  var context = DumpContext(
    architecture: .aarch64, imageBase: 0xffff_8000_0010_0000, directMapBase: 0xffff_9000_0000_0000,
    translationRoot: 0x4_0000, monotonic: 123_456_789)
  var nvme: (NvmeModel) -> Void = { _ in }
  var virtio: (VirtioModel) -> Void = { _ in }
  var ufs: (UfsModel) -> Void = { _ in }
  var ufsLink = PolledUfsLink()
  /// Called with the UFS model when the run is over.
  var ufsAfter: (UfsModel) -> Void = { _ in }
  /// Small bounds: a model that stops answering is given up on at once.
  var limits = PolledLimits(
    commandMicroseconds: 2000, resetMicroseconds: 2000, spins: 4, pollMicroseconds: 50)
}

private func write<Device: PolledBlockDevice & ~Copyable>(
  _ device: inout Device, _ setup: DumpSetup, _ rig: DumpRig, _ run: inout DumpRun
) {
  run.blockBytes = device.blockBytes
  run.transferBytes = UInt64(device.transfer.count)
  run.result = writeKernelDump(
    debugImage: setup.debugImage, device: &device, context: setup.context,
    extentCount: UInt64(setup.extents.count),
    extent: { $0 < UInt64(setup.extents.count) ? setup.extents[Int($0)] : nil },
    map: { rig.map($0) })
  if run.result == .deviceFailed, case .error = setup.fault {
  } else if run.result == .deviceFailed {
    // What a caller that tries again gets from a device that stopped.
    run.retryAccepted = device.write(block: 0, blocks: 1)
  }
}

func runDump(_ setup: DumpSetup, on rig: DumpRig) -> DumpRun {
  var run = DumpRun()
  switch setup.device {
  case .nvmeSmallBlocks, .nvmeLargeBlocks:
    let model = NvmeModel(rig: rig, blockShift: setup.device == .nvmeSmallBlocks ? 9 : 12)
    switch setup.fault {
    case .none: break
    case .error(let at): model.failAtCommand = at
    case .silent(let at): model.silentAtCommand = at
    case .broken(let at): model.fatalAtCommand = at
    }
    setup.nvme(model)
    if var device = PolledNvme(
      access: model, registers: model.registers, work: rig.work, namespace: 1,
      partition: setup.partition, limits: setup.limits)
    {
      write(&device, setup, rig, &run)
      let before = model.ioCommands
      if run.result == .deviceFailed { _ = device.flush() }
      run.requestsAfterRetry = model.ioCommands - before
    }
    run.writes = model.writes
    run.flushes = model.flushes
    run.requests = model.ioCommands
    run.largestWrite = model.largestWrite
    run.stalled = model.stalled
    #expect(!model.interruptsRequested)
  case .virtioMmio, .virtioPci, .virtioLargeBlocks:
    let model = VirtioModel(rig: rig, bus: setup.device == .virtioPci ? .pci : .mmio)
    if setup.device == .virtioLargeBlocks { model.blockSize = 4096 }
    switch setup.fault {
    case .none: break
    case .error(let at): model.failAtRequest = at
    case .silent(let at): model.silentAtRequest = at
    case .broken(let at): model.resetAtRequest = at
    }
    setup.virtio(model)
    if var device = PolledVirtioBlock(
      access: model, transport: model.transport, work: rig.work, partition: setup.partition,
      limits: setup.limits)
    {
      write(&device, setup, rig, &run)
      let before = model.requests
      if run.result == .deviceFailed { _ = device.flush() }
      run.requestsAfterRetry = model.requests - before
    }
    run.writes = model.writes
    run.flushes = model.flushes
    run.requests = model.requests
    run.largestWrite = model.largestWrite
    run.stalled = model.stalled
  case .ufs:
    let model = UfsModel(rig: rig)
    switch setup.fault {
    case .none: break
    case .error(let at): model.failAtCommand = at
    case .silent(let at): model.silentAtCommand = at
    case .broken(let at): model.fatalAtCommand = at
    }
    setup.ufs(model)
    if var device = PolledUfs(
      access: model, registers: model.registers, work: rig.work, unit: model.unit,
      partition: setup.partition, link: setup.ufsLink, limits: setup.limits)
    {
      write(&device, setup, rig, &run)
      let before = model.ioCommands
      if run.result == .deviceFailed { _ = device.flush() }
      run.requestsAfterRetry = model.ioCommands - before
    }
    run.writes = model.writes
    run.flushes = model.flushes
    run.requests = model.ioCommands
    run.largestWrite = model.largestWrite
    run.stalled = model.stalled
    #expect(!model.interruptsRequested)
    setup.ufsAfter(model)
  }
  return run
}

/// The dump partition as a debugger host reads it back.
struct StoredDump {
  let rig: DumpRig
  let partition: DumpPartition
  let blockBytes: UInt64

  var start: Int { Int(partition.firstBlock * blockBytes) }
  var end: Int { Int((partition.firstBlock + partition.blockCount) * blockBytes) }

  func with<T>(
    bufferBlocks: UInt64 = 8,
    _ body: (UnsafeMutableRawBufferPointer, (UInt64, UInt64) -> Bool) -> T
  ) -> T {
    let buffer = UnsafeMutableRawBufferPointer.allocate(
      byteCount: Int(bufferBlocks * blockBytes), alignment: 8)
    defer { buffer.deallocate() }
    return body(buffer) { block, blocks in
      guard blocks <= bufferBlocks, block <= partition.blockCount,
        blocks <= partition.blockCount - block
      else { return false }
      let from = start + Int(block * blockBytes)
      rig.disk.withUnsafeBytes {
        buffer.baseAddress!.copyMemory(
          from: $0.baseAddress! + from, byteCount: Int(blocks * blockBytes))
      }
      return true
    }
  }

  var header: KernelDumpHeader? {
    with {
      readKernelDumpHeader(
        blockBytes: blockBytes, blockCount: partition.blockCount, buffer: $0, read: $1)
    }
  }

  var verified: Bool {
    guard let header else { return false }
    return with { verifyKernelDump(header, buffer: $0, read: $1) }
  }

  func extents(_ header: KernelDumpHeader) -> [DumpExtent] {
    with { buffer, read in
      (0..<header.extentCount).compactMap {
        kernelDumpExtent(header, index: $0, buffer: buffer, read: read)
      }
    }
  }

  func payload(_ header: KernelDumpHeader) -> [UInt8] {
    let from = start + Int(header.payloadBlock * blockBytes)
    return Array(rig.disk[from..<from + Int(header.payloadBytes)])
  }
}

private let partition = DumpPartition(firstBlock: 24, blockCount: 400)
private let someExtents = [
  DumpExtent(base: 0, bytes: 4096), DumpExtent(base: 8192, bytes: 12_345),
  DumpExtent(base: 40_000, bytes: 1), DumpExtent(base: 65_536, bytes: 90_000),
]

private func rig() -> DumpRig { DumpRig(workPages: 13, memoryBytes: 1 << 18, diskBytes: 1 << 21) }

@Test(arguments: BootDevice.allCases)
func dumpOfKernelMemoryIsReadBackWholeFromTheDumpPartition(device: BootDevice) {
  let rig = rig()
  let before = rig.disk
  let setup = DumpSetup(device: device, partition: partition, extents: someExtents)
  let run = runDump(setup, on: rig)
  #expect(run.result == .written)
  #expect(!rig.strayed)

  let stored = StoredDump(rig: rig, partition: partition, blockBytes: run.blockBytes)
  guard let header = stored.header else {
    Issue.record("no committed dump")
    return
  }
  #expect(stored.verified)
  #expect(header.context == setup.context)
  #expect(stored.extents(header) == someExtents)
  #expect(stored.payload(header) == someExtents.flatMap { rig.memoryBytes(of: $0) })

  // Nothing beside the partition was written.
  #expect(Array(rig.disk[..<stored.start]) == Array(before[..<stored.start]))
  #expect(Array(rig.disk[stored.end...]) == Array(before[stored.end...]))
  // The memory needed more than one transfer, and no transfer exceeded the
  // buffer the device was given.
  #expect(run.writes > 3)
  #expect(run.largestWrite <= run.transferBytes)
}

@Test(arguments: BootDevice.allCases)
func releaseImageWritesNoDump(device: BootDevice) {
  let rig = rig()
  let before = rig.disk
  var setup = DumpSetup(device: device, partition: partition, extents: someExtents)
  setup.debugImage = false
  let run = runDump(setup, on: rig)
  #expect(run.result == .notDebugImage)
  #expect(run.requests == 0)
  #expect(rig.disk == before)
}

@Test(arguments: BootDevice.allCases)
func dumpThatCannotBeLaidOutLeavesThePreviousDumpIntact(device: BootDevice) {
  let rig = rig()
  let first = runDump(
    DumpSetup(device: device, partition: partition, extents: someExtents), on: rig)
  #expect(first.result == .written)
  let kept = rig.disk
  let stored = StoredDump(rig: rig, partition: partition, blockBytes: first.blockBytes)

  let refused: [(extents: [DumpExtent], result: KernelDumpResult)] = [
    ([], .invalidExtents),
    ([DumpExtent(base: 0, bytes: 0)], .invalidExtents),
    ([DumpExtent(base: 4096, bytes: 4096), DumpExtent(base: 0, bytes: 16)], .invalidExtents),
    ([DumpExtent(base: 0, bytes: 4096), DumpExtent(base: 4095, bytes: 16)], .invalidExtents),
    ([DumpExtent(base: UInt64.max - 4, bytes: 16)], .invalidExtents),
    // The composition cannot map the second extent.
    ([DumpExtent(base: 0, bytes: 64), DumpExtent(base: rig.memoryBytes, bytes: 64)], .unreadable),
  ]
  for item in refused {
    let run = runDump(
      DumpSetup(device: device, partition: partition, extents: item.extents), on: rig)
    #expect(run.result == item.result)
    #expect(run.requests == 0)
    #expect(rig.disk == kept)
  }
  // The same memory into a partition one block short of what it took.
  if let header = stored.header {
    let block = first.blockBytes
    let needed = header.payloadBlock + (header.payloadBytes + block - 1) / block
    let short = DumpPartition(firstBlock: partition.firstBlock, blockCount: needed - 1)
    let run = runDump(DumpSetup(device: device, partition: short, extents: someExtents), on: rig)
    #expect(run.result == .tooSmall)
    #expect(run.requests == 0)
    #expect(rig.disk == kept)
  }
  #expect(stored.verified)
}

@Test(arguments: BootDevice.allCases)
func dumpExactlyFillingThePartitionIsWrittenAndOneBlockMoreIsRefused(device: BootDevice) {
  let rig = rig()
  let probe = runDump(
    DumpSetup(device: device, partition: partition, extents: [DumpExtent(base: 0, bytes: 1)]),
    on: rig)
  guard probe.result == .written,
    let small = StoredDump(rig: rig, partition: partition, blockBytes: probe.blockBytes).header
  else {
    Issue.record("probe dump")
    return
  }
  // The blocks a one-extent dump needs beside its payload, from the dump
  // itself, give the exact fit.
  let block = probe.blockBytes
  let exact = DumpPartition(firstBlock: 8, blockCount: small.payloadBlock + 16)
  let fits = runDump(
    DumpSetup(device: device, partition: exact, extents: [DumpExtent(base: 0, bytes: 16 * block)]),
    on: rig)
  #expect(fits.result == .written)
  #expect(StoredDump(rig: rig, partition: exact, blockBytes: block).verified)
  let over = runDump(
    DumpSetup(
      device: device, partition: exact, extents: [DumpExtent(base: 0, bytes: 16 * block + 1)]),
    on: rig)
  #expect(over.result == .tooSmall)
  #expect(StoredDump(rig: rig, partition: exact, blockBytes: block).verified)
}

@Test(arguments: BootDevice.allCases)
func failedDumpNeverLeavesAPartOfOneDumpUnderTheHeaderOfAnother(device: BootDevice) {
  let clean = rig()
  let whole = runDump(
    DumpSetup(device: device, partition: partition, extents: someExtents), on: clean)
  #expect(whole.result == .written)
  var earlier = DumpSetup(device: device, partition: partition, extents: []).context
  earlier.monotonic += 1
  earlier.architecture = .rv64
  // Fail every request of the dump in turn, in each of the three ways.
  for request in 1...whole.requests {
    for fault in [DeviceFault.error(request), .silent(request), .broken(request)] {
      let rig = rig()
      let first = runDump(
        DumpSetup(
          device: device, partition: partition, extents: [DumpExtent(base: 512, bytes: 700)],
          context: earlier),
        on: rig)
      #expect(first.result == .written)
      let stored = StoredDump(rig: rig, partition: partition, blockBytes: first.blockBytes)
      #expect(stored.verified)

      var setup = DumpSetup(device: device, partition: partition, extents: someExtents)
      setup.fault = fault
      let run = runDump(setup, on: rig)
      #expect(run.result == .deviceFailed)
      #expect(!rig.strayed)
      // A header on the medium is always that of a whole dump: the
      // previous one while clearing it (the first write and its flush) has
      // not gone through, or the new one when only the flush after its
      // header failed.
      if let header = stored.header {
        #expect(stored.verified)
        if header.context == earlier {
          #expect(request <= 2)
        } else {
          #expect(header.context == setup.context)
          #expect(request == whole.requests)
        }
      }
      if case .error = fault { continue }
      // A device that stopped answering or broke is not driven again.
      #expect(!run.retryAccepted)
      #expect(run.requestsAfterRetry == 0)
    }
  }
}

@Test(arguments: BootDevice.allCases)
func storedDumpWithAnyDamagedByteDoesNotVerify(device: BootDevice) {
  let rig = rig()
  let run = runDump(DumpSetup(device: device, partition: partition, extents: someExtents), on: rig)
  let stored = StoredDump(rig: rig, partition: partition, blockBytes: run.blockBytes)
  guard run.result == .written, let header = stored.header else {
    Issue.record("no committed dump")
    return
  }
  let block = Int(run.blockBytes)
  let payload = stored.start + Int(header.payloadBlock) * block
  let places = [
    stored.start, stored.start + 9, stored.start + 33, stored.start + block,
    stored.start + block + 17, payload, payload + 4096 + 77,
    payload + Int(header.payloadBytes) - 1,
  ]
  for place in places {
    rig.disk[place] ^= 0x10
    #expect(!stored.verified)
    rig.disk[place] ^= 0x10
  }
  #expect(stored.verified)
  // A reader that assumes another block size finds no dump.
  let other = StoredDump(
    rig: rig, partition: partition, blockBytes: run.blockBytes == 512 ? 4096 : 512)
  #expect(other.header == nil)
}

@Test(arguments: [BootDevice.nvmeSmallBlocks, .nvmeLargeBlocks])
func nvmeControllerTheWriterCannotDriveIsRefusedBeforeAnyWrite(device: BootDevice) {
  let changes: [(NvmeModel) -> Void] = [
    { $0.minimumPageShift = 1 },  // no 4 KiB pages
    { $0.metadataBytes = 8 },  // blocks carry metadata
    { $0.neverReady = true },
    { $0.gone = true },
    { $0.fatal = true },
  ]
  for change in changes {
    let rig = rig()
    let before = rig.disk
    var setup = DumpSetup(device: device, partition: partition, extents: someExtents)
    setup.nvme = change
    let run = runDump(setup, on: rig)
    #expect(run.result == nil)
    #expect(rig.disk == before)
  }
}

@Test(arguments: [BootDevice.virtioMmio, .virtioPci])
func virtioDeviceTheWriterCannotDriveIsRefusedBeforeAnyWrite(device: BootDevice) {
  var changes: [(VirtioModel) -> Void] = [
    { $0.offered &= ~(1 << 32) },  // a legacy device
    { $0.offered |= 1 << 5 },  // read-only
    { $0.queueLimit = 2 },  // too few descriptors for one request
    { $0.blockSize = 513 },
  ]
  if device == .virtioMmio { changes.append { $0.version = 1 } }
  for change in changes {
    let rig = rig()
    let before = rig.disk
    var setup = DumpSetup(device: device, partition: partition, extents: someExtents)
    setup.virtio = change
    let run = runDump(setup, on: rig)
    #expect(run.result == nil)
    #expect(run.requests == 0)
    #expect(rig.disk == before)
  }
}

@Test(arguments: BootDevice.allCases)
func partitionReachingPastTheDeviceIsRefused(device: BootDevice) {
  let rig = rig()
  let before = rig.disk
  let blocks = UInt64(rig.disk.count) / 512
  for outside in [
    DumpPartition(firstBlock: blocks - 4, blockCount: 4096),
    DumpPartition(firstBlock: UInt64.max - 2, blockCount: 8),
    DumpPartition(firstBlock: 0, blockCount: 0),
  ] {
    let run = runDump(DumpSetup(device: device, partition: outside, extents: someExtents), on: rig)
    #expect(run.result == nil || run.result == .tooSmall)
    #expect(run.writes == 0)
    #expect(rig.disk == before)
  }
}

@Test(arguments: [BootDevice.virtioMmio, .virtioPci])
func virtioDeviceWithoutFlushStillTakesTheDump(device: BootDevice) {
  let rig = rig()
  var setup = DumpSetup(device: device, partition: partition, extents: someExtents)
  setup.virtio = { $0.offered &= ~(1 << 9) }
  let run = runDump(setup, on: rig)
  #expect(run.result == .written)
  #expect(run.flushes == 0)
  #expect(StoredDump(rig: rig, partition: partition, blockBytes: run.blockBytes).verified)
}

@Test(arguments: BootDevice.allCases)
func dumpIsDurableBeforeItsHeaderSaysSo(device: BootDevice) {
  // Stop the device at every request: whenever a committed header is on the
  // disk, everything it describes is too.
  let whole = runDump(
    DumpSetup(device: device, partition: partition, extents: someExtents), on: rig())
  for request in 1...whole.requests {
    let rig = rig()
    var setup = DumpSetup(device: device, partition: partition, extents: someExtents)
    setup.fault = .silent(request)
    _ = runDump(setup, on: rig)
    let stored = StoredDump(rig: rig, partition: partition, blockBytes: whole.blockBytes)
    #expect(stored.header == nil || stored.verified)
  }
}

@Test func nvmeTransferLimitOfTheControllerBoundsEveryWrite() {
  let rig = rig()
  var setup = DumpSetup(device: .nvmeSmallBlocks, partition: partition, extents: someExtents)
  setup.nvme = { $0.transferShift = 1 }  // two pages
  let run = runDump(setup, on: rig)
  #expect(run.result == .written)
  #expect(run.largestWrite <= 2 * DumpRig.page)
  #expect(StoredDump(rig: rig, partition: partition, blockBytes: run.blockBytes).verified)
}

@Test func workAreaMustBeWholeAlignedPages() {
  let rig = rig()
  #expect(PolledWorkArea(base: rig.workBase, bus: rig.workBus, bytes: rig.workBytes) != nil)
  #expect(PolledWorkArea(base: rig.workBase + 8, bus: rig.workBus, bytes: DumpRig.page) == nil)
  #expect(PolledWorkArea(base: rig.workBase, bus: rig.workBus + 8, bytes: DumpRig.page) == nil)
  #expect(PolledWorkArea(base: rig.workBase, bus: rig.workBus, bytes: DumpRig.page + 1) == nil)
  #expect(PolledWorkArea(base: rig.workBase, bus: rig.workBus, bytes: 0) == nil)
}

@Test func ufsControllerOrDeviceTheWriterCannotDriveIsRefusedBeforeAnyWrite() {
  let changes: [(UfsModel) -> Void] = [
    { $0.singleDoorbell = false },
    { $0.wideAddresses = false },  // the work area is above 4 GiB
    { $0.gone = true },
    { $0.neverEnables = true },
    { $0.linkStartUpFailures = 1000 },
    { $0.devicePresent = false },
    { $0.powerModeFails = true },  // the link is in no known mode
    { $0.initPolls = 1_000_000 },  // the device never finishes initialising
    { $0.unitEnabled = 0 },
    { $0.writeProtect = 1 },
    { $0.blockShift = 8 },
  ]
  for change in changes {
    let rig = rig()
    let before = rig.disk
    var setup = DumpSetup(device: .ufs, partition: partition, extents: someExtents)
    setup.ufs = change
    let run = runDump(setup, on: rig)
    #expect(run.result == nil)
    #expect(run.requests == 0)
    #expect(rig.disk == before)
  }
}

@Test func ufsLinkThatStartsOnALaterAttemptStillTakesTheDump() {
  let rig = rig()
  var setup = DumpSetup(device: .ufs, partition: partition, extents: someExtents)
  setup.ufs = { $0.linkStartUpFailures = 2 }
  setup.ufsAfter = { #expect($0.linkStartUps == 3) }
  let run = runDump(setup, on: rig)
  #expect(run.result == .written)
  #expect(StoredDump(rig: rig, partition: partition, blockBytes: run.blockBytes).verified)
}

@Test func ufsDumpIsWrittenOverTheFastestLinkBothEndsAndTheCompositionAllow() {
  // (local, peer, allowed) and the gear every write must have gone at.
  let cases: [(local: UInt32, peer: UInt32, allowed: UInt32, gear: UInt32)] = [
    (4, 3, 3, 3), (2, 4, 3, 2), (5, 5, 3, 3), (4, 4, 1, 1), (4, 4, 5, 4),
    // A link with no high-speed mode, or one the composition keeps slow,
    // still takes the dump.
    (4, 0, 3, 0), (0, 4, 3, 0), (4, 4, 0, 0),
  ]
  for item in cases {
    let rig = rig()
    var setup = DumpSetup(device: .ufs, partition: partition, extents: someExtents)
    setup.ufsLink = PolledUfsLink(maxGear: item.allowed)
    setup.ufs = {
      $0.localMaxGear = item.local
      $0.peerMaxGear = item.peer
    }
    setup.ufsAfter = {
      #expect($0.gear == item.gear)
      #expect(($0.lowSpeedWrites == 0) == (item.gear != 0))
    }
    let run = runDump(setup, on: rig)
    #expect(run.result == .written)
    #expect(StoredDump(rig: rig, partition: partition, blockBytes: run.blockBytes).verified)
  }
}

@Test func ufsUnitThatReportsNoResetStillTakesTheDump() {
  let rig = rig()
  var setup = DumpSetup(device: .ufs, partition: partition, extents: someExtents)
  setup.ufs = {
    $0.raisesUnitAttention = false
    $0.initPolls = 0
  }
  let run = runDump(setup, on: rig)
  #expect(run.result == .written)
  #expect(StoredDump(rig: rig, partition: partition, blockBytes: run.blockBytes).verified)
}

/// A device reports a failed command as a target failure and says why in
/// the SCSI status: the unit attention after a reset is one, and is retried
/// (every dump of these tests starts with it). A target failure whose
/// status claims success is still a failure.
@Test func ufsTargetFailureWithoutAStatusFailsTheDump() {
  let rig = rig()
  var setup = DumpSetup(device: .ufs, partition: partition, extents: someExtents)
  setup.ufs = { $0.targetFailureAtCommand = 2 }
  let run = runDump(setup, on: rig)
  #expect(run.result == .deviceFailed)
  #expect(!StoredDump(rig: rig, partition: partition, blockBytes: run.blockBytes).verified)
}

@Test func ufsPartitionBeyondThirtyTwoBitBlockAddressesIsWrittenWhereItLies() {
  // The unit is larger than the blocks a ten-byte write can name; the
  // rig's disk holds the unit's blocks from `before` on. The first
  // partition straddles the last block such a write reaches, the second
  // lies wholly past it.
  let limit: UInt64 = 1 << 32
  for (before, first) in [(limit - 16, limit - 4), (limit, limit + 8)] {
    let rig = rig()
    let far = DumpPartition(firstBlock: first, blockCount: partition.blockCount)
    var setup = DumpSetup(device: .ufs, partition: far, extents: someExtents)
    setup.ufs = { $0.blocksBefore = before }
    setup.ufsAfter = {
      #expect($0.longWrites > 0)
      #expect(($0.longWrites < $0.writes) == (first < limit))
    }
    let run = runDump(setup, on: rig)
    #expect(run.result == .written)
    let seen = DumpPartition(firstBlock: first - before, blockCount: far.blockCount)
    #expect(StoredDump(rig: rig, partition: seen, blockBytes: run.blockBytes).verified)
  }
}
