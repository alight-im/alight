// What firmware says about a DesignWare GPIO controller: one node below it
// per port (`snps,dw-apb-gpio-port` in a device tree, a child device with
// `_DSD` properties in ACPI), with the port's index in `reg` and its number
// of lines in `ngpios`, or `snps,nr-gpios` in older descriptions.

public enum DesignWareGPIORefusal: Error, Equatable, Sendable {
  case notADeviceTree
  case malformed(at: Int)
  /// No node at the path.
  case noSuchNode
  /// The node is not a DesignWare GPIO controller.
  case notAController
  /// A port's node is not what the binding says; the node's name and what
  /// is wrong with it.
  case badPort(String, String)
  /// No enabled port below the controller.
  case noPorts
}

/// The integer properties of one ACPI port child. A property is tri-state:
/// absent, present and an integer, or present in another shape. `lines` and
/// `legacyLines` are absent when firmware did not name the port's width,
/// which means a full 32-line port.
public struct DesignWareGPIOACPIPort: Equatable, Sendable {
  public let name: String
  public let index: UInt32??
  public let lines: UInt32??
  public let legacyLines: UInt32??

  public init(name: String, index: UInt32??, lines: UInt32??, legacyLines: UInt32??) {
    self.name = name
    self.index = index
    self.lines = lines
    self.legacyLines = legacyLines
  }
}

private typealias PortFacts = (
  name: String, index: UInt32??, lines: UInt32??, legacyLines: UInt32??
)

private func validatedDesignWareGPIODescription(
  _ ports: [PortFacts]
) -> Result<DesignWareGPIODescription, DesignWareGPIORefusal> {
  var widths = [Int](repeating: 0, count: DesignWareGPIODescription.portCount)
  for port in ports {
    guard case .some(.some(let index)) = port.index, index < UInt32(widths.count) else {
      return .failure(.badPort(port.name, "reg is not a port's index"))
    }
    guard widths[Int(index)] == 0 else {
      return .failure(.badPort(port.name, "port is described twice"))
    }
    var lines = UInt32(DesignWareGPIODescription.linesPerPort)
    if let stated = port.lines ?? port.legacyLines {
      guard let stated, stated >= 1, stated <= lines else {
        return .failure(.badPort(port.name, "not a number of lines a port can have"))
      }
      lines = stated
    }
    widths[Int(index)] = Int(lines)
  }
  guard let description = DesignWareGPIODescription(widths: widths) else {
    return .failure(.noPorts)
  }
  return .success(description)
}

/// Reads the controller's ACPI port children after the platform package has
/// decoded their `_DSD` device properties. Anything out of shape is refused,
/// never guessed; a missing width means the hardware's full 32 lines.
public func designWareGPIODescription(
  acpiPorts: [DesignWareGPIOACPIPort]
) -> Result<DesignWareGPIODescription, DesignWareGPIORefusal> {
  validatedDesignWareGPIODescription(
    acpiPorts.map { ($0.name, $0.index, $0.lines, $0.legacyLines) })
}

/// Reads the controller at `path` (`/soc/gpio@20000`) out of a flattened
/// device tree. The tree is firmware's and not trusted: anything out of
/// shape is refused, never guessed. Costs one pass over the tree's
/// structure up to the end of the controller's node.
public func designWareGPIODescription(
  deviceTree blob: [UInt8], path: String
) -> Result<DesignWareGPIODescription, DesignWareGPIORefusal> {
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
  func names(_ start: Int, _ count: Int, hold name: StaticString) -> Bool {
    let wanted = name.withUTF8Buffer { Array($0) }
    return blob[start..<start + count].split(separator: 0).contains { $0.elementsEqual(wanted) }
  }

  struct Port {
    var name: String
    var isPort = false
    var enabled = true
    /// The property's cells; an empty array when it is not one cell.
    var index: UInt32??
    var lines: UInt32??
    var oldLines: UInt32??
  }

  var isController = false
  var ports: [Port] = []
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
      guard end < structEnd, end - at <= 255, depth < 64 else {
        return .failure(.malformed(at: at))
      }
      depth += 1
      if let inside {
        if depth == inside + 1 {
          guard ports.count < 64 else { return .failure(.malformed(at: at)) }
          for byte in blob[at..<end] where byte < 0x20 || byte >= 0x7f || byte == 0x2f {
            return .failure(.malformed(at: at))
          }
          ports.append(Port(name: String(decoding: blob[at..<end], as: UTF8.self)))
        }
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
      let one: UInt32?? = .some(count == 4 ? word(start) : nil)
      if depth == inside {
        if isProperty(nameOffset, "compatible") {
          isController =
            names(start, count, hold: "snps,dw-apb-gpio")
            || names(start, count, hold: "apm,dw-apb-gpio")
        }
      } else if depth == inside + 1 {
        let current = ports.count - 1
        if isProperty(nameOffset, "compatible") {
          ports[current].isPort = names(start, count, hold: "snps,dw-apb-gpio-port")
        } else if isProperty(nameOffset, "status") {
          ports[current].enabled =
            names(start, count, hold: "okay") || names(start, count, hold: "ok")
        } else if isProperty(nameOffset, "reg") {
          ports[current].index = one
        } else if isProperty(nameOffset, "ngpios") {
          ports[current].lines = one
        } else if isProperty(nameOffset, "snps,nr-gpios") {
          ports[current].oldLines = one
        }
      }
    case 4: break
    default:
      // The end of the structure (9) before the controller, or no token.
      return .failure(token == 9 ? .noSuchNode : .malformed(at: at - 4))
    }
  }

  guard isController else { return .failure(.notAController) }
  return validatedDesignWareGPIODescription(
    ports.filter { $0.isPort && $0.enabled }.map {
      ($0.name, $0.index, $0.lines, $0.oldLines)
    })
}
