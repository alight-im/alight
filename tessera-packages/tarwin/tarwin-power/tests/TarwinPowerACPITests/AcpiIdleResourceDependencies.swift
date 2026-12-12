import TarwinFirmware
import TarwinPowerACPI
import XCTest

// `_RDI` fixtures use the small AML builders of the wake and power-control
// tests. The hierarchy is real namespace structure rather than a table of
// expected node indexes: the decoder must find the singular top-level
// ACPI0010 container, prove processor descent and resolve power-resource
// references after the whole table has loaded.

private struct DecodedIdleResourceDependencies {
  var tables: AcpiIdleResourceDependencyTables
  var dependencies: [AcpiIdleResourceDependency]
  var references: [AcpiIdleResourcePowerReference]
}

private func decodeIdleResourceDependencies(
  _ acpi: inout Firmware, uids: [UInt64], dependencyCapacity: Int = 32,
  referenceCapacity: Int = 64
) -> Result<DecodedIdleResourceDependencies, AcpiIdleResourceDependencyFailure> {
  let dependencies = UnsafeMutableBufferPointer<AcpiIdleResourceDependency>.allocate(
    capacity: dependencyCapacity)
  let references = UnsafeMutableBufferPointer<AcpiIdleResourcePowerReference>.allocate(
    capacity: referenceCapacity)
  defer {
    dependencies.deallocate()
    references.deallocate()
  }
  return acpiIdleResourceDependencies(
    &acpi, processorUIDs: uids, dependencies: dependencies, powerResources: references
  ).map {
    DecodedIdleResourceDependencies(
      tables: $0,
      dependencies: Array(dependencies[0..<$0.dependencyCount]),
      references: Array(references[0..<$0.referenceCount]))
  }
}

private func rdiProcessorContainer(_ name: String, _ body: [UInt8]) -> [UInt8] {
  wakeDevice(name, wakeName("_HID", wakeString("ACPI0010")) + body)
}

private func rdiProcessor(_ name: String, uid: UInt32) -> [UInt8] {
  wakeDevice(
    name,
    wakeName("_HID", wakeString("ACPI0007")) + wakeName("_UID", wakeInteger(uid)))
}

private func rdiLpiEntry(enabled: UInt32 = 1, method: UInt32) -> [UInt8] {
  wakePackage([
    wakeInteger(100), wakeInteger(20), wakeInteger(enabled), wakeInteger(0),
    wakeInteger(0), wakeInteger(0), wakeInteger(method),
  ])
}

private func rdiLpi(stateCount: Int, disabledStates: Set<Int> = []) -> [UInt8] {
  precondition(stateCount > 0 && stateCount <= 200)
  let entries = (0..<stateCount).map {
    rdiLpiEntry(enabled: disabledStates.contains($0) ? 0 : 1, method: UInt32($0 + 1))
  }
  return wakeName(
    "_LPI",
    wakePackage([wakeInteger(0), wakeInteger(1), wakeInteger(UInt32(stateCount))] + entries))
}

private func rdiObject(
  rows: [[[UInt8]]], revision: UInt32 = 0, asMethod: Bool = false
) -> [UInt8] {
  let value = wakePackage(
    [wakeInteger(revision)] + rows.map { row in wakePackage(row) })
  return asMethod ? wakeMethod0("_RDI", returning: value) : wakeName("_RDI", value)
}

private func rdiControlledPowerResource(_ name: String) -> [UInt8] {
  amlPowerResource(
    name,
    body: amlMethod("_ON_", arguments: 0, body: [])
      + amlMethod("_OFF", arguments: 0, body: [])
      + amlReturningMethod("_STA", arguments: 0, returning: wakeInteger(1)))
}

private func rdiPowerResources() -> [UInt8] {
  rdiControlledPowerResource("PWR0") + amlPowerResource("PWR1", body: [])
}

private func rdiValidRootBody(asMethod: Bool = false) -> [UInt8] {
  let power0 = wakeRootReference(["_SB_", "PWR0"])
  let power1 = wakeRootReference(["_SB_", "PWR1"])
  // Most firmware writes these as ordinary relative NameStrings (`PWR0`),
  // while absolute multisegment paths are equally legal object references.
  let relativePower0 = Array("PWR0".utf8)
  return rdiLpi(stateCount: 3, disabledStates: [1])
    + rdiObject(
      rows: [[], [relativePower0], [power0, power0, power1]], asMethod: asMethod)
}

