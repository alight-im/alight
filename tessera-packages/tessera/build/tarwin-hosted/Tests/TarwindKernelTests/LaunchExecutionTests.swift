import Foundation
import XCTest
import TRFSHosted
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class LaunchExecutionTests: XCTestCase {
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

  /// Write a minimal but admission-valid executable: the fixture bytes are
  /// not signed here, so these tests exercise resolution failure as notFound.
  private func seedExecutable() throws {
    let payload = Data(repeating: 0x5a, count: 8192)
    let disk = try HostedTrfsDisk.openData(path: diskPath, blocks: 1 << 16)
    guard let file = disk.withVolume({ $0.create(1, name: Array("tool".utf8), kind: .file) })
    else { return XCTFail("create failed") }
    for page in 0..<2 {
      let slice = payload[(page * 4096)..<(page * 4096 + 4096)]
      let ok = slice.withUnsafeBytes { buffer in
        disk.withVolume { $0.writePage(file, index: UInt64(page), bytes: buffer) }
      }
      guard ok else { return XCTFail("write failed") }
    }
  }

  private func launchOptions(
    _ buffer: TarwindKernelBuffer, name: String = "child",
    entries: [(UInt32, UInt32, UInt64)] = [], arguments: UInt64 = 0,
    flags: UInt32 = 0, job: UInt64 = 0, stackSize: UInt64 = 0
  ) -> UInt64 {
    let options = buffer.address
    let nameAddress = buffer.address + 1024
    let entriesAddress = buffer.address + 1536
    buffer.withUnsafeMutableBytes { bytes in
      for i in 0..<512 { bytes[i] = 0 }
      let nameBytes = Array(name.utf8)
      for (i, b) in nameBytes.enumerated() { bytes[1024 + i] = b }
      bytes.storeBytes(of: nameAddress.littleEndian, toByteOffset: 0, as: UInt64.self)
      bytes.storeBytes(of: UInt64(nameBytes.count).littleEndian, toByteOffset: 8, as: UInt64.self)
      bytes.storeBytes(of: arguments.littleEndian, toByteOffset: 16, as: UInt64.self)
      bytes.storeBytes(of: entriesAddress.littleEndian, toByteOffset: 24, as: UInt64.self)
      bytes.storeBytes(of: UInt64(entries.count).littleEndian, toByteOffset: 32, as: UInt64.self)
      bytes.storeBytes(of: (UInt64(flags) << 32 | UInt64(entries.count)).littleEndian, toByteOffset: 32, as: UInt64.self)
      bytes.storeBytes(of: job.littleEndian, toByteOffset: 40, as: UInt64.self)
      bytes.storeBytes(of: stackSize.littleEndian, toByteOffset: 48, as: UInt64.self)
      for (index, entry) in entries.enumerated() {
        let at = 1536 + index * 16
        bytes.storeBytes(of: entry.0.littleEndian, toByteOffset: at, as: UInt32.self)
        bytes.storeBytes(of: entry.1.littleEndian, toByteOffset: at + 4, as: UInt32.self)
        bytes.storeBytes(of: entry.2.littleEndian, toByteOffset: at + 8, as: UInt64.self)
      }
    }
    return options
  }

  private func executableNode(_ kernel: Tarwind, _ process: TarwindProcessID) throws -> UInt64 {
    try XCTUnwrap(kernel.grant(process: process,
      .namespace(volume: .data, path: "/tool", rights: [.transfer, .read, .execute])))
  }

  func testLaunchPreflightRejectsBadExecutableAndPort() throws {
    try seedExecutable()
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "launch-preflight")
    let node = try executableNode(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let options = launchOptions(buffer)
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [999999, options, port, 1]).code, 2)
    let channelPair = call(kernel, process, TarwinCall.channelCreate, [])
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [channelPair.first, options, port, 1]).code, 3)
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [node, options, channelPair.first, 1]).code, 3)
    // Valid wire but unsigned bytes: resolution passes, admission fails
    // synchronously as notFound before anything is consumed or submitted.
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [node, options, port, 1]).code, 20)
  }

  func testLaunchRejectsReservedTagAndSkipsConsumption() throws {
    try seedExecutable()
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "launch-tags")
    let node = try executableNode(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let pair = call(kernel, process, TarwinCall.channelCreate, [])
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let options = launchOptions(buffer, entries: [(12, 0, pair.first)])
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [node, options, port, 1]).code, 1)
    var stillValid = false
    kernel.state.lock.withLock {
      let record = kernel.state.processes[process]!
      switch record.handleReader.pinWithinEpoch(pair.first, kind: TarwinKind.channel, need: 0) {
      case .found(let grant): stillValid = true; grant.drop { kernel.state.retired.append($0) }
      case .invalidHandle: break
      case .wrongType: break
      case .accessDenied: break
      }
    }
    XCTAssertTrue(stillValid, "rejected launch must not consume startup entries")
  }

  func testAdmissionFailureIsSynchronousAndKeepsEntries() throws {
    try seedExecutable()
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "launch-unsigned")
    let node = try executableNode(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let pair = call(kernel, process, TarwinCall.channelCreate, [])
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let options = launchOptions(buffer, entries: [(9, 0, pair.first)])
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [node, options, port, 77]).code, 20)
    var kept = false
    kernel.state.lock.withLock {
      let record = kernel.state.processes[process]!
      switch record.handleReader.pinWithinEpoch(pair.first, kind: TarwinKind.channel, need: 0) {
      case .found(let grant): kept = true; grant.drop { kernel.state.retired.append($0) }
      case .invalidHandle: break
      case .wrongType: break
      case .accessDenied: break
      }
    }
    XCTAssertTrue(kept, "a launch that fails before submission must not consume entries")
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

  func testSubmittedLaunchConsumesEntriesAndPostsLaunchCompletion() throws {
    try seedSigned()
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "launch-signed")
    let node = try executableNode(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let pair = call(kernel, process, TarwinCall.channelCreate, [])
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let output = buffer.address + 2048
    let options = launchOptions(buffer, entries: [(9, 0, pair.first)])
    let submitted = call(kernel, process, TarwinCall.processLaunch, [node, options, port, 77])
    XCTAssertEqual(submitted.status, 0)
    // Submission consumed the entry exactly once.
    kernel.state.lock.withLock {
      let record = kernel.state.processes[process]!
      switch record.handleReader.pinWithinEpoch(pair.first, kind: TarwinKind.channel, need: 0) {
      case .invalidHandle: break
      case .wrongType: XCTFail("submitted entry must be consumed")
      case .accessDenied: XCTFail("submitted entry must be consumed")
      case .found(let grant):
        grant.drop { kernel.state.retired.append($0) }
        XCTFail("submitted entry must be consumed")
      }
    }
    // Until platform spawn exists the completion reports the launch failure
    // through spec kind Launch (5), keyed. Error completions carry no
    // half-minted results: both handles and the child id read back zero.
    let waited = call(kernel, process, TarwinCall.portWait, [port, output, 1, 0])
    XCTAssertEqual(waited.status, 0)
    XCTAssertEqual(waited.first, 1)
    buffer.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 2048, as: UInt64.self), 77)
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 2048 + 8, as: UInt32.self), 30)
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 2048 + 24, as: UInt32.self), 5)
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 2048 + 32, as: UInt64.self), 0)
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 2048 + 40, as: UInt64.self), 0)
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 2048 + 48, as: UInt64.self), 0)
    }
  }

  func testJobProcessQuotaFailsBeforeConsumption() throws {
    try seedSigned()
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "launch-quota")
    let node = try executableNode(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let pair = call(kernel, process, TarwinCall.channelCreate, [])
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let options = launchOptions(buffer, entries: [(9, 0, pair.first)])
    kernel.state.lock.withLock {
      if var limits = kernel.state.jobTree.pointee.policy(kernel.state.jobTree.pointee.root) {
        limits.processes = 0
        XCTAssertTrue(kernel.state.jobTree.pointee.tighten(kernel.state.jobTree.pointee.root, to: limits))
      }
    }
    // Child creation is pre-submission validation: quota failure is the
    // synchronous QuotaExceeded (32) and the entries survive untouched.
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [node, options, port, 1]).code, 32)
    var kept = false
    kernel.state.lock.withLock {
      let record = kernel.state.processes[process]!
      switch record.handleReader.pinWithinEpoch(pair.first, kind: TarwinKind.channel, need: 0) {
      case .found(let grant): kept = true; grant.drop { kernel.state.retired.append($0) }
      case .invalidHandle: break
      case .wrongType: break
      case .accessDenied: break
      }
    }
    XCTAssertTrue(kept, "quota failure happens before submission and must not consume entries")
  }

  func testLaunchRequiresEntitlementAndOpenJob() throws {
    try seedExecutable()
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "launch-entitled")
    let node = try executableNode(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let options = launchOptions(buffer)
    kernel.state.lock.withLock {
      kernel.state.processes[process]!.launchEntitlements = []
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [node, options, port, 1]).code, 5)
    kernel.state.lock.withLock {
      kernel.state.processes[process]!.launchEntitlements = ["tessera.process.launch"]
    }
    // Entitled now; unsigned bytes still stop at admission (20), proving the
    // entitlement check itself passed.
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [node, options, port, 1]).code, 20)
    kernel.state.lock.withLock {
      if var limits = kernel.state.jobTree.pointee.policy(kernel.state.jobTree.pointee.root) {
        limits.denials = 1
        XCTAssertTrue(kernel.state.jobTree.pointee.tighten(kernel.state.jobTree.pointee.root, to: limits))
      }
    }
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [node, options, port, 1]).code, 4)
  }
}
