import KCore
@testable import Tarboot
import TarwinBoot

import Testing

private func soCSingleX64ProcessorHold() -> SecondaryProcessorHold {
  let admitted = [FirmwareProcessor.empty].withUnsafeBufferPointer { inventory in
    admitX64ApplicationProcessorHold(inventory: inventory, bootHardwareID: 0) { id in
      id == 0 ? .running : .notStarted
    }
  }
  guard let admitted else { preconditionFailure("single-processor x64 hold must admit") }
  return .x64(admitted)
}

private func soCSingleRV64ProcessorHold() -> SecondaryProcessorHold {
  let admitted = [FirmwareProcessor.empty].withUnsafeBufferPointer { inventory in
    admitRV64SecondaryHartHold(inventory: inventory, bootHardwareID: 0) { id in
      id == 0 ? .started : .stopped
    }
  }
  guard let admitted else { preconditionFailure("single-processor rv64 hold must admit") }
  return .rv64(admitted)
}

private func soCRealDigestArchive(extraMembers: [InventoryMember], overlayPaths: [String] = [])
  -> ArchiveBytes
{
  var archive = inventoryArchive(extraMembers: extraMembers)
  var scratch = BootBlake3Scratch()
  for path in [
    "kernel", "boot.json", "tessera.init", "devicekit.manager", "LibTessera",
    "system.trfs.root", "drivers/nvme", "drivers/ufs",
  ] + overlayPaths {
    let name = ArchiveBytes(data: Array(path.utf8), size: UInt64(path.utf8.count))
    let member = findBootMember(archive, name: name)
    guard member.validArchive, member.found,
      let digest = bootBlake3(
        archive, offset: member.offset, length: member.size, scratch: &scratch)
    else { preconditionFailure("test inventory must be complete") }
    for index in 0..<32 { archive.set(member.digestAt + UInt64(index), value: digest[index]) }
  }
  return archive
}

private struct SoCPreparationFixture {
  var archive: ArchiveBytes
  var kernel: [UInt8]
  var nvme: [UInt8]
  var ufs: [UInt8]

  init(
    nativeMembers: [InventoryMember]? = nil, overlays: [[UInt8]] = [],
    configuration: String? = nil, machine: UInt16 = ElfMachine.x64
  ) {
    kernel = kernelImageFixture(machine: machine)
    let drivers = validInventoryDrivers()
    nvme = drivers.nvme
    ufs = drivers.ufs
    archive = soCRealDigestArchive(
      extraMembers: (nativeMembers ?? bootSetNativeImageMembers(machine: machine))
        + [InventoryMember(path: "kernel", payload: kernel)]
        + (configuration.map { [InventoryMember(path: "boot.json", payload: Array($0.utf8))] }
          ?? [])
        + overlays.enumerated().map {
          InventoryMember(path: "dtoverlays/\($0.offset)", payload: $0.element)
        },
      overlayPaths: overlays.indices.map { "dtoverlays/\($0)" })
  }
}

private func soCInitialBootInfo(year: UInt8 = 26) -> BootInfo {
  var info = emptyBootInfo()
  info.year = year
  info.month = 11
  info.week = 1
  info.deviceTree = 0x21000
  info.entropy0 = 0x746f6f62
  info.logAddress = 0x35000
  info.logSize = 0x1000
  info.security = 2
  return info
}

