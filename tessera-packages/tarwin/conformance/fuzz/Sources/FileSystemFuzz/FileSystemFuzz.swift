import FuzzCore
import TRFS
import TarwinArchive
import TarwinExFAT
import TarwinFAT
import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS

/// Malformed-input harness for file-system parsing (Tarwin section 20,
/// Appendix A.5 and the section 34.1 file-system suite): the private volume
/// protocol records, TRFS volumes on tampered and failing media, and the
/// read-only FAT, exFAT and ustar volumes.
///
/// Input layout: byte 0 selects the parser, byte 1 its flags, the rest is a
/// record, an archive, or a script of patches applied to a known volume.
///
/// The central property is the one a pinned TRFS mount exists for: once a
/// volume is opened against its expected root, every answer either equals
/// what the untampered volume answers or is a failure. Tampered media may
/// cost availability; it may never change a name, a length or a byte.
public enum FileSystemFuzz: FuzzTarget {
  public static let name = "filesystem"
  public static let surface = "file-system-parsing"
  public static let maximumInputBytes = 2 + 4096
  public static let failureVocabulary = [
    "record-not-canonical", "record-zero-identity", "record-range-wraps", "entry-name-unsafe",
    "statistics-inconsistent", "golden-volume-refused", "pinned-mount-changed-answer",
    "pinned-mount-accepted-write", "read-beyond-page", "lookup-disagrees-with-listing",
    "created-node-missing", "listed-entry-not-found", "size-beyond-media", "short-read-inside-file",
    "read-past-end", "link-without-target", "directory-walk-unbounded",
  ]

  // MARK: seeds

  public static func seeds() -> [[UInt8]] {
    var out: [[UInt8]] = []
    let requests = [
      FsRecord(op: .read, id: 7, node: 3, other: 0, offset: 4096, input: 0, output: 9, inputBytes: 0, outputBytes: 4096),
      FsRecord(op: .write, id: 8, node: 3, other: 0, offset: .max, input: 5, output: 0, inputBytes: 100, outputBytes: 0),
      FsRecord(op: .rename, id: 9, node: 3, other: 4, offset: 0, input: 5, output: 0, inputBytes: 20, outputBytes: 0),
      FsRecord(op: .lookup, id: 10, node: 1, other: 0, offset: 0, input: 5, output: 6, inputBytes: 8, outputBytes: 64),
      FsRecord(op: .sync, id: 11, node: 1, other: 0, offset: 0, input: 0, output: 0, inputBytes: 0, outputBytes: 0),
    ]
    for request in requests { out.append([0, 0] + recordBytes(request.record())) }
    if let reply = FsReply(epoch: 2, id: 7, status: .ok, produced: 512) {
      out.append([1, 0] + recordBytes(reply.record()))
    }
    if let reply = FsReply(epoch: 2, id: 7, status: .notFound, produced: 0) {
      out.append([1, 0] + recordBytes(reply.record()))
    }
    if let entry = FsEntry(id: 5, size: 1234, type: .file, name: Array("hosts".utf8)) {
      out.append([2, 0] + entry.bytes())
    }
    if let entry = FsEntry(id: 6, size: 0, type: .symlink, name: Array("link".utf8)) {
      out.append([2, 0] + entry.bytes())
    }
    if let statistics = FsVolumeStatistics(
      blockBytes: 4096, totalBlocks: 100, freeBlocks: 40, availableBlocks: 30, totalNodes: 10,
      freeNodes: 2, flags: 1, maxNameBytes: 255)
    {
      out.append([3, 0] + statistics.bytes())
    }
    // TRFS scripts: untouched, one flipped byte in each region, a failing
    // block, an old block copied over a new one.
    for mode in [4, 5] as [UInt8] {
      out.append([mode, 0])
      for block in 0..<UInt32(golden.usedBlocks) {
        out.append([mode, 0] + patch(offset: block * 4096 + 40, bytes: [0xff]))
      }
      out.append([mode, 0, 2, 3, 0, 0, 0, 0])
      out.append([mode, 0, 1, 2, 0, 0, 0, 5])
      out.append([mode, 0, 1, 0, 0, 0, 0, 1])
    }
    var archive = tarRecord("etc/hosts", data: Array("127.0.0.1 localhost\n".utf8))
    archive += tarRecord("etc/link", type: 50, target: Array("hosts".utf8))
    archive += tarRecord("big", data: [UInt8](repeating: 0x5a, count: 700))
    archive += [UInt8](repeating: 0, count: 1024)
    out.append([6, 0] + archive)
    out.append([6, 3] + archive)
    out.append([7, 0])
    out.append([7, 0] + patch(offset: 35 * 512 + 28, bytes: [9, 9]))
    out.append([7, 0] + patch(offset: 512 + 4, bytes: [3, 0]) + patch(offset: 18 * 512 + 4, bytes: [3, 0]))
    out.append([8, 0] + [UInt8](repeating: 0, count: 512))
    return out
  }

