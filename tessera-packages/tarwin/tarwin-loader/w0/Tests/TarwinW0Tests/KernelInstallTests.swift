import Foundation
import Tarboot
import TarwinBoot
import TarwinLoader
import TarwinW0Verify
import XCTest

private struct W0SlotStore: ConfirmedW0Store {
  var state: ProtectedSlotConfiguration?
  var digest: BlakeCv?
  var version: UInt64
  mutating func read() -> ProtectedSlotConfiguration? { state }
  mutating func write(_ configuration: ProtectedSlotConfiguration) -> Bool { false }
  mutating func confirms(slot: BootSlot, version: UInt64, archiveDigest: BlakeCv) -> Bool {
    slot == .a && version == self.version && digest?.matches(archiveDigest) == true
  }
}

private struct W0CounterPort: TpmPort {
  var bytes = [UInt8](repeating: 0xa5, count: 95)
  var replies: [[UInt8]] = []
  var commands = 0
  func byteCount() -> UInt64 { UInt64(bytes.count) }
  func byteAt(_ offset: UInt64) -> UInt8 { bytes[Int(offset)] }
  mutating func putByte(_ offset: UInt64, value: UInt8) { bytes[Int(offset)] = value }
  mutating func submit(_ size: UInt64) -> UInt64 {
    commands += 1
    guard !replies.isEmpty else { return 0 }
    let reply = replies.removeFirst()
    bytes.replaceSubrange(0..<reply.count, with: reply)
    return UInt64(reply.count)
  }
}

private func checkConfirmedFloor(_ kernel: W0Kernel) {
  XCTAssertEqual(kernel.slot, 0)
  guard kernel.securityVersion > 0 else { return XCTFail("fixture has no incrementable version") }
  let name = (0..<32).map(UInt8.init)
  let pub: [UInt8] = [128,1,0,0,0,62,0,0,0,0,0,14,1,128,240,1,0,11,98,4,0,17,0,0,0,8,0,34,0,11] + name
  func value(_ n: UInt64) -> [UInt8] {
    [128,2,0,0,0,29,0,0,0,0,0,0,0,10,0,8]
      + (0..<8).map { UInt8(truncatingIfNeeded: n >> (56 - 8 * $0)) } + [0,0,1,0,0]
  }
  let increment: [UInt8] = [128,2,0,0,0,19,0,0,0,0,0,0,0,0,0,0,0,0,0]
  let confirmed = SlotState(tries: 0, confirmed: true)
  var store = W0SlotStore(
    state: .init(active: 1, a: confirmed, b: confirmed), digest: nil, version: kernel.securityVersion)
  var port = W0CounterPort()
  name.withUnsafeBytes { nameBytes in
    func advance() -> Bool {
      advanceConfirmedW0SecurityFloor(
        &port, store: &store, kernel: kernel, index: 0x0180_f001, name: nameBytes,
        platformAuthorization: .init(start: nil, count: 0), incrementBudget: 1)
    }
    XCTAssertFalse(advance())
    store.state = .init(active: 0, a: .init(tries: 2, confirmed: false), b: confirmed)
    XCTAssertFalse(advance())
    XCTAssertEqual(port.commands, 0)
    store.state = .init(active: 0, a: confirmed, b: confirmed)
    XCTAssertFalse(advance())
    store.digest = BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0)
    XCTAssertFalse(advance())
    store.digest = kernel.archiveDigest
    store.version = kernel.securityVersion - 1
    XCTAssertFalse(advance())
    XCTAssertEqual(port.commands, 0)
    store.version = kernel.securityVersion
    port.replies = [pub, value(kernel.securityVersion - 1), increment, pub, value(kernel.securityVersion)]
    XCTAssertTrue(advance())
    XCTAssertEqual(port.commands, 5)
    XCTAssertTrue(port.bytes.allSatisfy { $0 == 0 })
  }
}

