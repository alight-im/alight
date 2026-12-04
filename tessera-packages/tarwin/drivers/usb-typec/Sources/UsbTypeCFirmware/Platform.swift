// UCSI as ACPI firmware carries it (UCSI 1.2 appendix, "ACPI data
// structures"): the device `PNP0CA0` has the mailbox in memory and a `_DSM`
// whose function 1 tells the policy manager that a command was written and
// whose function 2 has it bring the mailbox up to date.

import PlatformDevices
import TarwinDeviceKit
import UsbTypeC

/// The mailbox's memory: the register range of the device's slot, mapped.
public protocol UCSIMailboxMemory: Sendable {
  /// The bytes at `offset` from the start of the range; nil outside it.
  func read(offset: Int, count: Int) -> [UInt8]?
  func write(offset: Int, _ bytes: [UInt8]) -> Bool
}

/// The mailbox of the UCSI device at one namespace path. Evaluations must
/// be made where the platform's namespace is used.
public struct ACPIUCSIMailbox: UCSIMailbox, @unchecked Sendable {
  /// 6f8398c2-7ca4-11e4-ad36-631042b5008f as a `_DSM` argument.
  public static let interface: [UInt8] = [
    0xc2, 0x98, 0x83, 0x6f, 0xa4, 0x7c, 0xe4, 0x11, 0xad, 0x36, 0x63, 0x10, 0x42, 0xb5, 0x00, 0x8f,
  ]
  static let write: UInt64 = 1
  static let read: UInt64 = 2

  private let namespace: AMLNamespace
  private let method: String
  private let memory: any UCSIMailboxMemory

  /// Fails when the device's `_DSM` does not offer the interface's two
  /// functions.
  public init?(namespace: AMLNamespace, path: String, memory: any UCSIMailboxMemory) {
    self.namespace = namespace
    self.memory = memory
    method = path + "._DSM"
    guard namespace.kind(of: method) == .method,
      case .success(.buffer(let functions)) = call(0), let offered = functions.first,
      offered & 0x07 == 0x07
    else { return nil }
  }

  private func call(_ function: UInt64) -> Result<AMLValue, AMLError> {
    namespace.evaluate(
      method,
      arguments: [.buffer(Self.interface), .integer(1), .integer(function), .package([])])
  }

  private func run(_ function: UInt64) -> Result<Void, DriverError> {
    switch call(function) {
    case .success: .success(())
    case .failure(.regionRefused(let region)):
      .failure(.hardware(0, "_DSM: region \(region) refused"))
    case .failure(let error): .failure(.firmwareRejected("_DSM failed: \(error)"))
    }
  }

  public func refresh() -> Result<Void, DriverError> { run(Self.read) }
  public func commit() -> Result<Void, DriverError> { run(Self.write) }

  public func load(offset: Int, count: Int) -> Result<[UInt8], DriverError> {
    memory.read(offset: offset, count: count).map { .success($0) }
      ?? .failure(.hardware(0, "the mailbox is smaller than UCSI defines"))
  }

  public func store(offset: Int, _ bytes: [UInt8]) -> Result<Void, DriverError> {
    memory.write(offset: offset, bytes)
      ? .success(()) : .failure(.hardware(0, "the mailbox is smaller than UCSI defines"))
  }
}

extension ACPIPlatform {
  /// The UCSI controllers firmware describes, each with the memory range
  /// of its mailbox: the first its `_CRS` lists.
  public var typeCControllers: [(node: PlatformNode, mailbox: (base: UInt64, length: UInt64)?)] {
    var seen: Set<String> = []
    var found: [(node: PlatformNode, mailbox: (base: UInt64, length: UInt64)?)] = []
    for identity in UCSIDriver.identities {
      for node in inventory.nodes(answeringTo: identity) where seen.insert(node.path).inserted {
        var range: (base: UInt64, length: UInt64)?
        for case .memory(let base, let length) in node.resources {
          range = (base, length)
          break
        }
        found.append((node, range))
      }
    }
    return found
  }

  /// The mailbox of the controller at `path`, for its driver.
  public func typeCMailbox(of path: String, memory: any UCSIMailboxMemory) -> ACPIUCSIMailbox? {
    ACPIUCSIMailbox(namespace: namespace, path: path, memory: memory)
  }
}
