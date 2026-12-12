import TRFS
import TarwinFsWire
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinObject
import TarwinSyscall

@_semantics("tarwin.context.any")
private func outcome(_ code: UInt32) -> NamespaceOutcome {
  switch code {
  case FileCode.invalidHandle: return .invalidHandle
  case FileCode.wrongType: return .wrongType
  case FileCode.accessDenied: return .accessDenied
  default: return .invalidArgument
  }
}

@_semantics("tarwin.context.any")
func wireKind(_ kind: TrfsNodeKind) -> UInt8 {
  switch kind {
  case .file: return 0
  case .directory: return 1
  case .symlink: return 2
  }
}

extension KernelFileContext: NamespaceContext {
  public mutating func spanInRange(_ address: UInt64, _ count: UInt64) -> Bool {
    let range = calls.userRange
    return userBufferInRange(address, count, range.lowerBound, range.upperBound)
  }

  public mutating func preflight(handle: UInt64, kind: UInt64, need: UInt64, port: UInt64)
    -> NamespaceOutcome?
  {
    if kind != 0 {
      if case .failure(let code) = operand(handle, kind: UInt32(kind), need: need) {
        return outcome(code)
      }
    }
    if case .failure(let code) = self.port(port) { return outcome(code) }
    return nil
  }

  /// Copy a name or path of the caller into `buffer`.
  // Invariant: The provider proved the span inside the user range and no
  // longer than the buffer it is copied into.
  mutating func copyIn(
    _ address: UInt64, _ length: UInt64, _ buffer: UnsafeMutableRawBufferPointer
  ) -> UnsafeRawBufferPointer? {
    guard length <= UInt64(buffer.count) else { return nil }
    let bytes = unsafe UnsafeMutableRawBufferPointer(rebasing: buffer[0..<Int(length)])
    guard unsafe length == 0 || calls.readBytes(from: address, into: bytes) else { return nil }
    return UnsafeRawBufferPointer(bytes)
  }

  // Invariant: the operation number and exact argument count are validated
  // here rather than trusted from the provider.
  public mutating func forward(number: UInt64, words: UnsafeBufferPointer<UInt64>)
    -> NamespaceOutcome
  {
    // The operation number and exact argument count are authority at this
    // boundary too. Without that check an unknown direct number falls into
    // the file-open shape below, and a truncated call can index a completion
    // word it does not have.
    let argumentCount: Int
    switch number {
    case TarwinCall.nodeLookup, TarwinCall.nodeList, TarwinCall.nodeDelete:
      argumentCount = 6
    case TarwinCall.nodeCreate:
      argumentCount = 8
    case TarwinCall.nodeRename:
      argumentCount = 9
    case TarwinCall.nodeInfo, TarwinCall.nodeDisplayPath, TarwinCall.sharedContainerOpen:
      argumentCount = 5
    case TarwinCall.nodeSetAttributes, TarwinCall.fileOpen:
      argumentCount = 4
    default:
      return .invalidArgument
    }
    guard words.count == argumentCount else { return .invalidArgument }
    let portWord: Int
    switch number {
    case TarwinCall.nodeCreate: portWord = 6
    case TarwinCall.nodeRename: portWord = 7
    case TarwinCall.nodeLookup, TarwinCall.nodeList, TarwinCall.nodeDelete: portWord = 4
    case TarwinCall.nodeSetAttributes, TarwinCall.fileOpen: portWord = 2
    default: portWord = 3
    }
    var base: FileOperand? = nil
    if number != TarwinCall.sharedContainerOpen {
      switch unsafe operand(words[0], kind: TarwinKind.node, need: 0) {
      case .failure(let code): return outcome(code)
      case .success(let found): base = found
      }
    }
    let object = unsafe base?.view.koid ?? calls.process.pointee.koid
    guard
      let reservation = unsafe reserve(
        port: words[portWord], object: object, name: words[0], key: words[portWord + 1],
        kind: Self.completionNamespace)
    else { return unsafe portRefusal(words[portWord]).map(outcome) ?? .quotaExceeded }
    let answer: FileAnswer
    if let base {
      answer = unsafe run(number, words, base)
    } else {
      answer = unsafe openSharedContainer(words)
    }
    complete(reservation, answer)
    return .submitted
  }

