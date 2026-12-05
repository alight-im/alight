import TRFS
import TarwinABI
import TarwinCallKernel
import TarwinIPC
import TarwinIoCompletion
import TarwinKernelCalls
import TarwinObject
import TarwinSync
import TarwinSyscall

/// A root the Namespace service's shared containers name (LibTessera
/// section 13.5): a directory of a mounted volume and the most rights a
/// caller may hold on it.
public struct FileRoot {
  public let volume, mount, object, rights: UInt64
  public init(volume: UInt64, mount: UInt64, object: UInt64, rights: UInt64) {
    self.volume = volume
    self.mount = mount
    self.object = object
    self.rights = rights
  }
}

public enum SharedContainerLookup {
  case found(FileRoot)
  case notEntitled
  case notFound
}

/// What the file calls need from the kernel besides the call machine: the
/// mounted volumes, the completion ports and the memory objects.
public protocol FileCallMachine: CallMachine {
  associatedtype Media: TrfsMedia
  associatedtype Ports: IoPorts & ~Copyable

  /// The completion ports, a handle used for one call.
  func ports() -> Ports
  /// Run `body` with exclusive use of the mount `mount` of volume `volume`,
  /// or answer nil when that incarnation is not mounted. The exclusion is a
  /// sleeping lock: `body` reads and writes the media and copies to and
  /// from user memory, which may fault. It does not nest: a fault inside
  /// `body` on a page of a file of this mount asks for the mount again, and
  /// that inner use answers nil, so the copy fails instead of waiting for
  /// its own thread.
  func withMount<R>(
    volume: UInt64, mount: UInt64, _ body: (inout KernelMount<Media>) -> R
  ) -> R?
  /// Write back the pages mappings changed in the file memory `memory`, so
  /// a file call reads and overwrites the bytes the mappings hold: the
  /// memory manager makes the writable translations of the memory read-only
  /// and the pager stores its changed pages (`TrfsFilePager.flush`), under
  /// the pager's lock. Called with no mount held. False when a page could
  /// not be written.
  func flushFileMemory(_ memory: UInt64) -> Bool
  /// Copy between kernel bytes and the memory object `memory` at `offset`:
  /// into the object when `store`. False when the span is outside the object
  /// or a page of it cannot be provided.
  func copyMemory(
    _ memory: UnsafePointer<ObjectHeader>, offset: UInt64, bytes: UnsafeMutableRawBufferPointer,
    store: Bool
  ) -> Bool
  /// The shared container `id` names for the process `process`.
  func sharedContainer(id: UnsafeRawBufferPointer, process: UInt64) -> SharedContainerLookup
  /// Write the user-presentable path of a node into `out` and answer its
  /// length, or nil when the Namespace service has given the kernel none.
  func displayPath(
    volume: UInt64, mount: UInt64, object: UInt64, into out: UnsafeMutableRawBufferPointer
  ) -> Int?

  /// How the kernel reaches a file-system server around its ring pair.
  associatedtype Server: FsServerLink
  /// Run `body` with exclusive use of the mount of the file-system server's
  /// volume `volume` whose epoch is `mount` (Tarwin section 20.5), or
  /// answer nil when that incarnation is not mounted. The exclusion is a
  /// sleeping lock, as `withMount`'s: `body` waits for the server and
  /// copies to and from user memory. A volume number names a TRFS mount or
  /// a server mount, never both.
  func withServer<R>(
    volume: UInt64, mount: UInt64, _ body: (inout KernelServerMount<Server>) -> R
  ) -> R?
}

/// Error codes of LibTessera section 4 the file calls complete with.
enum FileCode {
  static var invalidArgument: UInt32 { 1 }
  static var invalidHandle: UInt32 { 2 }
  static var wrongType: UInt32 { 3 }
  static var accessDenied: UInt32 { 4 }
  static var notEntitled: UInt32 { 5 }
  static var outOfRange: UInt32 { 6 }
  static var invalidPath: UInt32 { 9 }
  static var unsupported: UInt32 { 10 }
  static var notFound: UInt32 { 20 }
  static var alreadyExists: UInt32 { 21 }
  static var busy: UInt32 { 22 }
  static var cancelled: UInt32 { 26 }
  static var limit: UInt32 { 30 }
  static var noSpace: UInt32 { 31 }
  static var notDirectory: UInt32 { 40 }
  static var isDirectory: UInt32 { 41 }
  static var notEmpty: UInt32 { 42 }
  static var protectedNode: UInt32 { 43 }
  static var ioFailed: UInt32 { 70 }

