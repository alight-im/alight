// The standard ACPI devices on `drivers/platform`'s namespace: each
// driver's control methods evaluated by the platform's AML interpreter, and
// the notifications firmware issues carried to the driver of the device
// they name.

import ACPIPowerDevices
import PlatformDevices
import TarwinDeviceKit

extension ACPIObject {
  /// An interpreter value as a driver sees it. A reference, an opaque
  /// definition-block handle or an uninitialized element is nothing a
  /// control method is defined to return to a power device.
  public init(_ value: AMLValue) {
    switch value {
    case .integer(let number): self = .integer(number)
    case .string(let characters): self = .text(characters)
    case .buffer(let bytes): self = .buffer(bytes)
    case .package(let elements): self = .package(elements.map(ACPIObject.init))
    case .reference(.name(let path)): self = .reference(path)
    case .uninitialized, .reference, .definitionBlock: self = .none
    }
  }
}

/// The control methods of the device at one namespace path. Evaluations
/// must be made where the platform's namespace is used: the process that
/// owns it serializes them with its own.
public struct ACPINamespaceMethods: ACPIDeviceMethods, @unchecked Sendable {
  private let namespace: AMLNamespace
  public let path: String

  public init(namespace: AMLNamespace, path: String) {
    self.namespace = namespace
    self.path = path
  }

  /// Only the device's own objects: a four-character name, never a path.
  private func object(_ method: String) -> String? {
    let name = Array(method.utf8)
    guard name.count == 4,
      name.allSatisfy({
        $0 == UInt8(ascii: "_") || ($0 >= UInt8(ascii: "A") && $0 <= UInt8(ascii: "Z"))
          || ($0 >= UInt8(ascii: "0") && $0 <= UInt8(ascii: "9"))
      })
    else { return nil }
    return path + "." + method
  }

  public func defines(_ method: String) -> Bool {
    object(method).map { namespace.kind(of: $0) != nil } ?? false
  }

  public func evaluate(_ method: String, _ arguments: [UInt64]) -> Result<ACPIObject, DriverError> {
    evaluateObjects(method, arguments.map { .integer($0) })
  }

  public func evaluateObjects(_ method: String, _ arguments: [ACPIObject]) -> Result<ACPIObject, DriverError> {
    guard let full = object(method), namespace.kind(of: full) != nil else {
      return .failure(.unsupported("firmware does not define \(method)"))
    }
    func aml(_ object: ACPIObject) -> AMLValue? {
      switch object {
      case .integer(let number): return .integer(number)
      case .text(let characters): return .string(characters)
      case .buffer(let bytes): return .buffer(bytes)
      case .package(let elements):
        var converted: [AMLValue] = []
        converted.reserveCapacity(elements.count)
        for element in elements {
          guard let convertedElement = aml(element) else { return nil }
          converted.append(convertedElement)
        }
        return .package(converted)
      case .reference(let path): return .reference(.name(path))
      case .none: return nil
      }
    }
    var converted: [AMLValue] = []
    converted.reserveCapacity(arguments.count)
    for argument in arguments {
      guard let value = aml(argument) else {
        return .failure(.invalidRequest("nothing is not an AML method argument"))
      }
      converted.append(value)
    }
    switch namespace.evaluate(full, arguments: converted) {
    case .success(let value): return .success(ACPIObject(value))
    case .failure(.regionRefused(let region)):
      // The hardware behind the method (an embedded controller, usually)
      // is not there to be asked.
      return .failure(.hardware(0, "\(method): region \(region) refused"))
    case .failure(let error):
      return .failure(.firmwareRejected("\(method) failed: \(error)"))
    }
  }
}

extension ACPIPlatform {
  /// The control methods of the device at `path`, for its driver.
  public func methods(of path: String) -> ACPINamespaceMethods {
    ACPINamespaceMethods(namespace: namespace, path: path)
  }

  /// The standard power devices firmware describes: batteries, power
  /// adapters, power meters, wireless power calibration devices, lids, and
  /// power and sleep buttons.
  public var powerDevices: [PlatformNode] {
    var seen: Set<String> = []
    var found: [PlatformNode] = []
    for identity in ACPIBattery.identities + ACPIAdapter.identities + ACPIPowerMeter.identities
      + ACPIWirelessPowerCalibration.identities + ACPILid.identities + ACPIButton.identities
    {
      for node in inventory.nodes(answeringTo: identity) where seen.insert(node.path).inserted {
        found.append(node)
      }
    }
    return found
  }
}

/// The drivers of the platform's standard ACPI devices by namespace path,
/// so that what firmware notifies reaches the driver of the device named.
/// Finding the driver costs one lookup, however many devices there are.
public struct ACPINotificationRoutes {
  private var routes: [String: @Sendable (UInt64) -> Void] = [:]

  public init() {}

  public mutating func attach<Unit: ACPIPowerUnit>(_ path: String, _ driver: ACPIPowerDriver<Unit>) {
    routes[path] = { driver.notified($0) }
  }

  /// Any other driver of an object firmware notifies (a thermal zone has
  /// no device node of its own kind).
  public mutating func attach(_ path: String, _ handler: @escaping @Sendable (UInt64) -> Void) {
    routes[path] = handler
  }

  public mutating func detach(_ path: String) { routes[path] = nil }

  /// Carries what an event's methods notified to the drivers attached.
  /// The changes no driver here takes (devices added and removed, and
  /// notifications of other devices), in order.
  public func deliver(_ changes: [PlatformChange]) -> [PlatformChange] {
    changes.filter { change in
      switch change {
      case .notified(let path, let value):
        guard let route = routes[path] else { return true }
        route(value)
        return false
      case .wake(let path):
        guard let route = routes[path] else { return true }
        route(2)
        return false
      default: return true
      }
    }
  }
}
