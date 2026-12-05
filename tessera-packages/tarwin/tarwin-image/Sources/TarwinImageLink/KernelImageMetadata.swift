import TarwinImage

/// A Tessera train or TIR version: year, month, week (TIR §24.1).
public struct KernelImageVersion: Equatable, Sendable {
  public let year: UInt8
  public let month: UInt8
  public let week: UInt8
  public init(year: UInt8, month: UInt8, week: UInt8) {
    self.year = year
    self.month = month
    self.week = week
  }

  /// Parse `year.month.week`.
  public init?(_ text: String) {
    let parts = text.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 3, let year = UInt8(parts[0]), let month = UInt8(parts[1]),
      let week = UInt8(parts[2])
    else { return nil }
    self.init(year: year, month: month, week: week)
  }
}

/// What an image is in the boot set (§6.3, §7.1 note 7): its profile and
/// image kind. The kernel is the default; the other roles are the early
/// images a boot set carries beside it, linked the same way when they are
/// self-contained (no imports).
public enum ImageRole: Equatable, Sendable {
  case kernel
  /// `tessera.init`, `devicekit.manager`: profile `system`, an executable.
  case systemExecutable
  /// `LibTessera`: profile `system`, a framework; it has no entry point.
  case systemFramework
  /// A boot-device driver: profile `driver`.
  case driver

  public init?(_ text: String) {
    switch text {
    case "kernel": self = .kernel
    case "system-executable": self = .systemExecutable
    case "system-framework": self = .systemFramework
    case "driver": self = .driver
    default: return nil
    }
  }

  /// Note 7 descriptor: profile, image kind.
  var profileDescriptor: [UInt8] {
    switch self {
    case .kernel: return [3, 4]
    case .systemExecutable: return [1, 0]
    case .systemFramework: return [1, 1]
    case .driver: return [2, 3]
    }
  }

  var hasEntry: Bool { self != .systemFramework }
}

public enum KernelScalableVectors: Equatable, Sendable {
  case agnostic
  case fixed(vscale: UInt8)
}

/// The explicit metadata a kernel image carries in its Tessera notes
/// (§7.1 notes 4 and 5). Nothing is inferred: a link without it fails.
public struct KernelImageMetadata: Equatable, Sendable {
  public var buildTrain: KernelImageVersion
  public var tirVersion: KernelImageVersion
  public var expiryTrain: KernelImageVersion
  /// TVISA target name, for example `aarch64.base`.
  public var target: String
  /// The complete TVISA feature set of the target.
  public var features: [String]
  public var scalableVectors: KernelScalableVectors
  /// Note 7; the kernel unless set otherwise.
  public var role: ImageRole = .kernel
  /// Note 3: the exact canonical entitlement array (RFC 8785 spelling of a
  /// sorted, duplicate-free JSON array of entitlement names) the image
  /// carries. The kernel and every image without granted entitlements carry
  /// the empty array; a boot-set driver or system image that must hold
  /// entitlements carries them here, inside what note 2's signature covers.
  public var entitlements: [UInt8] = [91, 93]

  public init(
    buildTrain: KernelImageVersion, tirVersion: KernelImageVersion,
    expiryTrain: KernelImageVersion, target: String, features: [String],
    scalableVectors: KernelScalableVectors
  ) {
    self.buildTrain = buildTrain
    self.tirVersion = tirVersion
    self.expiryTrain = expiryTrain
    self.target = target
    self.features = features
    self.scalableVectors = scalableVectors
  }

  /// Note 4 descriptor.
  func trainDescriptor() -> [UInt8] {
    [buildTrain, tirVersion, expiryTrain].flatMap { [$0.year, $0.month, $0.week] }
  }

  /// Note 5 descriptor: target text, sorted unique feature texts, svec.
  func targetDescriptor() throws(KernelLinkError) -> [UInt8] {
    func text(_ value: String) throws(KernelLinkError) -> [UInt8] {
      let utf8 = Array(value.utf8)
      guard !utf8.isEmpty, utf8.count <= 0xffff, !utf8.contains(0) else {
        throw .metadata("empty, oversized or NUL-bearing name")
      }
      return le16(UInt16(utf8.count)) + utf8
    }
    let sorted = features.map { Array($0.utf8) }.sorted { $0.lexicographicallyPrecedes($1) }
    for index in sorted.indices.dropFirst() where sorted[index] == sorted[index - 1] {
      throw .metadata("duplicate feature name")
    }
    guard sorted.count <= 0xffff else { throw .metadata("too many features") }
    var out = try text(target) + le16(UInt16(sorted.count))
    for name in sorted {
      guard !name.isEmpty, name.count <= 0xffff, !name.contains(0) else {
        throw .metadata("empty, oversized or NUL-bearing feature name")
      }
      out += le16(UInt16(name.count)) + name
    }
    switch scalableVectors {
    case .agnostic: out += [0, 0]
    case .fixed(let vscale):
      guard vscale != 0 else { throw .metadata("fixed vscale must be nonzero") }
      out += [1, vscale]
    }
    return out
  }
}

public enum KernelLinkError: Error, Equatable, Sendable {
  /// The input is not a little-endian ELF64 ET_DYN for the architecture.
  case notPositionIndependentELF(String)
  /// An allocated section outside the kernel image's inventory.
  case foreignSection(String)
  /// Section layout that cannot become page-separated R-X / R / RW loads.
  case layout(String)
  /// §7.5: a relocation other than a relative relocation.
  case nonRelativeRelocation(type: UInt32, offset: UInt64)
  /// A relative relocation whose slot or target is not admissible.
  case relocation(String)
  /// §13.14: a relocated pointer into the code that does not name a landing pad.
  case missingLandingPad(target: UInt64, slot: UInt64)
  case entry(String)
  case metadata(String)
  /// The produced image failed the loader's own inspection.
  case rejectedByLoader
}

func le16(_ value: UInt16) -> [UInt8] { [UInt8(value & 0xff), UInt8(value >> 8)] }
func le32(_ value: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
func le64(_ value: UInt64) -> [UInt8] { (0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