  @_semantics("tarwin.context.any")
  static func of(_ error: TrfsNamespaceError) -> UInt32 {
    switch error {
    case .invalidArgument: return invalidArgument
    case .outOfRange: return outOfRange
    case .invalidPath: return invalidPath
    case .wrongVolume, .staleMount: return invalidHandle
    case .accessDenied: return accessDenied
    case .notFound: return notFound
    case .notDirectory: return notDirectory
    case .isDirectory: return isDirectory
    case .alreadyExists: return alreadyExists
    case .protectedNode: return protectedNode
    case .unsupported: return unsupported
    case .busy: return busy
    case .noSpace: return noSpace
    case .notEmpty: return notEmpty
    case .operationFailed, .damaged: return ioFailed
    }
  }
}

/// What one operation answers on the port.
struct FileAnswer {
  var result0: UInt64 = 0
  var result1: UInt64 = 0
  var error: UInt32 = 0
  @_semantics("tarwin.context.any")
  static func failed(_ code: UInt32) -> FileAnswer { FileAnswer(error: code) }
  @_semantics("tarwin.context.any")
  static func failed(_ error: TrfsNamespaceError) -> FileAnswer {
    FileAnswer(error: FileCode.of(error))
  }
}

/// A handle resolved for one operation: the object and the rights the
/// handle carries on it.
struct FileOperand {
  let view: FileObjectView
  let rights: UInt64
  var node: TrfsNodeCapability {
    TrfsNodeCapability(
      volume: view.volume, mount: view.mount, object: view.object, rights: rights & view.rights)
  }
  var file: TrfsFileCapability {
    TrfsFileCapability(
      volume: view.volume, mount: view.mount, object: view.object, rights: rights & view.rights,
      mode: view.mode)
  }
}

/// The kernel's side of the namespace and file providers (`NamespaceCalls`,
/// `FileIoCalls`) for mounted TRFS volumes: it resolves Node, File and Watch
/// names in the calling process's table, runs the operation on the mount
/// through `TrfsNamespace`, which enforces the capability, and completes on
/// the caller's port (Tarwin section 20.4, LibTessera section 13).
///
/// An operation runs to its end inside the call: the completion is reserved
/// first, so a port without room refuses the call before anything changed,
/// and is posted when the operation is over. Only `File.lock` outlives its
/// call. The kernel's `CallMachine` routes `destroy` of a Node, File or
/// Watch header to `KernelFileSpace.destroy` and a port's cancellation of a
/// File operation to `cancel`.
@safe
public struct KernelFileContext<M: FileCallMachine> {
  public var calls: KernelCallContext<M>
  public let files: UnsafePointer<KernelFileSpace>
  public let memory: UnsafePointer<KernelFileMemory>

  static var completionIo: UInt32 { 3 }
  static var completionNamespace: UInt32 { 4 }

  /// `files` and `memory` are pinned kernel storage that outlives the call;
  /// `files` is built over the object space `calls` uses.
  // Invariant: The caller's promise above, taken once.
  @_semantics("tarwin.context.any")
  public init(
    calls: KernelCallContext<M>, files: UnsafePointer<KernelFileSpace>,
    memory: UnsafePointer<KernelFileMemory>
  ) {
    self.calls = calls
    unsafe self.files = files
    unsafe self.memory = memory
  }

  // MARK: Shared parts

  /// The Appendix A.3 argument-tail copy both the namespace and the file-I/O
  /// context require: the call context's fault-recoverable unprivileged user
  /// accessor, which confines the span to the user range. The provider's
  /// fail-closed default is never acceptable here because the composition's
  /// calls carry tails.
  // Invariant: `destination` is the provider's kernel scratch; the user
  // address goes only to the machine's fault-recoverable accessors.
  @_semantics("tarwin.context.any")
  public mutating func readBytes(
    from address: UInt64, into destination: UnsafeMutableRawBufferPointer
  ) -> Bool {
    unsafe calls.readBytes(from: address, into: destination)
  }

  /// Wake the waiters of an object whose signals changed.
  // Invariant: `header` is a live header of the file space, held by it.
  @_semantics("tarwin.context.any")
  func notify(_ header: UnsafePointer<ObjectHeader>) {
    let machine = calls.machine
    _ = unsafe wakeObjectWaiters(
      calls.space.pointee.objectWaits, object: header,
      change: { machine.schedule($0, deadline: .max) })
    unsafe machine.signalsChanged(header)
  }

  /// Resolve `name` to an object of the file space. The view is a copy of
  /// the object's payload, which never changes, so it outlives the pin.
  // Invariant: The grant's header is referenced until the grant is dropped.
  mutating func operand(_ name: UInt64, kind: UInt32, need: UInt64) -> FileResult<FileOperand>
  {
    let files = unsafe self.files
    return calls.withRead { reader, lifecycle in
      switch reader.pinWithinEpoch(name, kind: kind, need: need) {
      case .invalidHandle: return .failure(FileCode.invalidHandle)
      case .wrongType: return .failure(FileCode.wrongType)
      case .accessDenied: return .failure(FileCode.accessDenied)
      case .found(let grant):
        let view = unsafe files.pointee.view(grant.header)
        let rights = grant.rights
        unsafe grant.drop { unsafe lifecycle.retire($0) }
        guard let view else { return .failure(FileCode.wrongType) }
        return .success(FileOperand(view: view, rights: rights))
      }
    }
  }

