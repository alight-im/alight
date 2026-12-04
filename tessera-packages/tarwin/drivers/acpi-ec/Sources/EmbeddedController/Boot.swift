// The Embedded Controller Boot Resources Table (`ECDT`) and the carefully
// bounded early owner it describes. Before the namespace exists, firmware
// may already need the controller; after the driver starts, the driver is
// the controller's only owner. `ECBootController` makes that handoff
// explicit instead of letting two endpoints interleave commands on the same
// hardware.

import Synchronization
import TarwinDeviceKit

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
  /// The controller's device path exactly as the table carries it.
  public let path: String
  /// The same device path in the namespace's canonical four-character
  /// segment form (`\_SB_.EC0_`, not the table's usual `\_SB.EC0`).
  public let namespacePath: String

  private static func canonicalNamespacePath(_ path: String) -> String {
    guard path.first == "\\" else { return path }
    var out = "\\"
    var segment = ""
    func appendSegment() {
      guard !segment.isEmpty else { return }
      if segment.count < 4 {
        out += segment + String(repeating: "_", count: 4 - segment.count)
      } else {
        out += segment
      }
    }
    for character in path.dropFirst() {
      if character == "." {
        appendSegment()
        segment.removeAll(keepingCapacity: true)
        out += "."
      } else {
        segment.append(character)
      }
    }
    appendSegment()
    return out
  }

  /// Nil when the table is not a well-formed ECDT.
  public init?(table: [UInt8]) {
    guard table.count >= 66, Array(table[0..<4]) == Array("ECDT".utf8) else { return nil }
    let length = Int(table[4]) | Int(table[5]) << 8 | Int(table[6]) << 16 | Int(table[7]) << 24
    guard length >= 66, length <= table.count,
      table[0..<length].reduce(UInt8(0), &+) == 0
    else { return nil }
    func register(at offset: Int) -> Register? {
      // A Generic Address Structure. The embedded controller's data and
      // status/command registers are byte registers: no bit-field part of a
      // wider register and no word or dword access grouping is meaningful.
      // Access size zero is the table's legacy "undefined" spelling; with an
      // eight-bit register the only possible access is still one byte.
      guard table[offset + 1] == 8, table[offset + 2] == 0, table[offset + 3] <= 1
      else { return nil }
      var address: UInt64 = 0
      for index in 0..<8 { address |= UInt64(table[offset + 4 + index]) << UInt64(index * 8) }
      switch table[offset] {
      case 0: return .memory(address)
      case 1: return address <= 0xffff ? .port(UInt16(address)) : nil
      default: return nil
      }
    }
    guard let command = register(at: 36), let data = register(at: 48), command != data
    else { return nil }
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
    namespacePath = Self.canonicalNamespacePath(path)
  }
}

/// The controller endpoint firmware uses before the driver exists. It owns
/// the ECDT registers exclusively, serves the same bounded byte protocol as
/// the driver, and polls events when they are taken because no event line is
/// bound yet. `finish()` ends that ownership before the driver is started;
/// after it every access fails closed, so a stale attachment cannot
/// interleave with the driver's commands.
public final class ECBootController: EmbeddedControllerEndpoint {
  private struct State: ~Copyable {
    var controller: EmbeddedControllerPorts
    var open = true
  }

  public let resources: ECBootResources
  private let state: Mutex<State>

  private init(resources: ECBootResources, controller: sending EmbeddedControllerPorts) {
    self.resources = resources
    state = Mutex(State(controller: controller))
  }

  public convenience init(
    resources: ECBootResources, data dataRegister: any ECRegisterBackend,
    command commandRegister: any ECRegisterBackend, delay: any ECDelay
  ) throws(DriverError) {
    try self.init(
      resources: resources,
      controller: EmbeddedControllerPorts(
        data: dataRegister, command: commandRegister, delay: delay))
  }

  /// The common system-I/O form of the ECDT. Memory-mapped registers are
  /// supplied as `ECMemoryRegisterBackend` through the designated initializer
  /// because only the process knows how their physical pages are mapped.
  public convenience init(
    resources: ECBootResources, ports: any ECPortBackend, delay: any ECDelay
  ) throws(DriverError) {
    guard case .port(let dataPort) = resources.data,
      case .port(let commandPort) = resources.command
    else { throw .unsupported("ECDT registers are not system I/O ports") }
    try self.init(
      resources: resources,
      data: ECPortRegisterBackend(ports: ports, port: dataPort),
      command: ECPortRegisterBackend(ports: ports, port: commandPort), delay: delay)
  }

  private func exchange<Value>(
    _ state: inout State,
    _ body: (inout EmbeddedControllerPorts) throws(DriverError) -> Value
  ) -> Result<Value, DriverError> {
    do throws(DriverError) {
      return .success(try body(&state.controller))
    } catch {
      if error == .deviceRemoved { state.open = false }
      return .failure(error)
    }
  }

  public func read(offset: UInt8, count: Int) -> Result<[UInt8], DriverError> {
    state.withLock { state in
      guard state.open else { return .failure(.deviceRemoved) }
      return exchange(&state) { controller throws(DriverError) in
        try controller.read(offset: offset, count: count)
      }
    }
  }

  public func write(offset: UInt8, bytes: [UInt8]) -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.open else { return .failure(.deviceRemoved) }
      return exchange(&state) { controller throws(DriverError) in
        try controller.write(offset: offset, bytes: bytes)
      }
    }
  }

  /// Takes the held events after first asking the controller for what it
  /// raised since the last take. There is intentionally no continuous early
  /// event service: the platform evaluates firmware synchronously at this
  /// stage, and unclaimed events remain in the controller for the driver.
  public func takeQueries() -> Result<[UInt8], DriverError> {
    state.withLock { state in
      guard state.open else { return .failure(.deviceRemoved) }
      return exchange(&state) { controller throws(DriverError) in
        _ = try controller.service()
        return controller.takeQueries()
      }
    }
  }

  /// Ends early ownership. The controller is taken out of burst mode when
  /// possible; whether or not that last exchange succeeds, this endpoint is
  /// closed so the real driver can be started as the only subsequent owner.
  /// Repeated calls are harmless because ownership has already ended.
  public func finish() -> Result<Void, DriverError> {
    state.withLock { state in
      guard state.open else { return .success(()) }
      state.open = false
      do throws(DriverError) {
        try state.controller.quiesce()
        return .success(())
      } catch {
        return .failure(error)
      }
    }
  }
}
