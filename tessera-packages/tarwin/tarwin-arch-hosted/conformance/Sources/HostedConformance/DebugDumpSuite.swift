import TarwinArchHostedMachine
import TarwinDebugImage

// `trace.debug-dump` (Tarwin.md section 34.1; section 28.4 rule 3) executed
// on the hosted machine. The debug image's production polled NVMe writer
// takes over the machine's own NVMe controller through its register block
// alone — one admin and one I/O queue pair in the work area, one command in
// flight, completion found by reading the completion memory — and the
// production `writeKernelDump` writes a full kernel memory dump to the dump
// partition. The controller's DMA moves queue entries, completions and
// payload through the machine's IOMMU under the controller's requester
// identity, exactly as the hardware does; the composition maps only the
// work area for it, as section 28.4 requires at panic time, so any transfer
// outside it is an IOMMU fault the case counts.
//
// Time is the machine's manual counter: the writer's calibrated stall
// advances it, so command execution, enable transitions and completion
// visibility are the machine's own clocked-device behavior rather than a
// host sleep. What reached the medium is judged through the controller's
// read-only medium inspection, byte-exact against the memory the dump is of,
// with the production dump reader validating the committed layout.

private let hostedDumpPage = 4096
private let hostedDumpMemoryBytes = 6 << 20
private let hostedDumpWorkPages = 5 + 256

// The namespace geometry: a 128-block lead-in the dump must not touch, the
// partition, and a tail after it.
private let hostedDumpFirstBlock: UInt64 = 128
private let hostedDumpPartitionBlocks: UInt64 = 1024
private let hostedDumpNamespaceBlocks: UInt64 = 1280
private let hostedDumpDevice: UInt64 = 42
private let hostedDumpMediumBlock = 4096

/// The dumped ranges, as offsets into the memory and lengths. Neither
/// offsets nor lengths are multiples of a block, exactly as the on-target
/// case shapes them.
private func hostedDumpRange(_ index: UInt64) -> (offset: UInt64, bytes: UInt64) {
  switch index {
  case 0: return (0, 3 &* 4096 &+ 17)
  case 1: return ((1 << 20) &+ 5, (3 << 20) &+ 12_345)
  default: return (5 << 20, 512)
  }
}
private let hostedDumpRangeCount: UInt64 = 3

#if arch(arm64)
  private let hostedDumpArchitecture = DumpArchitecture.aarch64
#elseif arch(x86_64)
  private let hostedDumpArchitecture = DumpArchitecture.x64
#else
  private let hostedDumpArchitecture = DumpArchitecture.rv64
#endif

/// Fills the memory from `seed`; the unchanged-memory check regenerates the
/// same sequence.
private func hostedDumpFill(_ memory: UnsafeMutableRawBufferPointer, seed: UInt64) {
  var state = seed
  var index = 0
  while index &+ 8 <= memory.count {
    state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
    memory.storeBytes(of: state.littleEndian, toByteOffset: index, as: UInt64.self)
    index &+= 8
  }
}

/// The register access the writers are a composition's for: machine MMIO
/// through the mapped register block, and a calibrated stall that advances
/// the machine's counter — device time is machine time, so a stalled writer
/// observes the controller's own clocked execution rather than waiting out
/// a host clock. A load the machine refuses reads as a controller that is
/// gone, the convention the writers already use for hardware removal.
private struct HostedDumpAccess: PolledDeviceAccess {
  let machine: HostedMachine

  func load(_ address: UInt64, width: UInt8) -> UInt32 {
    guard let value = machine.mmioLoad(address, width: Int(width)) else { return UInt32.max }
    return UInt32(truncatingIfNeeded: value)
  }

  func store(_ address: UInt64, width: UInt8, _ value: UInt32) {
    _ = machine.mmioStore(UInt64(value), to: address, width: Int(width))
  }

  func stall(microseconds: UInt64) {
    _ = machine.advanceCounter(by: max(microseconds, 1))
  }
}

