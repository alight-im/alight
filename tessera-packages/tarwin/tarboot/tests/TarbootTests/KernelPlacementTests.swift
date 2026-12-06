import Tarboot
import TarwinBoot

import Testing

private func kernelLE(_ value: UInt64, _ bytes: Int) -> [UInt8] {
  (0..<bytes).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
}

private func putKernel(_ value: UInt64, _ at: Int, _ bytes: Int, into file: inout [UInt8]) {
  file[at..<(at + bytes)] = kernelLE(value, bytes)[...]
}

private func kernelWireText(_ text: String) -> [UInt8] {
  [UInt8(truncatingIfNeeded: text.utf8.count), UInt8(truncatingIfNeeded: text.utf8.count >> 8)]
    + Array(text.utf8)
}

private let kernelX64Features =
  "aes avx avx2 bmi1 bmi2 cx16 erms f16c fma ibt lahf_sahf lzcnt movbe pclmul popcnt rdrand rdseed shstk sse3 sse4_1 sse4_2 ssse3 vaes vpclmulqdq xsave"
  .split(separator: " ").map(String.init)

private func kernelX64TargetNote() -> [UInt8] {
  kernelWireText("x64.v3")
    + [UInt8(kernelX64Features.count), UInt8(kernelX64Features.count >> 8)]
    + kernelX64Features.flatMap(kernelWireText) + [1, 2]
}

private func kernelFeatureSet(_ features: [String]) -> [UInt8] {
  [UInt8(features.count), UInt8(features.count >> 8)] + features.flatMap(kernelWireText)
}

let kernelX64FeatureSet = kernelFeatureSet(kernelX64Features)

// The rv64 baseline closure, exactly as `writeBaselineCPUFeatureSet` publishes
// it for the machine: the same list the target note carries so the admitted
// feature evidence supports the fixture image.
private let kernelRV64Features =
  "supm v zawrs zba zbb zbs zcb zcmop zfa zfhmin zicbom zicbop zicboz zicfilp zicfiss zicond zihintntl zihintpause zimop zvbb zvfhmin zvkt"
  .split(separator: " ").map(String.init)

private func kernelRV64TargetNote() -> [UInt8] {
  kernelWireText("rv64.base")
    + [UInt8(kernelRV64Features.count), UInt8(kernelRV64Features.count >> 8)]
    + kernelRV64Features.flatMap(kernelWireText) + [0, 0]
}

let kernelRV64FeatureSet = [UInt8(kernelRV64Features.count), UInt8(kernelRV64Features.count >> 8)]
  + kernelRV64Features.flatMap(kernelWireText)

func kernelTargetNote(machine: UInt16) -> [UInt8] {
  switch machine {
  case ElfMachine.rv64: return kernelRV64TargetNote()
  default: return kernelX64TargetNote()
  }
}

private func kernelRecordSection() -> [UInt8] {
  let relative = kernelLE(0x2000, 8) + kernelLE(3, 8)
  let tables: [[UInt8]] = [relative, [], [], [], [], [], kernelLE(0, 4), []]
  let counts: [UInt32] = [2, 0, 0, 0, 0, 0, 1, 0]
  var position = 16 + 16 * tables.count
  let total = position + tables.reduce(0) { $0 + $1.count }
  var bytes: [UInt8] = [84, 76, 68, 49, 1, 0, UInt8(tables.count), 0]
  bytes += kernelLE(UInt64(total), 4) + [0, 0, 0, 0]
  for (index, table) in tables.enumerated() {
    bytes += kernelLE(UInt64(position), 4) + kernelLE(UInt64(table.count), 4)
      + kernelLE(UInt64(counts[index]), 4) + [0, 0, 0, 0]
    position += table.count
  }
  for table in tables { bytes += table }
  return bytes
}

