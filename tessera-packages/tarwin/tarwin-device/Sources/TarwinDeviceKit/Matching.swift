// Match dictionaries and candidate scoring (DeviceKit.md sections 6, A.2).

/// One match-dictionary entry form (Appendix A.2). `present` carries no
/// value: the property exists.
public enum MatchForm: Equatable, Sendable {
  case scalar(PropertyValue)
  case anyOf([PropertyValue])
  case range(UInt64, UInt64)
  case mask(mask: UInt64, bits: UInt64)
  case prefix(String)
  case present

  /// Evaluate the form against a node property. A missing property never
  /// matches anything but is also never present.
  ///
  /// A property whose value is a list (`dt.compatible`, `acpi.cid`,
  /// `net.linkSpeeds`) is every one of its elements: a form that compares a
  /// value matches when the whole value or any element of the list does
  /// (DV-109). A device-tree node is then matched by any one of its
  /// `compatible` strings, as DeviceKit.md section 10.3 requires. Only the
  /// list's own elements are tried, never lists nested inside it.
  public func matches(_ property: PropertyValue?) -> Bool {
    guard let property else { return false }
    if case .present = self { return true }
    if matchesValue(property) { return true }
    guard case .array(let elements) = property else { return false }
    for element in elements where matchesValue(element) { return true }
    return false
  }

  /// The form against one value, with no element-wise reading.
  private func matchesValue(_ property: PropertyValue) -> Bool {
    switch self {
    case .present:
      return true
    case .scalar(let wanted):
      return property == wanted
    case .anyOf(let wanted):
      return wanted.contains(property)
    case .range(let low, let high):
      guard let v = property.numeric, low <= high else { return false }
      return v >= low && v <= high
    case .mask(let mask, let bits):
      guard let v = property.numeric else { return false }
      return v & mask == bits
    case .prefix(let prefix):
      guard case .string(let s) = property else { return false }
      return s.hasPrefix(prefix)
    }
  }
}

/// The registered property namespaces of Appendix A.3. A match key unknown
/// to every registered namespace is rejected at packaging (A.2); the manager
/// applies the same rejection when a dictionary reaches it.
public enum WellKnownProperties {
  public static let names: Set<String> = [
    "pci.vendor", "pci.device", "pci.subsystemVendor", "pci.subsystemDevice", "pci.class",
    "pci.revision", "pci.segment", "pci.bus", "pci.slot", "pci.function",
    "usb.vendor", "usb.product", "usb.bcdDevice", "usb.deviceClass", "usb.deviceSubclass",
    "usb.deviceProtocol", "usb.interfaceClass", "usb.interfaceSubclass", "usb.interfaceProtocol",
    "usb.interfaceNumber", "usb.speed",
    "acpi.hid", "acpi.cid", "acpi.uid", "acpi.adr",
    "dt.compatible", "dt.model", "dt.path",
    "hid.usagePage", "hid.usage", "hid.vendor", "hid.product",
    "display.edid", "display.connectorType", "display.displayId",
    "storage.model", "storage.serial", "storage.firmwareRevision", "storage.capacity",
    "net.macAddress", "net.linkSpeeds",
    "gpu.familyCode", "gpu.revision",
    "power.wakeCapable", "power.removable", "power.selfPowered",
    "node.stableId", "node.location", "node.physicalSlot",
  ]
}

/// A parsed match dictionary. `keys` never contains `score`; the declared
/// score is separated at parse time.
public struct MatchDictionary: Equatable, Sendable {
  public let forms: [(key: String, form: MatchForm)]
  public let score: UInt16

  public static func == (a: MatchDictionary, b: MatchDictionary) -> Bool {
    guard a.score == b.score, a.forms.count == b.forms.count else { return false }
    for i in a.forms.indices where a.forms[i] != b.forms[i] { return false }
    return true
  }

