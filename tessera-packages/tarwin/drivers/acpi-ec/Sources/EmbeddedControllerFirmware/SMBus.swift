// SMBus operation regions behind an EC-based host controller: discovery of
// the host nodes (`ACPI0001` and `ACPI0005`) and translation of ACPI's
// thirty-four-byte transaction buffer into the controller's register
// protocol (ACPI 6.4 sections 12.9, 12.12 and 13).

import EmbeddedController
import PlatformDevices
import TarwinDeviceKit

extension ACPIPlatform {
  /// The EC-based SMBus host controllers firmware describes, by namespace
  /// path. `ACPI0001` is the SMBus 1.0 host register set and `ACPI0005`
  /// its SMBus 2.0 form; both use the same EC register interface.
  public var embeddedControllerSMBuses: [PlatformNode] {
    var seen: Set<String> = []
    var found: [PlatformNode] = []
    for hid in ["ACPI0001", "ACPI0005"] {
      for node in inventory.nodes(answeringTo: hid) where seen.insert(node.path).inserted {
        found.append(node)
      }
    }
    return found
  }

  /// The `_EC` attributes of the host-controller device at `path`; nil
  /// when firmware does not define `_EC`, defines no integer, or defines a
  /// value outside the word the specification gives it. AML stores the
  /// three-character object's canonical name as `_EC_`.
  public func smbusAttributes(of path: String) -> ECSMBusAttributes? {
    let method = path + "._EC_"
    guard namespace.kind(of: method) != nil,
      case .success(.integer(let value)) = namespace.evaluate(method)
    else { return nil }
    return ECSMBusAttributes(value: value)
  }
}

/// One embedded-controller event after the platform served it. Firmware's
/// `_Qxx` method and an SMBus alarm are independent halves of the same
/// query event: either may be absent, but a completion query often has
/// neither and is then not reported.
public struct EmbeddedControllerServedEvent: Sendable {
  public let number: UInt8
  public let outcome: ACPIEventOutcome?
  public let smbusAlarm: ECSMBusAlarm?

  public init(number: UInt8, outcome: ACPIEventOutcome?, smbusAlarm: ECSMBusAlarm?) {
    self.number = number
    self.outcome = outcome
    self.smbusAlarm = smbusAlarm
  }
}

extension ACPIPlatform {
  /// Takes the events of the controller at `path`, checks each against the
  /// SMBus hosts attached to `regionHost`, and runs firmware's `_Qxx`
  /// method when it exists. An alarm is taken even when firmware also
  /// defines the method: the alarm registers are host state OSPM must
  /// service, while the method is firmware's own consumer of the event.
  /// Events with neither an alarm nor a method (ordinary SMBus completion
  /// notifications) are consumed and omitted.
  public func serveEmbeddedControllerEvents(
    _ path: String, endpoint: any EmbeddedControllerEndpoint, regionHost: ECRegionHost
  ) -> Result<[EmbeddedControllerServedEvent], DriverError> {
    let numbers: [UInt8]
    switch endpoint.takeQueries() {
    case .failure(let error): return .failure(error)
    case .success(let taken): numbers = taken
    }
    var served: [EmbeddedControllerServedEvent] = []
    for number in numbers {
      var alarm: ECSMBusAlarm?
      if let result = regionHost.takeSMBusAlarm(query: number) {
        switch result {
        case .failure(let error): return .failure(error)
        case .success(let taken): alarm = taken
        }
      }
      let outcome = queryHandler(path, number: number).map { run($0) }
      guard alarm != nil || outcome != nil else { continue }
      served.append(
        EmbeddedControllerServedEvent(number: number, outcome: outcome, smbusAlarm: alarm))
    }
    return .success(served)
  }
}

private enum ECSMBusOperationAccess {
  static let quick: UInt8 = 0x02
  static let sendReceive: UInt8 = 0x04
  static let byte: UInt8 = 0x06
  static let word: UInt8 = 0x08
  static let block: UInt8 = 0x0a
  static let process: UInt8 = 0x0c
  static let blockProcess: UInt8 = 0x0d
}

private func smbusBytes(_ buffer: [UInt8], count: Int) -> [UInt8] {
  guard count > 0, buffer.count >= 2 + count else { return [] }
  return Array(buffer[2..<2 + count])
}

