// The flattened device-tree description of SCMI pin-control states. A
// `protocol@19` node is the pin controller; each direct `-pins` child is one
// state in the generic pin-control binding. The state names pins, groups and
// functions by the strings the platform gives the resources; `SCMIPlatform`
// resolves those names to protocol numbers when the driver starts.

import PlatformServices

public enum SCMIPinControlTreeRefusal: Error, Equatable, Sendable {
  case notADeviceTree
  case malformed(at: Int)
  /// No node at the path.
  case noSuchNode
  /// The node exists, but is not the pin-control protocol node.
  case notPinControlProtocol(String)
  /// A state's property is not what the binding says; the state's name and
  /// the property.
  case badState(String, String)
  /// A state uses a generic pin-control property the PinControl family has no
  /// representation for. Refusing is safer than silently applying only part
  /// of the state's electrical evidence.
  case unsupportedStateProperty(String, String)
  case tooLarge
}

private enum PinTreeLimits {
  static let depth = 64
  static let states = 1 << 16
  static let propertiesPerState = 256
}

private enum PinTreeToken {
  static let beginNode: UInt32 = 1
  static let endNode: UInt32 = 2
  static let property: UInt32 = 3
  static let nop: UInt32 = 4
  static let end: UInt32 = 9
}

private struct PinTreeReader {
  let blob: [UInt8]
  let structureStart: Int
  let structureEnd: Int
  let stringsStart: Int
  let stringsEnd: Int
  var at: Int

  static func word(_ blob: [UInt8], _ at: Int) -> UInt32? {
    guard at >= 0, at + 4 <= blob.count else { return nil }
    return UInt32(blob[at]) << 24 | UInt32(blob[at + 1]) << 16 | UInt32(blob[at + 2]) << 8
      | UInt32(blob[at + 3])
  }

  private static func aligned(_ offset: Int) -> Int? {
    guard offset <= Int.max - 3 else { return nil }
    return (offset + 3) & ~3
  }

  mutating func readWord() throws(SCMIPinControlTreeRefusal) -> UInt32 {
    guard at >= structureStart, at + 4 <= structureEnd, let value = Self.word(blob, at) else {
      throw .malformed(at: at)
    }
    at += 4
    return value
  }

  /// Reads a null-terminated name in the structure block and moves past its
  /// padding. The root's name is empty.
  mutating func readNodeName() throws(SCMIPinControlTreeRefusal) -> [UInt8] {
    var name: [UInt8] = []
    while true {
      guard at < structureEnd else { throw .malformed(at: at) }
      let byte = blob[at]
      at += 1
      if byte == 0 { break }
      guard name.count < 255 else { throw .tooLarge }
      name.append(byte)
    }
    guard let aligned = Self.aligned(at), aligned <= structureEnd else { throw .malformed(at: at) }
    at = aligned
    return name
  }

  mutating func readPropertyHeader() throws(SCMIPinControlTreeRefusal) -> (length: Int, name: UInt32) {
    guard let lengthWord = Self.word(blob, at), let name = Self.word(blob, at + 4),
      at + 8 <= structureEnd
    else { throw .malformed(at: at) }
    at += 8
    return (Int(lengthWord), name)
  }

  mutating func readPropertyValue(length: Int) throws(SCMIPinControlTreeRefusal) -> [UInt8] {
    guard length >= 0, at + length <= structureEnd, let end = Self.aligned(at + length),
      end <= structureEnd
    else { throw .malformed(at: at) }
    let value = Array(blob[at..<at + length])
    at = end
    return value
  }

  mutating func skipPropertyValue(length: Int) throws(SCMIPinControlTreeRefusal) {
    guard length >= 0, at + length <= structureEnd, let end = Self.aligned(at + length),
      end <= structureEnd
    else { throw .malformed(at: at) }
    at = end
  }

  func propertyName(_ offset: UInt32) throws(SCMIPinControlTreeRefusal) -> String {
    var at = stringsStart + Int(offset)
    guard at >= stringsStart, at < stringsEnd else { throw .malformed(at: stringsStart) }
    var bytes: [UInt8] = []
    while true {
      guard at < stringsEnd else { throw .malformed(at: at) }
      let byte = blob[at]
      at += 1
      if byte == 0 { break }
      guard bytes.count < 255 else { throw .tooLarge }
      bytes.append(byte)
    }
    guard let name = String(validating: bytes, as: UTF8.self) else {
      throw .malformed(at: stringsStart + Int(offset))
    }
    return name
  }
}

