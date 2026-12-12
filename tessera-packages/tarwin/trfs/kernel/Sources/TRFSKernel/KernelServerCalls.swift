import TRFS
import TarwinFsWire
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall

/// The Node, File and Watch calls on a file-system server's volume (Tarwin
/// section 20.5). A handle of the file space names a server volume by the
/// volume's number and its epoch; a call whose handle names no mounted TRFS
/// volume is tried here. The operation runs under the server mount's lock,
/// as one or a few A.5 requests the kernel waits for, and completes on the
/// caller's port exactly as a call on a TRFS volume does. The capability is
/// enforced by `ServerVolume` before the server is asked.
extension KernelFileContext {
  /// A change on a server volume: the watches of the directory get the
  /// event. The wire names no parent of a node, so the recursive watches
  /// of the volume are told to rescan instead of being walked to.
  // Invariant: `files` is the pinned storage the initializer was promised.
  private func serverChanged(
    _ view: FileObjectView, directory: UInt64, event: UInt32, node: UInt64, cookie: UInt16 = 0,
    name: UnsafeRawBufferPointer
  ) {
    let files = unsafe self.files
    let bytes = unsafe UnsafeBufferPointer<UInt8>(
      start: name.baseAddress?.assumingMemoryBound(to: UInt8.self), count: name.count)
    unsafe files.pointee.postServerEvent(
      volume: view.volume, mount: view.mount, object: directory, event: event, node: node,
      cookie: cookie, name: bytes, notify: { unsafe notify($0) })
  }

  /// Deliver one server-originated watch event to the file space. This is
  /// the kernel end of `FsServerLink.watchEvent`: the composition's link
  /// calls it with the mount it serves, while the server volume holds that
  /// mount's lock, so the wire bytes are copied before the subscription is
  /// re-armed. Direct watches of `object` receive the fact; recursive
  /// watches rescan because the wire names no parent chain. Exact content
  /// and attribute changes also end the current file-memory version of
  /// `object`: attribute evidence carries size, and a new mapping must not
  /// share pages or an extent that the server has since changed. Existing
  /// mappings keep the version they were made of, exactly as they do after
  /// a kernel-mediated write.
  // Invariant: `files` and `memory` are the pinned storage the initializer
  // was promised.
  @_semantics("tarwin.context.any")
  public func serverEvent(
    volume: UInt64, mount: UInt64, object: UInt64, event: UInt32, node: UInt64, cookie: UInt16,
    name: UnsafeBufferPointer<UInt8>
  ) {
    if event & (TrfsWatchMask.modified | TrfsWatchMask.attributesChanged) != 0 {
      unsafe memory.pointee.changed(volume: volume, mount: mount, object: object)
    }
    unsafe files.pointee.postServerEvent(
      volume: volume, mount: mount, object: object, event: event, node: node, cookie: cookie,
      name: name, notify: { unsafe notify($0) })
  }

  /// Deliver a server watch overflow to every Watch of one mount. This is
  /// the kernel end of `FsServerLink.watchOverflow`.
  // Invariant: `files` is the pinned storage the initializer was promised.
  @_semantics("tarwin.context.any")
  public func serverOverflow(volume: UInt64, mount: UInt64) {
    unsafe files.pointee.overflow(volume: volume, mount: mount, notify: { unsafe notify($0) })
  }

  /// Serve one already signalled completion of a server mount's
  /// server-originated watch subscription, without an ordinary file
  /// operation. This is the kernel integration a composition's watch pump
  /// calls after waiting on its copied server link outside the mount lock:
  /// the poll itself is nonblocking, so it cannot starve file operations by
  /// sleeping under that lock. Nil means the incarnation is not mounted;
  /// `.waiting` means the subscription is alive but its reply is not yet in
  /// the ring. Events and overflows reach the same Watch objects and
  /// file-memory invalidation as they do when an ordinary operation serves
  /// them on its way.
  // Invariant: `files` and `memory` are the pinned storage the initializer
  // was promised; the mount is held exclusively by `withServer` for the poll.
  @_semantics("tarwin.context.any")
  @discardableResult
  public func pollServerWatch(volume: UInt64, mount: UInt64) -> ServerWatchPoll? {
    calls.machine.withServer(volume: volume, mount: mount) { server in
      server.volume.pollServerWatch()
    }
  }

