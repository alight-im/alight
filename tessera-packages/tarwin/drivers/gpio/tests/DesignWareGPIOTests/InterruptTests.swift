import DesignWareGPIO
import DesignWareGPIOSimulation
import GPIOBus
import TarwinDeviceKit
import XCTest

final class InterruptTests: XCTestCase {
  /// Every build of the controller the driver has to treat alike.
  static let builds: [(layout: SimulatedDesignWareGPIO.Layout, detects: Bool)] = [
    (.standard, false), (.standard, true), (.relocated, false),
  ]

  func testEachTriggerNotifiesOnWhatItNamesAndNothingElse() async throws {
    let cases: [(GPIOTrigger, start: Bool, steps: [(Bool, Bool)])] = [
      (.risingEdge, false, [(true, true), (false, false), (true, true)]),
      (.fallingEdge, true, [(false, true), (true, false), (false, true)]),
      (.bothEdges, false, [(true, true), (false, true), (true, true)]),
      (.bothEdges, true, [(false, true), (true, true), (false, true)]),
    ]
    for build in Self.builds {
      for (trigger, start, steps) in cases {
        let bench = Bench(layout: build.layout, detectsBothEdges: build.detects)
        try await bench.start().get()
        bench.model.drive(line: 3, high: start)
        let source = try bench.watch(3, trigger)
        bench.deliver()
        XCTAssertEqual(bench.keys, [], "\(trigger) fired on a line at rest")
        var expected = 0
        for (level, fires) in steps {
          bench.model.drive(line: 3, high: level)
          bench.deliver()
          if fires {
            expected += 1
            XCTAssertEqual(source.noteDelivery(), .pending)
            try source.complete().get()
            bench.deliver()
          }
          XCTAssertEqual(bench.keys.count, expected, "\(trigger) after going \(level), \(build)")
          XCTAssertFalse(bench.model.interruptAsserted)
        }
        XCTAssertEqual(bench.model.findings, [])
      }
    }
  }

  func testLevelNotifiesAgainForAsLongAsItHolds() async throws {
    for build in Self.builds {
      for (trigger, active) in [(GPIOTrigger.levelHigh, true), (.levelLow, false)] {
        let bench = Bench(layout: build.layout, detectsBothEdges: build.detects)
        try await bench.start().get()
        bench.model.drive(line: 5, high: !active)
        let source = try bench.watch(5, trigger)
        bench.deliver()
        XCTAssertEqual(bench.keys, [])
        bench.model.drive(line: 5, high: active)
        for round in 1...3 {
          // One notification, and none more until the driver completes.
          XCTAssertEqual(bench.deliver(), 1)
          XCTAssertEqual(bench.keys.count, round)
          XCTAssertFalse(bench.model.interruptAsserted)
          XCTAssertEqual(source.noteDelivery(), .pending)
          try source.complete().get()
        }
        // The device was served: the level went away before the completion.
        bench.deliver()
        bench.model.drive(line: 5, high: !active)
        XCTAssertEqual(source.noteDelivery(), .pending)
        try source.complete().get()
        XCTAssertEqual(bench.deliver(), 0)
        XCTAssertEqual(bench.keys.count, 4)
        XCTAssertEqual(bench.model.findings, [])
      }
    }
  }

  func testEdgeWhileMaskedIsNotLost() async throws {
    for build in Self.builds {
      let bench = Bench(layout: build.layout, detectsBothEdges: build.detects)
      try await bench.start().get()
      let source = try bench.watch(1, .risingEdge)
      bench.model.drive(line: 1, high: true)
      bench.deliver()
      XCTAssertEqual(bench.keys, [1])
      // A second edge before the driver completes the first.
      bench.model.drive(line: 1, high: false)
      bench.model.drive(line: 1, high: true)
      XCTAssertEqual(bench.deliver(), 0)
      XCTAssertEqual(source.noteDelivery(), .pending)
      try source.complete().get()
      bench.deliver()
      XCTAssertEqual(bench.keys, [1, 1])
    }
  }

