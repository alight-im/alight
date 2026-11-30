@testable import KwiftLogShipping
import Testing

@Suite("HTTP log shipping buffer")
struct HTTPLogShipperTests {
  @Test func aFullBufferDropsTheOldestEntry() {
    let buffer = BoundedLogEntries(limit: 3)
    for index in 1...4 { buffer.append("entry \(index)") }

    #expect(buffer.takeFirst(limit: 3) == ["entry 2", "entry 3", "entry 4"])
  }

  @Test func aFullBufferCountsTheEntryItDropped() {
    let buffer = BoundedLogEntries(limit: 2)
    for index in 1...3 { buffer.append("entry \(index)") }

    #expect(buffer.droppedCount == 1)
  }

  @Test func sustainedOverflowKeepsTheNewestEntriesInOrder() {
    let buffer = BoundedLogEntries(limit: 3)
    for index in 1...100 { buffer.append("entry \(index)") }

    #expect(buffer.takeFirst(limit: 3) == ["entry 98", "entry 99", "entry 100"])
  }

  @Test func takingABatchLeavesLaterEntriesWaiting() {
    let buffer = BoundedLogEntries(limit: 4)
    for index in 1...3 { buffer.append("entry \(index)") }
    _ = buffer.takeFirst(limit: 2)

    #expect(buffer.takeFirst(limit: 4) == ["entry 3"])
  }

  @Test func aFailedBatchReturnsAheadOfNewerEntries() {
    let buffer = BoundedLogEntries(limit: 6)
    for index in 1...3 { buffer.append("entry \(index)") }
    let batch = buffer.takeFirst(limit: 2)
    for index in 4...5 { buffer.append("entry \(index)") }
    buffer.requeueFront(batch)

    #expect(buffer.takeFirst(limit: 6) == ["entry 1", "entry 2", "entry 3", "entry 4", "entry 5"])
  }

  @Test func requeueingAFailedBatchNeverDropsThatBatch() {
    let buffer = BoundedLogEntries(limit: 4)
    for index in 1...4 { buffer.append("entry \(index)") }
    let batch = buffer.takeFirst(limit: 2)
    for index in 5...6 { buffer.append("entry \(index)") }
    buffer.requeueFront(batch)

    #expect(buffer.takeFirst(limit: 2) == ["entry 1", "entry 2"])
  }

  @Test func finishingStopsNewEntriesButKeepsBufferedOnes() {
    let buffer = BoundedLogEntries(limit: 2)
    buffer.append("entry 1")
    buffer.finish()
    let accepted = buffer.append("entry 2")

    #expect((accepted, buffer.takeFirst(limit: 2)) == (false, ["entry 1"]))
  }
}
