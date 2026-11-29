import Foundation
import TRFS
import TRFSHosted
import TarwinHostFolder
import TarwinLoaderHosted
import TarwindSigning

/// Process.launch executable resolution failures, mapped onto the spec's
/// launch errors at the syscall boundary. Resolution never exposes bytes
/// from outside the volume grant's confinement.
enum LaunchImageError: Error, Equatable {
  case notFound
  case notFile
  case damaged
  case tooLarge
  case unreadable
  case malformed
  case untrusted
}

/// An executable image that passed hosted debug-app admission: the identity
/// is bound by the hybrid signature and the segments are ready to load.
struct AdmittedImage {
  let appID: String
  let entitlements: Set<String>
  let verified: HostedVerifiedImage
}

enum LaunchImage {
  /// Matches the TarwindAppTrust admission cap; larger files are never read.
  static let maximumBytes = 64 * 1024 * 1024

  /// Grant paths are absolute, carry no `.`/`..` (rejected at grant time),
  /// and normalize empty components away before volume resolution.
  static func components(of path: String) -> [[UInt8]]? {
    guard path.hasPrefix("/") else { return nil }
    let parts = path.split(separator: "/", omittingEmptySubsequences: true)
    var out: [[UInt8]] = []
    for part in parts {
      let bytes = Array(part.utf8)
      guard !bytes.isEmpty, bytes.count <= 255, !bytes.contains(0), !bytes.contains(47),
        bytes != [46], bytes != [46, 46], bytes.allSatisfy({ $0 >= 32 })
      else { return nil }
      out.append(bytes)
    }
    return out
  }

  private static func relativeBytes(_ components: [[UInt8]]) -> [UInt8] {
    var out: [UInt8] = []
    for (index, component) in components.enumerated() {
      if index > 0 { out.append(47) }
      out.append(contentsOf: component)
    }
    return out
  }

  /// Read a regular file from a TRFS volume snapshot. Resolution follows
  /// in-volume links; scopedLookup still forbids escaping the namespace root.
  static func readTrfs(disk: HostedTrfsDisk, components: [[UInt8]]) -> Result<Data, LaunchImageError> {
    disk.withVolume { volume in
      guard let root = volume.snapshot else { return .failure(.unreadable) }
      let relative = relativeBytes(components)
      let walk = volume.resolve(from: 1, relative: relative, followLinks: true, in: root)
      switch walk {
      case .notFound: return .failure(.notFound)
      case .notDirectory, .invalid, .escape, .loop: return .failure(.notFound)
      case .damaged: return .failure(.damaged)
      case .found(let id):
        guard let size = volume.length(id, in: root) else { return .failure(.notFile) }
        guard size <= UInt64(maximumBytes) else { return .failure(.tooLarge) }
        var data = Data()
        data.reserveCapacity(Int(size))
        let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
        defer { scratch.deallocate() }
        var index: UInt64 = 0
        while UInt64(data.count) < size {
          guard let valid = volume.readPage(id, index: index, in: root, into: scratch) else {
            return .failure(.damaged)
          }
          data.append(contentsOf: scratch.prefix(valid))
          if valid < 4096 { break }
          index += 1
        }
        guard UInt64(data.count) == size else { return .failure(.damaged) }
        return .success(data)
      }
    }
  }

  static func readShared(
    folder: HostFolderVolume, components: [[UInt8]]
  ) -> Result<Data, LaunchImageError> {
    guard !components.isEmpty else { return .failure(.notFile) }
    guard let bytes = folder.readFileBytes(components: components, maximum: maximumBytes)
    else { return .failure(.notFound) }
    return .success(Data(bytes))
  }

  /// Resolve a node grant's bytes through the volume it was minted from.
  /// The caller holds the kernel state lock; volume locks are independent.
  static func resolve(state: KernelState, grant: NamespaceGrant) -> Result<Data, LaunchImageError> {
    guard let components = components(of: grant.path) else { return .failure(.notFound) }
    switch grant.volume {
    case .data:
      guard let disk = state.dataVolume else { return .failure(.unreadable) }
      return readTrfs(disk: disk, components: components)
    case .system:
      guard let disk = state.systemVolume else { return .failure(.unreadable) }
      return readTrfs(disk: disk, components: components)
    case .shared(let name):
      guard let folder = state.sharedFolders[name] else { return .failure(.unreadable) }
      return readShared(folder: folder.volume, components: components)
    }
  }

  /// Hybrid-signature admission, then segment verification. Both must pass:
  /// admission binds the identity while the loader's inspection fixes the
  /// exact bytes that will execute.
  static func admit(_ bytes: Data) -> Result<AdmittedImage, LaunchImageError> {
    let identity: TarwindAppIdentity
    do { identity = try TarwindAppTrust.admit(bytes) }
    catch { return .failure(.untrusted) }
    do {
      let verified = try HostedVerifiedImage.admit(bytes, requiresEntry: true) { file, layout in
        _ = try TarwindAppTrust.authorize(file, layout: layout)
      }
      return .success(AdmittedImage(
        appID: identity.appID, entitlements: identity.entitlements, verified: verified))
    } catch { return .failure(.malformed) }
  }
}
