import TarwinTrace
import Testing

@testable import PerfettoExport

private func testDeclareTrack(
  _ table: inout PerfettoTrackAllocator, _ label: String
) -> PerfettoTrackDeclaration? {
  table.declareTrack(label)
}

private func testCounterTrack(
  _ table: inout PerfettoTrackAllocator, _ category: String, _ name: String
) -> (uuid: UInt64, declaration: PerfettoTrackDeclaration?)? {
  table.counterTrack(category: category, name: name)
}

@Test func counterTracksAreServiceInternedDistinctAndDeclaredExactlyOnce() throws {
  var table = try #require(PerfettoTrackAllocator(firstTrack: 11, counterCapacity: 2))
  let cpu = try #require(testDeclareTrack(&table, "cpu 0"))
  let thread = try #require(testDeclareTrack(&table, "thread 44"))
  #expect(cpu.uuid != 0 && thread.uuid != 0 && cpu.uuid != thread.uuid)
  #expect(cpu.packet == perfettoTrack(cpu.uuid, "cpu 0", false))
  #expect(thread.packet == perfettoTrack(thread.uuid, "thread 44", false))

  let first = try #require(testCounterTrack(&table, "net", "packets"))
  #expect(first.uuid != 0 && first.uuid != cpu.uuid && first.uuid != thread.uuid)
  let declaration = try #require(first.declaration)
  #expect(declaration.uuid == first.uuid)
  #expect(declaration.packet == perfettoTrack(first.uuid, "net/packets", true))

  // Interning alone does not retire the descriptor: a retry after output
  // backpressure is offered the same declaration. Only its acceptance does.
  let unacceptedRetry = try #require(testCounterTrack(&table, "net", "packets"))
  #expect(unacceptedRetry.uuid == first.uuid && unacceptedRetry.declaration?.packet == declaration.packet)
  let acceptedDeclaration = table.acceptCounterDeclaration(category: "net", name: "packets")
  #expect(acceptedDeclaration)
  let again = try #require(testCounterTrack(&table, "net", "packets"))
  #expect(again.uuid == first.uuid && again.declaration == nil)
  let otherName = try #require(testCounterTrack(&table, "net", "drops"))
  #expect(otherName.uuid != first.uuid)
  #expect(testCounterTrack(&table, "net", "bytes")?.uuid == nil)

  // A failed insertion consumes neither table capacity nor a track UUID: the
  // next allocator starts at the same identity for the same recording.
  var fresh = try #require(PerfettoTrackAllocator(firstTrack: 11, counterCapacity: 2))
  _ = try #require(testDeclareTrack(&fresh, "cpu 0"))
  _ = try #require(testDeclareTrack(&fresh, "thread 44"))
  let freshCounter = try #require(testCounterTrack(&fresh, "net", "packets"))
  #expect(freshCounter.uuid == first.uuid)
}

@Test func internedCounterTrackDrivesTheUserRecordDrain() throws {
  var table = try #require(PerfettoTrackAllocator(firstTrack: 20, counterCapacity: 4))
  let thread = try #require(testDeclareTrack(&table, "thread 7"))
  guard var drain = TraceDrain(source: .userThread, capacity: 64, track: thread.uuid) else {
    Issue.record("drain")
    return
  }
  var record = [UInt8](repeating: 0, count: 256)
  let encoded = encodeUserTraceRecord(
    3, .counter, 44, 0,
    3, { UInt8(97 + Int($0)) },
    4, { UInt8(110 + Int($0)) },
    0, { _ in 0 },
    { record[Int($0)] = $1 })
  #expect(encoded)
  var tail: UInt64 = 0
  var packets: [[UInt8]] = []
  var counterUUID: UInt64 = 0
  let result = drain.stepUser(
    head: 1,
    copyByte: { _, index in record[Int(index)] },
    counterTrack: { category, name in
      let resolved = table.counterTrack(category: category, name: name)
      if let declaration = resolved?.declaration {
        packets.append(declaration.packet)
        // Appending here is the test's accepted descriptor output; the
        // drain's own sink below accepts the event packet too.
        _ = table.acceptCounterDeclaration(category: category, name: name)
      }
      counterUUID = resolved?.uuid ?? 0
      return resolved?.uuid
    },
    sink: {
      packets.append($0)
      return true
    },
    releaseTail: { tail = $0 })
  #expect(result == .progress && tail == 1)
  #expect(counterUUID != 0 && counterUUID != thread.uuid)
  #expect(packets.count == 2)
  #expect(packets.first == perfettoTrack(counterUUID, "abc/nopq", true))
  #expect(packets.last == perfettoEvent(counterUUID, 3, .counter, "abc", "nopq", 44))

  // The interning result is stable across records, so only one descriptor is
  // emitted for the recording even though many counter events use the track.
  let repeated = testCounterTrack(&table, "abc", "nopq")
  #expect(repeated?.uuid == counterUUID && repeated?.declaration == nil)
}
