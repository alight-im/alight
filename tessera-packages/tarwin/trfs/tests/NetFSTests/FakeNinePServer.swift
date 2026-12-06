import TarwinNetFS

/// In-memory 9P2000 server byte transport used as an independent protocol
/// peer in tests. It parses real wire frames on `writeAll` and queues real
/// wire reply frames for `readAll`; nothing in the volume implementation is
/// stubbed or bypassed.
private enum FakeFailure: Error { case bad, badFid, notFound, exists, notEmpty, unsupported }

final class FakeNinePServerTransport: NinePByteTransport {
  final class Node {
    var path: UInt64
    var name: [UInt8]
    var directory: Bool
    var data: [UInt8] = []
    var children: [[UInt8]: Node] = [:]
    var order: [[UInt8]] = []
    weak var parent: Node?

    init(path: UInt64, name: [UInt8], directory: Bool, parent: Node? = nil) {
      self.path = path
      self.name = name
      self.directory = directory
      self.parent = parent
    }
  }

  private var output: [UInt8] = []
  private var fids: [UInt32: Node] = [:]
  private var openFids: Set<UInt32> = []
  private var nextPath: UInt64 = 2
  let rootNode = Node(path: 1, name: [], directory: true)
  var failTransport = false
  private(set) var framesSeen = 0

  func writeAll(_ bytes: [UInt8]) -> Bool {
    guard !failTransport else { return false }
    framesSeen += 1
    do {
      let (type, tag, payload) = try NinePWire.frameTypeTagPayload(bytes)
      let replyType: NinePMessageType
      let replyPayload: [UInt8]
      do {
        (replyType, replyPayload) = try serve(type, payload: payload)
      } catch let failure as FakeFailure {
        let message: [UInt8]
        switch failure {
        case .bad: message = Array("bad".utf8)
        case .badFid: message = Array("bad fid".utf8)
        case .notFound: message = Array("not found".utf8)
        case .exists: message = Array("file exists".utf8)
        case .notEmpty: message = Array("not empty".utf8)
        case .unsupported: message = Array("unsupported".utf8)
        }
        replyType = .rError
        replyPayload = try NinePWire.string(message)
      }
      output += try NinePWire.frame(replyType, tag: tag, payload: replyPayload)
      return true
    } catch {
      return false
    }
  }

  func readAll(_ count: Int) -> [UInt8]? {
    guard !failTransport, output.count >= count else { return nil }
    let result = Array(output.prefix(count))
    output.removeFirst(count)
    return result
  }

  private func u16(_ bytes: [UInt8], _ at: Int) -> UInt16 { NinePWire.readU16(bytes, at) }
  private func u32(_ bytes: [UInt8], _ at: Int) -> UInt32 { NinePWire.readU32(bytes, at) }
  private func u64(_ bytes: [UInt8], _ at: Int) -> UInt64 { NinePWire.readU64(bytes, at) }
  private func text(_ bytes: [UInt8], _ at: Int) throws -> ([UInt8], Int) {
    guard bytes.count - at >= 2 else { throw FakeFailure.bad }
    let count = Int(u16(bytes, at))
    guard bytes.count - at - 2 >= count else { throw FakeFailure.bad }
    return (Array(bytes[(at + 2)..<(at + 2 + count)]), at + 2 + count)
  }
  private func qid(_ node: Node) -> NinePQid {
    NinePQid(type: node.directory ? 0x80 : 0, version: 0, path: node.path)
  }
  private func stat(_ node: Node) throws -> [UInt8] {
    let mode: UInt32 = (node.directory ? NineP.dmDir | 0o755 : 0o644)
    return try NinePWire.stat(
      NinePStat(
        qid: qid(node), mode: mode, length: UInt64(node.directory ? 0 : node.data.count),
        name: node.name, uid: Array("u".utf8), gid: Array("g".utf8), muid: Array("u".utf8)))
  }