private func pinTreeStringList(
  _ value: [UInt8], state: String, property: String
) -> Result<[String], SCMIPinControlTreeRefusal> {
  guard !value.isEmpty, value.last == 0 else { return .failure(.badState(state, property)) }
  var strings: [String] = []
  var start = 0
  for index in value.indices where value[index] == 0 {
    guard index > start, let string = String(validating: value[start..<index], as: UTF8.self) else {
      return .failure(.badState(state, property))
    }
    strings.append(string)
    start = index + 1
  }
  guard start == value.count else { return .failure(.badState(state, property)) }
  return .success(strings)
}

private func pinTreeString(
  _ value: [UInt8], state: String, property: String
) -> Result<String, SCMIPinControlTreeRefusal> {
  switch pinTreeStringList(value, state: state, property: property) {
  case .failure(let refusal): return .failure(refusal)
  case .success(let strings):
    guard strings.count == 1 else { return .failure(.badState(state, property)) }
    return .success(strings[0])
  }
}

private func pinTreeWord(
  _ value: [UInt8], state: String, property: String
) -> Result<UInt32, SCMIPinControlTreeRefusal> {
  guard value.count == 4, let word = PinTreeReader.word(value, 0) else {
    return .failure(.badState(state, property))
  }
  return .success(word)
}

/// Whether a boolean-or-uint32 pin configuration property is active. The
/// boolean form has no value; in the numeric form zero is the inactive flag.
private func pinTreeActive(
  _ value: [UInt8], state: String, property: String
) -> Result<Bool, SCMIPinControlTreeRefusal> {
  if value.isEmpty { return .success(true) }
  switch pinTreeWord(value, state: state, property: property) {
  case .failure(let refusal): return .failure(refusal)
  case .success(let word): return .success(word != 0)
  }
}

