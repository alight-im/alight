import FuzzCore
import TarwinDeviceKit
import USBMassStorage
import UsbHost
import UsbNetwork

/// Malformed-input harness for the descriptors a USB device answers
/// enumeration with (Tarwin sections 25.2 and 30: a device is outside the
/// trusted computing base, and USB is the port anyone can plug into).
///
/// Byte 0 picks the surface, byte 1 the speed the port trained at:
///
///   0  an 18-byte device descriptor for `UsbDeviceDescriptor`
///   1  a configuration descriptor for `parseUsbConfiguration`, and then for
///      everything that reads the same bytes again: `usbFunctionInterfaces`,
///      `UsbNetworkFunction` and the mass storage `BulkInterface`
///   2  the hardware address string of a network function
public enum UsbDescriptorFuzz: FuzzTarget {
  public static let name = "usb-descriptors"
  public static let surface = "usb-device-and-configuration-descriptors"
  public static let maximumInputBytes = 512
  public static let failureVocabulary = [
    "sound-device-refused", "malformed-device-accepted", "device-fields-differ",
    "sound-configuration-refused", "malformed-configuration-accepted",
    "configuration-not-deterministic", "configuration-fields-differ", "interfaces-differ",
    "endpoints-differ", "accepted-endpoint-zero", "accepted-shared-endpoint",
    "accepted-without-default-setting", "accepted-interface-count-differs",
    "required-power-differs", "configuration-selected-over-budget",
    "function-interfaces-differ", "function-interfaces-outside-configuration",
    "network-function-missed", "network-function-interfaces-invalid",
    "network-function-endpoints-invalid", "network-function-idle-setting-has-endpoints",
    "storage-interface-missed", "storage-interface-not-in-configuration",
    "storage-interface-endpoints-invalid", "sound-address-refused", "address-differs",
    "address-not-a-station",
  ]