  private func serve(_ type: NinePMessageType, payload: [UInt8]) throws
    -> (NinePMessageType, [UInt8])
  {
    switch type {
    case .tVersion:
      guard payload.count >= 6 else { throw FakeFailure.bad }
      let size = min(Int(u32(payload, 0)), 64 * 1024)
      return (.rVersion, NinePWire.u32(UInt32(size)) + (try NinePWire.string(Array("9P2000".utf8))))
    case .tAttach:
      guard payload.count >= 8 else { throw FakeFailure.bad }
      fids[u32(payload, 0)] = rootNode
      return (.rAttach, NinePWire.qid(qid(rootNode)))
    case .tWalk:
      guard payload.count >= 10 else { throw FakeFailure.bad }
      let fid = u32(payload, 0), newfid = u32(payload, 4)
      guard var node = fids[fid], !openFids.contains(fid) else { throw FakeFailure.badFid }
      let count = Int(u16(payload, 8))
      var at = 10
      var qids: [NinePQid] = []
      for _ in 0..<count {
        let (name, next) = try text(payload, at)
        at = next
        guard let child = node.children[name] else { throw FakeFailure.notFound }
        node = child
        qids.append(qid(node))
      }
      fids[newfid] = node
      return (.rWalk, NinePWire.u16(UInt16(qids.count)) + qids.flatMap { NinePWire.qid($0) })
    case .tOpen:
      guard payload.count == 5, let node = fids[u32(payload, 0)], !openFids.contains(u32(payload, 0))
      else { throw FakeFailure.badFid }
      openFids.insert(u32(payload, 0))
      return (.rOpen, NinePWire.qid(qid(node)) + NinePWire.u32(8192))
    case .tCreate:
      guard payload.count >= 11 else { throw FakeFailure.bad }
      let fid = u32(payload, 0)
      guard let parent = fids[fid], parent.directory, !openFids.contains(fid) else {
        throw FakeFailure.badFid
      }
      let (name, afterName) = try text(payload, 4)
      guard payload.count == afterName + 5 else { throw FakeFailure.bad }
      guard parent.children[name] == nil else { throw FakeFailure.exists }
      let mode = u32(payload, afterName)
      let node = Node(
        path: nextPath, name: name, directory: mode & NineP.dmDir != 0, parent: parent)
      nextPath += 1
      parent.children[name] = node
      parent.order.append(name)
      fids[fid] = node
      openFids.insert(fid)
      return (.rCreate, NinePWire.qid(qid(node)) + NinePWire.u32(8192))
    case .tRead:
      guard payload.count == 16, let node = fids[u32(payload, 0)], openFids.contains(u32(payload, 0))
      else { throw FakeFailure.badFid }
      let offset = u64(payload, 4)
      let count = Int(u32(payload, 12))
      let bytes: [UInt8]
      if node.directory {
        bytes = directoryBytes(node, offset: offset, count: count)
      } else if offset <= UInt64(node.data.count) {
        bytes = Array(node.data.dropFirst(Int(offset)).prefix(count))
      } else {
        bytes = []
      }
      return (.rRead, NinePWire.u32(UInt32(bytes.count)) + bytes)
    case .tWrite:
      guard payload.count >= 16, let node = fids[u32(payload, 0)], openFids.contains(u32(payload, 0)),
        !node.directory
      else { throw FakeFailure.badFid }
      let offset64 = u64(payload, 4), count = Int(u32(payload, 12))
      guard payload.count == 16 + count, offset64 <= Int.max else { throw FakeFailure.bad }
      let offset = Int(offset64)
      if node.data.count < offset + count {
        node.data += [UInt8](repeating: 0, count: offset + count - node.data.count)
      }
      node.data.replaceSubrange(offset..<(offset + count), with: payload[16...])
      return (.rWrite, NinePWire.u32(UInt32(count)))
    case .tClunk:
      guard payload.count == 4 else { throw FakeFailure.bad }
      let fid = u32(payload, 0)
      fids.removeValue(forKey: fid)
      openFids.remove(fid)
      return (.rClunk, [])
    case .tRemove:
      guard payload.count == 4, let node = fids[u32(payload, 0)] else { throw FakeFailure.badFid }
      if !node.children.isEmpty { throw FakeFailure.notEmpty }
      if let parent = node.parent { parent.children.removeValue(forKey: node.name) }
      fids.removeValue(forKey: u32(payload, 0))
      return (.rRemove, [])
    case .tStat:
      guard payload.count == 4, let node = fids[u32(payload, 0)] else { throw FakeFailure.badFid }
      return (.rStat, NinePWire.u16(UInt16(try stat(node).count)) + (try stat(node)))
    case .tWstat:
      guard payload.count >= 6, let node = fids[u32(payload, 0)] else { throw FakeFailure.badFid }
      let (wire, _) = try NinePWire.statPayloadFrom(Array(payload[4...]))
      if wire.length != NineP.noTouch64 {
        guard !node.directory else { throw FakeFailure.bad }
        if wire.length > UInt64(node.data.count) {
          node.data += [UInt8](repeating: 0, count: Int(wire.length) - node.data.count)
        } else {
          node.data.removeSubrange(Int(wire.length)...)
        }
      }
      if !wire.name.isEmpty, let parent = node.parent {
        if let existing = parent.children[wire.name], existing !== node { throw FakeFailure.exists }
        parent.children.removeValue(forKey: node.name)
        if let index = parent.order.firstIndex(of: node.name) { parent.order[index] = wire.name }
        node.name = wire.name
        parent.children[wire.name] = node
      }
      return (.rWstat, [])
    default:
      throw FakeFailure.unsupported
    }
  }

  private func directoryBytes(_ node: Node, offset: UInt64, count: Int) -> [UInt8] {
    var result: [UInt8] = []
    var position: UInt64 = 0
    for name in node.order {
      guard let child = node.children[name], let bytes = try? stat(child) else { continue }
      let end = position + UInt64(bytes.count)
      if position >= offset && end - offset <= UInt64(count - result.count) {
        result += bytes
      }
      position = end
    }
    return result
  }
}