  func testLinesInterruptIndependentlyAndTheControllerIsCompletedOncePerDelivery() async throws {
    let bench = Bench()
    try await bench.start().get()
    let sources = try (0..<32).map { try bench.watch($0, .risingEdge, port: 90 + UInt64($0)) }
    for number in [31, 0, 13] { bench.model.drive(line: number, high: true) }
    // Three lines at once are one delivery of the controller's interrupt.
    XCTAssertEqual(bench.deliver(), 1)
    XCTAssertEqual(bench.environment.lines[0].completions, 1)
    XCTAssertEqual(Set(bench.keys), [0, 13, 31])
    XCTAssertEqual(Set(bench.environment.notified.map(\.port)), [90, 103, 121])
    // A masked line does not hold the others up.
    bench.model.drive(line: 7, high: true)
    bench.deliver()
    XCTAssertEqual(bench.keys.last, 7)
    for number in [0, 13, 31, 7] {
      XCTAssertEqual(sources[number].noteDelivery(), .pending)
      try sources[number].complete().get()
    }
    XCTAssertEqual(bench.deliver(), 0)
    XCTAssertEqual(bench.keys.count, 4)
  }

  func testControllerWithAnInterruptPerLineCompletesTheOneThatWasDelivered() async throws {
    let bench = Bench(widths: [8, 8], interrupts: 8)
    try await bench.start().get()
    for (index, line) in bench.environment.lines.enumerated() {
      XCTAssertEqual(line.bound?.port, Bench.port)
      XCTAssertEqual(line.bound?.key, Bench.key + UInt64(index))
    }
    let sources = try (0..<8).map { try bench.watch($0, .risingEdge) }
    bench.model.drive(line: 2, high: true)
    bench.model.drive(line: 6, high: true)
    bench.deliver()
    XCTAssertEqual(Set(bench.keys), [2, 6])
    XCTAssertEqual(bench.keys.count, 2)
    // Each interrupt the kernel delivered is completed, and no other.
    XCTAssertEqual(bench.environment.lines.map(\.completions).reduce(0, +), bench.deliver() + 1)
    XCTAssertEqual(bench.environment.lines[0].completions, 0)
    for number in [2, 6] {
      XCTAssertEqual(sources[number].noteDelivery(), .pending)
      try sources[number].complete().get()
    }
    bench.model.drive(line: 0, high: true)
    bench.deliver()
    XCTAssertEqual(bench.keys.last, 0)
    XCTAssertEqual(bench.environment.lines[0].completions, 1)
    // A key that is none of the controller's does nothing.
    let before = bench.model.accesses
    bench.driver.interruptDelivered(key: Bench.key + 8)
    bench.driver.interruptDelivered(key: Bench.key - 1)
    XCTAssertEqual(bench.model.accesses, before)
  }

  func testInterruptIsOneClaimOnAnInputLineOfPortA() async throws {
    let bench = Bench(widths: [16, 16])
    try await bench.start().get()
    let line = try bench.line(2)
    let source = try bench.watch(2, .fallingEdge)
    guard case .failure(.invalidRequest) = line.interrupt(trigger: .risingEdge) else {
      return XCTFail("a line was given two interrupts")
    }
    guard case .failure(.invalidRequest) = line.configure(.output(high: true)) else {
      return XCTFail("a line with an interrupt became an output")
    }
    XCTAssertFalse(bench.model.isOutput(line: 2))
    guard case .failure(.invalidRequest) = source.complete() else {
      return XCTFail("completed with nothing delivered")
    }
    let output = try bench.line(4)
    try output.configure(.output(high: false)).get()
    guard case .failure(.invalidRequest) = output.interrupt(trigger: .risingEdge) else {
      return XCTFail("an output was given an interrupt")
    }
    // The other ports' lines have no interrupt, and say so untouched.
    let before = bench.model.accesses
    for trigger in GPIOTrigger.allCases {
      guard case .failure(.unsupported) = try bench.line(34).interrupt(trigger: trigger) else {
        return XCTFail("a line of port B was given an interrupt")
      }
    }
    try bench.line(34).releaseInterrupt().get()
    XCTAssertEqual(bench.model.accesses, before)
    let backend = try bench.line(3).interrupt(trigger: .levelHigh).get()
    guard case .failure(.unsupported) = backend.setModeration(
      .coalesce(intervalNanoseconds: 1000, maximumBurst: 4))
    else { return XCTFail("a line's interrupt was moderated") }
    try backend.setModeration(.disabled).get()
    guard case .failure(.invalidRequest) = backend.complete() else {
      return XCTFail("an interrupt nobody bound was completed")
    }
    XCTAssertEqual(bench.model.findings, [])
  }

