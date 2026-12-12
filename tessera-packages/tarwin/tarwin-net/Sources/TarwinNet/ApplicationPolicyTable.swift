import TarwinNetIPv6
/// Per-application interface policy of one worker (Tarwin §21.3 rule 2):
/// which application each endpoint object belongs to, which applications
/// the network service has barred from the interface, and which endpoints a
/// denial has already revoked. A worker serves one interface generation, so
/// "which interfaces an application may use" is one bit per application
/// here.
///
/// Allocation-free (decisions NET-036, NET-050). All state lives in words
/// the owner supplies, sized by `storageWords(endpoints:applications:)`:
/// two `WordMap`s, one keyed by endpoint and one by application, and the
/// endpoints of an application form a doubly linked list through the
/// endpoint records. Every operation is a fixed number of map lookups, so
/// none costs more as other applications or their endpoints grow; walking
/// an application's endpoints costs one lookup per endpoint of that
/// application. Copies of this value name the same storage.
///
/// Storage layout, in 64-bit words:
///   0 endpoint capacity, 1 application capacity,
///   then the endpoint map (values: application, previous endpoint, next
///   endpoint, flags: bit 0 revoked, bit 1 has a previous, bit 2 has a
///   next),
///   then the application map (values: first endpoint, endpoints held,
///   flags: bit 0 denied). An application has a record while it is denied
///   or holds an endpoint.
public struct ApplicationPolicyTable {
  private let endpoints: WordMap
  private let applications: WordMap

  private static var header: Int { 2 }
  private static var endpointValues: Int { 4 }
  private static var applicationValues: Int { 3 }

  private static var revokedBit: UInt64 { 1 }
  private static var previousBit: UInt64 { 2 }
  private static var nextBit: UInt64 { 4 }
  private static var deniedBit: UInt64 { 1 }

  /// Words of storage a table of `endpoints` endpoint objects and
  /// `applications` applications needs; nil when either is outside
  /// 1...WordMap.capacityLimit.
  public static func storageWords(endpoints: Int, applications: Int) -> Int? {
    guard
      let first = WordMap.storageWords(capacity: endpoints, valueWords: endpointValues),
      let second = WordMap.storageWords(capacity: applications, valueWords: applicationValues)
    else { return nil }
    return header + first + second
  }

  /// Format `storage` as an empty table. Nil when the storage is shorter
  /// than `storageWords(endpoints:applications:)`.
  public init?(
    formatting storage: UnsafeMutableBufferPointer<UInt64>, endpoints: Int, applications: Int
  ) {
    guard
      let first = WordMap.storageWords(capacity: endpoints, valueWords: Self.endpointValues),
      let second = WordMap.storageWords(capacity: applications, valueWords: Self.applicationValues),
      storage.count >= Self.header + first + second
    else { return nil }
    // Invariant: the guard proved both ranges are inside `storage`.
    let endpointWords = UnsafeMutableBufferPointer(rebasing: storage[Self.header..<Self.header + first])
    let applicationWords = UnsafeMutableBufferPointer(
      rebasing: storage[Self.header + first..<Self.header + first + second])
    guard
      let endpointMap = WordMap(
        formatting: endpointWords, capacity: endpoints, valueWords: Self.endpointValues),
      let applicationMap = WordMap(
        formatting: applicationWords, capacity: applications, valueWords: Self.applicationValues)
    else { return nil }
    storage[0] = UInt64(endpoints)
    storage[1] = UInt64(applications)
    self.endpoints = endpointMap
    self.applications = applicationMap
  }

  /// Use `storage` a table was formatted in. Nil when its header does not
  /// describe a table that fits the storage.
  public init?(attaching storage: UnsafeMutableBufferPointer<UInt64>) {
    guard storage.count >= Self.header, storage[0] <= UInt64(WordMap.capacityLimit),
      storage[1] <= UInt64(WordMap.capacityLimit),
      let first = WordMap.storageWords(capacity: Int(storage[0]), valueWords: Self.endpointValues),
      let second = WordMap.storageWords(
        capacity: Int(storage[1]), valueWords: Self.applicationValues),
      storage.count >= Self.header + first + second
    else { return nil }
    // Invariant: the guard proved both ranges are inside `storage`.
    let endpointWords = UnsafeMutableBufferPointer(rebasing: storage[Self.header..<Self.header + first])
    let applicationWords = UnsafeMutableBufferPointer(
      rebasing: storage[Self.header + first..<Self.header + first + second])
    guard let endpointMap = WordMap(attaching: endpointWords),
      let applicationMap = WordMap(attaching: applicationWords),
      endpointMap.capacity == Int(storage[0]), endpointMap.valueWords == Self.endpointValues,
      applicationMap.capacity == Int(storage[1]),
      applicationMap.valueWords == Self.applicationValues
    else { return nil }
    endpoints = endpointMap
    applications = applicationMap
  }

  /// Endpoint objects attributed, and the most the table holds.
  public var endpointCount: Int { endpoints.count }
  public var endpointCapacity: Int { endpoints.capacity }
  /// Applications that are denied or hold an endpoint, and the most the
  /// table holds.
  public var applicationCount: Int { applications.count }
  public var applicationCapacity: Int { applications.capacity }