/// Reads one flattened device tree's `protocol@19` node at `path` (for
/// example `/firmware/scmi/protocol@19`). The tree is firmware's and not
/// trusted: malformed structure, malformed state properties and properties
/// the family cannot apply are refused rather than guessed. Costs one pass
/// over the tree up to the end of the protocol node.
public func scmiPinControlDescription(
  deviceTree blob: [UInt8], path: String
) -> Result<SCMIPinControlDescription, SCMIPinControlTreeRefusal> {
  guard blob.count >= 40, PinTreeReader.word(blob, 0) == 0xd00d_feed else {
    return .failure(.notADeviceTree)
  }
  guard let totalWord = PinTreeReader.word(blob, 4), let structureWord = PinTreeReader.word(blob, 8),
    let stringsWord = PinTreeReader.word(blob, 12), let stringsSizeWord = PinTreeReader.word(blob, 32),
    let structureSizeWord = PinTreeReader.word(blob, 36)
  else { return .failure(.malformed(at: 0)) }
  let total = Int(totalWord), structureStart = Int(structureWord), stringsStart = Int(stringsWord)
  let structureSize = Int(structureSizeWord), stringsSize = Int(stringsSizeWord)
  guard total <= blob.count, structureStart % 4 == 0,
    UInt64(structureStart) + UInt64(structureSize) <= UInt64(total),
    UInt64(stringsStart) + UInt64(stringsSize) <= UInt64(total)
  else { return .failure(.malformed(at: 4)) }
  var reader = PinTreeReader(
    blob: blob, structureStart: structureStart, structureEnd: structureStart + structureSize,
    stringsStart: stringsStart, stringsEnd: stringsStart + stringsSize, at: structureStart)

  guard path.hasPrefix("/") else { return .failure(.noSuchNode) }
  let components = path.split(separator: "/", omittingEmptySubsequences: true).map { Array($0.utf8) }
  guard !components.isEmpty else { return .failure(.noSuchNode) }

  func parseState(_ nameBytes: [UInt8]) throws(SCMIPinControlTreeRefusal)
    -> SCMIPinControlStateDescription?
  {
    guard let name = String(validating: nameBytes, as: UTF8.self) else {
      throw .badState(String(decoding: nameBytes, as: UTF8.self), "name")
    }
    var properties: [String: [UInt8]] = [:]
    while true {
      switch try reader.readWord() {
      case PinTreeToken.property:
        guard properties.count < PinTreeLimits.propertiesPerState else { throw .tooLarge }
        let header = try reader.readPropertyHeader()
        let property = try reader.propertyName(header.name)
        let value = try reader.readPropertyValue(length: header.length)
        guard properties[property] == nil else { throw .badState(name, property) }
        properties[property] = value
      case PinTreeToken.beginNode:
        // The SCMI binding's state nodes carry the generic properties
        // directly; nested mux nodes are not a shape it defines.
        throw .badState(name, "child")
      case PinTreeToken.endNode:
        if let status = properties["status"] {
          switch pinTreeString(status, state: name, property: "status") {
          case .failure(let refusal): throw refusal
          case .success(let status):
            if status == "disabled" { return nil }
            guard status == "okay" else { throw .badState(name, "status") }
          }
        }
        return try makeState(name, properties)
      case PinTreeToken.nop:
        continue
      case PinTreeToken.end:
        throw .malformed(at: reader.at)
      default:
        throw .malformed(at: reader.at - 4)
      }
    }
  }

  func unsupportedConfiguration(
    _ name: String, _ properties: [String: [UInt8]]
  ) throws(SCMIPinControlTreeRefusal) {
    // These are generic pinmux or pinconf properties with no representation
    // in the PinControl family. Applying the rest of the state while dropping
    // one of them would not be the firmware-described state.
    let unsupported = [
      "bias-bus-hold", "bias-high-impedance", "bias-pull-pin-default", "drive-open-drain",
      "drive-open-source", "drive-push-pull", "input-debounce", "input-debounce-ns",
      "input-disable", "input-enable", "input-schmitt-microvolt", "input-threshold-voltage-microvolt",
      "low-power-mode", "output-disable", "output-enable", "output-high", "output-impedance-ohms",
      "output-low", "pinmux", "pinctrl-pin-array", "power-source", "skew-delay",
      "skew-delay-input-ps", "skew-delay-output-ps", "sleep-hardware-state",
    ]
    for property in unsupported where properties[property] != nil {
      throw .unsupportedStateProperty(name, property)
    }
  }

  func boolean(
    _ property: String, _ name: String, _ properties: [String: [UInt8]]
  ) throws(SCMIPinControlTreeRefusal) -> Bool {
    guard let value = properties[property] else { return false }
    guard value.isEmpty else { throw .badState(name, property) }
    return true
  }

  func makeState(
    _ name: String, _ properties: [String: [UInt8]]
  ) throws(SCMIPinControlTreeRefusal) -> SCMIPinControlStateDescription {
    try unsupportedConfiguration(name, properties)
    var pins: [String] = []
    if let value = properties["pins"] {
      switch pinTreeStringList(value, state: name, property: "pins") {
      case .failure(let refusal): throw refusal
      case .success(let decoded): pins = decoded
      }
    }
    var groups: [String] = []
    if let value = properties["groups"] {
      switch pinTreeStringList(value, state: name, property: "groups") {
      case .failure(let refusal): throw refusal
      case .success(let decoded): groups = decoded
      }
    }
    guard !pins.isEmpty || !groups.isEmpty else { throw .badState(name, "pins") }
    var function: String?
    if let value = properties["function"] {
      switch pinTreeString(value, state: name, property: "function") {
      case .failure(let refusal): throw refusal
      case .success(let decoded): function = decoded
      }
    }
    var handle: UInt32?
    if let value = properties["phandle"] {
      switch pinTreeWord(value, state: name, property: "phandle") {
      case .failure(let refusal): throw refusal
      case .success(let decoded): handle = decoded
      }
    }

    var configuration = PinConfiguration()
    var activeBias: (bias: PinBias, property: String)?
    for (property, bias) in [
      ("bias-disable", PinBias.none), ("bias-pull-up", PinBias.pullUp),
      ("bias-pull-down", PinBias.pullDown),
    ] {
      guard let value = properties[property] else { continue }
      var active = false
      if value.isEmpty {
        active = true
      } else {
        switch pinTreeWord(value, state: name, property: property) {
        case .failure(let refusal): throw refusal
        case .success(let word):
          // Zero is the inactive flag. One is the boolean active value;
          // larger pull values carry a strength the family cannot represent.
          if word == 1, property != "bias-disable" {
            active = true
          } else if word != 0 {
            if property == "bias-disable" { throw .badState(name, property) }
            throw .unsupportedStateProperty(name, property)
          }
        }
      }
      guard active else { continue }
      guard activeBias == nil else { throw .badState(name, property) }
      activeBias = (bias, property)
    }
    if let activeBias {
      // Optional chaining erases the distinction between a missing bias and
      // the bias enum's own `none` case.
      configuration.bias = activeBias.bias
    }

    let schmittEnable = try boolean("input-schmitt-enable", name, properties)
    let schmittDisable = try boolean("input-schmitt-disable", name, properties)
    guard !(schmittEnable && schmittDisable) else { throw .badState(name, "input-schmitt-enable") }
    if schmittEnable { configuration.inputSchmitt = true }
    if schmittDisable { configuration.inputSchmitt = false }

    var driveStrength: UInt32?
    if let value = properties["drive-strength"] {
      switch pinTreeWord(value, state: name, property: "drive-strength") {
      case .failure(let refusal): throw refusal
      case .success(let milliamperes):
        guard milliamperes <= UInt32.max / 1000 else { throw .badState(name, "drive-strength") }
        driveStrength = milliamperes * 1000
      }
    }
    if let value = properties["drive-strength-microamp"] {
      guard driveStrength == nil else { throw .badState(name, "drive-strength-microamp") }
      switch pinTreeWord(value, state: name, property: "drive-strength-microamp") {
      case .failure(let refusal): throw refusal
      case .success(let microamperes): driveStrength = microamperes
      }
    }
    configuration.driveStrength = driveStrength

    if let value = properties["slew-rate"] {
      switch pinTreeWord(value, state: name, property: "slew-rate") {
      case .failure(let refusal): throw refusal
      case .success(let slewRate): configuration.slewRate = slewRate
      }
    }

    let lowPowerEnable = try boolean("low-power-enable", name, properties)
    let lowPowerDisable = try boolean("low-power-disable", name, properties)
    guard !(lowPowerEnable && lowPowerDisable) else { throw .badState(name, "low-power-enable") }
    if lowPowerEnable { configuration.lowPowerMode = 1 }
    if lowPowerDisable { configuration.lowPowerMode = 0 }

    return SCMIPinControlStateDescription(
      name: name, firmwareHandle: handle, pins: pins, groups: groups, function: function,
      configuration: configuration)
  }

  func parseProtocol() throws(SCMIPinControlTreeRefusal) -> SCMIPinControlDescription {
    var reg: UInt32?
    var states: [SCMIPinControlStateDescription] = []
    var stateNames = Set<String>()
    while true {
      switch try reader.readWord() {
      case PinTreeToken.property:
        let header = try reader.readPropertyHeader()
        let property = try reader.propertyName(header.name)
        if property == "reg" {
          let value = try reader.readPropertyValue(length: header.length)
          guard value.count == 4, let word = PinTreeReader.word(value, 0) else {
            throw .notPinControlProtocol(path)
          }
          reg = word
        } else {
          try reader.skipPropertyValue(length: header.length)
        }
      case PinTreeToken.beginNode:
        let child = try reader.readNodeName()
        guard child.count >= 5, Array(child.suffix(5)) == Array("-pins".utf8) else {
          throw .badState(String(decoding: child, as: UTF8.self), "name")
        }
        guard states.count < PinTreeLimits.states else { throw .tooLarge }
        if let state = try parseState(child) {
          guard stateNames.insert(state.name).inserted else { throw .badState(state.name, "name") }
          states.append(state)
        }
      case PinTreeToken.endNode:
        guard reg == 0x19 else { throw .notPinControlProtocol(path) }
        return SCMIPinControlDescription(states: states)
      case PinTreeToken.nop:
        continue
      case PinTreeToken.end:
        throw .malformed(at: reader.at)
      default:
        throw .malformed(at: reader.at - 4)
      }
    }
  }

  var stack: [[UInt8]] = []
  var depth = 0
  do throws(SCMIPinControlTreeRefusal) {
    while true {
      switch try reader.readWord() {
      case PinTreeToken.beginNode:
        depth += 1
        guard depth <= PinTreeLimits.depth else { return .failure(.tooLarge) }
        let name = try reader.readNodeName()
        let componentIndex = stack.count - 1
        if componentIndex >= 0, componentIndex < components.count, name == components[componentIndex] {
          if componentIndex == components.count - 1 {
            return .success(try parseProtocol())
          }
        }
        stack.append(name)
      case PinTreeToken.endNode:
        guard !stack.isEmpty else { return .failure(.malformed(at: reader.at)) }
        stack.removeLast()
        depth -= 1
      case PinTreeToken.property:
        let header = try reader.readPropertyHeader()
        _ = try reader.propertyName(header.name)
        try reader.skipPropertyValue(length: header.length)
      case PinTreeToken.nop:
        continue
      case PinTreeToken.end:
        return .failure(.noSuchNode)
      default:
        return .failure(.malformed(at: max(0, reader.at - 4)))
      }
    }
  } catch {
    return .failure(error)
  }
}
