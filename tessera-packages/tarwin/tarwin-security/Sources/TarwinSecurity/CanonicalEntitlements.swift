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
  /// kernel: `tessera.kmetal.*` in the specification names a family of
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

/// Note 7's profile byte (IMAGE-WIRE): which trust and entitlement rules an
/// image is held to.
public enum SignedImageProfile: UInt8, Equatable, Sendable {
  case app = 0
  case system = 1
  case driver = 2
  case kernel = 3
}

/// The kernel's reading of one signed entitlement note.
public enum KernelEntitlementTranslation: Equatable, Sendable {
  /// The note's kernel-enforced grants, one bit per `KernelEntitlement`.
  case granted(KernelEntitlements)
  /// The bytes are not a canonical entitlement array.
  case malformed
  /// The note names an entitlement its image's profile may never carry
  /// (section 25.4: `tessera.network.raw` is granted only to system images).
  case notPermittedForProfile
}

/// The one table of section 25.4 names, with the bit each sets, in canonical
/// (byte) order. KMetal's classes are translated here as well as the gates the
/// kernel itself interprets: a GPU driver's kernel entitlement query reads the
/// same effective process word. Names outside the table (a service's) set no
/// bit. It is a switch rather than an array because this is admission code and
/// may not allocate to describe its own constants.
private func governedEntitlement(_ position: Int) -> (StaticString, KernelEntitlement)? {
  switch position {
  case 0: return ("tessera.driver", .driver)
  case 1: return ("tessera.hypervisor", .hypervisor)
  // GP-073: KMetal's seven operation classes, in canonical byte order.
  case 2: return ("tessera.kmetal.compute", .kmetalCompute)
  case 3: return ("tessera.kmetal.low-latency-present", .kmetalLowLatencyPresent)
  case 4: return ("tessera.kmetal.performance", .kmetalPerformance)
  case 5: return ("tessera.kmetal.protected", .kmetalProtected)
  case 6: return ("tessera.kmetal.render", .kmetalRender)
  case 7: return ("tessera.kmetal.video-decode", .kmetalVideoDecode)
  case 8: return ("tessera.kmetal.video-encode", .kmetalVideoEncode)
  case 9: return ("tessera.memory.extended-limit", .extendedMemoryLimit)
  case 10: return ("tessera.network.client", .networkClient)
  case 11: return ("tessera.network.local", .networkLocal)
  case 12: return ("tessera.network.raw", .networkRaw)
  case 13: return ("tessera.network.server", .networkServer)
  case 14: return ("tessera.network.vpn", .networkVPN)
  // TW-038: the timer and power calls' two entitlements.
  case 15: return ("tessera.power.wake", .powerWake)
  case 16: return ("tessera.power.wakelock", .powerWakeLock)
  // TW-025: section 25.4's name and LibTessera's name are one entitlement.
  case 17: return ("tessera.scheduling.realtime", .realtimeScheduling)
  case 18: return ("tessera.thread.realtime", .realtimeScheduling)
  case 19: return ("tessera.tir.dynamic", .dynamicTIR)
  default: return nil
  }
}

/// Matches the names of one canonical array, presented in their canonical
/// order, against the governed table. Both sequences ascend, so the whole
/// array costs one comparison a name plus the table's length.
private struct GovernedEntitlementMatcher {
  private var position = 0

  mutating func match(
    _ bytes: UnsafeRawBufferPointer, _ name: Range<Int>
  ) -> KernelEntitlement? {
    while let (wireName, entitlement) = governedEntitlement(position) {
      // StaticString bytes have process lifetime, so this borrow is exact
      // and allocation-free.
      let order = compareDecodedEntitlement(
        bytes, name,
        plain: UnsafeBufferPointer(
          start: wireName.utf8Start, count: wireName.utf8CodeUnitCount))
      if order < 0 { return nil }
      position += 1
      if order == 0 { return entitlement }
    }
    return nil
  }
}

