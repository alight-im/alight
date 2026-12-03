#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Testing

@testable import TVMM
@testable import TVMMLinux

// The disks of the KVM-hosted machine (§24.3 virtio-blk, VM-051): a request
// queue for each processor, discard and write-zeroes.

private let kvmAvailable: Bool = KvmCallGate() != nil

@_silgen_name("fallocate")
private func fileAllocate(_ descriptor: Int32, _ mode: Int32, _ offset: off_t, _ length: off_t)
  -> Int32

private func allocatedBytes(_ url: URL) -> Int {
  var status = stat()
  guard stat(url.path, &status) == 0 else { return -1 }
  return Int(status.st_blocks) * 512
}

/// Whether the file system holding `directory` gives a file's storage back
/// when a hole is punched in it. One that does not still serves a disk; it
/// only keeps what was discarded.
private func punchesHoles(in directory: URL) -> Bool {
  let probe = directory.appendingPathComponent("probe")
  defer { try? FileManager.default.removeItem(at: probe) }
  guard FileManager.default.createFile(atPath: probe.path, contents: Data(repeating: 1, count: 1 << 20))
  else { return false }
  let descriptor = open(probe.path, O_RDWR)
  guard descriptor >= 0 else { return false }
  defer { close(descriptor) }
  guard fsync(descriptor) == 0 else { return false }
  let before = allocatedBytes(probe)
  return fileAllocate(descriptor, 0x03, 0, 1 << 20) == 0 && fsync(descriptor) == 0
    && allocatedBytes(probe) < before
}

/// A byte of the test's disk content: never zero, and different from block
/// to block, so that a range read from the wrong place or zeroed by mistake
/// shows.
private func pattern(_ bytes: Int) -> Data {
  var data = Data(count: bytes)
  data.withUnsafeMutableBytes { raw in
    let words = raw.bindMemory(to: UInt8.self)
    for index in 0..<bytes {
      words[index] = UInt8(truncatingIfNeeded: (index >> 12) &* 31 &+ index) | 1
    }
  }
  return data
}

private func writtenDisk(at url: URL, bytes: Int) throws -> Data {
  let content = pattern(bytes)
  try content.write(to: url)
  let descriptor = open(url.path, O_RDWR)
  try #require(descriptor >= 0)
  #expect(fsync(descriptor) == 0)
  close(descriptor)
  return content
}

private func hostDisk(_ url: URL) throws -> (disk: DiskImage, memory: UnsafeMutableRawPointer) {
  let memory = UnsafeMutableRawPointer.allocate(byteCount: 4096, alignment: 4096)
  let ram = GuestRam(aperture: GuestAperture(base: 0, length: 4096), base: memory)
  let disk = try #require(
    DiskImage(path: url.path, memory: ram, lane: Lane(), deliver: { _, _ in false }))
  return (disk, memory)
}

/// What the host's disk backend does with ranges (VM-051): a discarded
/// range's storage goes back to the file system, a zeroed range reads as
/// zero, with its storage given back only where the guest allowed that, and
/// nothing outside the ranges changes. A request with a range past the
/// image changes nothing at all.
@Test func diskImageGivesUpDiscardedRangesAndZeroesZeroedOnes() throws {
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-ranges-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let image = scratch.appendingPathComponent("disk.img")
  let size = 16 << 20
  let content = try writtenDisk(at: image, bytes: size)
  let (disk, memory) = try hostDisk(image)
  defer { memory.deallocate() }
  #expect(disk.features.discard && disk.features.zero)
  let holes = punchesHoles(in: scratch)
  let full = allocatedBytes(image)

  func range(_ megabyte: Int, _ megabytes: Int, unmap: Bool = false) -> BlockRange {
    BlockRange(offset: UInt64(megabyte) << 20, length: UInt64(megabytes) << 20, unmap: unmap)
  }
  func synced() -> Int {
    #expect(disk.flushBlocks() == .completed)
    return allocatedBytes(image)
  }
  func zero(_ megabyte: Int, _ megabytes: Int, in data: Data) -> Bool {
    data[(megabyte << 20)..<((megabyte + megabytes) << 20)].allSatisfy { $0 == 0 }
  }

  // Past the image: refused whole, the range before it untouched.
  #expect(
    disk.applyBlockRanges(operation: .discard, ranges: [range(1, 1), range(15, 2)]) == .failed)
  #expect(
    disk.applyBlockRanges(operation: .writeZeroes, ranges: [range(1, 1), range(16, 1)]) == .failed)
  #expect(try Data(contentsOf: image) == content)

  #expect(disk.applyBlockRanges(operation: .discard, ranges: [range(2, 2), range(6, 1)]) == .completed)
  let discarded = synced()
  // A megabyte of slack for the file system's own blocks.
  if holes { #expect(discarded <= full - (2 << 20)) }

  #expect(
    disk.applyBlockRanges(operation: .writeZeroes, ranges: [range(8, 2, unmap: true)]) == .completed)
  let unmapped = synced()
  if holes { #expect(unmapped <= discarded - (1 << 20)) }

  #expect(disk.applyBlockRanges(operation: .writeZeroes, ranges: [range(12, 2)]) == .completed)
  let after = try Data(contentsOf: image)
  #expect(zero(8, 2, in: after) && zero(12, 2, in: after))
  // The image is its size still, and only the ranges named differ.
  #expect(after.count == size)
  var expected = content
  for (megabyte, megabytes) in [(2, 2), (6, 1), (8, 2), (12, 2)] {
    let bytes = (megabyte << 20)..<((megabyte + megabytes) << 20)
    expected.replaceSubrange(bytes, with: after[bytes])
  }
  #expect(after == expected)

  // What was given up is taken again by a write.
  let data = [UInt8](repeating: 0x5a, count: 1 << 20)
  #expect(disk.writeBlocks(offset: 2 << 20, bytes: data) == .completed)
  guard case .data(let read) = disk.readBlocks(offset: 2 << 20, length: 1 << 20) else {
    Issue.record("the rewritten range does not read")
    return
  }
  #expect(read == data)
}

