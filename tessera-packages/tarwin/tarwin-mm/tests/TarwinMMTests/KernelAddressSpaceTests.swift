import TarwinMM
import Testing

@Test func kernelRegionsAreDisjointRandomizedAndNeverWritableExecutable() {
  var storage = [KernelRegion](repeating: KernelRegion(), count: 5)
  storage.withUnsafeMutableBufferPointer { regions in
    let kernelBase = UInt64(0) &- (UInt64(1) << 47)
    var layoutIndex = KernelAddressLayoutIndex()
    guard let layout = KernelAddressLayout(
      regions: regions, index: &layoutIndex, architecture: .x64, userBits: 47)
    else {
      Issue.record("kernel layout")
      return
    }
    let direct = layout.install(kind: .directMap, base: kernelBase + 0x1000, size: 0x10000, randomSlide: nil)
    let stack = layout.install(kind: .kernelStack, base: kernelBase + 0x20000, size: 0x4000, randomSlide: 0)
    let overlap = layout.install(kind: .perCPU, base: kernelBase + 0x21000, size: 0x4000, randomSlide: 0)
    let unrandomized = layout.install(kind: .perCPU, base: kernelBase + 0x30000, size: 0x4000, randomSlide: nil)
    let percpu = layout.install(kind: .perCPU, base: kernelBase + 0x30000, size: 0x4000, randomSlide: 4096)
    let code = layout.install(kind: .code, base: kernelBase + 0x40000, size: 0x4000, randomSlide: nil)
    let tables = layout.install(kind: .pageTables, base: kernelBase + 0x50000, size: 0x4000, randomSlide: nil)
    let lowHalf = layout.install(kind: .allocator, base: 0x60000, size: 0x4000, randomSlide: 0)
    #expect(direct && stack && !overlap && !unrandomized && percpu && code && tables && !lowHalf)

    let directExecute = layout.permits(kernelBase + 0x1000, length: 16, write: false, execute: true)
    let directWrite = layout.permits(kernelBase + 0x1000, length: 16, write: true, execute: false)
    let stackWrite = layout.permits(kernelBase + 0x20000, length: 16, write: true, execute: false)
    let stackExecute = layout.permits(kernelBase + 0x20000, length: 16, write: false, execute: true)
    let codeExecute = layout.permits(kernelBase + 0x40000, length: 16, write: false, execute: true)
    let codeWrite = layout.permits(kernelBase + 0x40000, length: 16, write: true, execute: false)
    let writableTables = layout.pageTablesWritable()
    let tableWrite = layout.permits(kernelBase + 0x50000, length: 16, write: true, execute: false)
    #expect(!directExecute && directWrite && stackWrite && !stackExecute)
    #expect(codeExecute && !codeWrite && writableTables && tableWrite)
  }
}

