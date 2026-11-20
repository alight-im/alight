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

private func monotonicNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

private struct Shares: FatShares {
  var request: UInt64 = 1, input: [UInt8] = [], capacity: UInt32 = 0, output: [UInt8] = [],
    writes = 0
  func load(request: UInt64, share: UInt64, length: UInt32) -> [UInt8]? {
    self.request == request && share == 1 && length == input.count ? input : nil
  }
  mutating func store(request: UInt64, share: UInt64, capacity: UInt32, bytes: [UInt8]) -> Bool {
    guard request == self.request, share == 2, self.capacity == capacity, bytes.count <= capacity
    else { return false }
    output = bytes
    writes += 1
    return true
  }
}
func mounted<V: ReadOnlyVolume>(
  _ v: V, _ visit: (inout FsRingSession, inout ReadOnlyServer<V>) -> Void
) {
  let raw = UnsafeMutableRawBufferPointer.allocate(byteCount: 12288, alignment: 4096)
  defer { raw.deallocate() }
  let m = IoRingMapping(initializing: raw, count: 64, stride: 64)!
  let slots = UnsafeMutableBufferPointer<FsPendingSlot>.allocate(capacity: 80)
  slots.initialize(repeating: FsPendingSlot())
  defer { slots.deallocate() }
  var kernel = FsRingSession(
    volume: 9, epoch: 17, slots: slots, requests: m.endpoint(completion: false, producer: true)!,
    replies: m.endpoint(completion: true, producer: false)!)!
  var server = ReadOnlyServer(
    volume: v, epoch: 17, requests: m.endpoint(completion: false, producer: false)!,
    replies: m.endpoint(completion: true, producer: true)!)!
  visit(&kernel, &server)
}
// Also used with a volume produced by independent mtools.
func throughServer<V: ReadOnlyVolume>(_ v: V, folders: [String], file: String, expected: [UInt8]) {
  mounted(v) { kernel, server in
    var shares = Shares()
    var node = v.root
    func call(
      _ op: TRFS.FsOp, _ offset: UInt64 = 0, _ input: [UInt8] = [], _ capacity: UInt32 = 0,
      _ status: FsStatus = .ok
    ) -> [UInt8] {
      shares.capacity = capacity
      shares.input = input
      shares.output = []
      let pending = kernel.submit(
        op, node: VolumeNode(volume: 9, node: node), other: VolumeNode(volume: 0, node: 0),
        offset: offset, input: input.isEmpty ? 0 : 1, inputBytes: UInt32(input.count),
        output: capacity > 0 ? 2 : 0, outputBytes: capacity,
        resolveShare: { id in
          FsShare(
            volume: 9, id: id, backing: 10, offset: id * 100,
            length: id == 1 ? UInt32(input.count) : capacity, writable: id == 2)
        })
      guard case .ring(.transferred) = pending else {
        XCTFail("Request rejected")
        return []
      }
      XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .replied)
      XCTAssertEqual(
        kernel.poll(signalSpace: {}, revoke: { _ in false }, deliver: { _, _ in XCTFail() }),
        .retiring)
      XCTAssertEqual(
        kernel.poll(
          signalSpace: {}, revoke: { _ in true },
          deliver: { _, done in
            XCTAssertEqual(done.status, status)
            XCTAssertEqual(done.produced, UInt32(shares.output.count))
          }), .completed)
      shares.request += 1
      return shares.output
    }
    func lookup(_ text: String) -> UInt64 {
      let b = call(.lookup, 0, Array(text.utf8), 8)
      return b.reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }
    for d in folders { node = lookup(d) }
    XCTAssertNotNil(FsEntry(bytes: call(.readDirectory, 0, [], 96)))
    _ = call(.lookup, 0, Array("../x".utf8), 8, .invalid)
    node = lookup(file)
    let attr = FsEntry(bytes: call(.getAttributes, 0, [], 96))
    XCTAssertEqual(attr?.size, UInt64(expected.count))
    XCTAssertEqual(attr?.directory, false)
    let statistics = FsVolumeStatistics(bytes: call(.statFileSystem, 0, [], 64))
    XCTAssertEqual(statistics?.blockBytes, v.geometry.blockBytes)
    XCTAssertEqual(statistics?.totalBlocks, v.geometry.totalBlocks)
    XCTAssertEqual(statistics?.totalNodes, v.geometry.totalNodes)
    XCTAssertEqual(statistics?.freeBlocks, v.geometry.freeBlocks)
    XCTAssertEqual(statistics?.availableBlocks, 0)
    XCTAssertEqual(statistics?.freeNodes, 0)
    XCTAssertEqual(statistics?.flags, FsVolumeStatistics.readOnly)
    XCTAssertEqual(statistics?.maxNameBytes, UInt64(V.maxNameBytes))
    _ = call(.statFileSystem, 0, [], 63, .invalid)
    XCTAssertEqual(call(.read, 0, [], UInt32(expected.count + 20)), expected)
    _ = call(.write, 0, [1], 0, .readOnly)
    _ = call(.watch, 0, [], 0, .unsupported)
  }
}
final class FatServerTests: XCTestCase {
  func testVolumeStatisticsCodecIsFixedSizeAndRejectsImpossibleShape() {
    let statistics = FsVolumeStatistics(
      blockBytes: 4096, totalBlocks: 100, freeBlocks: 0, availableBlocks: 0,
      totalNodes: 7, freeNodes: 0, flags: FsVolumeStatistics.readOnly, maxNameBytes: 255)
    XCTAssertEqual(statistics?.bytes().count, 64)
    XCTAssertEqual(statistics, statistics.flatMap { FsVolumeStatistics(bytes: $0.bytes()) })
    XCTAssertNil(FsVolumeStatistics(bytes: Array((statistics?.bytes() ?? []).dropLast())))
    XCTAssertNil(FsVolumeStatistics(
      blockBytes: 3000, totalBlocks: 100, freeBlocks: 0, availableBlocks: 0,
      totalNodes: 7, freeNodes: 0, flags: FsVolumeStatistics.readOnly, maxNameBytes: 255))
    XCTAssertNil(FsVolumeStatistics(
      blockBytes: 4096, totalBlocks: 100, freeBlocks: 101, availableBlocks: 0,
      totalNodes: 7, freeNodes: 0, flags: FsVolumeStatistics.readOnly, maxNameBytes: 255))
    XCTAssertNil(FsVolumeStatistics(
      blockBytes: 4096, totalBlocks: 100, freeBlocks: 0, availableBlocks: 0,
      totalNodes: 7, freeNodes: 0, flags: 2, maxNameBytes: 255))

    let link = FsEntry(id: 4, size: 0, type: .symlink, name: [108])
    XCTAssertEqual(link, link.flatMap { FsEntry(bytes: $0.bytes()) })
    var badType = link?.bytes() ?? []
    badType[16] = 3
    XCTAssertNil(FsEntry(bytes: badType))

    // Attributes of a root node carry an empty name. Exercise the same
    // fixed-buffer codec the kernel uses; hosted array conversion is only a
    // compatibility wrapper around it.
    let root = FsEntry(id: 1, size: 0, type: .directory, name: [])
    var fixed = [UInt8](repeating: 0xaa, count: 24)
    let produced = fixed.withUnsafeMutableBufferPointer { root?.encode(into: $0) }
    XCTAssertEqual(produced, 24)
    XCTAssertEqual(root, fixed.withUnsafeBufferPointer { FsEntry(bytes: $0) })
  }