private func withSoCKernelBootResult(
  _ fixture: borrowing SoCPreparationFixture,
  initialBootInfo: BootInfo = soCInitialBootInfo(),
  omitPinnedBootInformation: Bool = false,
  pinnedOverride: [SoCMemorySpan]? = nil,
  measurementSucceeds: Bool = true,
  signer: BootSignerClass? = nil,
  machine: UInt16 = ElfMachine.x64,
  events: inout [String],
  memory: inout [UInt8],
  body: (SoCKernelBootPreparation) -> Void
) {
  let featureSet = machine == ElfMachine.rv64 ? kernelRV64FeatureSet : kernelX64FeatureSet
  let hold = machine == ElfMachine.rv64 ? soCSingleRV64ProcessorHold() : soCSingleX64ProcessorHold()
  let scale: UInt8? = machine == ElfMachine.rv64 ? nil : 2
  memory = [UInt8](repeating: 0xa5, count: 0x38000)
  memory.withUnsafeMutableBytes { physical in
    fixture.archive.data.withUnsafeBytes { originalArchive in
      for index in 0..<originalArchive.count { physical[0x1000 + index] = originalArchive[index] }
      let archive = UnsafeRawBufferPointer(
        rebasing: physical[0x1000..<(0x1000 + originalArchive.count)])
      let bootSet = SoCMemorySpan(base: 0x1000, length: 0x20000)
      // The handed-over tree: an opened tree in its pinned page.
      soCPlatformTree.withUnsafeBytes { source in
        _ = openDeviceTree(
          source, into: UnsafeMutableRawBufferPointer(rebasing: physical[0x21000..<0x22000]))
      }
      let deviceTreePin = SoCMemorySpan(base: 0x21000, length: 0x1000)
      let bootInformation = SoCMemorySpan(base: 0x22000, length: 0x4000)
      var pinnedValues = pinnedOverride ?? [bootSet, deviceTreePin]
      if pinnedOverride == nil, !omitPinnedBootInformation { pinnedValues.append(bootInformation) }
      pinnedValues.withUnsafeBufferPointer { pinned in
        [SoCMemorySpan(base: 0x1000, length: 0x37000)].withUnsafeBufferPointer { banks in
          [SoCMemorySpan(base: 0x35000, length: 0x1000)].withUnsafeBufferPointer { reservations in
            let layout = SoCBootMemoryLayout(
              memoryBanks: banks,
              reservations: reservations,
              pinned: pinned,
              deviceTree: SoCMemorySpan(base: 0x21000, length: 0x1000),
              bootSet: bootSet,
              bootInformation: bootInformation,
              pageSize: 0x1000,
              positions: KernelPositions(
                region: 0xffff_8000_0000_0000..<0xffff_8000_4100_0000, spacing: 4096)!)
            fixture.kernel.withUnsafeBytes { kernelBytes in
              featureSet.withUnsafeBytes { trusted in
                fixture.nvme.withUnsafeBytes { first in
                  fixture.ufs.withUnsafeBytes { second in
                    [first, second].withUnsafeBufferPointer { drivers in
                      var configScratch = [UInt8](repeating: 0, count: 4096)
                      configScratch.withUnsafeMutableBytes { scratch in
                        var digestScratch = BootBlake3Scratch()
                        var cutsStorage = [UInt64](repeating: 0, count: 32)
                        cutsStorage.withUnsafeMutableBufferPointer { cuts in
                          var entropyPhase = 0
                          let memoryForPhysical:
                            (UInt64, UInt64) -> UnsafeMutableRawBufferPointer? = { base, bytes in
                              guard bytes <= UInt64(Int.max), base <= 0x38000,
                                bytes <= 0x38000 - base
                              else { return nil }
                              let lower = Int(base)
                              return UnsafeMutableRawBufferPointer(
                                rebasing: physical[lower..<(lower + Int(bytes))])
                            }
                          let overlayScratch = UnsafeMutableRawBufferPointer.allocate(
                            byteCount: 16384, alignment: 8)
                          defer { overlayScratch.deallocate() }
                          var verified: BootSignerClass?
                          let result = prepareMeasuredKernelBootOnSoC(
                            platform: admittedTestPlatform(),
                            processorHold: hold,
                            selection: .slot(.a),
                            archive: archive,
                            layout: layout,
                            cuts: cuts,
                            entropyWord: {
                              defer { entropyPhase += 1 }
                              if entropyPhase == 0 {
                                events.append("entropyVirtual")
                                return 0
                              }
                              events.append("entropyPhysical")
                              // In this fixture the uniform position space has a
                              // three-word rejection tail. A word just beyond it
                              // selects rank zero on the first physical draw,
                              // while zero itself is correctly rejected.
                              return 3
                            },
                            memoryForPhysical: memoryForPhysical,
                            initialBootInfo: initialBootInfo,
                            securityFloor: 7,
                            driverNames: drivers,
                            scratch: scratch,
                            digestScratch: &digestScratch,
                            allowedKernelOptions: { allowedBootKernelOptions(signer: signer) },
                            flagBit: { bootFlagBit($0, signer: verified) },
                            archiveSignature: { bytes in
                              events.append("signature")
                              // The class is known once the signature verified.
                              verified = signer
                              let authenticated = bytes.count == fixture.archive.data.count
                                && bytes.baseAddress == archive.baseAddress
                              return authenticated ? (signer ?? .tesseraRelease) : nil
                            },
                            measure: { bootSet, configuration in
                              events.append("measure")
                              return measurementSucceeds && bootSet.count == archive.count
                                && configuration.count > 0 && configuration[0] == 123
                            },
                            machine: machine,
                            currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
                            architectureBaselineSupported: true,
                            trustedFeatures: trusted,
                            processVScale: scale,
                            nativeImageAdmission: { _, _, _ in .tesseraRelease },
                            kernelAdmission: { file, notes in
                              events.append(
                                physical[0x22000] == 0x54 ? "kernelAfterHandoff" : "kernelBeforeHandoff")
                              return file.count == kernelBytes.count && notes.signature != nil
                            },
                            afterAdmission: { admission in
                              events.append("floor")
                              if case .normal(.a, _) = admission { return true }
                              return false
                            },
                            standardInstallation: {
                              bootIsStandardInstallation(signer: verified)
                            },
                            overlayScratch: overlayScratch)
                          body(result)
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }
      }
    }
  }
}

/// A flattened device tree of nested single-child nodes: each level is a
/// name with its properties, the last level the innermost node.
private func flattenedTree(_ levels: [(name: String, properties: [(String, [UInt8])])]) -> [UInt8] {
  func word(_ value: Int) -> [UInt8] {
    [UInt8(value >> 24 & 0xff), UInt8(value >> 16 & 0xff), UInt8(value >> 8 & 0xff), UInt8(value & 0xff)]
  }
  var structure: [UInt8] = []
  var strings: [UInt8] = []
  func pad() { while structure.count & 3 != 0 { structure.append(0) } }
  for level in levels {
    structure += word(1) + Array(level.name.utf8) + [0]
    pad()
    for (name, value) in level.properties {
      structure += word(3) + word(value.count) + word(strings.count) + value
      pad()
      strings += Array(name.utf8) + [0]
    }
  }
  for _ in levels { structure += word(2) }
  structure += word(9)
  let structureOffset = 56
  let stringsOffset = structureOffset + structure.count
  return word(0xd00d_feed) + word(stringsOffset + strings.count) + word(structureOffset)
    + word(stringsOffset) + word(40) + word(17) + word(16) + word(0) + word(strings.count)
    + word(structure.count) + [UInt8](repeating: 0, count: 16) + structure + strings
}

/// The platform's tree the SoC chain supplied: one disabled serial port.
private let soCPlatformTree = flattenedTree([
  ("", []), ("soc", []), ("serial@9000000", [("status", Array("disabled".utf8) + [0])]),
])

/// An overlay whose one fragment sets `status` of the node at `path`.
private func statusOverlay(path: String, status: String) -> [UInt8] {
  flattenedTree([
    ("", []), ("fragment@0", [("target-path", Array(path.utf8) + [0])]),
    ("__overlay__", [("status", Array(status.utf8) + [0])]),
  ])
}

@Test func soCKernelBootPublishesMapAndBootInfoBeforeInstallingKernel() {
  let fixture = SoCPreparationFixture()
  var events: [String] = []
  var memory: [UInt8] = []
  var prepared: PreparedSoCKernelBoot?
  withSoCKernelBootResult(fixture, events: &events, memory: &memory) { result in
    guard case .prepared(let value) = result else {
      Issue.record("expected prepared raw-SoC kernel boot, got \(String(describing: result))")
      return
    }
    prepared = value
  }

  #expect(events == [
    "signature", "floor", "measure", "entropyVirtual", "entropyPhysical", "kernelAfterHandoff",
  ])
  #expect(prepared?.installed.physicalBase == 0x29000)
  #expect(prepared?.installed.entryPhysical == 0x29002)
  #expect(prepared?.bootInfo.kernelVirtual == 0xffff_8000_0000_0000)
  #expect(prepared?.bootInfo.kernelPhysical == 0x29000)
  #expect(prepared?.bootInfo.bootSet == 0x1000)
  #expect(prepared?.bootInfo.bootSetSize == UInt64(fixture.archive.data.count))
  #expect(prepared?.bootInfo.mapAddress == 0x23000)
  #expect(prepared?.bootInfo.mapCount == UInt64(prepared?.memoryMapCount ?? 0))

  memory.withUnsafeBytes { physical in
    let block = UnsafeRawBufferPointer(rebasing: physical[0x22000..<0x23000])
    let map = UnsafeRawBufferPointer(rebasing: physical[0x23000..<0x26000])
    #expect(readHandoff(block: block, at: 0x22000, map: map, at: 0x23000) != nil)
  }
  #expect(Array(memory[0x29000..<0x29004]) == [1, 2, 3, 4])
  #expect(Array(memory[0x2b000..<0x2b008]) == [
    0x10, 0x00, 0x00, 0x00, 0x00, 0x80, 0xff, 0xff,
  ])
}

@Test func soCKernelBootAcceptsPinnedOwnershipSplitAtAllocationBoundaries() {
  let fixture = SoCPreparationFixture()
  var events: [String] = []
  var memory: [UInt8] = []
  var prepared: PreparedSoCKernelBoot?
  // One contiguous boot-set extent whose chain allocation is split into two
  // adjacent pinned extents. BO-101 coverage is bytewise, so this is complete
  // ownership evidence rather than a layout refusal.
  let splitPins = [
    SoCMemorySpan(base: 0x1000, length: 0x10000),
    SoCMemorySpan(base: 0x11000, length: 0x10000),
    SoCMemorySpan(base: 0x21000, length: 0x1000),
    SoCMemorySpan(base: 0x22000, length: 0x4000),
  ]
  withSoCKernelBootResult(
    fixture, pinnedOverride: splitPins, events: &events, memory: &memory
  ) { result in
    if case .prepared(let value) = result { prepared = value }
  }
  #expect(prepared != nil)
  #expect(events == [
    "signature", "floor", "measure", "entropyVirtual", "entropyPhysical", "kernelAfterHandoff",
  ])
}

@Test func soCKernelBootRefusesUnpinnedOrUnmeasurableBootBeforePlacement() {
  let fixture = SoCPreparationFixture()
  var events: [String] = []
  var memory: [UInt8] = []
  var invalidLayout = false
  withSoCKernelBootResult(
    fixture, omitPinnedBootInformation: true, events: &events, memory: &memory
  ) { result in
    if case .invalidMemoryLayout = result { invalidLayout = true }
  }
  #expect(invalidLayout)
  #expect(events.isEmpty)
  #expect(memory[0x26000...].allSatisfy { $0 == 0xa5 })

  events = []
  var measurementRefused = false
  withSoCKernelBootResult(
    fixture, measurementSucceeds: false, events: &events, memory: &memory
  ) { result in
    if case .measurementFailed = result { measurementRefused = true }
  }
  #expect(measurementRefused)
  #expect(events == ["signature", "floor", "measure"])
  #expect(memory[0x26000...].allSatisfy { $0 == 0xa5 })
}

@Test func soCKernelBootRefusesHandoffWithoutMachineEvidenceBeforeAuthentication() {
  let fixture = SoCPreparationFixture()
  var refused = 0
  for change in 0..<3 {
    var info = soCInitialBootInfo()
    if change == 0 {
      info.entropy0 = 0
      info.entropy1 = 0
      info.entropy2 = 0
      info.entropy3 = 0
      info.entropy4 = 0
      info.entropy5 = 0
      info.entropy6 = 0
      info.entropy7 = 0
    } else if change == 1 {
      info.logAddress = 0
      info.logSize = 0
    } else {
      info.logAddress = 0
    }
    var events: [String] = []
    var memory: [UInt8] = []
    var evidenceRefused = false
    withSoCKernelBootResult(fixture, initialBootInfo: info, events: &events, memory: &memory) { result in
      if case .handoffEvidenceUnavailable = result { evidenceRefused = true }
    }
    if evidenceRefused, events.isEmpty { refused += 1 }
  }
  #expect(refused == 3)
}

@Test func soCKernelBootDoesNotInstallWhenBootInfoCannotBePublished() {
  let fixture = SoCPreparationFixture()
  var events: [String] = []
  var memory: [UInt8] = []
  var handoffRefused = false
  withSoCKernelBootResult(
    fixture, initialBootInfo: soCInitialBootInfo(year: 0), events: &events, memory: &memory
  ) { result in
    if case .handoffPreparationRefused = result { handoffRefused = true }
  }
  #expect(handoffRefused)
  #expect(events == [
    "signature", "floor", "measure", "entropyVirtual", "entropyPhysical",
  ])
  #expect(memory[0x26000..<0x29000].allSatisfy { $0 == 0xa5 })
}

