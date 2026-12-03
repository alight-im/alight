import Foundation
import TRFS
import TarwinDevice
import TarwinFAT
import TarwinFsWire
import TarwinIPC
import TarwinReadOnlyFS
import XCTest

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

/// A partition in a file, counting what the server asks of it, that can
/// lose power at a chosen write.
final class ImageMedia: MutableVolumeMedia {
  let fd: Int32
  let byteCount: UInt64
  var reads = 0, writes = 0, flushes = 0
  /// The write with this number is cut: of its sectors only the first half
  /// lands, and nothing after it does.
  var cutAt: Int?
  var dead = false

  init?(path: String) {
    fd = open(path, O_RDWR)
    guard fd >= 0 else { return nil }
    byteCount = UInt64(lseek(fd, 0, SEEK_END))
  }
  deinit { close(fd) }
  func read(at: UInt64, count: Int) -> [UInt8]? {
    reads += 1
    var bytes = [UInt8](repeating: 0, count: count)
    let got = bytes.withUnsafeMutableBytes { pread(fd, $0.baseAddress, count, off_t(at)) }
    return got == count ? bytes : nil
  }
  func write(at: UInt64, bytes: [UInt8]) -> Bool {
    guard !dead else { return false }
    var count = bytes.count
    if writes == cutAt {
      dead = true
      count = bytes.count / 512 / 2 * 512
    }
    writes += 1
    let put = bytes.withUnsafeBytes { pwrite(fd, $0.baseAddress, count, off_t(at)) }
    return put == count && !dead
  }
  func flush() -> Bool {
    flushes += 1
    return !dead
  }
}

/// Finds the independent FAT tools; tests that compare against them skip
/// on a machine without them.
struct FatTools {
  let dir: URL
  private var found: [String: String] = [:]
  init() throws {
    let fm = FileManager.default
    var places = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":").map(
      String.init)
    places += places.filter { $0.hasSuffix("/bin") }.map { $0.dropLast(3) + "sbin" }
    for tool in ["mkfs.fat", "fsck.fat", "mcopy", "mmd", "mdir"] {
      guard let place = places.first(where: { fm.isExecutableFile(atPath: "\($0)/\(tool)") })
      else { throw XCTSkip("dosfstools and mtools are required for FAT parity") }
      found[tool] = "\(place)/\(tool)"
    }
    dir = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try fm.createDirectory(at: dir, withIntermediateDirectories: false)
  }
  func remove() { try? FileManager.default.removeItem(at: dir) }
  func path(_ name: String) -> String { dir.appendingPathComponent(name).path }

  /// Runs a tool and answers its exit status and what it printed.
  @discardableResult func run(_ tool: String, _ args: [String]) throws -> (Int32, Data) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: found[tool]!)
    p.arguments = args
    var environment = ProcessInfo.processInfo.environment
    environment["MTOOLS_SKIP_CHECK"] = "1"
    p.environment = environment
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    try p.run()
    let out = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return (p.terminationStatus, out)
  }
  /// A fresh volume of `kibibytes` formatted by dosfstools.
  func format(_ name: String, _ options: [String], kibibytes: Int) throws -> String {
    let image = path(name)
    try? FileManager.default.removeItem(atPath: image)
    let (status, out) = try run("mkfs.fat", options + ["-C", image, String(kibibytes)])
    guard status == 0 else {
      throw XCTSkip("mkfs.fat failed: \(String(decoding: out, as: UTF8.self))")
    }
    return image
  }
}

final class FatLink: FsServerLink, ReadOnlyShares {
  var server: FatFileServer<ImageMedia>?
  let input: UnsafeMutableRawBufferPointer, output: UnsafeMutableRawBufferPointer
  var granted: [UInt64: FsShare] = [:]
  init(input: UnsafeMutableRawBufferPointer, output: UnsafeMutableRawBufferPointer) {
    self.input = input
    self.output = output
  }
  func grant(_ share: FsShare) -> Bool {
    granted[share.id] = share
    return true
  }
  func revoke(input: UInt64, output: UInt64) -> Bool {
    granted[input] = nil
    granted[output] = nil
    return true
  }
  func notify() {}
  func wait() -> Bool {
    guard server != nil else { return false }
    var me = self
    return server!.step(shares: &me, signalSpace: {}, signalReply: {}) != .stopped
  }
  func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? {
    guard let s = granted[share], !s.writable, s.length == length else { return nil }
    return Array(UnsafeRawBufferPointer(rebasing: input[0..<Int(length)]))
  }
  func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool {
    guard let s = granted[share], s.writable, s.length == capacity, bytes.count <= capacity
    else { return false }
    for (index, byte) in bytes.enumerated() { output[index] = byte }
    return true
  }
}

