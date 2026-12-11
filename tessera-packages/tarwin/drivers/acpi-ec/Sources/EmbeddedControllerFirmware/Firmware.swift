// The embedded controller's part in ACPI firmware (ACPI 6.4 sections 5.2.15
// and 12): the controller's address space behind `EmbeddedControl`
// operation regions, the `_REG` method that tells firmware the space can be
// used, and the `_Qxx` method that serves each event.

import EmbeddedController
import PlatformDevices
import TarwinDeviceKit

/// The embedded controller's operation-region address space.
public let embeddedControlSpace: UInt8 = 3

/// An `AMLHost` that serves `EmbeddedControl` regions from embedded
/// controllers and passes everything else on. A region belongs to the
/// controller in whose scope firmware declares it. A controller firmware
/// needs before enumeration can be attached as its bounded ECDT owner; the
/// driver endpoint replaces that owner only after the early endpoint has
/// been finished. With no attached owner, and again once detached, a region
/// refuses every access.
public final class ECRegionHost: AMLHost {
  private let inner: any AMLHost
  /// Controllers by namespace path, longest path first.
  private var controllers: [(path: String, endpoint: any EmbeddedControllerEndpoint)] = []
  /// SMBus host controllers by namespace path, longest path first. Kept
  /// internal to this module so the SMBus implementation can attach them.
  var smbuses: [(path: String, smbus: any EmbeddedControllerSMBusEndpoint)] = []

  public init(inner: any AMLHost = AMLIsolatedHost()) { self.inner = inner }

  /// Serves the regions below the device at `path` from `endpoint`.
  public func attach(_ path: String, _ endpoint: any EmbeddedControllerEndpoint) {
    detach(path)
    controllers.append((path, endpoint))
    controllers.sort { ($0.path.utf8.count, $0.path) > ($1.path.utf8.count, $1.path) }
  }

  public func detach(_ path: String) { controllers.removeAll { $0.path == path } }

  /// Serves the regions of the controller an ECDT names from its early
  /// endpoint. The table's string is canonicalized (`\_SB.EC0` names the
  /// namespace object `\_SB_.EC0_`). The caller finishes `boot` before the
  /// real driver starts; after that this stale attachment fails closed.
  public func attachBootController(_ boot: ECBootController) {
    attach(boot.resources.namespacePath, boot)
  }

  private func controller(of region: String) -> (any EmbeddedControllerEndpoint)? {
    controllers.first { region.hasPrefix($0.path + ".") }?.endpoint
  }

  public func read(space: UInt8, region: String, address: UInt64, bytes: Int) -> UInt64? {
    guard space == embeddedControlSpace else {
      return inner.read(space: space, region: region, address: address, bytes: bytes)
    }
    guard let controller = controller(of: region), address < 256, (1...8).contains(bytes),
      case .success(let read) = controller.read(offset: UInt8(address), count: bytes),
      read.count == bytes
    else { return nil }
    var value: UInt64 = 0
    for (index, byte) in read.enumerated() { value |= UInt64(byte) << UInt64(index * 8) }
    return value
  }

  public func write(space: UInt8, region: String, address: UInt64, bytes: Int, value: UInt64)
    -> Bool
  {
    guard space == embeddedControlSpace else {
      return inner.write(space: space, region: region, address: address, bytes: bytes, value: value)
    }
    guard let controller = controller(of: region), address < 256, (1...8).contains(bytes) else {
      return false
    }
    let out = (0..<bytes).map { UInt8(truncatingIfNeeded: value >> UInt64($0 * 8)) }
    if case .success = controller.write(offset: UInt8(address), bytes: out) { return true }
    return false
  }

  public func supportsInterface(_ name: [UInt8]) -> Bool { inner.supportsInterface(name) }
  public func table(signature: [UInt8], oemID: [UInt8], oemTableID: [UInt8]) -> [UInt8]? {
    inner.table(signature: signature, oemID: oemID, oemTableID: oemTableID)
  }
  public func readPins(region: String, connection: [UInt8], first: Int, count: Int) -> UInt64? {
    inner.readPins(region: region, connection: connection, first: first, count: count)
  }
  public func writePins(
    region: String, connection: [UInt8], first: Int, count: Int, value: UInt64
  ) -> Bool {
    inner.writePins(
      region: region, connection: connection, first: first, count: count, value: value)
  }
  public func transact(_ transaction: AMLTransaction, buffer: inout [UInt8]) -> Bool {
    guard transaction.space == AMLSpace.smBus else {
      return inner.transact(transaction, buffer: &buffer)
    }
    guard let smbus = smbuses.first(where: { transaction.region.hasPrefix($0.path + ".") })?.smbus
    else { return inner.transact(transaction, buffer: &buffer) }
    return smbus.transact(transaction, buffer: &buffer)
  }
}

extension ACPIPlatform {
  /// The embedded controllers firmware describes, by namespace path.
  public var embeddedControllers: [PlatformNode] {
    inventory.nodes(answeringTo: EmbeddedControllerDriver.hardwareID)
  }

  /// Tells firmware that the address space of the controller at `path` can
  /// be used from now on (`_REG`), or no longer. Firmware that has no
  /// `_REG` is told nothing. What the method notified is followed.
  public func connectEmbeddedController(_ path: String, connected: Bool = true)
    -> ACPIEventOutcome
  {
    let method = path + "._REG"
    guard namespace.kind(of: method) == .method else { return follow() }
    return run(
      method, arguments: [.integer(UInt64(embeddedControlSpace)), .integer(connected ? 1 : 0)])
  }

  /// The method firmware defines for event `number` of the controller at
  /// `path` (`_Qxx`); nil when it defines none.
  public func queryHandler(_ path: String, number: UInt8) -> String? {
    let digits = Array("0123456789ABCDEF".utf8)
    let name = String(
      decoding: [UInt8(ascii: "_"), UInt8(ascii: "Q"), digits[Int(number >> 4)],
        digits[Int(number & 0xf)]], as: UTF8.self)
    let method = path + "." + name
    return namespace.kind(of: method) == .method ? method : nil
  }

  /// Takes the events the controller at `path` raised and runs the method
  /// of each, oldest first. An event firmware has no method for is skipped.
  /// The outcome of each method run, in order.
  public func serveEmbeddedController(
    _ path: String, endpoint: any EmbeddedControllerEndpoint
  ) -> Result<[(number: UInt8, outcome: ACPIEventOutcome)], DriverError> {
    endpoint.takeQueries().map { numbers in
      numbers.compactMap { number in
        queryHandler(path, number: number).map { (number, run($0)) }
      }
    }
  }
}
