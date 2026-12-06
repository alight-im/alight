import KCore
import TarwinBoot
import Testing

@testable import Tarboot

private struct Tree: ByteSource {
  var bytes: [UInt8]
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
}

/// A minimal flattened-tree writer for these tests.
private struct TreeWriter {
  var structure: [UInt8] = []
  var strings: [UInt8] = []
  var offsets: [String: UInt32] = [:]

  static func put32(_ value: UInt32, _ bytes: inout [UInt8]) {
    for shift in stride(from: 24, through: 0, by: -8) { bytes.append(UInt8((value >> shift) & 255)) }
  }
  static func words(_ values: [UInt64]) -> [UInt8] {
    var bytes: [UInt8] = []
    for value in values {
      put32(UInt32(value >> 32), &bytes)
      put32(UInt32(value & 0xffff_ffff), &bytes)
    }
    return bytes
  }
  mutating func begin(_ name: String) {
    Self.put32(1, &structure)
    structure += Array(name.utf8) + [0]
    while structure.count & 3 != 0 { structure.append(0) }
  }
  mutating func end() { Self.put32(2, &structure) }
  mutating func property(_ name: String, _ value: [UInt8]) {
    let offset: UInt32
    if let known = offsets[name] {
      offset = known
    } else {
      offset = UInt32(strings.count)
      strings += Array(name.utf8) + [0]
      offsets[name] = offset
    }
    Self.put32(3, &structure)
    Self.put32(UInt32(value.count), &structure)
    Self.put32(offset, &structure)
    structure += value
    while structure.count & 3 != 0 { structure.append(0) }
  }
  mutating func cells(_ name: String, _ values: [UInt32]) {
    var bytes: [UInt8] = []
    for value in values { Self.put32(value, &bytes) }
    property(name, bytes)
  }
  mutating func finish() -> Tree {
    Self.put32(9, &structure)
    var bytes: [UInt8] = []
    let structureOffset = 56
    let stringsOffset = structureOffset + structure.count
    for word in [
      0xd00d_feed, UInt32(stringsOffset + strings.count), UInt32(structureOffset),
      UInt32(stringsOffset), 40, 17, 16, 0, UInt32(strings.count), UInt32(structure.count),
    ] { Self.put32(word, &bytes) }
    bytes += [UInt8](repeating: 0, count: 16)
    bytes += structure
    bytes += strings
    return Tree(bytes: bytes)
  }
}

private func chosenTree(_ properties: [(String, [UInt8])], chosenNodes: Int = 1) -> Tree {
  var writer = TreeWriter()
  writer.begin("")
  writer.cells("#address-cells", [2])
  writer.cells("#size-cells", [2])
  for _ in 0..<chosenNodes {
    writer.begin("chosen")
    for (name, value) in properties { writer.property(name, value) }
    writer.end()
  }
  writer.end()
  return writer.finish()
}

private let slotA: [UInt64] = [0x4800_0000, 0x12345, 0x4900_0000, 0x1400]
private let slotB: [UInt64] = [0x4a00_0000, 0x22222, 0x4b00_0000, 0x1400]
private let recovery: [UInt64] = [0x4c00_0000, 0x33333, 0x4d00_0000, 0x1400]

@Test func soCBootObjectsNameExactlyWhatTheChainLoaded() {
  let tree = chosenTree([
    ("bootargs", Array("quiet\0".utf8)),
    ("tarwin,boot-set-a", TreeWriter.words(slotA)),
    ("tarwin,boot-set-recovery", TreeWriter.words(recovery)),
  ])
  let objects = socBootObjects(tree)
  #expect(objects?.a == SoCBootObject(
    archive: SoCMemorySpan(base: slotA[0], length: slotA[1]),
    signature: SoCMemorySpan(base: slotA[2], length: slotA[3])))
  #expect(objects?.b == nil)
  #expect(objects?.recovery?.archive.base == recovery[0])
  // A tree with no Tarwin properties, or no /chosen at all, names nothing.
  #expect(socBootObjects(chosenTree([])) == SoCBootObjects())
  #expect(socBootObjects(chosenTree([], chosenNodes: 0)) == SoCBootObjects())
}

