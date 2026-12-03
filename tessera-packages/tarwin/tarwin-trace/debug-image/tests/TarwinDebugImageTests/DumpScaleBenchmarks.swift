import TarwinDebugImage
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func benchmarkNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_MONOTONIC, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

/// Scale benchmark for the §28.4 polled dump writer. A full kernel memory
/// dump is as large as memory, so the writer's cost has to be one pass: the
/// number of device requests is the payload divided by the transfer buffer
/// (every request but the last of the payload carries a full buffer), it
/// does not depend on how many extents the memory is cut into, and the time
/// per byte does not grow with the size of the dump.
@Test(arguments: [BootDevice.nvmeLargeBlocks, .virtioPci, .ufs])
func dumpCostIsOnePassOverMemoryAtAnySize(device: BootDevice) {
  let megabyte: UInt64 = 1 << 20
  var perByte: [Double] = []
  var report = ""
  for (megabytes, pieces) in [(8, 1), (32, 1), (64, 1), (64, 4096)] as [(UInt64, UInt64)] {
    let bytes = megabytes * megabyte
    let rig = DumpRig(
      workPages: 5 + 512, memoryBytes: bytes, diskBytes: Int(bytes + 2 * megabyte))
    let piece = bytes / pieces
    let extents = (0..<pieces).map { DumpExtent(base: $0 * piece, bytes: piece) }
    let partition = DumpPartition(firstBlock: 16, blockCount: (bytes + megabyte) / 4096)
    var setup = DumpSetup(device: device, partition: partition, extents: extents)
    if device == .virtioPci { setup.virtio = { $0.blockSize = 4096 } }
    // A device that is initialised at once: any wait is then the writer's.
    setup.ufs = { $0.initPolls = 0 }

    let start = benchmarkNanoseconds()
    let run = runDump(setup, on: rig)
    let elapsed = benchmarkNanoseconds() - start
    #expect(run.result == .written)
    #expect(!rig.strayed)
    guard run.result == .written, run.transferBytes != 0 else { continue }

    // One pass: the payload in full buffers, the table, and the header
    // written twice (cleared, then committed).
    // (The writer may keep a small part of the buffer for itself.)
    #expect(run.largestWrite > run.transferBytes / 2)
    let payloadWrites = (bytes + run.largestWrite - 1) / run.largestWrite
    let tableWrites = (pieces * 16 + run.largestWrite - 1) / run.largestWrite
    #expect(UInt64(run.writes) <= payloadWrites + tableWrites + 2)
    // Flushes do not grow with the dump.
    #expect(run.flushes <= 4)
    #expect(run.stalled == 0)

    let stored = StoredDump(rig: rig, partition: partition, blockBytes: run.blockBytes)
    #expect(stored.with(bufferBlocks: 256) { buffer, read in
      guard let header = stored.header else { return false }
      return verifyKernelDump(header, buffer: buffer, read: read)
    })
    perByte.append(Double(elapsed) / Double(bytes))
    report +=
      "\n  \(megabytes) MiB in \(pieces) extent(s): \(run.writes) writes, "
      + "\(elapsed / 1_000_000) ms, \(megabytes * 1_000_000_000 / max(elapsed, 1)) MiB/s"
  }
  print("polled dump writer, \(device) (includes the device model's copy):" + report)
  if let first = perByte.first, let worst = perByte.max() {
    // Generous against a shared machine; a second pass or a per-extent
    // rescan would show as a multiple that grows with size.
    #expect(worst < first * 4)
  }
}
