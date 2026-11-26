#if os(Linux) && arch(x86_64)
import Foundation
import Glibc
import Testing

@testable import TVMM
@testable import TVMMLinux

private func temporaryPmemDirectory() throws -> URL {
  let directory = FileManager.default.temporaryDirectory.appendingPathComponent(
    "tvmm-pmem-\(UUID().uuidString)")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  return directory
}

@Test func persistentMemoryFileKeepsExistingMemoryAndRefusesAnotherSize() throws {
  let directory = try temporaryPmemDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let path = directory.appendingPathComponent("memory").path

  // A new file is made exactly the configured size without allocating its
  // memory in the host file system.
  let created = try #require(PersistentMemoryFile.openBacking(path: path, bytes: 8192))
  var status = stat()
  #expect(fstat(created, &status) == 0 && status.st_size == 8192)
  var byte: UInt8 = 0xa5
  #expect(pwrite(created, &byte, 1, 4097) == 1)
  // While one machine has it, the same memory is not a second machine's.
  #expect(PersistentMemoryFile.openBacking(path: path, bytes: 8192) == nil)
  #expect(close(created) == 0)

  // The same size is the same memory after that machine lets it go: what it
  // held is still there.
  let reopened = try #require(PersistentMemoryFile.openBacking(path: path, bytes: 8192))
  byte = 0
  #expect(pread(reopened, &byte, 1, 4097) == 1 && byte == 0xa5)
  #expect(close(reopened) == 0)

  // Another size is another memory, never a silent truncation of this one.
  #expect(PersistentMemoryFile.openBacking(path: path, bytes: 4096) == nil)

  // An empty file has no memory contents to lose and can become either size.
  let empty = directory.appendingPathComponent("empty").path
  _ = FileManager.default.createFile(atPath: empty, contents: Data())
  let sized = try #require(PersistentMemoryFile.openBacking(path: empty, bytes: 4096))
  #expect(fstat(sized, &status) == 0 && status.st_size == 4096)
  #expect(close(sized) == 0)
  #expect(PersistentMemoryFile.openBacking(path: empty, bytes: 8192) == nil)
}

@Test func persistentMemoryFlushCompletesExactlyOnceAndResetDropsItsGeneration() throws {
  let directory = try temporaryPmemDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let path = directory.appendingPathComponent("memory").path
  // Size the backing and let its probe lock go before mapping it without a
  // machine lock; the device host opened below is the machine that owns it.
  let sized = try #require(PersistentMemoryFile.openBacking(path: path, bytes: 8192))
  #expect(close(sized) == 0)
  let file = open(path, O_RDWR | O_CLOEXEC)
  try #require(file >= 0)
  let backing = mmap(nil, 8192, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0)
  try #require(backing != nil && backing != MAP_FAILED)
  #expect(close(file) == 0)
  defer { munmap(backing, 8192) }

  let ramBase = mmap(nil, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0)
  try #require(ramBase != nil && ramBase != MAP_FAILED)
  defer { munmap(ramBase, 4096) }
  let ram = GuestRam(aperture: GuestAperture(base: 0, length: 4096), base: ramBase!)
  let lane = Lane()
  let port = try #require(
    PersistentMemory(
      path: path, bytes: 8192, base: backing!,
      aperture: GuestAperture(base: 1 << 40, length: 8192), memory: ram, lane: lane,
      deliver: { _, _ in true }))

  backing!.storeBytes(of: 0x5a, toByteOffset: 17, as: UInt8.self)
  #expect(port.beginFlush())
  var completion: PmemFlushCompletion?
  for _ in 0..<1000 {
    if let finished = port.finishFlush() {
      completion = finished
      break
    }
    usleep(1000)
  }
  #expect(completion == .success)
  // One operation has one completion; it cannot be reported twice.
  #expect(port.finishFlush() == nil)

  // A reset ends the device generation that owned an unconsumed completion,
  // waiting for the backing operation rather than dropping or duplicating it.
  #expect(port.beginFlush())
  #expect(lane.serialized { port.reset() })
  #expect(port.finishFlush() == nil)
}

