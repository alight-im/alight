import Foundation

/// The parts of `swift package dump-package` KCode reads: names of
/// products, targets and dependencies, used to resolve xcodebuild
/// `-scheme` and `-target` values, to answer `-list` / `kcode list`, and
/// to tell which KiOS modules a build can actually see.
public struct PackageManifest: Decodable, Sendable {
  /// The package's name.
  public var name: String
  /// Declared products.
  public var products: [Product]
  /// Declared targets.
  public var targets: [Target]
  /// The package's declared dependencies.
  public var dependencies: [PackageDependency]?

  /// A product entry; `type` is ignored because its shape varies across
  /// SwiftPM versions.
  public struct Product: Decodable, Sendable {
    /// The product name.
    public var name: String
    /// Names of the targets the product assembles.
    public var targets: [String]?
  }

  /// A target entry.
  public struct Target: Decodable, Sendable {
    /// The target name.
    public var name: String
    /// `regular`, `test`, `executable`, … when SwiftPM reports it.
    public var type: String?
    /// What the target depends on. `dump-package` encodes each as a
    /// single-key dictionary, e.g. `{"product": ["KwiftUI", "kwiftui", …]}`.
    public var dependencies: [Dependency]?
  }

  /// A target-level dependency, decoded loosely across SwiftPM's shapes.
  public struct Dependency: Decodable, Sendable {
    /// `["ProductName", "package-identity", …]` when the dependency is a
    /// product of another package.
    public var product: [String?]?
    /// `["TargetName", …]` when the dependency is a sibling target.
    public var target: [String?]?
    /// `["Name", …]` when the dependency is an unqualified name.
    public var byName: [String?]?

    /// The dependency's displayable name, whatever its kind.
    public var name: String? {
      (product ?? target ?? byName)?.first ?? nil
    }

    private enum CodingKeys: String, CodingKey { case product, target, byName }

    /// Each kind's array mixes names with objects (a `condition` such as
    /// `{"platformNames": […]}`, module aliases): strings are kept and
    /// anything else reads as nil, so a conditional dependency still
    /// decodes.
    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      product = try container.decodeIfPresent([LooseString].self, forKey: .product)?.map(\.value)
      target = try container.decodeIfPresent([LooseString].self, forKey: .target)?.map(\.value)
      byName = try container.decodeIfPresent([LooseString].self, forKey: .byName)?.map(\.value)
    }