  // Invariant: As `forward`.
  private mutating func run(
    _ number: UInt64, _ words: UnsafeBufferPointer<UInt64>, _ base: FileOperand
  ) -> FileAnswer {
    let view = base.view
    var context = self
    var second: FileOperand? = nil
    if number == TarwinCall.nodeLookup {
      // Rights are a closed wire space. RIGHTS_SAME is the one symbolic
      // value lookup may carry; wider bits are malformed rather than merely
      // another way to be denied.
      guard unsafe words[3] == .max || unsafe words[3] & ~KernelFileSpace.nodeMaximumRights == 0
      else { return .failed(FileCode.invalidArgument) }
    }
    if number == TarwinCall.nodeCreate {
      // The syscall provider rejects these shapes synchronously; the object
      // boundary keeps the same closed kind, option and rights space rather
      // than ever widening a malformed direct call into file creation.
      guard unsafe words[3] <= 1, unsafe words[4] & ~3 == 0, unsafe words[4] != 3,
        unsafe words[5] != .max, unsafe words[5] & ~KernelFileSpace.nodeMaximumRights == 0
      else { return .failed(FileCode.invalidArgument) }
    }
    if number == TarwinCall.nodeDelete {
      guard unsafe words[3] & ~3 == 0 else { return .failed(FileCode.invalidArgument) }
    }
    if number == TarwinCall.nodeRename {
      guard unsafe words[6] & ~3 == 0, unsafe words[6] != 3
      else { return .failed(FileCode.invalidArgument) }
      switch unsafe operand(words[3], kind: TarwinKind.node, need: TarwinRights.create) {
      case .failure(let code): return .failed(code)
      case .success(let found): second = found
      }
      // One volume's anchor publishes a rename; two volumes have none.
      guard let second, second.view.volume == view.volume, second.view.mount == view.mount
      else { return .failed(FileCode.unsupported) }
    }
    let machine = calls.machine
    let ran = machine.withMount(volume: view.volume, mount: view.mount) { mount -> FileAnswer in
      switch number {
      case TarwinCall.nodeLookup: return unsafe context.lookup(&mount, words, base)
      case TarwinCall.nodeList: return unsafe context.list(&mount, words, base)
      case TarwinCall.nodeCreate: return unsafe context.create(&mount, words, base)
      case TarwinCall.nodeDelete: return unsafe context.delete(&mount, words, base)
      case TarwinCall.nodeRename: return unsafe context.rename(&mount, words, base, second!)
      case TarwinCall.nodeInfo: return unsafe context.info(&mount, words, base)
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
        // The TRFS format stores neither timestamps nor attribute bits.
        return .failed(FileCode.unsupported)
      default: return unsafe context.open(&mount, words, base)
      }
    }
    if let ran { return ran }
    return unsafe serverRun(number, words, base, second) ?? .failed(FileCode.invalidHandle)
  }

  // Invariant: As `forward`; the mount's buffers are this operation's.
  private mutating func lookup(
    _ mount: inout KernelMount<M.Media>, _ words: UnsafeBufferPointer<UInt64>, _ base: FileOperand
  ) -> FileAnswer {
    guard let path = unsafe copyIn(words[1], words[2], mount.path) else {
      return .failed(FileCode.invalidArgument)
    }
    switch unsafe mount.namespace.lookupBytes(
      in: mount.volume, base: base.node, path: path, storage: mount.walk, rights: words[3])
    {
    case .failure(let error): return .failed(error)
    case .success(let node):
      return answer(
        install(
          kind: TarwinKind.node, volume: node.volume, mount: node.mount, object: node.object,
          rights: node.rights))
    }
  }

