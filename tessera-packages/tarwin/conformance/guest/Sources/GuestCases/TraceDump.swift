import GuestPlatform
import GuestSuite
import TarwinDebugImage

// `trace.debug-dump` (§28.4 rule 3): the debug image's polled storage writers
// take over the machine's own NVMe, virtio-blk and UFS controllers and write
// a kernel memory dump to a dump partition on each.
//
// The image is the composition here. It finds each controller on the PCI
// root bus, reserves the work area, names the dump partition and gives the
// writer register access and a delay. The memory it dumps is three ranges
// filled from a seed taken from the Boot clock.
//
// What reaches the disk is judged on the host, which reads the disk images
// QEMU wrote (check-dump-guest.sh): the capture names, for every device, the
// partition, the seed and the ranges, and the host regenerates the memory
// and compares every byte, and checks that nothing outside the dump was
// written. The case itself observes what the machine can: which requests
// the writers accept and refuse, and that a controller never wrote outside
// the transfer buffer it was given.

private let page = 4096
private let guardByte: UInt8 = 0xA5
private let workPages = 5 &+ 256
private let memoryBytes = 6 << 20

private struct Registers: PolledDeviceAccess {
  func load(_ address: UInt64, width: UInt8) -> UInt32 {
    switch width {
    case 1: return UInt32(guestRegisterRead8(address))
    case 2: return UInt32(guestRegisterRead16(address))
    default: return guestRegisterRead32(address)
    }
  }
  func store(_ address: UInt64, width: UInt8, _ value: UInt32) {
    switch width {
    case 1: guestRegisterWrite8(address, UInt8(truncatingIfNeeded: value))
    case 2: guestRegisterWrite16(address, UInt16(truncatingIfNeeded: value))
    default: guestRegisterWrite32(address, value)
    }
  }
  func stall(microseconds: UInt64) { guestStall(microseconds: microseconds) }
}

/// The work area between two guard pages the controller is never told about.
private struct Work {
  private let block: UnsafeMutableRawBufferPointer
  let area: PolledWorkArea?

  init() {
    block = UnsafeMutableRawBufferPointer.allocate(
      byteCount: (workPages &+ 2) &* page, alignment: page)
    var index = 0
    while index < page {
      block[index] = guardByte
      block[(workPages &+ 1) &* page &+ index] = guardByte
      index &+= 1
    }
    // No translation stands between these machines' devices and memory: a
    // bus address is the address the image itself uses.
    if let base = block.baseAddress {
      let start = base + page
      area = PolledWorkArea(
        base: start, bus: UInt64(UInt(bitPattern: start)), bytes: UInt64(workPages &* page))
    } else {
      area = nil
    }
  }

  var guardsIntact: Bool {
    var index = 0
    while index < page {
      if block[index] != guardByte || block[(workPages &+ 1) &* page &+ index] != guardByte {
        return false
      }
      index &+= 1
    }
    return true
  }

  func free() { block.deallocate() }
}

/// What the host needs to find and regenerate one device's dump.
private struct DumpRecord {
  var written = false
  var firstBlock: UInt64 = 0
  var blockCount: UInt64 = 0
  var blockBytes: UInt64 = 0
  var seed: UInt64 = 0
  var monotonic: UInt64 = 0
  var memory: UInt64 = 0
}

/// The dumped ranges, as offsets into the memory and lengths. Neither ends
/// nor lengths are multiples of a block.
private let rangeCount: UInt64 = 3
private func range(_ index: UInt64) -> (offset: UInt64, bytes: UInt64) {
  switch index {
  case 0: return (0, 3 &* 4096 &+ 17)
  case 1: return ((1 << 20) &+ 5, (3 << 20) &+ 12_345)
  default: return (5 << 20, 512)
  }
}

/// Fills the memory from `seed`: the sequence the host regenerates.
private func fill(_ memory: UnsafeMutableRawBufferPointer, seed: UInt64) {
  var state = seed
  var index = 0
  while index &+ 8 <= memory.count {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    memory.storeBytes(of: state.littleEndian, toByteOffset: index, as: UInt64.self)
    index &+= 8
  }
}

