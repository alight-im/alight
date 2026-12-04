import Foundation
import XCTest

@testable import TRFS

/// The writer's image read back by the dependency-free Python implementation
/// of the format in external-reference/tools. This is not a host-path or
/// constant test: the checker authenticates the anchors, chain, data
/// references, index shape and index/chain equality of the image produced here.
final class ReferenceLayoutTests: XCTestCase {
  private final class Disk: TrfsMedia {
    var sectors: [Data]
    init(count: Int) { sectors = Array(repeating: Data(count: 4096), count: count) }
    var blocks: UInt64 { UInt64(sectors.count) }
    func read(_ block: UInt64, into output: UnsafeMutableRawBufferPointer) -> Bool {
      guard block < blocks, output.count == 4096 else { return false }
      sectors[Int(block)].copyBytes(to: output)
      return true
    }
    func write(_ block: UInt64, from input: UnsafeRawBufferPointer) -> Bool {
      guard block < blocks, input.count == 4096 else { return false }
      sectors[Int(block)] = Data(input)
      return true
    }
    func flush() -> Bool { true }
  }

  private func python() -> String? {
    if let pinned = ProcessInfo.processInfo.environment["TRFS_XREF_PYTHON"],
      FileManager.default.isExecutableFile(atPath: pinned)
    { return pinned }
    for directory in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
      let candidate = String(directory) + "/python3"
      if FileManager.default.isExecutableFile(atPath: candidate) { return candidate }
    }
    return nil
  }

  private func hex(_ bytes: some Sequence<UInt8>) -> String {
    bytes.map { String(format: "%02x", $0) }.joined()
  }

  private func runChecker(
    python: String, script: String, image: URL, expect: URL, root: String
  ) throws -> (Int32, String) {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: python)
    process.arguments = [script, "check", image.path, "--root", root, "--expect", expect.path]
    let output = Pipe(), error = Pipe()
    process.standardOutput = output
    process.standardError = error
    try process.run()
    let out = output.fileHandleForReading.readDataToEndOfFile()
    let err = error.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(decoding: out + err, as: UTF8.self))
  }

  func testPythonFormatReferenceValidatesAComprehensiveIndexedImage() throws {
    let python = try XCTUnwrap(python(), "python3 is required for the independent format checker")
    let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
    defer { scratch.deallocate() }
    let disk = Disk(count: 512)
    var volume = TrfsVolume(media: disk, scratch: scratch)!
    XCTAssertTrue(volume.formatBlank())

    func bytes(_ string: String) -> [UInt8] { Array(string.utf8) }
    let docs = try XCTUnwrap(volume.create(1, name: bytes("docs"), kind: .directory))
    let report = try XCTUnwrap(volume.create(docs, name: bytes("report.bin"), kind: .file))
    let copy = try XCTUnwrap(volume.create(docs, name: bytes("copy"), kind: .file))
    // Long names fill leaves in a few entries, so this small image crosses
    // leaf splits and has an internal index node whose separators and bounds
    // the Python reader must validate.
    for ordinal in 0..<40 {
      let longName = String(repeating: "x", count: 236) + String(format: "%04d", ordinal)
      XCTAssertNotNil(volume.create(docs, name: bytes(longName), kind: .file))
    }

    let page0 = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 11 &+ 5) })
    XCTAssertTrue(page0.withUnsafeBytes { volume.writePage(report, index: 0, bytes: $0) })
    let tail = Data((0..<1000).map { UInt8(truncatingIfNeeded: $0 &* 3 &+ 1) })
    XCTAssertTrue(tail.withUnsafeBytes { volume.writePage(report, index: 2, bytes: $0) })
    XCTAssertTrue(volume.cloneFile(copy, from: report))
    XCTAssertEqual(volume.resize(report, to: 5000, limit: 1 << 20, isUnmapped: { _ in true }), .ok)
    XCTAssertTrue(volume.moveFile(docs, name: bytes("report.bin"), to: docs, as: bytes("renamed")))
    XCTAssertTrue(volume.unlinkFile(docs, name: bytes("copy")))
    XCTAssertNotNil(volume.reserveExtent(report, sectors: 2))
    XCTAssertNotNil(volume.createSymlink(1, name: bytes("latest"), target: bytes("docs/renamed")))

    let snapshot = try XCTUnwrap(volume.snapshot)
    var root = [UInt8](repeating: 0, count: 32)
    _ = root.withUnsafeMutableBytes { snapshot.digest.encode(into: $0) }
    let image = disk.sectors.reduce(into: Data()) { $0.append($1) }
    let fileBytes = page0 + Data(count: 904)
    let expected: [[String: Any]] = [
      ["path": "docs", "kind": "directory"],
      [
        "path": "docs/renamed", "kind": "file",
        "sha256": hex(TestSHA256.hash(Array(fileBytes))),
      ],
      [
        "path": "latest", "kind": "symlink",
        "sha256": hex(TestSHA256.hash(bytes("docs/renamed"))),
      ],
    ]

    let temporary = FileManager.default.temporaryDirectory
      .appendingPathComponent("trfs-layout-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: temporary) }
    let imageURL = temporary.appendingPathComponent("volume.img")
    let expectURL = temporary.appendingPathComponent("expect.json")
    try image.write(to: imageURL)
    try JSONSerialization.data(withJSONObject: expected).write(to: expectURL)
    let rootHex = hex(root)
    let package = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let script = package.appendingPathComponent("external-reference/tools/xts_ref.py").path

    let good = try runChecker(python: python, script: script, image: imageURL, expect: expectURL, root: rootHex)
    XCTAssertEqual(good.0, 0, good.1)
    XCTAssertTrue(good.1.contains("\"records\""), good.1)

    let wrongRoot = String(repeating: "0", count: 64)
    let bad = try runChecker(python: python, script: script, image: imageURL, expect: expectURL, root: wrongRoot)
    XCTAssertNotEqual(bad.0, 0, "a root the boot set did not pin must not authorize the image")

    // The first transaction's records remain backward references in the
    // selected chain. Flipping one byte must fail their authentication even
    // though the externally pinned head digest is unchanged.
    var corrupted = image
    corrupted[3 * 4096] ^= 1
    let corruptedURL = temporary.appendingPathComponent("corrupted.img")
    try corrupted.write(to: corruptedURL)
    let corrupt = try runChecker(python: python, script: script, image: corruptedURL, expect: expectURL, root: rootHex)
    XCTAssertNotEqual(corrupt.0, 0, "a corrupted chain sector must not authenticate")
  }
}
