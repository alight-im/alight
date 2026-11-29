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

  func testResolvedSignedImageAdmitsIdentityAndSegments() throws {
    let signed = try XCTUnwrap(makeSignedLaunchImage(in: directory))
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