@Test func pageTableRegionsSupplyExactBootWriteAndSealEvidence() {
  var storage = [KernelRegion](repeating: KernelRegion(), count: 6)
  storage.withUnsafeMutableBufferPointer { regions in
    let kernelBase = UInt64(0) &- (UInt64(1) << 47)
    var layoutIndex = KernelAddressLayoutIndex()
    guard var layout = KernelAddressLayout(
      regions: regions, index: &layoutIndex, architecture: .x64, userBits: 47)
    else {
      Issue.record("kernel layout")
      return
    }
    #expect(layout.install(kind: .pageTables, base: kernelBase + 0x50000, size: 0x4000, randomSlide: nil))
    #expect(layout.install(kind: .kernelStack, base: kernelBase + 0x20000, size: 0x4000, randomSlide: 0))
    #expect(layout.install(kind: .pageTables, base: kernelBase + 0x60000, size: 0x2000, randomSlide: nil))
    #expect(layout.install(kind: .directMap, base: kernelBase + 0x10000, size: 0x4000, randomSlide: nil))

    #expect(layout.containsPageTableMemory(kernelBase + 0x50000, length: 0x4000))
    #expect(layout.containsPageTableMemory(kernelBase + 0x51000, length: 0x1000))
    #expect(!layout.containsPageTableMemory(kernelBase + 0x51000, length: 0x5000))
    #expect(!layout.containsPageTableMemory(kernelBase + 0x20000, length: 0x1000))
    #expect(!layout.containsPageTableMemory(kernelBase + 0x58000, length: 0x1000))
    #expect(!layout.containsPageTableMemory(kernelBase + 0x50000, length: 0))
    #expect(layout.lastLookupProbeCount() == 0)

    var visited: [(UInt64, UInt64)] = []
    let completed = layout.forEachPageTableRegion { base, size in
      visited.append((base, size))
      return true
    }
    #expect(completed)
    #expect(visited.count == 2)
    #expect(visited[0].0 == kernelBase + 0x50000 && visited[0].1 == 0x4000)
    #expect(visited[1].0 == kernelBase + 0x60000 && visited[1].1 == 0x2000)

    var stopped: [UInt64] = []
    let stoppedEarly = layout.forEachPageTableRegion { base, _ in
      stopped.append(base)
      return false
    }
    #expect(!stoppedEarly)
    #expect(stopped == [kernelBase + 0x50000])

    layout.finishBoot()
    #expect(layout.containsPageTableMemory(kernelBase + 0x60000, length: 0x2000))
    #expect(!layout.permits(kernelBase + 0x60000, length: 16, write: true, execute: false))
  }
}

@Test func aarch64LPA2WidensOnlyTheKernelHighHalf() {
  let kernel47 = UInt64(0) &- (UInt64(1) << 47)
  let kernel52 = UInt64(0) &- (UInt64(1) << 52)
  #expect(kernelAddressWidth(.aarch64, userBits: 47) == 47)
  #expect(kernelAddressWidth(.aarch64, userBits: 47, aarch64LPA2: true) == 52)
  #expect(kernelAddressWidth(.x64, userBits: 47, aarch64LPA2: true) == nil)
  #expect(kernelAddressRangeContains(.aarch64, userBits: 47, address: kernel47, length: 4096))
  #expect(!kernelAddressRangeContains(.aarch64, userBits: 47, address: kernel52, length: 4096))
  #expect(
    kernelAddressRangeContains(
      .aarch64, userBits: 47, address: kernel52, length: 4096, aarch64LPA2: true))
  #expect(
    !kernelAddressRangeContains(
      .x64, userBits: 47, address: kernel52, length: 4096, aarch64LPA2: true))

  var storage = [KernelRegion](repeating: KernelRegion(), count: 1)
  storage.withUnsafeMutableBufferPointer { regions in
    var layoutIndex = KernelAddressLayoutIndex()
    guard let lpa2Layout = KernelAddressLayout(
      regions: regions, index: &layoutIndex, architecture: .aarch64, userBits: 47,
      aarch64LPA2: true)
    else {
      Issue.record("LPA2 layout")
      return
    }
    let lpa2Direct = lpa2Layout.install(
      kind: .directMap, base: kernel52, size: 4096, randomSlide: nil)
    #expect(lpa2Direct)
  }
  storage.withUnsafeMutableBufferPointer { regions in
    var layoutIndex = KernelAddressLayoutIndex()
    guard let baseLayout = KernelAddressLayout(
      regions: regions, index: &layoutIndex, architecture: .aarch64, userBits: 47)
    else {
      Issue.record("base layout")
      return
    }
    let widenedDirect = baseLayout.install(
      kind: .directMap, base: kernel52, size: 4096, randomSlide: nil)
    let ordinaryDirect = baseLayout.install(
      kind: .directMap, base: kernel47, size: 4096, randomSlide: nil)
    #expect(!widenedDirect && ordinaryDirect)
  }
}

