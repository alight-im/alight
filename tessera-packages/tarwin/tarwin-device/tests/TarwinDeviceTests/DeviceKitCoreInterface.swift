import XCTest
@testable import TarwinDeviceKit

private struct TestImplementation: Sendable {
  let value: UInt64
}

private struct TestClient: Sendable {
  let value: UInt64
}

private enum TestFamily: DeviceKitFamilyType {
  static let familyName = "TestBus"
  typealias Implementation = TestImplementation
  typealias Client = TestClient
}

private struct TestPower: PowerControl {
  func setPowerState(_ state: NodePowerState) -> Result<Void, DriverError> { .success(()) }
  func setClockEnabled(_ clock: String, _ enabled: Bool) -> Result<Void, DriverError> { .success(()) }
  func setClockRate(_ clock: String, hertz: UInt64) -> Result<Void, DriverError> { .success(()) }
  func setRegulatorEnabled(_ regulator: String, _ enabled: Bool) -> Result<Void, DriverError> {
    .success(())
  }
  func setRegulatorVoltage(_ regulator: String, microvolts: UInt64) -> Result<Void, DriverError> {
    .success(())
  }
  func setResetAsserted(_ reset: String, _ asserted: Bool) -> Result<Void, DriverError> {
    .success(())
  }
}

private struct TestLog: DriverLog {
  func write(level: DeviceKitLogLevel, category: String, message: String) {}
}

private final class ContextBackend: DriverContextBackend, @unchecked Sendable {
  let info = NodeInfo(
    id: 7, stableID: StableNodeID(high: 1, low: 2), name: "device", provider: 0,
    families: [], properties: [:], state: .running, powerState: .on, driver: nil)
  var registeredFamily: String?
  var registeredNode: NodeHandle?
  var registeredImplementationValue: UInt64?
  var connectReturnsWrongType = false
  var connectedFamily: String?
  var dependency: (NodeHandle, DependencyKind)?
  var property: (String, PropertyValue)?
  var unpublished: NodeHandle?

  func node() -> NodeInfo { info }
  func slot() -> DeviceSlotHandle? { DeviceSlotHandle(rawValue: 11) }
  func restartState() -> MemoryObjectHandle { MemoryObjectHandle(rawValue: 12)! }
  func firmware(name: String) -> Result<MemoryObjectHandle, DriverError> {
    name == "fw.bin" ? .success(MemoryObjectHandle(rawValue: 13)!) : .failure(.firmwareMissing(name))
  }
  func publish(child: NodeDescriptionInput) -> Result<NodeHandle, DriverError> {
    .success(NodeHandle(rawValue: 21)!)
  }
  func unpublish(child: NodeHandle) { unpublished = child }
  func setProperty(key: String, value: PropertyValue) { property = (key, value) }
  func register(
    family: String, node: NodeHandle, implementation: any Sendable
  ) -> Result<FamilyEndpoint, DriverError> {
    registeredFamily = family
    registeredNode = node
    registeredImplementationValue = (implementation as? TestImplementation)?.value
    return .success(FamilyEndpoint(rawValue: 31)!)
  }
  func connect(family: String, node: NodeHandle) async -> Result<any Sendable, DriverError> {
    connectedFamily = family
    if connectReturnsWrongType {
      return .success(TestImplementation(value: 99))
    }
    return .success(TestClient(value: 42))
  }
  func declareDependency(on: NodeHandle, kind: DependencyKind) { dependency = (on, kind) }
  func power() -> any PowerControl { TestPower() }
  func log() -> any DriverLog { TestLog() }
}

final class DeviceKitCoreInterfaceTests: XCTestCase {
  func testOpaqueHandlesRejectZeroAndCompareExactly() {
    XCTAssertNil(DeviceSlotHandle(rawValue: 0))
    XCTAssertNil(MemoryObjectHandle(rawValue: 0))
    XCTAssertNil(NodeHandle(rawValue: 0))
    XCTAssertNil(FamilyEndpoint(rawValue: 0))
    XCTAssertEqual(DeviceSlotHandle(rawValue: 4), DeviceSlotHandle(rawValue: 4))
    XCTAssertNotEqual(MemoryObjectHandle(rawValue: 4), MemoryObjectHandle(rawValue: 5))
  }

  func testContextFirmwareRejectsEmptyNameBeforeBackend() {
    let backend = ContextBackend()
    let context = DriverContext(backend: backend)
    guard case .failure(.firmwareMissing(let message)) = context.firmware(name: "") else {
      return XCTFail("empty firmware name must be refused")
    }
    XCTAssertEqual(message, "firmware resource name is empty")
    XCTAssertEqual(context.firmware(name: "fw.bin"), .success(MemoryObjectHandle(rawValue: 13)!))
  }

  func testRegisterPassesExactFamilyNodeAndImplementation() throws {
    let backend = ContextBackend()
    let context = DriverContext(backend: backend)
    let node = NodeHandle(rawValue: 20)!
    let endpoint = context.register(
      node: node, implementation: TestImplementation(value: 77), as: TestFamily.self)
    XCTAssertEqual(endpoint, .success(FamilyEndpoint(rawValue: 31)!))
    XCTAssertEqual(backend.registeredFamily, "TestBus")
    XCTAssertEqual(backend.registeredNode, node)
    XCTAssertEqual(backend.registeredImplementationValue, 77)
  }

  func testConnectReturnsTypedClientAndRejectsWrongType() async {
    let backend = ContextBackend()
    let context = DriverContext(backend: backend)
    let node = NodeHandle(rawValue: 20)!
    let connected = await context.connect(node: node, as: TestFamily.self)
    guard case .success(let client) = connected else {
      return XCTFail("typed connect failed")
    }
    XCTAssertEqual(client.value, 42)
    XCTAssertEqual(backend.connectedFamily, "TestBus")

    backend.connectReturnsWrongType = true
    let wrong = await context.connect(node: node, as: TestFamily.self)
    guard case .failure(.invalidRequest(let message)) = wrong else {
      return XCTFail("wrong endpoint type was accepted")
    }
    XCTAssertEqual(message, "manager returned the wrong family client type")
  }

  func testContextForwardsPublicationPropertiesAndDependencies() {
    let backend = ContextBackend()
    let context = DriverContext(backend: backend)
    let child = NodeHandle(rawValue: 21)!
    let description = NodeDescriptionInput(
      name: "child", busLocalAddress: [3], properties: ["dt.compatible": .string("test")])
    XCTAssertEqual(context.publish(child: description), .success(child))
    context.unpublish(child: child)
    XCTAssertEqual(backend.unpublished, child)
    context.setProperty(key: "storage.model", value: .string("disk"))
    XCTAssertEqual(backend.property?.0, "storage.model")
    XCTAssertEqual(backend.property?.1, .string("disk"))
    context.declareDependency(on: child, kind: .clock)
    XCTAssertEqual(backend.dependency?.0, child)
    XCTAssertEqual(backend.dependency?.1, .clock)
  }

  func testRestartInfoCarriesOrdinalFailureAndOptionalState() {
    let state = MemoryObjectHandle(rawValue: 91)!
    let restart = RestartInfo(count: 3, lastFailure: "watchdog", state: state)
    XCTAssertEqual(restart.count, 3)
    XCTAssertEqual(restart.lastFailure, "watchdog")
    XCTAssertEqual(restart.state, state)
    XCTAssertNil(RestartInfo(count: 0, lastFailure: "", state: nil).state)
  }
}
