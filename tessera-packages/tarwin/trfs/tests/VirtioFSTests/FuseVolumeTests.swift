import XCTest
@testable import TarwinVirtioFS
import TarwinReadOnlyFS
import TarwinFsWire

private func u32(_ value: UInt32) -> [UInt8] { FuseWire.u32(value) }
private func u64(_ value: UInt64) -> [UInt8] { FuseWire.u64(value) }

/// An independent in-memory FUSE endpoint. It implements the Linux FUSE
/// 7.34 input/output shapes strictly at the frame boundary rather than the
/// volume's API, so layout drift, extra bytes and missing wire fields are
/// failures in the test double instead of being tolerated accidentally.
private final class MemoryFuseTransport: FuseMessageTransport {
  enum Kind { case file, directory, symlink, fifo }
  struct Object {
    var kind: Kind
    var data: [UInt8] = []
    var children: [[UInt8]: UInt64] = [:]
    var linkTarget: [UInt8] = []
    var xattrs: [[UInt8]: [UInt8]] = [:]
  }
  var objects: [UInt64: Object] = [1: Object(kind: .directory)]
  var handles: [UInt64: (node: UInt64, directory: Bool, append: Bool, flags: UInt32)] = [:]
  var nextNode: UInt64 = 2
  var nextHandle: UInt64 = 1
  var allocations: [(mode: UInt32, offset: UInt64, length: UInt64)] = []
  var openFlags: [UInt32] = []
  var directoryScans = 0
  var corruptNextReply = false
  var loseNextReply = false
  var beforeAppendWrite: (() -> Void)?
  var shortAppendWrites = 0
  var lookupReferences: [UInt64: UInt64] = [:]
  var forgetOperations = 0
  var destroys = 0
  var syncs = 0
  var writeCounts: [Int] = []
  var offerDax = false
  var usesMaximumPages = true
  var zeroMaximumPages = false
  var events: [String] = []
  var daxSetups: [(node: UInt64, fileOffset: UInt64, length: UInt64, flags: UInt64, windowOffset: UInt64)] = []
  var daxRemovals: [(node: UInt64, start: UInt64, length: UInt64)] = []
  var initOffers: [UInt32] = []
  var remoteErrors: [UInt32: UInt32] = [:]
  var invalidated = false

  init(offerDax: Bool = false) { self.offerDax = offerDax }

  private func appendAttr(kind: Kind, size: UInt64, inode: UInt64, links: UInt32 = 1, to out: inout [UInt8]) {
    for value in [inode, size, (size + 511) / 512, UInt64(0), UInt64(0), UInt64(0)] {
      out += u64(value)
    }
    for _ in 0..<3 { out += u32(0) }
    let mode: UInt32 = kind == .directory ? 0o040777 : kind == .symlink ? 0o120777 : kind == .fifo ? 0o010644 : 0o100666
    out += u32(mode) + u32(links) + u32(0) + u32(0) + u32(0) + u32(512) + u32(0)
  }

  private func attr(_ object: Object, inode: UInt64) -> [UInt8] {
    var out = u64(1) + u32(0) + u32(0)
    appendAttr(
      kind: object.kind,
      size: UInt64(object.kind == .symlink ? object.linkTarget.count : object.data.count),
      inode: inode, links: UInt32(max(1, linkCount(of: inode))), to: &out)
    return out
  }

  private func entry(_ node: UInt64, _ object: Object) -> [UInt8] {
    var out = u64(node) + u64(0) + u64(1) + u64(1) + u32(0) + u32(0)
    appendAttr(
      kind: object.kind,
      size: UInt64(object.kind == .symlink ? object.linkTarget.count : object.data.count),
      inode: node, links: UInt32(max(1, linkCount(of: node))), to: &out)
    return out
  }

  private func linkCount(of node: UInt64) -> Int {
    var count = 0
    for object in objects.values {
      for child in object.children.values where child == node { count += 1 }
    }
    return count
  }

  private func initReply() -> [UInt8] {
    var flags = usesMaximumPages ? FuseWire.maximumPagesFlag : 0
    if offerDax { flags |= FuseWire.mapAlignmentFlag }
    var out = u32(7) + u32(34) + u32(0) + u32(flags)
    out += [64, 0, 48, 0]
    out += u32(128 * 1024) + u32(1)
    out += [zeroMaximumPages ? 0 : 8, 0, 0, 0]
    if offerDax { out[30] = 12 }
    out += [UInt8](repeating: 0, count: 32)
    return out
  }

  private func terminalString(_ payload: [UInt8], from start: Int) -> [UInt8]? {
    guard start < payload.count, let end = payload[start...].firstIndex(of: 0), end == payload.count - 1
    else { return nil }
    return Array(payload[start..<end])
  }

  private func strings(_ payload: [UInt8], from start: Int) -> ([UInt8], [UInt8])? {
    guard start < payload.count, let firstEnd = payload[start...].firstIndex(of: 0) else { return nil }
    let secondStart = firstEnd + 1
    guard secondStart < payload.count, let secondEnd = payload[secondStart...].firstIndex(of: 0),
      secondEnd == payload.count - 1
    else { return nil }
    return (Array(payload[start..<firstEnd]), Array(payload[secondStart..<secondEnd]))
  }

  private func child(_ parent: UInt64, name: [UInt8]) -> UInt64? {
    objects[parent]?.children[name]
  }

  private func setChild(_ parent: UInt64, name: [UInt8], to node: UInt64?) {
    if let node { objects[parent]?.children[name] = node } else { objects[parent]?.children.removeValue(forKey: name) }
  }

  func invalidate() { invalidated = true }