private func rdiHierarchy(rootBody: [UInt8]) -> [UInt8] {
  rdiProcessorContainer(
    "SYM0",
    rootBody
      + rdiProcessorContainer(
        "CLU0", rdiProcessor("CP00", uid: 0) + rdiProcessor("CP01", uid: 1)))
}

private func rdiFixture(rootBody: [UInt8], extraObjects: [UInt8] = []) -> [UInt8] {
  wakeDefinitionBlock(rdiPowerResources() + extraObjects + rdiHierarchy(rootBody: rootBody))
}

final class AcpiIdleResourceDependencyTests: XCTestCase {
  func testRootDependenciesDecodeExactRowsReferencesAndControlKinds() throws {
    var acpi = loaded(rdiFixture(rootBody: rdiValidRootBody()))
    let decoded = try decodeIdleResourceDependencies(&acpi, uids: [0, 1]).get()

    XCTAssertEqual(decoded.tables.dependencyCount, 3)
    XCTAssertEqual(decoded.tables.referenceCount, 4)
    XCTAssertEqual(
      String(decoding: acpi.path(of: try XCTUnwrap(decoded.tables.rootContainer)) ?? [], as: UTF8.self),
      "\\_SB_.SYM0")
    XCTAssertEqual(decoded.dependencies.map(\.systemStateIndex), [0, 1, 2])
    XCTAssertEqual(decoded.dependencies.map(\.powerResourceStart), [0, 0, 1])
    XCTAssertEqual(decoded.dependencies.map(\.powerResourceCount), [0, 1, 3])
    XCTAssertEqual(
      decoded.references.map(\.control), [.traditional, .traditional, .traditional, .passive])
    XCTAssertEqual(
      decoded.references.map { String(decoding: acpi.path(of: $0.node) ?? [], as: UTF8.self) },
      ["\\_SB_.PWR0", "\\_SB_.PWR0", "\\_SB_.PWR0", "\\_SB_.PWR1"])
    // An empty dependency package is exact evidence and a repeated reference
    // remains in firmware order rather than being coalesced.
    XCTAssertEqual(decoded.dependencies[0].powerResourceCount, 0)
  }

  func testRootRdiMayBeAMethodAndDisabledLpiStatesStillCount() throws {
    var acpi = loaded(rdiFixture(rootBody: rdiValidRootBody(asMethod: true)))
    let decoded = try decodeIdleResourceDependencies(&acpi, uids: [0, 1]).get()
    // The second `_LPI` state is disabled in the fixture, yet still occupies
    // package position one and therefore still has an `_RDI` row.
    XCTAssertEqual(decoded.dependencies.count, 3)
    XCTAssertEqual(decoded.dependencies[1].powerResourceCount, 1)
  }

  func testObjectsOutsideTheSingularRootAreIgnoredWithoutEvaluation() throws {
    let malformedNested = wakeName("_RDI", wakeInteger(0xbad))
    let nested = rdiProcessorContainer(
      "CLU0",
      malformedNested + rdiProcessor("CP00", uid: 0) + rdiProcessor("CP01", uid: 1))
    let ordinaryDevice = wakeDevice("DVR0", malformedNested)
    var acpi = loaded(
      wakeDefinitionBlock(
        rdiPowerResources() + ordinaryDevice
          + rdiProcessorContainer("SYM0", rdiLpi(stateCount: 1) + nested)))
    let decoded = try decodeIdleResourceDependencies(&acpi, uids: [0, 1]).get()
    XCTAssertNil(decoded.tables.rootContainer)
    XCTAssertEqual(decoded.tables.dependencyCount, 0)
    XCTAssertEqual(decoded.tables.referenceCount, 0)
  }

