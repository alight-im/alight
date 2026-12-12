import TRFS
import TRFSKernel
import TarwinDevice
import TarwinFsWire
import TarwinIPC
import XCTest

/// A file-system server that keeps its volume in memory and answers the
/// A.5 requests of a writable volume. It reaches the kernel's stages only
/// through shares the kernel granted and has not revoked.
final class MemoryServer {
  static let volume: UInt64 = 21
  static let epoch: UInt64 = 5

  /// One node. A reference, so that a write changes its bytes in place
  /// however large the file is.
  final class Node {
    var type: FsNodeType
    var name: [UInt8]
    var bytes: [UInt8]
    /// A sparse-file size the in-memory byte array cannot represent. Real
    /// servers can report one; nil means the exact array length.
    var reportedSize: UInt64? = nil
    var children: [[UInt8]: UInt64] = [:]
    init(type: FsNodeType, name: [UInt8], bytes: [UInt8] = []) {
      self.type = type
      self.name = name
      self.bytes = bytes
    }
  }
  var nodes: [UInt64: Node] = [1: Node(type: .directory, name: [])]
  var next: UInt64 = 2
  var requests: RingEndpoint
  var replies: RingEndpoint
  /// Every request the server was sent: what it could learn.
  var seen: [FsRecord] = []
  /// The outstanding long-poll subscription, and event batches a test has
  /// made happen outside the kernel's mediation. The server holds the poll
  /// until a batch is queued.
  var pendingWatch: FsRecord?
  var eventPayloads: [[UInt8]] = []
  var gone = false
  var readOnly = false
  var syncs = 0
  /// Test-only interference hook run when a write request reaches the server.
  /// It models another user thread changing caller memory while one kernel
  /// write is already in flight.
  var writeHook: ((FsRecord) -> Void)?
  /// Test-only backing damage: after this many successful read requests,
  /// the next read answers I/O failure rather than end-of-file.
  var readsBeforeFailure: Int? = nil

  init(requests: consuming RingEndpoint, replies: consuming RingEndpoint) {
    self.requests = requests
    self.replies = replies
  }

  @discardableResult func add(
    _ parent: UInt64, _ name: String, _ type: FsNodeType = .file, bytes: String = ""
  ) -> UInt64 {
    let id = next
    next += 1
    nodes[id] = Node(type: type, name: Array(name.utf8), bytes: Array(bytes.utf8))
    nodes[parent]!.children[Array(name.utf8)] = id
    return id
  }
  func node(_ path: String) -> UInt64? {
    var at: UInt64 = 1
    for part in path.split(separator: "/") {
      guard let found = nodes[at]?.children[Array(part.utf8)] else { return nil }
      at = found
    }
    return at
  }
  func text(_ path: String) -> String? {
    node(path).flatMap { nodes[$0] }.map { String(decoding: $0.bytes, as: UTF8.self) }
  }

  private func le(_ value: UInt64) -> [UInt8] {
    (0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }
  }
  private func entry(_ id: UInt64) -> [UInt8] {
    let node = nodes[id]!
    return FsEntry(
      id: id, size: node.reportedSize ?? UInt64(node.bytes.count), type: node.type,
      name: node.name.isEmpty ? Array("root".utf8) : node.name)!.bytes()
  }