func kernelImageFixture(
  profile: [UInt8] = [3, 4], entry: UInt64 = 2, machine: UInt16 = ElfMachine.x64
) -> [UInt8] {
  var file = [UInt8](repeating: 0, count: 0x5000)
  func put(_ value: UInt64, _ at: Int, _ bytes: Int) {
    putKernel(value, at, bytes, into: &file)
  }
  put(0x464c_457f, 0, 4)
  file[4...6] = [2, 1, 1]
  put(3, 16, 2)
  put(UInt64(machine), 18, 2)
  put(1, 20, 4)
  put(entry, 24, 8)
  put(64, 32, 8)
  put(0x4000, 40, 8)
  put(64, 52, 2)
  put(56, 54, 2)
  put(3, 56, 2)
  put(64, 58, 2)
  put(3, 60, 2)
  put(1, 62, 2)
  for (at, flags, offset, address, length): (Int, UInt64, UInt64, UInt64, UInt64) in [
    (64, 5, 0x1000, 0, 4), (120, 6, 0x2000, 0x2000, 16),
  ] {
    put(1, at, 4)
    put(flags, at + 4, 4)
    put(offset, at + 8, 8)
    put(address, at + 16, 8)
    put(length, at + 32, 8)
    put(0x1000, at + 40, 8)
    put(0x1000, at + 48, 8)
  }
  file[0x1000..<0x1004] = [1, 2, 3, 4]
  put(0x10, 0x2000, 8)
  put(0x20, 0x2008, 8)
  put(4, 176, 4)
  put(0x3000, 176 + 8, 8)

  var note = 0x3000
  for (kind, payload): (UInt64, [UInt8]) in [
    (1, [UInt8](repeating: 0, count: 32)),
    (2, [0x5a]),
    (3, Array("[]".utf8)),
    (4, [26, 11, 1, 26, 11, 1, 26, 11, 1]),
    (5, kernelTargetNote(machine: machine)),
    (7, profile),
  ] {
    put(8, note, 4)
    put(UInt64(payload.count), note + 4, 4)
    put(kind, note + 8, 4)
    file[(note + 12)..<(note + 20)] = Array("Tessera\0".utf8)[...]
    file[(note + 20)..<(note + 20 + payload.count)] = payload[...]
    note += 20 + ((payload.count + 3) & ~3)
  }
  put(UInt64(note - 0x3000), 176 + 32, 8)

  let names = Array("\0.tirload\0".utf8)
  file[0x4300..<(0x4300 + names.count)] = names[...]
  put(3, 0x4000 + 64 + 4, 4)
  put(0x4300, 0x4000 + 64 + 24, 8)
  put(UInt64(names.count), 0x4000 + 64 + 32, 8)
  put(1, 0x4000 + 128, 4)
  put(1, 0x4000 + 128 + 4, 4)
  put(0x4400, 0x4000 + 128 + 24, 8)
  let records = kernelRecordSection()
  file[0x4400..<(0x4400 + records.count)] = records[...]
  put(UInt64(records.count), 0x4000 + 128 + 32, 8)
  return file
}

func bootSetNativeImageMembers(
  initProcess: [UInt8]? = nil,
  deviceKitManager: [UInt8]? = nil,
  libTessera: [UInt8]? = nil,
  driverImage: [UInt8]? = nil,
  machine: UInt16 = ElfMachine.x64
) -> [InventoryMember] {
  let initial = initProcess ?? kernelImageFixture(profile: [1, 0], machine: machine)
  let manager = deviceKitManager ?? kernelImageFixture(profile: [1, 0], machine: machine)
  let library = libTessera ?? kernelImageFixture(profile: [1, 1], entry: 0, machine: machine)
  let driver = driverImage ?? kernelImageFixture(profile: [2, 3], machine: machine)
  return [
    InventoryMember(path: "tessera.init", payload: initial),
    InventoryMember(path: "devicekit.manager", payload: manager),
    InventoryMember(path: "LibTessera", payload: library),
    InventoryMember(path: "drivers/nvme", payload: driver),
    InventoryMember(path: "drivers/ufs", payload: driver),
  ]
}

