import XCTest

@testable import TarwinLoader

final class RIDLIdentityTests: XCTestCase {
  func testSDKBuffersAreCheckedBeforeReadingOrWriting() throws {
    let uuid: [UInt8] = [0x6f,0x1b,0x36,0xcb,0xca,0x46,0x4e,0xd8,0x98,0x85,0x48,0x6f,0xcc,0xf2,0xa2,0x55]
    let hash: [UInt8] = [
      0x95,0x50,0xfe,0x8c,0xd1,0xb4,0x13,0x27,0x75,0x80,0x27,0xc1,0x26,0x78,0xb5,0x8f,
      0x41,0xf1,0x8a,0x72,0xfe,0x26,0x29,0xb3,0x43,0xcc,0x20,0xc8,0x80,0xef,0x71,0xbc,
    ]
    let symbol = Array("_RIDL110LibTessera14processCurrentF_v6f1b36cbca464ed8".utf8)
    let wrapping = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: 83)
    XCTAssertNil(withW1SDKContract(wrapping) { _ in true })
    XCTAssertFalse(RIDLMetadata(bytes: wrapping).isValid)
    uuid.withUnsafeBytes { id in
      symbol.withUnsafeBytes { name in
        let badUUID = UnsafeRawBufferPointer(start: wrapping.baseAddress, count: 16)
        let badHash = UnsafeRawBufferPointer(start: wrapping.baseAddress, count: 32)
        hash.withUnsafeBytes { digest in
          XCTAssertFalse(EarlyRIDLContract(
            uuid: badUUID, symbol: name, textSHA256: digest, typeTag: 0x8b65_40d3).isW1ProcessCurrent)
          XCTAssertFalse(EarlyRIDLContract(
            uuid: id, symbol: name, textSHA256: badHash, typeTag: 0x8b65_40d3).isW1ProcessCurrent)
        }
      }
    }
    let sdk: [UInt8] = [82,73,68,76,1,0,0,0,10,0,0,0] + Array("LibTessera".utf8)
      + [1,0,0,0] + uuid + [0] + [0,0,0,0] + hash + [0,0,0,0]
    var storage = sdk + [UInt8](repeating: 0xa5, count: 200)
    let before = storage
    storage.withUnsafeMutableBytes { raw in
      let input = UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(raw).prefix(sdk.count))
      XCTAssertNil(debugW1SDKMessage(input, machine: ElfMachine.x64, into: raw))
    }
    XCTAssertEqual(storage, before)
    var output = [UInt8](repeating: 0xa5, count: 256)
    let count = try sdk.withUnsafeBytes { input in
      try output.withUnsafeMutableBytes {
        try XCTUnwrap(debugW1SDKMessage(input, machine: ElfMachine.x64, into: $0))
      }
    }
    XCTAssertGreaterThan(count, sdk.count)
  }

  func testCompleteIdentityRequiredForCurrentAndSupportedABI() {
    let module = Array("LibTessera".utf8)
    let uuid = Array(UInt8(1)...16)
    let old = Array(UInt8(17)...32)
    let prefix: [UInt8] = [82, 73, 68, 76, 1, 0, 0, 0, 10, 0, 0, 0] + module + [2, 0, 0, 0]
    let trailer: [UInt8] =
      [1, 0, 0, 0, 5, 0, 0, 0] + Array("Other".utf8) + old
      + Array(repeating: 0, count: 32) + [1, 0, 0, 0, 1, 0, 0, 0, 70]
    let blob = prefix + uuid + [0] + old + [1] + trailer
    func accepts(_ bytes: [UInt8], _ id: [UInt8] = [], _ name: [UInt8] = []) -> Bool {
      bytes.withUnsafeBytes { b in
        (id.isEmpty ? uuid : id).withUnsafeBytes { u in
          (name.isEmpty ? module : name).withUnsafeBytes { n in
            RIDLMetadata(bytes: b).supports(RIDLIdentity(name: n, uuid: u))
          }
        }
      }
    }
    XCTAssertTrue(accepts(blob))
    XCTAssertTrue(accepts(blob, old))
    XCTAssertFalse(accepts(blob, uuid, Array("Other".utf8)))
    XCTAssertFalse(accepts(blob, Array(repeating: 3, count: 16)))
    XCTAssertFalse(accepts(prefix + uuid + [0] + old + [2] + trailer, old))
    XCTAssertFalse(accepts(prefix + uuid + [0] + old + [0] + trailer))
    XCTAssertFalse(accepts(prefix + uuid + [1] + old + [1] + trailer))
    XCTAssertFalse(accepts(prefix + uuid + [0] + uuid + [1] + trailer))
    XCTAssertFalse(accepts(blob + [0]))
    for n in 0..<blob.count { XCTAssertFalse(accepts(Array(blob.prefix(n)))) }
  }
}