  /// The KOID of the port `name` names with Write, 0 for no port.
  // Invariant: The grant's header is referenced until the grant is dropped.
  mutating func port(_ name: UInt64) -> FileResult<UInt64> {
    guard name != 0 else { return .success(0) }
    return calls.withRead { reader, lifecycle in
      switch reader.pinWithinEpoch(name, kind: TarwinKind.port, need: TarwinRights.write) {
      case .invalidHandle: return .failure(FileCode.invalidHandle)
      case .wrongType: return .failure(FileCode.wrongType)
      case .accessDenied: return .failure(FileCode.accessDenied)
      case .found(let grant):
        let koid = unsafe grant.header.pointee.koid
        unsafe grant.drop { unsafe lifecycle.retire($0) }
        return .success(koid)
      }
    }
  }

  /// Reserve the completion of an operation on `object` named `name`.
  // Invariant: The process state is the pinned storage the call context was
  // promised.
  mutating func reserve(port: UInt64, object: UInt64, name: UInt64, key: UInt64, kind: UInt32)
    -> IoReservation?
  {
    guard case .success(let koid) = self.port(port), koid != 0 else { return nil }
    var ports = calls.machine.ports()
    return IoReservation(
      port: koid, object: object, key: key, kind: kind,
      owner: OperationHandle(process: unsafe calls.process.pointee.koid, name: name),
      ports: &ports)
  }

  /// Why `reserve` answered nil for the port `name`: the name is not a
  /// usable port (its code), or the port has no room for a completion (nil).
  mutating func portRefusal(_ name: UInt64) -> UInt32? {
    switch port(name) {
    case .failure(let code): return code
    case .success(let koid): return koid == 0 ? FileCode.invalidHandle : nil
    }
  }

  @_semantics("tarwin.context.any")
  func complete(_ reservation: consuming IoReservation, _ answer: FileAnswer) {
    var ports = calls.machine.ports()
    reservation.finish(at: calls.machine.monotonic(), ports: &ports) {
      var packet = PortPacket()
      packet.result0 = answer.result0
      packet.result1 = answer.result1
      packet.error = answer.error
      packet.subsystem = answer.error == 0 ? 0 : 1
      return packet
    }
  }

  /// Make an object of the file space and install its handle in the
  /// caller's table. Answers the new name. A watch queue passed in is the
  /// object's or returned to the space, whatever the outcome.
  // Invariant: `files` and the process state are the pinned storage the
  // initializers were promised; a fresh object is the caller's alone until
  // its handle is installed.
  mutating func install(
    kind: UInt32, volume: UInt64, mount: UInt64, object: UInt64, rights: UInt64, mode: UInt64 = 0,
    mask: UInt32 = 0, queue: Int = -1
  ) -> FileResult<UInt64> {
    let files = unsafe self.files
    let job = unsafe calls.process.pointee.job
    var made = unsafe files.pointee.create(
      kind: kind, ownerJob: job, volume: volume, mount: mount, object: object, rights: rights,
      mode: mode, mask: mask, queue: queue)
    if made == nil {
      // The pool may only be waiting for readers to leave: one call starts
      // a grace period, the next ends it.
      unsafe files.pointee.reclaim()
      unsafe files.pointee.reclaim()
      unsafe made = files.pointee.create(
        kind: kind, ownerJob: job, volume: volume, mount: mount, object: object, rights: rights,
        mode: mode, mask: mask, queue: queue)
    }
    guard let slot = made else {
      // No object took the watch queue: it goes back. An object that was
      // made owns it and returns it when it dies.
      if queue != -1 { unsafe files.pointee.returnWatch(queue) }
      return .failure(FileCode.limit)
    }
    let header = unsafe files.pointee.header(of: slot)
    return calls.withWriter { table, lifecycle in
      let result: FileResult<UInt64>
      switch unsafe table.install(header, rights: rights) {
      case .installed(let name): result = .success(name)
      case .limit: result = .failure(FileCode.limit)
      case .invalidHandle: result = .failure(FileCode.invalidHandle)
      case .accessDenied: result = .failure(FileCode.accessDenied)
      }
      unsafe files.pointee.publish(slot, retire: { unsafe lifecycle.retire($0) })
      return result
    }
  }