private func same(_ memory: UnsafeMutableRawBufferPointer, seed: UInt64) -> Bool {
  var state = seed
  var index = 0
  while index &+ 8 <= memory.count {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    if UInt64(littleEndian: memory.loadUnaligned(fromByteOffset: index, as: UInt64.self)) != state {
      return false
    }
    index &+= 8
  }
  return true
}

#if arch(arm64)
  private let architecture = DumpArchitecture.aarch64
#elseif arch(x86_64)
  private let architecture = DumpArchitecture.x64
#else
  private let architecture = DumpArchitecture.rv64
#endif

private func dump<Device: PolledBlockDevice & ~Copyable>(
  _ device: inout Device, debugImage: Bool, memory: UnsafeMutableRawBufferPointer, monotonic: UInt64
) -> KernelDumpResult {
  guard let base = memory.baseAddress else { return .unreadable }
  let start = UInt64(UInt(bitPattern: base))
  return writeKernelDump(
    debugImage: debugImage, device: &device,
    context: DumpContext(
      architecture: architecture, imageBase: 0, directMapBase: 0, translationRoot: 0,
      monotonic: monotonic),
    extentCount: rangeCount,
    extent: { index in
      let item = range(index)
      return DumpExtent(base: start &+ item.offset, bytes: item.bytes)
    },
    map: { extent in
      guard extent.base >= start, extent.bytes <= UInt64(memory.count),
        extent.base &- start <= UInt64(memory.count) &- extent.bytes
      else { return nil }
      return UnsafeRawPointer(base + Int(extent.base &- start))
    })
}

/// Runs one device through the writer: a partition too small for the dump,
/// a release image, then the dump. `make` takes the controller over for a
/// partition, as the composition does at a panic.
private func exercise<Device: PolledBlockDevice & ~Copyable>(
  _ checks: inout Observations, _ record: inout DumpRecord, work: Work,
  partition: DumpPartition, make: (DumpPartition) -> Device?
) {
  let memory = UnsafeMutableRawBufferPointer.allocate(byteCount: memoryBytes, alignment: 16)
  defer { memory.deallocate() }
  let seed = guestBootNanoseconds() | 1
  fill(memory, seed: seed)

  if var small = make(DumpPartition(firstBlock: partition.firstBlock, blockCount: 4)) {
    let result = dump(&small, debugImage: true, memory: memory, monotonic: 0)
    checks.expect(result == .tooSmall, "a partition too small for the dump is refused whole")
  } else {
    checks.fail("the writer takes the controller over for a small partition")
  }
  guard var device = make(partition) else {
    checks.fail("the writer takes the controller over")
    return
  }
  checks.expect(
    device.blockCount == partition.blockCount && device.transfer.count >= Int(device.blockBytes),
    "the writer offers the partition and a transfer buffer of whole blocks")
  let release = dump(&device, debugImage: false, memory: memory, monotonic: 0)
  checks.expect(release == .notDebugImage, "a release image writes no dump")
  let monotonic = guestBootNanoseconds()
  let result = dump(&device, debugImage: true, memory: memory, monotonic: monotonic)
  checks.expect(result == .written, "the dump is written and committed")
  checks.expect(same(memory, seed: seed), "the dumped memory is unchanged")
  checks.expect(work.guardsIntact, "the controller wrote nothing outside the work area")
  if result == .written {
    record.written = true
    record.firstBlock = partition.firstBlock
    record.blockCount = partition.blockCount
    record.blockBytes = device.blockBytes
    record.seed = seed
    record.monotonic = monotonic
    record.memory = UInt64(UInt(bitPattern: memory.baseAddress))
  }
}

/// The three structures of a virtio PCI function the writer needs, from the
/// function's vendor capabilities.
private func virtioTransport(_ function: GuestPciFunction) -> PolledVirtioTransport? {
  var common: UInt64 = 0
  var notify: UInt64 = 0
  var device: UInt64 = 0
  var multiplier: UInt32 = 0
  var have: UInt32 = 0
  var offset = function.capability(9)
  while let at = offset {
    let kind = function.read8(at &+ 3)
    if kind == 1 || kind == 2 || kind == 4, have & (1 << kind) == 0,
      let base = function.memory(function.read8(at &+ 4))
    {
      let address = base &+ UInt64(function.read32(at &+ 8))
      have |= 1 << kind
      switch kind {
      case 1: common = address
      case 2:
        notify = address
        multiplier = function.read32(at &+ 16)
      default: device = address
      }
    }
    offset = function.capability(9, after: at)
  }
  guard have == 0b10110 else { return nil }
  return .pci(common: common, notify: notify, notifyMultiplier: multiplier, device: device)
}

