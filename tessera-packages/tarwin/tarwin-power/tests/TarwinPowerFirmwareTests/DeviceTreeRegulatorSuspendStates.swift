import TarwinPowerFirmware
import XCTest

private struct DecodedSuspendStates {
  var count: Int
  var states: [DeviceTreeRegulatorSuspendState]
}

private func decodeSuspendStates(
  _ root: TreeNode, capacity: Int = 16, scratchCapacity: Int = 16
) -> Result<DecodedSuspendStates, DeviceTreeRegulatorSuspendFailure> {
  let blob = flatten(root)
  let states = UnsafeMutableBufferPointer<DeviceTreeRegulatorSuspendState>.allocate(
    capacity: capacity)
  let scratch = UnsafeMutableBufferPointer<DeviceTreeRegulatorSuspendScanFrame>.allocate(
    capacity: scratchCapacity)
  scratch.initialize(repeating: DeviceTreeRegulatorSuspendScanFrame())
  defer {
    states.deallocate()
    scratch.deallocate()
  }
  return deviceTreeRegulatorSuspendStates(blob, into: states, scratchNodes: scratch).map {
    DecodedSuspendStates(count: $0, states: Array(states[0..<$0]))
  }
}

private func stateNode(_ name: String, _ properties: [(String, TreeNode.Value)]) -> TreeNode {
  TreeNode(name, properties)
}

private func suspendRail(
  _ name: String = "rail", handle: UInt32? = nil, status: String? = nil,
  states: [TreeNode]
) -> TreeNode {
  var properties: [(String, TreeNode.Value)] = [("regulator-name", .text(name))]
  if let handle { properties.append(("phandle", .cells([handle]))) }
  if let status { properties.append(("status", .text(status))) }
  return TreeNode(name, properties, states)
}

final class DeviceTreeRegulatorSuspendStateTests: XCTestCase {
  func testEverySuspendStateDecodesExactFirmwareFacts() throws {
    let rail = suspendRail(
      handle: 12,
      states: [
        stateNode(
          "regulator-state-standby",
          [
            ("regulator-on-in-suspend", .empty),
            ("regulator-suspend-min-microvolt", .cells([1_700_000])),
            ("regulator-suspend-max-microvolt", .cells([1_900_000])),
            ("regulator-mode", .cells([2])),
          ]),
        stateNode(
          "regulator-state-mem",
          [
            ("regulator-off-in-suspend", .empty),
            ("regulator-suspend-microvolt", .cells([1_800_000])),
            ("regulator-changeable-in-suspend", .empty),
          ]),
        stateNode("regulator-state-disk", []),
      ])
    let tree = TreeNode("", [], [rail])
    let decoded = try decodeSuspendStates(tree).get()
    let blob = flatten(tree)
    XCTAssertEqual(decoded.count, 3)
    XCTAssertTrue(
      decoded.states[0].kind == .standby && decoded.states[0].regulatorIsNamed("rail", in: blob)
        && decoded.states[0].regulatorHandle == 12 && decoded.states[0].regulatorEnabled
        && decoded.states[0].stateEnabled && decoded.states[0].enable == .on
        && decoded.states[0].minimumMicrovolts == 1_700_000
        && decoded.states[0].maximumMicrovolts == 1_900_000
        && decoded.states[0].suspendMicrovolts == nil
        && !decoded.states[0].changeableInSuspend && decoded.states[0].mode == 2)
    XCTAssertTrue(
      decoded.states[1].kind == .mem && decoded.states[1].enable == .off
        && decoded.states[1].suspendMicrovolts == 1_800_000
        && decoded.states[1].changeableInSuspend && decoded.states[1].mode == nil)
    XCTAssertTrue(
      decoded.states[2].kind == .disk && decoded.states[2].enable == .unspecified
        && decoded.states[2].minimumMicrovolts == nil)
  }

