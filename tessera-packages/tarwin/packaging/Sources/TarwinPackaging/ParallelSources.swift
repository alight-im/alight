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
// Workers claim source indices dynamically, so one slow train or object does
// not leave the rest of the processor-bound pool idle behind a fixed partition.

/// The shared result slots of one parallel evaluation. Writers own disjoint
/// indices and publish through the lock, so the slots of one evaluation never
/// race; the work itself is sound to run concurrently because every caller
/// contracts it to independent per-source state.
private final class ParallelSourceSlots<T>: @unchecked Sendable {
  var work: (Int) throws -> T
  private var slots: [Result<T, Error>?]
  private var nextIndex = 0
  private var sawFailure = false
  private let lock = NSLock()

  init(count: Int, work: @escaping (Int) throws -> T) {
    self.work = work
    slots = [Result<T, Error>?](repeating: nil, count: count)
  }

  private func claim() -> Int? {
    lock.lock()
    defer { lock.unlock() }
    guard !sawFailure, nextIndex < slots.count else { return nil }
    defer { nextIndex += 1 }
    return nextIndex
  }

  func run() {
    let count = slots.count
    let workers = min(count, ProcessInfo.processInfo.activeProcessorCount)
    DispatchQueue.concurrentPerform(iterations: workers) { _ in
      while let index = self.claim() {
        let result = Result { try self.work(index) }
        self.lock.lock()
        self.slots[index] = result
        if case .failure = result { self.sawFailure = true }
        self.lock.unlock()
      }
    }
  }

  /// Every slot in index order. Indices never started because an earlier
  /// claimed index failed carry `missingResult`; callers use the successful
  /// prefix values for resource cleanup and still receive the lowest real
  /// failure first.
  func orderedResults() -> [Result<T, Error>] {
    slots.map { $0 ?? .failure(ParallelSourceEvaluationError.missingResult) }
  }

  /// The values in index order, or the error of the lowest throwing index,
  /// exactly as sequential evaluation reports it.
  func results() throws -> [T] {
    var values: [T] = []
    var firstError: Error?
    var missingResult = false
    for slot in slots {
      guard let slot else {
        missingResult = true
        continue
      }
      switch slot {
      case .success(let value): values.append(value)
      case .failure(let error): if firstError == nil { firstError = error }
      }
    }
    if let firstError { throw firstError }
    if missingResult { throw ParallelSourceEvaluationError.missingResult }
    return values
  }
}

/// Work whose slot is empty when the evaluation finishes. After a failure
/// this is the deterministic marker for later indices the claim gate never
/// started; without such a failure it is a hard invariant violation rather
/// than an unexamined hole.
enum ParallelSourceEvaluationError: Error {
  case missingResult
}

/// Evaluate `work` once per index in `0..<count`, in parallel across at most
/// the host's processor count when the host has more than one processor and
/// there is more than one index. Indices are claimed dynamically from one
/// monotonic queue, so work size imbalance cannot strand idle workers behind
/// a fixed partition. Every caller contracts `work` to touch only
/// state private to its index: disjoint temporary extractions and disjoint
/// release prefixes of one staging tree. Results return in index order; when
/// more than one index throws, the error of the lowest throwing index is the
/// one reported, exactly as sequential evaluation reports it. A stored failure
/// closes the shared claim gate because later unstarted work cannot supersede
/// it, while work already in flight finishes.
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

/// The non-throwing form of `parallelSourceMap`: every slot in index order so
/// the caller can release resources the successful values hold before it
/// reports the lowest throwing index. Work after a failure is never claimed;
/// such holes carry `missingResult` after the real failure that stopped them.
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

/// The shared result slots, work queue and worker contexts of one contextual
/// parallel evaluation. Workers claim canonical indices dynamically: a slow
/// large object therefore occupies only the worker transferring it, while the
/// remaining workers continue through the canonical queue instead of waiting
/// behind a fixed partition boundary. Claims remain monotonic, so every
/// worker moves forward inside the same slot and release prefix ordering and
/// can still reuse its connection across the objects it claims; result slots
/// are disjoint and are published under the lock.
private final class ParallelContextualSourceSlots<Context, T>: @unchecked Sendable {
  var makeContext: () throws -> Context
  var work: (Context, Int) throws -> T
  private var slots: [Result<T, Error>?]
  private var nextIndex = 0
  private var sawFailure = false
  private var contextErrors: [Error] = []
  private let lock = NSLock()
  private let workerLimit: Int

