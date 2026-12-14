//! One Cairn workspace as an FSKit volume. Every operation is the
//! platform-neutral `Backing` core's (the one Linux FUSE serves): folders
//! list from the workspace's tree metadata, a file's contents download on
//! its first read, and a write turns it into a local file.

#if canImport(FSKit)
  import CairnExternalFramework
  import Foundation
  @preconcurrency import FSKit
  import os

  @available(macOS 26.0, *)
  final class WorkspaceVolume: FSVolume, FSVolume.Operations, FSVolume.OpenCloseOperations,
    FSVolume.ReadWriteOperations, FSVolume.XattrOperations, FSVolume.PreallocateOperations,
    FSVolume.ItemDeactivation
  {
    let backing: Backing
    private let items = VolumeItems()

    /// Open and close are never sent: each would be one more round-trip
    /// through fskitd per file, and reads need no open (a file not
    /// downloaded yet is read from its blob, which is locked for the read).
    var isOpenCloseInhibited = true

    init(backing: Backing, volumeID: FSVolume.Identifier, name: String) {
      self.backing = backing
      super.init(volumeID: volumeID, volumeName: FSFileName(string: name))
    }

    // MARK: - path configuration

    /// The backing folder's own limit: a hard link is a link there.
    var maximumLinkCount: Int {
      let limit = pathconf(backing.files.path(percentEncoded: false), _PC_LINK_MAX)
      return limit > 0 ? limit : 1
    }
    var maximumNameLength: Int { 255 }
    /// Extended attributes live on the backing folder's files (APFS).
    var maximumXattrSize: Int { 128 << 10 }
    var restrictsOwnershipChanges: Bool { true }
    var truncatesLongNames: Bool { false }
    var maximumFileSize: UInt64 { UInt64(Int64.max) }

    // MARK: - the volume

    var supportedVolumeCapabilities: FSVolume.SupportedCapabilities {
      let capabilities = FSVolume.SupportedCapabilities()
      capabilities.supportsSymbolicLinks = true
      capabilities.supportsHardLinks = true
      capabilities.supportsSparseFiles = true
      capabilities.supports64BitObjectIDs = true
      capabilities.supportsFastStatFS = true
      capabilities.supports2TBFiles = true
      // The overlay lives on APFS, which is case-insensitive by default.
      capabilities.caseFormat = .insensitiveCasePreserving
      return capabilities
    }

    var volumeStatistics: FSStatFSResult {
      let result = FSStatFSResult(fileSystemTypeName: "cairn")
      var raw = statvfs()
      if statvfs(backing.files.path(percentEncoded: false), &raw) == 0 {
        let blockSize = UInt64(raw.f_frsize)
        result.blockSize = Int(blockSize)
        result.ioSize = Int(blockSize)
        result.totalBlocks = UInt64(raw.f_blocks)
        result.availableBlocks = UInt64(raw.f_bavail)
        result.freeBlocks = UInt64(raw.f_bfree)
        result.usedBlocks = UInt64(raw.f_blocks) - UInt64(raw.f_bfree)
        result.totalBytes = UInt64(raw.f_blocks) * blockSize
        result.availableBytes = UInt64(raw.f_bavail) * blockSize
        result.freeBytes = UInt64(raw.f_bfree) * blockSize
        result.usedBytes = result.totalBytes - result.freeBytes
        result.totalFiles = UInt64(raw.f_files)
        result.freeFiles = UInt64(raw.f_ffree)
      }
      return result
    }

    func mount(options: FSTaskOptions) async throws {}

    func unmount() async {}

    func synchronize(flags: FSSyncFlags) async throws {}

    func activate(options: FSTaskOptions) async throws -> FSItem {
      // Nothing from an earlier mount can still use a removed file.
      try backing.clearOrphans()
      return await items.item(for: Backing.rootInode, cacheable: true)
    }

    func deactivate(options: FSDeactivateOptions = []) async throws {}

    func reclaimItem(_ item: FSItem) async throws {
      if let inode = await items.reclaim(item) {
        await backing.finishCreation(inode)
        await backing.releaseOrphan(inode)
      }
    }

    // MARK: - removed items

    /// A file removed while in use keeps its contents until the kernel's
    /// last use of it ends; FSKit says so here.
    var itemDeactivationPolicy: FSVolume.ItemDeactivationOptions { [.forRemovedItems] }

    func deactivateItem(_ item: FSItem) async throws {
      try await translatingErrors("deactivateItem") {
        await backing.releaseOrphan(try await items.inode(of: item))
      }
    }

    // MARK: - names

    func lookupItem(named name: FSFileName, inDirectory directory: FSItem) async throws
      -> (FSItem, FSFileName)
    {
      try await translatingErrors("lookupItem") {
        let parent = try await items.inode(of: directory)
        let path = try await backing.child(parent, name: try text(of: name))
        guard let stat = try FileStat.lookup(backing.fullPath(path)) else {
          throw fileSystemError(ENOENT, "no \(path) in this workspace")
        }
        return (await items.item(
          for: await backing.inode(for: path), cacheable: stat.isFile || stat.isDirectory), name)
      }
    }

    func createItem(
      named name: FSFileName, type: FSItem.ItemType, inDirectory directory: FSItem,
      attributes newAttributes: FSItem.SetAttributesRequest
    ) async throws -> (FSItem, FSFileName) {
      try await translatingErrors("createItem") {
        let parent = try await items.inode(of: directory)
        let mode = newAttributes.isValid(.mode) ? newAttributes.mode & 0o7777 : 0o644
        let path: String
        switch type {
        case .file:
          path = try await backing.create(parent, name: try text(of: name), mode: mode, exclusive: true,
                                          truncate: false, keepCreationOpen: true)
        case .directory:
          path = try await backing.mkdir(parent, name: try text(of: name), mode: mode)
        case .fifo:
          path = try await backing.makeNode(parent, name: try text(of: name), kind: .fifo, mode: mode)
        case .socket:
          path = try await backing.makeNode(parent, name: try text(of: name), kind: .socket, mode: mode)
        default:
          throw fileSystemError(ENOTSUP, "Cairn keeps files, folders, links, pipes and sockets")
        }
        return (await items.item(
          for: await backing.inode(for: path), cacheable: type == .file || type == .directory), name)
      }
    }

    func createSymbolicLink(
      named name: FSFileName, inDirectory directory: FSItem,
      attributes newAttributes: FSItem.SetAttributesRequest, linkContents contents: FSFileName
    ) async throws -> (FSItem, FSFileName) {
      try await translatingErrors("createSymbolicLink") {
        let parent = try await items.inode(of: directory)
        let path = try await backing.symlink(
          parent, name: try text(of: name), target: try text(of: contents))
        return (await items.item(for: await backing.inode(for: path), cacheable: false), name)
      }
    }

    func createLink(to item: FSItem, named name: FSFileName, inDirectory directory: FSItem)
      async throws -> FSFileName
    {
      try await translatingErrors("createLink") {
        _ = try await backing.link(
          try await items.inode(of: item), toParent: try await items.inode(of: directory),
          name: try text(of: name))
        return name
      }
    }

    func renameItem(
      _ item: FSItem, inDirectory sourceDirectory: FSItem, named sourceName: FSFileName,
      to destinationName: FSFileName, inDirectory destinationDirectory: FSItem, overItem: FSItem?
    ) async throws -> FSFileName {
      try await translatingErrors("renameItem") {
        // The kernel holds an item it replaces (`overItem`): its contents
        // stay until it is reclaimed, as `removeItem`'s do.
        try await backing.rename(
          try await items.inode(of: sourceDirectory), name: try text(of: sourceName),
          toParent: try await items.inode(of: destinationDirectory),
          name: try text(of: destinationName),
          keeping: overItem == nil ? .discard : .keepUntilReleased)
        return destinationName
      }
    }

    func removeItem(_ item: FSItem, named name: FSFileName, fromDirectory directory: FSItem)
      async throws
    {
      try await translatingErrors("removeItem") {
        // Only the name goes now; the contents go when the item is let go
        // (`deactivateItem`/`reclaimItem`), so a file still open reads on.
        try await backing.remove(
          try await items.inode(of: directory), name: try text(of: name),
          keeping: .keepUntilReleased)
      }
    }

    func readSymbolicLink(_ item: FSItem) async throws -> FSFileName {
      try await translatingErrors("readSymbolicLink") {
        FSFileName(string: try await backing.readlink(try await items.inode(of: item)))
      }
    }

    // MARK: - attributes

    func attributes(_ desiredAttributes: FSItem.GetAttributesRequest, of item: FSItem)
      async throws -> FSItem.Attributes
    {
      try await translatingErrors("attributes") {
        try await attributes(ofInode: try await items.inode(of: item))
      }
    }

    func setAttributes(_ newAttributes: FSItem.SetAttributesRequest, on item: FSItem)
      async throws -> FSItem.Attributes
    {
      try await translatingErrors("setAttributes") {
        let inode = try await items.inode(of: item)
        guard let stat = try FileStat.lookup(try await backing.location(ofInode: inode).full) else {
          throw fileSystemError(ENOENT, "item \(inode) is gone")
        }
        var consumed: FSItem.Attribute = []
        var size: UInt64?
        if newAttributes.isValid(.size) {
          consumed.insert(.size)
          if stat.isFile { size = newAttributes.size }
        }
        var mode: UInt32?
        if newAttributes.isValid(.mode) {
          consumed.insert(.mode)
          mode = newAttributes.mode & 0o7777
        }
        var accessed: Date?
        if newAttributes.isValid(.accessTime) {
          consumed.insert(.accessTime)
          accessed = date(newAttributes.accessTime)
        }
        var modified: Date?
        if newAttributes.isValid(.modifyTime) {
          consumed.insert(.modifyTime)
          modified = date(newAttributes.modifyTime)
        }
        if size != nil || mode != nil || accessed != nil || modified != nil {
          try await backing.set(
            inode, size: size, mode: mode, accessed: accessed, modified: modified)
        }
        newAttributes.consumedAttributes = consumed
        return try await attributes(ofInode: inode)
      }
    }

    /// An item's attributes, from the workspace overlay: a file not
    /// downloaded yet already has its real size and mode there.
    private func attributes(ofInode inode: UInt64) async throws -> FSItem.Attributes {
      let location = try await backing.location(ofInode: inode)
      var raw = stat()
      guard lstat(location.full.path(percentEncoded: false), &raw) == 0 else {
        throw fileSystemError(errno, "no \(location.path ?? "item \(inode)") in this workspace")
      }
      let parent = inode == Backing.rootInode ? inode : try await backing.parentInode(ofInode: inode)
      let attributes = Self.attributes(of: raw, inode: inode, parent: parent, at: location.full)
      // A file removed while in use has no name left.
      if location.path == nil { attributes.linkCount = 0 }
      return attributes
    }

    /// The FSKit type of a backing file with `lstat` mode `mode`: a named
    /// pipe marked as a socket is a socket.
    static func itemType(mode: mode_t, at full: URL) -> FSItem.ItemType {
      switch mode & S_IFMT {
      case S_IFDIR: return .directory
      case S_IFLNK: return .symlink
      case S_IFREG: return .file
      case S_IFCHR: return .charDevice
      case S_IFBLK: return .blockDevice
      default:
        switch Backing.specialNode(at: full, fileType: mode & S_IFMT) {
        case .socket: return .socket
        case .fifo: return .fifo
        case nil: return .unknown
        }
      }
    }

    /// Attributes from one `lstat`, with the parent already known: a folder
    /// listing builds every entry's attributes this way, without a path or
    /// parent lookup per entry.
    static func attributes(of raw: stat, inode: UInt64, parent: UInt64, at full: URL)
      -> FSItem.Attributes
    {
      let attributes = FSItem.Attributes()
      attributes.type = itemType(mode: raw.st_mode, at: full)
      attributes.mode = UInt32(raw.st_mode)
      attributes.linkCount = UInt32(raw.st_nlink)
      attributes.uid = raw.st_uid
      attributes.gid = raw.st_gid
      attributes.flags = raw.st_flags
      attributes.size = UInt64(raw.st_size)
      // `st_blocks` counts 512-byte units. Logical size is not allocated
      // size: reporting it as such makes sparse and dataless files look
      // fully materialized to copying and preallocating clients.
      attributes.allocSize = UInt64(max(0, Int64(raw.st_blocks))) * 512
      attributes.fileID = itemIdentifier(inode)
      attributes.parentID = inode == Backing.rootInode ? .parentOfRoot : itemIdentifier(parent)
      attributes.accessTime = raw.st_atimespec
      attributes.modifyTime = raw.st_mtimespec
      attributes.changeTime = raw.st_ctimespec
      attributes.birthTime = raw.st_birthtimespec
      return attributes
    }

    // MARK: - folders

    func enumerateDirectory(
      _ directory: FSItem, startingAt cookie: FSDirectoryCookie, verifier: FSDirectoryVerifier,
      attributes wanted: FSItem.GetAttributesRequest?, packer: FSDirectoryEntryPacker
    ) async throws -> FSDirectoryVerifier {
      try await translatingErrors("enumerateDirectory") {
        let inode = try await items.inode(of: directory)
        // Each listing is read whole and in name order, so an entry's index
        // is a stable cookie within one verifier.
        var rows: [(name: String, inode: UInt64, type: FSItem.ItemType)] = []
        var identities: [DirectoryEntryIdentity] = []
        if wanted == nil {
          rows.append((".", inode, .directory))
          rows.append(("..", try await backing.parentInode(ofInode: inode), .directory))
        }
        let folder = backing.fullPath(try await backing.path(ofInode: inode))
        for entry in try await backing.entries(ofInode: inode) {
          let type: FSItem.ItemType
          if entry.stat.isDirectory {
            type = .directory
          } else if entry.stat.isSymbolicLink {
            type = .symlink
          } else if entry.stat.isFile {
            type = .file
          } else {
            // A pipe, a socket's name: rare enough to look at again.
            let full = folder.appendingPathComponent(entry.name)
            type = Self.itemType(mode: Self.fileType(of: full), at: full)
          }
          rows.append((entry.name, entry.inode, type))
          identities.append(DirectoryEntryIdentity(name: entry.name, inode: entry.inode))
        }
        let currentVerifier = FSDirectoryVerifier(rawValue: directoryEntriesVersion(identities))
        // The invalid-cookie code is an errno-valued code in this operation's
        // contract: the error travels to the kernel in the POSIX domain even
        // though its number is FSKit's.
        let invalidDirectoryCookie = Int32(FSError.Code.invalidDirectoryCookie.rawValue)
        let continuing = cookie.rawValue != FSDirectoryCookie.initial.rawValue
        if continuing && verifier.rawValue != currentVerifier.rawValue {
          throw fileSystemError(invalidDirectoryCookie, "the folder changed while it was being read")
        }
        guard let start = Int(exactly: cookie.rawValue), start <= rows.count else {
          throw fileSystemError(invalidDirectoryCookie, "stale folder listing")
        }
        for index in start ..< rows.count {
          let row = rows[index]
          var attributes: FSItem.Attributes?
          if wanted != nil {
            var raw = stat()
            let full = folder.appendingPathComponent(row.name)
            guard lstat(full.path(percentEncoded: false), &raw) == 0 else { continue }
            attributes = Self.attributes(of: raw, inode: row.inode, parent: inode, at: full)
          }
          let packed = packer.packEntry(
            name: FSFileName(string: row.name), itemType: row.type,
            itemID: itemIdentifier(row.inode),
            nextCookie: FSDirectoryCookie(rawValue: UInt64(index + 1)), attributes: attributes)
          if !packed { break }
        }
        return currentVerifier
      }
    }

    // MARK: - contents

    func openItem(_ item: FSItem, modes: FSVolume.OpenModes) async throws {
      try await translatingErrors("openItem") {
        try await backing.open(try await items.inode(of: item))
      }
    }

    func closeItem(_ item: FSItem, modes: FSVolume.OpenModes) async throws {
      try await translatingErrors("closeItem") {
        await backing.release(try await items.inode(of: item))
      }
    }

    func read(
      from item: FSItem, at offset: off_t, length: Int, into buffer: FSMutableFileDataBuffer
    ) async throws -> Int {
      try await translatingErrors("read") {
        let inode = try await items.inode(of: item)
        let source = try await backing.openForReading(inode)
        defer { source.close() }
        let wanted = min(length, buffer.length)
        return try buffer.withUnsafeMutableBytes { destination in
          try source.read(
            into: UnsafeMutableRawBufferPointer(rebasing: destination[..<wanted]),
            at: UInt64(offset))
        }
      }
    }

    func write(contents: Data, to item: FSItem, at offset: off_t) async throws -> Int {
      try await translatingErrors("write") {
        try await backing.write(try await items.inode(of: item), offset: UInt64(offset), data: contents)
        return contents.count
      }
    }

    // MARK: - extended attributes

    /// Kept on the backing folder's files, natively: without this the
    /// kernel stores them in AppleDouble `._` files beside each one.
    func xattr(named name: FSFileName, of item: FSItem) async throws -> Data {
      if #available(macOS 27.0, *), try text(of: name) == FSKitProjection.refreshAttribute,
        try await items.inode(of: item) == Backing.rootInode
      {
        // The daemon has committed backing changes outside this volume.
        // Release the item actor before the kernel calls back into FSKit.
        // The root is serving this request. Invalidating it from within its
        // own callback conflicts with that operation.
        var firstFailure: Error?
        for inode in await items.cacheableInodes() where inode != Backing.rootInode {
          let resident: FSItem
          do { resident = try await items.residentItem(inode) }
          catch let error as NSError where error.code == ESTALE { continue }
          if let failure = setCacheState(
            for: resident, cacheMode: .none, coherencyType: .noCache, action: .pushInvalidate
          ) {
            let error = failure as NSError
            if error.domain == NSPOSIXErrorDomain, error.code == ESTALE || error.code == ENOENT { continue }
            // A failure on one vnode must not strand unrelated cached files.
            if firstFailure == nil { firstFailure = failure }
          }
        }
        if let firstFailure { throw firstFailure }
        return Data([1])
      }
      return try await translatingErrors("xattr") {
        try await backing.extendedAttribute(
          named: try text(of: name), ofInode: try await items.inode(of: item))
      }
    }

    func setXattr(
      named name: FSFileName, to value: Data?, on item: FSItem, policy: FSVolume.SetXattrPolicy
    ) async throws {
      try await translatingErrors("setXattr") {
        let write: Backing.AttributeWrite
        switch policy {
        case .mustCreate: write = .create
        case .mustReplace: write = .replace
        case .delete: write = .remove
        default: write = .set
        }
        try await backing.setExtendedAttribute(
          named: try text(of: name), to: value, ofInode: try await items.inode(of: item), write)
      }
    }

    func xattrs(of item: FSItem) async throws -> [FSFileName] {
      try await translatingErrors("xattrs") {
        try await backing.extendedAttributeNames(ofInode: try await items.inode(of: item))
          .map { FSFileName(string: $0) }
      }
    }

    // MARK: - preallocation

    func preallocateSpace(
      for item: FSItem, at offset: off_t, length: Int, flags: FSVolume.PreallocateFlags
    ) async throws -> Int {
      try await translatingErrors("preallocateSpace") {
        Int(
          try await backing.preallocate(
            try await items.inode(of: item), length: UInt64(length),
            allOrNothing: flags.contains(.all), contiguous: flags.contains(.contiguous)))
      }
    }

    /// The `lstat` file type of the file at `full`; 0 when it is gone.
    private static func fileType(of full: URL) -> mode_t {
      var raw = stat()
      guard lstat(full.path(percentEncoded: false), &raw) == 0 else { return 0 }
      return raw.st_mode & S_IFMT
    }
  }

  // MARK: - helpers

  /// FSKit's item identifier for a backing inode: the root is FSKit's
  /// `rootDirectory` (2), so every number moves up by one.
  @available(macOS 26.0, *)
  func itemIdentifier(_ inode: UInt64) -> FSItem.Identifier {
    FSItem.Identifier(rawValue: inode + 1) ?? .invalid
  }

  @available(macOS 26.0, *)
  func text(of name: FSFileName) throws -> String {
    guard let string = name.string else {
      throw fileSystemError(EILSEQ, "file names in Cairn are UTF-8")
    }
    return string
  }

  func date(_ time: timespec) -> Date {
    Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1e9)
  }

  /// Signposts for every FSKit operation (Instruments' os_signpost
  /// instrument, or `log show --signpost`): how long the module spends on
  /// each kind of call.
  let operationSignposter = OSSignposter(
    subsystem: "com.sundaycloud.cairn.filesystem", category: "operations")

  /// Runs one FSKit operation: inside a signpost interval named after it,
  /// turning the core's errors into the POSIX errors FSKit hands the kernel.
  func translatingErrors<Result>(
    _ operation: StaticString, _ body: () async throws -> Result
  ) async throws -> Result {
    let interval = operationSignposter.beginInterval(operation)
    defer { operationSignposter.endInterval(operation, interval) }
    do {
      return try await body()
    } catch let error as NSError where error.domain == NSPOSIXErrorDomain {
      throw error
    } catch {
      throw fileSystemError(posixErrorCode(of: error), "\(error)")
    }
  }
#endif

#if canImport(FSKit)
  /// Bytes already live in Cairn's content cache. A second writable copy
  /// in the kernel would race a sync that replaces the backing file.
  @available(macOS 27.0, *)
  extension WorkspaceVolume: FSVolume.DataCacheHandler {
    func open(
      _ item: FSItem, modes: FSVolume.OpenModes, cacheMode: FSVolume.DataCacheMode, context: FSContext
    ) async throws -> FSOpenItemResult {
      FSOpenItemResult(grantedCoherency: .noCache)
    }

    func close(_ item: FSItem, context: FSContext) async {
      do { await backing.finishCreation(try await items.inode(of: item)) }
      catch { Logger().debug("FSKit already reclaimed the closing item: \(error)") }
    }

    func upgrade(
      _ item: FSItem, cacheMode: FSVolume.DataCacheMode, context: FSContext
    ) async throws -> FSUpgradeItemResult {
      FSUpgradeItemResult(grantedCoherency: .noCache)
    }
  }
#endif
