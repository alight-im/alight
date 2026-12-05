import Foundation

/// How a Cairn pack, upload chunk or offline archive is compressed.
///
/// New packing is LZFSE, through Apple's Compression framework (KIOS's
/// `KCompression` off Apple platforms), so no client needs a `libzstd` the
/// system does not ship. Frames are recognised by their magic rather than
/// by a label, so a reader never trusts a header about what the bytes are:
/// the server still reads the zstd that older clients send, and still
/// answers zstd to a client that does not ask for LZFSE.
public enum PackEncoding: String, Sendable, Equatable {
  case lzfse
  case zstd

  /// The request header a client sends to be answered in LZFSE.
  public static let acceptHeader = "Cairn-Accept-Encoding"

  /// The content type of an LZFSE answer.
  public static let lzfseContentType = "application/x-lzfse"

  /// The content type of a zstd answer.
  public static let zstdContentType = "application/zstd"

  /// The content type an answer packed this way carries.
  public var contentType: String {
    switch self {
    case .lzfse: Self.lzfseContentType
    case .zstd: Self.zstdContentType
    }
  }

  /// What `bytes` was packed with, from its first bytes: a zstd frame
  /// starts `28 B5 2F FD`, an LZFSE stream with a `bvx` block header.
  /// `nil` when it is neither.
  public static func of(_ bytes: Data) -> PackEncoding? {
    guard bytes.count >= 4 else { return nil }
    let start = bytes.startIndex
    let head = (bytes[start], bytes[start + 1], bytes[start + 2], bytes[start + 3])
    if head == (0x28, 0xB5, 0x2F, 0xFD) { return .zstd }
    if head.0 == 0x62, head.1 == 0x76, head.2 == 0x78 { return .lzfse }
    return nil
  }

  /// Whether a request's `Cairn-Accept-Encoding` value asks for LZFSE.
  public static func asksForLzfse(_ headerValue: String?) -> Bool {
    guard let headerValue else { return false }
    return headerValue.split(separator: ",").contains { token in
      token.trimmingCharacters(in: .whitespaces).lowercased() == PackEncoding.lzfse.rawValue
    }
  }
}