  func testMountOwnsNodeIdsAndRevokesEveryOutputBeforeDelivery() throws {
    let v = try FatVolume(sample())
    let id = try v.lookup(parent: 1, name: Array("README.TXT".utf8))
    throughServer(
      v, folders: [], file: "readme.txt", expected: try v.bytes(node: id, offset: 0, count: 2048))
  }
  func testStatFileSystemCostDoesNotGrowWithRequestHistory() throws {
    mounted(try FatVolume(sample())) { kernel, server in
      var shares = Shares()
      shares.capacity = 64
      let iterations = 5_000, batch = 500
      var times: [UInt64] = []
      var failures = 0
      var start = monotonicNanoseconds()
      for iteration in 0..<iterations {
        let submitted = kernel.submit(
          .statFileSystem, node: VolumeNode(volume: 9, node: 1),
          other: VolumeNode(volume: 0, node: 0), offset: 0,
          input: 0, inputBytes: 0, output: 2, outputBytes: 64,
          resolveShare: { id in
            FsShare(volume: 9, id: id, backing: 30, offset: 0, length: 64, writable: true)
          })
        guard case .ring(.transferred) = submitted else {
          failures += 1
          break
        }
        if server.step(shares: &shares, signalSpace: {}, signalReply: {}) != .replied {
          failures += 1
        }
        if kernel.poll(signalSpace: {}, revoke: { _ in false }, deliver: { _, _ in }) != .retiring {
          failures += 1
        }
        var completed = false
        if kernel.poll(
          signalSpace: {}, revoke: { _ in true },
          deliver: { _, done in completed = done.status == .ok && done.produced == 64 }) != .completed
          || !completed
        {
          failures += 1
        }
        shares.request += 1
        if (iteration + 1) % batch == 0 {
          let end = monotonicNanoseconds()
          times.append(end - start)
          start = end
        }
      }
      XCTAssertEqual(failures, 0)
      XCTAssertEqual(times.count, iterations / batch)
      let window = max(1, times.count / 4)
      if let first = times.prefix(window).min(), let last = times.suffix(window).min(),
        let final = times.last
      {
        print("statFileSystem batch times (ns per \(batch)): \(times)")
        XCTAssertLessThanOrEqual(last, first * 3)
        XCTAssertLessThan(Double(final) / Double(batch), 100_000)
      }
    }
  }