  func testAbsentSuspendVoltageDoesNotBecomeTheMinimum() throws {
    let rail = suspendRail(
      states: [
        stateNode(
          "regulator-state-mem",
          [
            ("regulator-suspend-min-microvolt", .cells([1_700_000])),
            ("regulator-suspend-max-microvolt", .cells([1_900_000])),
          ])
      ])
    let state = try decodeSuspendStates(TreeNode("", [], [rail])).get().states[0]
    XCTAssertNil(state.suspendMicrovolts)
  }

  func testDisabledParentAndStateRemainExactEvidence() throws {
    var state = stateNode(
      "regulator-state-standby", [("regulator-on-in-suspend", .empty)])
    state.properties.append(("status", .text("disabled")))
    let rail = suspendRail(status: "disabled", states: [state])
    let decoded = try decodeSuspendStates(TreeNode("", [], [rail])).get()
    XCTAssertTrue(
      decoded.count == 1 && !decoded.states[0].regulatorEnabled && !decoded.states[0].stateEnabled
        && decoded.states[0].enable == .on)
  }

  func testContradictoryEnableAndVoltageFactsAreMalformed() {
    let both = suspendRail(
      states: [
        stateNode(
          "regulator-state-mem",
          [("regulator-on-in-suspend", .empty), ("regulator-off-in-suspend", .empty)])
      ])
    XCTAssertEqual(decodeSuspendStates(TreeNode("", [], [both])).failure, .malformedState)

    let inverted = suspendRail(
      states: [
        stateNode(
          "regulator-state-mem",
          [
            ("regulator-suspend-min-microvolt", .cells([2_000_000])),
            ("regulator-suspend-max-microvolt", .cells([1_000_000])),
          ])
      ])
    XCTAssertEqual(decodeSuspendStates(TreeNode("", [], [inverted])).failure, .malformedState)

    let outside = suspendRail(
      states: [
        stateNode(
          "regulator-state-mem",
          [
            ("regulator-suspend-min-microvolt", .cells([1_700_000])),
            ("regulator-suspend-max-microvolt", .cells([1_900_000])),
            ("regulator-suspend-microvolt", .cells([2_000_000])),
          ])
      ])
    XCTAssertEqual(decodeSuspendStates(TreeNode("", [], [outside])).failure, .malformedState)
  }

  func testDuplicateStateKindsAndPropertiesAreMalformed() {
    let duplicateKind = suspendRail(
      states: [stateNode("regulator-state-mem", []), stateNode("regulator-state-mem", [])])
    XCTAssertEqual(decodeSuspendStates(TreeNode("", [], [duplicateKind])).failure, .malformedState)

    let duplicateProperty = suspendRail(
      states: [
        stateNode(
          "regulator-state-mem",
          [
            ("regulator-suspend-min-microvolt", .cells([1])),
            ("regulator-suspend-min-microvolt", .cells([1])),
          ])
      ])
    XCTAssertEqual(
      decodeSuspendStates(TreeNode("", [], [duplicateProperty])).failure, .malformedState)
  }

  func testUnknownPropertiesChildrenAndRootStatesAreMalformed() {
    let unknown = suspendRail(
      states: [stateNode("regulator-state-mem", [("regulator-future-state", .empty)])])
    XCTAssertEqual(decodeSuspendStates(TreeNode("", [], [unknown])).failure, .malformedState)

    var nestedState = stateNode("regulator-state-mem", [])
    nestedState.children.append(TreeNode("nested"))
    let nested = suspendRail(states: [nestedState])
    XCTAssertEqual(decodeSuspendStates(TreeNode("", [], [nested])).failure, .malformedState)

    let rootState = TreeNode("", [], [stateNode("regulator-state-mem", [])])
    XCTAssertEqual(decodeSuspendStates(rootState).failure, .malformedState)
  }