@Test func bootFinishSealsPageTablesAndBranchTargetsRejectWritableMemory() {
  var storage = [KernelRegion](repeating: KernelRegion(), count: 2)
  storage.withUnsafeMutableBufferPointer { regions in
    let kernelBase = UInt64(0) &- (UInt64(1) << 47)
    var layoutIndex = KernelAddressLayoutIndex()
    guard var layout = KernelAddressLayout(
      regions: regions, index: &layoutIndex, architecture: .x64, userBits: 47)
    else {
      Issue.record("kernel layout")
      return
    }
    let installed = layout.install(kind: .pageTables, base: kernelBase + 0x50000, size: 0x4000, randomSlide: nil)
    let writableBefore = layout.pageTablesWritable()
    layout.finishBoot()
    let writableAfter = layout.pageTablesWritable()
    let writeAfter = layout.permits(kernelBase + 0x50000, length: 16, write: true, execute: false)
    let readAfter = layout.permits(kernelBase + 0x50000, length: 16, write: false, execute: false)
    #expect(installed && writableBefore && !writableAfter && !writeAfter && readAfter)

    let pads: [UInt64] = [0x41000, 0x42000]
    pads.withUnsafeBufferPointer { landingPads in
      let valid = validKernelBranchTarget(target: 0x41000, landingPads: landingPads, writable: false)
      let writable = validKernelBranchTarget(target: 0x41000, landingPads: landingPads, writable: true)
      let missing = validKernelBranchTarget(target: 0x43000, landingPads: landingPads, writable: false)
      #expect(valid && !writable && !missing)
      let indexValid = kernelLandingPadIndexValid(landingPads)
      let unsortedPads: [UInt64] = [0x42000, 0x41000]
      let unsortedRejected = unsortedPads.withUnsafeBufferPointer { pads in
        !kernelLandingPadIndexValid(pads)
      }
      #expect(indexValid && unsortedRejected)
    }
  }
}


@Test func kernelLandingPadLookupStaysLogarithmicAtScale() {
  let count = 4096
  let pads = (0..<count).map { UInt64(0x1000 + $0 * 16) }
  pads.withUnsafeBufferPointer { landingPads in
    #expect(kernelLandingPadIndexValid(landingPads))
    var hitProbes = 0
    var missProbes = 0
    let hit = validKernelBranchTarget(
      target: landingPads[count - 1], landingPads: landingPads, writable: false,
      probes: &hitProbes)
    let miss = validKernelBranchTarget(
      target: landingPads[count - 1] + 8, landingPads: landingPads, writable: false,
      probes: &missProbes)
    #expect(hit && !miss)
    // Twelve halvings cover 4,096 entries; unrelated kernel code outside the
    // search path is never inspected.
    #expect(hitProbes <= 12 && missProbes <= 12)
  }
}