@Test func soCKernelBootRefusesATreeOutsideTheLoaderOwnedHandoffCopyBeforeWriting() {
  let fixture = SoCPreparationFixture()
  var info = soCInitialBootInfo()
  info.deviceTree = 0x20000
  var events: [String] = []
  var memory: [UInt8] = []
  var handoffRefused = false
  withSoCKernelBootResult(fixture, initialBootInfo: info, events: &events, memory: &memory) { result in
    if case .handoffPreparationRefused = result { handoffRefused = true }
  }
  #expect(handoffRefused)
  #expect(events == [
    "signature", "floor", "measure", "entropyVirtual", "entropyPhysical",
  ])
  #expect(memory[0x22000..<0x29000].allSatisfy { $0 == 0xa5 })
}

@Test func soCKernelBootRefusesNonNativeEarlyImageBeforeMeasurement() {
  let fixture = SoCPreparationFixture(
    nativeMembers: bootSetNativeImageMembers(initProcess: [1, 2, 3]))
  var events: [String] = []
  var memory: [UInt8] = []
  var refusal: BootSetNativeImageRefusal?
  withSoCKernelBootResult(fixture, events: &events, memory: &memory) { result in
    if case .nativeImageRefused(let exact) = result { refusal = exact }
  }
  #expect(refusal == .structuralInspection(.initProcess, .malformedSnapshot))
  #expect(refusal?.role == .initProcess)
  #expect(events == ["signature"])
  #expect(memory[0x26000...].allSatisfy { $0 == 0xa5 })
}