@Test func soCBootObjectFollowsProtectedSelection() {
  let objects = socBootObjects(chosenTree([
    ("tarwin,boot-set-a", TreeWriter.words(slotA)),
    ("tarwin,boot-set-b", TreeWriter.words(slotB)),
    ("tarwin,boot-set-recovery", TreeWriter.words(recovery)),
  ]))!
  #expect(socBootObject(objects, for: .slot(.a)) == objects.a)
  #expect(socBootObject(objects, for: .slot(.b)) == objects.b)
  #expect(socBootObject(objects, for: .recovery) == objects.recovery)
  #expect(socBootObject(objects, for: .persistenceUncertain) == nil)
  // A slot the chain did not load is not replaced by another one.
  var onlyA = SoCBootObjects()
  onlyA.a = objects.a
  #expect(socBootObject(onlyA, for: .slot(.b)) == nil)
  #expect(socBootObject(onlyA, for: .recovery) == nil)
}

@Test func soCBootObjectsRefuseAnAmbiguousOrMalformedInventory() {
  func refused(_ properties: [(String, [UInt8])], chosenNodes: Int = 1) -> Bool {
    socBootObjects(chosenTree(properties, chosenNodes: chosenNodes)) == nil
  }
  let a = TreeWriter.words(slotA)
  // Repeated property, repeated node, wrong size.
  #expect(refused([("tarwin,boot-set-a", a), ("tarwin,boot-set-a", a)]))
  #expect(refused([("tarwin,boot-set-a", a)], chosenNodes: 2))
  #expect(refused([("tarwin,boot-set-a", Array(a.dropLast(8)))]))
  #expect(refused([("tarwin,boot-set-a", a + [0, 0, 0, 0])]))
  // Empty, wrapping and unaligned extents.
  #expect(refused([("tarwin,boot-set-a", TreeWriter.words([slotA[0], 0, slotA[2], slotA[3]]))]))
  #expect(refused([("tarwin,boot-set-a", TreeWriter.words([slotA[0], slotA[1], slotA[2], 0]))]))
  #expect(refused([
    ("tarwin,boot-set-a", TreeWriter.words([UInt64.max - 4095, 0x2000, slotA[2], slotA[3]]))
  ]))
  #expect(refused([
    ("tarwin,boot-set-a", TreeWriter.words([slotA[0] + 8, slotA[1], slotA[2], slotA[3]]))
  ]))
  // A signature inside its archive, and two objects sharing bytes.
  #expect(refused([
    ("tarwin,boot-set-a", TreeWriter.words([slotA[0], slotA[1], slotA[0] + 0x100, 0x10]))
  ]))
  #expect(refused([
    ("tarwin,boot-set-a", a),
    ("tarwin,boot-set-b", TreeWriter.words([slotA[0] + 0x1000, 0x100, slotB[2], slotB[3]])),
  ]))
  // A damaged tree names nothing, even when the property was already read.
  var damaged = chosenTree([("tarwin,boot-set-a", a)])
  damaged.bytes[39] ^= 0x04  // structure size no longer matches
  #expect(socBootObjects(damaged) == nil)
}

private func deviceTree(_ devices: [(name: String, compatible: String, status: String?, reg: [UInt64])],
  addressCells: UInt32 = 2, sizeCells: UInt32 = 2, cells: [(String, UInt32)] = []) -> Tree {
  var writer = TreeWriter()
  writer.begin("")
  writer.cells("#address-cells", [addressCells])
  writer.cells("#size-cells", [sizeCells])
  for device in devices {
    writer.begin(device.name)
    writer.property("compatible", Array(device.compatible.utf8))
    if let status = device.status { writer.property("status", Array((status + "\0").utf8)) }
    writer.property("reg", TreeWriter.words(device.reg))
    for (name, value) in cells { writer.cells(name, [value]) }
    writer.end()
  }
  writer.end()
  return writer.finish()
}

