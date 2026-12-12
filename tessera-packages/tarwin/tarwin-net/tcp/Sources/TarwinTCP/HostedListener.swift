#if !hasFeature(Embedded)

/// Hosted allocation and array forms over the fixed-memory listener. The
/// kernel profile uses caller-owned storage and closure emission directly;
/// nothing in the fixed core depends on this file.
extension TcpListenerMssTable {
  /// Copy a Swift array of one to eight entries. The array is not retained.
  public init?(_ source: [UInt16]) {
    guard let value = source.withUnsafeBufferPointer({ TcpListenerMssTable(copying: $0) })
    else { return nil }
    self = value
  }
}

/// Owner of the fixed tables a hosted listener uses. Allocation is explicit
/// and bounded at construction; the transport core itself still cannot
/// resize or allocate behind the composition's back.
public final class TcpListenerHostedStorage {
  public let halfOpen: UnsafeMutableBufferPointer<TcpHalfOpen>
  public let accept: UnsafeMutableBufferPointer<TcpListenerKey>

  public init?(backlogCapacity: Int, acceptCapacity: Int) {
    guard backlogCapacity >= 0, acceptCapacity >= 0 else { return nil }
    halfOpen = .allocate(capacity: backlogCapacity)
    accept = .allocate(capacity: acceptCapacity)
    let emptyHalfOpen = TcpHalfOpen(
      key: TcpListenerKey(low: 0, high: 0), iss: TcpSequenceNumber(0),
      irs: TcpSequenceNumber(0), peerMaximumSegmentSize: 0, peerWindowScale: nil,
      timestamps: false, selectiveAcknowledgments: false, now: 0,
      retransmissionInterval: 0)
    halfOpen.initialize(repeating: emptyHalfOpen)
    accept.initialize(repeating: TcpListenerKey(low: 0, high: 0))
  }

  deinit {
    halfOpen.deinitialize()
    accept.deinitialize()
    halfOpen.deallocate()
    accept.deallocate()
  }
}

extension TcpListenerCore {
  /// Install a Swift array secret over caller-owned tables. The array is
  /// normalized before the initializer returns and is not retained.
  public init?(
    configuration: TcpListenerConfiguration = TcpListenerConfiguration(), secret: [UInt8],
    halfOpenStorage: UnsafeMutableBufferPointer<TcpHalfOpen>,
    acceptStorage: UnsafeMutableBufferPointer<TcpListenerKey>
  ) {
    guard
      let value = secret.withUnsafeBufferPointer({
        TcpListenerCore(
          configuration: configuration, secret: $0,
          halfOpenStorage: halfOpenStorage, acceptStorage: acceptStorage)
      })
    else { return nil }
    self = value
  }

  /// Replace the secret with one held in a Swift array. The array is not
  /// retained.
  public mutating func rotateSecret(_ secret: [UInt8]) {
    secret.withUnsafeBufferPointer { rotateSecret($0) }
  }

  /// Hosted compatibility form that collects synchronous directives in an
  /// array. The fixed core itself emits them without allocating.
  @discardableResult
  public mutating func input(
    _ segment: TcpSegmentView, key: TcpListenerKey, now: UInt64,
    fastOpenAuthority: TcpFastOpenCookieAuthority? = nil,
    fastOpenClient: UnsafeBufferPointer<UInt8>? = nil
  ) -> (directives: [TcpListenerDirective], events: TcpListenerEvents) {
    var directives: [TcpListenerDirective] = []
    let events = input(
      segment, key: key, now: now, fastOpenAuthority: fastOpenAuthority,
      fastOpenClient: fastOpenClient
    ) { directive in
      directives.append(directive)
    }
    return (directives, events)
  }

  /// Hosted compatibility form that collects timer results in arrays. The
  /// fixed core reports them through closures without allocating.
  public mutating func poll(now: UInt64) -> (retransmit: [TcpListenerKey], abandoned: [TcpListenerKey]) {
    var retransmitKeys: [TcpListenerKey] = []
    var abandonedKeys: [TcpListenerKey] = []
    poll(
      now: now,
      retransmit: { retransmitKeys.append($0) },
      abandoned: { abandonedKeys.append($0) })
    return (retransmitKeys, abandonedKeys)
  }
}

#endif
