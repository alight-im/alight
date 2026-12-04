import XCTest
@testable import TarwinLoader

private func withTLSOrder<R>(_ count: Int, _ body: (UnsafeMutableBufferPointer<Int>) -> R) -> R {
  var order = [Int](repeating: 0, count: count)
  return order.withUnsafeMutableBufferPointer { body($0) }
}

final class LoadedTLSTemplateTests: XCTestCase {
  func testUsesRelocatedBytesAndRejectsUnmappedTemplate() throws {
    var file = [UInt8](repeating: 0, count: 8192)
    func put(_ value: UInt64, at: Int, count: Int) {
      for i in 0..<count { file[at + i] = UInt8(truncatingIfNeeded: value >> (8 * i)) }
    }
    put(UInt64(ElfMachine.x64), at: 18, count: 2)
    put(1, at: 64, count: 4)
    put(6, at: 68, count: 4)
    put(4096, at: 72, count: 8)
    put(4096, at: 80, count: 8)
    put(4096, at: 96, count: 8)
    put(4096, at: 104, count: 8)
    put(4096, at: 112, count: 8)
    put(7, at: 120, count: 4)
    put(4104, at: 128, count: 8)
    put(4104, at: 136, count: 8)
    put(8, at: 152, count: 8)
    put(16, at: 160, count: 8)
    put(8, at: 168, count: 8)
    let image = InspectedImage(
      entry: 0, notes: ImageNotes(), programHeaders: 64..<176, loaderRecords: nil)
    var staged = [UInt8](repeating: 0, count: 8192)
    staged[4104..<4112] = [1, 2, 3, 4, 5, 6, 7, 8]
    var block = [UInt8](repeating: 0xa5, count: 20)
    func initialize() throws -> Bool {
      try file.withUnsafeBytes { bytes in
        guard case .template(let template) = try XCTUnwrap(inspectImageTLS(image, file: bytes))
        else { XCTFail("missing TLS template"); return false }
        return staged.withUnsafeBytes { loaded in
          block.withUnsafeMutableBytes {
            initializeTLSBlockFromLoadedImage(
              template, image: image, file: bytes, relocatedImage: loaded, memory: $0)
          }
        }
      }
    }
    XCTAssertTrue(try initialize())
    XCTAssertEqual(block, [1, 2, 3, 4, 5, 6, 7, 8] + [UInt8](repeating: 0, count: 8)
      + [UInt8](repeating: 0xa5, count: 4))
    let originalStaged = staged
    let wrapping = UnsafeRawBufferPointer(start: UnsafeRawPointer(bitPattern: UInt.max - 3), count: 8192)
    XCTAssertNil(inspectImageTLS(image, file: wrapping))
    try file.withUnsafeBytes { bytes in
      guard case .template(let template) = try XCTUnwrap(inspectImageTLS(image, file: bytes))
      else { XCTFail("missing TLS template"); return }
      var destination = [UInt8](repeating: 0xa5, count: 20)
      staged.withUnsafeBytes { loaded in
        destination.withUnsafeMutableBytes { block in
          let destinations = [block]
          destinations.withUnsafeBufferPointer { blocks in
            XCTAssertFalse(withTLSOrder(blocks.count) { order in
              initializeLateTLSBlocks(
                template, image: image, file: wrapping, relocatedImage: loaded,
                destinations: blocks, orderScratch: order)
            })
            XCTAssertFalse(withTLSOrder(blocks.count) { order in
              initializeLateTLSBlocks(
                template, image: image, file: bytes, relocatedImage: wrapping,
                destinations: blocks, orderScratch: order)
            })
          }
        }
      }
      XCTAssertEqual(destination, [UInt8](repeating: 0xa5, count: 20))
    }
    try file.withUnsafeBytes { bytes in
      guard case .template(let template) = try XCTUnwrap(inspectImageTLS(image, file: bytes))
      else { XCTFail("missing TLS template"); return }
      XCTAssertFalse(staged.withUnsafeMutableBytes { loaded in
        initializeTLSBlockFromLoadedImage(
          template, image: image, file: bytes, relocatedImage: UnsafeRawBufferPointer(loaded),
          memory: .init(rebasing: loaded[..<20]))
      })
    }
    XCTAssertEqual(staged, originalStaged)
    let originalFile = file
    try staged.withUnsafeBytes { loaded in
      try file.withUnsafeMutableBytes { bytes in
        let source = UnsafeRawBufferPointer(bytes)
        guard case .template(let template) = try XCTUnwrap(inspectImageTLS(image, file: source))
        else { XCTFail("missing TLS template"); return }
        XCTAssertFalse(initializeTLSBlockFromLoadedImage(
          template, image: image, file: source, relocatedImage: loaded,
          memory: .init(rebasing: bytes[0..<20])))
      }
    }
    XCTAssertEqual(file, originalFile)
    var combined = [UInt8](repeating: 0xa5, count: 32) + staged
    let originalCombined = combined
    var firstLate = [UInt8](repeating: 0xa5, count: 20)
    try file.withUnsafeBytes { bytes in
      guard case .template(let template) = try XCTUnwrap(inspectImageTLS(image, file: bytes))
      else { XCTFail("missing TLS template"); return }
      combined.withUnsafeMutableBytes { shared in
        let loaded = UnsafeRawBufferPointer(rebasing: UnsafeRawBufferPointer(shared)[32...])
        let overlappingTail = UnsafeMutableRawBufferPointer(rebasing: shared[..<4144])
        firstLate.withUnsafeMutableBytes { first in
          let destinations = [first, overlappingTail]
          XCTAssertFalse(destinations.withUnsafeBufferPointer { blocks in
            withTLSOrder(blocks.count) { order in
              initializeLateTLSBlocks(
                template, image: image, file: bytes, relocatedImage: loaded,
                destinations: blocks, orderScratch: order)
            }
          })
        }
      }
    }
    XCTAssertEqual(firstLate, [UInt8](repeating: 0xa5, count: 20))
    XCTAssertEqual(combined, originalCombined)
    var first = [UInt8](repeating: 0xa5, count: 20)
    var second = [UInt8](repeating: 0xa5, count: 20)
    try file.withUnsafeBytes { bytes in
      guard case .template(let template) = try XCTUnwrap(inspectImageTLS(image, file: bytes))
      else { XCTFail("missing TLS template"); return }
      staged.withUnsafeBytes { loaded in
        first.withUnsafeMutableBytes { a in
          second.withUnsafeMutableBytes { b in
            let short = UnsafeMutableRawBufferPointer(rebasing: b[..<15])
            for destinations in [[a, short], [a, a]] {
              XCTAssertFalse(destinations.withUnsafeBufferPointer { blocks in
                withTLSOrder(blocks.count) { order in
                  initializeLateTLSBlocks(
                    template, image: image, file: bytes, relocatedImage: loaded,
                    destinations: blocks, orderScratch: order)
                }
              })
            }
            let imageAlias = [a, UnsafeMutableRawBufferPointer(mutating: loaded)]
            XCTAssertFalse(imageAlias.withUnsafeBufferPointer { blocks in
              withTLSOrder(blocks.count) { order in
                initializeLateTLSBlocks(
                  template, image: image, file: bytes, relocatedImage: loaded,
                  destinations: blocks, orderScratch: order)
              }
            })
            XCTAssertTrue(a.allSatisfy { $0 == 0xa5 })
            XCTAssertTrue(b.allSatisfy { $0 == 0xa5 })
            let destinations = [a, b]
            XCTAssertTrue(destinations.withUnsafeBufferPointer { blocks in
              withTLSOrder(blocks.count) { order in
                initializeLateTLSBlocks(
                  template, image: image, file: bytes, relocatedImage: loaded,
                  destinations: blocks, orderScratch: order)
              }
            })
            XCTAssertFalse(destinations.withUnsafeBufferPointer { blocks in
              withTLSOrder(blocks.count + 1) { order in
                initializeLateTLSBlocks(
                  template, image: image, file: bytes, relocatedImage: loaded,
                  destinations: blocks, orderScratch: order)
              }
            })
            let aliased = UnsafeMutableRawBufferPointer.allocate(byteCount: 64, alignment: 8)
            defer { aliased.deallocate() }
            let aliasedDestination = UnsafeMutableRawBufferPointer(rebasing: aliased[..<20])
            let aliasedOrder = UnsafeMutableBufferPointer(
              start: aliased.baseAddress!.bindMemory(to: Int.self, capacity: 1), count: 1)
            XCTAssertFalse([aliasedDestination].withUnsafeBufferPointer { blocks in
              initializeLateTLSBlocks(
                template, image: image, file: bytes, relocatedImage: loaded,
                destinations: blocks, orderScratch: aliasedOrder)
            })

            // Descending descriptors force the validation to sort: every
            // disjoint block is accepted in any descriptor order.
            var backing = [UInt8](repeating: 0xa5, count: 64 * 20)
            backing.withUnsafeMutableBytes { memory in
              var reversed: [UnsafeMutableRawBufferPointer] = []
              for index in stride(from: 63, through: 0, by: -1) {
                reversed.append(
                  UnsafeMutableRawBufferPointer(rebasing: memory[index * 20..<(index + 1) * 20]))
              }
              XCTAssertTrue(reversed.withUnsafeBufferPointer { blocks in
                withTLSOrder(blocks.count) { order in
                  initializeLateTLSBlocks(
                    template, image: image, file: bytes, relocatedImage: loaded,
                    destinations: blocks, orderScratch: order)
                }
              })
            }
            let initializedBlock = [UInt8]([1, 2, 3, 4, 5, 6, 7, 8])
              + [UInt8](repeating: 0, count: 8) + [UInt8](repeating: 0xa5, count: 4)
            for index in 0..<64 {
              XCTAssertEqual(Array(backing[index * 20..<(index + 1) * 20]), initializedBlock)
            }
          }
        }
      }
    }
    let initialized = [UInt8]([1, 2, 3, 4, 5, 6, 7, 8])
      + [UInt8](repeating: 0, count: 8) + [UInt8](repeating: 0xa5, count: 4)
    XCTAssertEqual(first, initialized)
    XCTAssertEqual(second, initialized)
    block = [UInt8](repeating: 0xa5, count: 20)
    put(4112, at: 128, count: 8)
    file.withUnsafeBytes { bytes in
      XCTAssertNil(inspectImageTLS(image, file: bytes), "file-backed TLS bytes outside their load image")
    }
    XCTAssertEqual(block, [UInt8](repeating: 0xa5, count: 20))
    put(0, at: 152, count: 8)
    XCTAssertTrue(try initialize())
    XCTAssertEqual(block, [UInt8](repeating: 0, count: 16) + [UInt8](repeating: 0xa5, count: 4))
  }
}