  func exchange(_ frame: [UInt8], highPriority: Bool, replyCapacity: Int) -> [UInt8]? {
    guard !invalidated else { return nil }
    guard frame.count >= 40 else { return [] }
    let length = Int(FuseWire.readU32(frame, 0))
    guard length == frame.count else { return nil }
    let opcode = FuseWire.readU32(frame, 4)
    let unique = FuseWire.readU64(frame, 8)
    let node = FuseWire.readU64(frame, 16)
    let payload = Array(frame[40...])
    if highPriority {
      guard replyCapacity == 0 else { return nil }
      switch opcode {
      case 2:
        guard payload.count == 8 else { return nil }
        let count = FuseWire.readU64(payload, 0)
        guard count != 0, let current = lookupReferences[node], current >= count else { return nil }
        if current == count { lookupReferences.removeValue(forKey: node) } else { lookupReferences[node] = current - count }
        forgetOperations += 1
        return []
      case 42:
        guard payload.count >= 8 else { return nil }
        let entries = Int(FuseWire.readU32(payload, 0))
        guard entries != 0, FuseWire.readU32(payload, 4) == 0, payload.count == 8 + entries * 16
        else { return nil }
        for index in 0..<entries {
          let forgottenNode = FuseWire.readU64(payload, 8 + index * 16)
          let count = FuseWire.readU64(payload, 16 + index * 16)
          guard count != 0, let current = lookupReferences[forgottenNode], current >= count else { return nil }
          if current == count { lookupReferences.removeValue(forKey: forgottenNode) } else { lookupReferences[forgottenNode] = current - count }
        }
        forgetOperations += entries
        return []
      case 36:
        guard payload.count == 8 else { return nil }
        return []
      default:
        return nil
      }
    }
    var error: UInt32 = 0
    var answer: [UInt8] = []
    func fail(_ errno: UInt32) { error = errno }
    func adopt(_ kind: Kind, parent: UInt64, name: [UInt8]) -> UInt64 {
      let new = nextNode
      nextNode += 1
      objects[new] = Object(kind: kind)
      setChild(parent, name: name, to: new)
      return new
    }

    switch opcode {
    case 26:
      guard payload.count == 16 else { fail(22); break }
      initOffers.append(FuseWire.readU32(payload, 12))
      answer = initReply()
    case 3:
      guard payload.count == 16, let object = objects[node] else { fail(2); break }
      answer = attr(object, inode: node)
    case 4:
      guard payload.count == 88, let object = objects[node], FuseWire.readU32(payload, 0) == 8
      else { fail(22); break }
      let size = FuseWire.readU64(payload, 16)
      guard object.kind == .file, size <= 1 << 20 else { fail(22); break }
      var changed = object
      let count = Int(size)
      if changed.data.count < count {
        changed.data += [UInt8](repeating: 0, count: count - changed.data.count)
      } else {
        changed.data.removeSubrange(count...)
      }
      objects[node] = changed
      answer = attr(changed, inode: node)
    case 1:
      guard let name = terminalString(payload, from: 0), let found = child(node, name: name),
        let object = objects[found]
      else { fail(2); break }
      lookupReferences[found, default: 0] += 1
      answer = entry(found, object)
    case 6:
      guard let (name, target) = strings(payload, from: 0), objects[node]?.kind == .directory,
        child(node, name: name) == nil, !target.isEmpty
      else { fail(17); break }
      let made = adopt(.symlink, parent: node, name: name)
      objects[made]?.linkTarget = target
      lookupReferences[made, default: 0] += 1
      answer = entry(made, objects[made]!)
    case 5:
      guard payload.isEmpty, let object = objects[node], object.kind == .symlink else { fail(22); break }
      answer = object.linkTarget
    case 9:
      guard payload.count > 8, let name = terminalString(payload, from: 8),
        objects[node]?.kind == .directory, child(node, name: name) == nil
      else { fail(17); break }
      let made = adopt(.directory, parent: node, name: name)
      lookupReferences[made, default: 0] += 1
      answer = entry(made, objects[made]!)
    case 35:
      guard payload.count > 16, let name = terminalString(payload, from: 16),
        objects[node]?.kind == .directory, child(node, name: name) == nil
      else { fail(17); break }
      let made = adopt(.file, parent: node, name: name)
      lookupReferences[made, default: 0] += 1
      let handle = nextHandle
      nextHandle += 1
      handles[handle] = (made, false, false, 0)
      answer = entry(made, objects[made]!) + u64(handle) + u64(0)
    case 14, 27:
      guard payload.count == 8, let object = objects[node], (opcode == 27) == (object.kind == .directory)
      else { fail(objects[node] == nil ? 2 : 22); break }
      let flags = FuseWire.readU32(payload, 0)
      let handle = nextHandle
      nextHandle += 1
      handles[handle] = (node, opcode == 27, flags & 0o2000 != 0, flags)
      openFlags.append(flags)
      events.append("open:\(node):\(handle):\(flags)")
      answer = u64(handle) + u64(0)
    case 18, 29:
      let released = FuseWire.readU64(payload, 0)
      guard payload.count == 24, handles.removeValue(forKey: released) != nil
      else { fail(9); break }
      events.append("release:\(released)")
      answer = []
    case 15:
      guard payload.count == 40, let held = handles[FuseWire.readU64(payload, 0)], !held.directory,
        held.node == node, let object = objects[held.node]
      else { fail(9); break }
      let offset = FuseWire.readU64(payload, 8)
      let count = Int(FuseWire.readU32(payload, 16))
      guard offset <= UInt64(object.data.count) else { answer = []; break }
      let start = Int(offset)
      answer = Array(object.data[start..<min(object.data.count, start + count)])
    case 16:
      guard payload.count >= 40, let held = handles[FuseWire.readU64(payload, 0)], !held.directory,
        held.node == node
      else { fail(9); break }
      let offset = FuseWire.readU64(payload, 8)
      let count = Int(FuseWire.readU32(payload, 16))
      writeCounts.append(count)
      guard payload.count == 40 + count else { fail(22); break }
      if held.append { beforeAppendWrite?() }
      if objects[held.node] != nil {
        let start = held.append ? objects[held.node]!.data.count : Int(offset)
        if !held.append {
          if UInt64(objects[held.node]!.data.count) < offset {
            objects[held.node]!.data += [UInt8](repeating: 0, count: Int(offset) - objects[held.node]!.data.count)
          }
        }
        var acceptedCount = count
        if held.append, shortAppendWrites != 0 {
          shortAppendWrites -= 1
          acceptedCount = max(0, count - 1)
        }
        let bytes = Array(payload[40..<(40 + acceptedCount)])
        if objects[held.node]!.data.count < start + bytes.count {
          objects[held.node]!.data += [UInt8](repeating: 0, count: start + bytes.count - objects[held.node]!.data.count)
        }
        objects[held.node]!.data.replaceSubrange(start..<(start + bytes.count), with: bytes)
        answer = u32(UInt32(acceptedCount)) + u32(0)
      } else {
        answer = u32(UInt32(count)) + u32(0)
      }
    case 28:
      guard payload.count == 40, let held = handles[FuseWire.readU64(payload, 0)], held.directory,
        let object = objects[held.node]
      else { fail(9); break }
      directoryScans += 1
      var names = object.children.keys.sorted { $0.lexicographicallyPrecedes($1) }
      if FuseWire.readU64(payload, 8) != 0 { names.removeAll() }
      var next: UInt64 = 1
      for name in names {
        guard let childNode = object.children[name], let childObject = objects[childNode] else { continue }
        let bytes = name
        let padded = (24 + bytes.count + 7) & ~7
        answer += u64(childNode) + u64(next) + u32(UInt32(bytes.count))
        answer += u32(childObject.kind == .directory ? 4 : childObject.kind == .symlink ? 10 : childObject.kind == .fifo ? 1 : 8)
        answer += bytes + [UInt8](repeating: 0, count: padded - 24 - bytes.count)
        next += 1
      }
    case 10, 11:
      guard let name = terminalString(payload, from: 0), let found = child(node, name: name),
        let object = objects[found], (opcode == 11) == (object.kind == .directory)
      else { fail(2); break }
      setChild(node, name: name, to: nil)
      answer = []
    case 13:
      guard payload.count > 8, let source = objects[FuseWire.readU64(payload, 0)],
        source.kind == .file, let name = terminalString(payload, from: 8),
        objects[node]?.kind == .directory, child(node, name: name) == nil
      else { fail(22); break }
      let sourceNode = FuseWire.readU64(payload, 0)
      setChild(node, name: name, to: sourceNode)
      lookupReferences[sourceNode, default: 0] += 1
      answer = entry(sourceNode, source)
    case 45:
      if let errno = remoteErrors[opcode] { fail(errno); break }
      guard payload.count > 16, let (oldName, newName) = strings(payload, from: 16)
      else { fail(22); break }
      let destination = FuseWire.readU64(payload, 0)
      guard let found = child(node, name: oldName), objects[destination]?.kind == .directory
      else { fail(2); break }
      let flags = FuseWire.readU32(payload, 8)
      guard flags <= 2 else { fail(22); break }
      let displaced = child(destination, name: newName)
      if flags == 1, displaced != nil { fail(17); break }
      if flags != 1, let displaced, displaced == found {
        // POSIX rename of two hard links to one object is a successful
        // no-op, including the exchange spelling of that identity case.
        answer = []
        break
      }
      if flags == 2 {
        guard let displaced else { fail(2); break }
        setChild(node, name: oldName, to: displaced)
        setChild(destination, name: newName, to: found)
      } else {
        setChild(node, name: oldName, to: nil)
        setChild(destination, name: newName, to: found)
      }
      answer = []
    case 17:
      guard payload.isEmpty else { fail(22); break }
      answer = u64(1000) + u64(500) + u64(400) + u64(100) + u64(50) + u32(512) + u32(255) + u32(512) + [UInt8](repeating: 0, count: 28)
    case 20, 30:
      guard payload.count == 16, handles[FuseWire.readU64(payload, 0)] != nil else { fail(9); break }
      answer = []
    case 21:
      guard payload.count > 8, let object = objects[node] else { fail(22); break }
      let valueLength = Int(FuseWire.readU32(payload, 0))
      guard FuseWire.readU32(payload, 4) == 0,
        let end = payload[8...].firstIndex(of: 0),
        end + 1 + valueLength == payload.count
      else { fail(22); break }
      let key = Array(payload[8..<end])
      var changed = object
      changed.xattrs[key] = Array(payload[(end + 1)...])
      objects[node] = changed
      answer = []
    case 22:
      guard payload.count > 8, let end = payload[8...].firstIndex(of: 0), end == payload.count - 1,
        let object = objects[node]
      else { fail(22); break }
      let key = Array(payload[8..<end])
      guard let value = object.xattrs[key] else { fail(61); break }
      let capacity = Int(FuseWire.readU32(payload, 0))
      if capacity == 0 {
        answer = u32(UInt32(value.count)) + u32(0)
      } else if capacity < value.count {
        fail(34)
      } else {
        answer = value
      }
    case 23:
      guard payload.count == 8, let object = objects[node] else { fail(22); break }
      var packed: [UInt8] = []
      for key in object.xattrs.keys.sorted(by: { $1.lexicographicallyPrecedes($0) }) { packed += key + [0] }
      let capacity = Int(FuseWire.readU32(payload, 0))
      if capacity == 0 {
        answer = u32(UInt32(packed.count)) + u32(0)
      } else if capacity < packed.count {
        fail(34)
      } else {
        answer = packed
      }
    case 24:
      guard let name = terminalString(payload, from: 0), var object = objects[node]
      else { fail(22); break }
      let key = name
      guard object.xattrs.removeValue(forKey: key) != nil else { fail(61); break }
      objects[node] = object
      answer = []
    case 43:
      guard payload.count == 32, handles[FuseWire.readU64(payload, 0)] != nil
      else { fail(22); break }
      allocations.append((FuseWire.readU32(payload, 24), FuseWire.readU64(payload, 8), FuseWire.readU64(payload, 16)))
      answer = []
    case 48:
      if let errno = remoteErrors[opcode] { fail(errno); break }
      guard payload.count == 40, let held = handles[FuseWire.readU64(payload, 0)],
        !held.directory, held.node == node
      else { fail(9); break }
      let fileOffset = FuseWire.readU64(payload, 8)
      let mapLength = FuseWire.readU64(payload, 16)
      let mapFlags = FuseWire.readU64(payload, 24)
      let windowOffset = FuseWire.readU64(payload, 32)
      guard mapLength != 0, fileOffset <= UInt64.max - mapLength,
        let object = objects[node], object.kind == .file,
        UInt64(object.data.count) >= fileOffset + mapLength
      else { fail(22); break }
      daxSetups.append((node, fileOffset, mapLength, mapFlags, windowOffset))
      events.append("setup:\(node):\(windowOffset)")
      answer = []
    case 49:
      guard payload.count >= 4 else { fail(22); break }
      let count = Int(FuseWire.readU32(payload, 0))
      guard count != 0, payload.count == 4 + count * 16 else { fail(22); break }
      for index in 0..<count {
        let start = FuseWire.readU64(payload, 4 + index * 16)
        let mapLength = FuseWire.readU64(payload, 12 + index * 16)
        daxRemovals.append((node, start, mapLength))
        events.append("removemap:\(node):\(start)")
      }
      answer = []
    case 50:
      guard payload.count == 8 else { fail(22); break }
      syncs += 1
      answer = []
    case 38:
      guard payload.isEmpty else { fail(22); break }
      destroys += 1
      events.append("destroy")
      lookupReferences.removeAll(keepingCapacity: true)
      handles.removeAll(keepingCapacity: true)
      answer = []
    default:
      error = 38
    }

    if loseNextReply { loseNextReply = false; return nil }
    var reply = u32(error == 0 ? UInt32(16 + answer.count) : 16)
    reply += u32(error == 0 ? 0 : UInt32(0) - error) + u64(unique) + answer
    if corruptNextReply { corruptNextReply = false; reply.removeLast() }
    return reply
  }
}