@Test func soCByteSerialWindowIsOnlyAByteWidePort() {
  let port: [(name: String, compatible: String, status: String?, reg: [UInt64])] = [
    ("serial@10000000", "ns16550a\0", nil, [0x1000_0000, 0x100])
  ]
  let window = SoCMemorySpan(base: 0x1000_0000, length: 0x100)
  #expect(socByteSerialWindow(deviceTree(port)) == window)
  #expect(socByteSerialWindow(deviceTree(port, cells: [("reg-shift", 0), ("reg-io-width", 1)])) == window)
  // Registers spaced or widened are another layout: no console, not a guess.
  #expect(socByteSerialWindow(deviceTree(port, cells: [("reg-shift", 2)])) == nil)
  #expect(socByteSerialWindow(deviceTree(port, cells: [("reg-io-width", 4)])) == nil)
  // The general finder still sees the device either way.
  #expect(socDeviceWindow(deviceTree(port, cells: [("reg-shift", 2)]), compatible: "ns16550a") == window)
  #expect(socByteSerialWindow(deviceTree([
    ("pl011@9000000", "arm,pl011\0", nil, [0x900_0000, 0x1000])
  ])) == nil)
}

@Test func soCDeviceWindowIsTheSingleEnabledMatchingDevice() {
  let tpm = "tcg,tpm-tis-mmio\0"
  let tree = deviceTree([
    ("pl011@9000000", "arm,pl011\0arm,primecell\0", nil, [0x900_0000, 0x1000]),
    ("tpm@c000000", tpm, "okay", [0xc00_0000, 0x5000]),
  ])
  #expect(socDeviceWindow(tree, compatible: "tcg,tpm-tis-mmio")
    == SoCMemorySpan(base: 0xc00_0000, length: 0x5000))
  // A later entry of the compatible list matches; a prefix does not.
  #expect(socDeviceWindow(tree, compatible: "arm,primecell")
    == SoCMemorySpan(base: 0x900_0000, length: 0x1000))
  #expect(socDeviceWindow(tree, compatible: "arm,pl01") == nil)
  #expect(socDeviceWindow(tree, compatible: "arm,sbsa-uart") == nil)
}

@Test func soCDeviceWindowNeverGuesses() {
  let tpm = "tcg,tpm-tis-mmio\0"
  // Two candidates, a disabled device, an empty window, other cell geometry.
  #expect(socDeviceWindow(deviceTree([
    ("tpm@c000000", tpm, nil, [0xc00_0000, 0x5000]),
    ("tpm@d000000", tpm, nil, [0xd00_0000, 0x5000]),
  ]), compatible: "tcg,tpm-tis-mmio") == nil)
  #expect(socDeviceWindow(deviceTree([
    ("tpm@c000000", tpm, "disabled", [0xc00_0000, 0x5000])
  ]), compatible: "tcg,tpm-tis-mmio") == nil)
  #expect(socDeviceWindow(deviceTree([
    ("tpm@c000000", tpm, nil, [0xc00_0000, 0])
  ]), compatible: "tcg,tpm-tis-mmio") == nil)
  #expect(socDeviceWindow(deviceTree([
    ("tpm@c000000", tpm, nil, [0xc00_0000, 0x5000])
  ], addressCells: 1, sizeCells: 1), compatible: "tcg,tpm-tis-mmio") == nil)
  // A disabled duplicate does not hide the enabled device.
  #expect(socDeviceWindow(deviceTree([
    ("tpm@c000000", tpm, "disabled", [0xc00_0000, 0x5000]),
    ("tpm@d000000", tpm, "okay", [0xd00_0000, 0x5000]),
  ]), compatible: "tcg,tpm-tis-mmio") == SoCMemorySpan(base: 0xd00_0000, length: 0x5000))
}

