import TarwinMM
import Testing

#if canImport(Glibc)
  import Glibc
#elseif canImport(Darwin)
  import Darwin
#endif

@testable import TarwinHV

func pin(_ offset: UInt64, _ length: UInt64) -> UInt64 { return 7 }
func installPage(_ g: UInt64, _ n: UInt64, _ token: UInt64, _ rights: UInt64) -> Bool {
  return token == 7
}
func noRelease(_ token: UInt64) {}
func yesRange(_ start: UInt64, _ n: UInt64) -> Bool { return true }
func noRange(_ start: UInt64, _ n: UInt64) -> Bool { return false }
func reserve(_ vm: UInt64, _ slot: UInt64) -> UInt64 { return 9 }
func okStep(_ token: UInt64) -> Bool { return token == 9 }
func failStep(_ token: UInt64) -> Bool { return false }

@Test
func quarantineUntilEveryTranslationIsInvalidated() {
  var space = GuestExtent()
  #expect(space.map(0, 0, 4096, 4096, 4096, 4096, 3, 3, pin, installPage, noRelease) == true)
  #expect(space.retire(yesRange, noRange, noRelease) == false)
  #expect(space.pin == 7)
  #expect(space.map(0, 0, 4096, 4096, 4096, 4096, 3, 3, pin, installPage, noRelease) == false)
  #expect(space.retire(noRange, yesRange, noRelease) == true)
  #expect(space.pin == 0)
  var slot = Assignment()
  #expect(
    slot.assign(
      1, 2, false, true, true, true, true, reserve, okStep, okStep, failStep, okStep,
      okStep, failStep, okStep, okStep)
      == HvError.featureUnavailable)
  #expect(slot.state == SlotState.interrupts)
  #expect(slot.release(okStep, failStep, okStep, failStep, okStep) == false)
  #expect(slot.state == SlotState.draining)
  #expect(slot.translations)
  #expect(!slot.interrupts)
  #expect(slot.release(failStep, failStep, failStep, okStep, okStep) == true)
  #expect(slot.state == SlotState.free)
}

@Test
func refusedAssignmentRollsBackBeforeReturning() {
  var slot = Assignment()
  var events: [String] = []
  let answer = slot.assign(
    1, 2, false, true, true, true, true,
    { vm, number in events.append("reserve:\(vm):\(number)"); return 9 },
    { lease in events.append("dma:\(lease)"); return true },
    { lease in events.append("interrupts:\(lease)"); return true },
    { lease in events.append("mmio:\(lease)"); return true },
    { lease in events.append("enable:\(lease)"); return false },
    { lease in events.append("remove-mmio:\(lease)"); return true },
    { lease in events.append("unroute:\(lease)"); return true },
    { lease in events.append("detach-dma:\(lease)"); return true },
    { lease in events.append("reset:\(lease)"); return true })
  #expect(answer == .featureUnavailable)
  #expect(
    events == [
      "reserve:1:2", "dma:9", "interrupts:9", "mmio:9", "enable:9",
      "remove-mmio:9", "unroute:9", "detach-dma:9", "reset:9",
    ])
  #expect(slot.state == .free)
  #expect(slot.lease == 0)
  #expect(!slot.translations && !slot.interrupts && !slot.apertures)
}

nonisolated(unsafe) private var words: [UInt64] = [0, 0]
func word(_ i: UInt64) -> UInt64 { return words[Int(i)] }
func setWord(_ i: UInt64, _ n: UInt64) { words[Int(i)] = n }
func wantThree(_ i: UInt64, _ bits: UInt64) -> Bool { return i == 1 && bits == 3 }
@Test
func dirtyLogClipsTailAndRetainsOnFailedDelivery() {
  var log = DirtyPages(first: 4, pages: 66)
  #expect(log.mark(69, 2, word, setWord) == false)
  #expect(log.mark(67, 3, word, setWord) == true)
  #expect(word(0) == 0x8000_0000_0000_0000)
  #expect(log.collectWord(1, word, noRange, setWord, wantThree) == false)
  #expect(word(1) == 3)
  #expect(log.collectWord(1, word, yesRange, setWord, wantThree) == true)
  #expect(word(1) == 0)
}