@Test func measuredKernelInstallsOnlyAtTheRandomizedBases() {
  var digestCount = 0
  var store = TestSlotStore(state: ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 0, confirmed: true),
    b: SlotState(tries: 3, confirmed: false)))
  let kernel = kernelImageFixture()
  let archive = inventoryArchive(extraMembers: admissionDrivers() + [
    InventoryMember(path: "kernel", payload: kernel),
  ])
  let admission = admitInventory(archive: archive, store: &store, digestCount: &digestCount)

  archive.data.withUnsafeBytes { archiveBytes in
    guard let measured = measureAdmittedBootSet(admission, archive: archiveBytes, measure: { _, _ in true })
    else {
      Issue.record("expected measured boot set")
      return
    }
    let geometry = measuredKernelGeometry(
      measured: measured, archive: archiveBytes, machine: ElfMachine.x64)
    #expect(geometry?.bytes == 0x3000)
    #expect(geometry?.alignment == 0x1000)
    #expect(geometry?.machine == ElfMachine.x64)
    var wrongMachineGeometryRefusal: MeasuredKernelGeometryRefusal?
    #expect(measuredKernelGeometryAdmission(
      measured: measured, archive: archiveBytes, machine: ElfMachine.aarch64,
      refusal: &wrongMachineGeometryRefusal) == nil)
    #expect(wrongMachineGeometryRefusal == .structuralInspection(.invalidImageHeader))
    #expect(measuredKernelGeometry(
      measured: measured, archive: archiveBytes, machine: ElfMachine.aarch64) == nil)

    var memory = [UInt8](repeating: 0xa5, count: 0x3000)
    let virtual: UInt64 = 0xffff_8000_0000_0000
    let physical: UInt64 = 0x4000_0000
    var signatureCalls = 0
    let installed = kernelX64FeatureSet.withUnsafeBytes { trusted in
      memory.withUnsafeMutableBytes {
        installMeasuredKernel(
          measured: measured, archive: archiveBytes, memory: $0,
          machine: ElfMachine.x64, virtualBase: virtual, physicalBase: physical,
          currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
          architectureBaselineSupported: true, trustedFeatures: trusted, processVScale: 2,
          kernelAdmission: { file, notes in
            signatureCalls += 1
            return file.count == kernel.count && notes.signature != nil
          })
      }
    }
    #expect(signatureCalls == 1)
    #expect(installed?.entryPhysical == physical + 2)
    #expect(installed?.virtualBase == virtual)
    #expect(installed?.physicalBase == physical)
    #expect(Array(memory[0..<4]) == [1, 2, 3, 4])
    #expect(Array(memory[0x2000..<0x2008]) == kernelLE(virtual + 0x10, 8))
    #expect(Array(memory[0x2008..<0x2010]) == kernelLE(virtual + 0x20, 8))
    #expect(memory[0x2010...].allSatisfy { $0 == 0 })

    guard let installed else {
      Issue.record("missing installed kernel proof")
      return
    }
    let handoff = bootInfoForInstalledKernel(emptyBootInfo(), installed: installed)
    #expect(handoff.kernelVirtual == virtual)
    #expect(handoff.kernelPhysical == physical)
    #expect(handoff.slot == 0)
    #expect(handoff.options == 0)

    memory = [UInt8](repeating: 0xa5, count: 0x3000)
    let before = memory
    var placementRefusal: MeasuredKernelInstallationRefusal?
    let refused = kernelX64FeatureSet.withUnsafeBytes { trusted in
      memory.withUnsafeMutableBytes {
        installMeasuredKernelAdmission(
          measured: measured, archive: archiveBytes, memory: $0,
          machine: ElfMachine.x64, virtualBase: virtual + 1, physicalBase: physical,
          currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
          architectureBaselineSupported: true, trustedFeatures: trusted, processVScale: 2,
          kernelAdmission: { _, _ in true }, refusal: &placementRefusal)
      }
    }
    #expect(refused == nil)
    #expect(placementRefusal == .staging(.invalidKernelPlacement))
    #expect(memory == before)

    var policyRefusal: MeasuredKernelInstallationRefusal?
    let unsignedRefused = kernelX64FeatureSet.withUnsafeBytes { trusted in
      memory.withUnsafeMutableBytes {
        installMeasuredKernelAdmission(
          measured: measured, archive: archiveBytes, memory: $0,
          machine: ElfMachine.x64, virtualBase: virtual, physicalBase: physical,
          currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
          architectureBaselineSupported: true, trustedFeatures: trusted, processVScale: 2,
          kernelAdmission: { _, _ in false }, refusal: &policyRefusal)
      }
    }
    #expect(unsignedRefused == nil)
    #expect(policyRefusal == .kernelPolicyRefused)
    #expect(memory == before)

    var baselineRefusal: MeasuredKernelInstallationRefusal?
    let unsupportedRefused = kernelX64FeatureSet.withUnsafeBytes { trusted in
      memory.withUnsafeMutableBytes {
        installMeasuredKernelAdmission(
          measured: measured, archive: archiveBytes, memory: $0,
          machine: ElfMachine.x64, virtualBase: virtual, physicalBase: physical,
          currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
          architectureBaselineSupported: false, trustedFeatures: trusted, processVScale: 2,
          kernelAdmission: { _, _ in true }, refusal: &baselineRefusal)
      }
    }
    #expect(unsupportedRefused == nil)
    #expect(baselineRefusal == .architectureBaselineUnsupported)
    #expect(memory == before)

    let missingFeatures = kernelFeatureSet(Array(kernelX64Features.dropLast()))
    var featureRefusal: MeasuredKernelInstallationRefusal?
    let featureRefused = missingFeatures.withUnsafeBytes { trusted in
      memory.withUnsafeMutableBytes {
        installMeasuredKernelAdmission(
          measured: measured, archive: archiveBytes, memory: $0,
          machine: ElfMachine.x64, virtualBase: virtual, physicalBase: physical,
          currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
          architectureBaselineSupported: true, trustedFeatures: trusted, processVScale: 2,
          kernelAdmission: { _, _ in true }, refusal: &featureRefusal)
      }
    }
    #expect(featureRefused == nil)
    #expect(featureRefusal == .unsupportedCPUFeature)
    #expect(memory == before)

    var vectorRefusal: MeasuredKernelInstallationRefusal?
    let vectorRefused = kernelX64FeatureSet.withUnsafeBytes { trusted in
      memory.withUnsafeMutableBytes {
        installMeasuredKernelAdmission(
          measured: measured, archive: archiveBytes, memory: $0,
          machine: ElfMachine.x64, virtualBase: virtual, physicalBase: physical,
          currentTrain: LoaderTrainVersion(year: 26, month: 11, week: 1)!,
          architectureBaselineSupported: true, trustedFeatures: trusted, processVScale: 1,
          kernelAdmission: { _, _ in true }, refusal: &vectorRefusal)
      }
    }
    #expect(vectorRefused == nil)
    #expect(vectorRefusal == .incompatibleProcessVScale)
    #expect(memory == before)
  }
}

