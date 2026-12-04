import TarwinDevice
import TarwinGPU
import TarwinGPUMemoryObjects
import TarwinKMetal
import XCTest

final class BufferAccessTests: XCTestCase {
  func testKMetalBufferAccessRightsBridgeToTranslationAndDmaDirections() {
    let readWrite = KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite
    guard let proof = KMetalBufferAccessProof(objectAccess: readWrite) else { return XCTFail() }
    XCTAssertEqual(proof.objectAccess, readWrite)
    XCTAssertTrue(proof.translationAccess.read)
    XCTAssertTrue(proof.translationAccess.write)
    XCTAssertFalse(proof.translationAccess.execute)
    XCTAssertEqual(proof.dmaAccess, .both)

    guard let writeOnly = KMetalBufferAccessProof(objectAccess: KMetalBufferAccess.deviceWrite)
    else { return XCTFail() }
    XCTAssertEqual(writeOnly.dmaAccess, .deviceWrite)

    let executable = KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceExecute
    guard let executableProof = KMetalBufferAccessProof(objectAccess: executable)
    else { return XCTFail() }
    XCTAssertTrue(executableProof.translationAccess.execute)
    XCTAssertEqual(executableProof.dmaAccess, .deviceRead,
      "an executable fetch needs device-read DMA access")

    XCTAssertNil(
      KMetalBufferAccessProof(
        objectAccess: KMetalBufferAccess.deviceWrite | KMetalBufferAccess.deviceExecute),
      "a translation is never both writable and executable")
    XCTAssertNil(
      KMetalBufferAccessProof(objectAccess: KMetalBufferAccess.deviceExecute),
      "KMetal object rights do not admit execution without device-read rights")
    XCTAssertNil(KMetalBufferAccessProof(objectAccess: 0))
    XCTAssertNil(KMetalBufferAccessProof(objectAccess: KMetalBufferAccess.all + 1))
  }

  func testACommandUseNeedsExactlyTheObjectsRights() {
    let admitted = KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceWrite
    guard let proof = KMetalBufferAccessProof(objectAccess: admitted) else { return XCTFail() }
    let read = proof.validateUse(KMetalBufferAccess.deviceRead)
    XCTAssertEqual(read?.read, true)
    XCTAssertEqual(read?.write, false)
    XCTAssertEqual(read?.execute, false)
    XCTAssertNil(proof.validateUse(1 << 20), "an unknown use is not authority")
    XCTAssertNil(
      proof.validateUse(KMetalBufferAccess.deviceWrite | KMetalBufferAccess.deviceExecute),
      "even a subset cannot combine write and execute")
    let executableObject = KMetalBufferAccess.deviceRead | KMetalBufferAccess.deviceExecute
    guard let executableProof = KMetalBufferAccessProof(objectAccess: executableObject)
    else { return XCTFail() }
    XCTAssertNil(
      executableProof.validateUse(KMetalBufferAccess.deviceExecute),
      "the use itself must name the device-read right execution requires")
    let execute = executableProof.validateUse(executableObject)
    XCTAssertEqual(execute?.execute, true)

    let readOnly = KMetalBufferAccessProof(objectAccess: KMetalBufferAccess.deviceRead)
    XCTAssertNil(readOnly?.validateUse(KMetalBufferAccess.deviceWrite))
  }

  func testDmaCoverageTreatsExecuteAsDeviceRead() {
    guard let executeOnly = GpuTranslationAccess(read: false, write: false, execute: true),
      let writeOnly = GpuTranslationAccess(read: false, write: true, execute: false),
      let readWrite = GpuTranslationAccess(read: true, write: true, execute: false)
    else { return XCTFail() }
    XCTAssertTrue(
      KMetalBufferAccessProof.dmaCovers(.deviceRead, translation: executeOnly))
    XCTAssertFalse(
      KMetalBufferAccessProof.dmaCovers(.deviceWrite, translation: executeOnly))
    XCTAssertTrue(
      KMetalBufferAccessProof.dmaCovers(.deviceWrite, translation: writeOnly))
    XCTAssertFalse(
      KMetalBufferAccessProof.dmaCovers(.deviceRead, translation: writeOnly))
    XCTAssertFalse(KMetalBufferAccessProof.dmaCovers(.deviceRead, translation: readWrite))
    XCTAssertTrue(KMetalBufferAccessProof.dmaCovers(.both, translation: readWrite))
    XCTAssertEqual(KMetalBufferAccessProof.dmaAccess(for: executeOnly), .deviceRead)
    XCTAssertEqual(KMetalBufferAccessProof.systemAccess(for: readWrite), .both)
  }
}