  init(
    count: Int, workerLimit: Int, makeContext: @escaping () throws -> Context,
    work: @escaping (Context, Int) throws -> T
  ) {
    self.workerLimit = workerLimit
    self.makeContext = makeContext
    self.work = work
    slots = [Result<T, Error>?](repeating: nil, count: count)
  }

  private func claim() -> Int? {
    lock.lock()
    defer { lock.unlock() }
    guard !sawFailure, nextIndex < slots.count else { return nil }
    defer { nextIndex += 1 }
    return nextIndex
  }

  private func store(_ result: Result<T, Error>, at index: Int) {
    lock.lock()
    slots[index] = result
    if case .failure = result { sawFailure = true }
    lock.unlock()
  }

  private func storeContextError(_ error: Error) {
    lock.lock()
    contextErrors.append(error)
    lock.unlock()
  }

  func run() {
    let count = slots.count
    let workers = min(count, workerLimit)
    DispatchQueue.concurrentPerform(iterations: workers) { _ in
      let context: Context
      do {
        context = try self.makeContext()
      } catch {
        // A worker context is parallelism capacity, not semantic input. The
        // remaining workers can still drain the shared queue; the failure is
        // retained so it becomes the operation error if no worker completes
        // the unclaimed indices.
        self.storeContextError(error)
        return
      }
      while let index = self.claim() {
        let result = Result { try self.work(context, index) }
        self.store(result, at: index)
        // A failed transfer may have poisoned this worker's connection. The
        // shared claim gate also closes, so no worker starts a later object
        // that cannot change the sequential first failure; indices already in
        // flight finish and publish their slots.
        if case .failure = result { break }
      }
    }
  }

  /// The values in index order, or the error of the lowest throwing index,
  /// exactly as sequential evaluation reports it. Unclaimed holes cannot
  /// precede a stored failure because claims are monotonic; if they remain
  /// without a work failure, context construction is the only useful error
  /// evidence left.
  func results() throws -> [T] {
    var values: [T] = []
    var firstError: Error?
    var missingResult = false
    for slot in slots {
      guard let slot else {
        missingResult = true
        continue
      }
      switch slot {
      case .success(let value): values.append(value)
      case .failure(let error): if firstError == nil { firstError = error }
      }
    }
    if let firstError { throw firstError }
    if missingResult {
      lock.lock()
      let contextError = contextErrors.first
      lock.unlock()
      if let contextError { throw contextError }
      throw ParallelSourceEvaluationError.missingResult
    }
    return values
  }
}

/// Evaluate `work` once per index in `0..<count`, in parallel across at most
/// the host's processor count, giving each worker one context and a shared
/// dynamically claimed canonical work queue. This is the object-level form of
/// `parallelSourceMap`: many small publication objects may share a kept-open
/// connection inside one worker, while disjoint workers overlap their
/// independent network and storage operations. Dynamic claiming keeps one
/// large object or one long release from leaving the other processors idle
/// behind a fixed partition tail. Results and the first failure remain in
/// exact sequential index order. A stored failure closes the shared claim
/// gate to later unstarted work while work already in flight finishes. Every
/// caller contracts `work` to touch only
/// state belonging to its context or private to its index.
///
/// `workerLimit` is internal test machinery for deterministic scheduling
/// evidence; production callers omit it and receive the host processor bound.
func parallelSourceMapWithContext<Context, T>(
  count: Int,
  workerLimit: Int? = nil,
  makeContext: () throws -> Context,
  work: (Context, Int) throws -> T
) throws -> [T] {
  guard count != 0 else { return [] }
  let parallelism = max(
    1, min(workerLimit ?? ProcessInfo.processInfo.activeProcessorCount, count))
  guard count > 1, parallelism > 1 else {
    let context = try makeContext()
    var values: [T] = []
    values.reserveCapacity(count)
    for index in 0..<count { values.append(try work(context, index)) }
    return values
  }
  return try withoutActuallyEscaping(makeContext) { escapingMakeContext in
    try withoutActuallyEscaping(work) { escapingWork in
      let slots = ParallelContextualSourceSlots(
        count: count, workerLimit: parallelism,
        makeContext: escapingMakeContext, work: escapingWork)
      slots.run()
      return try slots.results()
    }
  }
}