/// Captures exact client frames while answering one valid INIT. The frame
/// boundary test below does not tune a constant: FUSE's 40-byte input header
/// is the wire contract every server parses before opcode payload bytes.
private final class FuseFrameCaptureTransport: FuseMessageTransport {
  var frames: [[UInt8]] = []
  var invalidated = false

  func invalidate() { invalidated = true }

  func exchange(_ frame: [UInt8], highPriority: Bool, replyCapacity: Int) -> [UInt8]? {
    guard !invalidated, !highPriority else { return nil }
    frames.append(frame)
    guard frame.count == 56, FuseWire.readU32(frame, 4) == FuseWire.initialize else { return nil }
    let unique = FuseWire.readU64(frame, 8)
    var answer = u32(7) + u32(34) + u32(0) + u32(0)
    answer += [64, 0, 48, 0]
    answer += u32(128 * 1024) + u32(1)
    answer += [8, 0, 0, 0]
    answer += [UInt8](repeating: 0, count: 32)
    return u32(UInt32(16 + answer.count)) + u32(0) + u64(unique) + answer
  }
}


private final class ScriptedNotifications: FuseNotificationPolling {
  var events: [FuseNotification] = []
  var failed = false
  func pollNotifications() -> [FuseNotification]? {
    guard !failed else { return nil }
    defer { events.removeAll() }
    return events
  }
}

private struct HandlerShares: ReadOnlyShares {
  var inputBytes: [UInt8]
  mutating func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? {
    Int(length) == inputBytes.count ? inputBytes : nil
  }
  mutating func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool { true }
}

final class FuseVolumeTests: XCTestCase {
  private func makeVolume() throws -> (MemoryFuseTransport, FuseVolume) {
    let transport = MemoryFuseTransport()
    return (transport, try FuseVolume(client: FuseClient(transport: transport)))
  }

  /// Plant a server object that the volume has never looked up. Mutation
  /// requests carry parent and exact name, so tests must not accidentally
  /// require a prior lookup merely to make the object exist.
  private func plant(
    in transport: MemoryFuseTransport, parent: UInt64 = 1, name: [UInt8],
    kind: MemoryFuseTransport.Kind, data: [UInt8] = []
  ) -> UInt64 {
    let node = transport.nextNode
    transport.nextNode += 1
    var object = MemoryFuseTransport.Object(kind: kind)
    object.data = data
    transport.objects[node] = object
    transport.objects[parent]?.children[name] = node
    return node
  }

  func testInitFrameUsesTheFullFuseInputHeaderBeforePayloadBytes() throws {
    let transport = FuseFrameCaptureTransport()
    _ = try FuseVolume(client: FuseClient(transport: transport))
    guard let frame = transport.frames.first else { return XCTFail("INIT frame missing") }
    XCTAssertEqual(FuseWire.readU32(frame, 0), UInt32(frame.count))
    XCTAssertEqual(FuseWire.readU32(frame, 4), FuseWire.initialize)
    XCTAssertEqual(FuseWire.readU64(frame, 16), 1)
    XCTAssertEqual(FuseWire.readU32(frame, 40), 7)
    XCTAssertEqual(FuseWire.readU32(frame, 44), 34)
    XCTAssertEqual(frame.count, 56)
  }