private struct SoCTransferPhysicalMemory: ByteSource {
  var bytes: [UInt8]

  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func put64(_ offset: UInt64, _ value: UInt64) {
    for i in 0..<8 { bytes[Int(offset) + i] = UInt8(truncatingIfNeeded: value >> (i * 8)) }
  }
}

@Test func soCKernelBootTransfersOnlyThroughTheLiveEntryStateProof() {
  let fixture = SoCPreparationFixture()
  var events: [String] = []
  var memory: [UInt8] = []
  var prepared: PreparedSoCKernelBoot?
  withSoCKernelBootResult(fixture, events: &events, memory: &memory) { result in
    if case .prepared(let value) = result { prepared = value }
  }
  guard let prepared else {
    Issue.record("expected prepared raw-SoC kernel boot")
    return
  }
  let handoff = prepared.handoff
  let tbib = prepared.bootInformation.base

  // Identity tables over the first 2 MiB, as a raw x64 payload would own.
  var physical = SoCTransferPhysicalMemory(bytes: [UInt8](repeating: 0, count: 0x20_0000))
  physical.put64(0x1000, 0x2000 | 3)
  physical.put64(0x2000, 0x3000 | 3)
  physical.put64(0x3000, 0x4000 | 3)
  for i in 0..<512 { physical.put64(0x4000 + UInt64(i * 8), UInt64(i * 0x1000) | 3) }
  func evidence(rdi: UInt64) -> X64KernelEntryEvidence {
    X64KernelEntryEvidence(
      cr0: 1 | (1 << 31), cr3: 0x1000, cr4: 0,
      efer: (1 << 8) | (1 << 10), rflags: 2,
      rdi: rdi, tbibPhysical: tbib, codeSegmentIs64Bit: true)
  }

  var entered: (entry: UInt64, tbib: UInt64)?
  let result = transferX64MeasuredKernel(
    handoff: handoff, processorHold: soCSingleX64ProcessorHold(),
    evidence: evidence(rdi: tbib), physicalMemory: physical
  ) { entry, block in
    entered = (entry, block)
    return true
  }
  #expect(result == .transferEntered)
  #expect(entered?.entry == prepared.installed.entryPhysical)
  #expect(entered?.tbib == tbib)

  // A boot-information register that does not name the published block, or a
  // proof for another architecture, never reaches the transfer boundary.
  var reached = false
  #expect(transferX64MeasuredKernel(
    handoff: handoff, processorHold: soCSingleX64ProcessorHold(),
    evidence: evidence(rdi: tbib + 4096), physicalMemory: physical
  ) { _, _ in reached = true; return true } == .refused)
  #expect(transferAArch64MeasuredKernel(
    handoff: handoff, processorHold: soCSingleX64ProcessorHold(),
    evidence: AArch64KernelEntryEvidence(
      currentEL: 8, sctlrEL2: 0, daif: 0x3c0, x0: tbib, tbibPhysical: tbib),
    cacheCleanToPointOfCoherency: { _ in reached = true; return true }
  ) { _, _ in reached = true; return true } == .refused)
  #expect(!reached)
}

