import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func idleRuntimeNode(_ index: Int32) -> AcpiNodeID {
  AcpiNodeID(index: index, generation: 0)
}

private struct IdleRuntimeFixtureNodes {
  let first = idleRuntimeNode(1)
  let second = idleRuntimeNode(2)
  let third = idleRuntimeNode(3)
  let shared = idleRuntimeNode(100)
  let firstOnly = idleRuntimeNode(101)
  let sleepRail = idleRuntimeNode(102)
  let unmanaged = idleRuntimeNode(103)
}

private func idleRuntimeTopologyFixture() -> (
  rows: [AcpiDevicePowerResourceList], references: [AcpiNodeID]
) {
  let nodes = IdleRuntimeFixtureNodes()
  // The first D0 row repeats the shared rail exactly as firmware may. The
  // runtime must count the physical reference once, not once per duplicate.
  let references = [
    nodes.shared, nodes.firstOnly, nodes.shared,
    nodes.sleepRail,
    nodes.shared,
    nodes.sleepRail,
    nodes.unmanaged,
  ]
  let rows = [
    AcpiDevicePowerResourceList(
      node: nodes.first, state: 0, powerResourceStart: 0, powerResourceCount: 3),
    AcpiDevicePowerResourceList(
      node: nodes.first, state: 3, powerResourceStart: 3, powerResourceCount: 1),
    AcpiDevicePowerResourceList(
      node: nodes.second, state: 0, powerResourceStart: 4, powerResourceCount: 1),
    AcpiDevicePowerResourceList(
      node: nodes.second, state: 3, powerResourceStart: 5, powerResourceCount: 1),
    AcpiDevicePowerResourceList(
      node: nodes.third, state: 0, powerResourceStart: 6, powerResourceCount: 1),
  ]
  return (rows, references)
}

private func idleRuntimeDependencyFixture() -> (
  dependencies: [AcpiIdleResourceDependency], references: [AcpiIdleResourcePowerReference]
) {
  let nodes = IdleRuntimeFixtureNodes()
  let references = [
    AcpiIdleResourcePowerReference(node: nodes.shared, control: .traditional),
    AcpiIdleResourcePowerReference(node: nodes.firstOnly, control: .passive),
    AcpiIdleResourcePowerReference(node: nodes.shared, control: .traditional),
    AcpiIdleResourcePowerReference(node: nodes.firstOnly, control: .passive),
    AcpiIdleResourcePowerReference(node: nodes.sleepRail, control: .traditional),
  ]
  let dependencies = [
    AcpiIdleResourceDependency(systemStateIndex: 0, powerResourceStart: 0, powerResourceCount: 0),
    AcpiIdleResourceDependency(systemStateIndex: 1, powerResourceStart: 0, powerResourceCount: 2),
    AcpiIdleResourceDependency(systemStateIndex: 2, powerResourceStart: 2, powerResourceCount: 3),
  ]
  return (dependencies, references)
}

private func withIdleRuntimeTopology(
  nodeCapacity: Int = 128,
  rows: [AcpiDevicePowerResourceList],
  references: [AcpiNodeID],
  dependencies: [AcpiIdleResourceDependency],
  dependencyReferences: [AcpiIdleResourcePowerReference],
  _ body: (AcpiPowerTopology, inout AcpiIdleResourceRuntime) throws -> Void
) throws {
  try rows.withUnsafeBufferPointer { rowBuffer in
    try references.withUnsafeBufferPointer { referenceBuffer in
      try dependencies.withUnsafeBufferPointer { dependencyBuffer in
        try dependencyReferences.withUnsafeBufferPointer { dependencyReferenceBuffer in
          let deviceRows = UnsafeMutableBufferPointer<Int32>.allocate(capacity: nodeCapacity * 4)
          let resourceSlots = UnsafeMutableBufferPointer<Int32>.allocate(capacity: nodeCapacity)
          let resources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 64)
          let deviceReferences = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: nodeCapacity)
          let externalReferences = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: nodeCapacity)
          let powerStates = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: nodeCapacity)
          let controlKinds = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: nodeCapacity)
          let nodeMarks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: nodeCapacity)
          defer {
            deviceRows.deallocate()
            resourceSlots.deallocate()
            resources.deallocate()
            deviceReferences.deallocate()
            externalReferences.deallocate()
            powerStates.deallocate()
            controlKinds.deallocate()
            nodeMarks.deallocate()
          }
          guard
            case .success(let topology) = AcpiPowerTopology.make(
              nodeCapacity: nodeCapacity,
              rows: rowBuffer,
              references: referenceBuffer,
              deviceRows: deviceRows,
              resourceSlots: resourceSlots,
              resources: resources)
          else {
            XCTFail("topology construction failed")
            return
          }
          guard
            var runtime = AcpiIdleResourceRuntime(
              nodeCapacity: nodeCapacity,
              dependencies: dependencyBuffer,
              powerResources: dependencyReferenceBuffer,
              deviceReferences: deviceReferences,
              externalReferences: externalReferences,
              powerStates: powerStates,
              controlKinds: controlKinds,
              nodeMarks: nodeMarks)
          else {
            XCTFail("runtime construction failed")
            return
          }
          try body(topology, &runtime)
        }
      }
    }
  }
}

