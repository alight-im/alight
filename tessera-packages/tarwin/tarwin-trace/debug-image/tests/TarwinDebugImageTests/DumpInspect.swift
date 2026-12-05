import TarwinDebugImage
import TarwinDumpInspect
import Testing

// §28.4 rule 3: the host inspection of a committed dump is evidence only
// when the canonical writer-side readers validate the image whole. These
// tests write real dumps through the polled writers and inspect the bytes a
// host operator copies off the partition.

private let inspectPartition = DumpPartition(firstBlock: 24, blockCount: 400)
private let inspectExtents = [
  DumpExtent(base: 0, bytes: 4096), DumpExtent(base: 8192, bytes: 12_345),
  DumpExtent(base: 40_000, bytes: 1), DumpExtent(base: 65_536, bytes: 90_000),
]

private func inspectHex(_ bytes: [UInt8]) -> String {
  let digits: [Character] = [
    "0", "1", "2", "3", "4", "5", "6", "7", "8", "9", "a", "b", "c", "d", "e", "f",
  ]
  var output = String()
  for byte in bytes {
    output.append(digits[Int(byte >> 4)])
    output.append(digits[Int(byte & 15)])
  }
  return output
}

/// One committed dump written to an NVMe partition, as the image a host
/// operator copies off the device.
private struct InspectRun {
  var image: [UInt8]
  var rig: DumpRig
  var blockBytes: UInt64

  init() {
    let rig = DumpRig(workPages: 13, memoryBytes: 1 << 18, diskBytes: 1 << 21)
    let run = runDump(
      DumpSetup(device: .nvmeSmallBlocks, partition: inspectPartition, extents: inspectExtents),
      on: rig)
    let start = Int(inspectPartition.firstBlock * run.blockBytes)
    let end = Int((inspectPartition.firstBlock + inspectPartition.blockCount) * run.blockBytes)
    image = Array(rig.disk[start..<end])
    self.rig = rig
    blockBytes = run.blockBytes
  }

  func open(_ image: [UInt8]) -> KernelDumpInspection? {
    KernelDumpInspection(capacity: UInt64(image.count)) { offset, into in
      guard offset <= UInt64(image.count), UInt64(into.count) <= UInt64(image.count) - offset
      else { return false }
      guard into.count != 0, let base = into.baseAddress else { return true }
      for index in 0..<into.count {
        base.advanced(by: index).storeBytes(of: image[Int(offset) + index], as: UInt8.self)
      }
      return true
    }
  }
}

@Test func inspectionRendersTheStructureOfAValidatedDump() {
  let run = InspectRun()
  guard let inspection = run.open(run.image) else {
    Issue.record("no validated dump")
    return
  }
  let rendered = inspection.renderStructure()
  #expect(
    rendered.contains(
      "kernel-dump architecture=aarch64 block-bytes=512 extents=4 payload-bytes=106442\n"))
  #expect(
    rendered.contains(
      "context image-base=0xffff800000100000 direct-map-base=0xffff900000000000 translation-root=0x40000 monotonic=123456789\n"
    ))
  #expect(rendered.contains("extent 0 base=0x0 bytes=0x1000\n"))
  #expect(rendered.contains("extent 3 base=0x10000 bytes=0x15f90\n"))
  #expect(inspection.header.blockBytes == run.blockBytes)
  #expect(inspection.extents == inspectExtents)
}

@Test func inspectionExtractsExactlyTheMemoryTheDumpHolds() {
  let run = InspectRun()
  guard let inspection = run.open(run.image) else {
    Issue.record("no validated dump")
    return
  }
  // A range inside one extent is the bytes the kernel memory held there.
  guard let rendered = inspection.renderMemory(base: 8192 + 100, count: 32) else {
    Issue.record("no memory rendered")
    return
  }
  let extentBytes = Array(run.rig.memoryBytes(of: inspectExtents[1])[100..<132])
  let first = inspectHex(Array(extentBytes[..<16]))
  let second = inspectHex(Array(extentBytes[16...]))
  #expect(rendered == "0x2064: \(first)\n0x2074: \(second)\n")
}

