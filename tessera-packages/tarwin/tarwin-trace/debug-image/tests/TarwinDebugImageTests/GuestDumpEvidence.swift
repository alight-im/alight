import Foundation
import Testing

@testable import TarwinDebugImage

// The host half of the conformance guest's `trace.debug-dump` case
// (conformance/check-dump-guest.sh). The guest's writers drove QEMU's NVMe,
// virtio-blk and UFS devices; this reads the disk images QEMU wrote and
// holds each to what the guest's capture says it dumped: a committed dump
// in the partition named, every byte of the dumped memory regenerated from
// the seed and compared, and every byte of the disk outside the dump still
// the filler the script wrote before the machine started.

private let evidence = ProcessInfo.processInfo.environment["TARWIN_DUMP_EVIDENCE"]

private struct GuestDump {
  var firstBlock: UInt64
  var blockCount: UInt64
  var blockBytes: UInt64
  var seed: UInt64
  var monotonic: UInt64
  var memory: UInt64
  var memoryBytes: UInt64
  var ranges: [(offset: UInt64, bytes: UInt64)]

  /// `dump <device> partition <first> <count> <block> seed <n> monotonic
  /// <n> memory <base> <bytes> ranges (<offset> <bytes>)...`, tab-separated.
  init?(_ fields: [Substring]) {
    let numbers = fields.map { UInt64($0) }
    guard fields.count >= 16, fields.count % 2 == 0, fields[2] == "partition", fields[6] == "seed",
      fields[8] == "monotonic", fields[10] == "memory", fields[13] == "ranges",
      let first = numbers[3], let count = numbers[4], let block = numbers[5],
      let seed = numbers[7], let monotonic = numbers[9], let memory = numbers[11],
      let memoryBytes = numbers[12]
    else { return nil }
    (firstBlock, blockCount, blockBytes) = (first, count, block)
    (self.seed, self.monotonic, self.memory, self.memoryBytes) = (seed, monotonic, memory, memoryBytes)
    ranges = []
    for index in stride(from: 14, to: fields.count, by: 2) {
      guard let offset = numbers[index], let bytes = numbers[index + 1] else { return nil }
      ranges.append((offset, bytes))
    }
  }
}

private func guestDumps(_ serial: Data) -> [String: GuestDump] {
  var dumps: [String: GuestDump] = [:]
  for line in serial.split(separator: 10) {
    guard line.starts(with: Array("dump\t".utf8)) else { continue }
    let fields = String(decoding: line, as: UTF8.self).split(
      separator: "\t", omittingEmptySubsequences: false)
    if fields.count > 1, let dump = GuestDump(fields) { dumps[String(fields[1])] = dump }
  }
  return dumps
}

@Test(.enabled(if: evidence != nil))
func guestDumpsOnQemuDevicesHoldTheMemoryTheGuestDumped() throws {
  let directory = URL(fileURLWithPath: try #require(evidence))
  let ran = try String(contentsOf: directory.appendingPathComponent("archs.txt"), encoding: .utf8)
    .split(whereSeparator: { $0 == " " || $0 == "\n" }).map(String.init)
  let architectures: [String: DumpArchitecture] = ["aarch64": .aarch64, "x64": .x64, "rv64": .rv64]
  let filler = try #require(
    UInt8(
      try String(contentsOf: directory.appendingPathComponent("filler.txt"), encoding: .utf8)
        .trimmingCharacters(in: .whitespacesAndNewlines)))
  try #require(!ran.isEmpty)
  for arch in ran {
    let architecture = try #require(architectures[arch])
    let dumps = guestDumps(
      try Data(contentsOf: directory.appendingPathComponent(arch + ".serial.log")))
    for device in ["nvme", "virtio-blk", "ufs"] {
      let label = Comment(rawValue: arch + " " + device)
      let dump = try #require(dumps[device], label)
      let disk = try Data(contentsOf: directory.appendingPathComponent("\(arch).\(device).img"))
      let start = dump.firstBlock * dump.blockBytes
      try #require(
        dump.blockBytes != 0 && start + dump.blockCount * dump.blockBytes <= UInt64(disk.count),
        label)

      let buffer = UnsafeMutableRawBufferPointer.allocate(byteCount: 1 << 20, alignment: 4096)
      defer { buffer.deallocate() }
      let read: (UInt64, UInt64) -> Bool = { block, blocks in
        guard blocks <= dump.blockCount, block <= dump.blockCount - blocks,
          blocks * dump.blockBytes <= UInt64(buffer.count)
        else { return false }
        let at = Int(start + block * dump.blockBytes)
        disk.copyBytes(to: buffer, from: at..<(at + Int(blocks * dump.blockBytes)))
        return true
      }
      let header = try #require(
        readKernelDumpHeader(
          blockBytes: dump.blockBytes, blockCount: dump.blockCount, buffer: buffer, read: read),
        label)
      #expect(verifyKernelDump(header, buffer: buffer, read: read), label)
      #expect(header.context.architecture == architecture, label)
      #expect(header.context.monotonic == dump.monotonic, label)
      try #require(header.extentCount == UInt64(dump.ranges.count), label)

      // The memory the guest filled, and the dump's payload against it.
      var memory = [UInt8](repeating: 0, count: Int(dump.memoryBytes))
      var state = dump.seed
      for index in stride(from: 0, to: memory.count - 7, by: 8) {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        for byte in 0..<8 { memory[index + byte] = UInt8(truncatingIfNeeded: state >> (byte * 8)) }
      }
      var at = Int(start + header.payloadBlock * dump.blockBytes)
      for (index, range) in dump.ranges.enumerated() {
        let extent = kernelDumpExtent(header, index: UInt64(index), buffer: buffer, read: read)
        #expect(extent == DumpExtent(base: dump.memory + range.offset, bytes: range.bytes), label)
        try #require(range.offset + range.bytes <= dump.memoryBytes, label)
        let stored = disk[at..<(at + Int(range.bytes))]
        let dumped = memory[Int(range.offset)..<Int(range.offset + range.bytes)]
        #expect(stored.elementsEqual(dumped), label)
        at += Int(range.bytes)
      }
      #expect(UInt64(at) == start + header.payloadBlock * dump.blockBytes + header.payloadBytes, label)

      // Nothing before the partition, and nothing after the dump's last
      // block, was written.
      let end = (at + Int(dump.blockBytes) - 1) / Int(dump.blockBytes) * Int(dump.blockBytes)
      #expect(disk[0..<Int(start)].allSatisfy { $0 == filler }, label)
      #expect(disk[end...].allSatisfy { $0 == filler }, label)
    }
  }
}