  static func patch(offset: UInt32, bytes: [UInt8]) -> [UInt8] {
    var writer = FuzzWriter()
    writer.u8(0)
    writer.u32(offset)
    writer.u8(UInt8(bytes.count - 1))
    writer.append(bytes)
    return writer.bytes
  }

  static func recordBytes(_ record: borrowing RingRecord) -> [UInt8] {
    var writer = FuzzWriter()
    for index in 0..<32 { writer.u32(record.words[index]) }
    return writer.bytes
  }

  public static func evaluate(_ input: [UInt8]) -> FuzzEvaluation {
    var reader = FuzzBytes(input)
    let mode = reader.u8() % 9
    let flags = reader.u8()
    switch mode {
    case 0, 1: return wireRecord(reader.rest(), reply: mode == 1)
    case 2: return wireEntry(reader.rest())
    case 3: return wireStatistics(reader.rest())
    case 4: return trfs(&reader, pinned: true)
    case 5: return trfs(&reader, pinned: false)
    case 6: return archive(reader.rest(), flags)
    case 7: return fat(&reader)
    default: return exfat(reader.rest())
    }
  }

  // MARK: volume protocol records

  static func wireRecord(_ body: [UInt8], reply: Bool) -> FuzzEvaluation {
    var reader = FuzzBytes(body)
    var record = RingRecord()
    for index in 0..<32 { record.words[index] = reader.u32() }
    let image = recordBytes(record)
    if reply {
      guard let decoded = FsReply(record: record) else { return FuzzEvaluation(outcome: "reply-refused") }
      var result = FuzzEvaluation(outcome: "reply-accepted")
      result.edge("reply:status:\(decoded.status.rawValue)")
      result.require(recordBytes(decoded.record()) == image, "record-not-canonical")
      result.require(decoded.id != 0 && decoded.epoch != 0, "record-zero-identity")
      return result
    }
    guard let decoded = FsRecord(record: record) else { return FuzzEvaluation(outcome: "request-refused") }
    var result = FuzzEvaluation(outcome: "request-accepted")
    result.edge("request:op:\(decoded.op.rawValue):in:\(decoded.input != 0):out:\(decoded.output != 0)")
    result.require(recordBytes(decoded.record()) == image, "record-not-canonical")
    result.require(decoded.id != 0 && decoded.node != 0, "record-zero-identity")
    if decoded.op == .read && decoded.outputBytes != 0 {
      result.require(
        !decoded.offset.addingReportingOverflow(UInt64(decoded.outputBytes) - 1).overflow,
        "record-range-wraps")
    }
    if decoded.op == .write && decoded.inputBytes != 0 && decoded.offset != .max {
      result.require(
        !decoded.offset.addingReportingOverflow(UInt64(decoded.inputBytes) - 1).overflow,
        "record-range-wraps")
    }
    return result
  }

  static func unsafeName(_ name: some Collection<UInt8>) -> Bool {
    name.isEmpty || name.count > 255 || name.contains(0) || name.contains(47)
      || name.elementsEqual([46]) || name.elementsEqual([46, 46])
  }

  static func wireEntry(_ body: [UInt8]) -> FuzzEvaluation {
    guard let entry = FsEntry(bytes: body) else { return FuzzEvaluation(outcome: "entry-refused") }
    var result = FuzzEvaluation(outcome: "entry-accepted")
    result.edge("entry:type:\(entry.type.rawValue):named:\(entry.nameCount != 0)")
    result.require(entry.bytes() == body, "record-not-canonical")
    result.require(entry.id != 0, "record-zero-identity")
    let name = Array(body.dropFirst(24))
    // The empty name is the protocol's spelling of the node itself.
    result.require(name.isEmpty || !unsafeName(name), "entry-name-unsafe")
    return result
  }

