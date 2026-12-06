// What firmware says about a `pinctrl-single` controller: one register per
// pin (or one field per pin, with `pinctrl-single,bit-per-mux`), the bits of
// it that select the pin's function, and below the controller's node one
// node per state, listing registers with the value each takes. This is the
// device-tree binding of that name; `pinctrlSingleDescription` reads it out
// of a flattened tree.

/// One line of a state: the register at `offset` takes `value`. With
/// `mask` (the `pinctrl-single,bits` form) only those bits of it.
public struct PinctrlSingleEntry: Equatable, Sendable {
  public var offset: UInt32
  public var value: UInt32
  public var mask: UInt32?
  public init(offset: UInt32, value: UInt32, mask: UInt32? = nil) {
    self.offset = offset
    self.value = value
    self.mask = mask
  }
}

/// A setting that is on or off: the bits of `mask` read `enable` or
/// `disable`. `input` is what the state asks for.
public struct PinctrlSingleSwitch: Equatable, Sendable {
  public var input: UInt32
  public var enable: UInt32
  public var disable: UInt32
  public var mask: UInt32
  public init(input: UInt32, enable: UInt32, disable: UInt32, mask: UInt32) {
    self.input = input
    self.enable = enable
    self.disable = disable
    self.mask = mask
  }
}

/// A setting that is a number in the bits of `mask`. `value` is what the
/// state asks for, in place.
public struct PinctrlSingleField: Equatable, Sendable {
  public var value: UInt32
  public var mask: UInt32
  public init(value: UInt32, mask: UInt32) {
    self.value = value
    self.mask = mask
  }
}

public struct PinctrlSingleState: Equatable, Sendable {
  /// The state's node, as a path below the controller's.
  public var name: String
  public var phandle: UInt32?
  public var entries: [PinctrlSingleEntry]
  public var pullUp: PinctrlSingleSwitch?
  public var pullDown: PinctrlSingleSwitch?
  public var inputSchmitt: PinctrlSingleSwitch?
  public var driveStrength: PinctrlSingleField?
  public var slewRate: PinctrlSingleField?
  public var lowPowerMode: PinctrlSingleField?

  public init(name: String, phandle: UInt32? = nil, entries: [PinctrlSingleEntry] = []) {
    self.name = name
    self.phandle = phandle
    self.entries = entries
  }
}

/// One GPIO range of the controller: pins `pinBase` through
/// `pinBase + pinCount - 1` become GPIO lines when muxed by `gpioFunction`.
/// The value is exactly the binding's value: a selector within one pin's
/// field with `bit-per-mux`, or the already placed bits under the whole
/// register's function mask without it. `handle` is the phandle of the
/// range's own node below the controller, as the controller's
/// `pinctrl-single,gpio-range` tuple names it.
public struct PinctrlSingleGPIORange: Equatable, Sendable {
  public var handle: UInt32
  public var nodeName: String
  public var pinBase: UInt32
  public var pinCount: UInt32
  public var gpioFunction: UInt32

  public init(
    handle: UInt32, nodeName: String, pinBase: UInt32, pinCount: UInt32, gpioFunction: UInt32
  ) {
    self.handle = handle
    self.nodeName = nodeName
    self.pinBase = pinBase
    self.pinCount = pinCount
    self.gpioFunction = gpioFunction
  }
}

public struct PinctrlSingleDescription: Equatable, Sendable {
  /// 8, 16 or 32.
  public var registerWidth: UInt32
  /// The bits of a register (of a pin's field, with `bitPerMux`) that
  /// select the function.
  public var functionMask: UInt32
  /// The selector of a pin nothing uses, when the controller has one.
  public var functionOff: UInt32?
  /// A register holds several pins, each a field as wide as the mask.
  public var bitPerMux: Bool
  /// The controller is a `pinconf-single`: states carry configuration.
  public var configurable: Bool
  public var states: [PinctrlSingleState]
  /// The pin intervals the controller can mux to GPIO, in firmware order.
  public var gpioRanges: [PinctrlSingleGPIORange]

  public init(
    registerWidth: UInt32, functionMask: UInt32, functionOff: UInt32? = nil,
    bitPerMux: Bool = false, configurable: Bool = false, states: [PinctrlSingleState] = [],
    gpioRanges: [PinctrlSingleGPIORange] = []
  ) {
    self.registerWidth = registerWidth
    self.functionMask = functionMask
    self.functionOff = functionOff
    self.bitPerMux = bitPerMux
    self.configurable = configurable
    self.states = states
    self.gpioRanges = gpioRanges
  }
}

