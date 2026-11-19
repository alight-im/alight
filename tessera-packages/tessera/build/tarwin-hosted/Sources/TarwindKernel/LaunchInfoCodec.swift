import Foundation

/// The §10.3 wire codec subset the launcher boundary needs: LaunchInfo in the
/// Launch memory and the EntitlementSet in the Entitlements page. Little-
/// endian, declaration order, u64 counts, elements padded to 8, optionals as
/// a u64 presence word. Number is forbidden and handles never appear here,
/// so the codec is exact for these two structs.
enum WireCodec {
  /// LaunchInfo: reason u32, arguments Vector<String>, url Optional<String>,
  /// intent Optional<Bytes>, locale String, workingDirectoryHint
  /// Optional<String> — in declaration order.
  struct LaunchInfo {
    var reason: UInt32 = 0
    var arguments: [String] = []
    var url: String? = nil
    var intent: [UInt8]? = nil
    var locale: String = ""
    var workingDirectoryHint: String? = nil
  }

  /// Decode is structural validation: every count must fit the remaining
  /// bytes exactly where the format places it. Trailing bytes after the last
  /// field are object padding and ignored; a truncated interior is malformed.
  static func decodeLaunchInfo(_ bytes: UnsafeRawBufferPointer) -> LaunchInfo? {
    var cursor = 0
    func take(_ count: Int) -> UnsafeRawBufferPointer? {
      guard count >= 0, cursor <= bytes.count, count <= bytes.count - cursor else { return nil }
      defer { cursor += count }
      return UnsafeRawBufferPointer(rebasing: bytes[cursor..<cursor + count])
    }
    func u32() -> UInt32? {
      guard let raw = take(4) else { return nil }
      var value: UInt32 = 0
      for i in 0..<4 { value |= UInt32(raw[i]) << UInt32(8 * i) }
      return value
    }
    func u64() -> UInt64? {
      guard let raw = take(8) else { return nil }
      var value: UInt64 = 0
      for i in 0..<8 { value |= UInt64(raw[i]) << UInt64(8 * i) }
      return value
    }
    func pad() -> Bool {
      let rest = cursor % 8
      if rest == 0 { return true }
      return take(8 - rest) != nil
    }
    func byteVector() -> [UInt8]? {
      guard let count = u64(), count <= UInt64(bytes.count) else { return nil }
      guard let raw = take(Int(count)) else { return nil }
      let out = [UInt8](raw)
      guard pad() else { return nil }
      return out
    }
    func string() -> String? {
      guard let raw = byteVector() else { return nil }
      return String(decoding: raw, as: UTF8.self)
    }
    guard let reason = u32() else { return nil }
    guard pad() else { return nil }
    guard let argumentCount = u64(), argumentCount <= 4096 else { return nil }
    var info = LaunchInfo()
    info.reason = reason
    for _ in 0..<argumentCount {
      guard let element = string() else { return nil }
      info.arguments.append(element)
    }
    guard let urlPresent = u64(), urlPresent <= 1 else { return nil }
    if urlPresent == 1 {
      guard let value = string() else { return nil }
      info.url = value
    }
    guard let intentPresent = u64(), intentPresent <= 1 else { return nil }
    if intentPresent == 1 {
      guard let value = byteVector() else { return nil }
      info.intent = value
    }
    guard let locale = string() else { return nil }
    info.locale = locale
    guard let hintPresent = u64(), hintPresent <= 1 else { return nil }
    if hintPresent == 1 {
      guard let value = string() else { return nil }
      info.workingDirectoryHint = value
    }
    return info
  }

  static func encodeLaunchInfo(_ info: LaunchInfo) -> [UInt8] {
    var out: [UInt8] = []
    func u32(_ value: UInt32) {
      for i in 0..<4 { out.append(UInt8((value >> UInt32(8 * i)) & 0xff)) }
    }
    func u64(_ value: UInt64) {
      for i in 0..<8 { out.append(UInt8((value >> UInt64(8 * i)) & 0xff)) }
    }
    func pad() {
      while out.count % 8 != 0 { out.append(0) }
    }
    func bytes(_ value: [UInt8]) {
      u64(UInt64(value.count))
      out.append(contentsOf: value)
      pad()
    }
    func string(_ value: String) { bytes(Array(value.utf8)) }
    u32(info.reason)
    pad()
    u64(UInt64(info.arguments.count))
    for element in info.arguments { string(element) }
    u64(info.url == nil ? 0 : 1)
    if let url = info.url { string(url) }
    u64(info.intent == nil ? 0 : 1)
    if let intent = info.intent { bytes(intent) }
    string(info.locale)
    u64(info.workingDirectoryHint == nil ? 0 : 1)
    if let hint = info.workingDirectoryHint { string(hint) }
    return out
  }

  /// EntitlementSet: Vector<Entitlement{name: String, value:
  /// Optional<Bytes>}> sorted by name. Hosted entitlements are bare names;
  /// the value is always absent until valued entitlements exist.
  static func encodeEntitlementSet(_ names: some Collection<String>) -> [UInt8] {
    var out: [UInt8] = []
    func u64(_ value: UInt64) {
      for i in 0..<8 { out.append(UInt8((value >> UInt64(8 * i)) & 0xff)) }
    }
    let sorted = names.sorted()
    u64(UInt64(sorted.count))
    for name in sorted {
      let utf8 = Array(name.utf8)
      u64(UInt64(utf8.count))
      out.append(contentsOf: utf8)
      while out.count % 8 != 0 { out.append(0) }
      u64(0)
    }
    return out
  }
}