@Test func soCBootObjectScanBenchmark() {
  // The scan is one pass over the tree: time grows with the tree, not with
  // anything else. A tree with thousands of unrelated nodes still answers.
  var writer = TreeWriter()
  writer.begin("")
  writer.cells("#address-cells", [2])
  writer.cells("#size-cells", [2])
  for index in 0..<4000 {
    writer.begin("device@\(index)")
    writer.property("compatible", Array("vendor,thing\0".utf8))
    writer.property("reg", TreeWriter.words([UInt64(index) << 16, 0x1000]))
    writer.end()
  }
  writer.begin("chosen")
  writer.property("tarwin,boot-set-b", TreeWriter.words(slotB))
  writer.end()
  writer.end()
  let tree = writer.finish()
  let clock = ContinuousClock()
  var found = 0
  let elapsed = clock.measure {
    for _ in 0..<20 where socBootObjects(tree)?.b != nil { found += 1 }
  }
  #expect(found == 20)
  #expect(elapsed < .seconds(20))
}

private func cells(_ values: [UInt32]) -> [UInt8] {
  var bytes: [UInt8] = []
  for value in values { TreeWriter.put32(value, &bytes) }
  return bytes
}

private func chainProperties() -> [(String, [UInt8])] {
  [
    ("tarwin,verified-boot", []),
    ("tarwin,iommu-covers-all", []),
    ("tarwin,devicetree-specification", cells([0, 4])),
    ("tarwin,boot-storage", cells([2, 4, 0]) + TreeWriter.words([512_000_000_000])),
    ("tarwin,utc", TreeWriter.words([1_795_237_613])),
    ("tarwin,release-root", TreeWriter.words([0x4800_0000, 900])),
    ("tarwin,revocations", TreeWriter.words([0x4800_1000, 20])),
  ]
}

@Test func soCChainEvidenceDecidesPlatformAdmissionWithObservedFacts() {
  guard let evidence = socChainEvidence(chosenTree(chainProperties())) else {
    Issue.record("complete chain declarations must be readable")
    return
  }
  #expect(evidence.releaseRoot == SoCMemorySpan(base: 0x4800_0000, length: 900))
  #expect(evidence.platformRoot == nil)
  #expect(!evidence.developerMode)
  #expect(!evidence.storage.nvme)

  var processors = CpuIntersection(count: 0, common: 0, refused: false)
  #expect(addProcessor(&processors, mandatory: true, optional: 0))
  func admitted(_ chain: SoCChainEvidence, memory: UInt64, root: Bool, entropy: Bool) -> Bool {
    admitTarwinPlatform(
      facts: socPlatformFacts(
        chain: chain, memoryBytes: memory, rootOfTrust: root,
        monotonicCounter: root, sealedStorage: root, entropySource: entropy),
      processors: processors) != nil
  }
  let eight: UInt64 = 8 << 30
  #expect(admitted(evidence, memory: eight, root: true, entropy: true))
  // What the payload observes is never taken from the chain.
  #expect(!admitted(evidence, memory: eight - 4096, root: true, entropy: true))
  #expect(!admitted(evidence, memory: eight, root: false, entropy: true))
  #expect(!admitted(evidence, memory: eight, root: true, entropy: false))

  // Each chain declaration is needed for admission.
  for missing in ["tarwin,verified-boot", "tarwin,iommu-covers-all"] {
    let tree = chosenTree(chainProperties().filter { $0.0 != missing })
    guard let weaker = socChainEvidence(tree) else {
      Issue.record("an absent flag is a readable 'no'")
      continue
    }
    #expect(!admitted(weaker, memory: eight, root: true, entropy: true))
  }
  var small = chainProperties()
  small[3].1 = cells([1, 1, 3]) + TreeWriter.words([512_000_000_000])
  if let old = socChainEvidence(chosenTree(small)) {
    #expect(old.storage.nvme)
    #expect(!admitted(old, memory: eight, root: true, entropy: true))
  } else {
    Issue.record("an old storage revision is readable and then refused")
  }
}