public enum PinctrlSingleLimits {
  public static let states = 1 << 16
  public static let entriesPerState = 1 << 12
  public static let depth = 32
  public static let nameBytes = 255
}

public enum PinctrlSingleRefusal: Error, Equatable, Sendable {
  case notADeviceTree
  case malformed(at: Int)
  /// No node at the path.
  case noSuchNode
  /// The node is not a `pinctrl-single` or lacks what one has to say.
  case notAController(String)
  /// A state's property is not what the binding says; the state's name
  /// and the property.
  case badState(String, String)
  case tooLarge
}

/// Reads the controller at `path` (`/soc/pinmux@4a100800`) and its states
/// out of a flattened device tree. The tree is firmware's and not trusted:
/// anything out of shape is refused, never guessed. Costs one pass over the
/// tree's structure up to the end of the controller's node.
public func pinctrlSingleDescription(
  deviceTree blob: [UInt8], path: String
) -> Result<PinctrlSingleDescription, PinctrlSingleRefusal> {
  func word(_ at: Int) -> UInt32? {
    guard at >= 0, at + 4 <= blob.count else { return nil }
    return UInt32(blob[at]) << 24 | UInt32(blob[at + 1]) << 16 | UInt32(blob[at + 2]) << 8
      | UInt32(blob[at + 3])
  }
  guard word(0) == 0xd00d_feed, let total = word(4), let structOffset = word(8),
    let stringOffset = word(12), let stringSize = word(32), let structSize = word(36)
  else { return .failure(.notADeviceTree) }
  guard Int(total) <= blob.count, structOffset % 4 == 0,
    UInt64(structOffset) + UInt64(structSize) <= UInt64(total),
    UInt64(stringOffset) + UInt64(stringSize) <= UInt64(total)
  else { return .failure(.malformed(at: 4)) }
  let structEnd = Int(structOffset) + Int(structSize)
  let stringStart = Int(stringOffset)
  let stringEnd = stringStart + Int(stringSize)

  let wanted = path.split(separator: "/").map { Array($0.utf8) }
  guard !wanted.isEmpty else { return .failure(.noSuchNode) }

  func isProperty(_ nameOffset: UInt32, _ name: StaticString) -> Bool {
    let start = stringStart + Int(nameOffset)
    let count = name.utf8CodeUnitCount
    guard start + count < stringEnd, blob[start + count] == 0 else { return false }
    return name.withUTF8Buffer { text in
      for index in 0..<count where blob[start + index] != text[index] { return false }
      return true
    }
  }
  func cells(_ start: Int, _ length: Int) -> [UInt32]? {
    guard length % 4 == 0 else { return nil }
    return (0..<length / 4).map { word(start + $0 * 4)! }
  }

  struct Controller {
    var compatible: [[UInt8]] = []
    var width: UInt32?
    var mask: UInt32?
    var off: UInt32?
    var bits = false
    var cells: UInt32?
    var gpioRanges: [UInt32]?
    var badGPIORanges = false
  }
  /// A node below the controller: what it says, kept raw until the
  /// controller's own properties are all known.
  struct Below {
    var name: String
    var phandle: UInt32?
    var pins: [UInt32]?
    var bits: [UInt32]?
    var switches: [Int: [UInt32]] = [:]
    var fields: [Int: [UInt32]] = [:]
    var gpioRangeCells: UInt32?
  }

  var controller = Controller()
  var below: [Below] = []
  var open: [Int] = []  // Indices into `below` of the nodes being read.
  var depth = 0  // Nodes open, the root included.
  var matched = 0  // Leading components of the path found open.
  var inside: Int?  // The depth of the controller's node, once in it.
  var at = Int(structOffset)

  walk: while true {
    guard at + 4 <= structEnd, let token = word(at) else { return .failure(.malformed(at: at)) }
    at += 4
    switch token {
    case 1:
      var end = at
      while end < structEnd, blob[end] != 0 { end += 1 }
      guard end < structEnd, end - at <= PinctrlSingleLimits.nameBytes else {
        return .failure(.malformed(at: at))
      }
      depth += 1
      if let inside {
        guard depth - inside <= PinctrlSingleLimits.depth,
          below.count < PinctrlSingleLimits.states * 2
        else { return .failure(.tooLarge) }
        for byte in blob[at..<end] where byte < 0x20 || byte >= 0x7f || byte == 0x2f {
          return .failure(.malformed(at: at))
        }
        let own = String(decoding: blob[at..<end], as: UTF8.self)
        let parent = open.last.map { below[$0].name + "/" } ?? ""
        open.append(below.count)
        below.append(Below(name: parent + own))
      } else if depth == 1 {
        guard end == at else { return .failure(.malformed(at: at)) }
      } else if depth == matched + 2, blob[at..<end].elementsEqual(wanted[matched]) {
        matched += 1
        if matched == wanted.count { inside = depth }
      }
      at = (end + 4) & ~3
    case 2:
      guard depth > 0 else { return .failure(.malformed(at: at)) }
      if let inside {
        if depth == inside { break walk }
        open.removeLast()
      } else if depth == matched + 1, depth > 1 {
        // A node on the path closed before the controller was found in it.
        return .failure(.noSuchNode)
      }
      depth -= 1
      if depth == 0 { return .failure(.noSuchNode) }
    case 3:
      guard let length = word(at), let nameOffset = word(at + 4),
        at + 8 + Int(length) <= structEnd, stringStart + Int(nameOffset) < stringEnd
      else { return .failure(.malformed(at: at)) }
      let start = at + 8
      let count = Int(length)
      at = (start + count + 3) & ~3
      guard let inside else { continue }
      func one() -> UInt32? { count == 4 ? word(start) : nil }
      if depth == inside {
        if isProperty(nameOffset, "compatible") {
          controller.compatible = blob[start..<start + count].split(separator: 0).map { Array($0) }
        } else if isProperty(nameOffset, "pinctrl-single,register-width") {
          controller.width = one()
        } else if isProperty(nameOffset, "pinctrl-single,function-mask") {
          controller.mask = one()
        } else if isProperty(nameOffset, "pinctrl-single,function-off") {
          controller.off = one()
        } else if isProperty(nameOffset, "pinctrl-single,bit-per-mux") {
          controller.bits = true
        } else if isProperty(nameOffset, "#pinctrl-cells") {
          controller.cells = one()
        } else if isProperty(nameOffset, "pinctrl-single,gpio-range") {
          if let values = cells(start, count) {
            controller.gpioRanges = values
          } else {
            controller.badGPIORanges = true
          }
        }
        continue
      }
      guard let current = open.last else { continue }
      let names: [(StaticString, Int)] = [
        ("pinctrl-single,bias-pullup", 0), ("pinctrl-single,bias-pulldown", 1),
        ("pinctrl-single,input-schmitt-enable", 2), ("pinctrl-single,drive-strength", 3),
        ("pinctrl-single,slew-rate", 4), ("pinctrl-single,low-power-mode", 5),
      ]
      if isProperty(nameOffset, "phandle") || isProperty(nameOffset, "linux,phandle") {
        below[current].phandle = one()
      } else if isProperty(nameOffset, "#pinctrl-single,gpio-range-cells") {
        below[current].gpioRangeCells = one()
      } else if isProperty(nameOffset, "pinctrl-single,pins") {
        guard let values = cells(start, count) else {
          return .failure(.badState(below[current].name, "pinctrl-single,pins"))
        }
        below[current].pins = values
      } else if isProperty(nameOffset, "pinctrl-single,bits") {
        guard let values = cells(start, count) else {
          return .failure(.badState(below[current].name, "pinctrl-single,bits"))
        }
        below[current].bits = values
      } else if let found = names.first(where: { isProperty(nameOffset, $0.0) }) {
        let wantedCells = found.1 < 3 ? 4 : 2
        guard let values = cells(start, count), values.count == wantedCells else {
          return .failure(.badState(below[current].name, found.0.description))
        }
        if found.1 < 3 {
          below[current].switches[found.1] = values
        } else {
          below[current].fields[found.1] = values
        }
      }
    case 4: break
    default:
      // The end of the structure (9) before the controller, or no token.
      return .failure(token == 9 ? .noSuchNode : .malformed(at: at - 4))
    }
  }

  let single = Array("pinctrl-single".utf8)
  let configurable = Array("pinconf-single".utf8)
  guard controller.compatible.contains(single) || controller.compatible.contains(configurable)
  else { return .failure(.notAController("not compatible with pinctrl-single")) }
  guard let width = controller.width else {
    return .failure(.notAController("no pinctrl-single,register-width"))
  }
  guard let mask = controller.mask else {
    return .failure(.notAController("no pinctrl-single,function-mask"))
  }
  var gpioRanges: [PinctrlSingleGPIORange] = []
  if controller.badGPIORanges {
    return .failure(.notAController("pinctrl-single,gpio-range is not whole cells"))
  }
  if let rawRanges = controller.gpioRanges {
    // Every tuple starts with the phandle of its own direct child node; that
    // node's `#pinctrl-single,gpio-range-cells` is how many arguments follow.
    // Firmware order is significant because overlapping ranges resolve in
    // that order for the GPIO user.
    var nodes: [UInt32: (name: String, cells: UInt32)] = [:]
    for node in below where !node.name.contains("/") {
      if let handle = node.phandle, let cells = node.gpioRangeCells {
        nodes[handle] = (node.name, cells)
      }
    }
    var at = 0
    while at < rawRanges.count {
      let handle = rawRanges[at]
      guard let node = nodes[handle], node.cells >= 3 else {
        return .failure(.notAController("pinctrl-single,gpio-range names no range node"))
      }
      let cells = Int(node.cells)
      at += 1
      guard rawRanges.count - at >= cells else {
        return .failure(.notAController("pinctrl-single,gpio-range is cut short"))
      }
      let base = rawRanges[at]
      let count = rawRanges[at + 1]
      let function = rawRanges[at + 2]
      at += cells
      guard count != 0, base <= UInt32.max - (count - 1) else {
        return .failure(.notAController("pinctrl-single,gpio-range is outside the controller"))
      }
      gpioRanges.append(
        PinctrlSingleGPIORange(
          handle: handle, nodeName: node.name, pinBase: base, pinCount: count,
          gpioFunction: function))
    }
  }

  var description = PinctrlSingleDescription(
    registerWidth: width, functionMask: mask, functionOff: controller.off,
    bitPerMux: controller.bits, configurable: controller.compatible.contains(configurable),
    gpioRanges: gpioRanges)

  for node in below {
    guard node.pins != nil || node.bits != nil else { continue }
    guard description.states.count < PinctrlSingleLimits.states else { return .failure(.tooLarge) }
    var state = PinctrlSingleState(name: node.name, phandle: node.phandle)
    if let bits = node.bits {
      // Always three cells: register, value, the bits of it that count.
      guard node.pins == nil, bits.count % 3 == 0, !bits.isEmpty,
        bits.count / 3 <= PinctrlSingleLimits.entriesPerState
      else { return .failure(.badState(node.name, "pinctrl-single,bits")) }
      for index in stride(from: 0, to: bits.count, by: 3) {
        state.entries.append(
          PinctrlSingleEntry(offset: bits[index], value: bits[index + 1], mask: bits[index + 2]))
      }
    } else if let pins = node.pins {
      // Two cells, or with `#pinctrl-cells = <2>` three: register,
      // configuration and function, which make up the value together.
      let per: Int
      switch controller.cells {
      case nil, 1?: per = 2
      case 2?: per = 3
      default: return .failure(.notAController("#pinctrl-cells is neither 1 nor 2"))
      }
      guard pins.count % per == 0, !pins.isEmpty,
        pins.count / per <= PinctrlSingleLimits.entriesPerState
      else { return .failure(.badState(node.name, "pinctrl-single,pins")) }
      for index in stride(from: 0, to: pins.count, by: per) {
        let value = per == 2 ? pins[index + 1] : pins[index + 1] | pins[index + 2]
        state.entries.append(PinctrlSingleEntry(offset: pins[index], value: value))
      }
    }
    func toggle(_ index: Int) -> PinctrlSingleSwitch? {
      node.switches[index].map {
        PinctrlSingleSwitch(input: $0[0], enable: $0[1], disable: $0[2], mask: $0[3])
      }
    }
    func field(_ index: Int) -> PinctrlSingleField? {
      node.fields[index].map { PinctrlSingleField(value: $0[0], mask: $0[1]) }
    }
    state.pullUp = toggle(0)
    state.pullDown = toggle(1)
    state.inputSchmitt = toggle(2)
    state.driveStrength = field(3)
    state.slewRate = field(4)
    state.lowPowerMode = field(5)
    description.states.append(state)
  }
  return .success(description)
}