  /// Answer one request. `input` is the request's input bytes.
  func handle(_ r: FsRecord, input: [UInt8]) -> (FsStatus, [UInt8], UInt32?) {
    guard let node = nodes[r.node] else { return (.notFound, [], nil) }
    let changes: [TarwinFsWire.FsOp] = [.write, .create, .remove, .rename, .setAttributes]
    if readOnly, changes.contains(r.op) { return (.readOnly, [], nil) }
    switch r.op {
    case .lookup:
      guard node.type == .directory else { return (.notDirectory, [], nil) }
      guard let child = node.children[input] else { return (.notFound, [], nil) }
      return (.ok, le(child), nil)
    case .getAttributes: return (.ok, entry(r.node), nil)
    case .readLink:
      guard node.type == .symlink else { return (.invalid, [], nil) }
      return (.ok, node.bytes, nil)
    case .readDirectory:
      guard node.type == .directory else { return (.notDirectory, [], nil) }
      let names = node.children.keys.sorted { $0.lexicographicallyPrecedes($1) }
      guard r.offset < UInt64(names.count) else { return (.ok, [], nil) }
      return (.ok, entry(node.children[names[Int(r.offset)]]!), nil)
    case .read:
      guard node.type == .file else { return (.invalid, [], nil) }
      if let remaining = readsBeforeFailure {
        guard remaining != 0 else { return (.io, [], nil) }
        readsBeforeFailure = remaining - 1
      }
      guard r.offset < UInt64(node.bytes.count) else { return (.ok, [], nil) }
      let end = min(node.bytes.count, Int(r.offset) + Int(r.outputBytes))
      return (.ok, Array(node.bytes[Int(r.offset)..<end]), nil)
    case .write:
      writeHook?(r)
      guard node.type == .file else { return (.invalid, [], nil) }
      let at = r.offset == .max ? node.bytes.count : Int(r.offset)
      if node.bytes.count < at + input.count {
        node.bytes += [UInt8](repeating: 0, count: at + input.count - node.bytes.count)
      }
      node.bytes.replaceSubrange(at..<at + input.count, with: input)
      return (.ok, [], UInt32(input.count))
    case .create:
      guard node.type == .directory else { return (.notDirectory, [], nil) }
      guard node.children[input] == nil else { return (.exists, [], nil) }
      let id = next
      next += 1
      nodes[id] = Node(type: r.offset == 2 ? .directory : .file, name: input)
      nodes[r.node]!.children[input] = id
      return (.ok, le(id), nil)
    case .remove:
      guard let child = node.children[input] else { return (.notFound, [], nil) }
      guard nodes[child]!.children.isEmpty else { return (.notEmpty, [], nil) }
      nodes[r.node]!.children[input] = nil
      nodes[child] = nil
      return (.ok, [], nil)
    case .rename:
      guard let split = input.firstIndex(of: 0), nodes[r.other]?.type == .directory,
        let mode = FsRenameMode(rawValue: r.offset)
      else {
        return (.invalid, [], nil)
      }
      let old = Array(input[..<split]), new = Array(input[(split + 1)...])
      guard let child = node.children[old] else { return (.notFound, [], nil) }
      let displaced = nodes[r.other]!.children[new]
      if mode == .noReplace, displaced != nil { return (.exists, [], nil) }
      if mode == .exchange {
        guard let other = displaced else { return (.notFound, [], nil) }
        guard nodes[child]!.type != .directory, nodes[other]!.type != .directory else {
          return (.unsupported, [], nil)
        }
        nodes[r.node]!.children[old] = other
        nodes[other]!.name = old
        nodes[r.other]!.children[new] = child
        nodes[child]!.name = new
        return (.ok, [], nil)
      }
      if let displaced {
        guard nodes[displaced]!.type != .directory, nodes[child]!.type != .directory else {
          return (.unsupported, [], nil)
        }
        nodes[displaced] = nil
      }
      nodes[r.node]!.children[old] = nil
      nodes[r.other]!.children[new] = child
      nodes[child]!.name = new
      return (.ok, [], nil)
    case .setAttributes:
      guard node.type == .file else { return (.invalid, [], nil) }
      var bytes = node.bytes
      if UInt64(bytes.count) > r.offset {
        bytes.removeLast(bytes.count - Int(r.offset))
      } else {
        bytes += [UInt8](repeating: 0, count: Int(r.offset) - bytes.count)
      }
      nodes[r.node]!.bytes = bytes
      return (.ok, [], nil)
    case .allocate:
      // The exact observable semantics on bytes in memory: a hole or a
      // zeroed range is zeros, preallocation changes nothing.
      guard node.type == .file, input.count == 12 else { return (.invalid, [], nil) }
      var length: UInt64 = 0
      for index in 0..<8 { length |= UInt64(input[index]) << (UInt64(index) * 8) }
      var options: UInt32 = 0
      for index in 0..<4 { options |= UInt32(input[8 + index]) << (UInt32(index) * 8) }
      guard length != 0, options & ~3 == 0, options & 3 != 3 else { return (.invalid, [], nil) }
      if options != 0 {
        let start = min(Int(r.offset), node.bytes.count)
        let end = min(node.bytes.count, start + Int(min(length, UInt64(Int.max))))
        for index in start..<end { node.bytes[index] = 0 }
      }
      return (.ok, [], nil)
    case .clone:
      // Destination in `node`, source in `other`: the exact bytes, shared
      // or not being invisible inside memory.
      guard node.type == .file, let source = nodes[r.other], source.type == .file,
        r.input == 0, r.output == 0
      else { return (.invalid, [], nil) }
      node.bytes = source.bytes
      return (.ok, [], nil)
    case .flush, .sync:
      syncs += 1
      return (.ok, [], nil)
    default: return (.unsupported, [], nil)
    }
  }
}