/// A disk the guest cannot write, or one that is not a regular file's
/// content, offers neither operation and refuses both.
@Test func readOnlyDiskImageOffersNoRanges() throws {
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-ranges-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let image = scratch.appendingPathComponent("disk.img")
  let content = try writtenDisk(at: image, bytes: 1 << 20)
  #expect(chmod(image.path, 0o444) == 0)
  // A process that may write whatever the mode says cannot test this.
  try #require(access(image.path, W_OK) != 0)
  let (disk, memory) = try hostDisk(image)
  defer { memory.deallocate() }
  #expect(disk.features.readOnly && !disk.features.discard && !disk.features.zero)
  let ranges = [BlockRange(offset: 0, length: 4096, unmap: true)]
  #expect(disk.applyBlockRanges(operation: .discard, ranges: ranges) == .failed)
  #expect(disk.applyBlockRanges(operation: .writeZeroes, ranges: ranges) == .failed)
  #expect(try Data(contentsOf: image) == content)
}

/// The cost of giving a range up follows the request, not the image: the
/// same discard in a small image and in one a thousand times its size.
@Test func diskImageDiscardBenchmark() throws {
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-ranges-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let clock = ContinuousClock()
  let data = [UInt8](repeating: 0x33, count: 4 << 20)
  var costs: [Duration] = []
  for (name, megabytes) in [("small", 64), ("large", 64 << 10)] {
    let image = scratch.appendingPathComponent(name)
    #expect(FileManager.default.createFile(atPath: image.path, contents: nil))
    #expect(truncate(image.path, off_t(megabytes) << 20) == 0)
    let (disk, memory) = try hostDisk(image)
    defer { memory.deallocate() }
    let last = UInt64(megabytes - 4) << 20
    var best = Duration.seconds(3600)
    for _ in 0..<5 {
      #expect(disk.writeBlocks(offset: last, bytes: data) == .completed)
      let ranges = (0..<4).map {
        BlockRange(offset: last + UInt64($0) << 20, length: 1 << 20, unmap: false)
      }
      let start = clock.now
      #expect(disk.applyBlockRanges(operation: .discard, ranges: ranges) == .completed)
      best = min(best, clock.now - start)
    }
    costs.append(best)
  }
  func microseconds(_ duration: Duration) -> Int64 {
    duration.components.seconds * 1_000_000 + duration.components.attoseconds / 1_000_000_000_000
  }
  print(
    "diskImageDiscardBenchmark: 4 MiB in 64 MiB \(microseconds(costs[0])) us, in 64 GiB \(microseconds(costs[1])) us")
  // Generous: the claim is that the cost is not the image's size.
  #expect(costs[1] < costs[0] * 20 + .milliseconds(20))
}

/// The SHA-256 of `bytes` as the guest's tools print it.
private func checksum(_ bytes: Data) -> String {
  TPM2SHA256.hash(Array(bytes)).map { String(format: "%02x", $0) }.joined()
}

/// A console whose reader thread collects the guest's output.
private final class Console: @unchecked Sendable {
  var toGuest: [Int32] = [0, 0]
  var fromGuest: [Int32] = [0, 0]
  var text = ""
  private var reader: HostThread?