@Test func soCRecoveryKeyHeldAtPowerOnBootsRecoveryAndSpendsNoTry() {
  let objects = socBootObjects(chosenTree([
    ("tarwin,boot-set-a", TreeWriter.words(slotA)),
    ("tarwin,boot-set-recovery", TreeWriter.words(recovery)),
  ]))!
  let fresh = SlotState(tries: 3, confirmed: false)
  let healthy = ProtectedSlotConfiguration(active: 0, a: fresh, b: fresh)
  for held in [false, true] {
    let properties = chainProperties() + (held ? [("tarwin,recovery-key", [])] : [])
    guard let chain = socChainEvidence(chosenTree(properties)) else {
      Issue.record("complete declarations were refused")
      return
    }
    var store = TestSlotStore(state: healthy)
    let selection = selectProtectedBootSlot(&store, recoveryRequested: chain.recoveryKey)
    #expect(socBootObject(objects, for: selection) == (held ? objects.recovery : objects.a))
    // The key leaves the slots as they were; a normal boot spends a try.
    #expect((store.state == healthy) == held)
    // Recovery by key is a choice, not the fallback of section 35's B0003.
    #expect(bootDiagnostic(forSelection: selection, before: held ? nil : healthy) == nil)
  }
  // The key is a flag: held twice or with a value, the chain is refused.
  #expect(
    socChainEvidence(chosenTree(chainProperties() + [("tarwin,recovery-key", [1])])) == nil)
  #expect(
    socChainEvidence(
      chosenTree(chainProperties() + [("tarwin,recovery-key", []), ("tarwin,recovery-key", [])]))
      == nil)
}