  /// Keys must be registered property names, forms well-formed, score in
  /// 0...1,000. A dictionary with no match keys is not a candidate for any
  /// node: an unconstrained driver would bind to everything.
  public init?(forms: [(key: String, form: MatchForm)], score: UInt16) {
    guard !forms.isEmpty, score <= 1000 else { return nil }
    var seen = Set<String>()
    for (key, form) in forms {
      guard WellKnownProperties.names.contains(key), !seen.contains(key) else { return nil }
      seen.insert(key)
      switch form {
      case .anyOf(let values): guard !values.isEmpty, values.count <= 64 else { return nil }
      case .range(let low, let high): guard low <= high else { return nil }
      case .mask(let mask, let bits):
        // Appendix A.2 names `mask` as the bit-selection value and `bits` as
        // the exact result expected after masking. A nonzero mask with
        // expected bits outside it can never match and is malformed input,
        // not a driver intentionally matching nothing (DV-068).
        guard mask != 0, bits & ~mask == 0 else { return nil }
      case .prefix(let p): guard !p.isEmpty, p.count <= 256 else { return nil }
      case .scalar, .present: break
      }
    }
    self.forms = forms
    self.score = score
  }

  /// Every key must match; the dictionary is a conjunction.
  public func matches(_ properties: [String: PropertyValue]) -> Bool {
    forms.allSatisfy { $0.form.matches(properties[$0.key]) }
  }

  /// Whether this dictionary constrains the device's vendor identity. A
  /// driver whose dictionary names the vendor is a driver of the device's
  /// vendor for scoring rule 3 (DV-007).
  public var constrainsVendor: Bool {
    forms.contains {
      $0.key == "pci.vendor" || $0.key == "usb.vendor" || $0.key == "hid.vendor"
    }
  }

  /// Whether the match is a bus-identity match (vendor-and-device or
  /// vendor-and-product) rather than a class match (section 6.2 rule 1).
  public var isBusIdentity: Bool {
    let keys = Set(forms.map(\.key))
    return (keys.contains("pci.vendor") && keys.contains("pci.device"))
      || (keys.contains("usb.vendor") && keys.contains("usb.product"))
      || (keys.contains("hid.vendor") && keys.contains("hid.product"))
  }

  /// Specificity for scoring rule 1: more matched properties outrank fewer;
  /// within the same count a bus identity outranks a class match (DV-006).
  public var specificity: (count: Int, identity: Bool) {
    (forms.count, isBusIdentity)
  }
}

/// One installed driver's candidacy for a node: the driver package identity,
/// the dictionary that matched, and the Driver API version it targets.
public struct MatchCandidate: Equatable, Sendable {
  public let package: String
  public let driver: String
  public let dictionary: MatchDictionary
  public let driverAPI: DriverAPIVersion
  public init(
    package: String, driver: String, dictionary: MatchDictionary, driverAPI: DriverAPIVersion
  ) {
    self.package = package
    self.driver = driver
    self.dictionary = dictionary
    self.driverAPI = driverAPI
  }
}

/// Rank two candidates for one node by section 6.2 exactly: specificity
/// first, declared score within the same specificity, then vendor origin,
/// then recency. Returns true when `a` outranks `b`. Exact ties keep the
/// earlier-registered order, which the caller preserves by stable insertion.
public func outranks(_ a: MatchCandidate, _ b: MatchCandidate) -> Bool {
  let sa = a.dictionary.specificity
  let sb = b.dictionary.specificity
  if sa.count != sb.count { return sa.count > sb.count }
  if sa.identity != sb.identity { return sa.identity }
  if a.dictionary.score != b.dictionary.score { return a.dictionary.score > b.dictionary.score }
  let va = a.dictionary.constrainsVendor
  let vb = b.dictionary.constrainsVendor
  if va != vb { return va }
  if a.driverAPI != b.driverAPI { return a.driverAPI > b.driverAPI }
  return false
}

/// Order every candidate whose dictionary matches the node's properties and
/// whose Driver API version is inside the window (section 19.2.2: a driver
/// whose version has left the window cannot be bound).
public func rankedCandidates(
  for properties: [String: PropertyValue],
  among candidates: [MatchCandidate],
  windowEnd: DriverAPIVersion
) -> [MatchCandidate] {
  let matching = candidates.filter {
    $0.dictionary.matches(properties) && $0.driverAPI.withinWindow(endingAt: windowEnd)
  }
  // Stable insertion by the ranking order; the candidate count per node is
  // small and the sort must preserve registration order on exact ties.
  var ordered: [MatchCandidate] = []
  for c in matching {
    var i = ordered.count
    while i > 0 && outranks(c, ordered[i - 1]) { i -= 1 }
    ordered.insert(c, at: i)
  }
  return ordered
}
