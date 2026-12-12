#if !hasFeature(Embedded)

/// Array conveniences over the fixed Fast Open machinery. These forms are
/// for hosted tests and compositions; kernel paths use unsafe-buffer forms
/// and never depend on this file.
extension TcpFastOpenCookieValue {
  /// Copy a wire cookie held in a Swift array. The array is not retained.
  public init?(_ bytes: [UInt8]) {
    guard let value = bytes.withUnsafeBufferPointer({ TcpFastOpenCookieValue($0) }) else {
      return nil
    }
    self = value
  }

  /// The cookie as bytes. This rendering is for hosted composition and
  /// tests; packet paths use the unsafe-buffer writer to avoid a copy.
  public var bytes: [UInt8] {
    var output = [UInt8](repeating: 0, count: count)
    var at = 0
    output.withUnsafeMutableBufferPointer { raw in
      _ = write(into: raw, at: &at)
    }
    return output
  }

  /// Append the exact cookie bytes to `output`. The caller reserves count
  /// bytes; failure is owner geometry rather than wire pressure.
  public func write(into output: inout [UInt8], at: inout Int) {
    output.withUnsafeMutableBufferPointer { raw in
      _ = write(into: raw, at: &at)
    }
  }
}

extension TcpFastOpenCookieAuthority {
  /// Install Swift array keys, normalizing them before the arrays escape.
  /// Empty keys keep the exact disabled/no-history meanings of the fixed
  /// authority.
  public init(currentKey: [UInt8], previousKey: [UInt8] = [], lifetime: UInt64) {
    let current = currentKey.withUnsafeBufferPointer {
      $0.count == 0 ? nil : TcpHmacSha256Key($0)
    }
    let previous = previousKey.withUnsafeBufferPointer {
      $0.count == 0 ? nil : TcpHmacSha256Key($0)
    }
    self.init(
      normalizedCurrentKey: current, normalizedPreviousKey: previous, lifetime: lifetime)
  }

  /// Rotate to a Swift array key, copying it into normalized fixed state.
  public mutating func rotate(to key: [UInt8]) {
    let normalized = key.withUnsafeBufferPointer {
      $0.count == 0 ? nil : TcpHmacSha256Key($0)
    }
    rotate(normalizedKey: normalized)
  }
}

#endif
