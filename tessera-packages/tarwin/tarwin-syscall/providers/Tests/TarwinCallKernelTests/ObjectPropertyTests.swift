import Foundation
import TarwinABI
import TarwinCallKernel
import TarwinObject
import TarwinObjectCalls
import TarwinSyscall
import XCTest

/// Object.setName, Object.info and Thread.id over the kernel call context
/// (Tarwin §9.5, §11.3).
final class ObjectPropertyTests: XCTestCase {
  /// An object of another package with one handle in `process`.
  private func install(
    _ host: Host, _ process: UnsafeMutablePointer<ProcessCallState>, kind: UInt32, rights: UInt64
  ) -> (UnsafeMutablePointer<ObjectHeader>, UInt64) {
    let object = UnsafeMutablePointer<ObjectHeader>.allocate(capacity: 1)
    object.initialize(
      to: ObjectHeader(
        source: host.koids.pointee, ownerJob: 1, kind: kind,
        maximumRights: TarwinRights.genericMask)!)
    let machine = Host.Machine(host: host, threadSlot: 0, cpuSlot: 0, objectWait: false)
    let name = process.pointee.withTable(space: UnsafePointer(host.space), machine: machine) {
      table, _ -> UInt64 in
      guard case .installed(let name) = table.install(UnsafePointer(object), rights: rights)
      else { return 0 }
      return name
    }
    XCTAssertNotEqual(name, 0)
    return (object, name)
  }

  private func name(of object: UnsafeMutablePointer<ObjectHeader>) -> String {
    var bytes = [UInt8](repeating: 0, count: 64)
    let count = bytes.withUnsafeMutableBytes { object.pointee.copyDiagnosticName(into: $0) }
    return String(decoding: bytes[..<Int(count)], as: UTF8.self)
  }

  func testSetNameNeedsTheRightAndReadsTheCallersBytes() {
    let host = Host(events: 1)
    let process = host.process(handles: 8)
    let (object, named) = install(
      host, process, kind: TarwinKind.node,
      rights: TarwinRights.setProperty | TarwinRights.duplicate)
    defer { object.deallocate() }
    let (other, unnamed) = install(host, process, kind: TarwinKind.node, rights: TarwinRights.inspect)
    defer { other.deallocate() }
    var kernel = ObjectPropertyCalls(context: host.context(process, thread: 0))

    let text = Array("worker".utf8)
    let address = Host.userBase + 16
    for (index, byte) in text.enumerated() {
      UnsafeMutableRawPointer(host.words).storeBytes(of: byte, toByteOffset: 16 + index, as: UInt8.self)
    }
    XCTAssertEqual(kernel.call(TarwinCall.objectSetName, [named, address, UInt64(text.count)]).status, 0)
    XCTAssertEqual(name(of: object), "worker")

    // Without SetProperty the name is refused and nothing is written.
    let refused = kernel.call(TarwinCall.objectSetName, [unnamed, address, UInt64(text.count)])
    XCTAssertNotEqual(refused.status, 0)
    XCTAssertEqual(name(of: other), "")
    // Bytes the process cannot read are refused with a different status.
    let unreadable = kernel.call(TarwinCall.objectSetName, [named, 0x7000_0000, 4])
    XCTAssertNotEqual(unreadable.status, 0)
    XCTAssertNotEqual(unreadable.status, refused.status)
    XCTAssertEqual(name(of: object), "worker")
    // A name that is not a handle is a third outcome.
    let missing = kernel.call(TarwinCall.objectSetName, [named ^ 0xffff_0000, address, 1])
    XCTAssertNotEqual(missing.status, 0)
    XCTAssertNotEqual(missing.status, refused.status)
  }

