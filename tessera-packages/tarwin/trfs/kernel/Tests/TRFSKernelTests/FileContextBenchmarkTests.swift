import Foundation
import TRFS
import TRFSKernel
import TarwinABI
import TarwinObject
import TarwinSyscall
import XCTest

/// A file call costs what it touches: not more because the directory, the
/// handle table and the file space hold thousands of other things.
final class FileContextBenchmarkTests: XCTestCase {
  private func words(_ values: [UInt64]) -> [UInt8] {
    values.flatMap { value in (0..<8).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) } }
  }

  /// Seconds for `rounds` of lookup, open, write, read, list a page, close,
  /// beside `others` files that are open and looked up.
  private func measure(others: Int, rounds: Int) -> (Double, Double, Double) {
    let host = CallHost(
      objects: others * 2 + 64, handles: others * 2 + 64, blocks: 1 << 20)
    var c = Caller(host)
    let root = c.root()
    for index in 0..<others {
      let name = c.put("other-\(index)", at: 0)
      let made = c.submit(
        TarwinCall.nodeCreate, [root, name, UInt64("other-\(index)".utf8.count), 0, 0, KernelFileSpace.nodeMaximumRights])
      XCTAssertEqual(made.error, 0)
      XCTAssertEqual(c.submit(TarwinCall.fileOpen, [made.result0, 3]).error, 0)
    }
    let name = c.put("target", at: 0)
    XCTAssertEqual(c.submit(TarwinCall.nodeCreate, [root, name, 6, 0, 0, KernelFileSpace.nodeMaximumRights]).error, 0)
    let list = c.put(words([c.address(4096), 4096]), at: 2048)
    var failures = 0
    var start = Date()
    for _ in 0..<rounds {
      let node = c.submit(TarwinCall.nodeLookup, [root, name, 6, .max])
      let file = c.submit(TarwinCall.fileOpen, [node.result0, 3])
      if node.error != 0 || file.error != 0 || !c.close(file.result0) || !c.close(node.result0) {
        failures += 1
      }
    }
    let opens = Date().timeIntervalSince(start)
    let file = c.submit(
      TarwinCall.fileOpen, [c.submit(TarwinCall.nodeLookup, [root, name, 6, .max]).result0, 3])
    start = Date()
    for round in 0..<rounds {
      let offset = UInt64(round % 8) * 4096
      if c.submit(TarwinCall.fileWrite, [file.result0, offset, list, 1]).result0 != 4096
        || c.submit(TarwinCall.fileRead, [file.result0, offset, list, 1]).result0 != 4096
      {
        failures += 1
      }
    }
    let data = Date().timeIntervalSince(start)
    start = Date()
    for _ in 0..<rounds {
      let page = c.submit(TarwinCall.nodeList, [root, 0, c.address(8192), 512])
      if page.error != 0 || page.result0 == 0 { failures += 1 }
    }
    let lists = Date().timeIntervalSince(start)
    XCTAssertEqual(failures, 0)
    return (opens, data, lists)
  }

  func testCallCostsDoNotGrowWithTheNumberOfOtherFiles() {
    // Sixteen times the files, handles and objects: a cost that scanned any
    // of them would grow sixteenfold; the index walk grows by its depth.
    let few = measure(others: 128, rounds: 60)
    let many = measure(others: 2048, rounds: 60)
    print("lookup+open+close \(few.0) \(many.0), write+read \(few.1) \(many.1), list \(few.2) \(many.2)")
    XCTAssertLessThan(many.0, few.0 * 4 + 0.01)
    XCTAssertLessThan(many.1, few.1 * 4 + 0.01)
    XCTAssertLessThan(many.2, few.2 * 4 + 0.01)
  }
}