final class KernelInstallTests: XCTestCase {
  func testInstallW0KernelImageZeroesReservationAndCopiesExactLoads() throws {
    let root = try XCTUnwrap(Bundle.module.resourceURL)
    let archive = try Data(contentsOf: root.appendingPathComponent("SignedAArch64/BOOT.TIR"))
    let signature = try Data(contentsOf: root.appendingPathComponent("SignedAArch64/BOOT.SIG"))
    let key = try Data(contentsOf: root.appendingPathComponent("SignedAArch64/test-enrollment.pub"))
    var hashes = Array(
      repeating: BlakeCv(w0: 0, w1: 0, w2: 0, w3: 0, w4: 0, w5: 0, w6: 0, w7: 0), count: 54)
    var work = [Int32](repeating: 0, count: 2048)
    var message = [UInt8](repeating: 0, count: 1024)
    let policy = W0Policy(
      machine: TarwinLoader.ElfMachine.aarch64, baselineSupported: true, trustedUTC: 1_795_237_613,
      train: (26, 11, 1), tir: (26, 11, 2), addressLimit: 1 << 32, securityFloor: 1,
      slot: 0, debugEmulator: true)

    try archive.withUnsafeBytes { archiveBytes in
      try signature.withUnsafeBytes { signatureBytes in
        try key.withUnsafeBytes { keyBytes in
          try hashes.withUnsafeMutableBufferPointer { hashScratch in
            try work.withUnsafeMutableBufferPointer { polynomials in
              try message.withUnsafeMutableBytes { messageBytes in
                let kernel = try XCTUnwrap(withChainWork({ cw in
                  authorizeQEMUStage0(
                    archive: archiveBytes, signature: signatureBytes, enrollment: keyBytes,
                    policy: policy, hashes: hashScratch, polynomials: polynomials,
                    message: messageBytes, chainWork: cw)
                }))
                checkConfirmedFloor(kernel)
                let physical: UInt64 = 0x4000_0000
                var memory = [UInt8](repeating: 0xa5, count: 1 << 20)
                let entry = try memory.withUnsafeMutableBytes {
                  try XCTUnwrap(installW0KernelImage(kernel, memory: $0, physicalBase: physical))
                }
                XCTAssertEqual(entry, physical + kernel.image.entry)

                var expected = [UInt8](repeating: 0, count: memory.count)
                let file = kernel.bytes
                func u32(_ at: Int) -> UInt32 {
                  UInt32(littleEndian: file.loadUnaligned(fromByteOffset: at, as: UInt32.self))
                }
                func u64(_ at: Int) -> UInt64 {
                  UInt64(littleEndian: file.loadUnaligned(fromByteOffset: at, as: UInt64.self))
                }
                var nonzeroLoads = 0
                for at in stride(
                  from: kernel.image.programHeaders.lowerBound,
                  to: kernel.image.programHeaders.upperBound, by: 56)
                where u32(at) == 1 {
                  XCTAssertTrue(u32(at + 4) == 4 || u32(at + 4) == 5)
                  XCTAssertEqual(u64(at + 32), u64(at + 40))
                  let fileOffset = Int(u64(at + 8))
                  let address = Int(u64(at + 16))
                  let bytes = Int(u64(at + 32))
                  nonzeroLoads += bytes == 0 ? 0 : 1
                  for i in 0..<bytes {
                    expected[address + i] = file[fileOffset + i]
                  }
                }
                XCTAssertGreaterThan(nonzeroLoads, 0)
                XCTAssertEqual(memory, expected)

                var small = [UInt8](repeating: 0xa5, count: 16)
                let smallBefore = small
                XCTAssertNil(small.withUnsafeMutableBytes {
                  installW0KernelImage(kernel, memory: $0, physicalBase: physical)
                })
                XCTAssertEqual(small, smallBefore, "validation failure must precede zeroing")

                var misaligned = [UInt8](repeating: 0xa5, count: 1 << 20)
                let misalignedBefore = misaligned
                XCTAssertNil(misaligned.withUnsafeMutableBytes {
                  installW0KernelImage(kernel, memory: $0, physicalBase: physical + 1)
                })
                XCTAssertEqual(misaligned, misalignedBefore)
              }
            }
          }
        }
      }
    }
  }
}
