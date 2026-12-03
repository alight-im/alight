import TarwinABI

/// Compile-time composition of two independent call providers. Routers can be
/// nested at kernel composition time without heap allocation or type erasure.
/// A call number claimed by both sides is a composition error and is hidden
/// from dispatch rather than being routed arbitrarily.
public struct CallProviderRouter<First: CallProvider, Second: CallProvider>: CallProvider {
  public var first: First
  public var second: Second

  public init(first: First, second: Second) {
    self.first = first
    self.second = second
  }

  private func owner(of number: UInt64) -> UInt8 {
    let inFirst = first.argumentCount(for: number) != nil
    let inSecond = second.argumentCount(for: number) != nil
    if inFirst == inSecond { return 0 }
    return inFirst ? 1 : 2
  }

  public func argumentCount(for number: UInt64) -> UInt32? {
    switch owner(of: number) {
    case 1: return first.argumentCount(for: number)
    case 2: return second.argumentCount(for: number)
    default: return nil
    }
  }

  /// A routed copy is meaningful only with its call number. The dispatcher
  /// uses the number-aware hook; this legacy entry fails closed if invoked.
  // Invariant: The caller's kernel buffer is handed on unchanged to the
  // provider that owns the call; nothing is read or written here.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    false
  }

  /// Tail copying must be performed by the provider that owns this exact call
  /// number. In particular, a register-only provider placed earlier in the
  /// composition must not cause another provider's extended argument copy to
  /// fail merely because the router happened to ask it first.
  // Invariant: The caller's kernel buffer is handed on unchanged to the
  // provider that owns the call; nothing is read or written here.
  public mutating func copyUserWords(
    number: UInt64, from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    switch owner(of: number) {
    case 1:
      return unsafe first.copyUserWords(number: number, from: address, into: destination)
    case 2:
      return unsafe second.copyUserWords(number: number, from: address, into: destination)
    default:
      return false
    }
  }

  // Invariant: The caller's kernel buffer is handed on unchanged to the
  // provider that owns the call; nothing is read or written here.
  public mutating func invoke(number: UInt64, words: UnsafeBufferPointer<UInt64>) -> CallResult {
    switch owner(of: number) {
    case 1:
      return unsafe first.invoke(number: number, words: words)
    case 2:
      return unsafe second.invoke(number: number, words: words)
    default:
      return CallResult(status: syscallStatus(10, 1))
    }
  }
}
