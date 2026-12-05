//! The unary file system: one resource, the backing folder of one Cairn
//! workspace, presented as one `WorkspaceVolume`.

#if canImport(FSKit)
  import CairnExternalFramework
  import Foundation
  @preconcurrency import FSKit

  /// The extension's principal class: `NSExtensionMain` creates it by this
  /// Objective-C name, which the Info.plist's `EXExtensionPrincipalClass`
  /// names (`bundle-fskit-extension.sh`).
  @available(macOS 26.0, *)
  @objc(CairnWorkspaceFileSystem)
  final class WorkspaceFileSystem: FSUnaryFileSystem, FSUnaryFileSystemOperations {
    /// Recognizes the backing folder of a workspace on record.
    func probeResource(resource: FSResource) async throws -> FSProbeResult {
      let state: WorkspaceState
      do {
        state = try workspaceState(for: resource)
      } catch {
        return .notRecognized
      }
      return .usable(
        name: URL(fileURLWithPath: state.root).lastPathComponent,
        containerID: FSContainerIdentifier(uuid: volumeUUID(for: state.id)))
    }

    func loadResource(resource: FSResource, options: FSTaskOptions) async throws -> FSVolume {
      let state = try workspaceState(for: resource)
      let store = LocalStore(home: ClientConfig.home())
      let workspace = Workspace(
        api: try ClientApi(config: ClientConfig.load()),
        cache: BlobCache(directory: store.blobsDirectory),
        state: state, platform: BackingPlatform(store: store), store: store)
      let volume = WorkspaceVolume(
        backing: Backing(workspace: workspace, files: state.filesRootURL, persistentInodes: false),
        volumeID: FSVolume.Identifier(uuid: volumeUUID(for: state.id)),
        name: URL(fileURLWithPath: state.root).lastPathComponent)
      containerStatus = .ready
      return volume
    }

    func unloadResource(resource: FSResource, options: FSTaskOptions) async throws {}

    /// The workspace whose backing folder `resource` is.
    private func workspaceState(for resource: FSResource) throws -> WorkspaceState {
      guard let path = resource as? FSPathURLResource else {
        throw fileSystemError(EINVAL, "Cairn mounts a workspace's backing folder")
      }
      let folder = realPath(path.url)
      let store = LocalStore(home: ClientConfig.home())
      guard
        let state = store.loadWorkspaces().first(where: {
          $0.files != nil && realPath($0.filesRootURL) == folder
        })
      else {
        throw fileSystemError(ENOENT, "no Cairn workspace keeps its files in \(folder)")
      }
      return state
    }
  }

  /// A stable volume identity per workspace: the eight bytes of its
  /// sixteen-hex-digit id, in both halves of the UUID.
  func volumeUUID(for workspaceId: String) -> UUID {
    let value = UInt64(workspaceId, radix: 16) ?? 0
    let half = withUnsafeBytes(of: value.bigEndian) { Array($0) }
    let bytes = half + half
    return UUID(
      uuid: (
        bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
        bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
      ))
  }

  /// A folder's path with symbolic links resolved and no trailing slash:
  /// the workspace record and FSKit may spell one folder differently.
  func realPath(_ url: URL) -> String {
    var path = url.resolvingSymlinksInPath().standardizedFileURL.path(percentEncoded: false)
    while path.count > 1 && path.hasSuffix("/") { path.removeLast() }
    return path
  }

  /// An error FSKit passes to the kernel: a POSIX code, with what failed.
  func fileSystemError(_ code: Int32, _ message: String) -> NSError {
    NSError(
      domain: NSPOSIXErrorDomain, code: Int(code),
      userInfo: [NSLocalizedDescriptionKey: message])
  }
#endif