private func write(_ capture: inout Capture, _ name: StaticString, _ record: DumpRecord) {
  guard record.written else { return }
  capture.text("dump\t")
  capture.text(name)
  capture.text("\tpartition\t")
  capture.decimal(record.firstBlock)
  capture.byte(9)
  capture.decimal(record.blockCount)
  capture.byte(9)
  capture.decimal(record.blockBytes)
  capture.text("\tseed\t")
  capture.decimal(record.seed)
  capture.text("\tmonotonic\t")
  capture.decimal(record.monotonic)
  capture.text("\tmemory\t")
  capture.decimal(record.memory)
  capture.byte(9)
  capture.decimal(UInt64(memoryBytes))
  capture.text("\tranges")
  var index: UInt64 = 0
  while index < rangeCount {
    let item = range(index)
    capture.byte(9)
    capture.decimal(item.offset)
    capture.byte(9)
    capture.decimal(item.bytes)
    index &+= 1
  }
  capture.byte(10)
}

private func debugDump(_ context: inout CaseContext) {
  let heap = HeapMark()
  var checks = Observations()
  var nvme = DumpRecord()
  var virtio = DumpRecord()
  var ufs = DumpRecord()
  let access = Registers()
  let work = Work()

  // The writers' delays are measured on the Boot clock.
  if guestLowPowerPrepare(), let host = guestPciHost(), let area = work.area {
    // The dump partition starts one mebibyte into each disk and is sixteen
    // mebibytes long, in the blocks QEMU gives each kind of disk; the capture
    // states the blocks the device reported.
    if let function = host.first(where: { $0.classCode == 0x01_0802 }),
      let registers = function.memory(0)
    {
      checks.expect(true, "the machine has an NVMe controller")
      exercise(
        &checks, &nvme, work: work, partition: DumpPartition(firstBlock: 2048, blockCount: 32_768)
      ) {
        PolledNvme(access: access, registers: registers, work: area, namespace: 1, partition: $0)
      }
    } else {
      checks.fail("the machine has an NVMe controller")
    }
    if let function = host.first(where: { $0.vendor == 0x1af4 && $0.identifier == 0x1042 }),
      let transport = virtioTransport(function)
    {
      checks.expect(true, "the machine has a virtio block device")
      exercise(
        &checks, &virtio, work: work,
        partition: DumpPartition(firstBlock: 2048, blockCount: 32_768)
      ) {
        PolledVirtioBlock(access: access, transport: transport, work: area, partition: $0)
      }
    } else {
      checks.fail("the machine has a virtio block device")
    }
    if let function = host.first(where: { $0.classCode >> 8 == 0x01_09 }),
      let registers = function.memory(0)
    {
      checks.expect(true, "the machine has a UFS host controller")
      exercise(
        &checks, &ufs, work: work, partition: DumpPartition(firstBlock: 256, blockCount: 4096)
      ) {
        PolledUfs(access: access, registers: registers, work: area, unit: 0, partition: $0)
      }
    } else {
      checks.fail("the machine has a UFS host controller")
    }
  } else {
    checks.fail("the machine has a Boot clock, a PCI root bus and memory for a work area")
  }
  work.free()

  let restored = heap.restored
  checks.report(&context)
  context.expect(restored, "the heap returned to its starting state")
  write(&context.capture, "nvme", nvme)
  write(&context.capture, "virtio-blk", virtio)
  write(&context.capture, "ufs", ufs)
  context.completeBehavior()
}

func debugDumpCases() -> [GuestCase] {
  [
    GuestCase("trace.debug-dump") { context in
      measuredCaseBehavior(
        &context, rowKind: "trace-behavior", health: "tarwin-trace-health",
        behavior: "debug-dump", debugDump)
    }
  ]
}