  /// Pack `DirEntry` records (LibTessera section 13.1) into the mount's
  /// bounce buffer and copy them out: as many whole entries as fit.
  // Invariant: As `lookup`. Every store is inside `limit`, checked first.
  private mutating func list(
    _ mount: inout KernelMount<M.Media>, _ words: UnsafeBufferPointer<UInt64>, _ base: FileOperand
  ) -> FileAnswer {
    guard let snapshot = mount.volume.snapshot else { return .failed(FileCode.ioFailed) }
    let out = unsafe mount.bounce
    let limit = unsafe Int(min(words[3], UInt64(out.count)))
    var used = 0
    var next: UInt64 = 0
    var refused = false
    let walked = unsafe mount.namespace.forEachEntry(
      in: mount.volume, directory: base.node, from: words[1]
    ) { child, kind, name, resume in
      let size = 32 + (name.count + 7) & ~7
      guard used + size <= limit else {
        refused = true
        return false
      }
      let entry = unsafe UnsafeMutableRawBufferPointer(rebasing: out[used..<used + size])
      unsafe entry.initializeMemory(as: UInt8.self, repeating: 0)
      unsafe entry.storeBytes(of: UInt16(size), toByteOffset: 0, as: UInt16.self)
      unsafe entry.storeBytes(of: wireKind(kind), toByteOffset: 2, as: UInt8.self)
      unsafe entry.storeBytes(of: UInt16(name.count), toByteOffset: 4, as: UInt16.self)
      unsafe entry.storeBytes(of: child, toByteOffset: 8, as: UInt64.self)
      if kind == .file {
        unsafe entry.storeBytes(
          of: mount.volume.length(child, in: snapshot) ?? 0, toByteOffset: 16, as: UInt64.self)
      }
      unsafe UnsafeMutableRawBufferPointer(rebasing: entry[32...]).copyMemory(from: name)
      used += size
      next = resume
      return true
    }
    switch walked {
    case .failure(let error): return .failed(error)
    case .success(let ended):
      // Not even one entry fits the caller's buffer.
      if refused, used == 0 { return .failed(FileCode.outOfRange) }
      let bytes = unsafe UnsafeRawBufferPointer(rebasing: out[0..<used])
      guard unsafe used == 0 || calls.writeBytes(to: words[2], from: bytes) else {
        return .failed(FileCode.invalidArgument)
      }
      return FileAnswer(result0: UInt64(used), result1: ended ? 0 : next)
    }
  }

  // Invariant: As `lookup`.
  private mutating func create(
    _ mount: inout KernelMount<M.Media>, _ words: UnsafeBufferPointer<UInt64>, _ base: FileOperand
  ) -> FileAnswer {
    guard let name = unsafe copyIn(words[1], words[2], mount.name) else {
      return .failed(FileCode.invalidArgument)
    }
    var existed = false
    if unsafe words[4] & 2 != 0, let snapshot = mount.volume.snapshot {
      if case .absent = unsafe mount.volume.lookup(base.view.object, nameBytes: name, in: snapshot)
      {
      } else {
        existed = true
      }
    }
    switch unsafe mount.namespace.create(
      in: &mount.volume, directory: base.node, nameBytes: name,
      kind: words[3] == 1 ? .directory : .file, rights: words[5], exclusive: words[4] & 1 != 0,
      openExisting: words[4] & 2 != 0)
    {
    case .failure(let error): return .failed(error)
    case .success(let node):
      if !existed {
        unsafe changed(
          mount, volume: node.volume, incarnation: node.mount, directory: base.view.object,
          event: TrfsWatchMask.created, node: node.object, name: name)
      }
      return answer(
        install(
          kind: TarwinKind.node, volume: node.volume, mount: node.mount, object: node.object,
          rights: node.rights))
    }
  }

  /// The object a name of a directory leads to, 0 when it leads nowhere.
  // Invariant: `name` is the mount's buffer, valid for the operation.
  private func child(
    _ mount: borrowing KernelMount<M.Media>, _ directory: UInt64, _ name: UnsafeRawBufferPointer
  ) -> UInt64 {
    guard let snapshot = mount.volume.snapshot else { return 0 }
    switch unsafe mount.volume.lookup(directory, nameBytes: name, in: snapshot) {
    case .file(let id), .directory(let id), .symlink(let id): return id
    default: return 0
    }
  }