/// The persistent memory's snapshot file (VM-069) through the host backend:
/// capture keeps the backing's exact bytes and holes, and reverting puts
/// the shared memory back as it was captured whatever it held since.
@Test func persistentMemoryIsCapturedAndRevertedThroughItsBacking() throws {
  let directory = try temporaryPmemDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let path = directory.appendingPathComponent("memory").path
  let bytes = 4 * 4096
  let sized = try #require(PersistentMemoryFile.openBacking(path: path, bytes: UInt64(bytes)))
  #expect(close(sized) == 0)
  let file = open(path, O_RDWR | O_CLOEXEC)
  try #require(file >= 0)
  let backing = mmap(nil, bytes, PROT_READ | PROT_WRITE, MAP_SHARED, file, 0)
  try #require(backing != nil && backing != MAP_FAILED)
  #expect(close(file) == 0)
  defer { munmap(backing, bytes) }

  let ramBase = mmap(nil, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0)
  try #require(ramBase != nil && ramBase != MAP_FAILED)
  defer { munmap(ramBase, 4096) }
  let ram = GuestRam(aperture: GuestAperture(base: 0, length: 4096), base: ramBase!)
  let port = try #require(
    PersistentMemory(
      path: path, bytes: UInt64(bytes), base: backing!,
      aperture: GuestAperture(base: 1 << 40, length: UInt64(bytes)), memory: ram, lane: Lane(),
      deliver: { _, _ in true }))
  let volume = try #require(LinuxSnapshotDirectory(path: directory.path))

  backing!.storeBytes(of: 0xa5, toByteOffset: 17, as: UInt8.self)
  backing!.storeBytes(of: 0x5a, toByteOffset: bytes - 19, as: UInt8.self)
  var original = [UInt8](repeating: 0, count: bytes)
  memcpy(&original, backing!, bytes)

  #expect(port.capture(into: volume, as: "kept"))
  var captured = [UInt8](repeating: 0, count: bytes)
  memcpy(&captured, backing!, bytes)
  #expect(volume.read("kept", offset: 0, count: bytes) == captured)
  // The name is new: a capture never replaces one.
  #expect(!port.capture(into: volume, as: "kept"))

  memset(backing!, 0, bytes)
  backing!.storeBytes(of: 0x42, toByteOffset: 4097, as: UInt8.self)
  var moved = [UInt8](repeating: 0, count: bytes)
  memcpy(&moved, backing!, bytes)
  #expect(moved != original)

  #expect(volume.create("other") && volume.resize("other", bytes: UInt64(bytes / 2)))
  #expect(!port.revert(from: volume, name: "other"))
  #expect(!port.revert(from: volume, name: "absent"))
  var unchanged = [UInt8](repeating: 0, count: bytes)
  memcpy(&unchanged, backing!, bytes)
  #expect(unchanged == moved)

  #expect(port.revert(from: volume, name: "kept"))
  var restored = [UInt8](repeating: 0, count: bytes)
  memcpy(&restored, backing!, bytes)
  #expect(restored == original)
}

/// What capturing persistent memory costs follows the data it holds, not
/// the size of the sparse backing. The report is evidence for the clone and
/// data-extent paths rather than a tunable time limit.
@Test func persistentMemoryCaptureBenchmark() throws {
  let directory = try temporaryPmemDirectory()
  defer { try? FileManager.default.removeItem(at: directory) }
  let volume = try #require(LinuxSnapshotDirectory(path: directory.path))
  var report = "pmem capture and revert, sparse data (microseconds):"
  for megabytes in [16, 1024, 65536] {
    let bytes = UInt64(megabytes) << 20
    let path = directory.appendingPathComponent("memory-\(megabytes)").path
    let sized = try #require(PersistentMemoryFile.openBacking(path: path, bytes: bytes))
    #expect(close(sized) == 0)
    let file = open(path, O_RDWR | O_CLOEXEC)
    try #require(file >= 0)
    let backing = mmap(nil, Int(bytes), PROT_READ | PROT_WRITE, MAP_SHARED, file, 0)
    try #require(backing != nil && backing != MAP_FAILED)
    #expect(close(file) == 0)
    let ramBase = mmap(nil, 4096, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0)
    try #require(ramBase != nil && ramBase != MAP_FAILED)
    let ram = GuestRam(aperture: GuestAperture(base: 0, length: 4096), base: ramBase!)
    let port = try #require(
      PersistentMemory(
        path: path, bytes: bytes, base: backing!,
        aperture: GuestAperture(base: 1 << 40, length: bytes), memory: ram, lane: Lane(),
        deliver: { _, _ in true }))
    for offset in [0, bytes / 4, bytes / 2, bytes - 4096] {
      backing!.advanced(by: Int(offset)).storeBytes(of: 0x5a, as: UInt8.self)
    }
    let name = "kept-\(megabytes)"
    let start = ContinuousClock.now
    guard port.capture(into: volume, as: name) else {
      Issue.record("persistent memory was not captured")
      return
    }
    let captured = ContinuousClock.now
    guard port.revert(from: volume, name: name) else {
      Issue.record("persistent memory was not reverted")
      return
    }
    let reverted = ContinuousClock.now
    func microseconds(_ duration: Duration) -> Int64 {
      duration.components.seconds * 1_000_000 + duration.components.attoseconds / 1_000_000_000_000
    }
    report +=
      " \(megabytes) MiB backing: \(microseconds(captured - start)) + \(microseconds(reverted - captured));"
    munmap(backing, Int(bytes))
    munmap(ramBase, 4096)
  }
  print(report)
}
#endif