@Test func soCRV64KernelBootTransfersOnlyThroughTheLiveEntryStateProof() {
  let fixture = SoCPreparationFixture(machine: ElfMachine.rv64)
  var events: [String] = []
  var memory: [UInt8] = []
  var prepared: PreparedSoCKernelBoot?
  withSoCKernelBootResult(fixture, machine: ElfMachine.rv64, events: &events, memory: &memory) {
    result in
    if case .prepared(let value) = result { prepared = value }
  }
  guard let prepared else {
    Issue.record("expected prepared raw-SoC rv64 kernel boot")
    return
  }
  let handoff = prepared.handoff
  let tbib = prepared.bootInformation.base
  #expect(prepared.installed.machine == ElfMachine.rv64)

  func evidence(
    a0: UInt64 = 0, a1: UInt64? = nil, bootHartID: UInt64 = 0,
    satp: UInt64 = 0, sstatus: UInt64 = 0, tbibPhysical: UInt64? = nil
  ) -> RV64KernelEntryEvidence {
    RV64KernelEntryEvidence(
      privilege: .hypervisorSupervisor, satp: satp, sstatus: sstatus,
      a0: a0, a1: a1 ?? tbib, bootHartID: bootHartID, tbibPhysical: tbibPhysical ?? tbib)
  }

  var entered: (entry: UInt64, tbib: UInt64)?
  let result = transferRV64MeasuredKernel(
    handoff: handoff, processorHold: soCSingleRV64ProcessorHold(), evidence: evidence()
  ) { entry, block in
    entered = (entry, block)
    return true
  }
  #expect(result == .transferEntered)
  #expect(entered?.entry == prepared.installed.entryPhysical)
  #expect(entered?.tbib == tbib)

  // Nothing but the exact live entry state reaches the transfer boundary:
  // a boot-information register that does not name the published block, live
  // translation, unmasked supervisor interrupts, a hart-ID register that is
  // not the boot hart's, evidence naming another block or a proof gathered
  // for another architecture all refuse before the boundary, and a boundary
  // that cannot transfer is terminal evidence rather than a retry.
  var reached = false
  for candidate in [
    evidence(a1: tbib + 4096),
    evidence(satp: 1),
    evidence(sstatus: 2),
    evidence(a0: 1),
    evidence(tbibPhysical: tbib + 4096),
  ] {
    #expect(transferRV64MeasuredKernel(
      handoff: handoff, processorHold: soCSingleRV64ProcessorHold(), evidence: candidate
    ) { _, _ in reached = true; return true } == .refused)
  }
  #expect(transferRV64MeasuredKernel(
    handoff: handoff, processorHold: soCSingleX64ProcessorHold(), evidence: evidence()
  ) { _, _ in reached = true; return true } == .refused)
  #expect(!reached)
  #expect(transferRV64MeasuredKernel(
    handoff: handoff, processorHold: soCSingleRV64ProcessorHold(), evidence: evidence()
  ) { _, _ in false } == .transferFailed)
}