/// The kernel's reach to the server: the server runs when the kernel
/// waits for it.
struct MemoryServerLink: FsServerLink {
  final class State {
    var granted: [UInt64: FsShare] = [:]
    var refused = 0
    var events: [FsEvent] = []
    var waits = 0
    /// The kernel delivery point the composition wired for server-originated
    /// watch facts. The link copies the borrowed wire name before calling it.
    var watchEvent: ((UInt16, UInt64, UInt64, UInt16, [UInt8]) -> Void)?
    var watchOverflow: (() -> Void)?
  }
  let server: MemoryServer
  let input: UnsafeMutableRawBufferPointer, output: UnsafeMutableRawBufferPointer
  let watch: UnsafeMutableRawBufferPointer
  let state = State()

  func grant(_ share: FsShare) -> Bool {
    guard !server.gone else { return false }
    state.granted[share.id] = share
    return true
  }
  func revoke(input: UInt64, output: UInt64) -> Bool {
    state.granted[input] = nil
    state.granted[output] = nil
    return true
  }
  func notify() {}

  private func write(_ bytes: [UInt8], for request: FsRecord) -> Bool {
    guard let share = state.granted[request.output], share.writable,
      bytes.count <= Int(share.length)
    else { return false }
    // The harness's fixed backings: 41 is the operation output stage, 42 the
    // dedicated watch stage. Input shares are never written.
    let target = share.backing == 42 ? watch : output
    guard share.backing == 41 || share.backing == 42 else { return false }
    for (index, byte) in bytes.enumerated() { target[index] = byte }
    return true
  }

  private func reply(_ request: FsRecord, status: FsStatus, bytes: Int, count: UInt32?) -> Bool {
    let reply = FsReply(
      epoch: MemoryServer.epoch, id: request.id, status: status,
      produced: status == .ok ? count ?? UInt32(bytes) : 0)!
    guard case .transferred = server.replies.push(reply.record()) else { return false }
    return true
  }

