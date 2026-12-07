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

/// What an image is in Tarwin's native-image format (§7.1 note 7): its
/// profile and image kind. The kernel is the default; the boot-set roles are
/// the early images section 6.3 names. The application, framework and plug-in
/// roles complete the format's valid app/system profile matrix so the same
/// producer and independent verifier do not silently exclude ordinary native
/// images merely because they never enter a boot set.
public enum ImageRole: Equatable, Sendable {
  case kernel
  /// An application executable: profile `app`, kind `executable`.
  case applicationExecutable
  /// An application framework: profile `app`, kind `framework`; it has no
  /// process entry point.
  case applicationFramework
  /// An application plug-in: profile `app`, kind `plug-in`; it has no process
  /// entry point.
  case applicationPlugin
  /// `tessera.init`, `devicekit.manager` or another system executable:
  /// profile `system`, kind `executable`.
  case systemExecutable
  /// `LibTessera` or another system framework: profile `system`, kind
  /// `framework`; it has no entry point.
  case systemFramework
  /// A system plug-in: profile `system`, kind `plug-in`; it has no process
  /// entry point.
  case systemPlugin
  /// A boot-device or system driver: profile `driver`, kind `driver`.
  case driver

  public init?(_ text: String) {
    switch text {
    case "kernel": self = .kernel
    case "app-executable": self = .applicationExecutable
    case "app-framework": self = .applicationFramework
    case "app-plugin": self = .applicationPlugin
    case "system-executable": self = .systemExecutable
    case "system-framework": self = .systemFramework
    case "system-plugin": self = .systemPlugin
    case "driver": self = .driver
    default: return nil
    }
  }

  /// Note 7's exact wire descriptor: profile byte, then image-kind byte.
  public var profileDescriptor: [UInt8] {
    switch self {
    case .kernel: return [3, 4]
    case .applicationExecutable: return [0, 0]
    case .applicationFramework: return [0, 1]
    case .applicationPlugin: return [0, 2]
    case .systemExecutable: return [1, 0]
    case .systemFramework: return [1, 1]
    case .systemPlugin: return [1, 2]
    case .driver: return [2, 3]
    }
  }

  /// Whether note 7's kind carries a process entry point. Frameworks and
  /// plug-ins are entered through their exported/runtime interfaces instead,
  /// so conversion drops whatever entry address the static link happened to
  /// carry.
  var hasEntry: Bool {
    switch self {
    case .applicationFramework, .applicationPlugin, .systemFramework, .systemPlugin:
      return false
    case .kernel, .applicationExecutable, .systemExecutable, .driver:
      return true
    }
  }

  /// Whether this is executable process-entry evidence whose entry must be
  /// the startup ABI's fixed-tag `_tarwin_process_start` landing pad. Driver
  /// and kernel entry points use their own role-specific ABIs rather than the
  /// user process-start ABI.
  var requiresProcessStartEntry: Bool {
    self == .applicationExecutable || self == .systemExecutable
  }

  /// The exact command-line spelling of the role.
  public var commandName: String {
    switch self {
    case .kernel: return "kernel"
    case .applicationExecutable: return "app-executable"
    case .applicationFramework: return "app-framework"
    case .applicationPlugin: return "app-plugin"
    case .systemExecutable: return "system-executable"
    case .systemFramework: return "system-framework"
    case .systemPlugin: return "system-plugin"
    case .driver: return "driver"
    }
  }

  /// Every spellings accepted by the image tools, in report and help order.
  public static var commandNames: [String] {
    [
      "kernel", "app-executable", "app-framework", "app-plugin",
      "system-executable", "system-framework", "system-plugin", "driver",
    ]
  }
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
