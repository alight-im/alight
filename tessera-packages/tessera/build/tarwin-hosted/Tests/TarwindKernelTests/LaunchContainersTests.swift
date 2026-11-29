import Foundation
import XCTest
import TRFS
import TRFSHosted
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class LaunchContainersTests: XCTestCase {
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

  private func call(_ kernel: Tarwind, _ process: TarwindProcessID,
    _ number: UInt64, _ arguments: [UInt64] = []) -> CallResult {
    var words = arguments
    words.append(contentsOf: repeatElement(0, count: max(0, 6 - words.count)))
    var registers = TarwinCallRegisters(number: number, arguments: CallRegisters(
      words[0], words[1], words[2], words[3], words[4], words[5]))
    guard case .completed(let result) = kernel.gate.call(process: process, registers: &registers)
    else { XCTFail("call unexpectedly blocked"); return CallResult(status: .max) }
    return result
  }

  private func seedSigned() throws {
    let signed = try XCTUnwrap(makeSignedLaunchImage(in: directory))
    let disk = try HostedTrfsDisk.openData(path: diskPath, blocks: 1 << 16)
    guard let file = disk.withVolume({ $0.create(1, name: Array("tool".utf8), kind: .file) })
    else { return XCTFail("create failed") }
    var offset = 0
    while offset < signed.count {
      let chunk = min(4096, signed.count - offset)
      let ok = signed[offset..<offset + chunk].withUnsafeBytes { buffer in
        disk.withVolume { $0.writePage(file, index: UInt64(offset / 4096), bytes: buffer) }
      }
      guard ok else { return XCTFail("write failed at \(offset)") }
      offset += chunk
    }
  }

  private func launchOptions(
    _ buffer: TarwindKernelBuffer, name: String = "child",
    entries: [(UInt32, UInt32, UInt64)] = []
  ) -> UInt64 {
    let nameAddress = buffer.address + 1024
    let entriesAddress = buffer.address + 1536
    buffer.withUnsafeMutableBytes { bytes in
      for i in 0..<512 { bytes[i] = 0 }
      let nameBytes = Array(name.utf8)
      for (i, b) in nameBytes.enumerated() { bytes[1024 + i] = b }
      bytes.storeBytes(of: nameAddress.littleEndian, toByteOffset: 0, as: UInt64.self)
      bytes.storeBytes(of: UInt64(nameBytes.count).littleEndian, toByteOffset: 8, as: UInt64.self)
      bytes.storeBytes(of: entriesAddress.littleEndian, toByteOffset: 24, as: UInt64.self)
      bytes.storeBytes(of: (UInt64(0) << 32 | UInt64(entries.count)).littleEndian, toByteOffset: 32, as: UInt64.self)
      for (index, entry) in entries.enumerated() {
        let at = 1536 + index * 16
        bytes.storeBytes(of: entry.0.littleEndian, toByteOffset: at, as: UInt32.self)
        bytes.storeBytes(of: entry.1.littleEndian, toByteOffset: at + 4, as: UInt32.self)
        bytes.storeBytes(of: entry.2.littleEndian, toByteOffset: at + 8, as: UInt64.self)
      }
    }
    return buffer.address
  }

  private func submitLaunch(_ kernel: Tarwind) throws -> (TarwindProcessID, UInt64) {
    let process = kernel.createKernelProcess(name: "launcher")
    let node = try XCTUnwrap(kernel.grant(process: process,
      .namespace(volume: .data, path: "/tool", rights: [.transfer, .read, .execute])))
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let options = launchOptions(buffer)
    let result = call(kernel, process, TarwinCall.processLaunch, [node, options, port, 7])
    XCTAssertEqual(result.status, 0)
    return (process, port)
  }

  /// Resolve a data-volume path, returning the lookup result.
  private func lookup(_ kernel: Tarwind, _ path: String) -> TrfsLookup? {
    kernel.state.lock.withLock {
      guard let disk = kernel.state.dataVolume else { return nil }
      let components = path.split(separator: "/").map { Array($0.utf8) }
      return disk.withVolume { volume in
        var parent: UInt64 = 1
        var result: TrfsLookup = .absent
        for component in components {
          guard let snapshot = volume.snapshot else { return nil }
          result = volume.lookup(parent, name: component, in: snapshot)
          guard case .directory(let id) = result else { return result }
          parent = id
        }
        return result
      }
    }
  }

  func testLaunchCreatesAppContainers() throws {
    try seedSigned()
    let kernel = try boot()
    defer { kernel.shutdown() }
    _ = try submitLaunch(kernel)
    let root = "/containers/org.tessera.conformance.launch-target"
    for leaf in ["data", "cache", "temp"] {
      guard case .directory = lookup(kernel, "\(root)/\(leaf)") else {
        return XCTFail("container \(leaf) missing on data volume")
      }
    }
  }

  func testContainerMintingIsIdempotentAcrossLaunches() throws {
    try seedSigned()
    let kernel = try boot()
    defer { kernel.shutdown() }
    _ = try submitLaunch(kernel)
    _ = try submitLaunch(kernel)
    let root = "/containers/org.tessera.conformance.launch-target"
    guard case .directory = lookup(kernel, "\(root)/data") else {
      return XCTFail("second launch must reuse the existing container")
    }
  }

  func testChildReceivesContainerNamespaceBindings() throws {
    try seedSigned()
    let kernel = try boot()
    defer { kernel.shutdown() }
    // Unit-level: mint into a freshly created process exactly as assembly
    // does, then inspect the bindings directly. (The integrated child is
    // reaped at termination before any test can observe it.)
    let childID = kernel.createKernelProcess(name: "mint-target")
    try kernel.state.lock.withLock {
      let child = try XCTUnwrap(kernel.state.processes[childID])
      let cells = UnsafeMutableBufferPointer<HandleCell>.allocate(capacity: 16)
      defer { cells.deallocate() }
      guard var staging = HandleTable(storage: cells, salt: 1)
      else { XCTFail("staging table allocation failed"); return }
      let ok = LaunchContainers.mintEntries(
        state: kernel.state, child: child, childID: childID,
        appID: "org.tessera.conformance.launch-target",
        executableVolume: .data, executablePath: "/tool",
        ownerJob: child.execution.pointee.job.id, staging: &staging)
      XCTAssertTrue(ok)
      let bindings = child.namespaces.values.filter { $0.path.hasPrefix("/containers/") }
      XCTAssertEqual(bindings.count, 3)
      XCTAssertTrue(bindings.contains { $0.path.hasSuffix("/data") })
      XCTAssertTrue(bindings.contains { $0.path.hasSuffix("/cache") })
      XCTAssertTrue(bindings.contains { $0.path.hasSuffix("/temp") })
      // The executable sits at the volume root, so its bundle is "/".
      XCTAssertTrue(child.namespaces.values.contains { $0.path == "/" })
      // Five entries minted into staging: three containers, bundle — the
      // data volume ones at full rights, the bundle read-only.
    }
  }


}
