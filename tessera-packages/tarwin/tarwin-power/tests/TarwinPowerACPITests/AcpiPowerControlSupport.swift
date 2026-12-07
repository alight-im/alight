import Darwin
import TarwinFirmware

// Shared AML construction for the runtime power-control tests. These bytes
// are deliberately small: the production AML parser remains the thing under
// test, while each method body stores exactly the arguments it received where
// the test can read them back through the public interpreter surface.

func amlMethod(_ name: String, arguments: Int, body: [UInt8]) -> [UInt8] {
  precondition(name.utf8.count == 4 && arguments <= 7)
  return [0x14] + wakePackageLength(Array(name.utf8) + [UInt8(arguments)] + body)
}

func amlReturningMethod(_ name: String, arguments: Int, returning value: [UInt8]) -> [UInt8] {
  amlMethod(name, arguments: arguments, body: [0xa4] + value)
}

func amlStore(_ value: [UInt8], to name: String) -> [UInt8] {
  precondition(name.utf8.count == 4)
  return [0x70] + value + Array(name.utf8)
}

func amlArgument(_ index: Int) -> [UInt8] {
  precondition((0...6).contains(index))
  return [UInt8(0x68 + index)]
}

func amlPowerResource(_ name: String, body: [UInt8]) -> [UInt8] {
  precondition(name.utf8.count == 4)
  // SystemLevel is one byte and ResourceOrder one little-endian word before
  // the power resource's own term list.
  return [0x5b, 0x84] + wakePackageLength(Array(name.utf8) + [0, 0, 0] + body)
}

func amlAbsolutePath(_ segments: [String]) -> [UInt8] {
  precondition(!segments.isEmpty && segments.count < 256)
  if segments.count == 1 {
    precondition(segments[0].utf8.count == 4)
    return [0x5c] + Array(segments[0].utf8)
  }
  var bytes: [UInt8] = [0x5c, 0x2f, UInt8(segments.count)]
  for segment in segments {
    precondition(segment.utf8.count == 4)
    bytes += Array(segment.utf8)
  }
  return bytes
}

func amlScope(_ segments: [String], body: [UInt8]) -> [UInt8] {
  [0x10] + wakePackageLength(amlAbsolutePath(segments) + body)
}

/// A definition block whose objects are interpreted at the namespace root.
func amlRootDefinitionBlock(_ objects: [UInt8]) -> [UInt8] {
  var table = Array("SSDT".utf8)
  let length = UInt32(36 + objects.count)
  table += (0..<4).map { UInt8(length >> (8 * $0) & 0xff) }
  table += [2, 0] + Array("TARWIN".utf8) + Array("PWRCTRL ".utf8) + [1, 0, 0, 0]
  table += Array("TWIN".utf8) + [1, 0, 0, 0]
  table += objects
  table[9] = 0 &- table.reduce(0, &+)
  return table
}

func acpiChild(_ acpi: Firmware, of parent: AcpiNodeID, named name: String) -> AcpiNodeID? {
  precondition(name.utf8.count == 4)
  var child = acpi.firstChild(of: parent)
  while let node = child {
    if acpi.name(of: node) == Array(name.utf8) { return node }
    child = acpi.nextSibling(of: node)
  }
  return nil
}

func acpiNode(_ acpi: Firmware, path: [String]) -> AcpiNodeID? {
  var node = acpi.root
  for segment in path {
    guard let child = acpiChild(acpi, of: node, named: segment) else { return nil }
    node = child
  }
  return node
}

func acpiInteger(_ acpi: inout Firmware, path: [String]) -> UInt64? {
  guard let node = acpiNode(acpi, path: path),
    case .success(.integer(let value)) = acpi.evaluate(node)
  else { return nil }
  return value
}

/// A four-character AML device name for benchmark fixtures: `D` followed by
/// the three uppercase hex digits of `position` (0…4,095).
func amlBenchDeviceName(_ position: Int) -> String {
  precondition((0..<4_096).contains(position))
  let digits = Array("0123456789ABCDEF".utf8)
  let bytes: [UInt8] = [
    0x44, digits[position >> 8 & 0xf], digits[position >> 4 & 0xf], digits[position & 0xf],
  ]
  return String(decoding: bytes, as: UTF8.self)
}

/// Monotonic clock in nanoseconds for the decode-cost benchmarks.
func amlBenchNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) * 1_000_000_000 + UInt64(time.tv_nsec)
}
