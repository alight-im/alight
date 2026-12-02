/// Canonical decoded-byte cursor for one RFC 8785 string in the Tessera
/// entitlement array spelling. Input is validated before indexing, so nil
/// after validation means end-of-string.
private struct EntitlementDecodedCursor {
  let bytes: UnsafeRawBufferPointer
  var pos: Int
  let end: Int

  private func hex(_ byte: UInt8) -> UInt8? {
    if (48...57).contains(byte) { return byte - 48 }
    if (97...102).contains(byte) { return byte - 87 }
    return nil
  }

  mutating func next() -> UInt8? {
    guard pos < end else { return nil }
    let first = bytes[pos]
    pos += 1
    if first != 92 {
      guard first >= 32, first != 34 else { return nil }
      return first
    }
    guard pos < end else { return nil }
    let escaped = bytes[pos]
    pos += 1
    switch escaped {
    case 34, 92:
      return escaped
    case 98:
      return 8
    case 116:
      return 9
    case 110:
      return 10
    case 102:
      return 12
    case 114:
      return 13
    case 117:
      guard end - pos >= 4, bytes[pos] == 48, bytes[pos + 1] == 48,
        let high = hex(bytes[pos + 2]), let low = hex(bytes[pos + 3])
      else { return nil }
      let value = high << 4 | low
      pos += 4
      switch value {
      case 0...7, 11, 14...31:
        return value
      default:
        return nil
      }
    default:
      return nil
    }
  }
}

private func validUtf8EntitlementName(
  _ bytes: UnsafeRawBufferPointer, _ span: Range<Int>
) -> Bool {
  if span.isEmpty { return false }
  var index = span.lowerBound
  while index < span.upperBound {
    let first = bytes[index]
    index += 1
    if first < 128 { continue }
    guard first >= 0xc2, first <= 0xf4 else { return false }
    let continuationCount = first < 0xe0 ? 1 : (first < 0xf0 ? 2 : 3)
    guard continuationCount <= span.upperBound - index else { return false }
    let second = bytes[index]
    if (first == 0xe0 && second < 0xa0) || (first == 0xed && second >= 0xa0)
      || (first == 0xf0 && second < 0x90) || (first == 0xf4 && second >= 0x90)
    {
      return false
    }
    for continuation in index..<(index + continuationCount)
    where bytes[continuation] & 0xc0 != 0x80 {
      return false
    }
    index += continuationCount
  }
  return true
}

/// Compare two encoded entitlement names by their decoded byte sequences.
/// Ranges are content ranges excluding the surrounding quotes in their
/// respective immutable arrays.
public func compareCanonicalEntitlementNames(
  _ leftBytes: UnsafeRawBufferPointer, _ left: Range<Int>,
  _ rightBytes: UnsafeRawBufferPointer, _ right: Range<Int>
) -> Int {
  var a = EntitlementDecodedCursor(bytes: leftBytes, pos: left.lowerBound, end: left.upperBound)
  var b = EntitlementDecodedCursor(bytes: rightBytes, pos: right.lowerBound, end: right.upperBound)
  while true {
    let av = a.next()
    let bv = b.next()
    if av == nil, bv == nil { return 0 }
    guard let av else { return -1 }
    guard let bv else { return 1 }
    if av != bv { return av < bv ? -1 : 1 }
  }
}

private func compareDecodedEntitlement(
  _ bytes: UnsafeRawBufferPointer, _ encoded: Range<Int>, plain: UnsafeBufferPointer<UInt8>
) -> Int {
  var a = EntitlementDecodedCursor(bytes: bytes, pos: encoded.lowerBound, end: encoded.upperBound)
  var plainIndex = 0
  while true {
    let av = a.next()
    let bv = plainIndex < plain.count ? plain[plainIndex] : nil
    if av == nil, bv == nil { return 0 }
    guard let av else { return -1 }
    guard let bv else { return 1 }
    if av != bv { return av < bv ? -1 : 1 }
    plainIndex += 1
  }
}

public enum CanonicalEntitlementItem: Equatable {
  case value(Range<Int>)
  case end
  case invalid
}

/// Non-allocating cursor over IMAGE-WIRE note 3's exact canonical array. The
/// input must remain immutable while the cursor is in use. A cursor validates
/// syntax, UTF-8, canonical escape spelling, decoded ordering and duplicates;
/// it does not establish that any entitlement is authorized.
public struct CanonicalEntitlementCursor {
  private let bytes: UnsafeRawBufferPointer
  private var pos: Int
  private let end: Int
  private var previous: Range<Int>?
  private var needsValue = false
  private var failed = false