@Test func inspectionRefusesMemoryTheDumpDoesNotHold() {
  let run = InspectRun()
  guard let inspection = run.open(run.image) else {
    Issue.record("no validated dump")
    return
  }
  // One extent boundary further is memory the dump does not hold.
  #expect(inspection.renderMemory(base: 8192 + 12_345 - 16, count: 32) == nil)
  // Memory no extent covers is not evidence.
  #expect(inspection.renderMemory(base: 4096, count: 16) == nil)
}

@Test func corruptedImageIsNoInspection() {
  let run = InspectRun()
  guard let inspection = run.open(run.image) else {
    Issue.record("no validated dump")
    return
  }
  var image = run.image
  // One payload byte flipped anywhere in the committed image fails the whole
  // dump. Blocks after the committed image are not its bytes.
  let firstPayload = Int(inspection.header.payloadBlock * run.blockBytes)
  image[firstPayload] ^= 0xff
  #expect(run.open(image) == nil)
}

@Test func streamingValidationProvesTheSameDumpAndItsExactLength() {
  let run = InspectRun()
  guard let inspection = run.open(run.image) else {
    Issue.record("no validated dump")
    return
  }
  let evidence = validateKernelDumpEvidence(capacity: UInt64(run.image.count)) {
    $0 < UInt64(run.image.count) ? run.image[Int($0)] : nil
  }
  #expect(evidence?.header.context == inspection.header.context)
  #expect(evidence?.header.blockBytes == inspection.header.blockBytes)
  #expect(evidence?.header.extentCount == inspection.header.extentCount)
  #expect(evidence?.header.payloadBytes == inspection.header.payloadBytes)
  let payloadBlocks = (inspection.header.payloadBytes + run.blockBytes - 1) / run.blockBytes
  let exactBytes = (inspection.header.payloadBlock + payloadBlocks) * run.blockBytes
  #expect(evidence?.bytes == exactBytes)
  #expect(exactBytes < UInt64(run.image.count))

  // Bytes after the committed image are not evidence and are not exported.
  var trailingChanged = run.image
  trailingChanged[trailingChanged.count - 1] ^= 0xff
  let afterTrailingChange = validateKernelDumpEvidence(
    capacity: UInt64(trailingChanged.count)
  ) { $0 < UInt64(trailingChanged.count) ? trailingChanged[Int($0)] : nil }
  #expect(afterTrailingChange?.bytes == exactBytes)

  // The same proof is fail-closed for a torn payload and for unreadable bytes.
  let torn = validateKernelDumpEvidence(capacity: exactBytes - 1) {
    $0 < exactBytes - 1 ? run.image[Int($0)] : nil
  }
  #expect(torn == nil)
  let unreadable = validateKernelDumpEvidence(capacity: UInt64(run.image.count)) { _ in nil }
  #expect(unreadable == nil)
}

@Test func streamingValidationRefusesAPayloadChange() {
  let run = InspectRun()
  guard let inspection = run.open(run.image) else {
    Issue.record("no validated dump")
    return
  }
  var image = run.image
  let firstPayload = Int(inspection.header.payloadBlock * run.blockBytes)
  image[firstPayload] ^= 0x80
  let evidence = validateKernelDumpEvidence(capacity: UInt64(image.count)) {
    $0 < UInt64(image.count) ? image[Int($0)] : nil
  }
  #expect(evidence == nil)
}

@Test func headerOnlyImageIsNoInspection() {
  let run = InspectRun()
  // A committed header without the table and payload behind it is not a
  // whole dump.
  let truncated = Array(run.image[..<Int(run.blockBytes)])
  #expect(run.open(truncated) == nil)
  #expect(
    validateKernelDumpEvidence(capacity: UInt64(truncated.count)) {
      $0 < UInt64(truncated.count) ? truncated[Int($0)] : nil
    } == nil)
}