@Test func kernelRegionLayoutStaysProbeBoundedAtScale() {
  let capacity = 1024
  let population = 256
  var storage = [KernelRegion](repeating: KernelRegion(), count: capacity)
  storage.withUnsafeMutableBufferPointer { regions in
    var layoutIndex = KernelAddressLayoutIndex()
    guard let layout = KernelAddressLayout(
      regions: regions, index: &layoutIndex, architecture: .x64, userBits: 47)
    else {
      Issue.record("kernel layout")
      return
    }
    let kernelBase = UInt64(0) &- (UInt64(1) << 47)
    var maximumMutationProbes = 0

    // Provision far more fixed slots than the active boot population. A scan
    // of that provisioned capacity would immediately exceed the probe budget;
    // the exact free list and AVL must not care.
    for step in 0..<population {
      let ordinal = UInt64((step * 167) % population)
      let base = kernelBase + 0x1000 + ordinal * 0x2000
      let kind: KernelRegionKind = ordinal & 1 == 0 ? .pageTables : .directMap
      let installed = layout.install(kind: kind, base: base, size: 4096, randomSlide: nil)
      #expect(installed)
      maximumMutationProbes = max(maximumMutationProbes, layout.lastMutationProbeCount())
    }
    #expect(layout.activeRegionCount() == population)
    #expect(maximumMutationProbes < 64)

    var maximumLookupProbes = 0
    for ordinal in stride(from: 0, to: population, by: 17) {
      let base = kernelBase + 0x1000 + UInt64(ordinal) * 0x2000
      let writePermitted = layout.permits(base + 128, length: 128, write: true, execute: false)
      let executePermitted = layout.permits(base + 128, length: 128, write: false, execute: true)
      #expect(writePermitted)
      #expect(!executePermitted)
      maximumLookupProbes = max(maximumLookupProbes, layout.lastLookupProbeCount())
      let guardPermitted = layout.permits(base + 4096, length: 16, write: true, execute: false)
      #expect(!guardPermitted)
    }
    #expect(maximumLookupProbes < 32)

    maximumLookupProbes = 0
    for ordinal in stride(from: 0, to: population, by: 17) {
      let base = kernelBase + 0x1000 + UInt64(ordinal) * 0x2000
      let tableMemory = layout.containsPageTableMemory(base + 128, length: 128)
      #expect(tableMemory == (ordinal & 1 == 0))
      maximumLookupProbes = max(maximumLookupProbes, layout.lastLookupProbeCount())
      let edgeMemory = layout.containsPageTableMemory(base + 2048, length: 4096)
      #expect(!edgeMemory)
      maximumLookupProbes = max(maximumLookupProbes, layout.lastLookupProbeCount())
    }
    // Kind evidence is the same tree-path proof as a permission lookup: it
    // does not scan other boot regions or the provisioned spare capacity.
    #expect(maximumLookupProbes < 32)

    // Overlap rejection is an exact predecessor proof, not a scan of all
    // active kernel regions or the larger provisioned table.
    let overlapping = layout.install(
      kind: .directMap, base: kernelBase + 0x1000 + 0x2000, size: 4096, randomSlide: nil)
    let overlapProbes = layout.lastMutationProbeCount()
    let farFree = layout.install(
      kind: .directMap, base: kernelBase + 0x1000 + UInt64(population) * 0x2000,
      size: 4096, randomSlide: nil)
    #expect(!overlapping)
    #expect(overlapProbes < 32)
    #expect(farFree)
    #expect(layout.activeRegionCount() == population + 1)
  }
}

@Test func directMapBlocksCoverOwnedPhysicalMemoryExactly() {
  let gib = UInt64(1) << 30
  var entries = [
    PhysicalMemoryMapEntry(base: 1024 * 1024, length: 2 * 1024 * 1024, kind: .usable),
    // Reserved and unusable descriptors are outside kernel ownership and do
    // not force cacheable direct-map aliases of possible MMIO or bad memory.
    PhysicalMemoryMapEntry(base: 8 * 1024 * 1024, length: 1024 * 1024, kind: .reserved),
    PhysicalMemoryMapEntry(base: gib - 4096, length: 4096, kind: .bootInformation),
    PhysicalMemoryMapEntry(base: gib, length: 4096, kind: .acpiReclaimable),
    PhysicalMemoryMapEntry(base: gib + 4096, length: 4096, kind: .unusable),
  ]
  var complete = [
    KernelDirectMapBlock(physicalBase: 0, length: gib),
    KernelDirectMapBlock(physicalBase: gib, length: gib),
  ]
  entries.withUnsafeBufferPointer { map in
    complete.withUnsafeBufferPointer { blocks in
      #expect(validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .x64))
      #expect(validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .rv64))
      #expect(!validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .aarch64))
    }

    let missing = [complete[0]]
    missing.withUnsafeBufferPointer { blocks in
      #expect(!validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .x64))
    }
    let extra = complete + [KernelDirectMapBlock(physicalBase: 2 * gib, length: gib)]
    extra.withUnsafeBufferPointer { blocks in
      #expect(!validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .x64))
    }
    let misaligned = [
      KernelDirectMapBlock(physicalBase: 4096, length: gib),
      KernelDirectMapBlock(physicalBase: gib, length: gib),
    ]
    misaligned.withUnsafeBufferPointer { blocks in
      #expect(!validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .x64))
    }
    let wrongSize = [
      KernelDirectMapBlock(physicalBase: 0, length: gib / 2),
      KernelDirectMapBlock(physicalBase: gib, length: gib),
    ]
    wrongSize.withUnsafeBufferPointer { blocks in
      #expect(!validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .x64))
    }
    let overlapping = [
      KernelDirectMapBlock(physicalBase: 0, length: gib),
      KernelDirectMapBlock(physicalBase: gib / 2, length: gib),
    ]
    overlapping.withUnsafeBufferPointer { blocks in
      #expect(!validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .x64))
    }
    let gap = [
      KernelDirectMapBlock(physicalBase: 0, length: gib),
      KernelDirectMapBlock(physicalBase: 2 * gib, length: gib),
    ]
    gap.withUnsafeBufferPointer { blocks in
      #expect(!validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .x64))
    }

    let reservedOnly = [
      PhysicalMemoryMapEntry(base: 8 * 1024 * 1024, length: 1024 * 1024, kind: .reserved),
      PhysicalMemoryMapEntry(base: 16 * 1024 * 1024, length: 1024 * 1024, kind: .unusable),
    ]
    reservedOnly.withUnsafeBufferPointer { reservedMap in
      complete.withUnsafeBufferPointer { blocks in
        #expect(!validKernelDirectMapBlocks(entries: reservedMap, blocks: blocks, architecture: .x64))
      }
    }
  }
}