  public init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count >= 2, bytes[0] == 91, bytes[bytes.count - 1] == 93 else { return nil }
    self.bytes = bytes
    pos = 1
    end = bytes.count - 1
  }

  public mutating func next() -> CanonicalEntitlementItem {
    if failed { return .invalid }
    func fail() -> CanonicalEntitlementItem {
      // The cursor is consumed after malformed input; recovery by reading a
      // later byte cannot make the canonical array valid.
      self.failed = true
      return .invalid
    }
    if pos == end { return needsValue ? fail() : .end }
    guard pos < end, bytes[pos] == 34 else { return fail() }
    let start = pos + 1
    var scan = start
    while scan < end, bytes[scan] != 34 {
      var decoded = EntitlementDecodedCursor(bytes: bytes, pos: scan, end: end)
      guard decoded.next() != nil else { return fail() }
      scan = decoded.pos
    }
    guard scan < end else { return fail() }
    let name = start..<scan
    guard validUtf8EntitlementName(bytes, name) else { return fail() }
    if let previous,
      compareCanonicalEntitlementNames(bytes, previous, bytes, name) >= 0
    {
      return fail()
    }
    previous = name
    pos = scan + 1
    if pos == end {
      needsValue = false
      return .value(name)
    }
    guard bytes[pos] == 44 else { return fail() }
    pos += 1
    needsValue = true
    return .value(name)
  }
}

private func validCanonicalEntitlementArray(_ bytes: UnsafeRawBufferPointer) -> Bool {
  guard var cursor = CanonicalEntitlementCursor(bytes) else { return false }
  while true {
    switch cursor.next() {
    case .value:
      continue
    case .end:
      return true
    case .invalid:
      return false
    }
  }
}

/// True when every grant in the first canonical array is present in the
/// independently authorized second array. Both inputs are validated to their
/// ends and remain immutable for the comparison. This merge validation
/// allocates nothing and is used at image admission; runtime exact-name
/// queries use the indexed form below.
public func canonicalEntitlementArraysSubset(
  grants: UnsafeRawBufferPointer, authorizedEntitlements: UnsafeRawBufferPointer
) -> Bool {
  guard validCanonicalEntitlementArray(grants),
    validCanonicalEntitlementArray(authorizedEntitlements),
    var grantCursor = CanonicalEntitlementCursor(grants),
    var policyCursor = CanonicalEntitlementCursor(authorizedEntitlements)
  else { return false }
  var grant = grantCursor.next()
  var policy = policyCursor.next()
  while case .value(let grantName) = grant {
    var matched = false
    while case .value(let policyName) = policy {
      let order = compareCanonicalEntitlementNames(
        authorizedEntitlements, policyName, grants, grantName)
      if order == 0 {
        matched = true
        policy = policyCursor.next()
        break
      }
      if order > 0 { return false }
      policy = policyCursor.next()
    }
    guard matched else { return false }
    grant = grantCursor.next()
  }
  if case .invalid = grant { return false }
  return true
}

/// A validated entitlement array indexed in decoded canonical order. The
/// index borrows both the canonical bytes and caller-supplied name storage;
/// the caller must keep both alive and immutable for the index's lifetime.
/// This borrow is deliberate kernel interface structure: indexing a signed
/// entitlement record never allocates implicitly.
public struct CanonicalEntitlementIndex {
  private let bytes: UnsafeRawBufferPointer
  private let names: UnsafeBufferPointer<Range<Int>>

  /// Conservative capacity sufficient for any canonical array of `byteCount`
  /// bytes. Every valid name occupies at least two quotes and one content byte.
  public static func nameStorageCapacity(forCanonicalByteCount byteCount: Int) -> Int {
    byteCount / 3 + 1
  }

  public init?(
    canonicalJSON bytes: UnsafeRawBufferPointer,
    nameStorage: UnsafeMutableBufferPointer<Range<Int>>
  ) {
    guard var cursor = CanonicalEntitlementCursor(bytes) else { return nil }
    var count = 0
    while true {
      switch cursor.next() {
      case .value(let name):
        guard count < nameStorage.count else { return nil }
        nameStorage[count] = name
        count += 1
      case .end:
        self.bytes = bytes
        names = UnsafeBufferPointer(start: nameStorage.baseAddress, count: count)
        return
      case .invalid:
        return nil
      }
    }
  }