  // Invariant: As `lookup`.
  private mutating func delete(
    _ mount: inout KernelMount<M.Media>, _ words: UnsafeBufferPointer<UInt64>, _ base: FileOperand
  ) -> FileAnswer {
    guard let name = unsafe copyIn(words[1], words[2], mount.name) else {
      return .failed(FileCode.invalidArgument)
    }
    let gone = unsafe child(mount, base.view.object, name)
    // TRFS keeps no trash: a deletion is permanent with or without the flag.
    if let error = unsafe mount.namespace.delete(
      in: &mount.volume, directory: base.node, nameBytes: name, recursive: words[3] & 1 != 0)
    {
      return .failed(error)
    }
    if gone != 0 {
      unsafe changed(
        mount, volume: base.view.volume, incarnation: base.view.mount,
        directory: base.view.object, event: TrfsWatchMask.deleted, node: gone, name: name)
    }
    return FileAnswer()
  }

  // Invariant: As `lookup`.
  private mutating func rename(
    _ mount: inout KernelMount<M.Media>, _ words: UnsafeBufferPointer<UInt64>,
    _ from: FileOperand, _ to: FileOperand
  ) -> FileAnswer {
    guard let fromName = unsafe copyIn(words[1], words[2], mount.name),
      let toName = unsafe copyIn(words[4], words[5], mount.path)
    else { return .failed(FileCode.invalidArgument) }
    let moved = unsafe child(mount, from.view.object, fromName)
    let displaced = unsafe child(mount, to.view.object, toName)
    let mode: TrfsRenameMode =
      unsafe words[6] & 2 != 0 ? .exchange : words[6] & 1 != 0 ? .replace : .noReplace
    switch unsafe mount.namespace.renameEffect(
      in: &mount.volume, fromDirectory: from.node, fromNameBytes: fromName, toDirectory: to.node,
      toNameBytes: toName, mode: mode)
    {
    case .failure(let error): return .failed(error)
    case .success(.unchanged): return FileAnswer()
    case .success(.changed): break
    }
    // A rename to its own name is defined as successful but changes nothing,
    // so the namespace reports it unchanged and it posts no change evidence.
    // Every other successful rename is one atomic change whose halves carry
    // one cookie (LibTessera section 13.3).
    guard moved != 0 else { return FileAnswer() }
    let cookie = unsafe files.pointee.renameCookie()
    let volume = from.view.volume
    let incarnation = from.view.mount
    unsafe changed(
      mount, volume: volume, incarnation: incarnation, directory: from.view.object,
      event: TrfsWatchMask.renamed, node: mode == .exchange ? displaced : moved, cookie: cookie,
      name: fromName)
    unsafe changed(
      mount, volume: volume, incarnation: incarnation, directory: to.view.object,
      event: TrfsWatchMask.renamed, node: moved, cookie: cookie, name: toName)
    return FileAnswer()
  }

  /// `NodeInfo` (LibTessera section 13.1), 128 bytes.
  // Invariant: As `lookup`; the bounce buffer is at least a page.
  private mutating func info(
    _ mount: inout KernelMount<M.Media>, _ words: UnsafeBufferPointer<UInt64>, _ base: FileOperand
  ) -> FileAnswer {
    guard let snapshot = mount.volume.snapshot,
      let kind = mount.volume.kind(of: base.view.object, in: snapshot)
    else { return .failed(FileCode.ioFailed) }
    let record = unsafe UnsafeMutableRawBufferPointer(rebasing: mount.bounce[0..<128])
    unsafe record.initializeMemory(as: UInt8.self, repeating: 0)
    let size = kind == .file ? mount.volume.length(base.view.object, in: snapshot) ?? 0 : 0
    var allocated: UInt64 = 0
    let responseBytes = unsafe words[2]
    if kind == .file && responseBytes > 112 {
      guard let backed = mount.volume.allocatedBytes(of: base.view.object, in: snapshot)
      else { return .failed(FileCode.ioFailed) }
      allocated = backed
    }
    unsafe record.storeBytes(of: UInt32(wireKind(kind)), toByteOffset: 0, as: UInt32.self)
    unsafe record.storeBytes(
      of: mount.namespace.protects(base.view.object) ? 1 : 0, toByteOffset: 4, as: UInt32.self)
    unsafe record.storeBytes(of: size, toByteOffset: 8, as: UInt64.self)
    unsafe record.storeBytes(of: base.view.object, toByteOffset: 16, as: UInt64.self)
    unsafe record.storeBytes(of: base.view.volume, toByteOffset: 24, as: UInt64.self)
    unsafe record.storeBytes(of: base.node.rights, toByteOffset: 64, as: UInt64.self)
    // Every TRFS page is encrypted at rest (Tarwin section 20.3).
    unsafe record.storeBytes(of: 1 << 3, toByteOffset: 100, as: UInt32.self)
    unsafe record.storeBytes(of: 4096, toByteOffset: 104, as: UInt32.self)
    unsafe record.storeBytes(of: allocated, toByteOffset: 112, as: UInt64.self)
    let count = unsafe Int(min(words[2], 128))
    let bytes = unsafe UnsafeRawBufferPointer(rebasing: record[0..<count])
    guard unsafe count == 0 || calls.writeBytes(to: words[1], from: bytes) else {
      return .failed(FileCode.invalidArgument)
    }
    return FileAnswer(result0: UInt64(count))
  }

