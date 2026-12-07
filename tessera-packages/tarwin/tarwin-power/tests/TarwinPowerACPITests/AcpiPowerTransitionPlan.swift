import TarwinFirmware
import TarwinPowerACPI
import XCTest

private func powerNode(_ index: Int32) -> AcpiNodeID {
  AcpiNodeID(index: index, generation: 0)
}

private func withPowerTopology(
  nodeCapacity: Int = 256,
  rows: [AcpiDevicePowerResourceList],
  references: [AcpiNodeID],
  resourceCapacity: Int = 64,
  _ body: (AcpiPowerTopology) throws -> Void
) rethrows {
  try rows.withUnsafeBufferPointer { rowBuffer in
    try references.withUnsafeBufferPointer { referenceBuffer in
      let deviceRows = UnsafeMutableBufferPointer<Int32>.allocate(capacity: nodeCapacity * 4)
      let resourceSlots = UnsafeMutableBufferPointer<Int32>.allocate(capacity: nodeCapacity)
      let resources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: resourceCapacity)
      defer {
        deviceRows.deallocate()
        resourceSlots.deallocate()
        resources.deallocate()
      }
      switch AcpiPowerTopology.make(
        nodeCapacity: nodeCapacity,
        rows: rowBuffer,
        references: referenceBuffer,
        deviceRows: deviceRows,
        resourceSlots: resourceSlots,
        resources: resources
      ) {
      case .success(let topology): try body(topology)
      case .failure(let failure): XCTFail("topology construction failed: \(failure)")
      }
    }
  }
}

private func plannedOperations(
  topology: AcpiPowerTopology,
  transitions: [AcpiDevicePowerTransition],
  conditions: [AcpiPowerResourceCondition],
  actionCapacity: Int? = nil
) -> Result<[AcpiPowerOperation], AcpiPowerTransitionFailure> {
  let resourceUsers = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: topology.resourceCount)
  let finalUsers = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: topology.resourceCount)
  let entryUsers = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: topology.resourceCount)
  let resourceState = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: topology.resourceCount)
  let nodeMarks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: topology.nodeCapacity)
  let capacity = actionCapacity ?? (topology.maximumOperationCount(deviceCount: transitions.count) ?? 0)
  let actions = UnsafeMutableBufferPointer<AcpiPowerOperation>.allocate(capacity: capacity)
  defer {
    resourceUsers.deallocate()
    finalUsers.deallocate()
    entryUsers.deallocate()
    resourceState.deallocate()
    nodeMarks.deallocate()
    actions.deallocate()
  }
  guard var scratch = AcpiPowerTransitionScratch(
    resourceUsers: resourceUsers,
    resourceFinalUsers: finalUsers,
    resourceEntryUsers: entryUsers,
    resourceState: resourceState,
    nodeMarks: nodeMarks,
    topology: topology
  ) else {
    XCTFail("scratch construction failed")
    return .failure(.capacity)
  }

  return transitions.withUnsafeBufferPointer { deviceBuffer in
    conditions.withUnsafeBufferPointer { conditionBuffer in
      acpiPlanPowerTransition(
        topology: topology,
        devices: deviceBuffer,
        resourceConditions: conditionBuffer,
        scratch: &scratch,
        actions: actions
      ).map { count in Array(actions[0..<count]) }
    }
  }
}

private func sharedRailFixture() -> (
  rows: [AcpiDevicePowerResourceList], references: [AcpiNodeID]
) {
  let shared = powerNode(100)
  let firstOnly = powerNode(101)
  let sleepRail = powerNode(102)
  let first = powerNode(1)
  let second = powerNode(2)
  let references = [shared, firstOnly, sleepRail, shared, sleepRail]
  let rows = [
    AcpiDevicePowerResourceList(node: first, state: 0, powerResourceStart: 0, powerResourceCount: 2),
    AcpiDevicePowerResourceList(node: first, state: 3, powerResourceStart: 2, powerResourceCount: 1),
    AcpiDevicePowerResourceList(node: second, state: 0, powerResourceStart: 3, powerResourceCount: 1),
    AcpiDevicePowerResourceList(node: second, state: 3, powerResourceStart: 4, powerResourceCount: 1),
  ]
  return (rows, references)
}

