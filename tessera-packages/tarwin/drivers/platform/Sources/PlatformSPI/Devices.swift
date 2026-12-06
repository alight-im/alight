// SPI device connections in the registry-composed platform inventory.
// Firmware describes a device's place on the bus by the controller's
// firmware path, chip select, frame width, clock form and highest clock;
// DeviceKit connects by registry node. This index joins those names once
// and scopes the controller implementation to exactly the device firmware
// assigned, never to a target the consumer chooses for itself.

import PlatformDevices
import SPIBus

/// One SPI device connection as firmware assigns it to a consumer, with
/// the registry node of the controller whose bus it is on.
public struct PlatformSPIDevice: Equatable, Sendable {
  public let consumerNode: UInt64
  public let controllerNode: UInt64
  public let controllerPath: String
  /// The chip select, width, clock mode, polarity and maximum clock
  /// firmware gave the device.
  public let target: SPITarget

  public init(
    consumerNode: UInt64, controllerNode: UInt64, controllerPath: String, target: SPITarget
  ) {
    self.consumerNode = consumerNode
    self.controllerNode = controllerNode
    self.controllerPath = controllerPath
    self.target = target
  }
}

public enum PlatformSPIRefusal: Error, Equatable, Sendable {
  /// The consumer registry node has no bound platform description.
  case unknownConsumer
  /// Firmware names an SPI controller path that is not a bound platform node.
  case unknownController(String)
  /// The registry node presented as the controller is not a bound platform
  /// node, so there is no firmware evidence that it is the controller.
  case controllerNotInRegistry(UInt64)
  /// Firmware carried bus facts the SPI family cannot represent exactly.
  /// The resource is refused rather than narrowed silently.
  case invalidTarget(
    chipSelect: UInt16, dataBits: UInt8, hertz: UInt32,
    clockPhase: PlatformSpiClockPhase, clockPolarity: PlatformSpiClockPolarity,
    devicePolarity: PlatformSpiDevicePolarity)
  /// Firmware described a three-wire device. Tarwin's SPI family is a
  /// full-duplex contract, so it cannot represent that device without a
  /// half-duplex extension and must not pretend that it can.
  case unsupportedThreeWire(chipSelect: UInt16)
  /// The consumer has no SPI device connection on the controller it
  /// connected to.
  case noDevice
  /// More than one of the consumer's SPI devices is on the same controller;
  /// an undiscriminated family connection cannot choose one.
  case ambiguousDevice
}

/// The indexed SPI view of a platform binding. Construction costs one
/// entry per bound node; each lookup is by consumer node, controller node
/// or exact firmware path and never walks unrelated devices.
public struct PlatformSPIRegistry: Sendable {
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

  /// The registry node of the controller firmware names at `path`, when
  /// the kernel registry and the firmware inventory both have it.
  public func controllerNode(forFirmwarePath path: String) -> UInt64? {
    controllersByPath[path]
  }

  private static func mode(
    phase: PlatformSpiClockPhase, polarity: PlatformSpiClockPolarity
  ) -> SPIMode {
    switch (polarity, phase) {
    case (.startsLow, .first): return .mode0
    case (.startsLow, .second): return .mode1
    case (.startsHigh, .first): return .mode2
    case (.startsHigh, .second): return .mode3
    }
  }

  private func device(
    _ resource: PlatformResource, consumer consumerNode: UInt64
  ) -> Result<PlatformSPIDevice?, PlatformSPIRefusal> {
    guard case .spi(
      let controllerPath, let chipSelect, let wireMode, let devicePolarity, let dataBits,
      let clockPhase, let clockPolarity, let hertz) = resource
    else { return .success(nil) }
    guard let controllerNode = controllersByPath[controllerPath] else {
      return .failure(.unknownController(controllerPath))
    }
    guard wireMode == .fourWire else {
      return .failure(.unsupportedThreeWire(chipSelect: chipSelect))
    }
    let polarity: SPIChipSelectPolarity = devicePolarity == .activeHigh ? .activeHigh : .activeLow
    guard let target = SPITarget(
      chipSelect: chipSelect, frameBits: dataBits,
      mode: Self.mode(phase: clockPhase, polarity: clockPolarity), hertz: hertz,
      chipSelectPolarity: polarity)
    else {
      return .failure(
        .invalidTarget(
          chipSelect: chipSelect, dataBits: dataBits, hertz: hertz, clockPhase: clockPhase,
          clockPolarity: clockPolarity, devicePolarity: devicePolarity))
    }
    return .success(
      PlatformSPIDevice(
        consumerNode: consumerNode, controllerNode: controllerNode,
        controllerPath: controllerPath, target: target))
  }

  /// Every SPI device connection firmware assigns to `consumerNode`, in
  /// resource order. A controller path that does not join to the registry
  /// refuses the list rather than silently dropping firmware evidence.
  public func devices(of consumerNode: UInt64) -> Result<[PlatformSPIDevice], PlatformSPIRefusal> {
    guard let consumer = nodes[consumerNode] else { return .failure(.unknownConsumer) }
    var devices: [PlatformSPIDevice] = []
    for resource in consumer.resources {
      switch device(resource, consumer: consumerNode) {
      case .success(let device?): devices.append(device)
      case .success(nil): break
      case .failure(let refusal): return .failure(refusal)
      }
    }
    return .success(devices)
  }

  /// The one SPI device connection through which `consumerNode` may
  /// connect to `controllerNode`. A connection has no further
  /// discriminator, so zero and multiple matching devices are both refused
  /// instead of guessed. Firmware evidence of an SPI controller that joins
  /// to no bound node is still refused even when that connection belongs
  /// to another controller.
  public func device(
    of consumerNode: UInt64, on controllerNode: UInt64
  ) -> Result<PlatformSPIDevice, PlatformSPIRefusal> {
    guard nodes[consumerNode] != nil else { return .failure(.unknownConsumer) }
    guard controllerNodes.contains(controllerNode) else {
      return .failure(.controllerNotInRegistry(controllerNode))
    }
    let all: [PlatformSPIDevice]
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
  /// caller remains responsible for passing the implementation of that
  /// node; this composition only ensures that the consumer cannot widen
  /// the chip select, width, mode, polarity or clock evidence.
  public func scopedDevice(
    for device: PlatformSPIDevice, controller implementation: any SPIController
  ) -> SPIScopedDevice {
    SPIScopedDevice(controller: implementation, target: device.target)
  }
}