  func testMalformedRootPackagesRefuseTheWholeRead() throws {
    let power0 = wakeRootReference(["_SB_", "PWR0"])
    let device = wakeRootReference(["_SB_", "DVR0"])
    let missing = wakeRootReference(["_SB_", "MISS"])
    let validLpi = rdiLpi(stateCount: 2)
    let malformedCases: [[UInt8]] = [
      wakeName("_RDI", wakeInteger(1)),
      rdiObject(rows: [[], []], revision: 1),
      rdiObject(rows: [[]]),
      rdiObject(rows: [[], [], []]),
      rdiObject(rows: [[wakeInteger(0)], []]),
      rdiObject(rows: [[device], []]),
      rdiObject(rows: [[missing], []]),
    ]
    for object in malformedCases {
      var acpi = loaded(
        rdiFixture(
          rootBody: validLpi + object,
          extraObjects: wakeDevice("DVR0", [])))
      XCTAssertEqual(
        decodeIdleResourceDependencies(&acpi, uids: [0, 1]).failure,
        .malformedDependencies)
    }
    // A resource with only part of the traditional `_ON`/`_OFF`/`_STA`
    // surface is neither passive nor completely OSPM-controlled.
    let partial = amlPowerResource(
      "PWR2", body: amlMethod("_ON_", arguments: 0, body: []))
    var partialTable = loaded(
      rdiFixture(
        rootBody: validLpi + rdiObject(rows: [[wakeRootReference(["_SB_", "PWR2"])], []]),
        extraObjects: partial))
    XCTAssertEqual(
      decodeIdleResourceDependencies(&partialTable, uids: [0, 1]).failure,
      .malformedDependencies)
    // A root with no `_LPI` has no state indexing for `_RDI` to correspond
    // to, and a malformed `_LPI` cannot supply one.
    var noLpi = loaded(rdiFixture(rootBody: rdiObject(rows: [[]])))
    XCTAssertEqual(
      decodeIdleResourceDependencies(&noLpi, uids: [0, 1]).failure,
      .malformedDependencies)
    var badLpi = loaded(
      rdiFixture(rootBody: wakeName("_LPI", wakePackage([])) + rdiObject(rows: [[]])))
    XCTAssertEqual(
      decodeIdleResourceDependencies(&badLpi, uids: [0, 1]).failure,
      .malformedDependencies)
  }

  func testEvaluationFailureIsDistinctFromMalformedFirmware() throws {
    let missing = wakeRootReference(["_SB_", "MISS"])
    var badRdi = loaded(
      rdiFixture(
        rootBody: rdiLpi(stateCount: 1)
          + wakeMethod0("_RDI", returning: missing)))
    XCTAssertEqual(
      decodeIdleResourceDependencies(&badRdi, uids: [0, 1]).failure,
      .evaluation)

    var badLpi = loaded(
      rdiFixture(
        rootBody: wakeMethod0("_LPI", returning: missing)
          + rdiObject(rows: [[]])))
    XCTAssertEqual(
      decodeIdleResourceDependencies(&badLpi, uids: [0, 1]).failure,
      .evaluation)
  }

  func testMultipleRootsOrAProcessorOutsideTheRootAreUnsupported() throws {
    let secondRoot = rdiProcessorContainer("ROT1", [])
    var multiple = loaded(
      rdiFixture(rootBody: rdiValidRootBody(), extraObjects: secondRoot))
    XCTAssertEqual(
      decodeIdleResourceDependencies(&multiple, uids: [0, 1]).failure,
      .unsupportedHierarchy)

    let nestedOnly = wakeName("_RDI", wakeInteger(0xbad))
    let nestedHierarchy = rdiProcessorContainer(
      "SYM0",
      rdiLpi(stateCount: 1)
        + rdiProcessorContainer(
          "CLU0", nestedOnly + rdiProcessor("CP00", uid: 0) + rdiProcessor("CP01", uid: 1)))
    var nestedMultiple = loaded(
      wakeDefinitionBlock(rdiPowerResources() + secondRoot + nestedHierarchy))
    let nestedDecoded = try decodeIdleResourceDependencies(&nestedMultiple, uids: [0, 1]).get()
    XCTAssertNil(nestedDecoded.tables.rootContainer)
    XCTAssertEqual(nestedDecoded.tables.dependencyCount, 0)

    let outside = rdiProcessor("CP99", uid: 99)
    var split = loaded(rdiFixture(rootBody: rdiValidRootBody(), extraObjects: outside))
    XCTAssertEqual(
      decodeIdleResourceDependencies(&split, uids: [0, 99]).failure,
      .unsupportedHierarchy)
  }

  func testProcessorAndCapacityFailuresLeaveOutputUntouched() throws {
    var acpi = loaded(rdiFixture(rootBody: rdiValidRootBody()))
    XCTAssertEqual(
      decodeIdleResourceDependencies(&acpi, uids: [77]).failure,
      .processors)
    XCTAssertEqual(
      decodeIdleResourceDependencies(&acpi, uids: []).failure,
      .processors)

    let complete = try decodeIdleResourceDependencies(&acpi, uids: [0, 1]).get()
    let rows = UnsafeMutableBufferPointer<AcpiIdleResourceDependency>.allocate(capacity: 1)
    let references = UnsafeMutableBufferPointer<AcpiIdleResourcePowerReference>.allocate(
      capacity: 1)
    defer {
      rows.deallocate()
      references.deallocate()
    }
    let rowSentinel = AcpiIdleResourceDependency(
      systemStateIndex: 99, powerResourceStart: 17, powerResourceCount: 2)
    let referenceSentinel = AcpiIdleResourcePowerReference(
      node: complete.references[0].node,
      control: complete.references[0].control == .traditional ? .passive : .traditional)
    rows.initializeElement(at: 0, to: rowSentinel)
    references.initializeElement(at: 0, to: referenceSentinel)
    XCTAssertEqual(
      acpiIdleResourceDependencies(
        &acpi, processorUIDs: [0, 1], dependencies: rows, powerResources: references
      ).failure,
      .capacity)
    XCTAssertEqual(rows[0], rowSentinel)
    XCTAssertEqual(references[0], referenceSentinel)
  }

