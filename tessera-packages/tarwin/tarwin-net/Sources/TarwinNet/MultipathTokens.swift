/// Pump-wide MP_CAPABLE receiver-token reservations. Tokens come from three
/// independently owned kinds of state — live connections, half-open listener
/// exchanges and sessions — so the index is reference-counted: adoption can
/// legitimately make a connection and its session reserve the same token,
/// and removing one must not expose the other to collision.
///
/// The registry is class-boxed because listener input is a mutating access
/// to pump-owned state. The key-draw closure can read this independent
/// object without re-entering the listener or scanning unrelated state.
final class MultipathTokenRegistry {
  private var counts: [UInt32: Int] = [:]

  func reserve(_ token: UInt32) {
    counts[token, default: 0] += 1
  }

  func release(_ token: UInt32) {
    // Owner lifecycles are paired exactly once with reservations. A missing
    // count is a kernel accounting bug, not untrusted-input behavior.
    guard let count = counts[token] else { preconditionFailure("unpaired multipath token release") }
    if count == 1 { counts.removeValue(forKey: token) } else { counts[token] = count - 1 }
  }

  func contains(_ token: UInt32) -> Bool {
    counts[token] != nil
  }
}