  /// A Node call on a server volume; nil when the handle names none.
  // Invariant: `words` holds the call's argument count, which the provider
  // checked; the mount's buffers are this operation's while it holds it.
  mutating func serverRun(
    _ number: UInt64, _ words: UnsafeBufferPointer<UInt64>, _ base: FileOperand,
    _ second: FileOperand?
  ) -> FileAnswer? {
    let view = base.view
    var context = self
    let machine = calls.machine
    return machine.withServer(volume: view.volume, mount: view.mount) { mount -> FileAnswer in
      switch number {
      case TarwinCall.nodeLookup:
        guard let path = unsafe context.copyIn(words[1], words[2], mount.path) else {
          return .failed(FileCode.invalidArgument)
        }
        switch unsafe mount.volume.lookup(base: base.node, path: path, rights: words[3]) {
        case .failure(let error): return .failed(error)
        case .success(let node):
          return context.answer(
            context.install(
              kind: TarwinKind.node, volume: node.volume, mount: node.mount, object: node.object,
              rights: node.rights))
        }
      case TarwinCall.nodeList: return unsafe context.serverList(&mount, words, base)
      case TarwinCall.nodeCreate:
        guard let name = unsafe context.copyIn(words[1], words[2], mount.name) else {
          return .failed(FileCode.invalidArgument)
        }
        switch unsafe mount.volume.create(
          directory: base.node, name: name, kind: words[3] == 1 ? .directory : .file,
          rights: words[5], exclusive: words[4] & 1 != 0, openExisting: words[4] & 2 != 0)
        {
        case .failure(let error): return .failed(error)
        case .success(let made):
          if !made.existed {
            unsafe context.serverChanged(
              view, directory: view.object, event: TrfsWatchMask.created, node: made.node.object,
              name: name)
          }
          return context.answer(
            context.install(
              kind: TarwinKind.node, volume: made.node.volume, mount: made.node.mount,
              object: made.node.object, rights: made.node.rights))
        }
      case TarwinCall.nodeDelete:
        guard let name = unsafe context.copyIn(words[1], words[2], mount.name) else {
          return .failed(FileCode.invalidArgument)
        }
        switch unsafe mount.volume.delete(
          directory: base.node, name: name, recursive: words[3] & 1 != 0)
        {
        case .failure(let error): return .failed(error)
        case .success(let gone):
          unsafe context.serverChanged(
            view, directory: view.object, event: TrfsWatchMask.deleted, node: gone, name: name)
          return FileAnswer()
        }
      case TarwinCall.nodeRename:
        guard let second, let fromName = unsafe context.copyIn(words[1], words[2], mount.name),
          let toName = unsafe context.copyIn(words[4], words[5], mount.other)
        else { return .failed(FileCode.invalidArgument) }
        let mode: TrfsRenameMode =
          unsafe words[6] & 2 != 0 ? .exchange : words[6] & 1 != 0 ? .replace : .noReplace
        switch unsafe mount.volume.rename(
          fromDirectory: base.node, fromName: fromName, toDirectory: second.node, toName: toName,
          mode: mode)
        {
        case .failure(let error): return .failed(error)
        case .success(let renamed):
          guard renamed.changed else { return FileAnswer() }
          let cookie = unsafe context.files.pointee.renameCookie()
          // In an exchange the destination's old node is the one arriving at
          // the source name; the moved source node arrives at the destination.
          unsafe context.serverChanged(
            view, directory: view.object, event: TrfsWatchMask.renamed,
            node: mode == .exchange ? renamed.displaced : renamed.moved,
            cookie: cookie, name: fromName)
          unsafe context.serverChanged(
            view, directory: second.view.object, event: TrfsWatchMask.renamed,
            node: renamed.moved, cookie: cookie, name: toName)
          return FileAnswer()
        }
      case TarwinCall.nodeInfo: return unsafe context.serverInfo(&mount, words, base)
      case TarwinCall.nodeDisplayPath:
        guard
          let count = unsafe machine.displayPath(
            volume: view.volume, mount: view.mount, object: view.object, into: mount.path)
        else { return .failed(FileCode.unsupported) }
        guard unsafe UInt64(count) <= words[2] else { return .failed(FileCode.outOfRange) }
        let bytes = unsafe UnsafeRawBufferPointer(rebasing: mount.path[0..<count])
        guard unsafe context.calls.writeBytes(to: words[1], from: bytes) else {
          return .failed(FileCode.invalidArgument)
        }
        return FileAnswer(result0: UInt64(count))
      case TarwinCall.nodeSetAttributes:
        // The wire's attributes are a node's type, size and name: there is
        // no timestamp or attribute bit to set.
        return .failed(FileCode.unsupported)
      default:
        let opened = unsafe mount.volume.openFile(
          node: base.node, mode: words[1],
          isUnmapped: {
            unsafe context.memory.pointee.isUnmapped(
              volume: view.volume, mount: view.mount, object: view.object, above: $0.lowerBound)
          })
        switch opened {
        case .failure(let error): return .failed(error)
        case .success(let file):
          if file.mode & TrfsOpenMode.truncate != 0 { context.modified(view) }
          return context.answer(
            context.install(
              kind: TarwinKind.file, volume: file.volume, mount: file.mount, object: file.object,
              rights: file.rights, mode: file.mode))
        }
      }
    }
  }

