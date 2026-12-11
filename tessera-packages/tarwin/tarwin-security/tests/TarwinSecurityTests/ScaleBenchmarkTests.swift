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

private func userKeyRotationOutcome(
  keyring: inout KernelKeyring,
  target: KernelKeyObjectCapability,
  record: [UInt8],
  currentCredential: [UInt8],
  newCredential: [UInt8],
  output: inout [UInt8],
  random: (UnsafeMutableRawBufferPointer) -> Bool
) -> SecurityServiceUserKeyOutcome {
  record.withUnsafeBytes { record in
    currentCredential.withUnsafeBytes { current in
      newCredential.withUnsafeBytes { new in
        output.withUnsafeMutableBytes { output in
          performSecurityServiceUserKeyOperation(
            keyring: &keyring,
            operation: .changeCredential(
              target: target,
              manageAuthorized: true,
              record: record,
              currentCredential: current,
              newCredential: new,
              newIterations: 1_000,
              into: output),
            securityResourceAuthorized: true,
            caller: .securityService,
            random: random)
        }
      }
    }
  }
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
    // One validation is fixed work over fixed-size evidence, so its cost
    // cannot depend on how many validations ran before it: the per-operation
    // cost of the last thousand of a long run must match the first thousand.
    // An absolute nanosecond ceiling would measure only this machine, not the
    // operation's scaling behavior.
    func measure(_ iterations: Int, skipping warmup: Int) -> UInt64 {
      var accepted = 0
      var start = DispatchTime.now().uptimeNanoseconds
      var elapsed = UInt64(0)
      for iteration in 0..<(warmup + iterations) {
        if iteration == warmup { start = DispatchTime.now().uptimeNanoseconds }
        if tpmQuoteAccepted(fixture.quote, transcript: transcript, measurements: measurements, signatureValid: { _, _ in true }) {
          accepted += 1
        }
      }
      elapsed = DispatchTime.now().uptimeNanoseconds - start
      XCTAssertEqual(accepted, warmup + iterations)
      return elapsed
    }
    _ = bestOf(3) {
      let early = measure(1_000, skipping: 0)
      let late = measure(1_000, skipping: 9_000)
      XCTAssertLessThan(late, early * 2 + early / 2)
    }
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
    // Backing holds one slot more than the usable capacity exercised: slot
    // zero is permanently sacrificial for speculation safety (section 25.8),
    // so a table of `count` live records needs `count + 1` backing slots.
    let count = 1_000_000
    let links = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: count + 1)
    let words = UnsafeMutablePointer<UInt64>.allocate(capacity: (count + 1) * 8)
    words.initialize(repeating: 0, count: (count + 1) * 8)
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

    words.initialize(repeating: 0, count: (count + 1) * 8)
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
    // One backing record is permanently sacrificial for speculation safety,
    // so the largest directory of 64-bit-word page 512 is 126 kinds:
    // 1 + (126 + 1) * 4 = 509 words, while 127 kinds needs 513.
    let kinds: UInt32 = 126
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
    // scanning live keys. Measure the complete rights-admission and HMAC path
    // at two populations so the fixed cryptographic payload does not hide the
    // scaling property behind a machine-dependent absolute bound.
    func measure(liveKeys: Int) -> UInt64 {
      let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: liveKeys + 1)
      defer { storage.deallocate() }
      guard var keyring = KernelKeyring(storage: storage) else {
        XCTFail("scale keyring rejected")
        return UInt64.max
      }
      var reference: UInt64 = 0
      for index in 0..<liveKeys {
        var material = [UInt8](repeating: 0, count: 32)
        material[0] = UInt8(truncatingIfNeeded: index)
        material[1] = UInt8(truncatingIfNeeded: index >> 8)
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
      return bestOf(3) {
        for _ in 0..<500 {
          let done = message.withUnsafeBytes { message in
            tag.withUnsafeMutableBytes {
              keyring.authenticate(message, with: capability, into: $0)
            }
          }
          XCTAssertTrue(done)
        }
      }
    }

    let small = measure(liveKeys: 16)
    let large = measure(liveKeys: 4095)
    print("capability-checked HMAC x500: \(small) ns at 16 keys, \(large) ns at 4095 keys")
    XCTAssertLessThan(large, small * 3 + 5_000_000)
  }

  func testCapabilityCheckedAuthenticationVerificationAtKeyringScale() {
    // Verification uses the same generation-checked reference and fixed-shape
    // authentication key path as generation. Recomputing the 64-byte test HMAC
    // is fixed work; it must never scan unrelated live keys.
    func measure(liveKeys: Int) -> UInt64 {
      let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: liveKeys + 1)
      defer { storage.deallocate() }
      guard var keyring = KernelKeyring(storage: storage) else {
        XCTFail("scale keyring rejected")
        return UInt64.max
      }
      var reference: UInt64 = 0
      for index in 0..<liveKeys {
        var material = [UInt8](repeating: 0, count: 32)
        material[0] = UInt8(truncatingIfNeeded: index)
        material[1] = UInt8(truncatingIfNeeded: index >> 8)
        reference = material.withUnsafeMutableBytes {
          keyring.install(material: $0, as: .authentication)
        } ?? 0
        XCTAssertNotEqual(reference, 0)
      }
      let capability = KernelKeyObjectCapability(
        reference: reference, rights: KernelKeyRights.authenticate)
      let message = [UInt8](repeating: 3, count: 64)
      var tag = [UInt8](repeating: 0, count: 32)
      let tagged = message.withUnsafeBytes { message in
        tag.withUnsafeMutableBytes {
          keyring.authenticate(message, with: capability, into: $0)
        }
      }
      XCTAssertTrue(tagged)
      var verdict = [UInt8(0)]
      return bestOf(3) {
        for _ in 0..<500 {
          let done = message.withUnsafeBytes { message in
            tag.withUnsafeBytes { tag in
              verdict.withUnsafeMutableBytes {
                keyring.verifyAuthentication(message, tag: tag, with: capability, into: $0)
              }
            }
          }
          XCTAssertTrue(done && verdict == [1])
        }
      }
    }

    let small = measure(liveKeys: 16)
    let large = measure(liveKeys: 4095)
    print("capability-checked HMAC verification x500: \(small) ns at 16 keys, \(large) ns at 4095 keys")
    XCTAssertLessThan(large, small * 3 + 5_000_000)
  }

  func testUserKeyServiceUnlockCostDoesNotGrowWithKeyringOccupancy() {
    // Per-user credential unlock must resolve its target and temporary
    // wrapping custody through generation-checked slots. It may cost the
    // password-stretching work fixed by the record, but never a scan whose
    // cost follows the number of unrelated enrolled keys in the ring.
    func measure(occupiedKeys: Int) -> UInt64 {
      let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(
        capacity: occupiedKeys + 3)
      defer { storage.deallocate() }
      guard var keyring = KernelKeyring(storage: storage) else {
        XCTFail("scale keyring rejected")
        return UInt64.max
      }
      for index in 0..<(occupiedKeys - 1) {
        var material = [UInt8](repeating: 0, count: 32)
        material[0] = UInt8(truncatingIfNeeded: index)
        material[1] = UInt8(truncatingIfNeeded: index >> 8)
        XCTAssertNotNil(
          material.withUnsafeMutableBytes {
            keyring.install(material: $0, as: .authentication)
          })
      }

      var randomByte: UInt8 = 0
      func fill(_ bytes: UnsafeMutableRawBufferPointer) -> Bool {
        for index in 0..<bytes.count {
          randomByte &+= 1
          bytes[index] = randomByte
        }
        return true
      }
      let credential: [UInt8] = [5, 4, 3, 2, 1]
      var record = [UInt8](
        repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
      let outcome = credential.withUnsafeBytes { credential in
        record.withUnsafeMutableBytes { output in
          performSecurityServiceUserKeyOperation(
            keyring: &keyring,
            operation: .enrollGenerated(
              keyClass: .authentication,
              credential: credential,
              iterations: 1000,
              into: output),
            securityResourceAuthorized: true,
            caller: .securityService,
            random: fill)
        }
      }
      guard case .enrolled(let reference) = outcome else {
        XCTFail("scale enrollment failed: \(outcome)")
        return UInt64.max
      }
      XCTAssertTrue(keyring.lock(reference))
      let capability = KernelKeyObjectCapability(
        reference: reference, rights: KernelKeyRights.authenticate)

      return credential.withUnsafeBytes { credential in
        record.withUnsafeBytes { record in
          bestOf(2) {
            for _ in 0..<5 {
              XCTAssertTrue(keyring.lock(reference) || !keyring.usable(reference))
              let result = performSecurityServiceUserKeyOperation(
                keyring: &keyring,
                operation: .unlock(
                  target: capability,
                  manageAuthorized: true,
                  record: record,
                  credential: credential),
                securityResourceAuthorized: true,
                caller: .securityService,
                random: fill)
              XCTAssertEqual(result, .unlocked)
            }
          }
        }
      }
    }

    let small = measure(occupiedKeys: 16)
    let large = measure(occupiedKeys: 1024)
    print("user-key unlock x5: \(small) ns at 16 keys, \(large) ns at 1024 keys")
    XCTAssertLessThan(large, small * 3 + 10_000_000)
  }

  func testUserKeyCredentialRotationCostDoesNotGrowWithKeyringOccupancy() {
    // Rotation pays the record's fixed password-stretching cost twice and
    // the fixed AES rewrap once. Target and temporary custody lookups are
    // generation-checked slot accesses, so unrelated enrolled keys cannot
    // make credential change slower.
    func measure(occupiedKeys: Int) -> UInt64 {
      let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(
        capacity: occupiedKeys + 3)
      defer { storage.deallocate() }
      guard var keyring = KernelKeyring(storage: storage) else {
        XCTFail("scale keyring rejected")
        return UInt64.max
      }
      var setupFailures = 0
      for index in 0..<(occupiedKeys - 1) {
        var material = [UInt8](repeating: 0, count: 32)
        material[0] = UInt8(truncatingIfNeeded: index)
        material[1] = UInt8(truncatingIfNeeded: index >> 8)
        let installed = material.withUnsafeMutableBytes {
          keyring.install(material: $0, as: .authentication)
        }
        if installed == nil { setupFailures += 1 }
      }
      XCTAssertEqual(setupFailures, 0)

      var randomByte: UInt8 = 0
      func fill(_ bytes: UnsafeMutableRawBufferPointer) -> Bool {
        for index in 0..<bytes.count {
          randomByte &+= 1
          bytes[index] = randomByte
        }
        return true
      }
      var currentCredential: [UInt8] = [5, 4, 3, 2, 1]
      var nextCredential: [UInt8] = [9, 7, 5, 3, 1]
      var record = [UInt8](
        repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
      let enrolled = currentCredential.withUnsafeBytes { credential in
        record.withUnsafeMutableBytes { output in
          performSecurityServiceUserKeyOperation(
            keyring: &keyring,
            operation: .enrollGenerated(
              keyClass: .authentication,
              credential: credential,
              iterations: 1_000,
              into: output),
            securityResourceAuthorized: true,
            caller: .securityService,
            random: fill)
        }
      }
      guard case .enrolled(let reference) = enrolled else {
        XCTFail("scale enrollment failed: \(enrolled)")
        return UInt64.max
      }
      XCTAssertTrue(keyring.lock(reference))
      let capability = KernelKeyObjectCapability(reference: reference, rights: 0)
      var replacement = [UInt8](repeating: 0, count: record.count)

      var rotationFailures = 0
      let best = bestOf(2) {
        for _ in 0..<3 {
          let rotated = userKeyRotationOutcome(
            keyring: &keyring,
            target: capability,
            record: record,
            currentCredential: currentCredential,
            newCredential: nextCredential,
            output: &replacement,
            random: fill)
          if rotated != .changedCredential { rotationFailures += 1 }
          record = replacement
          swap(&currentCredential, &nextCredential)
        }
      }
      XCTAssertEqual(rotationFailures, 0)
      return best
    }

    let small = measure(occupiedKeys: 16)
    let large = measure(occupiedKeys: 1024)
    print("user-key credential rotation x3: \(small) ns at 16 keys, \(large) ns at 1024 keys")
    XCTAssertLessThan(large, small * 3 + 10_000_000)
  }

  func testOneShotUserKeyUseCostDoesNotGrowWithKeyringOccupancy() {
    // The one-shot credential operation resolves fixed slots for the target
    // and temporary wrapping key, runs one fixed cryptographic operation and
    // relocks the same slot. It may cost the record's password-stretching
    // work, but never a scan of unrelated keyring occupants or prior use.
    func measure(occupiedKeys: Int) -> UInt64 {
      let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(
        capacity: occupiedKeys + 3)
      defer { storage.deallocate() }
      guard var keyring = KernelKeyring(storage: storage) else {
        XCTFail("scale keyring rejected")
        return UInt64.max
      }
      for index in 0..<(occupiedKeys - 1) {
        var material = [UInt8](repeating: 0, count: 32)
        material[0] = UInt8(truncatingIfNeeded: index)
        material[1] = UInt8(truncatingIfNeeded: index >> 8)
        XCTAssertNotNil(
          material.withUnsafeMutableBytes {
            keyring.install(material: $0, as: .authentication)
          })
      }

      var randomByte: UInt8 = 0
      func fill(_ bytes: UnsafeMutableRawBufferPointer) -> Bool {
        for index in 0..<bytes.count {
          randomByte &+= 1
          bytes[index] = randomByte
        }
        return true
      }
      let credential: [UInt8] = [5, 4, 3, 2, 1]
      let message: [UInt8] = [9, 8, 7, 6]
      var record = [UInt8](
        repeating: 0, count: userKeyEnrollmentByteCount(.authentication))
      let outcome = credential.withUnsafeBytes { credential in
        record.withUnsafeMutableBytes { output in
          performSecurityServiceUserKeyOperation(
            keyring: &keyring,
            operation: .enrollGenerated(
              keyClass: .authentication,
              credential: credential,
              iterations: 1000,
              into: output),
            securityResourceAuthorized: true,
            caller: .securityService,
            random: fill)
        }
      }
      guard case .enrolled(let reference) = outcome else {
        XCTFail("scale enrollment failed: \(outcome)")
        return UInt64.max
      }
      XCTAssertTrue(keyring.lock(reference))

      return credential.withUnsafeBytes { credential in
        record.withUnsafeBytes { record in
          message.withUnsafeBytes { message in
            bestOf(2) {
              for _ in 0..<5 {
                var tag = [UInt8](repeating: 0, count: 32)
                let failure = tag.withUnsafeMutableBytes { tag in
                  let operation = SecurityServiceKeyOperationRequest(
                    operation: .authenticate,
                    key: KernelKeyObjectCapability(
                      reference: reference, rights: KernelKeyRights.authenticate),
                    input: message,
                    context: UnsafeRawBufferPointer(start: nil, count: 0),
                    output: tag)
                  return performSecurityServiceUserKeyUseOperation(
                    keyring: &keyring,
                    request: SecurityServiceUserKeyUseRequest(
                      operation: operation,
                      manageAuthorized: true,
                      record: record,
                      credential: credential),
                    securityResourceAuthorized: true,
                    caller: .securityService,
                    random: fill)
                }
                XCTAssertNil(failure)
                XCTAssertFalse(keyring.usable(reference))
              }
            }
          }
        }
      }
    }

    let small = measure(occupiedKeys: 16)
    let large = measure(occupiedKeys: 1024)
    print("one-shot user-key HMAC x5: \(small) ns at 16 keys, \(large) ns at 1024 keys")
    XCTAssertLessThan(large, small * 3 + 10_000_000)
  }

  func testVolumeStorageCryptCostDoesNotGrowWithVolumeGeometry() {
    // Volume use resolves a generation-checked reference and evaluates only
    // fixed-width comparisons before one fixed-size data-unit cipher. In
    // particular it never scans a volume's sectors or mounts, so the same
    // operation at a near-maximum geometry must cost the same as on a small
    // volume apart from ordinary shared-machine noise.
    func measure(sectorCount: UInt64, sector: UInt64) -> UInt64 {
      guard let identity = FilesystemVolumeIdentity(
        partitionLow: 31, partitionHigh: 7,
        firstSector: 0, sectorCount: sectorCount, keyEpoch: 1)
      else {
        XCTFail("scale volume identity rejected")
        return UInt64.max
      }
      let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(capacity: 3)
      defer { storage.deallocate() }
      guard var keyring = KernelKeyring(storage: storage) else {
        XCTFail("scale keyring rejected")
        return UInt64.max
      }
      var pair = [UInt8](repeating: 0, count: 64)
      for index in 0..<32 {
        pair[index] = UInt8(truncatingIfNeeded: index &* 11 &+ 1)
        pair[32 + index] = UInt8(truncatingIfNeeded: 255 &- index &* 5)
      }
      guard let reference = pair.withUnsafeMutableBytes({
        keyring.install(material: $0, as: .storagePair)
      }), let object = KernelKey(id: 92, kind: .filesystem, reference: reference)
      else {
        XCTFail("scale volume key rejected")
        return UInt64.max
      }
      let volumeKey = FilesystemVolumeKey(object: object, identity: identity)
      let capability = KernelKeyObjectCapability(
        reference: reference, rights: KernelKeyRights.storage)
      let input = [UInt8](repeating: 0x5a, count: filesystemVolumeDataUnitBytes)
      var output = [UInt8](repeating: 0, count: filesystemVolumeDataUnitBytes)
      return input.withUnsafeBytes { inputBytes in
        output.withUnsafeMutableBytes { outputBytes in
          bestOf(2) {
            for _ in 0..<5 {
              XCTAssertTrue(
                volumeKey.storageCrypt(
                  keyring: keyring, input: inputBytes, capability: capability,
                  mountIdentity: identity, partitionRelativeSector: sector,
                  into: outputBytes, decrypt: false))
            }
          }
        }
      }
    }

    let small = measure(sectorCount: 16, sector: 15)
    let large = measure(sectorCount: UInt64.max, sector: UInt64.max - 1)
    print("volume XTS x5: \(small) ns on 16 sectors, \(large) ns at maximum geometry")
    XCTAssertLessThan(large, small * 3 + 5_000_000)
  }

  func testMeasurementBoundSealingCostDoesNotGrowWithKeyringOccupancy() {
    // Measurement-bound sealing derives one fixed digest and runs one
    // fixed-shape seal through a generation-checked slot. It may never scan
    // the unrelated keys of the ring, so the same operation in a nearly full
    // keyring must cost what it costs in a small one apart from ordinary
    // shared-machine noise.
    func measure(occupiedKeys: Int) -> UInt64 {
      let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(
        capacity: occupiedKeys + 3)
      defer { storage.deallocate() }
      guard var keyring = KernelKeyring(storage: storage) else {
        XCTFail("scale keyring rejected")
        return UInt64.max
      }
      for index in 0..<(occupiedKeys - 1) {
        var material = [UInt8](repeating: 0, count: 32)
        material[0] = UInt8(truncatingIfNeeded: index)
        material[1] = UInt8(truncatingIfNeeded: index >> 8)
        XCTAssertNotNil(
          material.withUnsafeMutableBytes {
            keyring.install(material: $0, as: .authentication)
          })
      }
      var sealingMaterial = [UInt8](repeating: 0x3d, count: 32)
      guard let key = sealingMaterial.withUnsafeMutableBytes({
        keyring.install(material: $0, as: .sealing)
      }) else {
        XCTFail("scale sealing key rejected")
        return UInt64.max
      }
      let measurements = BootMeasurements(
        bootSet: Measurement256(w0: 1, w1: 2, w2: 3, w3: 4),
        bootConfiguration: Measurement256(w0: 5, w1: 6, w2: 7, w3: 8),
        earlyProcesses: Measurement256(w0: 9, w1: 10, w2: 11, w3: 12),
        systemSnapshot: Measurement256(w0: 13, w1: 14, w2: 15, w3: 16),
        softRebootBootSet: Measurement256(w0: 0, w1: 0, w2: 0, w3: 0))
      let plaintext = [UInt8](repeating: 0x5a, count: 96)
      let nonce = [UInt8](41...56)
      guard let total = sealedStorageByteCount(
        payloadBytes: plaintext.count, contextBytes: bootMeasurementSealingContextBytes)
      else {
        XCTFail("scale byte count rejected")
        return UInt64.max
      }
      var output = [UInt8](repeating: 0, count: total)
      return plaintext.withUnsafeBytes { plaintextBytes in
        nonce.withUnsafeBytes { nonceBytes in
          output.withUnsafeMutableBytes { outputBytes in
            bestOf(2) {
              for _ in 0..<5 {
                XCTAssertTrue(
                  sealStorageBoundToBootMeasurements(
                    keyring: keyring, key: key, measurements: measurements,
                    plaintext: plaintextBytes, nonce: nonceBytes, into: outputBytes))
              }
            }
          }
        }
      }
    }

    let small = measure(occupiedKeys: 16)
    let large = measure(occupiedKeys: 1024)
    print("measurement-bound seal x5: \(small) ns at 16 keys, \(large) ns at 1024 keys")
    XCTAssertLessThan(large, small * 3 + 5_000_000)
  }

  func testMeasuredSealedStorageServiceCostDoesNotGrowWithKeyringOccupancy() {
    // The service plane adds fixed-shape validation and one indexed
    // capability admission to the same canonical seal. It must not scan the
    // unrelated keys of the ring or prior operation history.
    func measure(occupiedKeys: Int) -> UInt64 {
      let storage = UnsafeMutableBufferPointer<KeyringSlot>.allocate(
        capacity: occupiedKeys + 3)
      defer { storage.deallocate() }
      guard var keyring = KernelKeyring(storage: storage) else {
        XCTFail("scale keyring rejected")
        return UInt64.max
      }
      for index in 0..<(occupiedKeys - 1) {
        var material = [UInt8](repeating: 0, count: 32)
        material[0] = UInt8(truncatingIfNeeded: index)
        material[1] = UInt8(truncatingIfNeeded: index >> 8)
        XCTAssertNotNil(
          material.withUnsafeMutableBytes {
            keyring.install(material: $0, as: .authentication)
          })
      }
      var sealingMaterial = [UInt8](repeating: 0x4d, count: 32)
      guard let reference = sealingMaterial.withUnsafeMutableBytes({
        keyring.install(material: $0, as: .sealing)
      }) else {
        XCTFail("scale sealing key rejected")
        return UInt64.max
      }
      let capability = KernelKeyObjectCapability(
        reference: reference, rights: KernelKeyRights.seal)
      let measurements = BootMeasurements(
        bootSet: Measurement256(w0: 1, w1: 2, w2: 3, w3: 4),
        bootConfiguration: Measurement256(w0: 5, w1: 6, w2: 7, w3: 8),
        earlyProcesses: Measurement256(w0: 9, w1: 10, w2: 11, w3: 12),
        systemSnapshot: Measurement256(w0: 13, w1: 14, w2: 15, w3: 16),
        softRebootBootSet: Measurement256(w0: 0, w1: 0, w2: 0, w3: 0))
      let plaintext = [UInt8](repeating: 0x5a, count: 96)
      guard let total = sealedStorageByteCount(
        payloadBytes: plaintext.count, contextBytes: bootMeasurementSealingContextBytes)
      else {
        XCTFail("scale byte count rejected")
        return UInt64.max
      }
      var output = [UInt8](repeating: 0, count: total)
      var nextRandom: UInt8 = 0
      let random: (UnsafeMutableRawBufferPointer) -> Bool = { bytes in
        for index in 0..<bytes.count {
          nextRandom &+= 1
          bytes[index] = nextRandom
        }
        return true
      }
      return plaintext.withUnsafeBytes { plaintextBytes in
        output.withUnsafeMutableBytes { outputBytes in
          bestOf(2) {
            for _ in 0..<5 {
              XCTAssertNil(
                performSecurityServiceMeasuredSealedStorageOperation(
                  keyring: keyring,
                  request: SecurityServiceMeasuredSealedStorageRequest(
                    operation: .seal, key: capability,
                    input: plaintextBytes, output: outputBytes),
                  measurements: measurements,
                  securityResourceAuthorized: true,
                  caller: .securityService,
                  random: random))
            }
          }
        }
      }
    }

    let small = measure(occupiedKeys: 16)
    let large = measure(occupiedKeys: 1024)
    print("measured sealed-service seal x5: \(small) ns at 16 keys, \(large) ns at 1024 keys")
    XCTAssertLessThan(large, small * 3 + 5_000_000)
  }

}
