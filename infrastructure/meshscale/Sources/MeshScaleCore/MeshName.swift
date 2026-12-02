import Foundation

/// A name inside a mesh zone: `priams-macbook.mesh`.
///
/// MeshScale's contract is that peers are always reached by name — Magic
/// DNS turns every peer's display name into a stable DNS label at
/// enrollment, and the local resolver answers it from the network map.
/// ``MeshAddress`` values exist only so WireGuard and the route table have
/// something to carry.
public struct MeshName: Sendable, Hashable, Codable, CustomStringConvertible {
  /// The full dotted name, lowercased, no trailing dot.
  public let fqdn: String

  /// The first label — the peer's own name.
  public var label: String { fqdn.split(separator: ".").first.map(String.init) ?? fqdn }

  /// The zone suffix after the first label, e.g. `mesh` or `corp.example`.
  public var zone: String {
    fqdn.split(separator: ".").dropFirst().joined(separator: ".")
  }

  public init?(fqdn: String) {
    let cleaned = fqdn.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    guard !cleaned.isEmpty, !cleaned.contains("..") else { return nil }
    self.fqdn = cleaned
  }

  /// Builds a mesh name from a display name and a zone. The display name is
  /// sanitized into a DNS label: lowercased, non-alphanumerics folded to
  /// dashes, dashes collapsed and trimmed, capped at 63 octets.
  public init(displayName: String, zone: String) {
    self.fqdn = "\(MeshName.label(from: displayName)).\(zone)"
  }

  /// The DNS-label form of a display name. `Priam's MacBook Pro` becomes
  /// `priams-macbook-pro`.
  public static func label(from displayName: String) -> String {
    var label = ""
    var pendingDash = false
    for character in displayName.lowercased() {
      if character.isASCII, character.isLetter || character.isNumber {
        if pendingDash, !label.isEmpty { label.append("-") }
        label.append(character)
        pendingDash = false
      } else if character == "'" || character == "\u{2019}" || character == "`" {
        // Quotes vanish rather than dash: "Priam's Mac" → "priams-mac".
        continue
      } else {
        pendingDash = true
      }
    }
    if label.count > 63 {
      label = String(label.prefix(63))
      while label.hasSuffix("-") { label.removeLast() }
    }
    return label.isEmpty ? "peer" : label
  }

  /// A full DNS name a peer may claim, normalized to lowercase without a
  /// trailing dot, or nil when it is not one: two to 127 labels of 1–63
  /// characters from `[a-z0-9-]` that neither start nor end with a dash,
  /// 253 characters at most.
  public static func validatedFQDN(_ text: String) -> String? {
    let name = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "."))
    let labels = name.split(separator: ".", omittingEmptySubsequences: false)
    guard name.utf8.count <= 253, (2 ... 127).contains(labels.count) else { return nil }
    for label in labels {
      guard (1 ... 63).contains(label.utf8.count), label.first != "-", label.last != "-",
        label.utf8.allSatisfy({ isLabelByte($0) })
      else { return nil }
    }
    return name
  }

  private static func isLabelByte(_ byte: UInt8) -> Bool {
    (UInt8(ascii: "a") ... UInt8(ascii: "z")).contains(byte)
      || (UInt8(ascii: "0") ... UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: "-")
  }

  public var description: String { fqdn }
}