  init() throws {
    #expect(pipe(&toGuest) == 0 && pipe(&fromGuest) == 0)
    let output = fromGuest[0]
    let console = self
    reader = HostThread {
      var buffer = [UInt8](repeating: 0, count: 4096)
      while true {
        let count = read(output, &buffer, buffer.count)
        guard count > 0 else { return }
        console.text += String(decoding: buffer[..<count], as: UTF8.self)
      }
    }
    if reader == nil { throw LinuxGuestError.host }
  }
  func finish() {
    close(fromGuest[1])
    reader?.join()
    for descriptor in [fromGuest[0], toGuest[0], toGuest[1]] { close(descriptor) }
  }
}

/// A Linux guest with four processors finds a disk with four request
/// queues (§24.3 "Multi-queue, discard, write-zeroes", VM-051), reads it on
/// every processor at once and is answered on each processor's queue; then
/// it discards one range and zeroes two others. The image ends as the guest
/// left it: the discarded range's storage is the host's again, the zeroed
/// ranges read as zero here and in the guest, and everything else is as it
/// was. Needs the kernel image and initramfs of `tests/linux-guest`, the
/// initramfs with its zeroing tool.
@Test(.enabled(if: kvmAvailable && linuxKernel != nil && linuxInitrd != nil))
func linuxGuestDiscardsAndZeroesItsDiskOverAQueueForEachProcessor() throws {
  let kernel = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxKernel)))
  let initrd = try Data(contentsOf: URL(fileURLWithPath: try #require(linuxInitrd)))
  let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-ranges-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
  defer { try? FileManager.default.removeItem(at: scratch) }
  let image = scratch.appendingPathComponent("disk.img")
  let megabyte = 1 << 20
  let size = 64 * megabyte
  var content = try writtenDisk(at: image, bytes: size)
  let holes = punchesHoles(in: scratch)
  let full = allocatedBytes(image)

  let console = try Console()
  var configuration = LinuxGuestConfiguration(kernel: [UInt8](kernel), memoryBytes: 256 << 20)
  configuration.cpus = 4
  configuration.initrd = [UInt8](initrd)
  configuration.commandLine = "console=hvc0 quiet panic=-1 tvmm.ranges"
  configuration.disks = [image.path]
  configuration.consoleOutput = console.fromGuest[1]
  configuration.consoleInput = console.toGuest[0]
  let end = LinuxGuest.run(configuration)
  console.finish()
  #expect(end == .success(.shutdown))

  func field(_ marker: String) -> [Substring]? {
    guard
      let line = console.text.split(whereSeparator: \.isNewline).first(where: {
        $0.hasPrefix(marker)
      })
    else { return nil }
    return Array(line.dropFirst(marker.count).split(separator: ":", omittingEmptySubsequences: false))
  }
  let after = try Data(contentsOf: image)
  #expect(field("tvmm-guest-disk-queues:")?.first == "4")
  let limits = try #require(field("tvmm-guest-disk-limits:"))
  try #require(limits.count >= 2)
  #expect((Int(limits[0]) ?? 0) > 0 && (Int(limits[1]) ?? 0) > 0)
  // Each processor read its own two megabytes, on its own queue.
  #expect(field("tvmm-guest-disk-inputs:")?.first == "4")
  #expect(field("tvmm-guest-disk-read:")?.first.map { String($0) } == "\(checksum(after[..<(8 * megabyte)]))")
  #expect(console.text.contains("tvmm-guest-disk-discarded"))
  #expect(console.text.contains("tvmm-guest-disk-unmapped"))
  #expect(console.text.contains("tvmm-guest-disk-zeroed"))
  let zeroes = try #require(field("tvmm-guest-disk-zeroes:"))
  #expect(zeroes.prefix(2) == ["0", "0"])

  // The init script writes the disk's second block at boot.
  #expect(after.count == size)
  for range in [4096..<8192, (8 * megabyte)..<(24 * megabyte)] {
    content.replaceSubrange(range, with: after[range])
  }
  for range in [(32 * megabyte)..<(36 * megabyte), (40 * megabyte)..<(44 * megabyte)] {
    content.replaceSubrange(range, with: Data(count: range.count))
  }
  #expect(after == content)
  if holes {
    // The discarded sixteen megabytes and the four zeroed with leave to
    // give them up, with a megabyte of slack for the file system's own
    // blocks: an image with holes in it has more extents to keep track of.
    #expect(allocatedBytes(image) <= full - 19 * megabyte)
  }
}
#endif