  /// `DirEntry` records as `list` packs them for a TRFS volume. The cursor
  /// is the position in the directory the server counts.
  // Invariant: As `serverRun`. Every store is inside `limit`, checked first.
  private mutating func serverList<Link>(
    _ mount: inout KernelServerMount<Link>, _ words: UnsafeBufferPointer<UInt64>,
    _ base: FileOperand
  ) -> FileAnswer {
    let out = unsafe mount.bounce
    let limit = unsafe Int(min(words[3], UInt64(out.count)))
    var used = 0
    var next: UInt64 = 0
    var refused = false
    let walked = unsafe mount.volume.forEachEntry(directory: base.node, from: words[1]) {
      found, name, resume in
      let size = 32 + (name.count + 7) & ~7
      guard used + size <= limit else {
        refused = true
        return false
      }
      let entry = unsafe UnsafeMutableRawBufferPointer(rebasing: out[used..<used + size])
      unsafe entry.initializeMemory(as: UInt8.self, repeating: 0)
      unsafe entry.storeBytes(of: UInt16(size), toByteOffset: 0, as: UInt16.self)
      unsafe entry.storeBytes(of: wireKind(found.kind), toByteOffset: 2, as: UInt8.self)
      unsafe entry.storeBytes(of: UInt16(name.count), toByteOffset: 4, as: UInt16.self)
      unsafe entry.storeBytes(of: found.node, toByteOffset: 8, as: UInt64.self)
      if found.kind == .file {
        unsafe entry.storeBytes(of: found.size, toByteOffset: 16, as: UInt64.self)
      }
      unsafe UnsafeMutableRawBufferPointer(rebasing: entry[32...]).copyMemory(from: name)
      used += size
      next = resume
      return true
    }
    switch walked {
    case .failure(let error): return .failed(error)
    case .success(let ended):
      if refused, used == 0 { return .failed(FileCode.outOfRange) }
      let bytes = unsafe UnsafeRawBufferPointer(rebasing: out[0..<used])
      guard unsafe used == 0 || calls.writeBytes(to: words[2], from: bytes) else {
        return .failed(FileCode.invalidArgument)
      }
      return FileAnswer(result0: UInt64(used), result1: ended ? 0 : next)
    }
  }