  func testReleasedInterruptIsSilentAndItsOldOwnerPowerless() async throws {
    for build in Self.builds {
      let bench = Bench(layout: build.layout, detectsBothEdges: build.detects)
      try await bench.start().get()
      let line = try bench.line(2)
      let old = try bench.watch(2, .bothEdges)
      bench.model.drive(line: 2, high: true)
      bench.deliver()
      XCTAssertEqual(bench.keys, [2])
      try line.releaseInterrupt().get()
      try line.releaseInterrupt().get()
      bench.model.drive(line: 2, high: false)
      XCTAssertEqual(bench.deliver(), 0)
      // The line has a new owner; the old one's handle does nothing to it.
      let new = try bench.watch(2, .risingEdge, port: 91)
      guard case .failure(.invalidRequest) = old.complete() else {
        return XCTFail("a released interrupt was completed")
      }
      bench.model.drive(line: 2, high: true)
      bench.deliver()
      XCTAssertEqual(bench.environment.notified.last?.port, 91)
      XCTAssertEqual(bench.keys.count, 2)
      XCTAssertEqual(new.noteDelivery(), .pending)
      try new.complete().get()
      // Released, the line can be an output.
      try line.releaseInterrupt().get()
      bench.model.drive(line: 2, high: nil)
      try line.configure(.output(high: true)).get()
      XCTAssertEqual(bench.model.findings, [])
    }
  }

  func testLineWhoseDriverIsGoneLosesItsInterrupt() async throws {
    let bench = Bench()
    try await bench.start().get()
    _ = try bench.watch(4, .levelHigh, port: 95)
    let other = try bench.watch(5, .risingEdge)
    bench.environment.deadPorts = [95]
    bench.model.drive(line: 4, high: true)
    // Not a storm: the level holds, and the controller is quiet.
    XCTAssertEqual(bench.deliver(), 1)
    XCTAssertFalse(bench.model.interruptAsserted)
    XCTAssertEqual(bench.keys, [])
    bench.model.drive(line: 5, high: true)
    bench.deliver()
    XCTAssertEqual(bench.keys, [5])
    _ = other
    // The line is free for a driver that is there.
    _ = try bench.watch(4, .levelHigh, port: 96)
    bench.deliver()
    XCTAssertEqual(bench.environment.notified.last?.port, 96)
  }

  func testStrayInterruptIsCountedAndQuieted() async throws {
    let bench = Bench()
    try await bench.start().get()
    // Claimed and never bound: masked, so it cannot ask.
    _ = try bench.line(8).interrupt(trigger: .levelHigh).get()
    bench.model.drive(line: 8, high: true)
    XCTAssertFalse(bench.model.interruptAsserted)
    bench.driver.interruptDelivered(key: Bench.key)
    XCTAssertEqual(bench.environment.lines[0].completions, 1)
    XCTAssertEqual(bench.keys, [])
  }

  func testControllerWithoutAnInterruptOffersLinesButNoInterrupts() async throws {
    let bench = Bench(interrupts: 0)
    try await bench.start().get()
    let line = try bench.line(1)
    try line.configure(.output(high: true)).get()
    XCTAssertTrue(bench.model.level(line: 1))
    for trigger in GPIOTrigger.allCases {
      guard case .failure(.unsupported) = try bench.line(2).interrupt(trigger: trigger) else {
        return XCTFail("a line was given an interrupt the controller cannot deliver")
      }
    }
    bench.driver.interruptDelivered(key: Bench.key)
  }