/// The allocations and device composition of one run, owned together so a
/// case failure mid-sequence still frees everything.
private final class HostedDumpRig {
  let machine: HostedMachine
  let unit: HostedIOMMU
  let controller: HostedNVMeController
  let domain: HostedDMADomain
  let mapping: HostedDeviceMapping
  /// The work area, page-aligned and contiguous in the device domain.
  let workMemory: UnsafeMutableRawPointer
  let workPageCount: Int
  let workIOVA: UInt64
  /// The memory the dump is of. The device is never given its address: the
  /// writer copies it through the transfer buffer, so it is deliberately
  /// not in the device domain.
  let memory: UnsafeMutableRawBufferPointer
  /// The physical base the composition tells the dump the memory sits at.
  let physicalBase: UInt64 = 0x1_0000_0000

  private init(
    machine: HostedMachine, unit: HostedIOMMU, controller: HostedNVMeController,
    domain: HostedDMADomain, mapping: HostedDeviceMapping, workMemory: UnsafeMutableRawPointer,
    memory: UnsafeMutableRawBufferPointer
  ) {
    self.machine = machine
    self.unit = unit
    self.controller = controller
    self.domain = domain
    self.mapping = mapping
    self.workPageCount = hostedDumpWorkPages
    self.workMemory = workMemory
    self.workIOVA = 0x4000_0000
    self.memory = memory
  }

  /// Composes the machine's storage for one dump: the controller on the
  /// machine counter, its requester attached to a domain that maps the work
  /// area and nothing else, and the register block in kernel device memory.
  static func make(machine: HostedMachine) -> HostedDumpRig? {
    guard let unit = HostedIOMMU(
      pageBytes: 4096, addressBits: 48, domainCapacity: 4,
      translationCacheEntries: 64),
      let controller = HostedNVMeController(
        machine: machine, memoryAccess: unit,
        namespaces: [HostedNVMeNamespaceDescription(blocks: hostedDumpNamespaceBlocks)!],
        queueCapacity: 16, executionTicks: 100, readyTicks: 50,
        standaloneDevice: hostedDumpDevice),
      let domain = unit.createDomain()
    else { return nil }

    let workMemory = UnsafeMutableRawPointer.allocate(
      byteCount: hostedDumpWorkPages * hostedDumpPage, alignment: hostedDumpPage)
    workMemory.initializeMemory(
      as: UInt8.self, repeating: 0, count: hostedDumpWorkPages * hostedDumpPage)
    let memory = UnsafeMutableRawBufferPointer.allocate(
      byteCount: hostedDumpMemoryBytes, alignment: hostedDumpPage)
    memory.initializeMemory(as: UInt8.self, repeating: 0, count: hostedDumpMemoryBytes)

    guard unit.attach(device: hostedDumpDevice, to: domain),
      unit.map(
        domain, address: 0x4000_0000, host: workMemory, pageCount: hostedDumpWorkPages,
        access: [.deviceRead, .deviceWrite]),
      let mapping = machine.mapDeviceMemory(
        controller, byteCount: HostedNVMeController.registerBytes)
    else {
      memory.deallocate()
      workMemory.deallocate()
      return nil
    }
    return HostedDumpRig(
      machine: machine, unit: unit, controller: controller, domain: domain, mapping: mapping,
      workMemory: workMemory, memory: memory)
  }

  deinit {
    memory.deallocate()
    workMemory.deallocate()
  }

  func extent(_ index: UInt64) -> DumpExtent {
    let item = hostedDumpRange(index)
    return DumpExtent(base: physicalBase &+ item.offset, bytes: item.bytes)
  }

