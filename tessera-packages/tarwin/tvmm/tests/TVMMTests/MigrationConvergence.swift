import Testing

@testable import TVMM

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

private func convergenceNanoseconds() -> UInt64 {
  var time = timespec()
  clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
  return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
}

@Test func migrationDirtyBitmapMergesUnalignedChunksWithoutLosingPages() throws {
  var bitmap = try #require(MigrationDirtyBitmap(pageCount: 130))
  // Bit zero of the chunk is exactly firstPage, so the words cross the
  // cumulative bitmap's own word boundaries: word zero's bits land on
  // pages 3, 5 and 66, word one's low bit on page 67.
  let firstMerge = bitmap.merge(firstPage: 3, words: [0b101 | UInt64(1) << 63, 0b1])
  #expect(firstMerge)
  #expect(bitmap.dirtyPages == 4)
  #expect(bitmap.isDirty(3))
  #expect(!bitmap.isDirty(4))
  #expect(bitmap.isDirty(5))
  #expect(bitmap.isDirty(66))
  #expect(bitmap.isDirty(67))
  #expect(!bitmap.isDirty(68))

  // Re-merging a destructive backend sample is cumulative rather than
  // additive: the same logical page still counts once for the final round.
  let secondMerge = bitmap.merge(firstPage: 0, words: [0b100000, 0b1])
  #expect(secondMerge)
  #expect(bitmap.dirtyPages == 5)
  #expect(bitmap.isDirty(64))

  bitmap.clearAfterAcceptedPass()
  #expect(bitmap.dirtyPages == 0)
  #expect(!bitmap.isDirty(3))
}

@Test func migrationDirtyBitmapRejectsForeignMemoryShapeWithoutAnEffect() throws {
  var bitmap = try #require(MigrationDirtyBitmap(pageCount: 130))
  let pastEnd = bitmap.merge(firstPage: 130, words: [1])
  let overflowing = bitmap.merge(firstPage: 129, words: [0, 0])
  let crossing = bitmap.merge(firstPage: 129, words: [0b10])
  #expect(!pastEnd)
  #expect(!overflowing)
  #expect(!crossing)
  #expect(bitmap.dirtyPages == 0)

  bitmap.markAllDirty()
  #expect(bitmap.dirtyPages == 130)
  #expect(bitmap.isDirty(0))
  #expect(bitmap.isDirty(129))
  #expect(bitmap.words.last == 0b11)
}

@Test func migrationPrecopyControllerConvergesAfterOneCompleteDirtyPass() throws {
  var controller = try #require(
    MigrationPrecopyController(
      pageCount: 8,
      policy: MigrationPrecopyPolicy(passLimit: 4, dirtyPageGoal: 0)))
  var samples: [[UInt64]] = [[0b10], [0]]
  var passWords: [[UInt64]] = []
  var initialCalls = 0

  let outcome = controller.drive(
    sampleDirty: { merge in
      guard !samples.isEmpty else { return false }
      return merge(0, samples.removeFirst())
    },
    beginPrecopy: {
      initialCalls += 1
      return true
    },
    dirtyPass: { words in
      passWords.append(words)
      return true
    })

  #expect(outcome == .success(.init(completedPasses: 1, dirtyPages: 0, converged: true)))
  #expect(initialCalls == 1)
  #expect(passWords == [[0b10]])
  #expect(controller.initialCopyComplete)
  #expect(controller.completedPasses == 1)
}