  private func scalingFixture(stateCount: Int, referencesPerState: Int) -> [UInt8] {
    let power0 = wakeRootReference(["_SB_", "PWR0"])
    let row = Array(repeating: power0, count: referencesPerState)
    return wakeDefinitionBlock(
      rdiControlledPowerResource("PWR0")
        + rdiHierarchy(
          rootBody: rdiLpi(stateCount: stateCount)
            + rdiObject(rows: Array(repeating: row, count: stateCount))))
  }

  private func scanFixture(deviceCount: Int) -> [UInt8] {
    let devices = (0..<deviceCount).map { wakeDevice(amlBenchDeviceName($0), []) }
    return wakeDefinitionBlock(
      rdiControlledPowerResource("PWR0") + devices.flatMap { $0 }
        + rdiHierarchy(
          rootBody: rdiLpi(stateCount: 1)
            + rdiObject(rows: [[wakeRootReference(["_SB_", "PWR0"])]])))
  }

  /// Validation and publication are proportional to namespace nodes plus
  /// dependency references, not a scan of ancestors, prior rows or prior
  /// references for every node/reference. Table load is outside the
  /// measurement so interpreter startup cannot hide copying.
  func testDecodeScalesWithNamespaceAndReferencesNotWithCountSquared() throws {
    func nanosecondsPerReference(stateCount: Int, referencesPerState: Int) throws -> Double {
      var acpi = loaded(scalingFixture(stateCount: stateCount, referencesPerState: referencesPerState))
      let total = stateCount * referencesPerState
      let rows = UnsafeMutableBufferPointer<AcpiIdleResourceDependency>.allocate(
        capacity: stateCount)
      let references = UnsafeMutableBufferPointer<AcpiIdleResourcePowerReference>.allocate(
        capacity: total)
      defer {
        rows.deallocate()
        references.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<4 {
        let start = amlBenchNanoseconds()
        let tables = try acpiIdleResourceDependencies(
          &acpi, processorUIDs: [0, 1], dependencies: rows, powerResources: references
        ).get()
        let elapsed = Double(amlBenchNanoseconds() - start)
        XCTAssertEqual(tables.dependencyCount, stateCount)
        XCTAssertEqual(tables.referenceCount, total)
        best = min(best, elapsed / Double(total))
      }
      return best
    }

    func nanosecondsPerNamespaceNode(deviceCount: Int) throws -> Double {
      var acpi = loaded(scanFixture(deviceCount: deviceCount))
      let rows = UnsafeMutableBufferPointer<AcpiIdleResourceDependency>.allocate(capacity: 1)
      let references = UnsafeMutableBufferPointer<AcpiIdleResourcePowerReference>.allocate(
        capacity: 1)
      defer {
        rows.deallocate()
        references.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<4 {
        let start = amlBenchNanoseconds()
        let tables = try acpiIdleResourceDependencies(
          &acpi, processorUIDs: [0, 1], dependencies: rows, powerResources: references
        ).get()
        let elapsed = Double(amlBenchNanoseconds() - start)
        XCTAssertEqual(tables.dependencyCount, 1)
        XCTAssertEqual(tables.referenceCount, 1)
        best = min(best, elapsed / Double(deviceCount))
      }
      return best
    }

    let small = try nanosecondsPerReference(stateCount: 16, referencesPerState: 2)
    let large = try nanosecondsPerReference(stateCount: 128, referencesPerState: 8)
    print("ACPI idle resource decode: \(small) ns/reference at 32, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 200) * 8)
    let fewDevices = try nanosecondsPerNamespaceNode(deviceCount: 32)
    let manyDevices = try nanosecondsPerNamespaceNode(deviceCount: 512)
    print(
      "ACPI idle resource namespace scan: \(fewDevices) ns/node at 32, \(manyDevices) at 512")
    XCTAssertLessThan(manyDevices, max(fewDevices, 200) * 8)
  }
}
