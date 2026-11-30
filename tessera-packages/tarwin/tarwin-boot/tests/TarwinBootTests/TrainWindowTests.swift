import TarwinBoot
import Testing

private func olderTrain(_ index: Int) -> TarwinTrainVersion {
  TarwinTrainVersion(year: 25, month: UInt8(index / 5 + 1), week: UInt8(index % 5 + 1))!
}

private func window(_ count: Int) -> [TarwinTrainVersion] {
  (0..<(count - 1)).map(olderTrain) + [TarwinTrainVersion.current]
}

@Test func bootTrainWindowAcceptsOnlyApprovedProducerTrains() throws {
  let current = TarwinTrainVersion.current
  try [current].withUnsafeBufferPointer { history in
    #expect(validBootTrainWindow(current: current, history: history))
    #expect(bootTrainAccepted(
      producerYear: 26, producerMonth: 11, producerWeek: 1,
      current: current, history: history))
    #expect(!bootTrainAccepted(
      producerYear: 26, producerMonth: 11, producerWeek: 2,
      current: current, history: history))
    #expect(!bootTrainAccepted(
      producerYear: 27, producerMonth: 11, producerWeek: 1,
      current: current, history: history))
    #expect(!bootTrainAccepted(
      producerYear: 0, producerMonth: 11, producerWeek: 1,
      current: current, history: history))
    #expect(!bootTrainAccepted(
      producerYear: 26, producerMonth: 11, producerWeek: 6,
      current: current, history: history))
  }
}

@Test func bootTrainWindowRequiresOrderedHistoryEndingAtCurrentTrain() throws {
  let current = TarwinTrainVersion.current
  var unordered = try [#require(TarwinTrainVersion(year: 25, month: 12, week: 5)),
    #require(TarwinTrainVersion(year: 25, month: 12, week: 4)), current]
  unordered.withUnsafeBufferPointer {
    #expect(!validBootTrainWindow(current: current, history: $0))
  }
  var duplicate = [try #require(TarwinTrainVersion(year: 25, month: 12, week: 5)),
    try #require(TarwinTrainVersion(year: 25, month: 12, week: 5)), current]
  duplicate.withUnsafeBufferPointer {
    #expect(!validBootTrainWindow(current: current, history: $0))
  }
  var notCurrent = try [#require(TarwinTrainVersion(year: 25, month: 12, week: 5))]
  notCurrent.withUnsafeBufferPointer {
    #expect(!validBootTrainWindow(current: current, history: $0))
  }
}

@Test func bootTrainWindowIsBoundedAtFiftyTwoEntries() {
  let current = TarwinTrainVersion.current
  window(52).withUnsafeBufferPointer {
    #expect(validBootTrainWindow(current: current, history: $0))
    #expect(bootTrainAccepted(
      producerYear: 25, producerMonth: 1, producerWeek: 1,
      current: current, history: $0))
  }
  window(53).withUnsafeBufferPointer {
    #expect(!validBootTrainWindow(current: current, history: $0))
    #expect(!bootTrainAccepted(
      producerYear: 25, producerMonth: 1, producerWeek: 1,
      current: current, history: $0))
  }
  let empty = UnsafeBufferPointer<TarwinTrainVersion>(start: nil, count: 0)
  #expect(!validBootTrainWindow(current: current, history: empty))
}