@Test func soCKernelBootHandsOverTheTreeWithTheBootSetOverlaysMerged() {
  let fixture = SoCPreparationFixture(overlays: [
    statusOverlay(path: "/soc/serial@9000000", status: "reserved"),
    statusOverlay(path: "/soc/serial@9000000", status: "okay"),
  ])
  var events: [String] = []
  var memory: [UInt8] = []
  var prepared: PreparedSoCKernelBoot?
  withSoCKernelBootResult(fixture, events: &events, memory: &memory) { result in
    guard case .prepared(let value) = result else {
      Issue.record("expected prepared raw-SoC kernel boot, got \(String(describing: result))")
      return
    }
    prepared = value
  }
  // The kernel is handed the tree in the layout's extent, and what it reads
  // there is the platform's tree as the overlays, applied in member order,
  // leave it.
  #expect(prepared?.bootInfo.deviceTree == 0x21000)
  memory.withUnsafeBytes { physical in
    let tree = UnsafeRawBufferPointer(rebasing: physical[0x21000..<0x22000])
    let status = deviceTreeProperty(tree, path: "/soc/serial@9000000", name: "status")
    #expect(status.map { Array($0) } == Array("okay".utf8) + [0])
  }
  #expect(Array(memory[0x29000..<0x29004]) == [1, 2, 3, 4])
}

@Test func soCKernelBootRefusesABootSetWhoseOverlayDoesNotApplyBeforeInstallingAnything() {
  let fixture = SoCPreparationFixture(overlays: [
    statusOverlay(path: "/soc/absent@0", status: "okay")
  ])
  var events: [String] = []
  var memory: [UInt8] = []
  var refused = false
  withSoCKernelBootResult(fixture, events: &events, memory: &memory) { result in
    if case .deviceTreeOverlayRefused = result { refused = true }
  }
  #expect(refused)
  #expect(memory[0x26000...].allSatisfy { $0 == 0xa5 })
}

private func soCBootConfiguration(flags: String = "", options: String = "") -> String {
  "{\"flags\":[\(flags)],\"kernelOptions\":[\(options)],\"securityVersion\":7,\"slot\":\"A\"}"
}