    /// A string, or nil for any other JSON value.
    private struct LooseString: Decodable {
      let value: String?
      init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
          value = nil
        } else {
          do {
            value = try container.decode(String.self)
          } catch DecodingError.typeMismatch {
            value = nil
          }
        }
      }
    }

    /// Whether this dependency names a product of an external (to the
    /// target's package) package.
    public var isProduct: Bool { product != nil }
  }

  /// A package-level dependency: a local path (`fileSystem`) or a remote
  /// checkout (`sourceControl`).
  public struct PackageDependency: Decodable, Sendable {
    /// `fileSystem` dependencies carry their path.
    public var fileSystem: [FileSystemRef]?
    /// `sourceControl` dependencies carry a location; KCode only follows
    /// local packages, so the shape is left unmodelled.
    public var sourceControl: [OpaqueRef]?

    /// A local package reference.
    public struct FileSystemRef: Decodable, Sendable {
      /// The package directory on disk.
      public var path: String
    }

    /// A dependency kind KCode does not traverse.
    public struct OpaqueRef: Decodable, Sendable {}
  }

  /// Directories of local package dependencies.
  public var localDependencyPaths: [URL] {
    (dependencies ?? []).compactMap { $0.fileSystem?.first?.path }
      .map { URL(fileURLWithPath: $0) }
  }

  /// Every name a scheme could reasonably refer to: products first, then
  /// non-test targets, deduplicated (a product often shares its target's
  /// name).
  public var schemeNames: [String] {
    var seen: Set<String> = []
    var names: [String] = []
    for name in products.map(\.name) + targets.filter({ $0.type != "test" }).map(\.name)
    where seen.insert(name).inserted {
      names.append(name)
    }
    return names
  }

  /// Module names importable from this manifest alone: the package's own
  /// products and targets, plus the product names its targets depend on.
  public var resolvableModuleNames: Set<String> {
    var names = Set(products.map(\.name) + targets.map(\.name))
    for target in targets {
      for dependency in target.dependencies ?? [] {
        if let name = dependency.name {
          names.insert(name)
        }
      }
    }
    return names
  }

  /// Module names importable when building only `product` or `target`:
  /// the selected entry's dependency closure. A K module an unrelated
  /// target depends on must not be aliased into this build — the compiler
  /// cannot see it. With no selection, the whole package is built and
  /// `resolvableModuleNames` applies.
  public func dependencyClosure(product: String? = nil, target: String? = nil) -> Set<String> {
    var roots: [String]
    if let product, let entry = products.first(where: { $0.name == product }) {
      roots = entry.targets ?? []
    } else if let target {
      roots = [target]
    } else {
      return resolvableModuleNames
    }
    var modules = Set(roots)
    var queue = roots
    while let name = queue.popLast() {
      guard let entry = targets.first(where: { $0.name == name }) else { continue }
      for dependency in entry.dependencies ?? [] {
        guard let dependencyName = dependency.name,
          modules.insert(dependencyName).inserted,
          targets.contains(where: { $0.name == dependencyName })
        else { continue }
        queue.append(dependencyName)
      }
    }
    return modules
  }

  /// The sibling-target dependency closure of `target`, including `target`
  /// itself. Product dependencies are outside a package's target graph, so
  /// they do not make one executable a stand-in for another entry point.
  func targetDependencyClosure(target: String) -> Set<String> {
    targetDependencyClosure(targets: [target])
  }

  /// The sibling-target dependency closure of every target in `roots`,
  /// including the roots themselves. A dependency encoded as a product is
  /// never followed; an unqualified name is followed only when it is one of
  /// this package's targets.
  func targetDependencyClosure(targets roots: [String]) -> Set<String> {
    Set(targetDependencyDepths(targets: roots).keys)
  }

  /// The sibling targets reachable from `roots`, keyed by target name with
  /// the fewest dependency edges between it and the nearest root. Product
  /// dependencies are outside the package's target graph; an unqualified
  /// name is followed only when it is one of this package's targets.
  func targetDependencyDepths(targets roots: [String]) -> [String: Int] {
    let targetNames = Set(targets.map(\.name))
    let entries = Dictionary(
      targets.map { ($0.name, $0) },
      uniquingKeysWith: { first, _ in first })
    var depths: [String: Int] = [:]
    var queue: [String] = []
    for root in roots where targetNames.contains(root) {
      depths[root] = 0
      queue.append(root)
    }
    var index = 0
    while index < queue.count {
      let name = queue[index]
      index += 1
      guard let entry = entries[name],
            let depth = depths[name]
      else { continue }
      for dependency in entry.dependencies ?? [] {
        guard dependency.product == nil,
          let dependencyName = dependency.name,
          targetNames.contains(dependencyName)
        else { continue }
        let dependencyDepth = depth + 1
        if let known = depths[dependencyName], known <= dependencyDepth {
          continue
        }
        depths[dependencyName] = dependencyDepth
        queue.append(dependencyName)
      }
    }
    return depths
  }

  /// Resolves an xcodebuild-style `-scheme`/`-target` name to the product
  /// or target it matches. Returns `nil` when nothing matches.
  public func resolve(scheme: String) -> Resolution? {
    if products.contains(where: { $0.name == scheme }) {
      return .product(scheme)
    }
    if let target = targets.first(where: { $0.name == scheme }), target.type != "test" {
      return .target(scheme)
    }
    return nil
  }

  /// What a scheme resolved to.
  public enum Resolution: Sendable, Equatable {
    /// A package product (`swift build --product`).
    case product(String)
    /// A package target (`swift build --target`).
    case target(String)
  }
}
