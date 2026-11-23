import Foundation
import TarwinBoot
import Testing

@testable import TarwinUpdate

/// §33.4 with §33.6: the trains a kernel accepts blocks from are the ones
/// the change log records (UP-039).
@Suite struct ChangeLogWindowTests {
  func derived(_ log: [UInt8], _ train: TarwinTrainVersion) -> TrainWindow? {
    log.withUnsafeBytes { changeLogTrainWindow($0, endingAt: train) }
  }

  @Test(arguments: [1, 2, 51, 52, 53, 120])
  func theWindowIsTheLastTrainsTheLogRecordsInEitherOrder(count: Int) {
    let released = trainSequence(count)
    // The window as a release would have advanced it, train by train.
    var expected = TrainWindow(first: released[0])
    for train in released.dropFirst() { expected = expected.advanced(to: train)! }
    for log in [changeLog(recording: released), changeLog(recording: released.reversed())] {
      let window = derived(log, released.last!)
      #expect(window == expected)
      #expect(window?.count == min(count, 52))
      #expect(log.withUnsafeBytes { newestChangeLogTrain($0) } == released.last!)
    }
  }

  @Test func anOlderTrainsWindowEndsAtThatTrain() {
    let released = trainSequence(80)
    for end in [0, 1, 30, 60, 79] {
      let expected = window(Array(released[max(0, end - 51)...end]))
      for log in [changeLog(recording: released), changeLog(recording: released.reversed())] {
        #expect(derived(log, released[end]) == expected)
      }
    }
  }

  @Test func aLogInNoOrderStillGivesTheSameTrains() {
    let released = trainSequence(70)
    var shuffled = released
    var state: UInt64 = 0x9e37_79b9_7f4a_7c15
    for i in stride(from: shuffled.count - 1, to: 0, by: -1) {
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      shuffled.swapAt(i, Int(state >> 33) % (i + 1))
    }
    #expect(derived(changeLog(recording: shuffled), released[69]) == window(Array(released[18...])))
    #expect(derived(changeLog(recording: shuffled), released[40]) == window(Array(released[...40])))
  }

  @Test func aLogThatDoesNotRecordTheTrainGivesNoWindow() {
    let released = trainSequence(5)
    #expect(derived(changeLog(recording: Array(released.dropLast())), released[4]) == nil)
    #expect(derived([], released[0]) == nil)
    // A train twice, or a "## " line that is no train.
    #expect(derived(changeLog(recording: released + [released[2]]), released[4]) == nil)
    let damaged = changeLog(recording: released) + Array("## next\n".utf8)
    #expect(derived(damaged, released[4]) == nil)
    #expect(damaged.withUnsafeBytes { newestChangeLogTrain($0) } == nil)
  }

  /// Parity with TarwinBoot's admission: the window handed over as the list
  /// it takes admits the producers this package's window holds.
  @Test func theWindowAsAHistoryAdmitsTheSameProducersAsTheBootPackage() {
    let released = trainSequence(60)
    let current = released[58]
    let held = derived(changeLog(recording: released), current)!
    for producer in released {
      let boot = held.withHistory {
        bootTrainAccepted(
          producerYear: producer.year, producerMonth: producer.month,
          producerWeek: producer.week, current: current, history: $0)
      }
      #expect(boot == held.contains(producer))
    }
    #expect(held.withHistory { validBootTrainWindow(current: current, history: $0) })
    #expect(held.withHistory { $0.count } == 52)
  }
}

/// The train and window every build of the module states.
@Suite struct RunningTrainTests {
  static var log: [UInt8] {
    let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("TARWIN-CHANGES.md")
    return (try? Data(contentsOf: url)).map(Array.init) ?? []
  }

  @Test func theBuildStatesTheWindowOfTheNewestTrainTheLogRecords() throws {
    let log = RunningTrainTests.log
    let newest = try #require(log.withUnsafeBytes { newestChangeLogTrain($0) })
    #expect(runningTrain == newest)
    #expect(runningTrainWindow == log.withUnsafeBytes { changeLogTrainWindow($0, endingAt: newest) })
    // The log the build read is one a train may be built from.
    guard case .conforming = log.withUnsafeBytes({ checkChangeLog($0, required: newest) }) else {
      Issue.record("TARWIN-CHANGES.md does not conform")
      return
    }
  }

  /// Parity: the boot package's own train is the train this build states.
  @Test func theBootPackageAndTheBuildAreTheSameTrain() {
    #expect(runningTrain == TarwinTrainVersion.current)
  }

  @Test func aBlockIsAdmittedFromTheBuildsWindowOnly() {
    func header(_ train: TarwinTrainVersion) -> [UInt8] {
      [0x54, 0x42, 0x49, 0x42, train.year, train.month, train.week, 1]
    }
    let held = runningTrainWindow
    for index in 0..<held.count {
      #expect(
        header(held[index]).withUnsafeBytes { admitRunningBootBlock(header: $0) }
          == .accepted(producer: held[index]))
    }
    // A kernel of a train after this one never hands over to it.
    let later = train(runningTrain.year + 1, runningTrain.month, runningTrain.week)
    #expect(
      header(later).withUnsafeBytes { admitRunningBootBlock(header: $0) }
        == .producerOutsideWindow(later))
  }
}