  /// Exact decoded-name membership. There is no wildcard expansion in the
  /// kernel: `tessera.ember.*` in the specification names a family of
  /// individual entitlements, each of which must itself be granted.
  public func contains(utf8Name name: UnsafeBufferPointer<UInt8>) -> Bool {
    var low = 0
    var high = names.count
    while low < high {
      let middle = low + (high - low) / 2
      let order = compareDecodedEntitlement(bytes, names[middle], plain: name)
      if order == 0 { return true }
      if order < 0 {
        low = middle + 1
      } else {
        high = middle
      }
    }
    return false
  }

  /// Every grant in this set must independently appear in the policy set.
  /// Each grant is resolved by binary search rather than by rescanning the
  /// authorized policy.
  public func isSubset(of policy: CanonicalEntitlementIndex) -> Bool {
    for name in names {
      var low = 0
      var high = policy.names.count
      var matched = false
      while low < high {
        let middle = low + (high - low) / 2
        let order = compareCanonicalEntitlementNames(
          policy.bytes, policy.names[middle], bytes, name)
        if order == 0 {
          matched = true
          break
        }
        if order < 0 {
          low = middle + 1
        } else {
          high = middle
        }
      }
      guard matched else { return false }
    }
    return true
  }
}

private func canonicalIndexContains(
  _ signed: CanonicalEntitlementIndex, wireName: StaticString
) -> Bool {
  // StaticString bytes have process lifetime, so this buffer borrow is both
  // exact and allocation-free. The signed index remains the only input whose
  // lifetime the caller must pin.
  let name = UnsafeBufferPointer(
    start: wireName.utf8Start, count: wireName.utf8CodeUnitCount)
  return signed.contains(utf8Name: name)
}

/// Translate the signed canonical entitlement array into the kernel's fixed
/// entitlement mask. Unknown and Ember names remain string-granted authority;
/// they are not silently dropped, but they do not set unrelated mask bits.
/// The eight section 25.4 names are unrolled rather than stored in a Swift
/// array: this mask translation is kernel admission code and must not make a
/// heap allocation to describe its own constant table.
public func kernelEntitlementMask(_ signed: CanonicalEntitlementIndex) -> UInt64 {
  var mask: UInt64 = 0
  if canonicalIndexContains(signed, wireName: "tessera.tir.dynamic") {
    mask |= UInt64(1) << KernelEntitlement.dynamicTIR.rawValue
  }
  if canonicalIndexContains(signed, wireName: "tessera.network.client") {
    mask |= UInt64(1) << KernelEntitlement.networkClient.rawValue
  }
  if canonicalIndexContains(signed, wireName: "tessera.network.server") {
    mask |= UInt64(1) << KernelEntitlement.networkServer.rawValue
  }
  if canonicalIndexContains(signed, wireName: "tessera.network.local") {
    mask |= UInt64(1) << KernelEntitlement.networkLocal.rawValue
  }
  if canonicalIndexContains(signed, wireName: "tessera.network.vpn") {
    mask |= UInt64(1) << KernelEntitlement.networkVPN.rawValue
  }
  if canonicalIndexContains(signed, wireName: "tessera.hypervisor") {
    mask |= UInt64(1) << KernelEntitlement.hypervisor.rawValue
  }
  if canonicalIndexContains(signed, wireName: "tessera.scheduling.realtime") {
    mask |= UInt64(1) << KernelEntitlement.realtimeScheduling.rawValue
  }
  if canonicalIndexContains(signed, wireName: "tessera.memory.extended-limit") {
    mask |= UInt64(1) << KernelEntitlement.extendedMemoryLimit.rawValue
  }
  return mask
}

private let emberEntitlementPrefix: StaticString = "tessera.ember."

/// The kernel entitlement query used by GPU drivers for Ember policy. The
/// queried bytes are one complete, exact entitlement name in the
/// `tessera.ember.` namespace. Both the signed image grants and the job's
/// ceiling must contain that same name; a prefix or wildcard grant never
/// satisfies it.
public func emberEntitlementGranted(
  exactUtf8Name name: UnsafeBufferPointer<UInt8>,
  signed: CanonicalEntitlementIndex,
  jobCeiling: CanonicalEntitlementIndex
) -> Bool {
  guard name.count > emberEntitlementPrefix.utf8CodeUnitCount else { return false }
  for index in 0..<emberEntitlementPrefix.utf8CodeUnitCount
  where name[index] != emberEntitlementPrefix.utf8Start[index] {
    return false
  }
  return signed.contains(utf8Name: name) && jobCeiling.contains(utf8Name: name)
}
