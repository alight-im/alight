import Foundation
import XCTest
@testable import TarwindKernel

func launchWord<T: FixedWidthInteger>(_ data: Data, _ p: Int, _: T.Type) -> T {
    data.withUnsafeBytes { T(littleEndian: $0.loadUnaligned(fromByteOffset: p, as: T.self)) }
  }

/// Patch the conformance fixture exactly like SigningTests, then sign it
/// with the hosted debug keys. Shared by every launch-path test.
func makeSignedLaunchImage(in directory: URL) throws -> Data? {
    let fixture = try XCTUnwrap(Bundle.module.url(
      forResource: "w1-init", withExtension: "elf", subdirectory: "Fixtures"))
    var image = try Data(contentsOf: fixture)
    let ph = Int(launchWord(image, 32, UInt64.self)), count = Int(launchWord(image, 56, UInt16.self))
    let noteHeader = try XCTUnwrap(stride(from: ph, to: ph + count * 56, by: 56).first {
      launchWord(image, $0, UInt32.self) == 4
    })
    let noteOffset = Int(launchWord(image, noteHeader + 8, UInt64.self))
    let noteSize = Int(launchWord(image, noteHeader + 32, UInt64.self))
    var notes = Data(image[noteOffset..<noteOffset + noteSize])
    var cursor = 0
    while cursor < notes.count {
      if launchWord(notes, cursor + 8, UInt32.self) == 7 {
        notes[cursor + 20] = 0; notes[cursor + 21] = 0
      }
      cursor += 20 + ((Int(launchWord(notes, cursor + 4, UInt32.self)) + 3) & ~3)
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
    let sh = Int(launchWord(image, 40, UInt64.self)), shCount = Int(launchWord(image, 60, UInt16.self))
    for h in stride(from: sh, to: sh + shCount * 64, by: 64) where launchWord(image, h + 4, UInt32.self) == 7 {
      for (p, value) in [(h + 24, UInt64(newNoteOffset)), (h + 32, UInt64(notes.count))] {
        withUnsafeBytes(of: value.littleEndian) { image.replaceSubrange(p..<p + 8, with: $0) }
      }
    }
    var sites = 0
    for h in stride(from: ph, to: ph + count * 56, by: 56)
      where launchWord(image, h, UInt32.self) == 1 && launchWord(image, h + 4, UInt32.self) & 1 != 0 {
      let offset = Int(launchWord(image, h + 8, UInt64.self)), size = Int(launchWord(image, h + 32, UInt64.self))
      for p in stride(from: offset, to: offset + size, by: 4) where launchWord(image, p, UInt32.self) == 0xd400_0001 {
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
    let classProducts = Bundle.module.bundleURL.deletingLastPathComponent()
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