  /// Attribute endpoint `koid` to `application`. An endpoint already
  /// attributed to another application moves, and is no longer revoked:
  /// that is a new object taking over the identity. False, changing
  /// nothing, when the table has no room for the endpoint or for the
  /// application's record.
  @discardableResult
  public func attribute(_ koid: UInt64, to application: UInt64) -> Bool {
    let known = applications.contains(application)
    if let held = endpoints.position(of: koid) {
      if endpoints[held, 0] == application { return true }
      guard known || applications.count < applications.capacity else { return false }
      forget(koid)
    } else {
      guard endpoints.count < endpoints.capacity,
        known || applications.count < applications.capacity
      else { return false }
    }
    // Invariant: the checks above left room in both maps, so neither
    // insertion is refused.
    guard let owner = applications.insert(application), let record = endpoints.insert(koid)
    else { return false }
    endpoints[record, 0] = application
    endpoints[record, 3] = 0
    if applications[owner, 1] > 0 {
      let head = applications[owner, 0]
      endpoints[record, 2] = head
      endpoints[record, 3] = Self.nextBit
      if let after = endpoints.position(of: head) {
        endpoints[after, 1] = koid
        endpoints[after, 3] |= Self.previousBit
      }
    }
    applications[owner, 0] = koid
    applications[owner, 1] &+= 1
    return true
  }

  /// Drop endpoint `koid`: its attribution and its revocation.
  public func forget(_ koid: UInt64) {
    guard let record = endpoints.position(of: koid) else { return }
    let application = endpoints[record, 0]
    let flags = endpoints[record, 3]
    let previous = endpoints[record, 1]
    let next = endpoints[record, 2]
    if flags & Self.nextBit != 0, let after = endpoints.position(of: next) {
      if flags & Self.previousBit != 0 {
        endpoints[after, 1] = previous
      } else {
        endpoints[after, 1] = 0
        endpoints[after, 3] &= ~Self.previousBit
      }
    }
    if flags & Self.previousBit != 0, let before = endpoints.position(of: previous) {
      if flags & Self.nextBit != 0 {
        endpoints[before, 2] = next
      } else {
        endpoints[before, 2] = 0
        endpoints[before, 3] &= ~Self.nextBit
      }
    }
    _ = endpoints.remove(koid)
    guard let owner = applications.position(of: application) else { return }
    if flags & Self.previousBit == 0 { applications[owner, 0] = next }
    applications[owner, 1] &-= 1
    if applications[owner, 1] == 0 {
      applications[owner, 0] = 0
      if applications[owner, 2] & Self.deniedBit == 0 { _ = applications.remove(application) }
    }
  }

  /// The application endpoint `koid` is attributed to.
  public func application(of koid: UInt64) -> UInt64? {
    guard let record = endpoints.position(of: koid) else { return nil }
    return endpoints[record, 0]
  }

  /// The outcome of `deny`.
  public enum Denial: Sendable {
    /// The application was allowed and is now denied.
    case denied
    /// It was already denied.
    case unchanged
    /// The table has no room for the application's record; nothing changed.
    case full
  }

  /// Bar `application` from the interface.
  public func deny(_ application: UInt64) -> Denial {
    guard let owner = applications.insert(application) else { return .full }
    if applications[owner, 2] & Self.deniedBit != 0 { return .unchanged }
    applications[owner, 2] |= Self.deniedBit
    return .denied
  }

  /// Let `application` use the interface again. Endpoints already revoked
  /// stay revoked.
  public func allow(_ application: UInt64) {
    guard let owner = applications.position(of: application) else { return }
    applications[owner, 2] &= ~Self.deniedBit
    if applications[owner, 1] == 0 { _ = applications.remove(application) }
  }

  public func isDenied(_ application: UInt64) -> Bool {
    guard let owner = applications.position(of: application) else { return false }
    return applications[owner, 2] & Self.deniedBit != 0
  }

  /// Mark endpoint `koid` revoked: unusable for the rest of the object's
  /// life, even when its application is allowed again. False when the
  /// endpoint is not attributed.
  @discardableResult
  public func revoke(_ koid: UInt64) -> Bool {
    guard let record = endpoints.position(of: koid) else { return false }
    endpoints[record, 3] |= Self.revokedBit
    return true
  }

  public func isRevoked(_ koid: UInt64) -> Bool {
    guard let record = endpoints.position(of: koid) else { return false }
    return endpoints[record, 3] & Self.revokedBit != 0
  }

  /// Whether policy refuses traffic on endpoint `koid`: a past denial
  /// revoked it, or its application is barred now.
  public func refuses(_ koid: UInt64) -> Bool {
    guard let record = endpoints.position(of: koid) else { return false }
    if endpoints[record, 3] & Self.revokedBit != 0 { return true }
    return isDenied(endpoints[record, 0])
  }

  /// Endpoints `application` holds.
  public func endpointCount(of application: UInt64) -> Int {
    guard let owner = applications.position(of: application) else { return 0 }
    return Int(applications[owner, 1])
  }

  /// The first endpoint of `application`, most recently attributed first;
  /// `endpoint(after:)` continues the walk. Revoking endpoints during the
  /// walk does not disturb it; attributing or forgetting does.
  public func firstEndpoint(of application: UInt64) -> UInt64? {
    guard let owner = applications.position(of: application), applications[owner, 1] > 0
    else { return nil }
    return applications[owner, 0]
  }

  /// The endpoint after `koid` among its application's.
  public func endpoint(after koid: UInt64) -> UInt64? {
    guard let record = endpoints.position(of: koid), endpoints[record, 3] & Self.nextBit != 0
    else { return nil }
    return endpoints[record, 2]
  }

  /// Move everything into `other`, which must be empty and hold at least
  /// this table's endpoints and applications. False, changing nothing,
  /// otherwise. This table is empty afterwards.
  public func move(into other: ApplicationPolicyTable) -> Bool {
    guard other.endpoints.count == 0, other.applications.count == 0,
      other.endpoints.capacity >= endpoints.count,
      other.applications.capacity >= applications.count
    else { return false }
    return endpoints.move(into: other.endpoints) && applications.move(into: other.applications)
  }
}