/// A FAT image served by `FatFileServer` and mounted by the kernel's
/// `ServerVolume` over a real ring pair.
final class FatMount {
  let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
  let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 80)
  let walk = UnsafeMutableRawBufferPointer.allocate(
    byteCount: TrfsWalkStorage.byteCount, alignment: 8)
  let input: UnsafeMutableRawBufferPointer, output: UnsafeMutableRawBufferPointer
  let link: FatLink
  let media: ImageMedia
  let system: FatFileSystem<ImageMedia>
  var volume: ServerVolume<FatLink>

  init(_ image: String, readOnly: Bool = false, stage: Int = 1 << 20) throws {
    input = .allocate(byteCount: stage, alignment: 8)
    output = .allocate(byteCount: stage, alignment: 8)
    link = FatLink(input: input, output: output)
    media = ImageMedia(path: image)!
    system = try FatFileSystem(media, readOnly: readOnly)
    let m = IoRingMapping(initializing: raw, count: 64, stride: 64)!
    slots.initialize(repeating: FsPendingSlot())
    let session = FsRingSession(
      volume: 9, epoch: 17, slots: slots, requests: m.endpoint(completion: false, producer: true)!,
      replies: m.endpoint(completion: true, producer: false)!)!
    link.server = FatFileServer(
      handler: FatRequestHandler(system), epoch: 17,
      requests: m.endpoint(completion: false, producer: false)!,
      replies: m.endpoint(completion: true, producer: true)!)!
    volume = ServerVolume(
      session: session, root: 1, link: link,
      input: FsStage(id: 1, backing: 40, offset: 0, bytes: input)!,
      output: FsStage(id: 2, backing: 41, offset: 0, bytes: output)!,
      walk: TrfsWalkStorage(bytes: walk)!)!
  }
  deinit {
    raw.deallocate()
    slots.deallocate()
    walk.deallocate()
    input.deallocate()
    output.deallocate()
  }

  func node(_ path: String) -> UInt64? {
    let found = Array(path.utf8).withUnsafeBytes {
      volume.lookup(from: volume.root, relative: $0, followLinks: true)
    }
    if case .found(let node) = found { return node.node }
    return nil
  }
  func make(_ parent: UInt64, _ name: String, directory: Bool = false)
    -> Result<UInt64, ServerVolumeError>
  {
    Array(name.utf8).withUnsafeBytes { volume.create(in: parent, name: $0, directory: directory) }
  }
  func put(_ node: UInt64, _ offset: UInt64, _ bytes: [UInt8]) -> Result<Int, ServerVolumeError> {
    bytes.withUnsafeBytes { volume.write(node, at: offset, from: $0) }
  }
  func get(_ node: UInt64, _ offset: UInt64 = 0, _ count: Int = 1 << 20) -> [UInt8]? {
    var bytes = [UInt8](repeating: 0xEE, count: count)
    let done = bytes.withUnsafeMutableBytes { volume.read(node, at: offset, into: $0) }
    guard case .success(let n) = done else { return nil }
    return Array(bytes[..<n])
  }
  func remove(_ parent: UInt64, _ name: String) -> ServerVolumeError? {
    Array(name.utf8).withUnsafeBytes { volume.remove(from: parent, name: $0) }
  }
  func rename(_ parent: UInt64, _ name: String, _ destination: UInt64, _ newName: String)
    -> ServerVolumeError?
  {
    Array(name.utf8).withUnsafeBytes { old in
      Array(newName.utf8).withUnsafeBytes { new in
        volume.rename(from: parent, name: old, to: destination, newName: new)
      }
    }
  }
  func names(_ directory: UInt64) -> [String]? {
    var found: [String] = []
    var index: UInt64 = 0
    while true {
      switch volume.entry(of: directory, at: index) {
      case .failure: return nil
      case .success(nil): return found.sorted()
      case .success(let entry?): found.append(String(decoding: entry.name, as: UTF8.self))
      }
      index += 1
    }
  }
}

func pattern(_ count: Int, _ seed: Int) -> [UInt8] {
  (0..<count).map { UInt8(truncatingIfNeeded: ($0 &* 31 &+ seed &* 131) ^ ($0 >> 8)) }
}
func nowNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// A partition in memory.
final class MemoryMedia: MutableVolumeMedia {
  var bytes: [UInt8]
  init(_ bytes: [UInt8]) { self.bytes = bytes }
  var byteCount: UInt64 { UInt64(bytes.count) }
  func read(at: UInt64, count: Int) -> [UInt8]? {
    guard at <= UInt64(bytes.count), count <= bytes.count - Int(at) else { return nil }
    return Array(bytes[Int(at)..<(Int(at) + count)])
  }
  func write(at: UInt64, bytes new: [UInt8]) -> Bool {
    guard at <= UInt64(bytes.count), new.count <= bytes.count - Int(at) else { return false }
    bytes.replaceSubrange(Int(at)..<(Int(at) + new.count), with: new)
    return true
  }
  func flush() -> Bool { true }
}