extension EmbeddedControllerSMBusEndpoint {
  /// Carries out one ACPI SMBus operation-region transaction. False means
  /// the transaction cannot be served at all (the controller did not answer,
  /// or firmware described a malformed transaction); a transaction the bus
  /// rejects is a true answer with the SMBus status byte set.
  public func transact(_ transaction: AMLTransaction, buffer: inout [UInt8]) -> Bool {
    guard transaction.space == AMLSpace.smBus, buffer.count == 34,
      transaction.command <= 0xffff
    else { return false }
    let encoded = transaction.command
    let address = UInt8(encoded >> 8)
    let command = UInt8(encoded & 0xff)
    guard address < 0x80 else { return false }

    let access = transaction.attribute & 0x7f
    let pec = transaction.attribute & 0x80
    let protocolValue: UInt8
    var commandByte = command
    var outbound: [UInt8] = []
    switch access {
    case ECSMBusOperationAccess.quick:
      // Quick commands use only the virtual register at command value zero.
      guard command == 0 else { return false }
      protocolValue = pec | (transaction.isWrite ? 0x02 : 0x03)
      commandByte = 0
    case ECSMBusOperationAccess.sendReceive:
      guard command == 0 else { return false }
      if transaction.isWrite {
        protocolValue = pec | 0x04
        commandByte = buffer[2]
      } else {
        protocolValue = pec | 0x05
        commandByte = 0
      }
    case ECSMBusOperationAccess.byte:
      protocolValue = pec | (transaction.isWrite ? 0x06 : 0x07)
      if transaction.isWrite { outbound = smbusBytes(buffer, count: 1) }
    case ECSMBusOperationAccess.word:
      protocolValue = pec | (transaction.isWrite ? 0x08 : 0x09)
      if transaction.isWrite { outbound = smbusBytes(buffer, count: 2) }
    case ECSMBusOperationAccess.block:
      protocolValue = pec | (transaction.isWrite ? 0x0a : 0x0b)
      if transaction.isWrite {
        let count = Int(buffer[1])
        guard count <= 32 else { return false }
        outbound = smbusBytes(buffer, count: count)
        guard outbound.count == count else { return false }
      }
    case ECSMBusOperationAccess.process:
      // A process call is atomic in both directions for either field access.
      protocolValue = pec | 0x0c
      outbound = smbusBytes(buffer, count: 2)
      guard outbound.count == 2 else { return false }
    case ECSMBusOperationAccess.blockProcess:
      protocolValue = pec | 0x0d
      let count = Int(buffer[1])
      guard (1...31).contains(count) else { return false }
      outbound = smbusBytes(buffer, count: count)
      guard outbound.count == count else { return false }
    default:
      buffer[0] = ECSMBusStatus.unsupportedProtocol
      buffer[1] = 0
      return true
    }

    let reply: ECSMBusReply
    switch execute(protocol: protocolValue, address: address, command: commandByte, data: outbound) {
    case .failure: return false
    case .success(let answer): reply = answer
    }

    let outputCount: Int
    switch access {
    case ECSMBusOperationAccess.block where !transaction.isWrite, ECSMBusOperationAccess.blockProcess:
      outputCount = min(reply.data.count, 32)
    default:
      outputCount = 0
    }
    buffer[0] = reply.status
    buffer[1] = UInt8(outputCount)
    for index in 2..<34 { buffer[index] = 0 }
    for (index, byte) in reply.data.prefix(32).enumerated() { buffer[2 + index] = byte }
    return true
  }
}

extension ECRegionHost {
  /// Takes the alarm of the attached host whose `_EC` query value is
  /// `query`. The outer nil means no attached host uses that query; the
  /// inner nil means the host's event was completion-only and no alarm was
  /// pending. Completion and alarm events share the query value, so an
  /// alarm check is part of serving every host query.
  public func takeSMBusAlarm(query: UInt8) -> Result<ECSMBusAlarm?, DriverError>? {
    guard let attached = smbuses.first(where: { $0.smbus.query == query }) else { return nil }
    return attached.smbus.takeAlarm().map { taken in
      taken.map { ECSMBusAlarm(path: attached.path, address: $0.address, data: $0.data) }
    }
  }

  /// Serves the SMBus operation regions declared immediately below the
  /// host-controller device at `path` through `smbus`. Longest-path matching
  /// keeps a nested host distinct from the embedded controller or host above
  /// it, exactly as EC regions are matched.
  public func attachSMBus(_ path: String, _ smbus: any EmbeddedControllerSMBusEndpoint) {
    smbuses.removeAll { $0.path == path }
    smbuses.append((path, smbus))
    smbuses.sort { ($0.path.utf8.count, $0.path) > ($1.path.utf8.count, $1.path) }
  }

  public func detachSMBus(_ path: String) {
    smbuses.removeAll { $0.path == path }
  }
}
