@testable import TarwinNetIPv6

extension Array where Element == UInt8 {
  /// Run `body` over a checked view of the array's bytes.
  func withPacketBytes<R>(_ body: (PacketBytes) -> R) -> R {
    withUnsafeBytes { body(PacketBytes($0)) }
  }
}

extension ArraySlice where Element == UInt8 {
  /// Run `body` over a checked view of the slice's bytes.
  func withPacketBytes<R>(_ body: (PacketBytes) -> R) -> R {
    withUnsafeBytes { body(PacketBytes($0)) }
  }
}

extension LinkAddress {
  init?(_ bytes: [UInt8]) {
    guard bytes.count == 6,
      let value = bytes.withPacketBytes({ LinkAddress($0) })
    else { return nil }
    self = value
  }
}

extension NetAddress {
  init?(_ bytes: [UInt8]) {
    guard let value = bytes.withPacketBytes({ NetAddress($0) }) else { return nil }
    self = value
  }

  var bytes: [UInt8] {
    var out: [UInt8] = []
    for i in 0..<count { out.append(self[i]) }
    return out
  }
}

func putWord(_ bytes: inout [UInt8], _ at: Int, _ value: UInt32) {
  bytes[at] = UInt8((value >> 8) & 0xff)
  bytes[at + 1] = UInt8(value & 0xff)
}

func word(_ bytes: [UInt8], _ at: Int) -> UInt32 {
  UInt32(bytes[at]) << 8 | UInt32(bytes[at + 1])
}

func sumBytes(_ bytes: [UInt8], _ at: Int, _ count: Int, _ initial: UInt32) -> UInt32 {
  bytes.withPacketBytes { TarwinNetIPv6.sumBytes($0, at, count, initial) }
}

func ndSum(_ frame: [UInt8], _ count: Int) -> UInt32 {
  frame.withPacketBytes { TarwinNetIPv6.ndSum($0, count) }
}

func sha256Bytes(_ input: [UInt8]) -> [UInt8] {
  input.withPacketBytes {
    let digest = TarwinNetIPv6.sha256($0)
    var out: [UInt8] = []
    for i in 0..<32 { out.append(digest[i]) }
    return out
  }
}

/// Test-local RFC 7217 array spelling used as the independent reference for
/// the kernel-profile opaque identifiers.
struct ArrayAddressGeneration {
  let interface: [UInt8]
  let network: [UInt8]
  let secret: [UInt8]

  func stable(_ prefix: [UInt8], _ attempt: UInt8) -> [UInt8] {
    var input = prefix
    input.append(UInt8(interface.count))
    input += interface
    input.append(UInt8(network.count))
    input += network
    input.append(attempt)
    input += secret
    return Array(sha256Bytes(input).prefix(8))
  }
}