  func wait() -> Bool {
    state.waits += 1
    guard !server.gone else { return false }
    if let pending = server.pendingWatch, !server.eventPayloads.isEmpty {
      let bytes = server.eventPayloads.removeFirst()
      guard write(bytes, for: pending), reply(pending, status: .ok, bytes: bytes.count, count: nil)
      else { return false }
      server.pendingWatch = nil
      return true
    }
    var wire = RingRecord()
    guard case .transferred = server.requests.pop(into: &wire), let r = FsRecord(record: wire)
    else { return true }
    server.seen.append(r)
    if r.op == .watch {
      server.pendingWatch = r
      return true
    }
    var sent: [UInt8] = []
    if r.input != 0 {
      guard let share = state.granted[r.input], !share.writable, share.length == r.inputBytes
      else {
        state.refused += 1
        return false
      }
      sent = Array(UnsafeRawBufferPointer(rebasing: input[0..<Int(r.inputBytes)]))
    }
    var (status, bytes, count) = server.handle(r, input: sent)
    if !bytes.isEmpty, !write(bytes, for: r) {
      state.refused += 1
      status = .invalid
      bytes = []
    }
    return reply(r, status: status, bytes: bytes.count, count: count)
  }
  func observe(_ event: FsEvent) { state.events.append(event) }
  func watchEvent(
    mask: UInt16, object: UInt64, node: UInt64, cookie: UInt16,
    name: UnsafeBufferPointer<UInt8>
  ) {
    state.watchEvent?(mask, object, node, cookie, Array(name))
  }
  func watchOverflow() { state.watchOverflow?() }
}

extension CallHost {
  /// Mount a file-system server's volume beside the TRFS volume.
  @discardableResult func serve(
    stage: Int = 8192, bounce: Int = 8192, fileSizeLimit: UInt64 = 1 << 30
  ) -> MemoryServer {
    func bytes(_ count: Int, _ alignment: Int = 8) -> UnsafeMutableRawBufferPointer {
      let made = UnsafeMutableRawBufferPointer.allocate(byteCount: count, alignment: alignment)
      made.initializeMemory(as: UInt8.self, repeating: 0)
      keep(made.baseAddress!)
      return made
    }
    let ring = IoRingMapping(initializing: bytes(12288, 4096), count: 64, stride: 64)!
    let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 80)
    slots.initialize(repeating: FsPendingSlot())
    keep(UnsafeMutableRawPointer(slots.baseAddress!))
    let session = FsRingSession(
      volume: MemoryServer.volume, epoch: MemoryServer.epoch, slots: slots,
      requests: ring.endpoint(completion: false, producer: true)!,
      replies: ring.endpoint(completion: true, producer: false)!)!
    let server = MemoryServer(
      requests: ring.endpoint(completion: false, producer: false)!,
      replies: ring.endpoint(completion: true, producer: true)!)
    let input = bytes(stage), output = bytes(stage), watch = bytes(1024)
    let base = MemoryServerLink(server: server, input: input, output: output, watch: watch)
    // The production routing of the change subscription: server-originated
    // events and overflows reach the file space and the file-memory table
    // through the adapter a composition uses, not test-only closures.
    let link = ServerWatchLink(
      base: base, volume: MemoryServer.volume, mount: MemoryServer.epoch,
      machine: Machine(host: self), space: UnsafePointer(objects.space),
      files: UnsafePointer(objects.files), memory: UnsafePointer(memory))
    let volume = ServerVolume(
      session: session, root: 1, link: link,
      input: FsStage(id: 1, backing: 40, offset: 0, bytes: input)!,
      output: FsStage(id: 2, backing: 41, offset: 0, bytes: output)!,
      walk: TrfsWalkStorage(bytes: bytes(TrfsWalkStorage.byteCount))!,
      watch: FsStage(id: 3, backing: 42, offset: 0, bytes: watch)!)!
    served = KernelServerMount(
      volume: volume, fileSizeLimit: fileSizeLimit,
      scratch: bytes(KernelServerMount<ServerWatchLink>.scratchBytes(bounce: bounce)))!
    base.state.events = []
    links = base.state
    serverLink = base
    return server
  }
}

extension Caller {
  /// The root Node of the server's mount, as the Namespace service gets it.
  mutating func serverRoot(rights: UInt64 = KernelFileSpace.nodeMaximumRights) -> UInt64 {
    namespace.context.mintRoot(
      resource: resource, volume: MemoryServer.volume, mount: MemoryServer.epoch, rights: rights
    ).first
  }
}