  // Invariant: As `lookup`.
  private mutating func open(
    _ mount: inout KernelMount<M.Media>, _ words: UnsafeBufferPointer<UInt64>, _ base: FileOperand
  ) -> FileAnswer {
    let memory = unsafe self.memory
    let view = base.view
    switch unsafe mount.namespace.openFile(
      in: &mount.volume, node: base.node, mode: words[1],
      isUnmapped: {
        unsafe memory.pointee.isUnmapped(
          volume: view.volume, mount: view.mount, object: view.object, above: $0.lowerBound)
      })
    {
    case .failure(let error): return .failed(error)
    case .success(let file):
      if file.mode & TrfsOpenMode.truncate != 0 {
        let none = unsafe UnsafeBufferPointer<UInt8>(start: nil, count: 0)
        unsafe files.pointee.post(
          volume: view.volume, mount: view.mount, object: view.object,
          event: TrfsWatchMask.modified, node: view.object, cookie: 0, name: none,
          recursiveOnly: false, notify: { unsafe notify($0) })
        unsafe memory.pointee.changed(
          volume: view.volume, mount: view.mount, object: view.object)
      }
      return answer(
        install(
          kind: TarwinKind.file, volume: file.volume, mount: file.mount, object: file.object,
          rights: file.rights, mode: file.mode))
    }
  }

  // Invariant: As `forward`. The identifier is copied into kernel storage of
  // this call before it is read.
  private mutating func openSharedContainer(_ words: UnsafeBufferPointer<UInt64>) -> FileAnswer {
    // The provider bounds the identifier at 4096 bytes; a container
    // identifier is a short name, and one that does not fit names nothing.
    var storage: (UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64, UInt64) =
      (0, 0, 0, 0, 0, 0, 0, 0)
    let process = unsafe calls.process.pointee.koid
    let machine = calls.machine
    var calls = self.calls
    let length = unsafe words[1]
    let found: SharedContainerLookup? = withUnsafeMutableBytes(of: &storage) { buffer in
      guard length <= UInt64(buffer.count) else { return .notFound }
      let id = unsafe UnsafeMutableRawBufferPointer(rebasing: buffer[0..<Int(length)])
      guard unsafe length == 0 || calls.readBytes(from: words[0], into: id) else { return nil }
      return unsafe machine.sharedContainer(id: UnsafeRawBufferPointer(id), process: process)
    }
    switch found {
    case nil: return .failed(FileCode.invalidArgument)
    case .notEntitled: return .failed(FileCode.notEntitled)
    case .notFound: return .failed(FileCode.notFound)
    case .found(let root):
      let wanted = unsafe words[2]
      // Unlike lookup, SharedContainer.open has no RIGHTS_SAME spelling: its
      // requested rights are explicit. Treating the sentinel as "same" here
      // would widen a malformed direct call into the container's full root.
      guard wanted != TarwinRights.same, wanted & ~KernelFileSpace.nodeMaximumRights == 0
      else { return .failed(FileCode.invalidArgument) }
      let rights = wanted
      guard rights != 0, rights & ~root.rights == 0 else { return .failed(FileCode.accessDenied) }
      return answer(
        install(
          kind: TarwinKind.node, volume: root.volume, mount: root.mount, object: root.object,
          rights: rights))
    }
  }