  /// `NodeInfo` (LibTessera section 13.1), 128 bytes.
  // Invariant: As `serverRun`; the bounce buffer is at least a page.
  private mutating func serverInfo<Link>(
    _ mount: inout KernelServerMount<Link>, _ words: UnsafeBufferPointer<UInt64>,
    _ base: FileOperand
  ) -> FileAnswer {
    let found: ServerEntry
    switch mount.volume.describe(base.node) {
    case .failure(let error): return .failed(error)
    case .success(let entry): found = entry
    }
    let record = unsafe UnsafeMutableRawBufferPointer(rebasing: mount.bounce[0..<128])
    unsafe record.initializeMemory(as: UInt8.self, repeating: 0)
    let size = found.kind == .file ? found.size : 0
    unsafe record.storeBytes(of: UInt32(wireKind(found.kind)), toByteOffset: 0, as: UInt32.self)
    unsafe record.storeBytes(
      of: base.view.object == mount.volume.root ? 1 : 0, toByteOffset: 4, as: UInt32.self)
    unsafe record.storeBytes(of: size, toByteOffset: 8, as: UInt64.self)
    unsafe record.storeBytes(of: base.view.object, toByteOffset: 16, as: UInt64.self)
    unsafe record.storeBytes(of: base.view.volume, toByteOffset: 24, as: UInt64.self)
    unsafe record.storeBytes(of: base.node.rights, toByteOffset: 64, as: UInt64.self)
    // What a server keeps at rest is not the kernel's to state: no flag.
    unsafe record.storeBytes(of: 4096, toByteOffset: 104, as: UInt32.self)
    // A server does not expose physical backing, so the wire reports the
    // allocation-unit ceiling of the logical size. Near UINT64_MAX that
    // ceiling is unrepresentable and saturates rather than wrapping into a
    // small allocation claim.
    var allocated = (size &+ 4095) & ~4095
    if size > UInt64.max - 4095 { allocated = .max }
    unsafe record.storeBytes(of: allocated, toByteOffset: 112, as: UInt64.self)
    let count = unsafe Int(min(words[2], 128))
    let bytes = unsafe UnsafeRawBufferPointer(rebasing: record[0..<count])
    guard unsafe count == 0 || calls.writeBytes(to: words[1], from: bytes) else {
      return .failed(FileCode.invalidArgument)
    }
    return FileAnswer(result0: UInt64(count))
  }

  /// Arm a watch on a node of a server volume; nil when the handle names
  /// none.
  // Invariant: `files` is the pinned storage the initializer was promised;
  // the queue is the caller's until the armed watch owns it.
  func serverWatch(
    _ base: FileOperand, mask: UInt32, queue: Int, storage: UnsafeMutableBufferPointer<UInt8>
  ) -> TrfsNamespaceError?? {
    let files = unsafe self.files
    let view = base.view
    return calls.machine.withServer(volume: view.volume, mount: view.mount) {
      mount -> TrfsNamespaceError? in
      switch unsafe mount.volume.watch(node: base.node, mask: mask, storage: storage) {
      case .failure(let error): return error
      case .success(let made):
        unsafe files.pointee.armWatch(queue, made)
        return nil
      }
    }
  }

  /// The root Node of a server mount, for `mintRoot`.
  func serverRoot(volume: UInt64, mount: UInt64, rights: UInt64) -> TrfsNodeCapability?? {
    calls.machine.withServer(volume: volume, mount: mount) { $0.volume.rootNode(rights: rights) }
  }

