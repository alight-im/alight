import XCTest

@testable import TarwinSecurity
@testable import TarwinSecurityService

// Scale benchmarks for the security package's lookup operations (Tarwin.md
// section 25, repository performance rule): revocation, attestation
// membership and entitlement queries must stay bounded as train history
// grows. Each benchmark measures the best of several repetitions so a
// shared-machine interruption cannot fail the gate, and every bound is
// orders of magnitude above the measured indexed cost yet far below any
// scan of the same data.

private func bestOf(_ repetitions: Int, _ body: () -> Void) -> UInt64 {
  var best = UInt64.max
  for _ in 0..<repetitions {
    let start = DispatchTime.now().uptimeNanoseconds
    body()
    let cost = DispatchTime.now().uptimeNanoseconds - start
    if cost < best { best = cost }
  }
  return best
}

final class ScaleBenchmarkTests: XCTestCase {
  private func id(_ a: UInt64) -> RevokedBuildIdentifier {
    RevokedBuildIdentifier(w0: a, w1: 0, w2: 0, w3: 0)
  }

  func testRevocationIdentifierLookupAtMillionEntryScale() {
    let count = 1_000_000
    var entries: [RevokedBuildIdentifier] = []
    entries.reserveCapacity(count)
    for i in 0..<count { entries.append(id(UInt64(i) &* 2)) }
    guard let list = RevocationList(train: revocationTrain(26, 11, 1), buildIdentifiers: entries, serials: []) else {
      XCTFail("sorted million-entry list rejected")
      return
    }
    // Correctness at scale: edge, interior, absent-low, absent-high.
    XCTAssertTrue(list.buildIdentifierRevoked(id(0)))
    XCTAssertTrue(list.buildIdentifierRevoked(id(UInt64(count / 2) &* 2)))
    XCTAssertTrue(list.buildIdentifierRevoked(id(UInt64(count - 1) &* 2)))
    XCTAssertFalse(list.buildIdentifierRevoked(id(1)))
    XCTAssertFalse(list.buildIdentifierRevoked(id(UInt64(count) &* 2)))

    // Alternate present and absent needles across the whole key space.
    let needles: [RevokedBuildIdentifier] = (0..<20_000).map {
      id(UInt64(($0 &* 977) % count) &* 2 &+ UInt64($0 & 1))
    }
    let best = bestOf(3) {
      var hits = 0
      for needle in needles where list.buildIdentifierRevoked(needle) { hits += 1 }
      XCTAssertGreaterThan(hits, 0)
    }
    // 20,000 binary searches over a million entries: indexed cost is a few
    // milliseconds at worst; a scan of the list per lookup would take
    // minutes. One second is the gate.
    XCTAssertLessThan(best, 1_000_000_000, "revocation lookup cost at 1M entries")
  }

