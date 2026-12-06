import Foundation
import TRFS
import TarwinBoot
import TarwinPanic
import TarwinPanicRecovery
import TarwinTrace
import TarwinUpdate

// What `LiveRecoveryProbe/run.sh` loads into the emulated machine and checks
// it against afterwards (decision PN-057): two slot images (A whole, B with a
// damaged file), the device block the probe reads its stores from, a
// committed panic record behind a memory map, each slot's train in the files
// `tarwin-recover` reads, and what the device must hold and export once the
// host is done. The layout is the probe's (`LiveRecoveryProbe/Probe.swift`).

private enum ProbeLayout {
  static let slotA: UInt64 = 0x0800_0000
  static let slotB: UInt64 = 0x1000_0000
  static let device: UInt64 = 0x1800_0000
  static let panic: UInt64 = 0x1900_0000
  static let deviceBytes = 0x10_0000
  static let userData = 0x1_0000
  static let userDataBytes = 4096
  static let map = 0x2_0000
  static let keys = 144
  static let watchdogResetIndication = 176
  static let credential = "correct horse battery staple"
}

private func put(_ value: UInt64, into bytes: inout [UInt8], at: Int) {
  for index in 0..<8 { bytes[at + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
}

private func write(_ bytes: [UInt8], _ directory: URL, _ name: String) {
  do {
    try Data(bytes).write(to: directory.appendingPathComponent(name))
  } catch {
    fail("\(name) could not be written: \(error)")
  }
}

private func read(_ directory: URL, _ name: String) -> [UInt8] {
  guard let data = try? Data(contentsOf: directory.appendingPathComponent(name)) else {
    fail("\(name) could not be read")
  }
  return [UInt8](data)
}

func writeProbeMedia(directory path: String, ramBase: UInt64) {
  let directory = URL(fileURLWithPath: path, isDirectory: true)
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 8192, alignment: 8)
  let forA = makeTrain(directories: 8, slot: .a, scratch: scratch)
  let forB = makeTrain(directories: 8, slot: .b, scratch: scratch)
  let used = (Int(forA.whole.top) + 1) * 4096
  write(Array(forA.volume(damaged: false).bytes[0..<used]), directory, "slot-a.img")
  write(Array(forB.volumeWithADamagedFile().bytes[0..<used]), directory, "slot-b.img")
  write(Array(forA.archive[8..<40]), directory, "root-a")
  write(Array(forB.archive[8..<40]), directory, "root-b")

  for (name, train) in [("train-a", forA), ("train-b", forB)] {
    let folder = directory.appendingPathComponent(name, isDirectory: true)
    try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    for (artifact, file) in [
      (TrainArtifact.manifest, "manifest"), (.signature, "manifest.signature"),
      (.bootSet, "boot-set"), (.bootSetSignature, "boot-set.signature"), (.delta, "system.delta"),
    ] {
      write(train.source.objects[artifact.rawValue] ?? [], folder, file)
    }
  }

  // A committed panic record, as a kernel that locked up left it.
  let capacity = Int(PanicLayout.maxBytes)
  var region = [UInt8](repeating: 0, count: capacity)
  let captured = capturePanic(
    .lockupDetected, BenchStopped(logBytes: 200 << 10), capacity: UInt64(capacity),
    put: { region[Int($0)] = $1 }, persist: {}, mirrorCommitted: { _ in false })
  guard captured == .ramOnly else { fail("the panic record was not captured") }
  write(region, directory, "panic.img")

  var device = [UInt8](repeating: 0, count: ProbeLayout.deviceBytes)
  device.replaceSubrange(0..<8, with: Array("TRCVDEV1".utf8))
  put(UInt64(forA.blocks), into: &device, at: 8)
  // Slot A active and confirmed, B never booted, recovery asked for.
  device.replaceSubrange(16..<22, with: [0, 1, 1, 3, 0, 1])
  let credential = Array(ProbeLayout.credential.utf8)
  put(UInt64(credential.count), into: &device, at: 24)
  device.replaceSubrange(32..<(32 + credential.count), with: credential)
  put(5, into: &device, at: 96)
  let mapEntries = 16
  put(ramBase + ProbeLayout.device + UInt64(ProbeLayout.map), into: &device, at: 104)
  put(UInt64(mapEntries), into: &device, at: 112)
  put(ramBase + ProbeLayout.panic, into: &device, at: 120)
  put(UInt64(ProbeLayout.userData), into: &device, at: 128)
  put(UInt64(ProbeLayout.userDataBytes), into: &device, at: 136)
  for index in 0..<32 { device[ProbeLayout.keys + index] = UInt8(0xa0 + index) }
  // The boot-composition stand-in preserved a positive watchdog-reset
  // indication for this boot; the export must carry exactly that evidence.
  device[ProbeLayout.watchdogResetIndication] = 1
  for index in 0..<ProbeLayout.userDataBytes {
    device[ProbeLayout.userData + index] = UInt8(truncatingIfNeeded: index &* 5 &+ 1)
  }
  for (slot, train) in [(0, forA), (1, forB)] {
    let at = 0x1000 + slot * 0x4000
    put(UInt64(train.archive.count), into: &device, at: at)
    put(UInt64(train.detached.count), into: &device, at: at + 8)
    device.replaceSubrange((at + 16)..<(at + 16 + train.archive.count), with: train.archive)
    let after = at + 16 + train.archive.count
    device.replaceSubrange(after..<(after + train.detached.count), with: train.detached)
  }
  // The memory map: the panic-record extent is its last entry.
  func map(extent: UInt64, others: UInt64) -> [UInt8] {
    var map = [UInt8](repeating: 0, count: mapEntries * 32)
    for index in 0..<mapEntries {
      let last = index == mapEntries - 1
      put(last ? extent : others + UInt64(index) * 0x1000, into: &map, at: index * 32)
      put(last ? UInt64(capacity) : 0x1000, into: &map, at: index * 32 + 8)
      put(last ? 9 : 0, into: &map, at: index * 32 + 16)
    }
    return map
  }
  device.replaceSubrange(
    ProbeLayout.map..<(ProbeLayout.map + mapEntries * 32),
    with: map(extent: ramBase + ProbeLayout.panic, others: ramBase))
  write(device, directory, "device.img")

  // What the device exports of the record: the same source reads the same
  // record out of this host's memory.
  let memory = BenchMemory(region: region)
  memory.map = map(extent: memory.regionBase, others: 0x10_0000)
  var info = emptyBootInfo()
  info.mapAddress = memory.mapBase
  info.mapCount = UInt64(mapEntries)
  info.panicRecord = memory.regionBase
  var source = BootDiagnosticSource(
    info: info, memory: BenchDirectMap(memory: memory), recoveryLog: NoDiagnosticBytes(),
    kernelDump: NoDiagnosticBytes())
  guard let size = source.size(of: .panicRecord) else { fail("the record is not committed") }
  var record = [UInt8](repeating: 0, count: Int(size))
  guard record.withUnsafeMutableBytes({ source.read(.panicRecord, at: 0, into: $0) }) else {
    fail("the record could not be read")
  }
  write(record, directory, "panic-record.expected")
  write(credential, directory, "credential")
  write(Array("not the credential".utf8), directory, "credential.wrong")

  // For the harness: where each file goes and how much of a slot to save.
  let layout = """
    slot_a=\(ramBase + ProbeLayout.slotA)
    slot_b=\(ramBase + ProbeLayout.slotB)
    slot_bytes=\(forA.blocks * 4096)
    device=\(ramBase + ProbeLayout.device)
    device_bytes=\(ProbeLayout.deviceBytes)
    panic=\(ramBase + ProbeLayout.panic)
    train_bytes=\(forA.stagingBytes + forB.stagingBytes)

    """
  write(Array(layout.utf8), directory, "layout")
}

/// Check what the harness saved of the machine's memory: both slots hold
/// the image their train names, and the device block is as `expect` says
/// ("kept": keys, credential and user data untouched; "erased": all gone).
func checkProbeMemory(directory path: String, expect: String) {
  let directory = URL(fileURLWithPath: path, isDirectory: true)
  let sector = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let work = UnsafeMutableBufferPointer<UInt64>.allocate(
    capacity: systemScrubWorkWords(entries: 8 * 17 + 1))
  for slot in ["a", "b"] {
    let saved = read(directory, "saved-slot-\(slot).img")
    let disk = CountingDisk(blocks: saved.count / 4096)
    disk.bytes = saved
    let root = read(directory, "root-\(slot)").withUnsafeBytes { Digest256($0, at: 0) }
    let result = scrubSystemSnapshot(media: disk, root: root, scratch: sector, page: page, work: work)
    guard result == .intact else { fail("slot \(slot.uppercased()) on the device scrubs as \(result)") }
    print("slot \(slot.uppercased()) on the device holds its train's image, intact (\(disk.reads) sector reads)")
  }
  let before = read(directory, "device.img")
  let device = read(directory, "saved-device.img")
  let keys = ProbeLayout.keys..<(ProbeLayout.keys + 32)
  let user = ProbeLayout.userData..<(ProbeLayout.userData + ProbeLayout.userDataBytes)
  let credential = 24..<96
  switch expect {
  case "kept":
    guard device[keys] == before[keys], device[user] == before[user],
      device[credential] == before[credential]
    else { fail("the device's keys, credential or user data changed without an erase") }
    print("the device's keys, credential and user data are untouched")
  case "erased":
    guard device[keys].allSatisfy({ $0 == 0 }), device[user].allSatisfy({ $0 == 0 }),
      device[credential].allSatisfy({ $0 == 0 })
    else { fail("the erase left keys, the credential or user data on the device") }
    print("the device's keys, credential and user data are gone")
  default: fail("probe-check <directory> <kept|erased>")
  }
}