  // Invariant: `files` is the pinned storage the initializer was promised;
  // a taken queue is this call's until a Watch object owns it.
  public mutating func watch(node: UInt64, mask: UInt64) -> (NamespaceOutcome?, UInt64) {
    // The mask is a closed wire space at this boundary too, exactly as the
    // operation number and mode words of `forward` and `control` are: event
    // classes in bits 0-4 plus Recursive at bit 8, with at least one event
    // class. The provider rejects wider words synchronously; here the same
    // space stays closed so a malformed direct watch cannot arm a shape the
    // wire does not have, and a word with bits above bit 31 is refused
    // rather than trapping the conversion into the mask the volumes check.
    guard mask & ~UInt64(TrfsWatchMask.validBits) == 0,
      mask & UInt64(TrfsWatchMask.eventBits) != 0
    else { return (.invalidArgument, 0) }
    let mask32 = UInt32(truncatingIfNeeded: mask)
    let files = unsafe self.files
    let base: FileOperand
    switch operand(node, kind: TarwinKind.node, need: 0) {
    case .failure(let code): return (outcome(code), 0)
    case .success(let found): base = found
    }
    var queue = unsafe files.pointee.takeWatch()
    if queue == -1 {
      unsafe files.pointee.reclaim()
      unsafe files.pointee.reclaim()
      unsafe queue = files.pointee.takeWatch()
    }
    guard queue != -1 else { return (.quotaExceeded, 0) }
    let storage = unsafe files.pointee.watchStorage(queue)
    let view = base.view
    var armed: TrfsNamespaceError?? = calls.machine.withMount(
      volume: view.volume, mount: view.mount
    ) { mount -> TrfsNamespaceError? in
      switch unsafe mount.namespace.watch(
        in: mount.volume, node: base.node, mask: mask32, storage: storage)
      {
      case .failure(let error): return error
      case .success(let made):
        unsafe files.pointee.armWatch(queue, made)
        return nil
      }
    }
    if armed == nil {
      unsafe armed = serverWatch(base, mask: mask32, queue: queue, storage: storage)
    }
    let refused: NamespaceOutcome?
    switch armed {
    case nil: refused = .invalidHandle
    case .some(nil): refused = nil
    case .some(.some(let error)):
      switch error {
      case .accessDenied: refused = .accessDenied
      case .notDirectory: refused = .notDirectory
      case .wrongVolume, .staleMount: refused = .invalidHandle
      case .operationFailed, .damaged: refused = .internalError
      default: refused = .invalidArgument
      }
    }
    if let refused {
      unsafe files.pointee.returnWatch(queue)
      return (refused, 0)
    }
    switch install(
      kind: TarwinKind.watch, volume: view.volume, mount: view.mount, object: view.object,
      rights: KernelFileSpace.watchRights, mask: mask32, queue: queue)
    {
    case .success(let name): return (nil, name)
    case .failure(let code):
      return (code == FileCode.limit ? .quotaExceeded : outcome(code), 0)
    }
  }

  // Invariant: `files` is the pinned storage the initializer was promised.
  // The staging bytes are this reader's between `drain` and `finishDrain`.
  public mutating func watchRead(watch: UInt64, out: UInt64, outBytes: UInt64)
    -> (NamespaceOutcome?, UInt64)
  {
    let files = unsafe self.files
    let found: FileOperand
    switch operand(watch, kind: TarwinKind.watch, need: TarwinRights.read) {
    case .failure(let code): return (outcome(code), 0)
    case .success(let operand): found = operand
    }
    let context = self
    let limit = Int(min(outBytes, UInt64(Int32.max)))
    switch unsafe files.pointee.drain(found.view, limit: limit, notify: { unsafe context.notify($0) })
    {
    // Another reader holds the events of this instant: none for this one.
    case .busy, .empty: return (nil, 0)
    case .overrun: return (.overrun, 0)
    case .bytes(let bytes):
      let delivered = unsafe calls.writeBytes(to: out, from: bytes)
      unsafe files.pointee.finishDrain(
        found.view, delivered: delivered, notify: { unsafe context.notify($0) })
      return delivered ? (nil, UInt64(bytes.count)) : (.invalidArgument, 0)
    }
  }
}
