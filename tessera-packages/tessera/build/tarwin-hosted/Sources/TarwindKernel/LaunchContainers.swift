import Foundation
import TRFS
import TRFSHosted
import TarwinObject

/// Launcher-owned container resolution. The spec fixes the entries, not the
/// volume layout; the hosted direct path uses /containers/<appId>/data|cache|
/// temp on the data volume, creating directories exactly once at launch.
/// Container roots are app-private by construction: no path in any other
/// app's namespace reaches them because applications never hold the volume
/// root. The bundle entry is the executable's parent directory, read-only.
enum LaunchContainers {
  /// Ensure every directory component of a slash-separated path exists on
  /// the data volume. Returns false on any volume failure; idempotent.
  static func ensureDirectories(disk: HostedTrfsDisk, path: String) -> Bool {
    let components = path.split(separator: "/").map { Array($0.utf8) }
    return disk.withVolume { volume in
      var parent: UInt64 = 1
      for component in components {
        guard let snapshot = volume.snapshot else { return false }
        switch volume.lookup(parent, name: component, in: snapshot) {
        case .directory(let id):
          parent = id
        case .absent:
          guard let created = volume.create(parent, name: component, kind: .directory)
          else { return false }
          parent = created
        case .file, .symlink, .damaged:
          return false
        }
      }
      return true
    }
  }

  /// The container/bundle startup entries (tags 3-6). Volume failures are
  /// assembly failures: a container that cannot be materialized means the
  /// launch cannot produce the environment it already promised by consuming
  /// the parent's entries.
  static func mintEntries(
    state: KernelState, child: KernelProcess, childID: TarwindProcessID,
    appID: String, executableVolume: TarwindVolume, executablePath: String?,
    ownerJob: UInt64, staging: inout HandleTable
  ) -> Bool {
    guard let disk = state.dataVolume else { return false }
    let full: UInt64 = UInt64(TarwinRights.read | TarwinRights.write | TarwinRights.enumerate
      | TarwinRights.create | TarwinRights.delete | TarwinRights.traverse)
    let readOnly: UInt64 = UInt64(TarwinRights.read | TarwinRights.enumerate | TarwinRights.traverse)
    // appId is a reverse-dns bundle identifier; its charset is already
    // volume-safe, and each app container root is exactly one directory.
    let root = "/containers/\(appID)"
    for (tag, leaf) in [(UInt32(3), "data"), (4, "cache"), (5, "temp")] {
      let path = "\(root)/\(leaf)"
      guard ensureDirectories(disk: disk, path: path),
        mintTagEntry(state: state, child: child, childID: childID,
          volume: .data, path: path, rights: full, tag: tag, ownerJob: ownerJob,
          staging: &staging)
      else { return false }
    }
    // Bundle: the executable's parent directory, read-only. The executable
    // grant path is the exact authority the parent already proved.
    if let executablePath {
      let components = executablePath.split(separator: "/")
      let bundlePath = components.count > 1
        ? "/" + components.dropLast().joined(separator: "/")
        : "/"
      guard mintTagEntry(state: state, child: child, childID: childID,
        volume: executableVolume, path: bundlePath, rights: readOnly, tag: 6,
        ownerJob: ownerJob, staging: &staging)
      else { return false }
    }
    return true
  }

  private static func mintTagEntry(
    state: KernelState, child: KernelProcess, childID: TarwindProcessID,
    volume: TarwindVolume, path: String, rights: UInt64, tag: UInt32,
    ownerJob: UInt64, staging: inout HandleTable
  ) -> Bool {
    guard state.headers.count < 1024,
      let created = ObjectHeader(
        source: state.source, ownerJob: ownerJob, kind: TarwinKind.node, maximumRights: rights)
    else { return false }
    let stored = state.arena.store(consume created)
    state.headers.append(stored)
    child.namespaces[stored.pointee.koid] = NamespaceGrant(volume: volume, path: path)
    if case .installed = staging.install(UnsafePointer(stored), rights: rights) { return true }
    state.headers.removeAll { $0 == stored }
    child.namespaces.removeValue(forKey: stored.pointee.koid)
    if stored.pointee.release() == .destroy { state.retired.append(UnsafePointer(stored)) }
    return false
  }
}