@Test func migrationPrecopyControllerRetainsAFailedGenerationAcrossRetry() throws {
  var controller = try #require(
    MigrationPrecopyController(
      pageCount: 8,
      policy: MigrationPrecopyPolicy(passLimit: 3, dirtyPageGoal: 0)))
  var acceptPass = false
  var firstSample = true
  var retriedWords: [[UInt64]] = []

  let failed = controller.drive(
    sampleDirty: { merge in
      if firstSample {
        firstSample = false
        return merge(0, [0b1001])
      }
      return merge(0, [0])
    },
    beginPrecopy: { true },
    dirtyPass: { _ in acceptPass })
  #expect(failed == .failure(.dirtyPass))
  #expect(controller.cumulative.dirtyPages == 2)

  acceptPass = true
  var retrySample = true
  let retried = controller.drive(
    sampleDirty: { merge in
      if retrySample {
        retrySample = false
        return merge(0, [0b10])
      }
      return merge(0, [0])
    },
    beginPrecopy: { false },
    dirtyPass: { words in
      retriedWords.append(words)
      return true
    })

  // The retry's sample contributes a newly dirtied page while retaining both
  // pages consumed from the destructive log before the earlier failed pass.
  #expect(retriedWords == [[0b1011]])
  #expect(controller.cumulative.dirtyPages == 0)
  #expect(controller.completedPasses == 1)
  #expect(retried != .failure(.initialCopy))
}

@Test func migrationPrecopyControllerPrimesDirtyLoggingOnlyBeforeTheFirstImageAttempt() throws {
  var controller = try #require(
    MigrationPrecopyController(
      pageCount: 8,
      policy: MigrationPrecopyPolicy(passLimit: 1, dirtyPageGoal: 0)))
  var primeCalls = 0
  var initialAttempts = 0

  let interrupted = controller.drive(
    sampleDirty: { merge in merge(0, [0]) },
    beginPrecopy: {
      initialAttempts += 1
      return false
    },
    dirtyPass: { _ in true },
    beforeInitialCopy: {
      primeCalls += 1
      return true
    })
  #expect(interrupted == .failure(.initialCopy))
  #expect(primeCalls == 1)
  #expect(initialAttempts == 1)
  #expect(controller.initialCopyStarted && !controller.initialCopyComplete)

  // A resumed initial image must not discard dirty evidence for pages the
  // interrupted attempt already copied; the backend is primed exactly once.
  _ = controller.drive(
    sampleDirty: { merge in merge(0, [0]) },
    beginPrecopy: {
      initialAttempts += 1
      return true
    },
    dirtyPass: { _ in true },
    beforeInitialCopy: {
      primeCalls += 1
      return true
    })
  #expect(primeCalls == 1)
  #expect(initialAttempts == 2)

  var refused = try #require(
    MigrationPrecopyController(
      pageCount: 8,
      policy: MigrationPrecopyPolicy(passLimit: 1, dirtyPageGoal: 0)))
  let refusedResult = refused.drive(
    sampleDirty: { merge in merge(0, [0]) },
    beginPrecopy: { true },
    dirtyPass: { _ in true },
    beforeInitialCopy: { false })
  #expect(refusedResult == .failure(.initialCopy))
  #expect(!refused.initialCopyStarted)
}

@Test func migrationPrecopyControllerPassLimitMakesTheFinalRoundOwnDirtyPages() throws {
  var controller = try #require(
    MigrationPrecopyController(
      pageCount: 8,
      policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0)))
  var passCalled = false
  let outcome = controller.drive(
    sampleDirty: { merge in merge(0, [0b110]) },
    beginPrecopy: { true },
    dirtyPass: { _ in
      passCalled = true
      return true
    })

  #expect(!passCalled)
  #expect(outcome == .success(.init(completedPasses: 0, dirtyPages: 2, converged: false)))
}

@Test func migrationPrecopyControllerDirtyLogFailureKeepsPartiallyReadEvidence() throws {
  var controller = try #require(
    MigrationPrecopyController(
      pageCount: 96,
      policy: MigrationPrecopyPolicy(passLimit: 2, dirtyPageGoal: 0)))
  var passWords: [[UInt64]] = []
  var sampleCalls = 0

  let failed = controller.drive(
    sampleDirty: { merge in
      sampleCalls += 1
      guard merge(5, [0b1]) else { return false }
      return false
    },
    beginPrecopy: { true },
    dirtyPass: { words in
      passWords.append(words)
      return true
    })
  #expect(failed == .failure(.dirtyLog))
  #expect(controller.cumulative.isDirty(5))
  #expect(passWords.isEmpty)

  _ = controller.drive(
    sampleDirty: { merge in merge(0, [0]) },
    beginPrecopy: { false },
    dirtyPass: { words in
      passWords.append(words)
      return true
    })
  #expect(sampleCalls == 1)
  #expect(passWords.count == 1)
  #expect(passWords[0][0] == 1 << 5)
}

