//! FSKit's items for a volume: exactly one `FSItem` per backing inode
//! while the kernel holds its vnode (FSKit's `FSItem` is the vnode's user
//! space twin), and reclaiming serialized with lookups, as `tryReclaim`
//! requires.

#if canImport(FSKit)
  import Foundation
  @preconcurrency import FSKit

  @available(macOS 26.0, *)
  actor VolumeItems {
    private var byInode: [UInt64: FSItem] = [:]
    private var inodes: [ObjectIdentifier: UInt64] = [:]

    /// The item for `inode`, made the first time it is asked for.
    func item(for inode: UInt64) -> FSItem {
      if let item = byInode[inode] { return item }
      let item = FSItem()
      byInode[inode] = item
      inodes[ObjectIdentifier(item)] = inode
      return item
    }

    /// The inode an item stands for.
    func inode(of item: FSItem) throws -> UInt64 {
      guard let inode = inodes[ObjectIdentifier(item)] else {
        throw fileSystemError(ESTALE, "the item is no longer known")
      }
      return inode
    }

    /// Lets an item go once FSKit and the kernel agree it is unused; answers
    /// the inode it stood for when it went.
    func reclaim(_ item: FSItem) -> UInt64? {
      let key = ObjectIdentifier(item)
      guard #available(macOS 27.0, *) else {
        // Before `tryReclaim`, the actor's serialization is the only guard.
        return forget(key)
      }
      let inode = inodes[key]
      let reclaimed = item.tryReclaim { _ = self.forget(key) }
      return reclaimed ? inode : nil
    }

    @discardableResult
    private func forget(_ key: ObjectIdentifier) -> UInt64? {
      guard let inode = inodes.removeValue(forKey: key) else { return nil }
      byInode.removeValue(forKey: inode)
      return inode
    }
  }
#endif
