#if os(macOS)
import Darwin
#else
import Glibc
#endif
import Foundation
import XCTest
import TRFS
import TRFSHosted
import TarwinObject
import TarwinLoader
import TarwinLoaderHosted
import TarwindSigning
@testable import TarwindKernel

final class LaunchImageTests: XCTestCase {
  var directory: URL!
  override func setUpWithError() throws {
    directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  }
  override func tearDownWithError() throws { try FileManager.default.removeItem(at: directory) }

  private var diskPath: String { directory.appendingPathComponent("disk").path }

  private func boot() throws -> Tarwind {
    try Tarwind.boot(.init(
      diskPath: diskPath,
      systemImagePath: directory.appendingPathComponent("system").path,
      panicRecordPath: "panic", taskExecutablePath: "task"), host: RecordingHost())
  }

  private func seedVolume(_ files: [(String, Data)]) throws {
    let disk = try HostedTrfsDisk.openData(path: diskPath, blocks: 1 << 16)
    for (name, bytes) in files {
      guard let file = disk.withVolume({ $0.create(1, name: Array(name.utf8), kind: .file) })
      else { return XCTFail("create \(name) failed") }
      var offset = 0
      while offset < bytes.count {
        let chunk = min(4096, bytes.count - offset)
        let slice = bytes[offset..<offset + chunk]
        let ok = slice.withUnsafeBytes { buffer in
          disk.withVolume { volume in volume.writePage(file, index: UInt64(offset / 4096), bytes: buffer) }
        }
        guard ok else { return XCTFail("writePage \(name) at \(offset) failed") }
        offset += chunk
      }
    }
  }

  private func grantNode(
    _ kernel: Tarwind, _ process: TarwindProcessID,
    volume: TarwindVolume, path: String
  ) throws -> UInt64 {
    try XCTUnwrap(kernel.grant(process: process,
      .namespace(volume: volume, path: path, rights: [.transfer, .read, .execute])))
  }

  private func resolve(_ kernel: Tarwind, _ process: TarwindProcessID, _ node: UInt64)
    -> Result<Data, LaunchImageError>?
  {
    kernel.state.lock.withLock {
      guard let record = kernel.state.processes[process] else { return nil }
      switch record.handleReader.pinWithinEpoch(node, kind: TarwinKind.node, need: 0) {
      case .found(let grant):
        let koid = grant.header.pointee.koid
        grant.drop { kernel.state.retired.append($0) }
        guard let ns = record.namespaces[koid] else { return nil }
        return LaunchImage.resolve(state: kernel.state, grant: ns)
      case .invalidHandle: return nil
      case .wrongType: return nil
      case .accessDenied: return nil
      }
    }
  }

