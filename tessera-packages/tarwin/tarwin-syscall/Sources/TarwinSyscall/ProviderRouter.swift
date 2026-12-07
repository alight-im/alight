import TarwinABI

/// Compile-time composition of two independent call providers. Routers can be
/// nested at kernel composition time without heap allocation or type erasure.
/// A call number claimed by both sides is a composition error and is hidden
/// from dispatch rather than being routed arbitrarily.
public struct CallProviderRouter<First: CallProvider, Second: CallProvider>: CallProvider {
  /// The provider consulted first during composition.
  ///
  /// Ordering does not imply precedence for a duplicated call: if both sides
  /// claim a number, the router hides that number as a composition error.
  public var first: First
  /// The provider consulted after `first` during composition.
  public var second: Second

  /// Compose two independent providers without type erasure.
  ///
  /// The router does not validate the composition eagerly. Ownership is decided
  /// per call number, and a number claimed by both providers remains unavailable
  /// until the composition is corrected.
  public init(first: First, second: Second) {
    self.first = first
    self.second = second
  }

  /// Recursive ownership evidence for composition validation. A duplicate in
  /// either subtree remains duplicated even when the other subtree does not
  /// implement the call: it is still a defect the router hides from dispatch.
  /// Two unique owners become duplicated only at the point their subtrees meet.
  public func ownership(of number: UInt64) -> CallProviderOwnership {
    let firstOwnership = first.ownership(of: number)
    let secondOwnership = second.ownership(of: number)
    if firstOwnership == .duplicated || secondOwnership == .duplicated {
      return .duplicated
    }
    if firstOwnership == .unique {
      return secondOwnership == .unique ? .duplicated : .unique
    }
    return secondOwnership == .unique ? .unique : .absent
  }

  private func owner(of number: UInt64) -> UInt8 {
    let firstOwnership = first.ownership(of: number)
    let secondOwnership = second.ownership(of: number)
    if firstOwnership == .unique, secondOwnership == .absent { return 1 }
    if firstOwnership == .absent, secondOwnership == .unique { return 2 }
    return 0
  }

  /// Return the owning provider's argument count for `number`.
  ///
  /// The result is nil when neither side implements the call and also when
  /// both sides implement it, because routing a duplicated number arbitrarily
  /// would hide a kernel composition error.
  public func argumentCount(for number: UInt64) -> UInt32? {
    switch owner(of: number) {
    case 1: return first.argumentCount(for: number)
    case 2: return second.argumentCount(for: number)
    default: return nil
    }
  }

  // Invariant: The caller's kernel buffer is handed on unchanged to the
  // provider that owns the call; nothing is read or written here.
  /// A routed copy is meaningful only with its call number. The dispatcher
  /// uses the number-aware hook; this legacy entry fails closed if invoked.
  public mutating func copyUserWords(
    from address: UInt64, into destination: UnsafeMutableBufferPointer<UInt64>
  ) -> Bool {
    false
  }

  // Invariant: The caller's kernel buffer is handed on unchanged to the
  // provider that owns the call; nothing is read or written here.
  /// Tail copying must be performed by the provider that owns this exact call
  /// number. In particular, a register-only provider placed earlier in the
  /// composition must not cause another provider's extended argument copy to
  /// fail merely because the router happened to ask it first.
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
  /// Invoke the provider that owns `number`.
  ///
  /// Unowned and duplicated numbers fail closed with the same InvalidArgument
  /// style status used for an absent implementation; neither side is invoked
  /// in those cases.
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
