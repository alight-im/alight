import Foundation
import TarwinLoader
import TarwinW0Verify
import XCTest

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
      machine: ElfMachine.aarch64, baselineSupported: true, trustedUTC: 1_795_237_613,
      train: (26, 11, 1), tir: (26, 11, 2), addressLimit: 1 << 32, securityFloor: 1,
      slot: 0, debugEmulator: true)

    try archive.withUnsafeBytes { archiveBytes in
      try signature.withUnsafeBytes { signatureBytes in
        try key.withUnsafeBytes { keyBytes in
          try hashes.withUnsafeMutableBufferPointer { hashScratch in
            try work.withUnsafeMutableBufferPointer { polynomials in
              try message.withUnsafeMutableBytes { messageBytes in
                let kernel = try XCTUnwrap(authorizeQEMUStage0(
                  archive: archiveBytes, signature: signatureBytes, enrollment: keyBytes,
                  policy: policy, hashes: hashScratch, polynomials: polynomials,
                  message: messageBytes))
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