  func testMalformedScalarAndBooleanShapesAreMalformed() {
    let scalar = suspendRail(
      states: [
        stateNode("regulator-state-mem", [("regulator-mode", .cells([1, 2]))])
      ])
    XCTAssertEqual(decodeSuspendStates(TreeNode("", [], [scalar])).failure, .malformedState)

    let boolean = suspendRail(
      states: [
        stateNode("regulator-state-mem", [("regulator-on-in-suspend", .cells([1]))])
      ])
    XCTAssertEqual(decodeSuspendStates(TreeNode("", [], [boolean])).failure, .malformedState)
  }

  func testOutputAndDepthCapacityAreExact() {
    let rail = suspendRail(states: [stateNode("regulator-state-mem", [])])
    let tree = TreeNode("", [], [rail])
    XCTAssertEqual(decodeSuspendStates(tree, capacity: 0).failure, .capacity)
    XCTAssertEqual(decodeSuspendStates(tree, scratchCapacity: 2).failure, .capacity)
  }

  func testALateMalformedStateLeavesOutputStorageUntouched() throws {
    let good = suspendRail(
      "good", states: [stateNode("regulator-state-standby", [])])
    let bad = suspendRail(
      "bad", states: [stateNode("regulator-state-mem", [("regulator-mode", .cells([1, 2]))])])
    let tree = TreeNode("", [], [good, bad])
    let blob = flatten(tree)
    let output = UnsafeMutableBufferPointer<DeviceTreeRegulatorSuspendState>.allocate(capacity: 1)
    let scratch = UnsafeMutableBufferPointer<DeviceTreeRegulatorSuspendScanFrame>.allocate(
      capacity: 4)
    scratch.initialize(repeating: DeviceTreeRegulatorSuspendScanFrame())
    defer {
      output.deallocate()
      scratch.deallocate()
    }
    let bytes = UnsafeMutableRawBufferPointer(
      start: output.baseAddress, count: MemoryLayout<DeviceTreeRegulatorSuspendState>.stride)
    bytes.initializeMemory(as: UInt8.self, repeating: 0xa5)
    XCTAssertEqual(
      deviceTreeRegulatorSuspendStates(blob, into: output, scratchNodes: scratch).failure,
      .malformedState)
    XCTAssertEqual(bytes[0], 0xa5)
  }

  /// Suspend-state decoding is two linear passes over the tree, independent of
  /// fixed output capacity and without a scan per regulator.
  func testDecodeScalesWithStates() throws {
    func tree(_ states: Int) -> TreeNode {
      var rails: [TreeNode] = []
      for index in 0..<states {
        rails.append(
          suspendRail(
            "rail\(index)",
            states: [
              stateNode(
                "regulator-state-mem",
                [
                  ("regulator-suspend-min-microvolt", .cells([1_700_000])),
                  ("regulator-suspend-max-microvolt", .cells([1_900_000])),
                ])
            ]))
      }
      return TreeNode("", [], rails)
    }
    func nanosecondsPerState(_ states: Int) throws -> Double {
      let blob = flatten(tree(states))
      let output = UnsafeMutableBufferPointer<DeviceTreeRegulatorSuspendState>.allocate(
        capacity: states)
      let scratch = UnsafeMutableBufferPointer<DeviceTreeRegulatorSuspendScanFrame>.allocate(
        capacity: 4)
      scratch.initialize(repeating: DeviceTreeRegulatorSuspendScanFrame())
      defer {
        output.deallocate()
        scratch.deallocate()
      }
      var best = Double.infinity
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_MONOTONIC, &start)
        let result = deviceTreeRegulatorSuspendStates(blob, into: output, scratchNodes: scratch)
        clock_gettime(CLOCK_MONOTONIC, &end)
        XCTAssertEqual(try result.get(), states)
        let elapsed =
          Double(end.tv_sec - start.tv_sec) * 1e9 + Double(end.tv_nsec - start.tv_nsec)
        best = min(best, elapsed / Double(states))
      }
      return best
    }
    let small = try nanosecondsPerState(64)
    let large = try nanosecondsPerState(4_096)
    print("devicetree regulator suspend states: \(small) ns/state at 64, \(large) at 4,096")
    XCTAssertLessThan(large, max(small, 50) * 8)
  }
}