  // MARK: Both edges on a controller that detects one

  /// The line moves at every point between two of the driver's register
  /// accesses while the driver serves it. Whatever the interleaving, the
  /// line's driver is notified after the last move: it is never left
  /// believing a level the line no longer has.
  func testFollowedLineIsNeverLeftWithAnUnseenMove() async throws {
    for layout in [SimulatedDesignWareGPIO.Layout.standard, .relocated] {
      for gap in 0..<12 {
        for moves in 1...3 {
          let bench = Bench(layout: layout)
          try await bench.start().get()
          let source = try bench.watch(7, .bothEdges)
          var believed = false
          var actual = true
          bench.model.drive(line: 7, high: true)
          for move in 0..<moves {
            actual.toggle()
            bench.model.drive(line: 7, high: actual, afterAccesses: gap + move)
          }
          // The line's driver: told, it reads the line, then completes.
          var rounds = 0
          while rounds < 64 {
            let told = bench.keys.count
            bench.deliver()
            guard bench.keys.count > told else { break }
            XCTAssertEqual(source.noteDelivery(), .pending)
            believed = try bench.line(7).read().get()
            try source.complete().get()
            rounds += 1
          }
          // Accesses that no delivery made let the scheduled moves happen.
          while bench.model.level(line: 7) != actual { _ = try bench.line(0).read().get() }
          while rounds < 64 {
            let told = bench.keys.count
            bench.deliver()
            guard bench.keys.count > told else { break }
            XCTAssertEqual(source.noteDelivery(), .pending)
            believed = try bench.line(7).read().get()
            try source.complete().get()
            rounds += 1
          }
          XCTAssertEqual(believed, actual, "gap \(gap), \(moves) moves, \(layout)")
          XCTAssertLessThan(rounds, 64)
          // And the next move is told too.
          let told = bench.keys.count
          bench.model.drive(line: 7, high: !actual)
          bench.deliver()
          XCTAssertEqual(bench.keys.count, told + 1, "gap \(gap), \(moves) moves, \(layout)")
          XCTAssertEqual(source.noteDelivery(), .pending, "gap \(gap), \(moves) moves, \(layout)")
          XCTAssertEqual(bench.model.findings, [])
        }
      }
    }
  }

  func testRandomEdgesAreAllToldOnEveryBuild() async throws {
    for build in Self.builds {
      let bench = Bench(layout: build.layout, detectsBothEdges: build.detects)
      try await bench.start().get()
      var random = Lehmer(state: 0x0dd_ba11)
      let triggers: [GPIOTrigger] = [.risingEdge, .fallingEdge, .bothEdges, .bothEdges]
      var sources: [InterruptSource] = []
      for number in 0..<16 { sources.append(try bench.watch(number, triggers[number % 4])) }
      var levels = [Bool](repeating: false, count: 16)
      var told = [Int](repeating: 0, count: 16)
      var owed = [Int](repeating: 0, count: 16)
      for _ in 0..<5000 {
        let number = Int.random(in: 0..<16, using: &random)
        levels[number].toggle()
        bench.model.drive(line: number, high: levels[number])
        let fires: Bool
        switch triggers[number % 4] {
        case .risingEdge: fires = levels[number]
        case .fallingEdge: fires = !levels[number]
        default: fires = true
        }
        if fires { owed[number] += 1 }
        let before = bench.keys.count
        bench.deliver()
        // Each line's driver serves it at once: every edge is one telling.
        for key in bench.keys[before...] {
          let index = Int(key)
          let source = sources[index]
          XCTAssertEqual(source.noteDelivery(), .pending)
          told[index] += 1
          XCTAssertEqual(try bench.line(index).read().get(), levels[index])
          try source.complete().get()
        }
        XCTAssertFalse(bench.model.interruptAsserted)
      }
      XCTAssertEqual(told, owed, "\(build)")
      XCTAssertEqual(bench.model.findings, [])
    }
  }