  private func serialBytes(_ i: Int) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 8)
    for b in 0..<4 { bytes[4 + b] = UInt8(truncatingIfNeeded: i >> (8 * (3 - b))) }
    return bytes
  }

  func testRevocationWireIdentifierLookupAtMillionEntryScale() {
    // The kernel's train member remains immutable wire bytes. Lookup cost must
    // be the binary search in those bytes, independent of train history and
    // without parsing or copying per image load.
    let count = 1_000_000
    var wire = [UInt8](repeating: 0, count: 20 + count * 32)
    wire[0] = 0x54
    wire[1] = 0x52
    wire[2] = 0x56
    wire[3] = 0x31
    wire[4] = 26
    wire[5] = 11
    wire[6] = 1
    for shift in stride(from: 0, through: 24, by: 8) {
      wire[8 + shift / 8] = UInt8(truncatingIfNeeded: count >> shift)
    }
    for index in 0..<count {
      let value = UInt64(index) &* 2
      let at = 20 + index * 32
      for byte in 0..<8 {
        wire[at + byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
      }
    }
    wire.withUnsafeBytes { raw in
      guard let list = RevocationWireList(raw) else {
        XCTFail("canonical million-entry wire member rejected")
        return
      }
      var needle = [UInt8](repeating: 0, count: 32)
      func setNeedle(_ value: UInt64) {
        for byte in 0..<8 {
          needle[byte] = UInt8(truncatingIfNeeded: value >> UInt64(byte * 8))
        }
      }
      func lookup(_ value: UInt64) -> Bool {
        setNeedle(value)
        return needle.withUnsafeBytes { list.buildIdentifierRevoked($0) }
      }
      XCTAssertTrue(lookup(0))
      XCTAssertTrue(lookup(UInt64(count / 2) &* 2))
      XCTAssertTrue(lookup(UInt64(count - 1) &* 2))
      XCTAssertFalse(lookup(1))
      XCTAssertFalse(lookup(UInt64(count) &* 2))

      let needles: [UInt64] = (0..<20_000).map {
        UInt64(($0 &* 977) % count) &* 2 &+ UInt64($0 & 1)
      }
      let best = bestOf(3) {
        var hits = 0
        for value in needles where lookup(value) { hits += 1 }
        XCTAssertGreaterThan(hits, 0)
      }
      XCTAssertLessThan(best, 1_000_000_000, "wire revocation lookup cost at 1M entries")
    }
  }

  func testRevocationSerialLookupAtScale() {
    let count = 500_000
    var serials: [RevokedSerial] = []
    serials.reserveCapacity(count)
    for i in 0..<count {
      serials.append(RevokedSerial(role: .release, bytes: serialBytes(i))!)
    }
    guard let list = RevocationList(train: revocationTrain(26, 11, 1), buildIdentifiers: [], serials: serials) else {
      XCTFail("sorted serial list rejected")
      return
    }
    func serial(_ i: Int) -> RevokedSerial {
      RevokedSerial(role: .release, bytes: serialBytes(i))!
    }
    XCTAssertTrue(list.serialRevoked(serial(0)))
    XCTAssertTrue(list.serialRevoked(serial(count - 1)))
    let wrongRole = RevokedSerial(role: .developer, bytes: serialBytes(0))!
    XCTAssertFalse(list.serialRevoked(wrongRole))

    let needles: [RevokedSerial] = (0..<20_000).map { serial(($0 &* 613) % count) }
    for needle in needles {
      XCTAssertTrue(list.serialRevoked(needle))
    }
    // The kernel admission path looks up immutable certificate bytes in
    // place. Measure that direct lookup rather than the compatibility wrapper
    // that first materializes a RevokedSerial value.
    let byteNeedles: [[UInt8]] = (0..<20_000).map { serialBytes(($0 &* 613) % count) }
    let best = bestOf(3) {
      var hits = 0
      for needle in byteNeedles {
        needle.withUnsafeBytes { bytes in
          if list.serialRevoked(role: .release, serialBytes: bytes) { hits += 1 }
        }
      }
      XCTAssertEqual(hits, byteNeedles.count)
    }
    XCTAssertLessThan(best, 1_000_000_000, "direct serial lookup cost at 500k entries")
  }

  func testMonotoneInstallCheckAtScale() {
    // Train updates are infrequent, but the superset proof must still be
    // bounded: each entry resolves by binary search, never by rescanning.
    let count = 100_000
    var entries: [RevokedBuildIdentifier] = []
    entries.reserveCapacity(count + 1)
    for i in 0..<count { entries.append(id(UInt64(i))) }
    let base = RevocationList(train: revocationTrain(26, 11, 1), buildIdentifiers: entries, serials: [])!
    var grownEntries = entries
    grownEntries.append(id(UInt64(count)))
    let grown = RevocationList(train: revocationTrain(26, 11, 2), buildIdentifiers: grownEntries, serials: [])!
    let best = bestOf(3) {
      XCTAssertTrue(base.entriesAllPresent(in: grown))
    }
    XCTAssertLessThan(best, 2_000_000_000, "monotone install check at 100k entries")
  }

  func testAttestationMeasurementCatalogAtScale() {
    // A catalog entry is the complete five-measurement boot state of §6.4,
    // not one collapsed hash input that could confuse boot-set, early-process
    // and system-snapshot evidence.
    func word(_ seed: UInt64, _ lane: UInt64) -> Measurement256 {
      Measurement256(
        w0: seed, w1: seed &+ lane, w2: seed &+ lane &* 2, w3: seed &+ lane &* 3)
    }
    func set(_ seed: UInt64) -> BootMeasurements {
      BootMeasurements(
        bootSet: word(seed, 1), bootConfiguration: word(seed, 2), earlyProcesses: word(seed, 3),
        systemSnapshot: word(seed, 4), softRebootBootSet: word(seed, 5))
    }

    let count = 100_000
    var measurements: [BootMeasurements] = []
    measurements.reserveCapacity(count)
    for i in 0..<count { measurements.append(set(UInt64(count - i) &* 16)) }
    guard let catalog = AttestationMeasurementCatalog(measurements) else {
      XCTFail("duplicate-free large catalog rejected")
      return
    }
    XCTAssertTrue(catalog.contains(set(16)))
    XCTAssertTrue(catalog.contains(set(UInt64(count) &* 16)))
    XCTAssertFalse(catalog.contains(set(8)))

    let probes: [BootMeasurements] = (0..<20_000).map {
      let index = ($0 &* 397) % count
      return set(UInt64(count - index) &* 16)
    }
    let best = bestOf(3) {
      var hits = 0
      for probe in probes where catalog.contains(probe) { hits += 1 }
      XCTAssertEqual(hits, probes.count)
    }
    XCTAssertLessThan(best, 1_000_000_000, "attestation membership at 100k exact boot states")
  }

  func testSandboxAndSecurityAdmissionAtSyscallScale() {
    // These boundary checks are fixed-cost bit and enum decisions. They sit
    // on every governed operation, so prove that a million admissions remain
    // far below a millisecond-scale syscall budget rather than depending on
    // table scans or object-name comparisons.
    let capability = SandboxCapabilityEvidence(
      validObject: true, family: .networkEndpoint, rights: 0b110,
      maximumRights: 0b110)
    let allNetwork = (UInt64(1) << KernelEntitlement.networkClient.rawValue)
      | (UInt64(1) << KernelEntitlement.networkServer.rawValue)
      | (UInt64(1) << KernelEntitlement.networkLocal.rawValue)
      | (UInt64(1) << KernelEntitlement.networkVPN.rawValue)
    let allKernelEntitlements = allNetwork
      | (UInt64(1) << KernelEntitlement.dynamicTIR.rawValue)
      | (UInt64(1) << KernelEntitlement.hypervisor.rawValue)
      | (UInt64(1) << KernelEntitlement.realtimeScheduling.rawValue)
      | (UInt64(1) << KernelEntitlement.extendedMemoryLimit.rawValue)
    let best = bestOf(3) {
      var admitted = 0
      for _ in 0..<1_000_000 {
        if sandboxAccessPermitted(
          authoritySource: .handle, capability: capability,
          requiredFamily: .networkEndpoint, requiredRights: 0b010)
        {
          admitted += 1
        }
        if networkEndpointCreationPermitted(.vpn, signedMask: allNetwork, jobCeiling: allNetwork) {
          admitted += 1
        }
        if admitSecurityOperation(
          .attestationQuote, securityResourceAuthorized: true, caller: .securityService
        ) == .admitted
        {
          admitted += 1
        }
        if deadlineSchedulingPermitted(
          signedMask: allKernelEntitlements, jobCeiling: allKernelEntitlements)
        {
          admitted += 1
        }
        if virtualMachineCreationPermitted(
          signedMask: allKernelEntitlements, jobCeiling: allKernelEntitlements,
          hypervisorResourceAuthorized: false)
        {
          admitted += 1
        }
        if extendedMemoryFootprintLimitPermitted(
          signedMask: allKernelEntitlements, jobCeiling: allKernelEntitlements)
        {
          admitted += 1
        }
      }
      XCTAssertEqual(admitted, 6_000_000)
    }
    XCTAssertLessThan(best, 1_000_000_000, "fixed-cost security admissions at 1M operations")
  }

  func testUserCopyGateAtSyscallScale() {
    // The copy gate is on user-memory copy routines throughout the kernel.
    // Its validation, token handoff and busy-state transition are fixed-cost;
    // a million copy calls must not scan mappings or allocate.
    let busy = UnsafeMutablePointer<Bool>.allocate(capacity: 1)
    defer { busy.deallocate() }
    let gate = UserCopyGate(busyState: busy)
    let user = UInt64(0x1000)..<UInt64(0x1_0000)
    let kernel = UInt64(0x1_0000_0000)..<UInt64(0x1_0001_0000)
    let best = bestOf(3) {
      var copied = 0
      for i in 0..<1_000_000 {
        let bytes = UInt64((i & 0xff) + 1)
        let outcome = gate.copy(
          userRange: user, userAddress: 0x2000,
          kernelRange: kernel, kernelAddress: 0x1_0000_1000,
          byteCount: bytes,
          maskInterrupts: { true },
          openAccess: { false },
          copyBytes: { true },
          closeAccess: { _ in }, restoreInterrupts: { _ in })
        if outcome == .copied { copied += 1 }
      }
      XCTAssertEqual(copied, 1_000_000)
    }
    XCTAssertLessThan(best, 1_000_000_000, "fixed-cost user copy gate at 1M operations")
  }

  func testCanonicalEntitlementQueryAtScale() {
    // One canonical array with 100,000 sorted distinct names.
    let count = 100_000
    var json = "["
    for i in 0..<count {
      if i != 0 { json += "," }
      json += "\"tessera.example.e\(String(format: "%08x", i))\""
    }
    json += "]"
    let bytes = Array(json.utf8)
    let capacity = CanonicalEntitlementIndex.nameStorageCapacity(
      forCanonicalByteCount: bytes.count)
    var storage = [Range<Int>](repeating: 0..<0, count: capacity)

    // Probe names are plain UTF-8, prebuilt outside the measured loop.
    let probes: [[UInt8]] = (0..<20_000).map {
      Array("tessera.example.e\(String(format: "%08x", ($0 &* 331) % count))".utf8)
    }
    let best: UInt64 = bytes.withUnsafeBytes { raw in
      storage.withUnsafeMutableBufferPointer { store in
        guard let index = CanonicalEntitlementIndex(canonicalJSON: raw, nameStorage: store)
        else {
          XCTFail("canonical index rejected valid input")
          return UInt64.max
        }
        return bestOf(3) {
          var hits = 0
          for probe in probes {
            probe.withUnsafeBufferPointer { name in
              if index.contains(utf8Name: name) { hits += 1 }
            }
          }
          XCTAssertEqual(hits, probes.count)
        }
      }
    }
    XCTAssertLessThan(best, 1_000_000_000, "entitlement query at 100k names")
  }

  func testKernelEntitlementTranslationAtScale() {
    // A note with 20,000 names the kernel does not enforce around the ones
    // it does: translation is one pass, a fixed number of comparisons a name.
    let count = 20_000
    var json = "[\"tessera.driver\""
    for i in 0..<count { json += ",\"tessera.example.e\(String(format: "%08x", i))\"" }
    json += ",\"tessera.network.client\",\"tessera.thread.realtime\"]"
    let bytes = Array(json.utf8)
    let best: UInt64 = bytes.withUnsafeBytes { raw in
      bestOf(3) {
        guard
          case .granted(let granted) = kernelEntitlementTranslation(
            canonicalJSON: raw, profile: .driver)
        else {
          XCTFail("valid note refused")
          return
        }
        XCTAssertTrue(granted.contains(.driver))
        XCTAssertTrue(granted.contains(.networkClient))
        XCTAssertTrue(granted.contains(.realtimeScheduling))
        XCTAssertFalse(granted.contains(.hypervisor))
      }
    }
    XCTAssertLessThan(best, 1_000_000_000, "entitlement translation of a 20k-name note")
  }

  func testFilesystemVolumeKeyDerivationBoundaryAtScale() {
    // Volume-key derivation is fixed-cost kernel boundary work: one canonical
    // context write, one trusted backend invocation and one object mint. It
    // must not scan volumes or allocate proportionally to mounted history.
    guard let identity = FilesystemVolumeIdentity(
      partitionLow: 1, partitionHigh: 2, firstSector: 0, sectorCount: 4096, keyEpoch: 0)
    else {
      XCTFail("valid volume rejected")
      return
    }
    let parent = KernelKey(id: 1, kind: .hardwareRoot, reference: 7)!
    var storage = [UInt8](repeating: 0, count: filesystemVolumeKeyContextByteCount())
    let best = storage.withUnsafeMutableBytes { contextStorage in
      bestOf(3) {
        var minted = 0
        var operated = 0
        for index in 0..<20_000 {
          if let key = deriveFilesystemVolumeKey(
            parent: parent, identity: identity, objectID: UInt64(index + 1),
            contextStorage: contextStorage,
            derive: { reference, _ in reference == 7 ? 77 : nil })
          {
            minted += 1
            if key.operate(forMount: identity, { $0 }) == 77 { operated += 1 }
          }
        }
        XCTAssertEqual(minted, 20_000)
        XCTAssertEqual(operated, 20_000)
      }
    }
    XCTAssertLessThan(best, 1_000_000_000, "fixed-cost volume key derivation at 20k operations")
  }

  func testTpmQuoteValidationAtAttestationScale() {
    // Quote verification is fixed-cost per challenge: one small canonical
    // transcript digest, one fixed PCR digest and one bounded TPMS_ATTEST
    // parse. It must not grow with boot or attestation history.
    let measurements = BootMeasurements(
      bootSet: Measurement256(w0: 1, w1: 2, w2: 3, w3: 4),
      bootConfiguration: Measurement256(w0: 5, w1: 6, w2: 7, w3: 8),
      earlyProcesses: Measurement256(w0: 9, w1: 10, w2: 11, w3: 12),
      systemSnapshot: Measurement256(w0: 13, w1: 14, w2: 15, w3: 16),
      softRebootBootSet: Measurement256(w0: 17, w1: 18, w2: 19, w3: 20))
    let transcript = [UInt8](repeating: 0x61, count: 96)
    let fixture = makeTpmQuoteFixture(transcript: transcript, measurements: measurements)
    let best = bestOf(3) {
      var accepted = 0
      for _ in 0..<10_000 {
        if tpmQuoteAccepted(fixture.quote, transcript: transcript, measurements: measurements, signatureValid: { _, _ in true }) {
          accepted += 1
        }
      }
      XCTAssertEqual(accepted, 10_000)
    }
    XCTAssertLessThan(best, 1_000_000_000, "fixed-cost TPM quote validation at 10k attestations")
  }

  func testProtectedRecordTablesAtScale() throws {
    // A million loaded image instances and a million processes: naming,
    // marking, checking, unloading, installing and reading one record each
    // touch that record alone, however full the tables are.
    struct Pages: ProtectedRecordPages {
      let words: UnsafeMutablePointer<UInt64>
      func load(_ index: Int) -> UInt64 { words[index] }
      func maskInterrupts() {}
      func openAlias(forWord index: Int) -> Bool { true }
      func store(_ index: Int, _ value: UInt64) -> Bool {
        words[index] = value
        return true
      }
      func closeAlias() -> Bool { true }
      func unmaskInterrupts(_ state: Void) {}
    }
    let count = 1_000_000
    let links = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: count)
    let words = UnsafeMutablePointer<UInt64>.allocate(capacity: count * 8)
    words.initialize(repeating: 0, count: count * 8)
    defer {
      links.deallocate()
      words.deallocate()
    }
    let pages = Pages(words: words)
    var writer = GatedWriter()

    guard var images = ProtectedCodeSigningTable(links: links) else { return XCTFail("no table") }
    var references: [CodeSigningReference] = []
    references.reserveCapacity(count)
    for n in 0..<count {
      guard
        case .named(let reference) = images.name(
          source: .verifiedImage, identity: CodeSigningIdentity(UInt64(n) + 1, 0, 0, 0),
          canonicalByteCount: 0x4000, train: 26, writer: &writer, pages: pages)
      else { return XCTFail("image \(n) not named") }
      references.append(reference)
    }
    XCTAssertEqual(images.liveCount, count)
    let operations = 100_000
    var imageCost = UInt64.max
    for _ in 0..<3 {
      let start = DispatchTime.now().uptimeNanoseconds
      for step in 0..<operations {
        let n = (step &* 7919) % count
        let old = references[n]
        XCTAssertEqual(images.unload(old, writer: &writer, pages: pages), .written)
        guard
          case .named(let new) = images.name(
            source: .verifiedImage, identity: CodeSigningIdentity(UInt64(n) + 1, 0, 0, 0),
            canonicalByteCount: 0x4000, train: 26, writer: &writer, pages: pages)
        else { return XCTFail("image \(n) not named again") }
        XCTAssertEqual(images.markExecutable(new, writer: &writer, pages: pages), .written)
        XCTAssertTrue(
          images.permitsExecution(
            new, identity: CodeSigningIdentity(UInt64(n) + 1, 0, 0, 0), pages: pages))
        references[n] = new
      }
      imageCost = min(imageCost, DispatchTime.now().uptimeNanoseconds - start)
    }
    XCTAssertLessThan(imageCost, 1_000_000_000, "100k image reloads among 1M loaded images")

    words.initialize(repeating: 0, count: count * 8)
    guard var processes = ProtectedEntitlementTable(links: links) else { return XCTFail("no table") }
    var slots = [UInt32](repeating: 0, count: count)
    for n in 0..<count {
      guard
        case .installed(let slot) = processes.install(
          owner: UInt64(n) + 1, signed: KernelEntitlements(mask: 0x3ff), jobCeiling: 0x0ff,
          writer: &writer, pages: pages)
      else { return XCTFail("process \(n) not recorded") }
      slots[n] = slot
    }
    var nextOwner = UInt64(count) + 1
    var owners = [UInt64](repeating: 0, count: count)
    for n in 0..<count { owners[n] = UInt64(n) + 1 }
    var processCost = UInt64.max
    for _ in 0..<3 {
      let start = DispatchTime.now().uptimeNanoseconds
      for step in 0..<operations {
        let n = (step &* 7919) % count
        XCTAssertTrue(
          processes.granted(.networkClient, slot: slots[n], owner: owners[n], pages: pages))
        XCTAssertEqual(
          processes.narrow(
            slot: slots[n], owner: owners[n], jobCeiling: 0x00f, writer: &writer, pages: pages),
          .written)
        XCTAssertEqual(
          processes.remove(slot: slots[n], owner: owners[n], writer: &writer, pages: pages),
          .written)
        guard
          case .installed(let slot) = processes.install(
            owner: nextOwner, signed: KernelEntitlements(mask: 0x3ff), jobCeiling: 0x0ff,
            writer: &writer, pages: pages)
        else { return XCTFail("process not recorded again") }
        slots[n] = slot
        owners[n] = nextOwner
        nextOwner += 1
      }
      processCost = min(processCost, DispatchTime.now().uptimeNanoseconds - start)
    }
    XCTAssertLessThan(processCost, 1_000_000_000, "100k process turnovers among 1M processes")
  }

  func testResourceAuthorityChecksAtScale() throws {
    // Every privileged operation asks the protected directory. The check
    // reads one record; hundreds of thousands of them, spread over every kind of the
    // largest directory a 4 KiB page holds, stay far inside a second.
    struct Page: ProtectedRecordPages {
      let words: UnsafeMutablePointer<UInt64>
      func load(_ index: Int) -> UInt64 { words[index] }
      func maskInterrupts() {}
      func openAlias(forWord index: Int) -> Bool { true }
      func store(_ index: Int, _ value: UInt64) -> Bool {
        words[index] = value
        return true
      }
      func closeAlias() -> Bool { true }
      func unmaskInterrupts(_ state: Void) {}
    }
    let kinds: UInt32 = 127
    let layout = try XCTUnwrap(
      ResourceRightsDirectoryLayout(slotCount: Int(kinds), kindCount: kinds, maximumRights: 0xff))
    let directory = try XCTUnwrap(ProtectedResourceDirectory(layout: layout, pageWordCount: 512))
    let words = UnsafeMutablePointer<UInt64>.allocate(capacity: directory.wordCount)
    words.initialize(repeating: 0, count: directory.wordCount)
    defer { words.deallocate() }
    let page = Page(words: words)
    var writer = GatedWriter()
    for kind in 0..<kinds {
      XCTAssertEqual(
        directory.create(
          kind: kind, object: UInt64(kind) + 1000, rights: 0x0f, writer: &writer, pages: page),
        .written)
    }
    XCTAssertEqual(directory.seal(writer: &writer, pages: page), .written)
    var best = UInt64.max
    for _ in 0..<3 {
      var granted = 0
      let start = DispatchTime.now().uptimeNanoseconds
      for step in 0..<200_000 {
        let kind = UInt32(truncatingIfNeeded: step &* 7919) % kinds
        if directory.permits(
          kind: kind, object: UInt64(kind) + 1000, handleRights: 0x03, required: 0x01, pages: page)
        {
          granted += 1
        }
        if directory.permits(
          kind: kind, object: UInt64(kind) + 1000, handleRights: 0x1f, required: 0x10, pages: page)
        {
          granted -= 1_000_000
        }
      }
      best = min(best, DispatchTime.now().uptimeNanoseconds - start)
      XCTAssertEqual(granted, 200_000)
    }
    XCTAssertLessThan(best, 1_000_000_000, "400k resource authority checks")
  }

  func testCapabilityCheckedKeyOperationsAtKeyringScale() {
    // A key reference resolves through one generation-checked slot, never by
    // scanning live keys. Populate nearly 4,096 keys, then repeatedly use the
    // last one through the full rights-admission and HMAC path.
    let capacity = 4095
    let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: capacity + 1)
    defer { storage.deallocate() }
    guard var keyring = KernelKeyring(storage: storage) else {
      return XCTFail("scale keyring rejected")
    }
    var reference: UInt64 = 0
    for index in 0..<capacity {
      var material = [UInt8](repeating: 0, count: 32)
      material[0] = UInt8(truncatingIfNeeded: index)
      reference = material.withUnsafeMutableBytes {
        keyring.install(material: $0, as: .authentication)
      } ?? 0
      XCTAssertNotEqual(reference, 0)
    }
    let capability = KernelKeyObjectCapability(
      reference: reference, rights: KernelKeyRights.authenticate)
    XCTAssertEqual(
      kernelKeyUseAdmission(keyring: keyring, capability: capability, use: .authenticate),
      .admitted)

    let message = [UInt8](repeating: 3, count: 64)
    var tag = [UInt8](repeating: 0, count: 32)
    let best = bestOf(3) {
      for _ in 0..<10_000 {
        let done = message.withUnsafeBytes { message in
          tag.withUnsafeMutableBytes {
            keyring.authenticate(message, with: capability, into: $0)
          }
        }
        XCTAssertTrue(done)
      }
    }
    XCTAssertLessThan(best, 1_000_000_000, "10k capability-checked key operations at 4095 keys")
  }
}