  /// The direct-map resolution the composition gives the writer: a physical
  /// address inside the memory resolves to where the kernel reads it.
  func map(_ extent: DumpExtent) -> UnsafeRawPointer? {
    guard let base = memory.baseAddress, extent.base >= physicalBase,
      extent.bytes <= UInt64(memory.count),
      extent.base &- physicalBase <= UInt64(memory.count) &- extent.bytes
    else { return nil }
    return UnsafeRawPointer(base + Int(extent.base &- physicalBase))
  }

  /// Whether every byte of the namespace outside the block range the dump
  /// occupies reads as never written. `imageBlocks` counts whole partition
  /// blocks from the partition's first.
  func mediumUntouchedOutside(imageBlocks: UInt64) -> Bool {
    let imageStart = hostedDumpFirstBlock
    let imageEnd = hostedDumpFirstBlock &+ imageBlocks
    var block: UInt64 = 0
    while block < hostedDumpNamespaceBlocks {
      if block < imageStart || block >= imageEnd {
        var index = 0
        while index < hostedDumpMediumBlock {
          if controller.mediumByte(nsid: 1, block: block, byte: index) != 0 { return false }
          index &+= 1
        }
      }
      block &+= 1
    }
    return true
  }
}

private func hostedDumpEvidence(
  _ rows: inout [String], _ failures: inout [String], behavior: String, passed: Bool
) {
  rows.append("trace-behavior\t\(behavior)\t\(passed ? "completed-passed" : "completed-failed")")
  if !passed { failures.append(behavior) }
}