@Test
func asynchronousRetirementReleasesOnlyTheExactCompletedShootdownTicket() {
  var space = GuestExtent()
  #expect(space.map(0, 0, 4096, 4096, 4096, 4096, 3, 3, pin, installPage, noRelease))
  var begins = 0
  var detaches = 0
  var releases = 0
  var completion: TranslationShootdownCompletion = .pending(1)
  let first = space.retireAsync(
    detach: { _, _ in
      detaches += 1
      return true
    },
    begin: { _, _ in
      begins += 1
      return .pending(1)
    },
    completion: { completion },
    unpin: { _ in releases += 1 })
  #expect(first == .pending)
  #expect(detaches == 1 && begins == 1 && space.pin == 7 && space.phase == .detached)
  #expect(space.shootdownTicket == 1)

  // A poll of the same ticket neither detaches nor begins again and cannot release.
  let pending = space.retireAsync(
    detach: { _, _ in
      detaches += 1
      return true
    },
    begin: { _, _ in
      begins += 1
      return .pending(3)
    },
    completion: { completion },
    unpin: { _ in releases += 1 })
  #expect(pending == .pending && detaches == 1 && begins == 1 && releases == 0)

  // The exact ticket completes the lifecycle exactly once.
  completion = .complete(1)
  let finished = space.retireAsync(
    detach: { _, _ in true }, begin: { _, _ in .failed }, completion: { completion },
    unpin: { _ in releases += 1 })
  #expect(finished == .complete)
  #expect(releases == 1 && space.pin == 0 && space.phase == .empty)
}

@Test
func asynchronousRetirementMismatchedTicketNeverReleasesBacking() {
  var space = GuestExtent()
  #expect(space.map(0, 0, 4096, 4096, 4096, 4096, 3, 3, pin, installPage, noRelease))
  var releases = 0
  #expect(
    space.retireAsync(
      detach: { _, _ in true }, begin: { _, _ in .pending(1) },
      completion: { .idle }, unpin: { _ in releases += 1 }) == .pending)
  #expect(
    space.retireAsync(
      detach: { _, _ in true }, begin: { _, _ in .failed },
      completion: { .complete(3) }, unpin: { _ in releases += 1 }) == .failed)
  #expect(space.pin == 7 && space.phase == .detached && releases == 0)
}

/// Retirement is a fixed extent state transition plus one coordinator poll:
/// its cost must not grow with the number of prior retirements.
@Test func asynchronousRetirementCostDoesNotGrowWithHistory() {
  func now() -> UInt64 {
    var time = timespec()
    clock_gettime(CLOCK_THREAD_CPUTIME_ID, &time)
    return UInt64(time.tv_sec) &* 1_000_000_000 &+ UInt64(time.tv_nsec)
  }
  var times: [UInt64] = []
  let batch = 2_000
  var retired = 0
  for _ in 0..<8 {
    let started = now()
    for _ in 0..<batch {
      var space = GuestExtent()
      #expect(space.map(0, 0, 4096, 4096, 4096, 4096, 3, 3, pin, installPage, noRelease))
      var completion: TranslationShootdownCompletion = .pending(1)
      let pending = space.retireAsync(
        detach: { _, _ in true }, begin: { _, _ in .pending(1) },
        completion: { completion }, unpin: { _ in })
      completion = .complete(1)
      let finished = space.retireAsync(
        detach: { _, _ in true }, begin: { _, _ in .failed },
        completion: { completion }, unpin: { _ in })
      if pending == .pending && finished == .complete { retired += 1 }
    }
    times.append(now() - started)
  }
  print("guest extent asynchronous retirement batches (ns per \(batch)): \(times)")
  #expect(retired == 8 * batch)
  let early = times[..<4].sorted()[1]
  let late = times[4...].sorted()[1]
  #expect(late <= max(early * 2, 2_000_000))
}
