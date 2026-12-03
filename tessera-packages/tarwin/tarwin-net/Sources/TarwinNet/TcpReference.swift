/// Where a connection reports the sources it no longer needs. `delivered`
/// is true when every byte was acknowledged and false when the connection
/// gave the bytes up. The owner drains it and releases each source.
public final class TcpReferenceSink {
  public var released: [(source: UInt64, delivered: Bool)] = []
  public init() {}
  public func drain() -> [(source: UInt64, delivered: Bool)] {
    let out = released
    released = []
    return out
  }
}