private func withIdleRuntimeStorage<Result>(
  nodeCapacity: Int,
  _ body: (
    UnsafeMutableBufferPointer<UInt32>, UnsafeMutableBufferPointer<UInt32>,
    UnsafeMutableBufferPointer<UInt8>, UnsafeMutableBufferPointer<UInt8>,
    UnsafeMutableBufferPointer<UInt32>
  ) throws -> Result
) rethrows -> Result {
  let deviceReferences = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: nodeCapacity)
  let externalReferences = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: nodeCapacity)
  let powerStates = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: nodeCapacity)
  let controlKinds = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: nodeCapacity)
  let nodeMarks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: nodeCapacity)
  defer {
    deviceReferences.deallocate()
    externalReferences.deallocate()
    powerStates.deallocate()
    controlKinds.deallocate()
    nodeMarks.deallocate()
  }
  return try body(deviceReferences, externalReferences, powerStates, controlKinds, nodeMarks)
}

private func withIdleRuntimeTables(
  nodeCapacity: Int = 128,
  dependencies: [AcpiIdleResourceDependency],
  dependencyReferences: [AcpiIdleResourcePowerReference],
  _ body: (inout AcpiIdleResourceRuntime) throws -> Void
) throws {
  try dependencies.withUnsafeBufferPointer { dependencyBuffer in
    try dependencyReferences.withUnsafeBufferPointer { dependencyReferenceBuffer in
      try withIdleRuntimeStorage(nodeCapacity: nodeCapacity) {
        deviceReferences, externalReferences, powerStates, controlKinds, nodeMarks in
        var runtime = AcpiIdleResourceRuntime(
          nodeCapacity: nodeCapacity,
          dependencies: dependencyBuffer,
          powerResources: dependencyReferenceBuffer,
          deviceReferences: deviceReferences,
          externalReferences: externalReferences,
          powerStates: powerStates,
          controlKinds: controlKinds,
          nodeMarks: nodeMarks)!
        try body(&runtime)
      }
    }
  }
}

private func idleRuntimeConstructs(
  nodeCapacity: Int = 128,
  dependencies: [AcpiIdleResourceDependency],
  dependencyReferences: [AcpiIdleResourcePowerReference]
) -> Bool {
  dependencies.withUnsafeBufferPointer { dependencyBuffer in
    dependencyReferences.withUnsafeBufferPointer { dependencyReferenceBuffer in
      withIdleRuntimeStorage(nodeCapacity: nodeCapacity) {
        deviceReferences, externalReferences, powerStates, controlKinds, nodeMarks in
        AcpiIdleResourceRuntime(
          nodeCapacity: nodeCapacity,
          dependencies: dependencyBuffer,
          powerResources: dependencyReferenceBuffer,
          deviceReferences: deviceReferences,
          externalReferences: externalReferences,
          powerStates: powerStates,
          controlKinds: controlKinds,
          nodeMarks: nodeMarks) != nil
      }
    }
  }
}

private func idleRuntimeNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
}

