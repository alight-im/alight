#if !hasFeature(Embedded)

/// Array conveniences over the fixed cryptographic core. These forms are
/// for hosted tests and compositions; packet and kernel paths call the
/// unsafe-buffer forms directly and never depend on this file.

extension TcpSha256Digest {
  /// The digest rendered as bytes for hosted tests and compositions. Kernel
  /// paths index or write the fixed digest directly.
  public var bytes: [UInt8] {
    var output = [UInt8](repeating: 0, count: Self.byteCount)
    for index in 0..<Self.byteCount { output[index] = self[index] }
    return output
  }
}

extension TcpSha256 {
  /// One-shot digest of one Swift array.
  public static func hash(_ bytes: [UInt8]) -> TcpSha256Digest {
    bytes.withUnsafeBufferPointer { hash($0) }
  }
}

extension TcpHmacSha256 {
  /// Normalize a Swift array key. The array is not retained.
  public init(key: [UInt8]) {
    let normalized = key.withUnsafeBufferPointer { TcpHmacSha256Key($0) }
    self.init(key: normalized)
  }

  /// One-shot HMAC of two Swift arrays.
  public static func authenticate(key: [UInt8], message: [UInt8]) -> TcpSha256Digest {
    key.withUnsafeBufferPointer { keyBytes in
      message.withUnsafeBufferPointer { messageBytes in
        authenticate(key: keyBytes, message: messageBytes)
      }
    }
  }
}

#endif