  func testCreateWriteReadLookupAndScanAcrossFuseWire() throws {
    let (_, volume) = try makeVolume()
    let directory = try volume.create(parent: 1, name: [100, 105, 114], directory: true)
    let file = try volume.create(parent: directory, name: [102], directory: false)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: [1, 2, 3]), 3)
    XCTAssertEqual(try volume.write(file, offset: UInt64.max, bytes: [4]), 1)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 16), [1, 2, 3, 4])
    XCTAssertEqual(try volume.lookup(parent: directory, name: [102]), file)
    XCTAssertNotNil(try volume.entry(parent: directory, index: 0))
    XCTAssertNil(try volume.entry(parent: directory, index: 1))
  }

  func testSpecialHostObjectsAreNeverPublishedAsFiles() throws {
    let (transport, volume) = try makeVolume()
    let fifo = plant(in: transport, name: [115], kind: .fifo)
    let file = try volume.create(parent: 1, name: [102], directory: false)

    XCTAssertThrowsError(try volume.lookup(parent: 1, name: [115])) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .denied)
    }
    XCTAssertNil(transport.lookupReferences[fifo])
    let first = try XCTUnwrap(volume.entry(parent: 1, index: 0))
    XCTAssertEqual(first.id, file)
    XCTAssertEqual(first.name, [102])
    XCTAssertNil(try volume.entry(parent: 1, index: 1))

    // Plain rename and removal name the directory entry, so even a
    // host-only object that cannot become an A.5 capability can be moved or
    // unlinked without being published as a regular file or retaining a
    // server reference forever. Exchange remains forbidden because that mode
    // swaps object identities rather than merely moving one exact name.
    try volume.rename(parent: 1, name: [115], to: 1, newName: [114], mode: .replace)
    XCTAssertNil(transport.objects[1]?.children[[115]])
    XCTAssertEqual(transport.objects[1]?.children[[114]], fifo)
    _ = try volume.create(parent: 1, name: [111], directory: false)
    XCTAssertThrowsError(try volume.rename(parent: 1, name: [114], to: 1, newName: [111], mode: .exchange)) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .unsupported)
    }
    try volume.remove(parent: 1, name: [114])
    XCTAssertNil(transport.objects[1]?.children[[114]])
    XCTAssertNil(transport.lookupReferences[fifo])
  }

  func testExactNonUTF8NamesDoNotCollapseAcrossLookupOrEnumeration() throws {
    let (transport, volume) = try makeVolume()
    _ = plant(in: transport, name: [0xfe], kind: .file, data: [1])
    _ = plant(in: transport, name: [0xff], kind: .file, data: [2])

    let low = try volume.lookup(parent: 1, name: [0xfe])
    let high = try volume.lookup(parent: 1, name: [0xff])
    XCTAssertNotEqual(low, high)
    XCTAssertEqual(try volume.read(low, offset: 0, count: 1), [1])
    XCTAssertEqual(try volume.read(high, offset: 0, count: 1), [2])
    XCTAssertEqual(try volume.entry(parent: 1, index: 0)?.name, [0xfe])
    XCTAssertEqual(try volume.entry(parent: 1, index: 1)?.name, [0xff])
    XCTAssertNil(try volume.entry(parent: 1, index: 2))
  }

  func testMutationResolvesUnseenExactNamesWithoutRetainingTransientReferences() throws {
    let (transport, volume) = try makeVolume()
    let removed = plant(in: transport, name: [117], kind: .file, data: [7])
    try volume.remove(parent: 1, name: [117])
    XCTAssertNil(transport.objects[1]?.children[[117]])
    XCTAssertNil(transport.lookupReferences[removed])

    let moved = plant(in: transport, name: [118], kind: .file, data: [8])
    try volume.rename(parent: 1, name: [118], to: 1, newName: [119], mode: .replace)
    XCTAssertNil(transport.objects[1]?.children[[118]])
    XCTAssertNotNil(transport.objects[1]?.children[[119]])
    XCTAssertNil(transport.lookupReferences[moved])

    // A later lookup is what publishes the volume-local object and therefore
    // retains the first server reference, exactly as for any other lookup.
    let id = try volume.lookup(parent: 1, name: [119])
    XCTAssertEqual(try volume.read(id, offset: 0, count: 1), [8])
    XCTAssertEqual(transport.lookupReferences[moved], 1)
  }

  func testPositionalWriteRangeOverflowIsRefusedBeforeOpeningTheFile() throws {
    let (transport, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [102], directory: false)
    let opens = transport.openFlags.count
    XCTAssertThrowsError(try volume.write(file, offset: UInt64.max - 1, bytes: [1, 2, 3])) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .invalid)
    }
    // The off-by-one boundary matters: two bytes starting at UInt64.max - 1
    // would need length 2^64 even though a last-byte-index form of the check
    // would still fit in u64.
    XCTAssertThrowsError(try volume.write(file, offset: UInt64.max - 1, bytes: [1, 2])) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .invalid)
    }
    XCTAssertEqual(transport.openFlags.count, opens)
  }

  func testRenameEnforcesA5DirectoryTypeRulesBeforeTheWire() throws {
    let (transport, volume) = try makeVolume()
    let sourceDirectory = try volume.create(parent: 1, name: [100], directory: true)
    let destinationDirectory = try volume.create(parent: 1, name: [101], directory: true)
    let file = try volume.create(parent: 1, name: [102], directory: false)

    XCTAssertThrowsError(
      try volume.rename(parent: 1, name: [100], to: 1, newName: [101], mode: .replace)
    ) { XCTAssertEqual(($0 as? FsFailure)?.status, .unsupported) }
    XCTAssertThrowsError(
      try volume.rename(parent: 1, name: [102], to: 1, newName: [101], mode: .replace)
    ) { XCTAssertEqual(($0 as? FsFailure)?.status, .unsupported) }
    XCTAssertThrowsError(
      try volume.rename(parent: 1, name: [102], to: 1, newName: [101], mode: .exchange)
    ) { XCTAssertEqual(($0 as? FsFailure)?.status, .unsupported) }
    // No-replace never reaches the displacement type rules: the occupied
    // destination is already its failure evidence.
    XCTAssertThrowsError(
      try volume.rename(parent: 1, name: [102], to: 1, newName: [101], mode: .noReplace)
    ) { XCTAssertEqual(($0 as? FsFailure)?.status, .exists) }
    XCTAssertThrowsError(
      try volume.rename(parent: 1, name: [100], to: 1, newName: [101], mode: .noReplace)
    ) { XCTAssertEqual(($0 as? FsFailure)?.status, .exists) }

    // The exact same entry is already in its only final state even when it
    // is a directory, but no-replace still reports the occupied destination.
    XCTAssertNoThrow(try volume.rename(parent: 1, name: [100], to: 1, newName: [100], mode: .replace))
    XCTAssertNoThrow(try volume.rename(parent: 1, name: [100], to: 1, newName: [100], mode: .exchange))
    XCTAssertThrowsError(
      try volume.rename(parent: 1, name: [100], to: 1, newName: [100], mode: .noReplace)
    ) { XCTAssertEqual(($0 as? FsFailure)?.status, .exists) }

    XCTAssertEqual(try volume.lookup(parent: 1, name: [100]), sourceDirectory)
    XCTAssertEqual(try volume.lookup(parent: 1, name: [101]), destinationDirectory)
    XCTAssertEqual(try volume.lookup(parent: 1, name: [102]), file)
    XCTAssertNotNil(transport.objects[1]?.children[[100]])
    XCTAssertNotNil(transport.objects[1]?.children[[101]])
    XCTAssertNotNil(transport.objects[1]?.children[[102]])
  }

  func testWritesInvalidateCachedDirectorySizes() throws {
    let (_, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [102], directory: false)
    XCTAssertEqual(try volume.entry(parent: 1, index: 0)?.size, 0)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: [1, 2, 3]), 3)
    XCTAssertEqual(try volume.entry(parent: 1, index: 0)?.size, 3)
    XCTAssertEqual(try volume.write(file, offset: UInt64.max, bytes: [4]), 1)
    XCTAssertEqual(try volume.entry(parent: 1, index: 0)?.size, 4)
  }

  func testMaximumPagesCapSplitsLargePositionalWritesAtTheNegotiatedPageLimit() throws {
    let (transport, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [102], directory: false)
    let bytes = [UInt8](repeating: 7, count: 8 * 4096 + 17)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: bytes), bytes.count)
    XCTAssertEqual(transport.writeCounts, [8 * 4096, 17])
  }

  func testNegotiatedZeroMaximumPagesIsSessionDamage() throws {
    let transport = MemoryFuseTransport()
    transport.zeroMaximumPages = true
    XCTAssertThrowsError(try FuseVolume(client: FuseClient(transport: transport))) {
      XCTAssertEqual($0 as? FuseClientError, .malformed)
    }
  }

  func testMaximumPagesFieldIsIgnoredWhenTheServerDoesNotNegotiateTheFlag() throws {
    let transport = MemoryFuseTransport()
    transport.usesMaximumPages = false
    let volume = try FuseVolume(client: FuseClient(transport: transport))
    let file = try volume.create(parent: 1, name: [102], directory: false)
    let bytes = [UInt8](repeating: 7, count: 8 * 4096 + 17)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: bytes), bytes.count)
    XCTAssertEqual(transport.writeCounts, [bytes.count])
  }

  func testMaximumPagesCapPreservesAtomicAppendRefusalBeyondOneRequest() throws {
    let (_, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [102], directory: false)
    XCTAssertThrowsError(
      try volume.write(file, offset: UInt64.max, bytes: [UInt8](repeating: 7, count: 8 * 4096 + 1))
    ) { XCTAssertEqual(($0 as? FsFailure)?.status, .noSpace) }
  }

  func testAppendIsAServerAtomicOperationAcrossAnOutsideWrite() throws {
    let (transport, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [102], directory: false)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: [1, 2]), 2)
    transport.beforeAppendWrite = {
      if let serverNode = transport.handles.values.first?.node {
        transport.objects[serverNode]?.data.append(9)
      }
    }
    XCTAssertEqual(try volume.write(file, offset: UInt64.max, bytes: [3]), 1)
    transport.beforeAppendWrite = nil
    XCTAssertEqual(try volume.read(file, offset: 0, count: 8), [1, 2, 9, 3])
    XCTAssertTrue(transport.openFlags.contains { $0 & 0o2000 != 0 })
  }

  func testShortServerAppendIsNotComposedAndFencesTheWritableServer() throws {
    let (transport, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [102], directory: false)
    transport.shortAppendWrites = 1
    var handler = WritableRequestHandler(volume)
    var shares = HandlerShares(inputBytes: [5, 6])
    let record = FsRecord(
      op: .write, id: 7, node: file, other: 0, offset: UInt64.max,
      input: 8, output: 0, inputBytes: 2, outputBytes: 0)
    let (status, _) = handler.handle(record, shares: &shares)
    XCTAssertEqual(status, .io)
    XCTAssertTrue(volume.broken)
  }

  func testSymlinkTargetBytesCrossWireWithoutBeingFollowed() throws {
    let (_, volume) = try makeVolume()
    let link = try volume.symbolicLink(parent: 1, name: [108], target: [116, 97, 114, 103, 101, 116])
    XCTAssertEqual(try volume.lookup(parent: 1, name: [108]), link)
    XCTAssertEqual(try volume.readLink(link), [116, 97, 114, 103, 101, 116])
    XCTAssertThrowsError(try volume.symbolicLink(parent: 1, name: [122], target: [116, 0, 116])) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .invalid)
    }
  }

  func testRenameRemoveAndStatisticsCrossWire() throws {
    let (transport, volume) = try makeVolume()
    let a = try volume.create(parent: 1, name: [97], directory: true)
    let b = try volume.create(parent: 1, name: [98], directory: true)
    let file = try volume.create(parent: a, name: [102], directory: false)
    try volume.rename(parent: a, name: [102], to: b, newName: [103], mode: .replace)
    XCTAssertEqual(try volume.lookup(parent: b, name: [103]), file)
    XCTAssertThrowsError(try volume.lookup(parent: a, name: [102]))
    try volume.remove(parent: b, name: [103])
    XCTAssertThrowsError(try volume.lookup(parent: b, name: [103]))
    let statistics = try volume.statistics()
    XCTAssertGreaterThan(statistics.freeBlocks, 0)
    try volume.sync()
    XCTAssertEqual(transport.syncs, 1)
  }

  func testVolumeDestructionEndsTheFuseSessionAndReleasesRetainedReferences() throws {
    let transport = MemoryFuseTransport()
    var volume: FuseVolume? = try FuseVolume(client: FuseClient(transport: transport))
    _ = try volume!.create(parent: 1, name: [102], directory: false)
    XCTAssertFalse(transport.lookupReferences.isEmpty)
    volume = nil
    XCTAssertEqual(transport.destroys, 1)
    XCTAssertTrue(transport.lookupReferences.isEmpty)
  }

  func testRepeatedLookupDropsDuplicateServerReferencesAtScale() throws {
    let (transport, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [102], directory: false)
    for _ in 0..<100 {
      XCTAssertEqual(try volume.lookup(parent: 1, name: [102]), file)
    }
    XCTAssertEqual(transport.forgetOperations, 100)
    XCTAssertFalse(transport.lookupReferences.isEmpty)
    XCTAssertTrue(transport.lookupReferences.values.allSatisfy { $0 == 1 })
  }

  func testHardLinksShareOneObjectAndSurviveOneName() throws {
    let (_, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [97], directory: false)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: [7, 8]), 2)
    try volume.link(file, into: 1, name: [98])
    XCTAssertEqual(try volume.lookup(parent: 1, name: [98]), file)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 2), [7, 8])
    try volume.remove(parent: 1, name: [97])
    XCTAssertEqual(try volume.lookup(parent: 1, name: [98]), file)
    XCTAssertEqual(try volume.write(file, offset: UInt64.max, bytes: [9]), 1)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 3), [7, 8, 9])
  }

  func testHardLinkRefusesNonFileObjectsBeforePublishingAnotherName() throws {
    let (transport, volume) = try makeVolume()
    let directory = try volume.create(parent: 1, name: [100], directory: true)
    let link = try volume.symbolicLink(parent: 1, name: [115], target: [116])
    XCTAssertThrowsError(try volume.link(directory, into: 1, name: [120])) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .invalid)
    }
    XCTAssertThrowsError(try volume.link(link, into: 1, name: [121])) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .invalid)
    }
    XCTAssertNil(transport.objects[1]?.children[[120]])
    XCTAssertNil(transport.objects[1]?.children[[121]])
  }

  func testAtomicRenameModeRefusalIsUnsupportedNotCallerDamage() throws {
    let (transport, volume) = try makeVolume()
    _ = try volume.create(parent: 1, name: [97], directory: false)
    _ = try volume.create(parent: 1, name: [98], directory: false)
    transport.remoteErrors[FuseWire.rename2] = 22
    XCTAssertThrowsError(try volume.rename(parent: 1, name: [97], to: 1, newName: [98], mode: .exchange)) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .unsupported)
    }
    transport.remoteErrors.removeAll()
    try volume.rename(parent: 1, name: [97], to: 1, newName: [98], mode: .exchange)
  }

  func testExchangeSwapsTwoFilesAtomicallyAcrossWire() throws {
    let (_, volume) = try makeVolume()
    let first = try volume.create(parent: 1, name: [97], directory: false)
    let second = try volume.create(parent: 1, name: [98], directory: false)
    _ = try volume.write(first, offset: 0, bytes: [1])
    _ = try volume.write(second, offset: 0, bytes: [2])
    try volume.rename(parent: 1, name: [97], to: 1, newName: [98], mode: .exchange)
    XCTAssertEqual(try volume.lookup(parent: 1, name: [97]), second)
    XCTAssertEqual(try volume.lookup(parent: 1, name: [98]), first)
    XCTAssertEqual(try volume.read(second, offset: 0, count: 1), [2])
    XCTAssertEqual(try volume.read(first, offset: 0, count: 1), [1])
  }

  func testRenamePreflightOfUnseenDestinationDropsItsTransientReference() throws {
    let (transport, volume) = try makeVolume()
    let source = try volume.create(parent: 1, name: [97], directory: false)
    let unseen = transport.nextNode
    transport.nextNode += 1
    var unseenObject = MemoryFuseTransport.Object(kind: .file)
    unseenObject.data = [9]
    transport.objects[unseen] = unseenObject
    transport.objects[1]?.children[[98]] = unseen

    try volume.rename(parent: 1, name: [97], to: 1, newName: [98], mode: .replace)

    XCTAssertNil(transport.lookupReferences[unseen])
    XCTAssertEqual(try volume.lookup(parent: 1, name: [98]), source)
    XCTAssertThrowsError(try volume.lookup(parent: 1, name: [97]))
  }

  func testRenameOntoAnUnseenHardLinkToTheSameObjectLeavesBothNames() throws {
    let (transport, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [97], directory: false)
    let sourceKey: [UInt8] = [97]
    let serverNode = try XCTUnwrap(transport.objects[1]?.children[sourceKey])
    transport.objects[1]?.children[[98]] = serverNode

    try volume.rename(parent: 1, name: [97], to: 1, newName: [98], mode: .replace)

    XCTAssertEqual(try volume.lookup(parent: 1, name: [97]), file)
    XCTAssertEqual(try volume.lookup(parent: 1, name: [98]), file)
    XCTAssertEqual(transport.objects[1]?.children[sourceKey], serverNode)
  }

  func testNoReplaceCollisionAndSameInodeRenameNoopKeepBothLinks() throws {
    let (_, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [97], directory: false)
    try volume.link(file, into: 1, name: [98])
    XCTAssertThrowsError(try volume.rename(parent: 1, name: [97], to: 1, newName: [98], mode: .noReplace)) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .exists)
    }
    try volume.rename(parent: 1, name: [97], to: 1, newName: [98], mode: .replace)
    XCTAssertEqual(try volume.lookup(parent: 1, name: [97]), file)
    XCTAssertEqual(try volume.lookup(parent: 1, name: [98]), file)
    try volume.rename(parent: 1, name: [97], to: 1, newName: [98], mode: .exchange)
    XCTAssertEqual(try volume.lookup(parent: 1, name: [97]), file)
    XCTAssertEqual(try volume.lookup(parent: 1, name: [98]), file)
  }

  func testExtendedAttributesCarryExactBinaryValuesAcrossWire() throws {
    let (_, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [102], directory: false)
    try volume.setXattr(file, name: Array("user.one".utf8), value: [0, 1, 0, 255])
    try volume.setXattr(file, name: Array("user.two".utf8), value: [])
    XCTAssertEqual(try volume.getXattr(file, name: Array("user.one".utf8)), [0, 1, 0, 255])
    XCTAssertEqual(
      try volume.listXattr(file).map { String(decoding: $0, as: UTF8.self) },
      ["user.one", "user.two"])
    try volume.removeXattr(file, name: Array("user.one".utf8))
    XCTAssertEqual(try volume.listXattr(file).map { String(decoding: $0, as: UTF8.self) }, ["user.two"])
  }

  func testExtendedAttributeNamesAreExactBytesAndBytewiseSorted() throws {
    let (_, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [102], directory: false)
    let high: [UInt8] = [117, 115, 101, 114, 46, 255]
    let low: [UInt8] = [117, 115, 101, 114, 46, 128]
    try volume.setXattr(file, name: high, value: [1])
    try volume.setXattr(file, name: low, value: [2])
    XCTAssertEqual(try volume.getXattr(file, name: high), [1])
    XCTAssertEqual(try volume.getXattr(file, name: low), [2])
    XCTAssertEqual(try volume.listXattr(file), [low, high])
    XCTAssertThrowsError(try volume.getXattr(file, name: [])) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .invalid)
    }
    XCTAssertThrowsError(try volume.setXattr(file, name: [117, 0, 46], value: [])) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .invalid)
    }
  }

  func testWritableRequestHandlerLetsAVolumeDecideExchange() throws {
    let (_, volume) = try makeVolume()
    let first = try volume.create(parent: 1, name: [97], directory: false)
    let second = try volume.create(parent: 1, name: [98], directory: false)
    var handler = WritableRequestHandler(volume)
    var shares = HandlerShares(inputBytes: [97, 0, 98])
    let record = FsRecord(
      op: .rename, id: 1, node: 1, other: 1, offset: FsRenameMode.exchange.rawValue,
      input: 9, output: 0, inputBytes: UInt32(shares.inputBytes.count), outputBytes: 0)
    let (status, _) = handler.handle(record, shares: &shares)
    XCTAssertEqual(status, .ok)
    XCTAssertEqual(try volume.lookup(parent: 1, name: [97]), second)
    XCTAssertEqual(try volume.lookup(parent: 1, name: [98]), first)
  }

  func testAllocateReachesNativeFallocateOperation() throws {
    let (transport, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [102], directory: false)
    try volume.allocate(file, at: 12, length: 34, options: 1)
    XCTAssertEqual(transport.allocations.count, 1)
    XCTAssertEqual(transport.allocations[0].mode, 3)
    XCTAssertEqual(transport.allocations[0].offset, 12)
    XCTAssertEqual(transport.allocations[0].length, 34)
  }

  func testTransportLossAndMalformedRepliesAreFailuresNeverPartialSuccess() throws {
    let (transport, volume) = try makeVolume()
    XCTAssertThrowsError(try volume.clone(into: 1, from: 1)) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .unsupported)
    }
    transport.loseNextReply = true
    XCTAssertThrowsError(try volume.attributes(1))
    transport.corruptNextReply = true
    XCTAssertThrowsError(try volume.attributes(1))
    XCTAssertTrue(volume.broken)
  }

  func testSerializedOperationsAtScale() throws {
    let (_, volume) = try makeVolume()
    let directory = try volume.create(parent: 1, name: [115], directory: true)
    var files: [UInt64] = []
    for index: UInt8 in 0..<50 {
      files.append(try volume.create(parent: directory, name: [index], directory: false))
    }
    measure {
      do {
        for (index, file) in files.enumerated() {
          _ = try volume.write(file, offset: 0, bytes: Array(repeating: UInt8(index), count: 128))
          _ = try volume.read(file, offset: 0, count: 128)
        }
      } catch { XCTFail("scale run failed: \(error)") }
    }
  }
  /// Directory cache invalidation follows the mutation's exact publication
  /// scope. A file write must refresh every cached hard-link parent because
  /// those entries carry its size, while unrelated cached directories must
  /// not be scanned again as their number grows.
  func testDirectoryCacheInvalidationTracksOnlyAffectedListings() throws {
    var refreshCounts: [Int] = []
    for directoryCount in [8, 32] {
      let (transport, volume) = try makeVolume()
      var directories: [UInt64] = []
      for index in 0..<directoryCount {
        directories.append(
          try volume.create(parent: 1, name: [UInt8(index + 1)], directory: true))
      }
      let file = try volume.create(parent: directories[0], name: [250], directory: false)
      try volume.link(file, into: directories[1], name: [251])
      for directory in directories {
        _ = try volume.entry(parent: directory, index: 0)
      }
      let populated = transport.directoryScans
      for directory in directories {
        _ = try volume.entry(parent: directory, index: 0)
      }
      XCTAssertEqual(transport.directoryScans, populated)

      try volume.setXattr(file, name: Array("user.cache".utf8), value: [1])
      try volume.allocate(file, at: 0, length: 1, options: 0)
      XCTAssertEqual(transport.directoryScans, populated)

      XCTAssertEqual(try volume.write(file, offset: 0, bytes: [1, 2, 3, 4]), 4)
      let beforeRefresh = transport.directoryScans
      for directory in directories.dropFirst(2) {
        _ = try volume.entry(parent: directory, index: 0)
      }
      XCTAssertEqual(transport.directoryScans, beforeRefresh)
      let first = try XCTUnwrap(try volume.entry(parent: directories[0], index: 0))
      let second = try XCTUnwrap(try volume.entry(parent: directories[1], index: 0))
      XCTAssertEqual(first.size, 4)
      XCTAssertEqual(second.size, 4)
      refreshCounts.append(transport.directoryScans - beforeRefresh)
    }
    XCTAssertEqual(refreshCounts.count, 2)
    XCTAssertEqual(refreshCounts[0], refreshCounts[1])
  }

  func testBrokenVolumeRefusesEveryLaterOperation() throws {
    let (_, volume) = try makeVolume()
    let file = try volume.create(parent: 1, name: [102], directory: false)
    volume.fail()
    XCTAssertThrowsError(try volume.read(file, offset: 0, count: 1)) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .io)
    }
    XCTAssertThrowsError(try volume.sync()) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .io)
    }
  }

  func testDaxMappingUsesAuthorizedOpenHandleAndExactWindowRange() throws {
    let transport = MemoryFuseTransport(offerDax: true)
    let client = FuseClient(transport: transport)
    let volume = try FuseVolume(client: client, wantedFuseFlags: FuseWire.mapAlignmentFlag)
    guard let session = client.session else { return XCTFail("missing session") }
    var cpuEvents: [String] = []
    var token: UInt64 = 1
    let cpu = VirtioFSDaxCpuBoundary(
      map: { offset, length, writable in
        cpuEvents.append("map:\(token):\(offset):\(length):\(writable)")
        defer { token += 1 }
        return token
      },
      unmap: { value in
        cpuEvents.append("unmap:\(value)")
        return true
      })
    guard let window = VirtioFSDaxWindow(length: 0x4000, session: session, cpu: cpu)
    else { return XCTFail("negotiated window was refused") }
    let file = try volume.create(parent: 1, name: [102], directory: false)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: [UInt8](repeating: 7, count: 0x2000)), 0x2000)
    transport.events.removeAll()

    let writable = try volume.setupDaxMapping(
      file, window: window, fileOffset: 0, length: 0x1000, access: .readWrite)
    XCTAssertEqual(writable.windowOffset, 0)
    XCTAssertEqual(transport.daxSetups.last?.flags, 3)
    XCTAssertEqual(transport.daxSetups.last?.windowOffset, 0)
    XCTAssertTrue(transport.openFlags.contains(FuseWire.openReadWrite))
    XCTAssertEqual(transport.events.map { String($0.split(separator: ":").first ?? "") },
      ["open", "setup"])
    XCTAssertNotNil(transport.handles.values.first { $0.node != 0 && $0.flags == FuseWire.openReadWrite })

    let readable = try volume.setupDaxMapping(
      file, window: window, fileOffset: 0x1000, length: 0x1000, access: .read)
    XCTAssertEqual(readable.windowOffset, 0x1000)
    XCTAssertEqual(transport.daxSetups.last?.flags, 2)
    XCTAssertEqual(transport.openFlags.last, 0)

    transport.events.removeAll()
    try volume.removeDaxMapping(writable, window: window)
    XCTAssertEqual(transport.daxRemovals.last?.start, 0)
    XCTAssertEqual(transport.daxRemovals.last?.length, 0x1000)
    XCTAssertEqual(transport.events.map { String($0.split(separator: ":").first ?? "") },
      ["removemap", "release"])
    try volume.removeDaxMapping(readable, window: window)
    XCTAssertEqual(window.liveMappingCount, 0)
    XCTAssertTrue(transport.handles.isEmpty)
  }


  func testDaxHandleOwnershipAcrossSetupAndRemovalFailure() throws {
    let transport = MemoryFuseTransport(offerDax: true)
    let client = FuseClient(transport: transport)
    let volume = try FuseVolume(client: client, wantedFuseFlags: FuseWire.mapAlignmentFlag)
    let session = try XCTUnwrap(client.session)
    let cpu = VirtioFSDaxCpuBoundary(map: { _, _, _ in 77 }, unmap: { _ in true })
    let window = try XCTUnwrap(VirtioFSDaxWindow(length: 0x4000, session: session, cpu: cpu))
    let file = try volume.create(parent: 1, name: [102], directory: false)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: [UInt8](repeating: 3, count: 0x1000)), 0x1000)

    XCTAssertThrowsError(try volume.setupDaxMapping(
      file, window: window, fileOffset: 1, length: 0x1000, access: .read))
    XCTAssertTrue(transport.handles.isEmpty, "failed setup must release the handle it still owns")
    XCTAssertTrue(transport.daxSetups.isEmpty)

    let mapping = try volume.setupDaxMapping(
      file, window: window, fileOffset: 0, length: 0x1000, access: .read)
    XCTAssertEqual(transport.handles.count, 1)
    transport.loseNextReply = true
    XCTAssertThrowsError(try volume.removeDaxMapping(mapping, window: window))
    XCTAssertEqual(transport.handles.count, 1, "an uncertain removal retains its authorizing handle")
    try volume.removeDaxMapping(mapping, window: window)
    XCTAssertTrue(transport.handles.isEmpty)
  }

  func testServerRefusalOfDaxSetupIsAnOperationAnswerNotSessionDamage() throws {
    let transport = MemoryFuseTransport(offerDax: true)
    transport.remoteErrors[FuseWire.setupmapping] = 95
    let client = FuseClient(transport: transport)
    let volume = try FuseVolume(client: client, wantedFuseFlags: FuseWire.mapAlignmentFlag)
    let session = try XCTUnwrap(client.session)
    let cpu = VirtioFSDaxCpuBoundary(map: { _, _, _ in 91 }, unmap: { _ in true })
    let window = try XCTUnwrap(VirtioFSDaxWindow(length: 0x4000, session: session, cpu: cpu))
    let file = try volume.create(parent: 1, name: [102], directory: false)
    XCTAssertEqual(try volume.write(file, offset: 0, bytes: [UInt8](repeating: 4, count: 0x1000)), 0x1000)

    XCTAssertThrowsError(try volume.setupDaxMapping(
      file, window: window, fileOffset: 0, length: 0x1000, access: .read)) {
      guard case .fuse(.remote(95))? = $0 as? VirtioFSDaxError else {
        return XCTFail("unexpected setup error: \($0)")
      }
    }
    XCTAssertFalse(volume.broken)
    XCTAssertTrue(transport.handles.isEmpty)
    XCTAssertEqual(try volume.read(file, offset: 0, count: 1), [4])
  }

  func testSessionComposesLanesNegotiatesDaxAndEndsInOwnershipOrder() throws {
    let transport = MemoryFuseTransport(offerDax: true)
    var nextToken: UInt64 = 1
    let cpu = VirtioFSDaxCpuBoundary(
      map: { [unowned transport] offset, length, writable in
        let value = nextToken
        nextToken += 1
        transport.events.append("cpu-map:\(value):\(offset):\(length):\(writable)")
        return value
      },
      unmap: { [unowned transport] value in
        transport.events.append("cpu-unmap:\(value)")
        return true
      })
    let session = try VirtioFSSession(
      ordinary: transport, hiprio: transport, daxLength: 0x4000, cpu: cpu)
    XCTAssertEqual(transport.initOffers, [FuseWire.mapAlignmentFlag])
    guard let window = session.dax else { return XCTFail("accepted DAX window missing") }
    let file = try session.volume.create(parent: 1, name: [102], directory: false)
    XCTAssertEqual(try session.volume.write(file, offset: 0, bytes: [UInt8](repeating: 1, count: 0x1000)), 0x1000)
    _ = try session.volume.setupDaxMapping(
      file, window: window, fileOffset: 0, length: 0x1000, access: .readWrite)
    transport.events.removeAll()

    session.end()
    XCTAssertEqual(transport.events, ["cpu-unmap:1", "destroy"])
    XCTAssertEqual(transport.destroys, 1)
    XCTAssertEqual(window.liveMappingCount, 0)
    session.end()
    XCTAssertEqual(transport.destroys, 1)
    XCTAssertThrowsError(try session.volume.read(file, offset: 0, count: 1))
  }

  func testSessionFallsBackWhenServerDeclinesDaxAndResetSendsNoDestroy() throws {
    let transport = MemoryFuseTransport()
    let cpu = VirtioFSDaxCpuBoundary(map: { _, _, _ in 1 }, unmap: { _ in true })
    let session = try VirtioFSSession(
      ordinary: transport, hiprio: transport, daxLength: 0x4000, cpu: cpu)
    XCTAssertEqual(transport.initOffers, [FuseWire.mapAlignmentFlag])
    XCTAssertNil(session.dax)
    let file = try session.volume.create(parent: 1, name: [102], directory: false)
    XCTAssertEqual(try session.volume.write(file, offset: 0, bytes: [1]), 1)
    session.deviceReset()
    session.deviceReset()
    XCTAssertEqual(transport.destroys, 0)
    XCTAssertThrowsError(try session.volume.read(file, offset: 0, count: 1))
  }


  func testServerEntryNotificationDropsExactDirectoryCacheWithoutLosingVolume() throws {
    let transport = MemoryFuseTransport()
    let notifications = ScriptedNotifications()
    let volume = try FuseVolume(
      client: FuseClient(transport: transport), notificationSource: notifications)
    let file = try volume.create(parent: 1, name: [102], directory: false)
    XCTAssertEqual(try volume.entry(parent: 1, index: 0)?.name, [102])
    let scansAfterCreate = transport.directoryScans
    XCTAssertEqual(try volume.entry(parent: 1, index: 0)?.name, [102])
    XCTAssertEqual(transport.directoryScans, scansAfterCreate)

    let newServerNode = plant(in: transport, name: [103], kind: .file)
    XCTAssertNotEqual(newServerNode, 0)
    notifications.events = [.invalidateEntry(parent: 1, name: [103], expireOnly: false)]
    let names = try [volume.entry(parent: 1, index: 0), volume.entry(parent: 1, index: 1)].compactMap { $0?.name }
    XCTAssertEqual(names, [[102], [103]])
    XCTAssertGreaterThan(transport.directoryScans, scansAfterCreate)
    XCTAssertEqual(try volume.lookup(parent: 1, name: [102]), file)
  }


  func testExactEntryNotificationDoesNotInvalidateUnrelatedDirectoryCache() throws {
    let transport = MemoryFuseTransport()
    let notifications = ScriptedNotifications()
    let volume = try FuseVolume(
      client: FuseClient(transport: transport), notificationSource: notifications)
    _ = try volume.create(parent: 1, name: [97], directory: false)
    let directory = try volume.create(parent: 1, name: [100], directory: true)
    _ = try volume.create(parent: directory, name: [105], directory: false)
    XCTAssertEqual(try volume.entry(parent: 1, index: 0)?.name, [97])
    XCTAssertEqual(try volume.entry(parent: directory, index: 0)?.name, [105])
    let scans = transport.directoryScans

    notifications.events = [.invalidateEntry(parent: 1, name: [97], expireOnly: false)]
    _ = try volume.entry(parent: 1, index: 0)
    XCTAssertGreaterThan(transport.directoryScans, scans)
    let afterRootRefresh = transport.directoryScans
    XCTAssertEqual(try volume.entry(parent: directory, index: 0)?.name, [105])
    XCTAssertEqual(transport.directoryScans, afterRootRefresh)
  }


  func testInodeNotificationDropsSizeBearingDirectoryCacheAndLatchesWatchOverflow() throws {
    let transport = MemoryFuseTransport()
    let notifications = ScriptedNotifications()
    let volume = try FuseVolume(
      client: FuseClient(transport: transport), notificationSource: notifications)
    let serverNode = plant(in: transport, name: [102], kind: .file, data: [1])
    let local = try volume.lookup(parent: 1, name: [102])
    XCTAssertEqual(try volume.entry(parent: 1, index: 0)?.size, 1)
    XCTAssertEqual(try volume.entry(parent: 1, index: 0)?.id, local)
    let scans = transport.directoryScans
    XCTAssertEqual(try volume.entry(parent: 1, index: 0)?.size, 1)
    XCTAssertEqual(transport.directoryScans, scans)

    transport.objects[serverNode]?.data = [1, 2, 3]
    notifications.events = [.invalidateInode(node: serverNode, offset: 0, length: 0)]
    XCTAssertTrue(volume.canWatchOverflow)
    XCTAssertTrue(volume.takeWatchOverflow())
    XCTAssertFalse(volume.takeWatchOverflow())
    XCTAssertEqual(try volume.entry(parent: 1, index: 0)?.size, 3)
    XCTAssertGreaterThan(transport.directoryScans, scans)
  }

  func testEntryNotificationLatchesWatchOverflowEvenWhenAnOperationConsumesIt() throws {
    let transport = MemoryFuseTransport()
    let notifications = ScriptedNotifications()
    let volume = try FuseVolume(
      client: FuseClient(transport: transport), notificationSource: notifications)
    _ = try volume.create(parent: 1, name: [102], directory: false)
    notifications.events = [.invalidateEntry(parent: 1, name: [102], expireOnly: false)]
    _ = try volume.entry(parent: 1, index: 0)
    XCTAssertTrue(volume.takeWatchOverflow())
    XCTAssertFalse(volume.takeWatchOverflow())
  }

  /// A notification may describe a directory the client has never looked
  /// up. There is no exact cache entry to drop in that case, but the change
  /// is still outside-write evidence beneath the exported volume and must
  /// reach recursive watches as a rescan rather than disappearing.
  func testEntryNotificationForUnknownParentStillLatchesWatchOverflow() throws {
    let transport = MemoryFuseTransport()
    let notifications = ScriptedNotifications()
    let volume = try FuseVolume(
      client: FuseClient(transport: transport), notificationSource: notifications)
    notifications.events = [.invalidateEntry(parent: 999, name: [120], expireOnly: false)]
    XCTAssertTrue(volume.takeWatchOverflow())
    XCTAssertFalse(volume.takeWatchOverflow())
    XCTAssertFalse(volume.broken)
  }

  /// Create, hard-link and symlink publication all install exact parent/name
  /// lineage. None may proceed once coherence evidence is terminal: even a
  /// server-successful creation would leave the client unable to prove which
  /// outside invalidation it missed while installing that lineage.
  func testNamespacePublicationFailsClosedWhenNotificationSourceIsTerminal() throws {
    for operation in 0..<3 {
      let transport = MemoryFuseTransport()
      let notifications = ScriptedNotifications()
      let volume = try FuseVolume(
        client: FuseClient(transport: transport), notificationSource: notifications)
      let file = try volume.create(parent: 1, name: [102], directory: false)
      notifications.failed = true
      switch operation {
      case 0:
        XCTAssertThrowsError(try volume.create(parent: 1, name: [99], directory: false)) {
          XCTAssertEqual(($0 as? FsFailure)?.status, .io)
        }
      case 1:
        XCTAssertThrowsError(try volume.link(file, into: 1, name: [99])) {
          XCTAssertEqual(($0 as? FsFailure)?.status, .io)
        }
      default:
        XCTAssertThrowsError(try volume.symbolicLink(parent: 1, name: [99], target: [102])) {
          XCTAssertEqual(($0 as? FsFailure)?.status, .io)
        }
      }
      XCTAssertNil(transport.objects[1]?.children[[99]])
      XCTAssertTrue(volume.broken)
    }
  }

  func testWatchOverflowRequiresANotificationQueue() throws {
    let (_, volume) = try makeVolume()
    XCTAssertFalse(volume.canWatchOverflow)
    XCTAssertFalse(volume.takeWatchOverflow())
  }

  func testMandatoryOrFutureNotificationIsNotInventedAsCacheEvidence() throws {
    let transport = MemoryFuseTransport()
    let notifications = ScriptedNotifications()
    let volume = try FuseVolume(
      client: FuseClient(transport: transport), notificationSource: notifications)
    _ = try volume.create(parent: 1, name: [102], directory: false)
    notifications.events = [.resend]
    XCTAssertThrowsError(try volume.entry(parent: 1, index: 0)) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .io)
    }
    XCTAssertTrue(volume.broken)
  }

  func testTerminalNotificationSourceFailsClosedBeforeUsingStaleExactLineage() throws {
    let transport = MemoryFuseTransport()
    let notifications = ScriptedNotifications()
    let volume = try FuseVolume(
      client: FuseClient(transport: transport), notificationSource: notifications)
    _ = try volume.create(parent: 1, name: [102], directory: false)
    notifications.failed = true
    XCTAssertThrowsError(try volume.entry(parent: 1, index: 0)) {
      XCTAssertEqual(($0 as? FsFailure)?.status, .io)
    }
    XCTAssertTrue(volume.broken)
  }

  func testSessionRejectsDaxOfferWithoutWindowOwnership() throws {
    let transport = MemoryFuseTransport(offerDax: true)
    XCTAssertThrowsError(try VirtioFSSession(
      ordinary: transport, hiprio: transport,
      wantedFuseFlags: FuseWire.mapAlignmentFlag)) {
      XCTAssertEqual($0 as? VirtioFSSession.Error, .invalidDaxComposition)
    }
    XCTAssertTrue(transport.initOffers.isEmpty)
  }

}