private func kernelMapEntry(_ bytes: [UInt8], at index: Int) -> (base: UInt64, length: UInt64, kind: UInt32) {
  func word(at offset: Int) -> UInt64 {
    var value: UInt64 = 0
    for byte in 0..<8 { value |= UInt64(bytes[offset + byte]) << UInt64(byte * 8) }
    return value
  }
  let offset = index * 32
  return (word(at: offset), word(at: offset + 8), UInt32(word(at: offset + 16) & 0xffff_ffff))
}

private func withMeasuredKernelFixture(_ body: (ArchiveBytes, ProtectedBootSetAdmission) -> Void) {
  var digestCount = 0
  var store = TestSlotStore(state: ProtectedSlotConfiguration(
    active: 0,
    a: SlotState(tries: 0, confirmed: true),
    b: SlotState(tries: 3, confirmed: false)))
  let kernel = kernelImageFixture()
  let archive = inventoryArchive(extraMembers: admissionDrivers() + [
    InventoryMember(path: "kernel", payload: kernel),
  ])
  let admission = admitInventory(archive: archive, store: &store, digestCount: &digestCount)
  body(archive, admission)
}

private func placeFixtureOnSoC(
  archive: ArchiveBytes,
  admission: ProtectedBootSetAdmission,
  pinned: [SoCMemorySpan],
  words: [UInt64],
  recordRefusal: ((SoCMeasuredKernelPlacementRefusal) -> Void)? = nil,
  calls: inout Int
) -> SoCMeasuredKernelPlacement? {
  let p: UInt64 = 4096
  let bankBase: UInt64 = 0x4000_0000
  let banks = [SoCMemorySpan(base: bankBase, length: 16 * p)]
  let reservations: [SoCMemorySpan] = []
  let virtualStart: UInt64 = 0xffff_8000_0000_0000
  let slots: UInt64 = 1 << 18
  let imageBytes: UInt64 = 0x3000
  let virtualLength = imageBytes + (slots - 1) * p
  var wordIndex = 0
  var cuts = [UInt64](repeating: 0, count: 16)
  var exactRefusal: SoCMeasuredKernelPlacementRefusal?
  let result: SoCMeasuredKernelPlacement? = archive.data.withUnsafeBytes { archiveBytes in
    guard let measured = measureAdmittedBootSet(admission, archive: archiveBytes, measure: { _, _ in true })
    else { return nil }
    return banks.withUnsafeBufferPointer { bankBuffer in
      reservations.withUnsafeBufferPointer { reservationBuffer in
        pinned.withUnsafeBufferPointer { pinnedBuffer in
          cuts.withUnsafeMutableBufferPointer { cutBuffer in
            placeMeasuredKernelOnSoCAdmission(
              measured: measured,
              archive: archiveBytes,
              machine: ElfMachine.x64,
              positions: KernelPositions(
                region: virtualStart..<(virtualStart + virtualLength), spacing: p)!,
              memoryBanks: bankBuffer,
              reservations: reservationBuffer,
              pinned: pinnedBuffer,
              pageSize: p,
              cuts: cutBuffer,
              entropyWord: {
                defer { wordIndex += 1 }
                return wordIndex < words.count ? words[wordIndex] : nil
              },
              refusal: &exactRefusal)
          }
        }
      }
    }
  }
  calls = wordIndex
  if let exactRefusal { recordRefusal?(exactRefusal) }
  return result
}