@Test func migrationPrecopyControllerRetainsDestructiveTerminalEvidenceAcrossFailure() throws {
  var controller = try #require(
    MigrationPrecopyController(
      pageCount: 130,
      policy: MigrationPrecopyPolicy(passLimit: 0, dirtyPageGoal: 0)))

  // The terminal sampler writes directly into the same cumulative generation:
  // an unaligned chunk crosses the controller's word boundary, and a later
  // malformed foreign-shape chunk cannot erase evidence already consumed from
  // the destructive backend log.
  let merged = controller.mergeDestructiveDirty(firstPage: 63, words: [0b101])
  #expect(merged)
  #expect(controller.cumulative.isDirty(63))
  #expect(controller.cumulative.isDirty(65))
  #expect(controller.cumulative.dirtyPages == 2)
  let foreign = controller.mergeDestructiveDirty(firstPage: 129, words: [0b10])
  #expect(!foreign)
  #expect(controller.cumulative.isDirty(63))
  #expect(controller.cumulative.isDirty(65))
  #expect(controller.cumulative.dirtyPages == 2)
}

@Test func migrationPrecopyControllerCostDoesNotGrowWithCompletedPassHistory() throws {
  let pageCount = UInt64(1 << 16)
  var controller = try #require(
    MigrationPrecopyController(
      pageCount: pageCount,
      policy: MigrationPrecopyPolicy(passLimit: 16, dirtyPageGoal: 0)))
  let warmUp = controller.drive(
    sampleDirty: { merge in merge(0, [0]) },
    beginPrecopy: { true },
    dirtyPass: { _ in true })
  #expect(warmUp == .success(.init(completedPasses: 0, dirtyPages: 0, converged: true)))

  let chunks = 15
  let wordsPerChunk = 64
  var sampleIsDirty = true
  var passNumber = 0
  var passCalls = 0

  func sampleSparseDirty(_ merge: (UInt64, [UInt64]) -> Bool) -> Bool {
    // A one-bit sample in every chunk exercises unaligned bit translation at
    // scale while holding only the current 64-word backend chunk.
    for chunk in 0..<chunks {
      var words = [UInt64](repeating: 0, count: wordsPerChunk)
      words[passNumber % wordsPerChunk] = 1
      let firstPage = UInt64(chunk * wordsPerChunk * 64 + 17)
      guard firstPage < pageCount, merge(firstPage, words) else { return false }
    }
    return true
  }

  // Every drive sees one dirty generation, completes one pass and then sees a
  // clean generation. Repeating that behavior measures whether completed-pass
  // history enters the cost of later passes; it must not.
  var times: [UInt64] = []
  for _ in 0..<8 {
    let start = convergenceNanoseconds()
    let result = controller.drive(
      sampleDirty: { merge in
        if sampleIsDirty {
          sampleIsDirty = false
          return sampleSparseDirty(merge)
        }
        sampleIsDirty = true
        return merge(0, [0])
      },
      beginPrecopy: { false },
      dirtyPass: { words in
        passCalls += 1
        passNumber += 1
        #expect(words.count == Int((pageCount - 1) / 64 + 1))
        return true
      })
    times.append(convergenceNanoseconds() - start)
    #expect(result == .success(.init(completedPasses: UInt64(passCalls), dirtyPages: 0, converged: true)))
  }
  print("migration convergence dirty-pass times (ns): \(times)")
  #expect(passCalls == 8)
  let early = times[..<4].sorted()[2]
  let late = times[4...].sorted()[2]
  #expect(late <= max(early * 4, 2_000_000))
}