final class AcpiPowerTransitionPlanTests: XCTestCase {
  func testDecodedPowerResourceRowsProduceSameSharedRailPlan() throws {
    let sharedReference = wakeRootReference(["_SB_", "PWRS"])
    let firstOnlyReference = wakeRootReference(["_SB_", "PWRF"])
    let sleepReference = wakeRootReference(["_SB_", "PWRE"])
    func list(_ name: String, _ elements: [[UInt8]]) -> [UInt8] {
      wakeName(name, wakePackage(elements))
    }
    let firstBody =
      list("_PR0", [sharedReference, firstOnlyReference]) + list("_PR3", [sleepReference])
    let secondBody = list("_PR0", [sharedReference]) + list("_PR3", [sleepReference])
    var acpi = loaded(
      wakeDefinitionBlock(
        wakePowerResource("PWRS") + wakePowerResource("PWRF") + wakePowerResource("PWRE")
          + wakeDevice("PDA0", firstBody) + wakeDevice("PDB0", secondBody)))

    let rowsStorage = UnsafeMutableBufferPointer<AcpiDevicePowerResourceList>.allocate(
      capacity: 16)
    let referencesStorage = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 16)
    defer {
      rowsStorage.deallocate()
      referencesStorage.deallocate()
    }
    let decoded = try acpiDevicePowerResources(
      &acpi, lists: rowsStorage, powerResources: referencesStorage
    ).get()
    let rows = Array(rowsStorage[0..<decoded.listCount])
    let references = Array(referencesStorage[0..<decoded.referenceCount])
    func node(_ path: String) -> AcpiNodeID {
      for reference in references
      where String(decoding: acpi.path(of: reference) ?? [], as: UTF8.self) == path {
        return reference
      }
      for row in rows where String(decoding: acpi.path(of: row.node) ?? [], as: UTF8.self) == path {
        return row.node
      }
      XCTFail("missing decoded node \(path)")
      return AcpiNodeID(index: -1, generation: 0)
    }