@Test func soCKernelPlacementUsesIndependentDrawsAndTheMapKeepsTheKernelReserved() {
  withMeasuredKernelFixture { archive, admission in
    let p: UInt64 = 4096
    let base: UInt64 = 0x4000_0000
    let bootSet = SoCMemorySpan(base: base + p, length: 2 * p)
    let handoff = SoCMemorySpan(base: base + 3 * p, length: p)
    let treePin = SoCMemorySpan(base: base + 4 * p, length: p)
    var calls = 0
    let placement = placeFixtureOnSoC(
      archive: archive,
      admission: admission,
      pinned: [bootSet, handoff, treePin],
      words: [3, 11],
      calls: &calls)
    #expect(calls == 2)
    #expect(placement?.virtualBase == 0xffff_8000_0000_0000 + 3 * p)
    #expect(placement?.physicalBase == base + 7 * p)
    #expect(placement?.physicalExtent == SoCMemorySpan(base: base + 7 * p, length: 3 * p))

    guard let extent = placement?.physicalExtent else {
      Issue.record("missing SoC placement")
      return
    }
    let banks = [SoCMemorySpan(base: base, length: 16 * p)]
    let reservations: [SoCMemorySpan] = []
    var cuts = [UInt64](repeating: 0, count: 12)
    var output = [UInt8](repeating: 0xaa, count: 7 * 32)
    let count = banks.withUnsafeBufferPointer { bankBuffer in
      reservations.withUnsafeBufferPointer { reservationBuffer in
        cuts.withUnsafeMutableBufferPointer { cutBuffer in
          output.withUnsafeMutableBytes { outputBuffer in
            writeSoCMemoryMap(
              memoryBanks: bankBuffer,
              reservations: reservationBuffer,
              deviceTree: SoCMemorySpan(base: base + 4 * p + 0x10, length: 0x20),
              bootSet: bootSet,
              bootInformation: handoff,
              pageSize: p,
              kernel: extent,
              cuts: cutBuffer,
              output: outputBuffer)
          }
        }
      }
    }
    #expect(count == 7)
    let expected: [(UInt64, UInt64, UInt32)] = [
      (0, p, 0), (p, 2 * p, 7), (3 * p, p, 8), (4 * p, p, 1),
      (5 * p, 2 * p, 0), (7 * p, 3 * p, 1), (10 * p, 6 * p, 0),
    ]
    for (index, want) in expected.enumerated() {
      let got = kernelMapEntry(output, at: index)
      #expect(got.base == base + want.0)
      #expect(got.length == want.1)
      #expect(got.kind == want.2)
    }
  }
}