final class AcpiIdleResourceRuntimeTests: XCTestCase {
  func testReferenceAccountingAndAdmissionFollowCommittedPowerTransitions() throws {
    let nodes = IdleRuntimeFixtureNodes()
    let topologyFixture = idleRuntimeTopologyFixture()
    let dependencyFixture = idleRuntimeDependencyFixture()
    try withIdleRuntimeTopology(
      rows: topologyFixture.rows,
      references: topologyFixture.references,
      dependencies: dependencyFixture.dependencies,
      dependencyReferences: dependencyFixture.references
    ) { topology, runtime in
      XCTAssertTrue(runtime.admitDevice(nodes.first, state: .d0, topology: topology))
      XCTAssertTrue(runtime.admitDevice(nodes.second, state: .d0, topology: topology))

      // The duplicate shared-rail reference in the first device's D0 row is
      // one physical use; two devices, not three references, retain it.
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.shared), 2)
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.firstOnly), 1)
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.sleepRail), 0)
      XCTAssertEqual(runtime.admission(systemStateIndex: 0, coordination: .osInitiated), .enterable)
      XCTAssertEqual(runtime.admission(systemStateIndex: 1, coordination: .osInitiated), .blocked)
      XCTAssertEqual(
        runtime.admission(systemStateIndex: 1, coordination: .platformCoordinated),
        .platformDemotes)
      XCTAssertNil(runtime.admission(systemStateIndex: 3, coordination: .osInitiated))

      // A traditional resource cannot truthfully become off while a device
      // or external user still references it.
      XCTAssertFalse(runtime.observePowerState(of: nodes.shared, .off))
      XCTAssertTrue(runtime.observePowerState(of: nodes.shared, .on))

      XCTAssertTrue(
        runtime.applyDevicePowerChange(
          device: nodes.first, from: .d0, to: .d3hot, topology: topology))
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.shared), 1)
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.firstOnly), 0)
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.sleepRail), 1)

      // Reapplying input that was never committed would underflow the old
      // row. The operation refuses the whole accounting change.
      XCTAssertFalse(
        runtime.applyDevicePowerChange(
          device: nodes.first, from: .d0, to: .d3hot, topology: topology))
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.shared), 1)
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.firstOnly), 0)

      XCTAssertTrue(
        runtime.applyDevicePowerChange(
          device: nodes.second, from: .d0, to: .d3hot, topology: topology))
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.shared), 0)
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.sleepRail), 2)
      XCTAssertTrue(runtime.observePowerState(of: nodes.shared, .off))

      // State one does not depend on the sleep rail, so it becomes enterable
      // while state two remains blocked by that rail's live references.
      XCTAssertEqual(runtime.dependenciesSatisfied(systemStateIndex: 1), true)
      XCTAssertEqual(runtime.admission(systemStateIndex: 1, coordination: .osInitiated), .enterable)
      XCTAssertEqual(runtime.admission(systemStateIndex: 2, coordination: .osInitiated), .blocked)
      XCTAssertEqual(runtime.deepestSatisfiedState(), 1)

      // Wake wiring and other external uses block passive-reference and
      // traditional-off evidence alike until every independent hold is gone.
      XCTAssertTrue(runtime.retainResourceExternally(nodes.firstOnly))
      XCTAssertEqual(runtime.externalReferenceCount(of: nodes.firstOnly), 1)
      XCTAssertEqual(runtime.admission(systemStateIndex: 1, coordination: .osInitiated), .blocked)
      XCTAssertTrue(runtime.releaseResourceExternally(nodes.firstOnly))
      XCTAssertFalse(runtime.releaseResourceExternally(nodes.firstOnly))
      XCTAssertEqual(runtime.admission(systemStateIndex: 1, coordination: .osInitiated), .enterable)

      // D3cold releases the hot-state resource uses. When both devices are
      // cold the shared sleep rail can be proven off and the deepest row is
      // enterable; power restoration into D3hot acquires them again.
      XCTAssertTrue(
        runtime.applyDevicePowerChange(
          device: nodes.first, from: .d3hot, to: .d3cold, topology: topology))
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.sleepRail), 1)
      XCTAssertTrue(
        runtime.applyDevicePowerChange(
          device: nodes.second, from: .d3hot, to: .d3cold, topology: topology))
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.sleepRail), 0)
      XCTAssertTrue(runtime.observePowerState(of: nodes.sleepRail, .off))
      XCTAssertEqual(runtime.powerState(of: nodes.sleepRail), .off)
      XCTAssertEqual(runtime.admission(systemStateIndex: 2, coordination: .osInitiated), .enterable)
      XCTAssertEqual(runtime.deepestSatisfiedState(), 2)

      XCTAssertTrue(
        runtime.applyDevicePowerChange(
          device: nodes.first, from: .d3cold, to: .d3hot, topology: topology))
      XCTAssertEqual(runtime.deviceReferenceCount(of: nodes.sleepRail), 1)
      XCTAssertEqual(runtime.admission(systemStateIndex: 2, coordination: .osInitiated), .blocked)

      // A power resource outside the `_RDI` evidence is not hidden runtime
      // accounting. Even without admitting this device, changing its state
      // cannot underflow a count the admission surface never exposed.
      XCTAssertNil(runtime.deviceReferenceCount(of: nodes.unmanaged))
      XCTAssertTrue(
        runtime.applyDevicePowerChange(
          device: nodes.third, from: .d0, to: .d3hot, topology: topology))
    }
  }

  func testRuntimeConstructionRefusesMalformedTablesAndConflictingControlEvidence() {
    let nodes = IdleRuntimeFixtureNodes()
    let valid = idleRuntimeDependencyFixture()
    XCTAssertTrue(
      idleRuntimeConstructs(
        dependencies: valid.dependencies, dependencyReferences: valid.references))

    let unsorted = [
      valid.dependencies[1], valid.dependencies[0],
    ]
    XCTAssertFalse(
      idleRuntimeConstructs(
        dependencies: unsorted, dependencyReferences: valid.references))

    let badSlice = [
      AcpiIdleResourceDependency(systemStateIndex: 0, powerResourceStart: 4, powerResourceCount: 2)
    ]
    XCTAssertFalse(
      idleRuntimeConstructs(
        dependencies: badSlice, dependencyReferences: valid.references))

    let conflicting = [
      AcpiIdleResourcePowerReference(node: nodes.shared, control: .traditional),
      AcpiIdleResourcePowerReference(node: nodes.shared, control: .passive),
    ]
    let conflictingRows = [
      AcpiIdleResourceDependency(systemStateIndex: 0, powerResourceStart: 0, powerResourceCount: 2)
    ]
    XCTAssertFalse(
      idleRuntimeConstructs(
        dependencies: conflictingRows, dependencyReferences: conflicting))
  }

  func testExternalRetentionAndPowerStateRequireDependencyMembership() throws {
    let nodes = IdleRuntimeFixtureNodes()
    let dependencyFixture = idleRuntimeDependencyFixture()
    try withIdleRuntimeTables(
      dependencies: dependencyFixture.dependencies,
      dependencyReferences: dependencyFixture.references
    ) { runtime in
      let unrelated = idleRuntimeNode(120)
      XCTAssertFalse(runtime.retainResourceExternally(unrelated))
      XCTAssertNil(runtime.deviceReferenceCount(of: unrelated))
      XCTAssertNil(runtime.externalReferenceCount(of: unrelated))
      XCTAssertNil(runtime.powerState(of: unrelated))
      XCTAssertFalse(runtime.observePowerState(of: nodes.firstOnly, .off))
      XCTAssertNil(runtime.powerState(of: nodes.firstOnly))
      XCTAssertTrue(runtime.observePowerState(of: nodes.sleepRail, .unknown))
      XCTAssertEqual(runtime.powerState(of: nodes.sleepRail), .unknown)
    }
  }

  /// Retention and admission use direct-index resource storage and a binary
  /// search of dependency rows: their cost follows the state's references,
  /// not the namespace capacity of the machine.
  func testRetentionCostDoesNotScanNamespaceCapacity() throws {
    let nodes = IdleRuntimeFixtureNodes()
    let dependencyFixture = idleRuntimeDependencyFixture()
    func measure(_ nodeCapacity: Int) throws -> Double {
      var cost = Double.infinity
      try withIdleRuntimeTables(
        nodeCapacity: nodeCapacity,
        dependencies: dependencyFixture.dependencies,
        dependencyReferences: dependencyFixture.references
      ) { runtime in
        for _ in 0..<5 {
          var failures = 0
          let start = idleRuntimeNanoseconds()
          for _ in 0..<2_000 {
            if !runtime.retainResourceExternally(nodes.shared) { failures += 1 }
            if !runtime.releaseResourceExternally(nodes.shared) { failures += 1 }
          }
          XCTAssertEqual(failures, 0)
          cost = min(cost, Double(idleRuntimeNanoseconds() - start) / 2_000)
        }
      }
      return cost
    }
    let small = try measure(128)
    let large = try measure(4_096)
    print("ACPI idle resource retention: \(small) ns at 128 nodes, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 100) * 8)
  }
}