/// The security state the kernel is handed for a boot set with this
/// configuration under this signer class, or nil when the boot is refused.
private func soCSecurityState(
  configuration: String, signer: BootSignerClass?, initial: UInt8
) -> UInt8? {
  let fixture = SoCPreparationFixture(configuration: configuration)
  var info = soCInitialBootInfo()
  info.security = initial
  var events: [String] = []
  var memory: [UInt8] = []
  var state: UInt8?
  withSoCKernelBootResult(
    fixture, initialBootInfo: info, signer: signer, events: &events, memory: &memory
  ) { result in
    guard case .prepared(let value) = result else { return }
    state = value.bootInfo.security
  }
  guard let state else { return nil }
  // The block the kernel reads carries the same state.
  let published = memory.withUnsafeBytes { physical in
    readHandoff(
      block: UnsafeRawBufferPointer(rebasing: physical[0x22000..<0x23000]), at: 0x22000,
      map: UnsafeRawBufferPointer(rebasing: physical[0x23000..<0x26000]), at: 0x23000)
  }
  #expect(published?.security == state)
  return state
}

@Test func soCKernelBootReportsDebugImageAndStandardInstallationFromWhatWasSigned() {
  let plain = soCBootConfiguration()
  let debug = soCBootConfiguration(flags: "\"debug\"")
  // Verified boot and developer mode are the caller's evidence and are kept;
  // a debug bit the caller set is not evidence and does not survive.
  let release = soCSecurityState(configuration: plain, signer: .tesseraRelease, initial: 1 | 2 | 4)
  let releaseDebug = soCSecurityState(configuration: debug, signer: .tesseraRelease, initial: 1)
  let user = soCSecurityState(configuration: plain, signer: .userPlatform, initial: 1)
  let userDebug = soCSecurityState(configuration: debug, signer: .userPlatform, initial: 1 | 8)
  guard let release, let releaseDebug, let user, let userDebug else {
    Issue.record("a release or user-platform boot set boots with or without the debug flag")
    return
  }
  #expect(release & 2 == 0 && releaseDebug & 2 != 0)
  #expect(user & 2 == 0 && userDebug & 2 != 0)
  #expect(release & 8 == 0 && releaseDebug & 8 == 0)
  #expect(user & 8 != 0 && userDebug & 8 != 0)
  #expect(release & 5 == 5 && releaseDebug & 5 == 1)
  // A standard-installation bit the caller set does not survive a release set.
  #expect(soCSecurityState(configuration: plain, signer: .tesseraRelease, initial: 8).map { $0 & 8 } == 0)
}

@Test func soCKernelBootRefusesFlagsAndOptionsTheSignatureDoesNotAllow() {
  let debug = soCBootConfiguration(flags: "\"debug\"")
  // Signer classes that do not sign boot sets, and no verified signature.
  for signer in [BootSignerClass.developer, .device, nil] as [BootSignerClass?] {
    #expect(soCSecurityState(configuration: debug, signer: signer, initial: 1) == nil)
  }
  // A flag this train does not define, and a command-option bit the train
  // does not assign (decision BO-095: bits 0 through 4 are the assignment).
  for signer in [BootSignerClass.tesseraRelease, .userPlatform] {
    #expect(
      soCSecurityState(
        configuration: soCBootConfiguration(flags: "\"serial\""), signer: signer, initial: 1)
        == nil)
    #expect(
      soCSecurityState(
        configuration: soCBootConfiguration(options: "5"), signer: signer, initial: 1) == nil)
  }
  // Classes that never sign boot sets allow no option, however harmless.
  for signer in [BootSignerClass.developer, .device, nil] as [BootSignerClass?] {
    #expect(
      soCSecurityState(
        configuration: soCBootConfiguration(options: "0"), signer: signer, initial: 1) == nil)
  }
}

@Test func soCKernelBootHandsTheSignedOffCommandOptionsToTheKernel() {
  // Train 26.11.1's whole assignment is admissible under the two boot-set
  // signing classes, and the filtered word reaches the block at offset 200
  // exactly as the configuration asked (decision BO-095).
  let fixture = SoCPreparationFixture(
    configuration: soCBootConfiguration(flags: "\"debug\"", options: "0,1,2,3,4"))
  var events: [String] = []
  var memory: [UInt8] = []
  var prepared = false
  withSoCKernelBootResult(
    fixture, initialBootInfo: soCInitialBootInfo(), signer: .tesseraRelease,
    events: &events, memory: &memory
  ) { result in
    if case .prepared = result { prepared = true }
  }
  #expect(prepared)
  guard memory.count > 0x22000 + 208 else { return }
  var word: UInt64 = 0
  for index in 0..<8 {
    word |= UInt64(memory[0x22000 + 200 + index]) << (8 * index)
  }
  #expect(word == 0x1f)
  #expect(word == bootCommandOptionAssignmentMask)
}