/// `trace.debug-dump`: the production polled NVMe dump writer and dump
/// layout over the hosted controller, the IOMMU and the machine counter.
public func makeDebugDumpCase() -> HostedCase {
  HostedCase(
    key: "trace.debug-dump", suite: HostedSuiteName.trace,
    title: "Production debug-image polled NVMe memory dump over the hosted controller"
  ) { context in
    var rows: [String] = []
    var failures: [String] = []
    let machine = context.machine
    guard let rig = HostedDumpRig.make(machine: machine) else {
      return .notVerified("the hosted storage composition refused its geometry")
    }
    let access = HostedDumpAccess(machine: machine)
    guard let area = PolledWorkArea(
      base: rig.workMemory, bus: rig.workIOVA,
      bytes: UInt64(rig.workPageCount * hostedDumpPage))
    else {
      return .notVerified("the work area is not one the writer can use")
    }
    let partition = DumpPartition(
      firstBlock: hostedDumpFirstBlock, blockCount: hostedDumpPartitionBlocks)
    let seed = machine.counter() | 1
    hostedDumpFill(rig.memory, seed: seed)
    let monotonic = machine.counter()

    func makeWriter(_ partition: DumpPartition) -> PolledNvme<HostedDumpAccess>? {
      PolledNvme(
        access: access, registers: rig.mapping.base, work: area, namespace: 1,
        partition: partition)
    }

    func dump(
      _ device: inout PolledNvme<HostedDumpAccess>, debugImage: Bool,
      extent: (UInt64) -> DumpExtent? = { rig.extent($0) },
      map: (DumpExtent) -> UnsafeRawPointer? = { rig.map($0) }
    ) -> KernelDumpResult {
      writeKernelDump(
        debugImage: debugImage, device: &device,
        context: DumpContext(
          architecture: hostedDumpArchitecture, imageBase: 0, directMapBase: rig.physicalBase,
          translationRoot: 0, monotonic: monotonic),
        extentCount: hostedDumpRangeCount, extent: extent, map: map)
    }

    // A partition that cannot hold the dump is refused whole, before
    // anything is written.
    if var small = makeWriter(DumpPartition(firstBlock: hostedDumpFirstBlock, blockCount: 4)) {
      let result = dump(&small, debugImage: true)
      hostedDumpEvidence(
        &rows, &failures, behavior: "small-partition-refused-whole", passed: result == .tooSmall)
    } else {
      hostedDumpEvidence(
        &rows, &failures, behavior: "small-partition-refused-whole", passed: false)
    }

    guard var device = makeWriter(partition) else {
      return .failed(
        "the production writer could not take the hosted controller over", rows: rows)
    }
    hostedDumpEvidence(
      &rows, &failures, behavior: "writer-offers-partition-and-whole-block-transfer",
      passed: device.blockCount == partition.blockCount
        && device.transfer.count >= Int(device.blockBytes)
        && UInt64(device.transfer.count) % device.blockBytes == 0)

    hostedDumpEvidence(
      &rows, &failures, behavior: "release-image-writes-no-dump",
      passed: dump(&device, debugImage: false) == .notDebugImage)

    // Extents that are not a sorted, disjoint list are refused before the
    // first block moves, and memory the composition cannot map leaves the
    // partition untouched.
    let unsorted = dump(
      &device, debugImage: true,
      extent: { index in
        if index == 0 { return rig.extent(1) }
        if index == 1 { return rig.extent(0) }
        return rig.extent(index)
      })
    hostedDumpEvidence(
      &rows, &failures, behavior: "unsorted-extents-refused-whole",
      passed: unsorted == .invalidExtents)
    let unmapped = dump(
      &device, debugImage: true,
      map: { extent in extent.base == rig.extent(1).base ? nil : rig.map(extent) })
    hostedDumpEvidence(
      &rows, &failures, behavior: "unmappable-extent-refused-whole",
      passed: unmapped == .unreadable)

    let result = dump(&device, debugImage: true)
    hostedDumpEvidence(
      &rows, &failures, behavior: "dump-written-and-committed", passed: result == .written)

    // The memory the dump is of is unchanged by having been dumped.
    var state = seed
    var memoryIntact = true
    var memoryIndex = 0
    while memoryIndex &+ 8 <= rig.memory.count {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      if UInt64(littleEndian: rig.memory.loadUnaligned(fromByteOffset: memoryIndex, as: UInt64.self))
        != state
      {
        memoryIntact = false
        break
      }
      memoryIndex &+= 8
    }
    hostedDumpEvidence(
      &rows, &failures, behavior: "dumped-memory-unchanged", passed: memoryIntact)

    // Every transfer the controller made stayed inside the work area the
    // composition mapped for it: nothing it was programmed with is an IOMMU
    // fault, and no completion or doorbell was lost or stray.
    hostedDumpEvidence(
      &rows, &failures, behavior: "no-transfer-outside-work-area",
      passed: rig.unit.takeFault() == nil)
    rows.append("trace-debug-dump\tlost-completions\t\(rig.controller.lostCompletionCount)")
    rows.append("trace-debug-dump\tstray-doorbells\t\(rig.controller.strayDoorbellCount)")
    hostedDumpEvidence(
      &rows, &failures, behavior: "no-lost-completion-or-stray-doorbell",
      passed: rig.controller.lostCompletionCount == 0 && rig.controller.strayDoorbellCount == 0)

    guard result == .written else {
      return .failed(
        "the dump was not written: \(failures.joined(separator: ","))", rows: rows)
    }

    // The production reader validates the committed layout whole — header,
    // sorted disjoint extent table and both checksums — off the medium.
    let readBuffer = UnsafeMutableRawBufferPointer.allocate(
      byteCount: 64 * hostedDumpMediumBlock, alignment: hostedDumpPage)
    defer { readBuffer.deallocate() }
    let readerRead: (UInt64, UInt64) -> Bool = { block, blocks in
      guard let base = readBuffer.baseAddress,
        block &+ blocks <= hostedDumpPartitionBlocks
      else { return false }
      var index: UInt64 = 0
      while index < blocks {
        let mediumBlock = hostedDumpFirstBlock &+ block &+ index
        var byte = 0
        while byte < hostedDumpMediumBlock {
          base.storeBytes(
            of: rig.controller.mediumByte(nsid: 1, block: mediumBlock, byte: byte),
            toByteOffset: Int(index) * hostedDumpMediumBlock + byte, as: UInt8.self)
          byte &+= 1
        }
        index &+= 1
      }
      return true
    }
    let header = readKernelDumpHeader(
      blockBytes: device.blockBytes, blockCount: partition.blockCount, buffer: readBuffer,
      read: readerRead)
    hostedDumpEvidence(
      &rows, &failures, behavior: "committed-header-reads-back", passed: header != nil)

    var verified = false
    var extentsMatch = false
    var contextBound = false
    var payloadExact = false
    var imageBlocks: UInt64 = 0
    if let header {
      verified = verifyKernelDump(header, buffer: readBuffer, read: readerRead)
      contextBound = header.context.monotonic == monotonic
        && header.context.architecture == hostedDumpArchitecture
        && header.context.directMapBase == rig.physicalBase
      var allExtents = header.extentCount == hostedDumpRangeCount
      var index: UInt64 = 0
      while index < header.extentCount {
        if let stored = kernelDumpExtent(header, index: index, buffer: readBuffer, read: readerRead)
        {
          if stored != rig.extent(index) { allExtents = false }
        } else {
          allExtents = false
        }
        index &+= 1
      }
      extentsMatch = allExtents
      let payloadBlocks = (header.payloadBytes + header.blockBytes - 1) / header.blockBytes
      imageBlocks = header.payloadBlock &+ payloadBlocks
      rows.append("trace-debug-dump\tpayload-bytes\t\(header.payloadBytes)")
      rows.append("trace-debug-dump\timage-blocks\t\(imageBlocks)")

      // Byte-exact payload: the bytes on the medium are the memory the
      // dump is of, extent after extent in table order.
      if header.payloadBytes
        == (0..<hostedDumpRangeCount).reduce(UInt64(0), { $0 &+ hostedDumpRange($1).bytes })
      {
        var exact = true
        var streamPosition: UInt64 = 0
        var extentIndex: UInt64 = 0
        while extentIndex < hostedDumpRangeCount && exact {
          let range = hostedDumpRange(extentIndex)
          var within: UInt64 = 0
          while within < range.bytes {
            let consumed = streamPosition &+ within
            let streamBlock = consumed / UInt64(hostedDumpMediumBlock)
            let streamByte = Int(consumed % UInt64(hostedDumpMediumBlock))
            let stored = rig.controller.mediumByte(
              nsid: 1, block: hostedDumpFirstBlock &+ header.payloadBlock &+ streamBlock,
              byte: streamByte)
            if stored != rig.memory[Int(range.offset &+ within)] {
              exact = false
              break
            }
            within &+= 1
          }
          streamPosition &+= range.bytes
          extentIndex &+= 1
        }
        payloadExact = exact
      }
    }
    hostedDumpEvidence(
      &rows, &failures, behavior: "production-reader-validates-dump", passed: verified)
    hostedDumpEvidence(
      &rows, &failures, behavior: "extent-table-exact", passed: extentsMatch)
    hostedDumpEvidence(
      &rows, &failures, behavior: "dump-context-binding", passed: contextBound)
    hostedDumpEvidence(
      &rows, &failures, behavior: "payload-byte-exact", passed: payloadExact)

    if imageBlocks != 0 {
      hostedDumpEvidence(
        &rows, &failures, behavior: "medium-outside-dump-untouched",
        passed: rig.mediumUntouchedOutside(imageBlocks: imageBlocks))
    } else {
      hostedDumpEvidence(
        &rows, &failures, behavior: "medium-outside-dump-untouched", passed: false)
    }

    rows.append("trace-debug-dump\tseed\t\(seed)")
    rows.append("trace-debug-dump\tmonotonic\t\(monotonic)")

    if failures.isEmpty {
      return .passed(
        "production polled NVMe dump written, validated and byte-exact on the hosted medium",
        rows: rows)
    }
    return .failed(
      "debug-dump observations failed: \(failures.joined(separator: ","))", rows: rows)
  }
}