private func kernelEntitlementPermitted(
  _ entitlement: KernelEntitlement, profile: SignedImageProfile
) -> Bool {
  switch entitlement {
  // TW-029: raw and ICMP endpoints belong to system images alone.
  case .networkRaw: return profile == .system
  // TW-032: contiguous memory and cache policy belong to system and driver
  // images; the kernel image is not a process and carries no entitlements.
  case .driver: return profile == .system || profile == .driver
  default: return true
  }
}

/// Translate a signed canonical entitlement array (note 3) into the kernel's
/// fixed entitlement mask, in one pass and without allocating. The array is
/// validated to its end; a note naming an entitlement its profile may not
/// carry is refused whole rather than read with that name dropped, so an
/// image never runs with less authority than its signature states.
public func kernelEntitlementTranslation(
  canonicalJSON bytes: UnsafeRawBufferPointer, profile: SignedImageProfile
) -> KernelEntitlementTranslation {
  guard var cursor = CanonicalEntitlementCursor(bytes) else { return .malformed }
  var mask: UInt64 = 0
  var permitted = true
  var governed = GovernedEntitlementMatcher()
  while true {
    switch cursor.next() {
    case .value(let name):
      guard let entitlement = governed.match(bytes, name) else { continue }
      if !kernelEntitlementPermitted(entitlement, profile: profile) { permitted = false }
      mask |= UInt64(1) << entitlement.rawValue
    case .end:
      return permitted ? .granted(KernelEntitlements(mask: mask)) : .notPermittedForProfile
    case .invalid:
      return .malformed
    }
  }
}

/// The same translation over an already validated index. Nil when the note
/// names an entitlement the profile may not carry.
public func kernelEntitlementMask(
  _ signed: CanonicalEntitlementIndex, profile: SignedImageProfile
) -> UInt64? {
  signed.kernelMask(profile: profile)
}

extension CanonicalEntitlementIndex {
  fileprivate func kernelMask(profile: SignedImageProfile) -> UInt64? {
    var mask: UInt64 = 0
    var governed = GovernedEntitlementMatcher()
    for name in names {
      guard let entitlement = governed.match(bytes, name) else { continue }
      guard kernelEntitlementPermitted(entitlement, profile: profile) else { return nil }
      mask |= UInt64(1) << entitlement.rawValue
    }
    return mask
  }
}

private func utf8Name(_ name: UnsafeBufferPointer<UInt8>, is literal: StaticString) -> Bool {
  guard name.count == literal.utf8CodeUnitCount else { return false }
  for index in name.indices where name[index] != literal.utf8Start[index] { return false }
  return true
}

/// Whether `name` is one of section 25.4's seven KMetal entitlement names.
/// Unknown names in the namespace are not authority a driver may query.
public func kmetalEntitlementNameIsGoverned(_ name: UnsafeBufferPointer<UInt8>) -> Bool {
  utf8Name(name, is: "tessera.kmetal.compute")
    || utf8Name(name, is: "tessera.kmetal.low-latency-present")
    || utf8Name(name, is: "tessera.kmetal.performance")
    || utf8Name(name, is: "tessera.kmetal.protected")
    || utf8Name(name, is: "tessera.kmetal.render")
    || utf8Name(name, is: "tessera.kmetal.video-decode")
    || utf8Name(name, is: "tessera.kmetal.video-encode")
}

/// The kernel entitlement query used by GPU drivers for KMetal policy. The
/// queried bytes are one complete, exact entitlement name of section 25.4.
/// Both the signed image grants and the job's ceiling must contain that same
/// name; a prefix, wildcard or unknown KMetal name never satisfies it.
public func kmetalEntitlementGranted(
  exactUtf8Name name: UnsafeBufferPointer<UInt8>,
  signed: CanonicalEntitlementIndex,
  jobCeiling: CanonicalEntitlementIndex
) -> Bool {
  guard kmetalEntitlementNameIsGoverned(name) else { return false }
  return signed.contains(utf8Name: name) && jobCeiling.contains(utf8Name: name)
}
