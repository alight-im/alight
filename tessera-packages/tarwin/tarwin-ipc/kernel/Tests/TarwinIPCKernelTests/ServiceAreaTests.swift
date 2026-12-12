import Foundation
import TarwinIPCKernel
import TarwinObject
import XCTest

final class ServiceAreaTests: XCTestCase {
  /// A control-page layout is accepted when its last stride reaches a complete
  /// message area and refused when any part of that area falls outside the
  /// pinned storage. The exact sizes come from the area type so the test
  /// follows the contract if the layout moves.
  func testControlPageGeometryAdmitsOnlyCompleteFinalAreas() {
    let threadCount = 3
    let pageBytes = 4096
    let pageNames = pageBytes / 8
    let pages = UnsafeMutableRawBufferPointer.allocate(
      byteCount: threadCount * pageBytes, alignment: pageBytes)
    memset(pages.baseAddress!, 0xff, pages.count)
    let threads = UnsafeMutableBufferPointer<KernelServiceThread>.allocate(capacity: threadCount)
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: threadCount * 4)
    var threadsInitialized = false
    defer {
      if threadsInitialized { threads.deinitialize() }
      threads.deallocate()
      grants.deallocate()
      pages.deallocate()
    }

    let byteBase = pages.baseAddress!.advanced(by: KernelServiceAreaLayout.messageBytesOffset)
    let nameBase = UnsafeMutablePointer<UInt64>(
      OpaquePointer(pages.baseAddress!.advanced(by: KernelServiceAreaLayout.messageNamesOffset)))
    let exactBytes = (threadCount - 1) * pageBytes + KernelServiceAreas.areaBytes
    let exactNames = (threadCount - 1) * pageNames + KernelServiceAreas.areaNames

    func make(
      byteCount: Int, nameCount: Int, byteStride: Int = pageBytes,
      nameStride: Int = pageNames, grantCount: Int = threadCount * 4
    ) -> KernelServiceAreas? {
      let result = KernelServiceAreas(
        threads: threads,
        bytes: UnsafeMutableRawBufferPointer(start: byteBase, count: byteCount),
        names: UnsafeMutableBufferPointer(start: nameBase, count: nameCount),
        grants: UnsafeMutableBufferPointer(start: grants.baseAddress, count: grantCount),
        byteStride: byteStride, nameStride: nameStride)
      if result != nil { threadsInitialized = true }
      return result
    }

    if make(byteCount: exactBytes - 1, nameCount: exactNames) != nil {
      return XCTFail("a truncated final byte area was accepted")
    }
    if make(byteCount: exactBytes, nameCount: exactNames - 1) != nil {
      return XCTFail("a truncated final handle-name area was accepted")
    }
    if make(byteCount: exactBytes, nameCount: exactNames, byteStride: KernelServiceAreas.areaBytes - 1) != nil {
      return XCTFail("overlapping byte areas were accepted")
    }
    if make(byteCount: exactBytes, nameCount: exactNames, nameStride: KernelServiceAreas.areaNames - 1) != nil {
      return XCTFail("overlapping handle-name areas were accepted")
    }
    if make(byteCount: exactBytes, nameCount: exactNames, grantCount: threadCount * 4 - 1) != nil {
      return XCTFail("insufficient handle transit storage was accepted")
    }

    guard let areas = make(byteCount: exactBytes, nameCount: exactNames) else {
      return XCTFail("exactly covered control-page areas were refused")
    }
    _ = areas
    for slot in 0..<threadCount {
      for index in 0..<KernelServiceAreas.areaNames {
        XCTAssertEqual(nameBase[slot * pageNames + index], 0)
      }
    }
  }

  /// The control-page composition derives the byte and name strides from
  /// the page stride itself. It accepts exactly one complete page a thread
  /// and refuses short, misaligned or wrongly sized windows before any
  /// per-thread state is initialized.
  func testControlPageCompositionDerivesAndValidatesExactGeometry() {
    let threadCount = 3
    let pageBytes = 4096
    let exactBytes = threadCount * pageBytes
    let allocation = UnsafeMutableRawBufferPointer.allocate(
      byteCount: exactBytes + 1, alignment: pageBytes)
    memset(allocation.baseAddress!, 0xff, allocation.count)
    let threads = UnsafeMutableBufferPointer<KernelServiceThread>.allocate(capacity: threadCount)
    let grants = UnsafeMutableBufferPointer<ObjectGrant>.allocate(capacity: threadCount * 4)
    var threadsInitialized = false
    defer {
      if threadsInitialized { threads.deinitialize() }
      threads.deallocate()
      grants.deallocate()
      allocation.deallocate()
    }
    let exact = UnsafeMutableRawBufferPointer(
      start: allocation.baseAddress!, count: exactBytes)

    func make(
      pages: UnsafeMutableRawBufferPointer, pageBytes stride: Int
    ) -> KernelServiceAreas? {
      let result = KernelServiceAreas(
        threadControlPages: pages, pageBytes: stride, threads: threads, grants: grants)
      if result != nil { threadsInitialized = true }
      return result
    }

    if make(pages: exact, pageBytes: KernelServiceAreaLayout.endOffset - 8) != nil {
      return XCTFail("a control-page stride too short for the message area was accepted")
    }
    if make(pages: exact, pageBytes: KernelServiceAreaLayout.endOffset + 1) != nil {
      return XCTFail("a control-page stride that misaligns handle names was accepted")
    }
    if make(
      pages: UnsafeMutableRawBufferPointer(start: exact.baseAddress, count: exactBytes - pageBytes),
      pageBytes: pageBytes
    ) != nil {
      return XCTFail("a window without one control page per thread was accepted")
    }
    let misaligned = UnsafeMutableRawBufferPointer(
      start: allocation.baseAddress!.advanced(by: 1), count: exactBytes)
    if make(pages: misaligned, pageBytes: pageBytes) != nil {
      return XCTFail("a misaligned control-page window was accepted")
    }

    guard let areas = make(pages: exact, pageBytes: pageBytes) else {
      return XCTFail("an exact consecutive control-page window was refused")
    }
    _ = areas
    for slot in 0..<threadCount {
      let base = slot * pageBytes + KernelServiceAreaLayout.messageNamesOffset
      for index in 0..<KernelServiceAreas.areaNames * 8 {
        XCTAssertEqual(exact[base + index], 0)
      }
    }
  }
}