  public static func seeds() -> [[UInt8]] { UsbSeeds.descriptors() }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let selector = reader.u8() % 3
    let speedByte = reader.u8()
    let modelSpeed = UsbModel.Speed.allCases[Int(speedByte) % UsbModel.Speed.allCases.count]
    let speed = UsbSpeed(rawValue: modelSpeed.rawValue)!
    let bytes = reader.rest()
    switch selector {
    case 0: return device(bytes, modelSpeed, speed)
    case 1: return configuration(bytes, modelSpeed, speed, budget: UInt32(speedByte) * 4)
    default: return address(bytes)
    }
  }

  // MARK: Device descriptor

  static func device(_ bytes: [UInt8], _ modelSpeed: UsbModel.Speed, _ speed: UsbSpeed)
    -> FuzzEvaluation
  {
    var result = FuzzEvaluation(outcome: "device")
    let parsed = UsbDeviceDescriptor(bytes: bytes, speed: speed)
    switch UsbModel.device(bytes, speed: modelSpeed) {
    case .sound:
      result.edge("device:sound:\(modelSpeed)")
      result.require(parsed != nil, "sound-device-refused")
    case .malformed(let why):
      result.edge("device:malformed:\(why)")
      result.require(parsed == nil, "malformed-device-accepted")
    case .undecided(let why):
      result.edge("device:undecided:\(why):\(parsed != nil)")
    }
    guard let parsed else { return result }
    let word = UsbModel.word
    let packet = modelSpeed.isSuper ? 1 << Int(min(bytes[7], 15)) : Int(bytes[7])
    result.require(
      Int(parsed.usbVersion) == word(bytes, 2) && parsed.deviceClass == bytes[4]
        && parsed.deviceSubclass == bytes[5] && parsed.deviceProtocol == bytes[6]
        && Int(parsed.maxPacketZeroBytes) == packet && Int(parsed.vendor) == word(bytes, 8)
        && Int(parsed.product) == word(bytes, 10) && Int(parsed.deviceVersion) == word(bytes, 12)
        && parsed.manufacturerIndex == bytes[14] && parsed.productIndex == bytes[15]
        && parsed.serialNumberIndex == bytes[16] && parsed.configurationCount == bytes[17],
      "device-fields-differ")
    return result
  }

  // MARK: Configuration descriptor

  static func configuration(
    _ bytes: [UInt8], _ modelSpeed: UsbModel.Speed, _ speed: UsbSpeed, budget: UInt32
  ) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "configuration")
    let model = UsbModel.configuration(bytes, speed: modelSpeed)
    var parsed: UsbConfigurationDescription?
    switch parseUsbConfiguration(bytes: bytes, speed: speed) {
    case .success(let value): parsed = value
    case .failure(let error): result.edge("refused:\(label(error))")
    }
    switch model.verdict {
    case .sound:
      result.edge("configuration:sound:\(modelSpeed)")
      result.require(parsed != nil, "sound-configuration-refused")
    case .malformed(let why):
      result.edge("configuration:malformed:\(why)")
      result.require(parsed == nil, "malformed-configuration-accepted")
    case .undecided(let why):
      result.edge("configuration:undecided:\(why):\(parsed != nil)")
    }
    // The storage reader takes the device's bytes directly, whatever the
    // core thought of them.
    storage(bytes, model, coreAccepted: parsed != nil, &result)
    guard let parsed else { return result }
    if case .success(let again) = parseUsbConfiguration(bytes: bytes, speed: speed) {
      result.require(again == parsed, "configuration-not-deterministic")
    } else {
      result.fail("configuration-not-deterministic")
    }
    // A malformed verdict leaves the model without interfaces to compare.
    if case .malformed = model.verdict { return result }
    let interfaces = model.interfaces

    result.require(
      parsed.configurationValue == bytes[5] && parsed.configurationValue != 0
        && parsed.declaredInterfaceCount == bytes[4] && parsed.configurationStringIndex == bytes[6]
        && parsed.selfPowered == (bytes[7] & 0x40 != 0)
        && parsed.remoteWakeup == (bytes[7] & 0x20 != 0) && parsed.encodedMaxPower == bytes[8],
      "configuration-fields-differ")
    let same =
      parsed.interfaces.count == interfaces.count
      && zip(parsed.interfaces, interfaces).allSatisfy { got, want in
        got.number == want.number && got.alternateSetting == want.alternate
          && got.declaredEndpointCount == want.declared && got.interfaceClass == want.interfaceClass
          && got.interfaceSubclass == want.subclass && got.interfaceProtocol == want.interfaceProtocol
      }
    result.require(same, "interfaces-differ")
    if same {
      for (got, want) in zip(parsed.interfaces, interfaces) {
        let equal =
          got.endpoints.count == want.endpoints.count
          && zip(got.endpoints, want.endpoints).allSatisfy { e, w in
            e.address == w.address && e.number == w.address & 15
              && e.isInput == (w.address & 0x80 != 0) && e.transferType.rawValue == w.kind
              && Int(e.maxPacketBytes) == w.packet && e.interval == w.interval
              && (e.companion != nil) == (w.companion != nil)
          }
        result.require(equal, "endpoints-differ")
      }
    }
    var owners: [UInt8: (UInt8, UInt8)] = [:]
    for interface in parsed.interfaces {
      for endpoint in interface.endpoints {
        result.require(endpoint.address & 15 != 0, "accepted-endpoint-zero")
        if let owner = owners[endpoint.address] {
          result.require(
            owner.0 == interface.number && owner.1 != interface.alternateSetting,
            "accepted-shared-endpoint")
        }
        owners[endpoint.address] = (interface.number, interface.alternateSetting)
      }
    }
    let numbers = Set(parsed.interfaces.map(\.number))
    result.require(numbers.count == Int(bytes[4]), "accepted-interface-count-differs")
    for number in numbers {
      result.require(
        parsed.interfaces.contains { $0.number == number && $0.alternateSetting == 0 },
        "accepted-without-default-setting")
    }
    result.edge("interfaces:\(min(parsed.interfaces.count, 5))")
    result.edge("endpoints:\(min(parsed.interfaces.reduce(0) { $0 + $1.endpoints.count }, 6))")

    // Power: the draw is bMaxPower in the unit of the speed (USB 2.0 table
    // 9-10, USB 3.2 table 9-22), and nothing over the budget is selected.
    let draw = UInt32(bytes[8]) * (modelSpeed.isSuper ? 8 : 2)
    result.require(
      usbConfigurationRequiredMilliamps(encodedMaxPower: bytes[8], speed: speed) == draw,
      "required-power-differs")
    if let set = UsbConfigurationSet([parsed], expectedCount: 1) {
      let selected = set.select(speed: speed, availableMilliamps: budget)
      result.edge("selected:\(selected != nil)")
      result.require((selected != nil) == (draw <= budget), "configuration-selected-over-budget")
    }

    // Functions of several interfaces, read from the same bytes.
    for number in numbers.sorted().prefix(8) {
      let members = usbFunctionInterfaces(configurationBytes: bytes, interface: number)
      let all = [UsbModel.Piece(offset: 0, length: 9, type: 2)] + model.pieces
      let expected = UsbModel.functionInterfaces(bytes, pieces: all, interface: number)
      result.require(members == expected, "function-interfaces-differ")
      result.require(
        members.isSubset(of: numbers.union([number])), "function-interfaces-outside-configuration")
      if members.count > 1 { result.edge("function:\(min(members.count, 4))") }
    }
    network(bytes, model, parsed, &result)
    return result
  }

  static func network(
    _ bytes: [UInt8], _ model: UsbModel.Configuration, _ parsed: UsbConfigurationDescription,
    _ result: inout FuzzEvaluation
  ) {
    let functions = UsbNetworkFunction.functions(configuration: parsed, bytes: bytes)
    for interface in model.interfaces where interface.alternate == 0 {
      guard UsbModel.certainNetworkFunction(model, control: interface.number) else { continue }
      result.edge("network:certain")
      result.require(
        functions.contains { $0.controlInterface == interface.number }, "network-function-missed")
    }
    for function in functions {
      result.edge("network:\(function.model):idle:\(function.idleSetting != nil)")
      let control = parsed.interfaces.first {
        $0.number == function.controlInterface && $0.alternateSetting == 0
      }
      let data = parsed.interfaces.first {
        $0.number == function.dataInterface && $0.alternateSetting == function.dataSetting
      }
      result.require(
        control != nil && data != nil && function.controlInterface != function.dataInterface
          && control?.interfaceClass == 2 && function.addressString != 0,
        "network-function-interfaces-invalid")
      var sound = false
      if let data, let control {
        sound =
          data.endpoints.contains(function.bulkIn) && data.endpoints.contains(function.bulkOut)
          && function.bulkIn.isInput && !function.bulkOut.isInput
          && function.bulkIn.transferType == .bulk && function.bulkOut.transferType == .bulk
        if let notification = function.notification {
          sound =
            sound && control.endpoints.contains(notification) && notification.isInput
            && notification.transferType == .interrupt
        }
      }
      result.require(sound, "network-function-endpoints-invalid")
      if let idle = function.idleSetting {
        let setting = parsed.interfaces.first {
          $0.number == function.dataInterface && $0.alternateSetting == idle
        }
        result.require(
          setting?.endpoints.isEmpty == true, "network-function-idle-setting-has-endpoints")
      }
    }
  }

  /// `BulkInterface` for each setting the bytes name, against the model's
  /// reading of the same setting.
  static func storage(
    _ bytes: [UInt8], _ model: UsbModel.Configuration, coreAccepted: Bool,
    _ result: inout FuzzEvaluation
  ) {
    var asked: Set<UInt16> = [0]
    for interface in model.interfaces.prefix(6) {
      asked.insert(UInt16(interface.number) << 8 | UInt16(interface.alternate))
    }
    for key in asked.sorted() {
      let number = UInt8(key >> 8)
      let alternate = UInt8(key & 0xff)
      let found = try? BulkInterface(configuration: bytes, number: number, alternate: alternate)
      let setting = model.interfaces.first { $0.number == number && $0.alternate == alternate }
      let isStorage =
        setting.map { $0.interfaceClass == 8 && $0.subclass == 6 && $0.interfaceProtocol == 0x50 }
        ?? false
      if coreAccepted, let setting, isStorage, setting.endpoints.count == 2,
        setting.endpoints.allSatisfy({ $0.kind == 2 }),
        setting.endpoints.contains(where: { $0.address & 0x80 != 0 }),
        setting.endpoints.contains(where: { $0.address & 0x80 == 0 })
      {
        result.edge("storage:certain")
        result.require(found != nil, "storage-interface-missed")
      }
      guard let found else { continue }
      result.edge("storage:found")
      // An accepted interface is a bulk-only SCSI setting the bytes hold
      // once, and its pipes are bulk endpoints of that setting.
      guard case .malformed = model.verdict else {
        result.require(isStorage && found.number == number, "storage-interface-not-in-configuration")
        let input = setting?.endpoints.first { $0.address == found.input }
        let output = setting?.endpoints.first { $0.address == found.output }
        result.require(
          input?.kind == 2 && output?.kind == 2 && found.input & 0x80 != 0
            && found.output & 0x80 == 0 && found.input & 15 != 0 && found.output & 15 != 0
            && input.map { Int($0.rawPacket) } == found.inputPacket
            && output.map { Int($0.rawPacket) } == found.outputPacket,
          "storage-interface-endpoints-invalid")
        continue
      }
      // The core refuses these bytes; the storage reader may still be
      // handed them by a caller that skipped the core, and then its pipes
      // must at least be two distinct, non-zero endpoints.
      result.require(
        found.input & 0x80 != 0 && found.output & 0x80 == 0 && found.input & 15 != 0
          && found.output & 15 != 0, "storage-interface-endpoints-invalid")
    }
  }

  // MARK: Hardware address

  static func address(_ bytes: [UInt8]) -> FuzzEvaluation {
    var result = FuzzEvaluation(outcome: "address")
    let parsed = usbNetworkAddress(stringDescriptor: bytes)
    // CDC 1.2 section 5.2.3.16 (ECM 5.4): twelve hexadecimal digits in
    // UTF-16, most significant first.
    var expected: [UInt8]? = []
    if bytes.count >= 26, bytes[0] == 26, bytes[1] == 3 {
      for index in 0..<6 {
        var value: UInt8 = 0
        for digit in 0..<2 {
          let at = 2 + 4 * index + 2 * digit
          let unit = bytes[at]
          let nibble: UInt8
          switch unit {
          case 0x30...0x39 where bytes[at + 1] == 0: nibble = unit - 0x30
          case 0x41...0x46 where bytes[at + 1] == 0: nibble = unit - 0x37
          case 0x61...0x66 where bytes[at + 1] == 0: nibble = unit - 0x57
          default:
            expected = nil
            nibble = 0
          }
          value = value << 4 | nibble
        }
        expected?.append(value)
      }
    } else {
      expected = nil
    }
    if let expected, bytes.count == 26, expected[0] & 1 == 0, expected != [0, 0, 0, 0, 0, 0] {
      result.edge("address:sound")
      result.require(parsed != nil, "sound-address-refused")
    }
    if let parsed {
      result.edge("address:accepted")
      result.require(parsed == expected, "address-differs")
      result.require(
        parsed.count == 6 && parsed[0] & 1 == 0 && parsed.contains { $0 != 0 },
        "address-not-a-station")
    } else {
      result.edge("address:refused")
    }
    return result
  }

  static func label(_ error: UsbEnumerationError) -> String {
    let text = "\(error)"
    return String(text.prefix { $0 != "(" })
  }
}