@Test func soCChainEvidenceRefusesIncompleteOrAmbiguousDeclarations() {
  #expect(socChainEvidence(chosenTree(chainProperties())) != nil)
  for required in [
    "tarwin,devicetree-specification", "tarwin,boot-storage", "tarwin,utc",
    "tarwin,release-root", "tarwin,revocations",
  ] {
    #expect(socChainEvidence(chosenTree(chainProperties().filter { $0.0 != required })) == nil)
  }
  // A repeated property, a flag with a value, an unknown storage kind, a
  // clock that is not a signed count, an empty extent, overlapping extents
  // and a second /chosen are each refused.
  let bad: [[(String, [UInt8])]] = [
    chainProperties() + [("tarwin,utc", TreeWriter.words([5]))],
    chainProperties().map { $0.0 == "tarwin,verified-boot" ? ($0.0, [1]) : $0 },
    chainProperties().map {
      $0.0 == "tarwin,boot-storage"
        ? ($0.0, cells([3, 4, 0]) + TreeWriter.words([512_000_000_000])) : $0
    },
    chainProperties().map { $0.0 == "tarwin,utc" ? ($0.0, TreeWriter.words([1 << 63])) : $0 },
    chainProperties().map {
      $0.0 == "tarwin,revocations" ? ($0.0, TreeWriter.words([0x4800_1000, 0])) : $0
    },
    chainProperties() + [("tarwin,platform-root", TreeWriter.words([0x4800_0100, 900]))],
  ]
  for properties in bad { #expect(socChainEvidence(chosenTree(properties)) == nil) }
  #expect(socChainEvidence(chosenTree(chainProperties(), chosenNodes: 2)) == nil)
  var damaged = chosenTree(chainProperties())
  damaged.bytes[39] ^= 0x04
  #expect(socChainEvidence(damaged) == nil)
}

@Test func soCEnrolledSignerClassIsAnExactRootMatch() {
  let release: [UInt8] = [1, 2, 3, 4], platform: [UInt8] = [9, 8, 7]
  func signer(_ root: [UInt8], release: [UInt8]?, platform: [UInt8]?) -> BootSignerClass? {
    root.withUnsafeBytes { rootBytes in
      (release ?? []).withUnsafeBytes { releaseBytes in
        (platform ?? []).withUnsafeBytes { platformBytes in
          socEnrolledSignerClass(
            root: rootBytes, release: release == nil ? nil : releaseBytes,
            platform: platform == nil ? nil : platformBytes)
        }
      }
    }
  }
  func isRelease(_ value: BootSignerClass?) -> Bool {
    if case .tesseraRelease? = value { return true }
    return false
  }
  func isPlatform(_ value: BootSignerClass?) -> Bool {
    if case .userPlatform? = value { return true }
    return false
  }
  #expect(isRelease(signer(release, release: release, platform: platform)))
  #expect(isPlatform(signer(platform, release: release, platform: platform)))
  #expect(signer([1, 2, 3, 5], release: release, platform: platform) == nil)
  #expect(signer([1, 2, 3], release: release, platform: platform) == nil)
  #expect(signer(release, release: nil, platform: platform) == nil)
  #expect(signer([], release: [], platform: nil) == nil)
}

@Test func soCChainEvidenceScanBenchmark() {
  var writer = TreeWriter()
  writer.begin("")
  for index in 0..<4000 {
    writer.begin("device@\(index)")
    writer.cells("reg", [0, UInt32(index), 0, 4096])
    writer.end()
  }
  writer.begin("chosen")
  for (name, value) in chainProperties() { writer.property(name, value) }
  writer.end()
  writer.end()
  let tree = writer.finish()
  let clock = ContinuousClock()
  var found = 0
  let elapsed = clock.measure {
    for _ in 0..<20 where socChainEvidence(tree) != nil { found += 1 }
  }
  #expect(found == 20)
  print("chain evidence scan: \(tree.bytes.count) byte tree, \(elapsed / 20) each")
}

@Test func soCPinnedSpansAreRoundedSortedAndMerged() {
  var spans = [
    SoCMemorySpan(base: 0x9000, length: 0x10),
    SoCMemorySpan(base: 0x1234, length: 0x2000),
    SoCMemorySpan(base: 0x3fff, length: 2),
    SoCMemorySpan(base: 0x20000, length: 0x1000),
    SoCMemorySpan(base: 0, length: 0),
  ]
  let count = spans.withUnsafeMutableBufferPointer {
    normalizeSoCPinnedSpans($0, count: 4, pageSize: 4096)
  }
  #expect(count == 3)
  #expect(Array(spans[..<3]) == [
    SoCMemorySpan(base: 0x1000, length: 0x4000),
    SoCMemorySpan(base: 0x9000, length: 0x1000),
    SoCMemorySpan(base: 0x20000, length: 0x1000),
  ])
  // Every input byte is still covered, and an empty span or a page size
  // that is not a power of two is refused.
  #expect(spans.withUnsafeMutableBufferPointer {
    normalizeSoCPinnedSpans($0, count: 5, pageSize: 4096)
  } == nil)
  #expect(spans.withUnsafeMutableBufferPointer {
    normalizeSoCPinnedSpans($0, count: 3, pageSize: 6000)
  } == nil)
}

@Test func soCPinnedSpanNormalizationBenchmark() {
  // Far more objects than a chain loads, in the worst (descending) order.
  let count = 512
  var spans = (0..<count).map {
    SoCMemorySpan(base: UInt64(count - $0) * 0x10_0000 + 0x123, length: 0x2345)
  }
  let clock = ContinuousClock()
  var kept: Int?
  let elapsed = clock.measure {
    kept = spans.withUnsafeMutableBufferPointer {
      normalizeSoCPinnedSpans($0, count: count, pageSize: 4096)
    }
  }
  #expect(kept == count)
  print("SoC pinned span normalization: \(count) spans in \(elapsed)")
}