  func testInfoGoesToTheOwnerOfTheObjectsType() {
    let host = Host(events: 1)
    let process = host.process(handles: 8)
    let (object, inspectable) = install(
      host, process, kind: TarwinKind.memory, rights: TarwinRights.inspect)
    defer { object.deallocate() }
    let (other, opaque) = install(host, process, kind: TarwinKind.memory, rights: TarwinRights.read)
    defer { other.deallocate() }
    var kernel = ObjectPropertyCalls(context: host.context(process, thread: 0))
    let out = Host.userBase + 256
    let topic = UInt64(TarwinKind.memory)

    let written = kernel.call(TarwinCall.objectInfo, [inspectable, topic, 1, out, 64])
    XCTAssertEqual(written.status, 0)
    XCTAssertEqual(host.words[32], object.pointee.koid)

    host.words[32] = 0
    // A buffer too small for the record reports the size it needs.
    let small = kernel.call(TarwinCall.objectInfo, [inspectable, topic, 1, out, 4])
    XCTAssertNotEqual(small.status, 0)
    XCTAssertEqual(small.detail, written.first)
    // A topic of another type, a version nobody produces, and a handle
    // without Inspect write nothing.
    let foreign = kernel.call(TarwinCall.objectInfo, [inspectable, UInt64(TarwinKind.thread), 1, out, 64])
    let version = kernel.call(TarwinCall.objectInfo, [inspectable, topic, 9, out, 64])
    let denied = kernel.call(TarwinCall.objectInfo, [opaque, topic, 1, out, 64])
    XCTAssertNotEqual(foreign.status, 0)
    XCTAssertEqual(version.status, foreign.status)
    XCTAssertNotEqual(denied.status, 0)
    XCTAssertNotEqual(denied.status, foreign.status)
    XCTAssertEqual(host.words[32], 0)
  }

  func testThreadIdIsTheThreadObjectsKoid() {
    let host = Host(events: 1)
    let process = host.process(handles: 8)
    let (thread, name) = install(host, process, kind: TarwinKind.thread, rights: TarwinRights.inspect)
    defer { thread.deallocate() }
    let (node, wrong) = install(host, process, kind: TarwinKind.node, rights: TarwinRights.inspect)
    defer { node.deallocate() }
    var kernel = ThreadCalls(context: host.context(process, thread: 0))
    let id = kernel.call(TarwinCall.threadId, [name])
    XCTAssertEqual(id.status, 0)
    XCTAssertEqual(id.first, thread.pointee.koid)
    XCTAssertNotEqual(kernel.call(TarwinCall.threadId, [wrong]).status, 0)
  }

  /// Object.setName beside 1,000 and 100,000 other handles in the table.
  func testSetNameBesideManyHandlesBenchmark() {
    var costs: [Double] = []
    for live in [1_000, 100_000] {
      let host = Host(events: 1)
      let process = host.process(handles: live + 8)
      var objects: [UnsafeMutablePointer<ObjectHeader>] = []
      var last: UInt64 = 0
      for _ in 0..<live {
        let (object, name) = install(
          host, process, kind: TarwinKind.node, rights: TarwinRights.setProperty)
        objects.append(object)
        last = name
      }
      defer { for object in objects { object.deallocate() } }
      var kernel = ObjectPropertyCalls(context: host.context(process, thread: 0))
      let rounds = 50_000
      var best = UInt64.max
      for _ in 0..<5 {
        var start = timespec()
        var end = timespec()
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &start)
        for _ in 0..<rounds {
          _ = kernel.call(TarwinCall.objectSetName, [last, Host.userBase, 8])
        }
        clock_gettime(CLOCK_THREAD_CPUTIME_ID, &end)
        best = min(
          best,
          UInt64(end.tv_sec - start.tv_sec) &* 1_000_000_000 &+ UInt64(bitPattern: Int64(end.tv_nsec - start.tv_nsec)))
      }
      costs.append(Double(best) / Double(rounds))
      print("ObjectPropertyTests.setName beside \(live) handles: \(costs.last!) ns per call")
    }
    XCTAssertLessThan(costs[1], costs[0] * 4)
  }
}