@Test func directMapValidationRejectsAnInteriorEmptyBlock() {
  let gib = UInt64(1) << 30
  let entries = [
    PhysicalMemoryMapEntry(base: 4096, length: 4096, kind: .usable),
    PhysicalMemoryMapEntry(base: 2 * gib, length: 4096, kind: .usable),
  ]
  let withEmptyInterior = [
    KernelDirectMapBlock(physicalBase: 0, length: gib),
    KernelDirectMapBlock(physicalBase: gib, length: gib),
    KernelDirectMapBlock(physicalBase: 2 * gib, length: gib),
  ]
  entries.withUnsafeBufferPointer { map in
    withEmptyInterior.withUnsafeBufferPointer { blocks in
      // The middle block covers no owned byte. It must be rejected by proof,
      // not skipped or allowed to make validation fail to advance.
      #expect(!validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .x64))
    }
  }
}

@Test func directMapPlannerEmitsExactlyTheValidatedPhysicalCoverage() {
  let gib = UInt64(1) << 30
  let entries = [
    PhysicalMemoryMapEntry(base: 1024 * 1024, length: 2 * 1024 * 1024, kind: .usable),
    PhysicalMemoryMapEntry(base: 8 * 1024 * 1024, length: 1024 * 1024, kind: .reserved),
    PhysicalMemoryMapEntry(base: gib - 4096, length: 4096, kind: .bootInformation),
    PhysicalMemoryMapEntry(base: gib, length: 4096, kind: .acpiReclaimable),
    PhysicalMemoryMapEntry(base: gib + 4096, length: 4096, kind: .unusable),
    PhysicalMemoryMapEntry(base: 3 * gib + 4096, length: 4096, kind: .firmwareRuntimeData),
  ]
  var output = [KernelDirectMapBlock](repeating: KernelDirectMapBlock(physicalBase: 0, length: 0), count: 4)
  entries.withUnsafeBufferPointer { map in
    let planned = output.withUnsafeMutableBufferPointer { blocks in
      planKernelDirectMapBlocks(entries: map, into: blocks, architecture: .x64)
    }
    #expect(planned == 3)
    #expect(output[0] == KernelDirectMapBlock(physicalBase: 0, length: gib))
    #expect(output[1] == KernelDirectMapBlock(physicalBase: gib, length: gib))
    #expect(output[2] == KernelDirectMapBlock(physicalBase: 3 * gib, length: gib))
    #expect(output[3] == KernelDirectMapBlock(physicalBase: 0, length: 0))

    output.withUnsafeBufferPointer { plannedBlocks in
      let prefix = UnsafeBufferPointer(start: plannedBlocks.baseAddress, count: 3)
      #expect(validKernelDirectMapBlocks(entries: map, blocks: prefix, architecture: .x64))
    }

    var short = [KernelDirectMapBlock](repeating: KernelDirectMapBlock(physicalBase: 0, length: 0), count: 2)
    let shortPlan = short.withUnsafeMutableBufferPointer { blocks in
      planKernelDirectMapBlocks(entries: map, into: blocks, architecture: .x64)
    }
    #expect(shortPlan == nil)
    #expect(short.allSatisfy { $0 == KernelDirectMapBlock(physicalBase: 0, length: 0) })
  }
}

