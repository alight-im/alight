import Foundation
import XCTest
import TRFSHosted
import TarwinObject
import TarwinSyscall
@testable import TarwindKernel

final class LaunchArgumentsTests: XCTestCase {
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

  private func executableNode(_ kernel: Tarwind, _ process: TarwindProcessID) throws -> UInt64 {
    try XCTUnwrap(kernel.grant(process: process,
      .namespace(volume: .data, path: "/tool", rights: [.transfer, .read, .execute])))
  }

  private func launchOptions(
    _ buffer: TarwindKernelBuffer, name: String = "child",
    entries: [(UInt32, UInt32, UInt64)] = [], arguments: UInt64 = 0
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
      bytes.storeBytes(of: (UInt64(0) << 32 | UInt64(entries.count)).littleEndian, toByteOffset: 32, as: UInt64.self)
      for (index, entry) in entries.enumerated() {
        let at = 1536 + index * 16
        bytes.storeBytes(of: entry.0.littleEndian, toByteOffset: at, as: UInt32.self)
        bytes.storeBytes(of: entry.1.littleEndian, toByteOffset: at + 4, as: UInt32.self)
        bytes.storeBytes(of: entry.2.littleEndian, toByteOffset: at + 8, as: UInt64.self)
      }
    }
    return options
  }

  /// Write bytes into a freshly created memory object, returning its handle.
  private func memoryObject(
    _ kernel: Tarwind, _ process: TarwindProcessID, contents: [UInt8]
  ) throws -> UInt64 {
    let memory = call(kernel, process, TarwinCall.memoryCreate, [16384, 0]).first
    XCTAssertNotEqual(memory, 0)
    if !contents.isEmpty {
      let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
      buffer.withUnsafeMutableBytes { bytes in
        for i in 0..<contents.count { bytes[i] = contents[i] }
      }
      XCTAssertEqual(call(kernel, process, TarwinCall.memoryWrite,
        [memory, 0, buffer.address, UInt64(contents.count)]).code, 0)
    }
    return memory
  }

  func testCodecRoundTripsLaunchInfo() {
    var info = WireCodec.LaunchInfo()
    info.reason = 2
    info.arguments = ["tool", "--flag", "value with spaces"]
    info.url = "tessera://open/doc"
    info.intent = [1, 2, 3, 250]
    info.locale = "en-US"
    info.workingDirectoryHint = "/home/user"
    let encoded = WireCodec.encodeLaunchInfo(info)
    let decoded = encoded.withUnsafeBytes { WireCodec.decodeLaunchInfo($0) }
    XCTAssertNotNil(decoded)
    XCTAssertEqual(decoded?.reason, 2)
    XCTAssertEqual(decoded?.arguments, ["tool", "--flag", "value with spaces"])
    XCTAssertEqual(decoded?.url, "tessera://open/doc")
    XCTAssertEqual(decoded?.intent, [1, 2, 3, 250])
    XCTAssertEqual(decoded?.locale, "en-US")
    XCTAssertEqual(decoded?.workingDirectoryHint, "/home/user")
    // Empty encoding round-trips as zero values.
    let empty = WireCodec.encodeLaunchInfo(WireCodec.LaunchInfo())
    let zero = empty.withUnsafeBytes { WireCodec.decodeLaunchInfo($0) }
    XCTAssertNotNil(zero)
    XCTAssertEqual(zero?.arguments, [])
    XCTAssertNil(zero?.url)
    XCTAssertNil(zero?.intent)
    XCTAssertNil(zero?.workingDirectoryHint)
    // Truncation anywhere is malformed.
    for cut in [0, 3, 8, encoded.count / 2, encoded.count - 1] where cut < encoded.count {
      let truncated = Array(encoded[..<cut])
      XCTAssertNil(truncated.withUnsafeBytes { WireCodec.decodeLaunchInfo($0) }, "cut \(cut)")
    }
  }

  func testEntitlementSetEncodingIsSorted() {
    let encoded = WireCodec.encodeEntitlementSet(["tessera.zeta", "tessera.alpha", "tessera.mid"])
    // u64 count then elements in sorted order: alpha first.
    XCTAssertEqual(encoded[0], 3)
    XCTAssertEqual(encoded[1], 0)
    let alpha = Array("tessera.alpha".utf8)
    XCTAssertEqual(encoded[8], UInt8(alpha.count))
    XCTAssertEqual(Array(encoded[16..<16 + alpha.count]), alpha)
  }

  func testMalformedArgumentsMemoryFailsBeforeSubmission() throws {
    try seedSigned()
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "launch-badargs")
    let node = try executableNode(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let pair = call(kernel, process, TarwinCall.channelCreate, [])
    let garbage = try memoryObject(kernel, process, contents: [UInt8](repeating: 0xff, count: 64))
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let options = launchOptions(buffer, entries: [(9, 0, pair.first)], arguments: garbage)
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [node, options, port, 1]).code, 1)
    // Pre-submission failure: the startup entry survives untouched.
    var kept = false
    kernel.state.lock.withLock {
      let record = kernel.state.processes[process]!
      switch record.handleReader.pinWithinEpoch(pair.first, kind: TarwinKind.channel, need: 0) {
      case .invalidHandle: break
      case .wrongType: break
      case .accessDenied: break
      case .found(let grant):
        kept = true
        grant.drop { kernel.state.retired.append($0) }
      }
    }
    XCTAssertTrue(kept, "malformed arguments must fail before consumption")
  }

  func testValidArgumentsMemoryIsReadNotConsumed() throws {
    try seedSigned()
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "launch-args")
    let node = try executableNode(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let pair = call(kernel, process, TarwinCall.channelCreate, [])
    var info = WireCodec.LaunchInfo()
    info.arguments = ["tool", "run"]
    info.locale = "en"
    let encoded = WireCodec.encodeLaunchInfo(info)
    let argumentsMemory = try memoryObject(kernel, process, contents: encoded)
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    let output = buffer.address + 2048
    let options = launchOptions(buffer, entries: [(9, 0, pair.first)], arguments: argumentsMemory)
    let submitted = call(kernel, process, TarwinCall.processLaunch, [node, options, port, 55])
    XCTAssertEqual(submitted.status, 0)
    // The arguments memory is read, never consumed: the parent keeps it.
    kernel.state.lock.withLock {
      let record = kernel.state.processes[process]!
      switch record.handleReader.pinWithinEpoch(argumentsMemory, kind: TarwinKind.memory, need: 0) {
      case .invalidHandle:
        XCTFail("arguments memory must survive the launch")
      case .wrongType:
        XCTFail("arguments memory must survive the launch")
      case .accessDenied:
        XCTFail("arguments memory must survive the launch")
      case .found(let grant):
        grant.drop { kernel.state.retired.append($0) }
      }
    }
    // Submission happened exactly once — the completion posts through the port.
    let waited = call(kernel, process, TarwinCall.portWait, [port, output, 1, 0])
    XCTAssertEqual(waited.status, 0)
    buffer.withUnsafeMutableBytes { bytes in
      XCTAssertEqual(bytes.loadUnaligned(fromByteOffset: 2048, as: UInt64.self), 55)
    }
  }

  func testCreateMemoryObjectHoldsExactBytes() throws {
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "mint-roundtrip")
    let contents = [UInt8]((0..<300).map { UInt8($0 % 256) })
    try kernel.state.lock.withLock {
      let record = kernel.state.processes[process]!
      let header = try XCTUnwrap(kernel.state.createMemoryObject(
        bytes: contents, owner: process, ownerJob: record.execution.pointee.job.id))
      let koid = header.pointee.koid
      let back = try XCTUnwrap(kernel.state.readMemoryObjectBytes(koid: koid))
      // Page-rounded, zero-padded: the content prefix is exact, the rest zero.
      XCTAssertEqual(Array(back[..<contents.count]), contents)
      XCTAssertEqual(back.count, 16384)
      for i in contents.count..<back.count { XCTAssertEqual(back[i], 0) }
      // Retirement destroys the object exactly once.
      if header.pointee.release() == .destroy { kernel.state.retired.append(header) }
      kernel.state.drainRetired()
      XCTAssertNil(kernel.state.readMemoryObjectBytes(koid: koid))
    }
  }

  func testArgumentsRequiresReadRight() throws {
    try seedSigned()
    let kernel = try boot()
    defer { kernel.shutdown() }
    let process = kernel.createKernelProcess(name: "launch-argtype")
    let node = try executableNode(kernel, process)
    let port = call(kernel, process, TarwinCall.portCreate, [0]).first
    let buffer = try XCTUnwrap(kernel.allocateKernelBuffer(process: process, count: 4096))
    // A channel in the arguments slot is the wrong type.
    let pair = call(kernel, process, TarwinCall.channelCreate, [])
    let options = launchOptions(buffer, arguments: pair.first)
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [node, options, port, 1]).code, 3)
    // A dead handle is invalid.
    let options2 = launchOptions(buffer, arguments: 999999)
    XCTAssertEqual(call(kernel, process, TarwinCall.processLaunch, [node, options2, port, 1]).code, 2)
  }
}
