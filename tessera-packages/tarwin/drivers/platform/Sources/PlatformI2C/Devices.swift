// I2C device connections in the registry-composed platform inventory.
// Firmware describes a device's place on a bus by the controller's firmware
// path, an address and a speed; DeviceKit connects by registry node. This
// index joins those two names once, then answers the exact endpoint a
// consumer's `connect` may be scoped to without scanning the machine.

import I2CBus
import PlatformDevices

/// One I2C device connection as firmware assigns it to a consumer, with the
/// registry node of the controller whose bus it is on.
public struct PlatformI2CDevice: Equatable, Sendable {
  public let consumerNode: UInt64
  public let controllerNode: UInt64
  public let controllerPath: String
  /// The address and speed firmware gave the device.
  public let target: I2CTarget

  public init(
    consumerNode: UInt64, controllerNode: UInt64, controllerPath: String, target: I2CTarget
  ) {
    self.consumerNode = consumerNode
    self.controllerNode = controllerNode
    self.controllerPath = controllerPath
    self.target = target
  }
}

public enum PlatformI2CRefusal: Error, Equatable, Sendable {
  /// The consumer registry node has no bound platform description.
  case unknownConsumer
  /// Firmware names an I2C controller path that is not a bound platform node.
  case unknownController(String)
  /// The registry node presented as the controller is not a bound platform
  /// node, so there is no firmware evidence that it is the controller.
  case controllerNotInRegistry(UInt64)
  /// Firmware carried an I2C address or speed the bus contract cannot
  /// represent. Well-formed device-tree and ACPI input is already validated;
  /// this is defense in depth for a malformed inventory assembled elsewhere.
  case invalidTarget(address: UInt16, tenBit: Bool, hertz: UInt32)
  /// The consumer has no I2C device connection on the controller it
  /// connected to.
  case noDevice
  /// More than one of the consumer's I2C devices is on the same controller;
  /// an undiscriminated family connection cannot choose one.
  case ambiguousDevice
}

/// The indexed I2C view of a platform binding. Construction costs one entry
/// per bound node; each lookup is by consumer node, controller node or exact
/// firmware path and never walks unrelated devices.
public struct PlatformI2CRegistry: Sendable {
  private let nodes: [UInt64: PlatformNode]
  private let controllersByPath: [String: UInt64]
  private let controllerNodes: Set<UInt64>

  public init(binding: PlatformBinding) {
    nodes = binding.nodes
    var controllers: [String: UInt64] = [:]
    controllers.reserveCapacity(binding.nodes.count)
    for (node, description) in binding.nodes {
      controllers[description.path] = node
    }
    controllersByPath = controllers
    controllerNodes = Set(binding.nodes.keys)
  }

  /// The registry node of the controller firmware names at `path`, when the
  /// kernel registry and the firmware inventory both have it.
  public func controllerNode(forFirmwarePath path: String) -> UInt64? {
    controllersByPath[path]
  }

  private func device(
    _ resource: PlatformResource, consumer consumerNode: UInt64
  ) -> Result<PlatformI2CDevice?, PlatformI2CRefusal> {
    guard case .i2c(let controllerPath, let address, let tenBit, let hertz) = resource else {
      return .success(nil)
    }
    guard let controllerNode = controllersByPath[controllerPath] else {
      return .failure(.unknownController(controllerPath))
    }
    guard let target = I2CTarget(address: address, tenBit: tenBit, hertz: hertz) else {
      return .failure(.invalidTarget(address: address, tenBit: tenBit, hertz: hertz))
    }
    return .success(
      PlatformI2CDevice(
        consumerNode: consumerNode, controllerNode: controllerNode,
        controllerPath: controllerPath, target: target))
  }

  /// Every I2C device connection firmware assigns to `consumerNode`, in
  /// resource order. A controller path that does not join to the registry
  /// refuses the list rather than silently dropping firmware evidence.
  public func devices(of consumerNode: UInt64) -> Result<[PlatformI2CDevice], PlatformI2CRefusal> {
    guard let consumer = nodes[consumerNode] else { return .failure(.unknownConsumer) }
    var devices: [PlatformI2CDevice] = []
    for resource in consumer.resources {
      switch device(resource, consumer: consumerNode) {
      case .success(let device?): devices.append(device)
      case .success(nil): break
      case .failure(let refusal): return .failure(refusal)
      }
    }
    return .success(devices)
  }

  /// The one I2C device connection through which `consumerNode` may connect
  /// to `controllerNode`. A connection has no further discriminator, so zero
  /// and multiple matching devices are both refused instead of guessed.
  /// Firmware evidence of an I2C controller that joins to no bound node is
  /// still refused even when that connection belongs to another controller.
  public func device(
    of consumerNode: UInt64, on controllerNode: UInt64
  ) -> Result<PlatformI2CDevice, PlatformI2CRefusal> {
    guard nodes[consumerNode] != nil else { return .failure(.unknownConsumer) }
    guard controllerNodes.contains(controllerNode) else {
      return .failure(.controllerNotInRegistry(controllerNode))
    }
    let all: [PlatformI2CDevice]
    switch devices(of: consumerNode) {
    case .failure(let refusal): return .failure(refusal)
    case .success(let devices): all = devices
    }
    let matches = all.filter { $0.controllerNode == controllerNode }
    guard let only = matches.first, matches.count == 1 else {
      return .failure(matches.isEmpty ? .noDevice : .ambiguousDevice)
    }
    return .success(only)
  }

  /// Scopes the controller implementation the manager returned for
  /// `device.controllerNode` to exactly the target firmware assigned. The
  /// caller remains responsible for passing the implementation of that node.
  public func scopedDevice(
    for device: PlatformI2CDevice, controller implementation: any I2CController
  ) -> I2CScopedDevice {
    I2CScopedDevice(controller: implementation, target: device.target)
  }
}