@Test func directMapPlannerUsesTheArchitectureBlockForms() {
  let small = largePageSize(.aarch64, kind: .aarch64Block32MiB)
  let large = largePageSize(.aarch64, kind: .aarch64Direct64GiB)
  let entries = [PhysicalMemoryMapEntry(base: 0, length: small, kind: .usable)]
  var one = [KernelDirectMapBlock](repeating: KernelDirectMapBlock(physicalBase: 0, length: 0), count: 1)
  entries.withUnsafeBufferPointer { map in
    let aarch64 = one.withUnsafeMutableBufferPointer { blocks in
      planKernelDirectMapBlocks(entries: map, into: blocks, architecture: .aarch64)
    }
    #expect(aarch64 == 1)
    #expect(one[0] == KernelDirectMapBlock(physicalBase: 0, length: small))
    one[0] = KernelDirectMapBlock(physicalBase: 0, length: 0)
    let lpa2 = one.withUnsafeMutableBufferPointer { blocks in
      planKernelDirectMapBlocks(entries: map, into: blocks, architecture: .aarch64, aarch64LPA2: true)
    }
    #expect(lpa2 == 1)
    // A sparse or partial 64 GiB window still uses the smaller aarch64 block;
    // LPA2 does not widen ownership over memory the map did not give the kernel.
    #expect(one[0] == KernelDirectMapBlock(physicalBase: 0, length: small))
    let wrongArchitecture = one.withUnsafeMutableBufferPointer { blocks in
      planKernelDirectMapBlocks(entries: map, into: blocks, architecture: .x64, aarch64LPA2: true)
    }
    #expect(wrongArchitecture == nil)
  }

  let contiguousEntries = [
    PhysicalMemoryMapEntry(base: 0, length: large + small, kind: .usable)
  ]
  var pair = [KernelDirectMapBlock](repeating: KernelDirectMapBlock(physicalBase: 0, length: 0), count: 2)
  contiguousEntries.withUnsafeBufferPointer { map in
    let planned = pair.withUnsafeMutableBufferPointer { blocks in
      planKernelDirectMapBlocks(entries: map, into: blocks, architecture: .aarch64, aarch64LPA2: true)
    }
    #expect(planned == 2)
    #expect(pair[0] == KernelDirectMapBlock(physicalBase: 0, length: large))
    #expect(pair[1] == KernelDirectMapBlock(physicalBase: large, length: small))
    pair.withUnsafeBufferPointer { blocks in
      #expect(
        validKernelDirectMapBlocks(
          entries: map, blocks: blocks, architecture: .aarch64, aarch64LPA2: true))
    }
  }
}

@Test func directMapPlannerEmitsASharedSmallBlockOnceAcrossAHole() {
  let small = largePageSize(.aarch64, kind: .aarch64Block32MiB)
  let entries = [
    PhysicalMemoryMapEntry(base: 0, length: 4096, kind: .usable),
    PhysicalMemoryMapEntry(base: 4096, length: 4096, kind: .reserved),
    PhysicalMemoryMapEntry(base: 8192, length: 4096, kind: .usable),
    PhysicalMemoryMapEntry(base: small, length: 4096, kind: .usable),
  ]
  var output = [KernelDirectMapBlock](repeating: KernelDirectMapBlock(physicalBase: 0, length: 0), count: 2)
  entries.withUnsafeBufferPointer { map in
    let planned = output.withUnsafeMutableBufferPointer { blocks in
      planKernelDirectMapBlocks(entries: map, into: blocks, architecture: .aarch64)
    }
    #expect(planned == 2)
    #expect(output[0] == KernelDirectMapBlock(physicalBase: 0, length: small))
    #expect(output[1] == KernelDirectMapBlock(physicalBase: small, length: small))
    output.withUnsafeBufferPointer { blocks in
      #expect(validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .aarch64))
    }
  }
}