    try withPowerTopology(nodeCapacity: 1_024, rows: rows, references: references) { topology in
      let shared = node("\\_SB_.PWRS")
      let firstOnly = node("\\_SB_.PWRF")
      let sleepRail = node("\\_SB_.PWRE")
      let first = node("\\_SB_.PDA0")
      let second = node("\\_SB_.PDB0")
      let conditions = (0..<topology.resourceCount).map { slot in
        let resource = topology.resource(at: slot)
        return AcpiPowerResourceCondition(
          on: resource != sleepRail, externallyRetained: false)
      }
      let result = plannedOperations(
        topology: topology,
        transitions: [
          AcpiDevicePowerTransition(device: first, currentState: .d0, targetState: .d3hot),
          AcpiDevicePowerTransition(device: second, currentState: .d0, targetState: .d3hot),
        ],
        conditions: conditions)

      XCTAssertEqual(
        try result.get(),
        [
          .powerResourceOn(sleepRail),
          .devicePowerState(first, .d3),
          .powerResourceOff(firstOnly),
          .devicePowerState(second, .d3),
          .powerResourceOff(shared),
        ])
    }
  }

  func testTopologyIndexesStatesAndUniqueResourcesDirectly() throws {
    let (rows, references) = sharedRailFixture()
    try withPowerTopology(rows: rows, references: references) { topology in
      XCTAssertEqual(topology.resourceCount, 3)
      XCTAssertEqual(topology.powerManagedDeviceCount, 2)
      XCTAssertEqual(
        [powerNode(100), powerNode(101), powerNode(102)].compactMap {
          topology.resourceSlot(of: $0)
        },
        [0, 1, 2])
      XCTAssertNil(topology.resourceSlot(of: powerNode(103)))

      let row = try XCTUnwrap(topology.row(device: powerNode(1), state: .d0))
      XCTAssertEqual(row.powerResourceCount, 2)
      XCTAssertEqual(Array(topology.references(of: row)), [powerNode(100), powerNode(101)])
      XCTAssertNil(topology.row(device: powerNode(1), state: .d1))
      XCTAssertNil(topology.row(device: AcpiNodeID(index: 1, generation: 1), state: .d0))
    }
  }

  func testSharedRailStaysOnUntilLastDeviceLeavesItAndTargetRailIsPoweredOnce() throws {
    let (rows, references) = sharedRailFixture()
    try withPowerTopology(rows: rows, references: references) { topology in
      let result = plannedOperations(
        topology: topology,
        transitions: [
          AcpiDevicePowerTransition(
            device: powerNode(1), currentState: .d0, targetState: .d3hot),
          AcpiDevicePowerTransition(
            device: powerNode(2), currentState: .d0, targetState: .d3hot),
        ],
        conditions: [
          AcpiPowerResourceCondition(on: true, externallyRetained: false),
          AcpiPowerResourceCondition(on: true, externallyRetained: false),
          AcpiPowerResourceCondition(on: false, externallyRetained: false),
        ])

      XCTAssertEqual(
        try result.get(),
        [
          .powerResourceOn(powerNode(102)),
          .devicePowerState(powerNode(1), .d3),
          .powerResourceOff(powerNode(101)),
          .devicePowerState(powerNode(2), .d3),
          .powerResourceOff(powerNode(100)),
        ])
    }
  }

  func testSharedColdEntryRailIsPoweredAndReleasedOnceForTheBatch() throws {
    let (rows, references) = sharedRailFixture()
    try withPowerTopology(rows: rows, references: references) { topology in
      let result = plannedOperations(
        topology: topology,
        transitions: [
          AcpiDevicePowerTransition(
            device: powerNode(1), currentState: .d0, targetState: .d3cold),
          AcpiDevicePowerTransition(
            device: powerNode(2), currentState: .d0, targetState: .d3cold),
        ],
        conditions: [
          AcpiPowerResourceCondition(on: true, externallyRetained: false),
          AcpiPowerResourceCondition(on: true, externallyRetained: false),
          AcpiPowerResourceCondition(on: false, externallyRetained: false),
        ])

      XCTAssertEqual(
        try result.get(),
        [
          .powerResourceOn(powerNode(102)),
          .devicePowerState(powerNode(1), .d3),
          .powerResourceOff(powerNode(101)),
          .devicePowerState(powerNode(2), .d3),
          .powerResourceOff(powerNode(102)),
          .powerResourceOff(powerNode(100)),
        ])
    }
  }

  func testD3ColdPowersEntryResourcesBeforePS3AndReleasesThemBeforeOldRails() throws {
    let device = powerNode(1)
    let running = powerNode(100)
    let entry = powerNode(101)
    let rows = [
      AcpiDevicePowerResourceList(node: device, state: 0, powerResourceStart: 0, powerResourceCount: 1),
      AcpiDevicePowerResourceList(node: device, state: 3, powerResourceStart: 1, powerResourceCount: 1),
    ]
    try withPowerTopology(rows: rows, references: [running, entry]) { topology in
      let result = plannedOperations(
        topology: topology,
        transitions: [
          AcpiDevicePowerTransition(device: device, currentState: .d0, targetState: .d3cold)
        ],
        conditions: [
          AcpiPowerResourceCondition(on: true, externallyRetained: false),
          AcpiPowerResourceCondition(on: false, externallyRetained: false),
        ])

      XCTAssertEqual(
        try result.get(),
        [
          .powerResourceOn(entry),
          .devicePowerState(device, .d3),
          .powerResourceOff(entry),
          .powerResourceOff(running),
        ])
    }
  }

  func testReturnFromD3ColdToD3HotRestoresPowerWithoutAnotherPS3() throws {
    let device = powerNode(1)
    let rail = powerNode(100)
    let rows = [
      AcpiDevicePowerResourceList(node: device, state: 3, powerResourceStart: 0, powerResourceCount: 1)
    ]
    try withPowerTopology(rows: rows, references: [rail]) { topology in
      let result = plannedOperations(
        topology: topology,
        transitions: [
          AcpiDevicePowerTransition(device: device, currentState: .d3cold, targetState: .d3hot)
        ],
        conditions: [AcpiPowerResourceCondition(on: false, externallyRetained: false)])

      XCTAssertEqual(try result.get(), [.powerResourceOn(rail)])
    }
  }

  func testExternalRetentionPreventsPowerOff() throws {
    let device = powerNode(1)
    let rail = powerNode(100)
    let rows = [
      AcpiDevicePowerResourceList(node: device, state: 0, powerResourceStart: 0, powerResourceCount: 1)
    ]
    try withPowerTopology(rows: rows, references: [rail]) { topology in
      let result = plannedOperations(
        topology: topology,
        transitions: [
          AcpiDevicePowerTransition(device: device, currentState: .d0, targetState: .d3cold)
        ],
        conditions: [AcpiPowerResourceCondition(on: true, externallyRetained: true)])

      XCTAssertEqual(try result.get(), [.devicePowerState(device, .d3)])
    }
  }

  func testUnchangedDeviceRetainsSharedRail() throws {
    let (rows, references) = sharedRailFixture()
    try withPowerTopology(rows: rows, references: references) { topology in
      let result = plannedOperations(
        topology: topology,
        transitions: [
          AcpiDevicePowerTransition(
            device: powerNode(1), currentState: .d0, targetState: .d3hot),
          AcpiDevicePowerTransition(
            device: powerNode(2), currentState: .d0, targetState: .d0),
        ],
        conditions: [
          AcpiPowerResourceCondition(on: true, externallyRetained: false),
          AcpiPowerResourceCondition(on: true, externallyRetained: false),
          AcpiPowerResourceCondition(on: false, externallyRetained: false),
        ])

      XCTAssertEqual(
        try result.get(),
        [
          .powerResourceOn(powerNode(102)),
          .devicePowerState(powerNode(1), .d3),
          .powerResourceOff(powerNode(101)),
        ])
    }
  }

  func testPartialBatchDoesNotTouchUnrelatedPoweredResource() throws {
    let changing = powerNode(1)
    let unrelated = powerNode(2)
    let changingRail = powerNode(100)
    let unrelatedRail = powerNode(101)
    let rows = [
      AcpiDevicePowerResourceList(
        node: changing, state: 0, powerResourceStart: 0, powerResourceCount: 1),
      AcpiDevicePowerResourceList(
        node: unrelated, state: 0, powerResourceStart: 1, powerResourceCount: 1),
    ]
    try withPowerTopology(rows: rows, references: [changingRail, unrelatedRail]) { topology in
      let result = plannedOperations(
        topology: topology,
        transitions: [
          AcpiDevicePowerTransition(
            device: changing, currentState: .d0, targetState: .d3cold)
        ],
        conditions: [
          AcpiPowerResourceCondition(on: true, externallyRetained: false),
          AcpiPowerResourceCondition(on: true, externallyRetained: false),
        ])

      XCTAssertEqual(
        try result.get(),
        [
          .devicePowerState(changing, .d3),
          .powerResourceOff(changingRail),
        ])
    }
  }

  func testMalformedDuplicateAndInconsistentInputWriteNoActions() throws {
    let device = powerNode(1)
    let rail = powerNode(100)
    let rows = [
      AcpiDevicePowerResourceList(node: device, state: 0, powerResourceStart: 0, powerResourceCount: 1)
    ]
    try withPowerTopology(rows: rows, references: [rail]) { topology in
      let duplicate = plannedOperations(
        topology: topology,
        transitions: [
          AcpiDevicePowerTransition(device: device, currentState: .d0, targetState: .d3hot),
          AcpiDevicePowerTransition(device: device, currentState: .d0, targetState: .d3hot),
        ],
        conditions: [AcpiPowerResourceCondition(on: true, externallyRetained: false)],
        actionCapacity: 0)
      XCTAssertEqual(duplicate.failure, .capacity)

      let duplicated = plannedOperations(
        topology: topology,
        transitions: [
          AcpiDevicePowerTransition(device: device, currentState: .d0, targetState: .d3hot),
          AcpiDevicePowerTransition(device: device, currentState: .d0, targetState: .d3hot),
        ],
        conditions: [AcpiPowerResourceCondition(on: true, externallyRetained: false)])
      XCTAssertEqual(duplicated.failure, .malformedInput)

      let inconsistent = plannedOperations(
        topology: topology,
        transitions: [
          AcpiDevicePowerTransition(device: device, currentState: .d0, targetState: .d3hot)
        ],
        conditions: [AcpiPowerResourceCondition(on: false, externallyRetained: false)])
      XCTAssertEqual(inconsistent.failure, .inconsistentResourceState)

      let actionCapacity = topology.maximumOperationCount(deviceCount: 2) ?? 0
      let actions = UnsafeMutableBufferPointer<AcpiPowerOperation>.allocate(
        capacity: actionCapacity)
      let users = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: topology.resourceCount)
      let final = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: topology.resourceCount)
      let entry = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: topology.resourceCount)
      let state = UnsafeMutableBufferPointer<UInt8>.allocate(capacity: topology.resourceCount)
      let marks = UnsafeMutableBufferPointer<UInt32>.allocate(capacity: topology.nodeCapacity)
      defer {
        actions.deallocate()
        users.deallocate()
        final.deallocate()
        entry.deallocate()
        state.deallocate()
        marks.deallocate()
      }
      let sentinel = AcpiPowerOperation.powerResourceOff(powerNode(99))
      for index in 0..<actionCapacity { actions.initializeElement(at: index, to: sentinel) }
      guard var scratch = AcpiPowerTransitionScratch(
        resourceUsers: users, resourceFinalUsers: final, resourceEntryUsers: entry,
        resourceState: state, nodeMarks: marks, topology: topology)
      else {
        XCTFail("scratch construction failed")
        return
      }
      let transitions = [
        AcpiDevicePowerTransition(device: device, currentState: .d0, targetState: .d3hot),
        AcpiDevicePowerTransition(device: device, currentState: .d0, targetState: .d3hot),
      ]
      let result = transitions.withUnsafeBufferPointer { deviceBuffer in
        [AcpiPowerResourceCondition(on: true, externallyRetained: false)].withUnsafeBufferPointer {
          conditionBuffer in
          acpiPlanPowerTransition(
            topology: topology, devices: deviceBuffer, resourceConditions: conditionBuffer,
            scratch: &scratch, actions: actions)
        }
      }
      XCTAssertEqual(result.failure, .malformedInput)
      XCTAssertEqual(Array(actions), Array(repeating: sentinel, count: actionCapacity))
    }
  }

  func testTopologyRejectsDuplicateRowsAndCapacityFailureAtomically() throws {
    let device = powerNode(1)
    let rail = powerNode(100)
    let rows = [
      AcpiDevicePowerResourceList(node: device, state: 0, powerResourceStart: 0, powerResourceCount: 1),
      AcpiDevicePowerResourceList(node: device, state: 0, powerResourceStart: 0, powerResourceCount: 1),
    ]
    rows.withUnsafeBufferPointer { rowBuffer in
      [rail].withUnsafeBufferPointer { referenceBuffer in
        let deviceRows = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 256 * 4)
        let resourceSlots = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 256)
        let resources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 1)
        defer {
          deviceRows.deallocate()
          resourceSlots.deallocate()
          resources.deallocate()
        }
        XCTAssertEqual(
          AcpiPowerTopology.make(
            nodeCapacity: 256,
            rows: rowBuffer,
            references: referenceBuffer,
            deviceRows: deviceRows,
            resourceSlots: resourceSlots,
            resources: resources
          ).failure,
          .duplicateStateRow)

        let mixedGenerations = [
          AcpiDevicePowerResourceList(
            node: device, state: 0, powerResourceStart: 0, powerResourceCount: 1),
          AcpiDevicePowerResourceList(
            node: AcpiNodeID(index: device.index, generation: device.generation + 1),
            state: 3, powerResourceStart: 0, powerResourceCount: 1),
        ]
        let mixedDeviceRows = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 256 * 4)
        let mixedResourceSlots = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 256)
        let mixedResources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 1)
        defer {
          mixedDeviceRows.deallocate()
          mixedResourceSlots.deallocate()
          mixedResources.deallocate()
        }
        let failure = mixedGenerations.withUnsafeBufferPointer { mixedRows in
          AcpiPowerTopology.make(
            nodeCapacity: 256,
            rows: mixedRows,
            references: referenceBuffer,
            deviceRows: mixedDeviceRows,
            resourceSlots: mixedResourceSlots,
            resources: mixedResources
          ).failure
        }
        XCTAssertEqual(failure, .malformedTopology)

        let oldRail = rail
        let newRail = AcpiNodeID(index: rail.index, generation: rail.generation + 1)
        let generationedReferences = [oldRail, newRail]
        let mixedReferenceRows = [
          AcpiDevicePowerResourceList(
            node: device, state: 0, powerResourceStart: 0, powerResourceCount: 1),
          AcpiDevicePowerResourceList(
            node: powerNode(2), state: 0, powerResourceStart: 1, powerResourceCount: 1),
        ]
        let referenceFailure = generationedReferences.withUnsafeBufferPointer { mixedReferences in
          mixedReferenceRows.withUnsafeBufferPointer { mixedRows in
            let generationDeviceRows = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 256 * 4)
            let generationResourceSlots = UnsafeMutableBufferPointer<Int32>.allocate(capacity: 256)
            let generationResources = UnsafeMutableBufferPointer<AcpiNodeID>.allocate(capacity: 2)
            defer {
              generationDeviceRows.deallocate()
              generationResourceSlots.deallocate()
              generationResources.deallocate()
            }
            return AcpiPowerTopology.make(
              nodeCapacity: 256,
              rows: mixedRows,
              references: mixedReferences,
              deviceRows: generationDeviceRows,
              resourceSlots: generationResourceSlots,
              resources: generationResources
            ).failure
          }
        }
        XCTAssertEqual(referenceFailure, .malformedTopology)
      }
    }
  }

  /// Planning follows rows and references once through direct-index maps, so
  /// its per-device cost does not grow quadratically as the machine grows.
  func testPlanningScalesWithTransitionRowsNotWithDeviceCountSquared() throws {
    func makeRows(count: Int) -> ([AcpiDevicePowerResourceList], [AcpiNodeID], [AcpiDevicePowerTransition]) {
      let rail = powerNode(20_000)
      let rows = (0..<count).map {
        AcpiDevicePowerResourceList(
          node: powerNode(Int32($0)), state: 0, powerResourceStart: $0, powerResourceCount: 1)
      }
      let transitions = (0..<count).map {
        AcpiDevicePowerTransition(
          device: powerNode(Int32($0)), currentState: .d0, targetState: .d3cold)
      }
      return (rows, Array(repeating: rail, count: count), transitions)
    }

    func nanosecondsPerDevice(_ count: Int) throws -> Double {
      let (rows, references, transitions) = makeRows(count: count)
      var best = Double.infinity
      var failure: Error?
      withPowerTopology(
        nodeCapacity: 20_001, rows: rows, references: references, resourceCapacity: 1
      ) { topology in
        do {
          for _ in 0..<4 {
            var start = timespec()
            var end = timespec()
            clock_gettime(CLOCK_MONOTONIC, &start)
            let operations = try plannedOperations(
              topology: topology,
              transitions: transitions,
              conditions: [AcpiPowerResourceCondition(on: true, externallyRetained: false)]
            ).get()
            clock_gettime(CLOCK_MONOTONIC, &end)
            // Every device has one `_PS3` operation; the single shared rail
            // is released once, after the last device leaves it.
            XCTAssertEqual(operations.count, count + 1)
            let elapsed = Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
            best = min(best, elapsed / Double(count))
          }
        } catch {
          failure = error
        }
      }
      if let failure { throw failure }
      return best
    }

    let small = try nanosecondsPerDevice(64)
    let large = try nanosecondsPerDevice(1_024)
    print("ACPI power transition planning: \(small) ns/device at 64, \(large) at 1,024")
    XCTAssertLessThan(large, max(small, 200) * 8)
  }
}
