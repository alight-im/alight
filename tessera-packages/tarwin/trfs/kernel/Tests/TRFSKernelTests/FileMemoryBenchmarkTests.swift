import TRFS
import TRFSKernel
import XCTest

/// Tarwin "Performance comes first": mapping a file, unmapping it, a file
/// call's questions about a file's mappings and the pager's question about
/// a version cost the same however many files are mapped. Each case times
/// the same operations with few and with many mapped versions.
final class FileMemoryBenchmarkTests: XCTestCase {
  private func seconds(_ body: () -> Void) -> Double {
    var best = Double.infinity
    for _ in 0..<5 {
      let start = ContinuousClock.now
      body()
      let took = ContinuousClock.now - start
      best = min(best, Double(took.components.seconds) + Double(took.components.attoseconds) * 1e-18)
    }
    return best
  }

  private func cost(mapped: Int) -> (map: Double, ask: Double, turnover: Double) {
    let rounds = 20_000
    let host = CallHost(versions: mapped + 64)
    let root = host.mounted!.volume.snapshot!
    let table = host.memory
    var held: [FileMemory] = []
    for index in 0..<mapped {
      held.append(
        table.pointee.acquire(
          volume: 9, mount: 3, object: UInt64(1000 + index), root: root, size: 8192,
          writable: index % 4 == 0)!)
    }
    // Map and unmap a file that stays what it is: one shared version.
    let map = seconds {
      for round in 0..<rounds {
        let object = UInt64(1000 + mapped + round % 32)
        let memory = table.pointee.acquire(
          volume: 9, mount: 3, object: object, root: root, size: 4096, writable: false)!
        _ = table.pointee.release(memory.id)
      }
    }
    // What a file call and the pager ask about one file among the mapped.
    let ask = seconds {
      for round in 0..<rounds {
        let object = UInt64(1000 + (round &* 7919) % max(mapped, 1))
        _ = table.pointee.isUnmapped(volume: 9, mount: 3, object: object, above: 0)
        _ = table.pointee.nextWritten(volume: 9, mount: 3, object: object, after: 0)
        _ = table.pointee.version(held[(round &* 7919) % max(mapped, 1)].id)
      }
    }
    // A file that changes between its mappings: a version made and ended.
    let turnover = seconds {
      for round in 0..<rounds {
        let object = UInt64(5_000_000 + round % 32)
        let memory = table.pointee.acquire(
          volume: 9, mount: 3, object: object, root: root, size: 4096, writable: true)!
        table.pointee.changed(volume: 9, mount: 3, object: object)
        _ = table.pointee.release(memory.id)
      }
    }
    for memory in held { _ = table.pointee.release(memory.id) }
    return (map, ask, turnover)
  }

  /// One generation-aware server-version lookup among `mapped` other live
  /// versions. The measured object already has a pre-overflow version, so
  /// acquisition must pass it by without scanning the table.
  private func serverGenerationCost(mapped: Int) -> Double {
    let rounds = 20_000
    let host = CallHost(versions: mapped + 96)
    let table = host.memory
    var held: [FileMemory] = []
    for index in 0..<mapped {
      held.append(
        table.pointee.acquire(
          volume: 11, mount: 3, object: UInt64(1000 + index), root: nil, size: 4096,
          writable: false)!)
    }
    for object in 2_000_000..<2_000_032 {
      let before = table.pointee.acquire(
        volume: 11, mount: 3, object: UInt64(object), root: nil, size: 4096,
        writable: false, coherenceEpoch: 0)!
      _ = table.pointee.release(before.id)
    }
    let result = seconds {
      for round in 0..<rounds {
        let memory = table.pointee.acquire(
          volume: 11, mount: 3, object: UInt64(2_000_000 + round % 32), root: nil,
          size: 4096, writable: false, coherenceEpoch: 1)!
        _ = table.pointee.release(memory.id)
      }
    }
    for memory in held { _ = table.pointee.release(memory.id) }
    return result
  }

  func testCostsDoNotGrowWithTheNumberOfMappedFiles() {
    let few = cost(mapped: 16)
    let many = cost(mapped: 65_536)
    let fewGenerations = serverGenerationCost(mapped: 16)
    let manyGenerations = serverGenerationCost(mapped: 65_536)
    print(
      "file memory, 16 vs 65536 mapped versions (s per 20000): map+unmap \(few.map) \(many.map), "
        + "questions \(few.ask) \(many.ask), version turnover \(few.turnover) \(many.turnover), "
        + "server generation lookup \(fewGenerations) \(manyGenerations)")
    // A scan of the mapped versions would be thousands of times slower.
    XCTAssertLessThan(many.map, few.map * 6 + 0.004)
    XCTAssertLessThan(many.ask, few.ask * 6 + 0.004)
    XCTAssertLessThan(many.turnover, few.turnover * 6 + 0.004)
    XCTAssertLessThan(manyGenerations, fewGenerations * 6 + 0.004)
  }
}
