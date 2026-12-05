//! `CairnFileSystem.appex`: the FSKit module that shows Cairn workspaces
//! as volumes on macOS 27 (see `docs/MACHINE-CACHE-AND-FSKIT.md`). `cairnd`
//! mounts one volume per FSKit workspace with
//! `mount -F -t cairn <backing folder> <workspace folder>`.
//!
//! On macOS the executable has no `main`: it is linked with
//! `-e _NSExtensionMain` (Package.swift), the way Apple's own FSKit modules
//! are. `NSExtensionMain` bootstraps the extension from its launch
//! environment and creates the principal class the Info.plist names
//! (`EXExtensionPrincipalClass` = `CairnWorkspaceFileSystem`). Any `main` of
//! our own would be re-entered by ExtensionFoundation as a service's main
//! and recurse; entering through Swift's `AppExtension.main()` traps because
//! nothing registers the extension's type first.

#if !canImport(FSKit)
  import Foundation

  /// FSKit exists only on macOS; elsewhere (Linux FUSE) this target is a stub.
  @main
  enum CairnFileSystemLauncher {
    static func main() {
      FileHandle.standardError.write(Data("CairnFileSystem is the macOS FSKit module\n".utf8))
      exit(1)
    }
  }
#endif
