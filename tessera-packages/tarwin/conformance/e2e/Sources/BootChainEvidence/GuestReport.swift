/// What the boot guest wrote on the firmware console: its marker lines, in
/// order. Firmware writes its own text, escape sequences and partial lines to
/// the same console, so everything that is not a marker line is ignored.
public struct GuestReport: Equatable, Sendable {
  public struct Marker: Equatable, Sendable {
    public var name: String
    public var value: UInt64?

    public init(name: String, value: UInt64? = nil) {
      self.name = name
      self.value = value
    }
  }

  public var markers: [Marker]

  public init(markers: [Marker]) { self.markers = markers }

  /// The prefix that opens a marker line.
  public static let prefix = "TARWIN-E2E "

  /// Read the markers out of a console capture in one pass over its bytes.
  public init(console: some Sequence<UInt8>) {
    let prefix = Array(Self.prefix.utf8)
    var markers: [Marker] = []
    var matched = 0  // bytes of `prefix` matched so far
    var line: [UInt8]? = nil  // payload of the marker line being read
    for byte in console {
      if line != nil {
        if byte == 0x0a || byte == 0x0d {
          if let marker = Self.marker(line!) { markers.append(marker) }
          line = nil
          matched = 0
        } else {
          line!.append(byte)
        }
        continue
      }
      if byte == prefix[matched] {
        matched += 1
        if matched == prefix.count { line = [] }
      } else {
        // The prefix's first byte occurs nowhere else in it, so a mismatch
        // can only restart a match at this byte.
        matched = byte == prefix[0] ? 1 : 0
      }
    }
    // A line cut off before its terminator is not evidence: the value may be
    // incomplete.
    self.markers = markers
  }

  private static func marker(_ payload: [UInt8]) -> Marker? {
    let parts = payload.split(separator: 0x20, omittingEmptySubsequences: true)
    guard let first = parts.first, parts.count <= 2 else { return nil }
    let name = String(decoding: first, as: UTF8.self)
    guard !name.isEmpty, name.utf8.allSatisfy({ ($0 >= 0x61 && $0 <= 0x7a) || $0 == 0x2d || ($0 >= 0x30 && $0 <= 0x39) })
    else { return nil }
    guard parts.count == 2 else { return Marker(name: name) }
    guard let value = UInt64(String(decoding: parts[1], as: UTF8.self), radix: 16) else {
      return nil
    }
    return Marker(name: name, value: value)
  }

  /// Whether the guest reported `name` at all.
  public func has(_ name: String) -> Bool { markers.contains { $0.name == name } }

  /// The value the guest reported for `name`, if it reported one.
  public func value(_ name: String) -> UInt64? {
    markers.first { $0.name == name }?.value
  }
}