  static func wireStatistics(_ body: [UInt8]) -> FuzzEvaluation {
    guard let decoded = FsVolumeStatistics(bytes: body) else {
      return FuzzEvaluation(outcome: "statistics-refused")
    }
    var result = FuzzEvaluation(outcome: "statistics-accepted")
    result.require(decoded.bytes() == body, "record-not-canonical")
    result.require(
      decoded.freeBlocks <= decoded.totalBlocks && decoded.availableBlocks <= decoded.freeBlocks
        && decoded.freeNodes <= decoded.totalNodes && decoded.blockBytes != 0,
      "statistics-inconsistent")
    return result
  }

  // MARK: TRFS

  struct Answer: Equatable, Sendable {
    var failed: Bool
    var value: [UInt8]
  }
  struct Golden: Sendable {
    var image: [UInt8] = []
    var digest: [UInt8] = []
    var usedBlocks = 0
    var directory: UInt64 = 0, file: UInt64 = 0, empty: UInt64 = 0, link: UInt64 = 0
    var answers: [Answer] = []
  }
  static let blockCount = 24

  /// The known volume, written through the volume's own public interface.
  static let golden: Golden = {
    var golden = Golden()
    let disk = FuzzDisk([UInt8](repeating: 0, count: blockCount * 4096))
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    defer { scratch.deallocate() }
    guard var volume = TrfsVolume(media: disk, scratch: scratch), volume.formatBlank() else {
      return golden
    }
    let first = (0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 7 &+ 1) }
    let second = (0..<1000).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) }
    guard let directory = volume.create(1, name: Array("etc".utf8), kind: .directory),
      let file = volume.create(directory, name: Array("hosts".utf8), kind: .file),
      let empty = volume.create(1, name: Array("empty".utf8), kind: .file),
      let link = volume.createSymlink(1, name: Array("link".utf8), target: Array("etc/hosts".utf8)),
      first.withUnsafeBytes({ volume.writePage(file, index: 0, bytes: $0) }),
      second.withUnsafeBytes({ volume.writePage(file, index: 1, bytes: $0) }),
      let snapshot = volume.snapshot
    else { return golden }
    golden.directory = directory
    golden.file = file
    golden.empty = empty
    golden.link = link
    var digest = [UInt8](repeating: 0, count: 32)
    guard digest.withUnsafeMutableBytes({ snapshot.digest.encode(into: $0) }) else { return golden }
    golden.digest = digest
    golden.image = disk.storage
    var used = blockCount
    while used > 2 && disk.storage[(used - 1) * 4096..<used * 4096].allSatisfy({ $0 == 0 }) {
      used -= 1
    }
    golden.usedBlocks = used
    golden.answers = answers(volume, snapshot, golden)
    return golden
  }()

  static func text(_ value: String) -> [UInt8] { Array(value.utf8) }

  /// Every question the oracle asks of a mounted volume, in a fixed order.
  static func answers(_ volume: borrowing TrfsVolume<FuzzDisk>, _ root: TrfsSnapshot, _ ids: Golden)
    -> [Answer]
  {
    var out: [Answer] = []
    func lookup(_ parent: UInt64, _ name: String) {
      let found = volume.lookup(parent, name: text(name), in: root)
      out.append(Answer(failed: found == .damaged, value: text("\(found)")))
    }
    for name in ["etc", "missing"] { lookup(1, name) }
    lookup(ids.directory, "hosts")
    for directory in [1, ids.directory] {
      if let entries = volume.entries(of: directory, in: root) {
        let listing = entries.map { "\($0.id):\($0.kind.rawValue):" + fuzzHex($0.name) }.sorted()
        out.append(Answer(failed: false, value: text(listing.joined(separator: ","))))
      } else {
        out.append(Answer(failed: true, value: []))
      }
    }
    for id in [ids.link] {
      let kind = volume.kind(of: id, in: root)
      out.append(Answer(failed: kind == nil, value: [kind?.rawValue ?? 0]))
    }
    for file in [ids.empty] {
      let length = volume.length(file, in: root)
      out.append(Answer(failed: length == nil, value: text("\(length ?? 0)")))
    }
    let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    defer { page.deallocate() }
    for index in 1..<3 as Range<UInt64> {
      if let count = volume.readPage(ids.file, index: index, in: root, into: page) {
        out.append(Answer(failed: false, value: text("\(count):") + Array(page.prefix(max(0, min(count, 4096))))))
        if count > 4096 || count < 0 { out.append(Answer(failed: false, value: text("overlong"))) }
      } else {
        out.append(Answer(failed: true, value: []))
      }
    }
    let target = volume.readLink(ids.link, in: root)
    out.append(Answer(failed: target == nil, value: target ?? []))
    return out
  }

  /// Applies the tamper script. Returns whether any byte or block changed.
  static func tamper(_ disk: FuzzDisk, _ reader: inout FuzzBytes, _ result: inout FuzzEvaluation)
    -> Bool
  {
    var changed = false
    var steps = 0
    let size = disk.storage.count
    while !reader.exhausted && steps < 16 {
      steps += 1
      let op = reader.u8() % 3
      let offset = Int(reader.u32() % UInt32(size))
      let length = reader.u8()
      switch op {
      case 0:
        let bytes = reader.take(Int(length % 16) + 1)
        for (index, byte) in bytes.enumerated() where offset + index < size {
          if disk.storage[offset + index] != byte { changed = true }
          disk.storage[offset + index] = byte
        }
        result.edge("tamper:patch:block:\(min(offset / 4096, golden.usedBlocks))")
      case 1:
        let source = offset % blockCount
        let destination = Int(length) % blockCount
        let block = Array(disk.storage[source * 4096..<(source + 1) * 4096])
        if block != Array(disk.storage[destination * 4096..<(destination + 1) * 4096]) { changed = true }
        disk.storage.replaceSubrange(destination * 4096..<(destination + 1) * 4096, with: block)
        result.edge("tamper:copy:onto:\(min(destination, golden.usedBlocks))")
      default:
        disk.unreadable.insert(UInt64(offset % blockCount))
        changed = true
        result.edge("tamper:unreadable:\(min(offset % blockCount, golden.usedBlocks))")
      }
    }
    return changed
  }

  static func trfs(_ reader: inout FuzzBytes, pinned: Bool) -> FuzzEvaluation {
    let known = golden
    var result = FuzzEvaluation(outcome: "trfs")
    guard known.digest.count == 32 else {
      result.outcome = "trfs-golden-missing"
      result.fail("golden-volume-refused")
      return result
    }
    let disk = FuzzDisk(known.image)
    let changed = tamper(disk, &reader, &result)
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 16)
    defer { scratch.deallocate() }
    guard var volume = TrfsVolume(media: disk, scratch: scratch) else {
      result.fail("golden-volume-refused")
      return result
    }
    let expected = pinned ? known.digest.withUnsafeBytes { TrfsDigest($0) } : nil
    guard volume.mount(expected: expected), let root = volume.snapshot else {
      result.outcome = pinned ? "pinned-refused" : "mount-refused"
      result.edge("outcome:" + result.outcome)
      result.require(changed, "golden-volume-refused")
      return result
    }
    let seen = answers(volume, root, known)
    var failures = 0
    if pinned || !changed {
      result.outcome = pinned ? "pinned-mounted" : "mounted-intact"
      for (index, answer) in seen.enumerated() {
        if answer.failed {
          failures += 1
          result.require(changed, "golden-volume-refused")
        } else {
          result.require(index < known.answers.count && answer == known.answers[index], "pinned-mount-changed-answer")
        }
      }
      result.require(seen.count == known.answers.count, "read-beyond-page")
      result.edge("trfs:pinned:\(pinned):failed-answers:\(min(failures, 4)):changed:\(changed)")
      if pinned {
        // A pinned mount is a read-only view of one snapshot.
        result.require(volume.create(1, name: text("new"), kind: .file) == nil, "pinned-mount-accepted-write")
      }
    } else {
      result.outcome = "mounted-tampered"
      failures = seen.filter(\.failed).count
      result.require(!seen.contains { $0.value == text("overlong") }, "read-beyond-page")
      result.edge("trfs:tampered:failed-answers:\(min(failures, 4))")
      if let entries = volume.entries(of: 1, in: root) {
        for entry in entries.prefix(8) {
          result.require(!unsafeName(entry.name), "entry-name-unsafe")
          let found = volume.lookup(1, name: entry.name, in: root)
          let agrees: Bool
          switch (found, entry.kind) {
          case (.file(let id), .file), (.directory(let id), .directory), (.symlink(let id), .symlink):
            agrees = id == entry.id
          case (.damaged, _): agrees = true
          default: agrees = false
          }
          result.require(agrees, "lookup-disagrees-with-listing")
        }
      }
      if let created = volume.create(1, name: text("new"), kind: .file), let now = volume.snapshot {
        result.edge("trfs:tampered:write-accepted")
        let found = volume.lookup(1, name: text("new"), in: now)
        result.require(found == .file(created) || found == .damaged, "created-node-missing")
      }
    }
    result.edge("outcome:" + result.outcome)
    return result
  }

  // MARK: read-only volumes

  /// Walks an admitted read-only volume and checks that what it lists can be
  /// found, that sizes fit the medium and that reads stop at the end.
  static func walk<V: ReadOnlyVolume>(_ volume: V, mediaBytes: UInt64, _ result: inout FuzzEvaluation) {
    var queue = [volume.root]
    var visited = 0
    var errors = 0
    while let parent = queue.popLast(), visited < 48 {
      var index: UInt64 = 0
      while index < 40 {
        let node: V.Node
        do {
          guard let next = try volume.entry(parent: parent, index: index) else { break }
          node = next
        } catch {
          errors += 1
          break
        }
        index += 1
        visited += 1
        let name = Array(node.name.utf8)
        result.require(!unsafeName(name), "entry-name-unsafe")
        if let found = try? volume.lookup(parent: parent, name: name),
          let again = try? volume.node(found)
        {
          result.require(again.name == node.name, "lookup-disagrees-with-listing")
        } else {
          result.fail("listed-entry-not-found")
        }
        if node.directory {
          queue.append(node.id)
          result.edge("walk:directory")
        } else if node.symlink {
          let target = (try? volume.linkTarget(node: node.id)) ?? nil
          result.require(target.map { !$0.isEmpty } == true, "link-without-target")
          result.edge("walk:symlink")
        } else {
          result.require(node.size >= 0 && UInt64(max(node.size, 0)) <= mediaBytes, "size-beyond-media")
          let count = min(max(node.size, 0), 700)
          do {
            result.require(try volume.bytes(node: node.id, offset: 0, count: count).count == count, "short-read-inside-file")
            result.require(try volume.bytes(node: node.id, offset: UInt64(max(node.size, 0)), count: 8).isEmpty, "read-past-end")
            if node.size > 0 {
              result.require(try volume.bytes(node: node.id, offset: UInt64(node.size - 1), count: 8).count == 1, "read-past-end")
            }
            result.edge("walk:file:empty:\(node.size == 0)")
          } catch {
            errors += 1
          }
        }
      }
      result.require(index < 40 || visited >= 40, "directory-walk-unbounded")
    }
    result.edge("walk:errors:\(min(errors, 2)):nodes:\(min(visited, 5))")
  }

  static func archive(_ body: [UInt8], _ flags: UInt8) -> FuzzEvaluation {
    var data = body
    if flags & 1 != 0 { data += [UInt8](repeating: 0, count: (512 - data.count % 512) % 512) }
    if flags & 2 != 0 {
      for header in stride(from: 0, to: data.count - 511, by: 512)
      where data[header + 257..<header + 262].elementsEqual([117, 115, 116, 97, 114]) {
        writeTarChecksum(&data, at: header)
      }
    }
    guard let volume = try? UstarVolume(PlainImage(data: data)) else {
      return FuzzEvaluation(outcome: "archive-refused")
    }
    var result = FuzzEvaluation(outcome: "archive-accepted")
    walk(volume, mediaBytes: UInt64(data.count), &result)
    return result
  }

  static let fatBase = fat16Image()

  static func fat(_ reader: inout FuzzBytes) -> FuzzEvaluation {
    var image = PatchedImage(base: fatBase)
    var steps = 0
    while !reader.exhausted && steps < 16 {
      steps += 1
      // Half of the patches aim at the metadata in front of the data area.
      let near = reader.u8() & 1 == 0
      let raw = Int(reader.u32())
      let offset = near ? raw % (40 * 512) : raw % fatBase.count
      let bytes = reader.take(Int(reader.u8() % 16) + 1)
      for (index, byte) in bytes.enumerated() where offset + index < fatBase.count {
        image.overlay[offset + index] = byte
      }
    }
    guard let volume = try? FatVolume(image) else { return FuzzEvaluation(outcome: "fat-refused") }
    var result = FuzzEvaluation(outcome: "fat-accepted")
    result.edge("fat:patched:\(image.overlay.isEmpty ? 0 : 1)")
    walk(volume, mediaBytes: image.byteCount, &result)
    return result
  }

  static func exfat(_ body: [UInt8]) -> FuzzEvaluation {
    let data = body + [UInt8](repeating: 0, count: (512 - body.count % 512) % 512)
    guard let volume = try? ExFatVolume(PlainImage(data: data)) else {
      return FuzzEvaluation(outcome: "exfat-refused")
    }
    var result = FuzzEvaluation(outcome: "exfat-accepted")
    walk(volume, mediaBytes: UInt64(data.count), &result)
    return result
  }
}