  func testFollowedLineThatMovedWhileTheControllerHadNoPowerIsTold() async throws {
    // Bound and idle; pending at the suspend; claimed and bound only later.
    let bench = Bench()
    try await bench.start().get()
    let idle = try bench.watch(1, .bothEdges)
    let busy = try bench.watch(2, .bothEdges)
    _ = try bench.watch(3, .bothEdges)
    let late = try bench.line(4).interrupt(trigger: .bothEdges).get()
    bench.model.drive(line: 2, high: true)
    bench.deliver()
    XCTAssertEqual(bench.keys, [2])
    XCTAssertEqual(busy.noteDelivery(), .pending)

    try await bench.driver.suspend(target: .off).get()
    bench.model.powerCycle()
    for number in [1, 4] { bench.model.drive(line: number, high: true) }
    bench.model.drive(line: 2, high: false)
    try await bench.driver.resume().get()
    // The idle line's driver is told at the resume, with nothing latched.
    XCTAssertEqual(bench.keys, [2, 1])
    XCTAssertEqual(bench.deliver(), 0)
    XCTAssertEqual(idle.noteDelivery(), .pending)
    try idle.complete().get()
    // The busy line's driver is told again when it completes what it had.
    try busy.complete().get()
    XCTAssertEqual(bench.keys, [2, 1, 2])
    XCTAssertEqual(busy.noteDelivery(), .pending)
    try busy.complete().get()
    // The late one when it binds.
    let source = InterruptSource(interrupt: InterruptHandle(rawValue: 104)!, backend: late)
    try source.bind(port: 90, key: 4).get()
    XCTAssertEqual(bench.keys, [2, 1, 2, 4])
    XCTAssertEqual(source.noteDelivery(), .pending)
    try source.complete().get()
    // Nobody is told twice, and the line that did not move not at all.
    XCTAssertEqual(bench.deliver(), 0)
    XCTAssertEqual(bench.keys.count, 4)
    // Every one of them tells its next edge, in either direction.
    for (number, high) in [(1, false), (2, true), (3, true), (4, false)] {
      bench.model.drive(line: number, high: high)
    }
    bench.deliver()
    XCTAssertEqual(Set(bench.keys.suffix(4)), [1, 2, 3, 4])
    XCTAssertEqual(bench.keys.count, 8)
    XCTAssertEqual(bench.model.findings, [])
  }

  // MARK: Cost

  func testOperationCostStaysFlat() async throws {
    for build in Self.builds {
      let bench = Bench(widths: [32, 32, 32, 32], layout: build.layout, detectsBothEdges: build.detects)
      try await bench.start().get()
      let line = try bench.line(100)
      try line.configure(.output(high: false)).get()
      let source = try bench.watch(7, .bothEdges)
      func cost(_ body: () throws -> Void) rethrows -> Int {
        let before = bench.model.accesses
        try body()
        return bench.model.accesses - before
      }
      func round(_ high: Bool) throws {
        try line.write(high: high).get()
        _ = try line.read().get()
        bench.model.drive(line: 7, high: high)
        bench.deliver()
        _ = source.noteDelivery()
        try source.complete().get()
      }
      let early = try cost { try round(true) }
      // Every other line of the port watched as well changes nothing.
      for number in 8..<32 { _ = try bench.watch(number, .risingEdge) }
      for index in 0..<20_000 { try round(index % 2 == 1) }
      let late = try cost { try round(false) }
      XCTAssertEqual(late, early)
      XCTAssertEqual(bench.keys.count, 20_002)
      // A write is one register access and a read is one.
      XCTAssertEqual(try cost { try line.write(high: false).get() }, 1)
      XCTAssertEqual(try cost { _ = try line.read().get() }, 1)
    }
  }
}