@Test func directMapPlannerScalesWithMapAndEmittedBlocks() {
  let count = 512
  let gib = UInt64(1) << 30
  var entries: [PhysicalMemoryMapEntry] = []
  for ordinal in 0..<count {
    entries.append(PhysicalMemoryMapEntry(base: UInt64(ordinal) * gib, length: 4096, kind: .usable))
  }
  var output = [KernelDirectMapBlock](
    repeating: KernelDirectMapBlock(physicalBase: 0, length: 0), count: count)
  entries.withUnsafeBufferPointer { map in
    let planned = output.withUnsafeMutableBufferPointer { blocks in
      planKernelDirectMapBlocks(entries: map, into: blocks, architecture: .rv64)
    }
    #expect(planned == count)
    #expect(output[count - 1] == KernelDirectMapBlock(physicalBase: UInt64(count - 1) * gib, length: gib))
    output.withUnsafeBufferPointer { blocks in
      #expect(validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .rv64))
    }
  }
}

/// §13.2: the aarch64 direct map is built from 32 MiB blocks, and from
/// 64 GiB blocks only where FEAT_LPA2 is in use.
@Test func aarch64DirectMapUsesItsLargestBlockOnlyWithLPA2() {
  let small = largePageSize(.aarch64, kind: .aarch64Block32MiB)
  let large = largePageSize(.aarch64, kind: .aarch64Direct64GiB)
  let entries = [
    PhysicalMemoryMapEntry(base: 16384, length: small, kind: .usable),
    PhysicalMemoryMapEntry(base: large, length: 16384, kind: .usable),
  ]
  let fine = [
    KernelDirectMapBlock(physicalBase: 0, length: small),
    KernelDirectMapBlock(physicalBase: small, length: small),
    KernelDirectMapBlock(physicalBase: large, length: small),
  ]
  let coarse = [
    KernelDirectMapBlock(physicalBase: 0, length: large),
    KernelDirectMapBlock(physicalBase: large, length: large),
  ]
  let mixed = [
    KernelDirectMapBlock(physicalBase: 0, length: large),
    KernelDirectMapBlock(physicalBase: large, length: small),
  ]
  entries.withUnsafeBufferPointer { map in
    fine.withUnsafeBufferPointer { blocks in
      #expect(validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .aarch64))
      #expect(
        validKernelDirectMapBlocks(
          entries: map, blocks: blocks, architecture: .aarch64, aarch64LPA2: true))
      // The feature belongs to aarch64; claiming it elsewhere validates nothing.
      #expect(
        !validKernelDirectMapBlocks(
          entries: map, blocks: blocks, architecture: .x64, aarch64LPA2: true))
    }
    for blocks in [coarse, mixed] {
      blocks.withUnsafeBufferPointer { blocks in
        #expect(!validKernelDirectMapBlocks(entries: map, blocks: blocks, architecture: .aarch64))
        #expect(
          validKernelDirectMapBlocks(
            entries: map, blocks: blocks, architecture: .aarch64, aarch64LPA2: true))
      }
    }
  }
  #expect(kernelDirectMapBlockLength(.aarch64) == small)
  #expect(kernelDirectMapBlockLength(.aarch64, aarch64LPA2: true) == large)
}

@Test func directMapValidationScalesLinearlyWithInputDescriptors() {
  let count = 512
  let gib = UInt64(1) << 30
  var entries: [PhysicalMemoryMapEntry] = []
  var blocks: [KernelDirectMapBlock] = []
  for ordinal in 0..<count {
    let base = UInt64(ordinal) * gib
    entries.append(PhysicalMemoryMapEntry(base: base, length: 4096, kind: .usable))
    blocks.append(KernelDirectMapBlock(physicalBase: base, length: gib))
  }
  entries.withUnsafeBufferPointer { map in
    blocks.withUnsafeBufferPointer { directBlocks in
      #expect(validKernelDirectMapBlocks(entries: map, blocks: directBlocks, architecture: .x64))
    }
  }
}