@Test func soCKernelPlacementNeverReusesARejectedPhysicalEntropyWord() {
  withMeasuredKernelFixture { archive, admission in
    let p: UInt64 = 4096
    let base: UInt64 = 0x4000_0000
    let bootSet = SoCMemorySpan(base: base + p, length: 2 * p)
    let handoff = SoCMemorySpan(base: base + 3 * p, length: p)
    let treePin = SoCMemorySpan(base: base + 4 * p, length: p)
    var calls = 0
    let placement = placeFixtureOnSoC(
      archive: archive,
      admission: admission,
      pinned: [bootSet, handoff, treePin],
      words: [5, 0, 20],
      calls: &calls)
    #expect(calls == 3)
    #expect(placement?.virtualBase == 0xffff_8000_0000_0000 + 5 * p)
    // Nine physical positions reject words below 2^64 mod 9 = 7. The zero is
    // discarded; the fresh word 20 selects modulo rank 2.
    #expect(placement?.physicalBase == base + 7 * p)
  }
}

@Test func soCKernelPlacementFailsClosedOnEntropyOrMemoryEvidence() {
  withMeasuredKernelFixture { archive, admission in
    let p: UInt64 = 4096
    let base: UInt64 = 0x4000_0000
    let bootSet = SoCMemorySpan(base: base + p, length: 2 * p)
    let handoff = SoCMemorySpan(base: base + 3 * p, length: p)
    let treePin = SoCMemorySpan(base: base + 4 * p, length: p)
    var calls = 0
    var refusals: [SoCMeasuredKernelPlacementRefusal] = []
    #expect(placeFixtureOnSoC(
      archive: archive, admission: admission,
      pinned: [bootSet, handoff, treePin], words: [],
      recordRefusal: { refusals.append($0) }, calls: &calls) == nil)

    let unsorted = [treePin, bootSet, handoff]
    #expect(placeFixtureOnSoC(
      archive: archive, admission: admission,
      pinned: unsorted, words: [3, 11],
      recordRefusal: { refusals.append($0) }, calls: &calls) == nil)
    #expect(refusals == [.virtualEntropyUnavailable, .physicalPlacementUnavailable])
  }
}

@Test func kernelPositionsDrawOnlyBasesEveryImageFitsAndIsAlignedAt() throws {
  for machine in [ElfMachine.aarch64, ElfMachine.x64, ElfMachine.rv64] {
    let positions = try #require(KernelPositions(machine: machine))
    let largest = KernelPositions.imageByteLimit
    let first = try #require(positions.base(bytes: largest, alignment: 16384, word: 0))
    let last = try #require(positions.base(bytes: largest, alignment: 16384, word: UInt64.max))
    #expect(first == positions.region.lowerBound)
    #expect(last > first && (last - first) % positions.spacing == 0)
    // The largest image ends inside the region, short of the address-space top.
    #expect(last <= UInt64.max - (largest - 1))
    #expect(positions.region.contains(last + (largest - 1)))
    // Only the low 18 bits of a word select: there are exactly 2^18 bases.
    #expect(positions.base(bytes: 4096, alignment: 4096, word: 1 << 18) == first)
    #expect(
      positions.base(bytes: 4096, alignment: 4096, word: (1 << 18) - 1) == last)
    // An image larger than the room above the last position, or one whose
    // alignment the positions do not honor, has no base.
    #expect(positions.base(bytes: largest + 4096, alignment: 4096, word: 0) == nil)
    #expect(positions.base(bytes: 4096, alignment: positions.spacing << 1, word: 0) == nil)
    #expect(positions.base(bytes: 4096, alignment: 0, word: 0) == nil)
  }
  #expect(KernelPositions(machine: 3) == nil)
  #expect(KernelPositions(region: 0x1000..<0xffff_ffff_ffff_0000, spacing: 4096) == nil)
  #expect(KernelPositions(region: 0xffff_8000_0000_0000..<0xffff_8000_0001_0000, spacing: 4096) == nil)
  #expect(KernelPositions(region: 0xffff_8000_0000_0000..<0xffff_c000_0000_0000, spacing: 12288) == nil)
}