private struct WeakenedTransferPhysicalMemory: ByteSource {
  func byteCount() -> UInt64 { 0 }
  func byteAt(_ offset: UInt64) -> UInt8 { 0 }
}

@Test func measuredKernelTransferRefusesAHandoffWithoutMachineEvidence() {
  // The nonzero boot-entropy seed and the nonempty measured-boot event-log
  // extent are a construction invariant of the handoff proof token: the
  // kernel's early composition cannot admit a block without them. The last
  // gate before control transfer therefore refuses such a token however it
  // was produced, without reaching the transfer boundary.
  func preparedHandoff(
    machine: UInt16, events: inout [String], memory: inout [UInt8]
  ) -> PreparedSoCKernelBoot? {
    let fixture = SoCPreparationFixture(machine: machine)
    var prepared: PreparedSoCKernelBoot?
    withSoCKernelBootResult(fixture, machine: machine, events: &events, memory: &memory) {
      result in
      if case .prepared(let value) = result { prepared = value }
    }
    return prepared
  }
  func weakened(
    _ handoff: PreparedMeasuredKernelHandoff, _ mutate: (inout BootInfo) -> Void
  ) -> PreparedMeasuredKernelHandoff {
    var info = handoff.bootInfo
    mutate(&info)
    return PreparedMeasuredKernelHandoff(
      installed: handoff.installed, bootInfo: info,
      bootInformation: handoff.bootInformation, memoryMapCount: handoff.memoryMapCount)
  }
  func noEntropy(_ info: inout BootInfo) {
    info.entropy0 = 0
    info.entropy1 = 0
    info.entropy2 = 0
    info.entropy3 = 0
    info.entropy4 = 0
    info.entropy5 = 0
    info.entropy6 = 0
    info.entropy7 = 0
  }
  func noLog(_ info: inout BootInfo) {
    info.logAddress = 0
    info.logSize = 0
  }

  var events: [String] = []
  var memory: [UInt8] = []
  guard let x64Prepared = preparedHandoff(machine: ElfMachine.x64, events: &events, memory: &memory)
  else {
    Issue.record("expected prepared raw-SoC x64 kernel boot; events=\(events)")
    return
  }
  let x64Handoff = x64Prepared.handoff
  let x64Tbib = x64Prepared.bootInformation.base
  var reached = false
  for candidate in [weakened(x64Handoff, noEntropy), weakened(x64Handoff, noLog)] {
    // The weakened blocks still pass the cross-train structural reader:
    // validBootInfo accepts an absent log and never judges entropy. The
    // refusal below is therefore the transfer gate's own evidence check.
    #expect(validBootInfo(candidate.bootInfo))
    #expect(
      transferX64MeasuredKernel(
        handoff: candidate, processorHold: soCSingleX64ProcessorHold(),
        evidence: X64KernelEntryEvidence(
          cr0: 1 | (1 << 31), cr3: 0x1000, cr4: 0,
          efer: (1 << 8) | (1 << 10), rflags: 2,
          rdi: x64Tbib, tbibPhysical: x64Tbib, codeSegmentIs64Bit: true),
        physicalMemory: WeakenedTransferPhysicalMemory()
      ) { _, _ in reached = true; return true } == .refused)
  }

  guard
    let rv64Prepared = preparedHandoff(machine: ElfMachine.rv64, events: &events, memory: &memory)
  else {
    Issue.record("expected prepared raw-SoC rv64 kernel boot")
    return
  }
  let rv64Handoff = rv64Prepared.handoff
  let rv64Tbib = rv64Prepared.bootInformation.base
  for candidate in [weakened(rv64Handoff, noEntropy), weakened(rv64Handoff, noLog)] {
    #expect(validBootInfo(candidate.bootInfo))
    #expect(
      transferRV64MeasuredKernel(
        handoff: candidate, processorHold: soCSingleRV64ProcessorHold(),
        evidence: RV64KernelEntryEvidence(
          privilege: .hypervisorSupervisor, satp: 0, sstatus: 0,
          a0: 0, a1: rv64Tbib, bootHartID: 0, tbibPhysical: rv64Tbib)
      ) { _, _ in reached = true; return true } == .refused)
  }
  #expect(!reached)
}
