import TarwinNetIPv6
/// Fixed subflow-to-connection bindings of one multipath session.
///
/// Allocation-free (decisions NET-036 and NET-163). A pipe's scheduler and
/// integrity geometry already bounds a session at thirty-two live subflows;
/// the pump's reverse binding from session subflow id to connection object is
/// part of that same object geometry. Keeping it inline preserves attach
/// order, costs only the session's bounded subflow population and never
/// grows per peer join. Removal preserves the order of the survivors.
public struct MpSubflowBindings: Sendable {
  public static var capacity: Int { MpSubflowList.capacity }
  public private(set) var count = 0
  private var subflows = InlineArray<32, UInt64>(repeating: 0)
  private var connections = InlineArray<32, UInt64>(repeating: 0)

  public init() {}
  public var isEmpty: Bool { count == 0 }

  /// Whether `subflow` is currently bound.
  public func contains(subflow: UInt64) -> Bool {
    var index = 0
    while index < count {
      if subflows[index] == subflow { return true }
      index += 1
    }
    return false
  }

  /// The connection bound as `subflow`, or nil when it is absent.
  public func connection(forSubflow subflow: UInt64) -> UInt64? {
    var index = 0
    while index < count {
      if subflows[index] == subflow { return connections[index] }
      index += 1
    }
    return nil
  }

  /// The first attached binding, in attach order.
  public var first: (subflow: UInt64, connection: UInt64)? {
    count == 0 ? nil : (subflow: subflows[0], connection: connections[0])
  }

  /// The greatest session subflow id currently attached, or nil when empty.
  public var maximumSubflow: UInt64? {
    guard count > 0 else { return nil }
    var best = subflows[0]
    var index = 1
    while index < count {
      if subflows[index] > best { best = subflows[index] }
      index += 1
    }
    return best
  }

  /// Attach `connection` as `subflow`. False, changing nothing, when either
  /// identity is already bound or the fixed pipe geometry is full. Both ids
  /// are composition numbers, not wire presence bits, so zero is an ordinary
  /// value exactly as the growing tuple form treated it.
  @discardableResult
  public mutating func insert(subflow: UInt64, connection: UInt64) -> Bool {
    guard count < Self.capacity else { return false }
    var index = 0
    while index < count {
      if subflows[index] == subflow || connections[index] == connection { return false }
      index += 1
    }
    subflows[count] = subflow
    connections[count] = connection
    count += 1
    return true
  }

  /// Remove the binding of `connection`, preserving the attach order of the
  /// survivors. False when no such binding exists.
  @discardableResult
  public mutating func remove(connection: UInt64) -> Bool {
    var index = 0
    while index < count {
      if connections[index] == connection {
        var move = index + 1
        while move < count {
          subflows[move - 1] = subflows[move]
          connections[move - 1] = connections[move]
          move += 1
        }
        subflows[count - 1] = 0
        connections[count - 1] = 0
        count -= 1
        return true
      }
      index += 1
    }
    return false
  }

  /// Visit every binding in attach order. The first argument is the session
  /// subflow id and the second its connection object id. The closure runs
  /// synchronously and must not mutate this binding list.
  public func forEach(_ body: (UInt64, UInt64) -> Void) {
    var index = 0
    while index < count {
      body(subflows[index], connections[index])
      index += 1
    }
  }
}