  /// Move `length` bytes between a file of a server volume and one source
  /// or sink through the mount's bounce buffer; as `transfer` on a TRFS
  /// volume.
  // Invariant: The bounce buffer is this operation's while it holds the
  // mount.
  func serverTransfer<Link>(
    _ mount: inout KernelServerMount<Link>, _ file: TrfsFileCapability, offset: UInt64,
    length: UInt64, write: Bool, done: inout UInt64,
    move: (UInt64, UnsafeMutableRawBufferPointer) -> Bool
  ) -> UInt32? {
    var at: UInt64 = 0
    let most = unsafe min(mount.bounce.count, mount.volume.transferBytes)
    if write, offset != .max {
      guard done <= UInt64.max - offset else { return FileCode.outOfRange }
      let position = offset + done
      guard length <= UInt64.max - position, position + length <= mount.fileSizeLimit
      else { return FileCode.outOfRange }
    }
    while at < length {
      let size = Int(min(length - at, UInt64(most)))
      let piece = unsafe UnsafeMutableRawBufferPointer(rebasing: mount.bounce[0..<size])
      // An append lands at the end of the file as it is now: the mount is
      // held for the whole operation, so the pieces stay contiguous. Read
      // positions are not append positions and are never allowed to wrap,
      // even if a server wrongly answers bytes at the EOF position itself.
      let position: UInt64
      if offset == .max {
        position = .max
      } else {
        guard done <= UInt64.max - offset else { return FileCode.outOfRange }
        position = offset + done
      }
      if write {
        guard unsafe move(at, piece) else { return FileCode.invalidArgument }
        switch unsafe mount.volume.writeFile(
          file: file, offset: position, bytes: UnsafeRawBufferPointer(piece),
          limit: mount.fileSizeLimit)
        {
        case .failure(let error): return FileCode.of(error)
        case .success(let count):
          done += UInt64(count)
          guard count == size else { return nil }
        }
      } else {
        switch unsafe mount.volume.readFile(file: file, offset: position, into: piece) {
        case .failure(let error): return FileCode.of(error)
        case .success(let count):
          let read = unsafe UnsafeMutableRawBufferPointer(rebasing: piece[0..<count])
          guard unsafe count == 0 || move(at, read) else { return FileCode.invalidArgument }
          done += UInt64(count)
          guard count == size else { return nil }
        }
      }
      at += UInt64(size)
    }
    return nil
  }