  func testFullReplyRingNeverRepeatsShareWrite() throws {
    mounted(try FatVolume(sample())) { kernel, server in
      var shares = Shares()
      var notified = 0
      for _ in 0..<64 {
        guard
          case .ring(.transferred) = kernel.submit(
            .sync, node: VolumeNode(volume: 9, node: 1), other: VolumeNode(volume: 0, node: 0),
            offset: 0, input: 0, inputBytes: 0, output: 0, outputBytes: 0,
            resolveShare: { _ in nil })
        else { return XCTFail() }
        XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .replied)
      }
      shares.request = 65
      shares.capacity = 10
      guard
        case .ring(.transferred) = kernel.submit(
          .read, node: VolumeNode(volume: 9, node: 2), other: VolumeNode(volume: 0, node: 0),
          offset: 512, input: 0, inputBytes: 0, output: 2, outputBytes: 10,
          resolveShare: { _ in
            FsShare(volume: 9, id: 2, backing: 20, offset: 0, length: 10, writable: true)
          })
      else { return XCTFail() }
      for _ in 0..<2 {
        XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .waitReply)
      }
      XCTAssertEqual(
        kernel.poll(
          signalSpace: { notified += 1 }, revoke: { _ in true },
          deliver: { _, d in XCTAssertEqual(d.id, 1) }), .completed)
      XCTAssertEqual(notified, 1)
      XCTAssertEqual(server.step(shares: &shares, signalSpace: {}, signalReply: {}), .replied)
      XCTAssertEqual(shares.writes, 1)
      XCTAssertEqual(shares.output, [1, 2, 3, 4, 5, 6])
      for i: UInt64 in 2...65 {
        XCTAssertEqual(
          kernel.poll(
            signalSpace: {}, revoke: { _ in true },
            deliver: { _, d in
              XCTAssertEqual(d.id, i)
              XCTAssertEqual(d.produced, i == 65 ? 6 : 0)
            }), .completed)
      }
    }
  }
}
