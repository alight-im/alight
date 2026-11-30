private enum CanonicalStringItem {
  case value(Range<Int>)
  case end
  case invalid
}

private struct CanonicalStringArrayCursor {
  let reader: ELFReader
  var pos: Int
  let end: Int
  var previous: Range<Int>?
  var needsValue = false

  init?(_ bytes: UnsafeRawBufferPointer) {
    guard bytes.count >= 2, bytes[0] == 91, bytes[bytes.count - 1] == 93 else { return nil }
    reader = ELFReader(bytes: bytes)
    pos = 1
    end = bytes.count - 1
  }

  mutating func next() -> CanonicalStringItem {
    if pos == end { return needsValue ? .invalid : .end }
    guard pos < end, reader.bytes[pos] == 34 else { return .invalid }
    let start = pos + 1
    var scan = JSONNameBytes(r: reader, pos: start, end: end)
    while scan.pos < end && reader.bytes[scan.pos] != 34 {
      guard scan.next() != nil else { return .invalid }
    }
    guard scan.pos < end else { return .invalid }
    let name = start..<scan.pos
    guard reader.wireText(name) else { return .invalid }
    if let old = previous, compareJSONNames(reader, old, reader, name) >= 0 { return .invalid }
    previous = name
    pos = scan.pos + 1
    if pos == end {
      needsValue = false
      return .value(name)
    }
    guard reader.bytes[pos] == 44 else { return .invalid }
    pos += 1
    needsValue = true
    return .value(name)
  }
}

private func compareJSONNames(
  _ ar: ELFReader, _ aa: Range<Int>, _ br: ELFReader, _ bb: Range<Int>
) -> Int {
  var a = JSONNameBytes(r: ar, pos: aa.lowerBound, end: aa.upperBound)
  var b = JSONNameBytes(r: br, pos: bb.lowerBound, end: bb.upperBound)
  while true {
    let av = a.next()
    let bv = b.next()
    if av == nil && bv == nil { return 0 }
    guard let av else { return -1 }
    guard let bv else { return 1 }
    if av != bv { return av < bv ? -1 : 1 }
  }
}

private func validCanonicalStringArray(_ bytes: UnsafeRawBufferPointer) -> Bool {
  guard var cursor = CanonicalStringArrayCursor(bytes) else { return false }
  while true {
    switch cursor.next() {
    case .value: continue
    case .end: return true
    case .invalid: return false
    }
  }
}

/// True when every grant in the image's canonical entitlement array is present
/// in the independently authorized canonical entitlement array. Both arrays
/// use IMAGE-WIRE note 3's exact RFC 8785 encoding. The policy input is not
/// trusted merely because it is canonical; its storage and derivation remain
/// independent evidence supplied by the caller.
public func entitlementGrantsWithinPolicy(
  _ grants: UnsafeRawBufferPointer, authorizedEntitlements: UnsafeRawBufferPointer
) -> Bool {
  guard validCanonicalStringArray(grants), validCanonicalStringArray(authorizedEntitlements),
    var grantCursor = CanonicalStringArrayCursor(grants),
    var policyCursor = CanonicalStringArrayCursor(authorizedEntitlements)
  else { return false }
  let grantReader = ELFReader(bytes: grants)
  let policyReader = ELFReader(bytes: authorizedEntitlements)
  var grant = grantCursor.next()
  var policy = policyCursor.next()
  while case .value(let grantName) = grant {
    var matched = false
    while case .value(let policyName) = policy {
      let order = compareJSONNames(policyReader, policyName, grantReader, grantName)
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