  /// `File.read`/`File.write` with a list of user buffers on a server
  /// volume; nil when the handle names none.
  // Invariant: a write's bounded caller list is copied once into pinned
  // mount storage before use; a read's destination list is still read entry
  // by entry inside the user range, as `io` does.
  mutating func serverIo(
    _ found: FileOperand, offset: UInt64, buffers: UInt64, bufferCount: UInt32, write: Bool
  ) -> FileAnswer? {
    let view = found.view
    var context = self
    let range = calls.userRange
    return calls.machine.withServer(volume: view.volume, mount: view.mount) {
      mount -> FileAnswer in
      var list = unsafe UnsafeRawBufferPointer(start: nil, count: 0)
      var entries = 0
      var total: UInt64 = 0
      if write {
        // Copy the bounded scatter list once, exactly as a write on a TRFS
        // volume does. Validation, append gathering and every wire request
        // use these entries; user memory cannot change the shape of the call
        // after its size ceiling or atomic append capacity has been proved.
        entries = Int(bufferCount)
        let listBytes = entries * 16
        guard unsafe listBytes <= mount.scatter.count else { return .failed(FileCode.invalidArgument) }
        let copiedList = unsafe UnsafeMutableRawBufferPointer(rebasing: mount.scatter[..<listBytes])
        guard unsafe context.calls.readBytes(from: buffers, into: copiedList) else {
          return .failed(FileCode.invalidArgument)
        }
        unsafe list = UnsafeRawBufferPointer(copiedList)
        for entry in 0..<entries {
          let pair = unsafe Self.scatterEntry(list, at: entry)
          guard userBufferInRange(pair.0, pair.1, range.lowerBound, range.upperBound) else {
            return .failed(FileCode.invalidArgument)
          }
          guard pair.1 <= UInt64.max - total else { return .failed(FileCode.outOfRange) }
          total += pair.1
        }
        if offset != .max {
          guard total <= UInt64.max - offset, offset + total <= mount.fileSizeLimit
          else { return .failed(FileCode.outOfRange) }
        }
      }
      if write, offset == .max {
        // A File.write append is one atomic position reservation. Gather the
        // whole scatter list before the server is asked anything: splitting it
        // into several wire appends could interleave another append between
        // the pieces, while a too-long append must fail before it publishes a
        // prefix.
        var gathered: UInt64 = 0
        var appendFailure: UInt32? = nil
        var appendIndex: UInt64 = 0
        let most = unsafe min(mount.bounce.count, mount.volume.transferBytes)
        // Capacity is a fact of the copied list, so prove it before reading
        // even the first byte the list names.
        guard total <= UInt64(most) else { return .failed(FileCode.outOfRange) }
        while appendIndex < UInt64(entries), appendFailure == nil {
          let pair = unsafe Self.scatterEntry(list, at: Int(appendIndex))
          let start = Int(gathered), size = Int(pair.1)
          let piece = unsafe UnsafeMutableRawBufferPointer(
            rebasing: mount.bounce[start..<(start + size)])
          guard size == 0 || (unsafe context.calls.readBytes(from: pair.0, into: piece)) else {
            appendFailure = FileCode.invalidArgument
            break
          }
          gathered += pair.1
          appendIndex += 1
        }
        if let appendFailure { return .failed(appendFailure) }
        let piece = unsafe UnsafeMutableRawBufferPointer(
          rebasing: mount.bounce[0..<Int(gathered)])
        switch unsafe mount.volume.writeFile(
          file: found.file, offset: .max, bytes: UnsafeRawBufferPointer(piece),
          limit: mount.fileSizeLimit)
        {
        case .failure(let error): return .failed(error)
        case .success(let count):
          if count != 0 { context.modified(view) }
          return FileAnswer(result0: UInt64(count))
        }
      }
      var done: UInt64 = 0
      var failure: UInt32? = nil
      var index: UInt64 = 0
      while index < UInt64(bufferCount), failure == nil {
        let pair: (UInt64, UInt64)
        if write {
          pair = unsafe Self.scatterEntry(list, at: Int(index))
        } else {
          var readPair: (UInt64, UInt64) = (0, 0)
          let copied = withUnsafeMutableBytes(of: &readPair) {
            unsafe context.calls.readBytes(from: buffers + index * 16, into: $0)
          }
          guard copied,
            userBufferInRange(readPair.0, readPair.1, range.lowerBound, range.upperBound)
          else {
            failure = FileCode.invalidArgument
            break
          }
          pair = readPair
        }
        let before = done
        failure = unsafe context.serverTransfer(
          &mount, found.file, offset: offset, length: pair.1, write: write, done: &done
        ) { at, piece in
          if write { return unsafe context.calls.readBytes(from: pair.0 + at, into: piece) }
          return unsafe context.calls.writeBytes(
            to: pair.0 + at, from: UnsafeRawBufferPointer(piece))
        }
        if done - before != pair.1 { break }
        index += 1
      }
      if write, done != 0 { context.modified(view) }
      // A server read error is not end-of-file evidence. Do not reshape it
      // into a short read merely because an earlier piece reached memory.
      if !write, let failure { return .failed(failure) }
      if write, done == 0, let failure { return .failed(failure) }
      return FileAnswer(result0: done)
    }
  }

