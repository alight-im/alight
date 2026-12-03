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
/// controller in whose scope firmware declares it. The namespace is loaded
/// and enumerated before any driver runs, so controllers are attached
/// afterwards, each when its driver has started; until then, and again once
/// detached, its regions refuse every access.
public final class ECRegionHost: AMLHost {
  private let inner: any AMLHost
  /// Controllers by namespace path, longest path first.
  private var controllers: [(path: String, endpoint: any EmbeddedControllerEndpoint)] = []

  public init(inner: any AMLHost = AMLIsolatedHost()) { self.inner = inner }

  /// Serves the regions below the device at `path` from `endpoint`.
  public func attach(_ path: String, _ endpoint: any EmbeddedControllerEndpoint) {
    detach(path)
    controllers.append((path, endpoint))
    controllers.sort { ($0.path.utf8.count, $0.path) > ($1.path.utf8.count, $1.path) }
  }

  public func detach(_ path: String) { controllers.removeAll { $0.path == path } }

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
    inner.transact(transaction, buffer: &buffer)
  }
}

/// The Embedded Controller Boot Resources Table (`ECDT`): where the
/// controller is, for firmware that uses it before the namespace has been
/// enumerated.
public struct ECBootResources: Equatable, Sendable {
  public enum Register: Equatable, Sendable {
    case port(UInt16)
    case memory(UInt64)
  }
  public let command: Register
  public let data: Register
  public let uid: UInt32
  /// The general-purpose event the controller raises.
  public let event: UInt8
  /// The controller's device in the namespace.
  public let path: String

  /// Nil when the table is not a well-formed ECDT.
  public init?(table: [UInt8]) {
    guard table.count >= 66, Array(table[0..<4]) == Array("ECDT".utf8) else { return nil }
    let length = Int(table[4]) | Int(table[5]) << 8 | Int(table[6]) << 16 | Int(table[7]) << 24
    guard length >= 66, length <= table.count,
      table[0..<length].reduce(UInt8(0), &+) == 0
    else { return nil }
    func register(at offset: Int) -> Register? {
      var address: UInt64 = 0
      for index in 0..<8 { address |= UInt64(table[offset + 4 + index]) << UInt64(index * 8) }
      switch table[offset] {
      case 0: return .memory(address)
      case 1: return address <= 0xffff ? .port(UInt16(address)) : nil
      default: return nil
      }
    }
    guard let command = register(at: 36), let data = register(at: 48) else { return nil }
    self.command = command
    self.data = data
    uid = UInt32(table[60]) | UInt32(table[61]) << 8 | UInt32(table[62]) << 16
      | UInt32(table[63]) << 24
    event = table[64]
    // The name is a null-terminated string; one that is not ends the table.
    let name = table[65..<length]
    guard let end = name.firstIndex(of: 0), end > name.startIndex,
      name[..<end].allSatisfy({ $0 >= 0x20 && $0 < 0x7f })
    else { return nil }
    path = String(decoding: name[..<end], as: UTF8.self)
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
