import Foundation
import TRFS
import TarwinPanicRecovery
import TarwinUpdate

// Scrubs system images of growing size (`scrubSystemSnapshot`, Tarwin §30.3
// repair) and prints what each cost. A scrub must cost in proportion to what
// the image holds: each directory enumerated once, each page read once. The
// media counts its reads, so the proportion shows without a clock.

final class CountingDisk: TrfsMedia {
  let blocks: UInt64
  var bytes: [UInt8]
  var reads: UInt64 = 0
  /// The highest block written: the image's size, history included.
  var top: UInt64 = 0

  init(blocks: Int) {
    self.blocks = UInt64(blocks)
    bytes = [UInt8](repeating: 0, count: blocks * 4096)
  }

  func read(_ block: UInt64, into: UnsafeMutableRawBufferPointer) -> Bool {
    guard block < blocks, into.count == 4096 else { return false }
    reads += 1
    let start = Int(block) * 4096
    bytes.withUnsafeBytes { into.copyMemory(from: UnsafeRawBufferPointer(rebasing: $0[start..<(start + 4096)])) }
    return true
  }

  func write(_ block: UInt64, from: UnsafeRawBufferPointer) -> Bool {
    guard block < blocks, from.count == 4096 else { return false }
    top = max(top, block)
    let start = Int(block) * 4096
    bytes.withUnsafeMutableBytes {
      UnsafeMutableRawBufferPointer(rebasing: $0[start..<(start + 4096)]).copyMemory(from: from)
    }
    return true
  }

  func flush() -> Bool { true }
}

func fail(_ message: String) -> Never {
  print("tarwin-recovery-bench: \(message)")
  exit(1)
}

func digest256(_ digest: TrfsDigest) -> Digest256 {
  var raw = [UInt8](repeating: 0, count: 32)
  guard raw.withUnsafeMutableBytes({ digest.encode(into: $0) }) else { fail("digest") }
  return raw.withUnsafeBytes { Digest256($0, at: 0) }
}


/// An image of `directories` directories under the root, each holding
/// `files` files of `pages` pages, and its root.
func build(
  directories: Int, files: Int, pages: Int, scratch: UnsafeMutableRawBufferPointer
) -> (CountingDisk, Digest256) {
  let disk = CountingDisk(blocks: 8192 + directories * files * pages * 12)
  guard var volume = TrfsVolume(media: disk, scratch: scratch), volume.formatBlank() else {
    fail("format")
  }
  var content = [UInt8](repeating: 0, count: 4096)
  for directory in 0..<directories {
    guard let parent = volume.create(1, name: Array("d\(directory)".utf8), kind: .directory) else {
      fail("the image does not fit: directory \(directory)")
    }
    for file in 0..<files {
      guard let node = volume.create(parent, name: Array("f\(file)".utf8), kind: .file) else {
        fail("the image does not fit: file \(file) of directory \(directory)")
      }
      for index in 0..<pages {
        for at in 0..<8 { content[at] = UInt8(truncatingIfNeeded: (directory &* 31 &+ file &* 7 &+ index) >> at) }
        guard content.withUnsafeBytes({ volume.writePage(node, index: UInt64(index), bytes: $0) })
        else { fail("the image does not fit: page") }
      }
    }
  }
  guard let head = volume.snapshot else { fail("no snapshot") }
  return (disk, digest256(head.digest))
}

func run() {
  let scratch = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let page = UnsafeMutableRawBufferPointer.allocate(byteCount: 4096, alignment: 8)
  let clock = ContinuousClock()
  print("entries   pages   blocks    sector reads   reads/page   ms       result")
  var perPage: [Double] = []
  for directories in [8, 64, 256] {
    let files = 16
    let pages = 4
    let (disk, root) = build(directories: directories, files: files, pages: pages, scratch: scratch)
    let entries = directories * (files + 1)
    let work = UnsafeMutableBufferPointer<UInt64>.allocate(
      capacity: systemScrubWorkWords(entries: entries + 1))
    defer { work.deallocate() }
    disk.reads = 0
    var result = SystemScrub.damaged
    let took = clock.measure {
      result = scrubSystemSnapshot(media: disk, root: root, scratch: scratch, page: page, work: work)
    }
    guard result == .intact else { fail("an intact image of \(entries) entries scrubbed as \(result)") }
    let total = directories * files * pages
    let ratio = Double(disk.reads) / Double(total)
    perPage.append(ratio)
    let ms = Double(took.components.seconds) * 1000 + Double(took.components.attoseconds) / 1e15
    print("\(entries)\t  \(total)\t  \(disk.top + 1)\t    \(disk.reads)\t   \((ratio * 100).rounded() / 100)\t\((ms * 10).rounded() / 10)\t\(result)")
  }
  // Thirty-two times the image must not cost much more per page than the
  // smallest: tree depth grows with the logarithm, nothing grows with the size.
  guard let first = perPage.first, let last = perPage.last, last <= first * 3 else {
    fail("the cost per page grew with the image: \(perPage)")
  }
  print("cost per page from the smallest image to the largest: x\(((perPage.last! / perPage.first!) * 100).rounded() / 100)")
}

run()