  func testResolvesDataVolumeFileBytesExactly() throws {
    let payload = Data((0..<5000).map { UInt8($0 % 251) })
    try seedVolume([("tool", payload)])
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "launcher-test")
    let node = try grantNode(kernel, process, volume: .data, path: "/tool")
    guard case .success(let bytes) = try XCTUnwrap(resolve(kernel, process, node))
    else { return XCTFail("resolution failed") }
    XCTAssertEqual(bytes, payload)
  }

  func testResolutionRejectsAbsentAndDirectory() throws {
    do {
      let disk = try HostedTrfsDisk.openData(path: diskPath, blocks: 1 << 16)
      guard disk.withVolume({ $0.create(1, name: Array("bin".utf8), kind: .directory) }) != nil
      else { return XCTFail("mkdir failed") }
    }
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "launcher-negative")
    let absent = try grantNode(kernel, process, volume: .data, path: "/missing")
    guard case .failure(.notFound) = try XCTUnwrap(resolve(kernel, process, absent))
    else { return XCTFail("absent path must be notFound") }
    let bin = try grantNode(kernel, process, volume: .data, path: "/bin")
    guard case .failure(.notFile) = try XCTUnwrap(resolve(kernel, process, bin))
    else { return XCTFail("directory must be notFile") }
  }

  func testResolvesSharedFolderBytesWithinConfinement() throws {
    let shared = directory.appendingPathComponent("shared")
    try FileManager.default.createDirectory(at: shared, withIntermediateDirectories: true)
    let payload = Data((0..<1000).map { UInt8($0 % 173) })
    try payload.write(to: shared.appendingPathComponent("helper"))
    let kernel = try boot()
    defer { kernel.shutdown() }
    let fd = open(shared.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard fd >= 0 else { return XCTFail("open shared failed") }
    try kernel.shareFolder(name: "drop", directoryFD: fd, readOnly: true)
    close(fd)
    let process = kernel.createKernelProcess(name: "shared-launch")
    let node = try grantNode(kernel, process, volume: .shared("drop"), path: "/helper")
    guard case .success(let bytes) = try XCTUnwrap(resolve(kernel, process, node))
    else { return XCTFail("shared resolution failed") }
    XCTAssertEqual(bytes, payload)
    let outside = try grantNode(kernel, process, volume: .shared("drop"), path: "/outside")
    guard case .failure(.notFound) = try XCTUnwrap(resolve(kernel, process, outside))
    else { return XCTFail("absent shared file must be notFound") }
  }

  private func word<T: FixedWidthInteger>(_ data: Data, _ p: Int, _: T.Type) -> T {
    data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: p, as: T.self)) }
  }

  /// Patch the conformance fixture exactly like SigningTests, then sign it
  /// with the hosted debug keys. Returns nil when the signer is unavailable.
  private func makeSignedImage() throws -> Data? {
    let fixture = try XCTUnwrap(Bundle.module.url(
      forResource: "w1-init", withExtension: "elf", subdirectory: "Fixtures"))
    var image = try Data(contentsOf: fixture)
    let ph = Int(word(image, 32, UInt64.self)), count = Int(word(image, 56, UInt16.self))
    let noteHeader = try XCTUnwrap(stride(from: ph, to: ph + count * 56, by: 56).first {
      word(image, $0, UInt32.self) == 4
    })
    let noteOffset = Int(word(image, noteHeader + 8, UInt64.self))
    let noteSize = Int(word(image, noteHeader + 32, UInt64.self))
    var notes = Data(image[noteOffset..<noteOffset + noteSize])
    var cursor = 0
    while cursor < notes.count {
      if word(notes, cursor + 8, UInt32.self) == 7 {
        notes[cursor + 20] = 0; notes[cursor + 21] = 0
      }
      cursor += 20 + ((Int(word(notes, cursor + 4, UInt32.self)) + 3) & ~3)
    }
    for value: UInt32 in [8, 64, 6] {
      withUnsafeBytes(of: value.littleEndian) { notes.append(contentsOf: $0) }
    }
    notes += Data("Tessera\0".utf8) + Data(repeating: 0, count: 64)
    while !image.count.isMultiple(of: 8) { image.append(0) }
    let newNoteOffset = image.count
    image += notes
    for (p, value) in [(noteHeader + 8, UInt64(newNoteOffset)), (noteHeader + 32, UInt64(notes.count)), (noteHeader + 40, UInt64(notes.count))] {
      withUnsafeBytes(of: value.littleEndian) { image.replaceSubrange(p..<p + 8, with: $0) }
    }
    let sh = Int(word(image, 40, UInt64.self)), shCount = Int(word(image, 60, UInt16.self))
    for h in stride(from: sh, to: sh + shCount * 64, by: 64) where word(image, h + 4, UInt32.self) == 7 {
      for (p, value) in [(h + 24, UInt64(newNoteOffset)), (h + 32, UInt64(notes.count))] {
        withUnsafeBytes(of: value.littleEndian) { image.replaceSubrange(p..<p + 8, with: $0) }
      }
    }
    var sites = 0
    for h in stride(from: ph, to: ph + count * 56, by: 56)
      where word(image, h, UInt32.self) == 1 && word(image, h + 4, UInt32.self) & 1 != 0 {
      let offset = Int(word(image, h + 8, UInt64.self)), size = Int(word(image, h + 32, UInt64.self))
      for p in stride(from: offset, to: offset + size, by: 4) where word(image, p, UInt32.self) == 0xd400_0001 {
        withUnsafeBytes(of: UInt32(0xd503_201f).littleEndian) { image.replaceSubrange(p..<p + 4, with: $0) }
      }
      if sites == 0 {
        for p in [offset + size - 8, offset + size - 4] {
          withUnsafeBytes(of: UInt32(0xd400_0001).littleEndian) { image.replaceSubrange(p..<p + 4, with: $0) }
        }
        sites = 2
      }
    }
    let input = directory.appendingPathComponent("input.elf")
    let output = directory.appendingPathComponent("signed.elf")
    try image.write(to: input)
    let classProducts = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
    let resourceProducts = Bundle.module.bundleURL.deletingLastPathComponent()
    let signer = [classProducts, resourceProducts]
      .map { $0.appendingPathComponent("tarwin-hosted-sign") }
      .first { FileManager.default.isExecutableFile(atPath: $0.path) }
      ?? classProducts.appendingPathComponent("tarwin-hosted-sign")
    let process = Process()
    process.executableURL = signer
    process.arguments = ["--app-id", "org.tessera.conformance.launch-target",
      "--entitlement", "tessera.process.launch", input.path, output.path]
    let pipe = Pipe(); process.standardOutput = pipe; process.standardError = pipe
    try process.run(); process.waitUntilExit()
    guard process.terminationStatus == 0 else {
      XCTFail(String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
      return nil
    }
    return try Data(contentsOf: output)
  }

  func testResolvedSignedImageAdmitsIdentityAndSegments() throws {
    let signed = try XCTUnwrap(makeSignedImage())
    try seedVolume([("helper", signed)])
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "admit-test")
    let node = try grantNode(kernel, process, volume: .data, path: "/helper")
    guard case .success(let bytes) = try XCTUnwrap(resolve(kernel, process, node))
    else { return XCTFail("resolution failed") }
    XCTAssertEqual(bytes, signed)
    guard case .success(let admitted) = LaunchImage.admit(bytes)
    else { return XCTFail("admission failed") }
    XCTAssertEqual(admitted.appID, "org.tessera.conformance.launch-target")
    XCTAssertEqual(admitted.entitlements, ["tessera.process.launch"])
    XCTAssertFalse(admitted.verified.trapRVAs.isEmpty)
    var tampered = bytes
    tampered[0x4000] ^= 1
    guard case .failure(.untrusted) = LaunchImage.admit(tampered)
    else { return XCTFail("tampered bytes must not admit") }
    guard case .failure(.untrusted) = LaunchImage.admit(Data("not an elf".utf8))
    else { return XCTFail("garbage must not admit") }
  }
}