  /// `File.read`/`File.write` against a memory object on a server volume.
  // Invariant: `header` is referenced by the caller's grant for the call.
  func serverIoMemory(
    _ found: FileOperand, offset: UInt64, header: UnsafePointer<ObjectHeader>,
    memoryOffset: UInt64, length: UInt64, write: Bool
  ) -> FileAnswer? {
    let view = found.view
    let context = self
    let machine = calls.machine
    return machine.withServer(volume: view.volume, mount: view.mount) { mount -> FileAnswer in
      if write, offset == .max {
        // The memory-object form is the same single wire append. It is copied
        // before publication, so a range the mount cannot carry atomically
        // changes nothing.
        let most = unsafe min(mount.bounce.count, mount.volume.transferBytes)
        guard length <= UInt64(most) else { return .failed(FileCode.outOfRange) }
        let piece = unsafe UnsafeMutableRawBufferPointer(
          rebasing: mount.bounce[0..<Int(length)])
        guard length == 0
          || (unsafe machine.copyMemory(header, offset: memoryOffset, bytes: piece, store: false))
        else { return .failed(FileCode.outOfRange) }
        switch unsafe mount.volume.writeFile(
          file: found.file, offset: .max, bytes: UnsafeRawBufferPointer(piece),
          limit: mount.fileSizeLimit)
        {
        case .failure(let error): return .failed(error)
        case .success(let count):
          if count != 0 { context.modified(view) }
          return FileAnswer(result0: UInt64(count))
        }
      }
      var done: UInt64 = 0
      let failure = unsafe context.serverTransfer(
        &mount, found.file, offset: offset, length: length, write: write, done: &done
      ) { at, piece in
        unsafe machine.copyMemory(header, offset: memoryOffset + at, bytes: piece, store: !write)
      }
      if write, done != 0 { context.modified(view) }
      // Memory-object reads on a server volume likewise never turn damage
      // or an invalid destination into fabricated EOF.
      if !write, let failure {
        return .failed(failure == FileCode.invalidArgument ? FileCode.outOfRange : failure)
      }
      if write, done == 0, let failure {
        return .failed(failure == FileCode.invalidArgument ? FileCode.outOfRange : failure)
      }
      return FileAnswer(result0: done)
    }
  }

  /// `File.sync`, `File.resize`, `File.allocate` and `File.clone` on a server
  /// volume. Allocate and clone reach the server, whose backing filesystem
  /// performs them or answers unsupported; every growth operation first
  /// observes the composing system's hard file-size ceiling.
  // Invariant: As `serverRun`.
  func serverControl(
    _ number: UInt64, _ words: UnsafeBufferPointer<UInt64>, _ found: FileOperand,
    source: FileOperand? = nil
  ) -> FileAnswer? {
    let view = found.view
    let context = self
    return calls.machine.withServer(volume: view.volume, mount: view.mount) {
      mount -> FileAnswer in
      switch number {
      case TarwinCall.fileSync:
        return mount.volume.syncFile(file: found.file).map { .failed($0) } ?? FileAnswer()
      case TarwinCall.fileResize:
        let error = unsafe mount.volume.resizeFile(
          file: found.file, size: words[1], limit: mount.fileSizeLimit,
          isUnmapped: {
            unsafe context.memory.pointee.isUnmapped(
              volume: view.volume, mount: view.mount, object: view.object, above: $0.lowerBound)
          })
        if let error { return .failed(error) }
        context.modified(view)
        return FileAnswer()
      case TarwinCall.fileAllocate:
        let error = unsafe mount.volume.allocateFile(
          file: found.file, offset: words[1], length: words[2],
          options: UInt32(truncatingIfNeeded: words[3]), limit: mount.fileSizeLimit)
        if let error { return .failed(error) }
        if unsafe words[3] != 0 { context.modified(view) }
        return FileAnswer()
      case TarwinCall.fileClone:
        // The boundary proved the source handle with Read. The clone is one
        // volume's operation: a source of another volume copies in the
        // caller, never across the wire.
        guard let source, source.view.volume == view.volume, source.view.mount == view.mount
        else { return .failed(FileCode.unsupported) }
        let error = mount.volume.cloneFile(
          destination: found.file, source: source.file, limit: mount.fileSizeLimit)
        if let error { return .failed(error) }
        context.modified(view)
        return FileAnswer()
      default: return .failed(FileCode.unsupported)
      }
    }
  }

  func serverFileInfo(_ found: FileOperand) -> Result<TrfsFileInfo, TrfsNamespaceError>? {
    let view = found.view
    return calls.machine.withServer(volume: view.volume, mount: view.mount) {
      $0.volume.fileInfo(file: found.file)
    }
  }
}
