import Dispatch
import Foundation

// Bounded parallel evaluation of independent release-source work. Staging or
// validating a mirror of many trains extracts and authenticates every package
// on its own bytes, objects and temporary directories, so that work has no
// ordering or sharing between sources; running it one train at a time leaves
// every processor but one idle while release automation waits on gigabytes of
// hashing per train. This helper evaluates one independent work item per
// source, bounded to the host's processor count, and collects results in
// deterministic source order: output bytes, error ordering and reports are
// exactly what the sequential evaluation produced, only the wall time changes.

/// The shared result slots of one parallel evaluation. Writers own disjoint
/// indices and publish through the lock, so the slots of one evaluation never
/// race; the work itself is sound to run concurrently because every caller
/// contracts it to independent per-source state.
private final class ParallelSourceSlots<T>: @unchecked Sendable {
  var work: (Int) throws -> T
  private var slots: [Result<T, Error>?]
  private let lock = NSLock()

  init(count: Int, work: @escaping (Int) throws -> T) {
    self.work = work
    slots = [Result<T, Error>?](repeating: nil, count: count)
  }

  func run() {
    let count = slots.count
    let workers = min(count, ProcessInfo.processInfo.activeProcessorCount)
    DispatchQueue.concurrentPerform(iterations: workers) { worker in
      var index = worker
      while index < count {
        let result = Result { try self.work(index) }
        self.lock.lock()
        self.slots[index] = result
        self.lock.unlock()
        index += workers
      }
    }
  }

  /// Every result in index order, whether or not any index threw.
  func orderedResults() -> [Result<T, Error>] {
    slots.map { $0 ?? .failure(ParallelSourceEvaluationError.missingResult) }
  }

  /// The values in index order, or the error of the lowest throwing index,
  /// exactly as sequential evaluation reports it.
  func results() throws -> [T] {
    var values: [T] = []
    var firstError: Error?
    for slot in slots {
      guard let slot else { continue }
      switch slot {
      case .success(let value): values.append(value)
      case .failure(let error): if firstError == nil { firstError = error }
      }
    }
    if let firstError { throw firstError }
    return values
  }
}

/// A worker that completed without storing its slot, which the stride loop
/// never permits; the case exists so a missing slot is a hard failure rather
/// than an unexamined hole.
enum ParallelSourceEvaluationError: Error {
  case missingResult
}

/// Evaluate `work` once per index in `0..<count`, in parallel across at most
/// the host's processor count when the host has more than one processor and
/// there is more than one index. Every caller contracts `work` to touch only
/// state private to its index: disjoint temporary extractions and disjoint
/// release prefixes of one staging tree. Results return in index order; when
/// more than one index throws, the error of the lowest throwing index is the
/// one reported, exactly as sequential evaluation reports it.
func parallelSourceMap<T>(
  count: Int, work: (Int) throws -> T
) throws -> [T] {
  guard count > 1, ProcessInfo.processInfo.activeProcessorCount > 1 else {
    var values: [T] = []
    values.reserveCapacity(count)
    for index in 0..<count { values.append(try work(index)) }
    return values
  }
  // The evaluation is synchronous: `run` blocks until every worker has
  // stored its slot, so the work closure never outlives this call even
  // though the slot storage must hold it in escaping form. Baking that
  // knowledge in here keeps every caller's non-escaping validation and
  // authentication closures usable directly.
  return try withoutActuallyEscaping(work) { escapingWork in
    let slots = ParallelSourceSlots(count: count, work: escapingWork)
    slots.run()
    return try slots.results()
  }
}

/// The non-throwing form of `parallelSourceMap`: every result in index order
/// so the caller can release resources the successful values hold before it
/// reports the lowest throwing index.
func parallelSourceResults<T>(
  count: Int, work: (Int) throws -> T
) -> [Result<T, Error>] {
  guard count > 1, ProcessInfo.processInfo.activeProcessorCount > 1 else {
    return (0..<count).map { index in Result { try work(index) } }
  }
  return withoutActuallyEscaping(work) { escapingWork in
    let slots = ParallelSourceSlots(count: count, work: escapingWork)
    slots.run()
    return slots.orderedResults()
  }
}