  @_semantics("tarwin.context.any")
  func answer(_ made: FileResult<UInt64>) -> FileAnswer {
    switch made {
    case .success(let name): return FileAnswer(result0: name)
    case .failure(let code): return .failed(code)
    }
  }

  /// Deliver a change of the directory `directory` to its watches and to
  /// the recursive watches of the directories above it.
  // Invariant: `files` is the pinned storage the initializer was promised.
  func changed(
    _ mount: borrowing KernelMount<M.Media>, volume: UInt64, incarnation: UInt64,
    directory: UInt64, event: UInt32, node: UInt64, cookie: UInt16 = 0,
    name: UnsafeRawBufferPointer
  ) {
    let files = unsafe self.files
    let bytes = unsafe UnsafeBufferPointer<UInt8>(
      start: name.baseAddress?.assumingMemoryBound(to: UInt8.self), count: name.count)
    unsafe files.pointee.post(
      volume: volume, mount: incarnation, object: directory, event: event, node: node,
      cookie: cookie, name: bytes, recursiveOnly: false, notify: { unsafe notify($0) })
    guard unsafe files.pointee.recursiveCount != 0 else { return }
    // A directory's index record names its parent; where a snapshot does
    // not store it, or the chain is deeper than a call may walk, the
    // recursive watches rescan.
    guard let snapshot = mount.volume.snapshot else { return }
    var at = directory
    var depth = 0
    while at != 1 {
      guard depth < 64, let parent = mount.volume.parent(ofDirectory: at, in: snapshot) else {
        unsafe files.pointee.overflowRecursive(
          volume: volume, mount: incarnation, notify: { unsafe notify($0) })
        return
      }
      unsafe files.pointee.post(
        volume: volume, mount: incarnation, object: parent, event: event, node: node,
        cookie: cookie, name: bytes, recursiveOnly: true, notify: { unsafe notify($0) })
      at = parent
      depth += 1
    }
  }

  /// A port's cancellation of an operation on the object `source`: only a
  /// waiting `File.lock` is still in flight.
  // Invariant: `files` is the pinned storage the initializer was promised.
  @_semantics("tarwin.context.any")
  public func cancel(source: UInt64, port: UInt64, operation: PortOperation) -> Bool {
    unsafe files.pointee.cancelLock(source: source, port: port, operation: operation) {
      complete($0, .failed($1))
    }
  }

  /// Mint the root Node of a mount for the holder of the `Namespace`
  /// resource (Tarwin section 20.4): the Namespace service builds every
  /// other Node from it. `resource` names the resource; `rights` are the
  /// rights of the new handle, a subset of the Node rights. Answers the new
  /// name, or a status of subsystem 1.
  // Invariant: The grant's header is referenced until the grant is dropped.
  public mutating func mintRoot(resource: UInt64, volume: UInt64, mount: UInt64, rights: UInt64)
    -> CallResult
  {
    let files = unsafe self.files
    let denied: UInt32? = calls.withRead { reader, lifecycle in
      switch reader.pinWithinEpoch(resource, kind: TarwinKind.resource, need: 0) {
      case .invalidHandle: return FileCode.invalidHandle
      case .wrongType: return FileCode.wrongType
      case .accessDenied: return FileCode.accessDenied
      case .found(let grant):
        let authorized = unsafe files.pointee.authorizesNamespace(grant.header)
        unsafe grant.drop { unsafe lifecycle.retire($0) }
        return authorized ? nil : FileCode.accessDenied
      }
    }
    if let denied { return CallResult(status: syscallStatus(denied, 1)) }
    guard rights != 0, rights & ~KernelFileSpace.nodeMaximumRights == 0 else {
      return CallResult(status: syscallStatus(FileCode.invalidArgument, 1))
    }
    let root = calls.machine.withMount(volume: volume, mount: mount) { mount in
      mount.namespace.root(in: mount.volume, rights: rights)
    }
    let minted: Result<TrfsNodeCapability, TrfsNamespaceError>
    if let root {
      minted = root
    } else {
      switch serverRoot(volume: volume, mount: mount, rights: rights) {
      case nil: return CallResult(status: syscallStatus(FileCode.notFound, 1))
      case .some(nil): return CallResult(status: syscallStatus(FileCode.invalidArgument, 1))
      case .some(.some(let node)): minted = .success(node)
      }
    }
    switch minted {
    case .failure(let error): return CallResult(status: syscallStatus(FileCode.of(error), 1))
    case .success(let node):
      switch install(
        kind: TarwinKind.node, volume: node.volume, mount: node.mount, object: node.object,
        rights: node.rights)
      {
      case .success(let name): return CallResult(first: name)
      case .failure(let code): return CallResult(status: syscallStatus(code, 1))
      }
    }
  }
}

/// A value or the error code an operation fails with.
enum FileResult<Value> {
  case success(Value)
  case failure(UInt32)
}
