import PlatformDevices
import XCTest

/// Memory, ports and nothing else: an address space per region space.
final class MemoryHost: AMLHost, @unchecked Sendable {
  var bytes: [UInt8: [UInt64: UInt8]] = [:]
  var writes = 0
  var interfaces: Set<String> = []
  var waits: [UInt64] = []
  var waitsSucceed = true
  var times: [UInt64] = []
  var timerReads = 0
  func read(space: UInt8, region: String, address: UInt64, bytes count: Int) -> UInt64? {
    var value: UInt64 = 0
    for index in 0..<count {
      value |= UInt64(bytes[space]?[address + UInt64(index)] ?? 0) << UInt64(index * 8)
    }
    return value
  }
  func write(space: UInt8, region: String, address: UInt64, bytes count: Int, value: UInt64) -> Bool
  {
    writes += 1
    for index in 0..<count {
      bytes[space, default: [:]][address + UInt64(index)] = UInt8(value >> UInt64(index * 8) & 0xff)
    }
    return true
  }
  func supportsInterface(_ name: [UInt8]) -> Bool {
    interfaces.contains(String(decoding: name, as: UTF8.self))
  }
  func wait(microseconds: UInt64) -> Bool {
    waits.append(microseconds)
    return waitsSucceed
  }
  func timer() -> UInt64? {
    timerReads += 1
    guard let first = times.first else { return nil }
    if times.count > 1 { times.removeFirst() }
    return first
  }
}

final class InterpreterTests: XCTestCase {
  private func loaded(
    _ body: [AML.Code], revision: UInt8 = 2, host: any AMLHost = AMLIsolatedHost(),
    file: StaticString = #filePath, line: UInt = #line
  ) -> AMLNamespace {
    let namespace = AMLNamespace(host: host)
    if case .failure(let error) = namespace.load(table: AML.table(body, revision: revision)) {
      XCTFail("load failed: \(error)", file: file, line: line)
    }
    return namespace
  }
  private func failure(_ result: Result<Void, AMLError>) -> AMLError? {
    if case .failure(let error) = result { return error }
    return nil
  }
  private func integer(
    _ namespace: AMLNamespace, _ path: String, _ arguments: [AMLValue] = []
  ) -> UInt64? {
    if case .success(.integer(let value)) = namespace.evaluate(path, arguments: arguments) {
      return value
    }
    return nil
  }

  func testLoopsBranchesAndCallsComputeWhatTheySay() {
    let namespace = loaded([
      // FACT(n): n! by a loop.
      AML.method(
        "FACT", arguments: 1,
        [
          AML.store(AML.integer(1), AML.local(0)),
          AML.while(
            AML.greater(AML.argument(0), AML.integer(1)),
            [
              AML.multiply(AML.local(0), AML.argument(0), AML.local(0)),
              AML.subtract(AML.argument(0), AML.integer(1), AML.argument(0)),
            ]),
          AML.return(AML.local(0)),
        ]),
      // FIBO(n): by recursion.
      AML.method(
        "FIBO", arguments: 1,
        [
          AML.if(AML.less(AML.argument(0), AML.integer(2)), [AML.return(AML.argument(0))]),
          AML.return(
            AML.add(
              AML.call("FIBO", [AML.subtract(AML.argument(0), AML.integer(1))]),
              AML.call("FIBO", [AML.subtract(AML.argument(0), AML.integer(2))]))),
        ]),
      // ODDS(n): how many odd numbers below n, skipping evens with Continue
      // and stopping with Break.
      AML.method(
        "ODDS", arguments: 1,
        [
          AML.store(AML.integer(0), AML.local(0)),
          AML.store(AML.integer(0), AML.local(1)),
          AML.while(
            AML.ones,
            [
              AML.if(AML.not(AML.less(AML.local(0), AML.argument(0))), [AML.break]),
              AML.increment(AML.local(0)),
              AML.if(
                AML.equal(AML.binary(0x7b, AML.local(0), AML.integer(1)), AML.integer(1)),
                [AML.continue]),
              AML.increment(AML.local(1)),
            ]),
          AML.return(AML.local(1)),
        ]),
      AML.method(
        "PICK", arguments: 1,
        [
          AML.if(
            AML.equal(AML.argument(0), AML.integer(7)), [AML.return(AML.string("seven"))],
            else: [AML.return(AML.string("other"))])
        ]),
    ])
    var expected: UInt64 = 1
    for n in 1...20 as ClosedRange<UInt64> {
      expected *= n
      XCTAssertEqual(integer(namespace, "\\FACT", [.integer(n)]), expected)
    }
    var a: UInt64 = 0, b: UInt64 = 1
    for n in 0...15 as ClosedRange<UInt64> {
      XCTAssertEqual(integer(namespace, "\\FIBO", [.integer(n)]), a)
      (a, b) = (b, a + b)
    }
    for n in [0, 1, 2, 9, 100] as [UInt64] {
      XCTAssertEqual(integer(namespace, "\\ODDS", [.integer(n)]), n / 2)
    }
    XCTAssertEqual(
      try namespace.evaluate("\\PICK", arguments: [.integer(7)]).get(),
      .string(Array("seven".utf8)))
    XCTAssertEqual(
      try namespace.evaluate("\\PICK", arguments: [.integer(8)]).get(),
      .string(Array("other".utf8)))
  }

  func testIntegerWidthFollowsTheTableRevision() {
    let body = [
      AML.method("WRAP", [AML.return(AML.add(AML.ones, AML.integer(2)))]),
      AML.method("WIDE", [AML.return(AML.binary(0x79, AML.integer(1), AML.integer(40)))]),
    ]
    let narrow = loaded(body, revision: 1), wide = loaded(body, revision: 2)
    XCTAssertEqual(integer(narrow, "\\WRAP"), 1)
    XCTAssertEqual(integer(wide, "\\WRAP"), 1)
    XCTAssertEqual(integer(narrow, "\\WIDE"), 0)
    XCTAssertEqual(integer(wide, "\\WIDE"), 1 << 40)
    XCTAssertEqual(try narrow.evaluate("\\WRAP").get(), .integer(1))
  }

  func testBCDConversionsFollowTheTableWidthAndRejectBadDigits() {
    let body: [AML.Code] = [
      AML.name("OUT_", AML.integer(7)),
      AML.method("FROM", arguments: 1, [AML.return(AML.fromBCD(AML.argument(0), AML.path("OUT_")))]),
      AML.method("TO__", arguments: 1, [AML.return(AML.toBCD(AML.argument(0), AML.path("OUT_")))]),
    ]
    let wide = loaded(body)
    XCTAssertEqual(integer(wide, "\\FROM", [.integer(0x1234_5678)]), 12_345_678)
    XCTAssertEqual(integer(wide, "\\OUT_"), 12_345_678)
    XCTAssertEqual(integer(wide, "\\TO__", [.integer(12_345_678)]), 0x1234_5678)
    XCTAssertEqual(integer(wide, "\\OUT_"), 0x1234_5678)

    XCTAssertEqual(wide.evaluate("\\FROM", arguments: [.integer(0x1a)]), .failure(.numericOverflow))
    XCTAssertEqual(integer(wide, "\\OUT_"), 0x1234_5678)

    let narrow = loaded(body, revision: 1)
    XCTAssertEqual(integer(narrow, "\\TO__", [.integer(99_999_999)]), 0x9999_9999)
    XCTAssertEqual(
      narrow.evaluate("\\TO__", arguments: [.integer(100_000_000)]), .failure(.numericOverflow))
    XCTAssertEqual(integer(wide, "\\TO__", [.integer(100_000_000)]), 0x1_0000_0000)
  }

  func testNamesResolveOutwardAndMethodLocalsDoNotOutliveTheCall() {
    let namespace = loaded([
      AML.name("TOP_", AML.integer(11)),
      AML.scope(
        "\\_SB_",
        [
          AML.name("MID_", AML.integer(22)),
          AML.device(
            "DEV0",
            [
              AML.name("MID_", AML.integer(33)),
              AML.method("SUM_", [AML.return(AML.add(AML.call("TOP_"), AML.call("MID_")))]),
              AML.method("UP__", [AML.return(AML.add(AML.call("^MID_"), AML.call("^^MID_")))]),
              AML.method("ABS_", [AML.return(AML.call("\\_SB_.MID_"))]),
              AML.method(
                "TEMP",
                [AML.name("SCRA", AML.integer(5)), AML.return(AML.add(AML.call("SCRA"), AML.integer(1)))]),
            ]),
        ]),
    ])
    XCTAssertEqual(integer(namespace, "\\_SB_.DEV0.SUM_"), 44)
    // One step up from a method is its device; two, the device's parent.
    XCTAssertEqual(integer(namespace, "\\_SB_.DEV0.UP__"), 55)
    XCTAssertEqual(integer(namespace, "\\_SB_.DEV0.ABS_"), 22)
    // A name a method creates exists only while it runs, so calling it again
    // does not collide with the first call's object.
    XCTAssertEqual(integer(namespace, "\\_SB_.DEV0.TEMP"), 6)
    XCTAssertEqual(integer(namespace, "\\_SB_.DEV0.TEMP"), 6)
    XCTAssertNil(namespace.kind(of: "\\_SB_.DEV0.TEMP.SCRA"))
    XCTAssertEqual(namespace.kind(of: "\\_SB_.DEV0"), .device)
    XCTAssertEqual(
      namespace.children(of: "\\_SB_.DEV0"),
      ["MID_", "SUM_", "UP__", "ABS_", "TEMP"].map { "\\_SB_.DEV0." + $0 })
    XCTAssertEqual(namespace.evaluate("\\_SB_.NONE"), .failure(.undefined("\\_SB_.NONE")))
  }

  func testPackagesBuffersAndStringsAreStoredThroughAndReadBack() {
    let namespace = loaded([
      AML.name("PACK", AML.list([AML.integer(1), AML.string("two"), AML.buffer([3, 4, 5])])),
      AML.name("BUFF", AML.buffer([0, 0, 0, 0, 0, 0, 0, 0])),
      AML.method(
        "EDIT",
        [
          AML.store(AML.integer(0x99), AML.index(AML.call("PACK"), AML.integer(0))),
          AML.store(AML.integer(0xab), AML.index(AML.call("BUFF"), AML.integer(1))),
          AML.createDWordField(AML.call("BUFF"), byte: 4, "HIGH"),
          AML.store(AML.integer(0x1122_3344), AML.call("HIGH")),
          AML.createField(AML.call("BUFF"), bit: 20, bits: 4, "NIBL"),
          AML.store(AML.integer(0xf), AML.call("NIBL")),
          AML.return(
            AML.add(
              AML.dereference(AML.index(AML.call("PACK"), AML.integer(0))),
              AML.add(AML.sizeOf(AML.call("PACK")), AML.call("NIBL")))),
        ]),
      AML.method(
        "JOIN", arguments: 2, [AML.return(AML.concatenate(AML.argument(0), AML.argument(1)))]),
    ])
    XCTAssertEqual(integer(namespace, "\\EDIT"), 0x99 + 3 + 0xf)
    XCTAssertEqual(
      try namespace.evaluate("\\BUFF").get(), .buffer([0, 0xab, 0xf0, 0, 0x44, 0x33, 0x22, 0x11]))
    XCTAssertEqual(
      try namespace.evaluate("\\PACK").get(),
      .package([.integer(0x99), .string(Array("two".utf8)), .buffer([3, 4, 5])]))
    XCTAssertEqual(
      try namespace.evaluate(
        "\\JOIN", arguments: [.string(Array("ab".utf8)), .string(Array("cd".utf8))]
      ).get(), .string(Array("abcd".utf8)))
    XCTAssertEqual(
      try namespace.evaluate("\\JOIN", arguments: [.buffer([1]), .buffer([2, 3])]).get(),
      .buffer([1, 2, 3]))
  }

  func testFieldsReadAndWriteExactlyTheirBitsOfTheRegion() {
    let host = MemoryHost()
    for offset in 0..<16 as Range<UInt64> { host.bytes[0, default: [:]][0x1000 + offset] = 0xff }
    let namespace = loaded(
      [
        AML.region("REGS", space: 0, base: 0x1000, length: 16),
        // Byte access, preserve: 4 reserved bits, a 12-bit unit straddling two
        // bytes, then a 32-bit unit.
        AML.field("REGS", flags: 0x01, [(nil, 4), ("MIDL", 12), ("WORD", 32)]),
        // DWord access, write-as-zeros.
        AML.field("REGS", flags: 0x43, [(nil, 64), ("LOW3", 3)]),
        AML.method(
          "POKE",
          [
            AML.store(AML.integer(0x5a5), AML.call("MIDL")),
            AML.store(AML.integer(0xdead_beef), AML.call("WORD")),
            AML.store(AML.integer(5), AML.call("LOW3")),
            AML.return(AML.call("MIDL")),
          ]),
      ], host: host)
    XCTAssertEqual(integer(namespace, "\\MIDL"), 0xfff)
    XCTAssertEqual(integer(namespace, "\\POKE"), 0x5a5)
    let memory = (0..<12).map { host.bytes[0]![0x1000 + UInt64($0)]! }
    // The four reserved bits kept their ones; the zero-filling field cleared
    // the rest of its access unit.
    XCTAssertEqual(memory, [0x5f, 0x5a, 0xef, 0xbe, 0xad, 0xde, 0xff, 0xff, 0x05, 0, 0, 0])
    XCTAssertEqual(integer(namespace, "\\WORD"), 0xdead_beef)

    // The same table with no hardware behind it refuses instead of inventing.
    let isolated = loaded([
      AML.region("REGS", space: 0, base: 0x1000, length: 16),
      AML.field("REGS", flags: 0x01, [("BYTE", 8)]),
    ])
    XCTAssertEqual(isolated.evaluate("\\BYTE"), .failure(.regionRefused("\\REGS")))
    // And a unit beyond the region's length is never asked of the host.
    let short = loaded(
      [
        AML.region("REGS", space: 0, base: 0x1000, length: 1),
        AML.field("REGS", flags: 0x01, [("BYTE", 8), ("PAST", 8)]),
      ], host: host)
    XCTAssertEqual(integer(short, "\\BYTE"), 0x5f)
    XCTAssertEqual(short.evaluate("\\PAST"), .failure(.regionRefused("\\REGS")))
  }

  func testIndexFieldsSelectThenTransfer() {
    // A CMOS-like pair: writing the index port selects which cell the data
    // port shows.
    final class Indexed: AMLHost, @unchecked Sendable {
      var cells = [UInt8](repeating: 0, count: 256)
      var selected: UInt8 = 0
      func read(space: UInt8, region: String, address: UInt64, bytes: Int) -> UInt64? {
        guard space == 1, bytes == 1 else { return nil }
        return address == 0x70 ? UInt64(selected) : UInt64(cells[Int(selected)])
      }
      func write(space: UInt8, region: String, address: UInt64, bytes: Int, value: UInt64) -> Bool {
        guard space == 1, bytes == 1 else { return false }
        if address == 0x70 { selected = UInt8(value) } else { cells[Int(selected)] = UInt8(value) }
        return true
      }
      func supportsInterface(_ name: [UInt8]) -> Bool { false }
    }
    let host = Indexed()
    host.cells[0x32] = 0x20
    host.cells[0x33] = 0x7c
    let namespace = loaded(
      [
        AML.region("CMOS", space: 1, base: 0x70, length: 2),
        AML.field("CMOS", flags: 0x01, [("INDX", 8), ("DATA", 8)]),
        AML.indexField("INDX", "DATA", flags: 0x01, [(nil, 0x32 * 8), ("CENT", 8), ("FLAG", 16)]),
        AML.method("SETC", arguments: 1, [AML.store(AML.argument(0), AML.call("FLAG"))]),
      ], host: host)
    XCTAssertEqual(integer(namespace, "\\CENT"), 0x20)
    XCTAssertEqual(integer(namespace, "\\FLAG"), 0x7c)
    XCTAssertNotNil(try? namespace.evaluate("\\SETC", arguments: [.integer(0x1234)]).get())
    XCTAssertEqual(host.cells[0x33], 0x34)
    XCTAssertEqual(host.cells[0x34], 0x12)
    XCTAssertEqual(host.cells[0x32], 0x20)
  }

  func testStallAndSleepWaitTheirTimeBeforeFirmwareContinues() {
    let host = MemoryHost()
    let namespace = loaded(
      [
        AML.name("DONE", AML.integer(0)),
        AML.method(
          "WAIT",
          [
            AML.stall(25),
            AML.sleep(2),
            AML.store(AML.integer(7), AML.path("DONE")),
            AML.stall(0),
            AML.sleep(0),
          ]),
      ], host: host)
    XCTAssertNotNil(try? namespace.evaluate("\\WAIT").get())
    XCTAssertEqual(host.waits, [25, 2_000])
    XCTAssertEqual(integer(namespace, "\\DONE"), 7)
  }

  func testAWaitTheHostCannotPerformStopsTheMethodBeforeItsEffects() {
    let host = MemoryHost()
    host.waitsSucceed = false
    let namespace = loaded(
      [
        AML.name("DONE", AML.integer(0)),
        AML.method(
          "WAIT",
          [AML.stall(25), AML.store(AML.integer(7), AML.path("DONE"))]),
      ], host: host)
    XCTAssertEqual(namespace.evaluate("\\WAIT"), .failure(.waitRefused))
    XCTAssertEqual(integer(namespace, "\\DONE"), 0)
  }

  func testFirmwareCannotStretchOneEvaluationForeverThroughWaits() {
    let host = MemoryHost()
    let namespace = loaded(
      [
        AML.method(
          "WAIT",
          [AML.while(AML.ones, [AML.sleep(1)])]),
      ], host: host)
    XCTAssertEqual(namespace.evaluate("\\WAIT"), .failure(.limit))
    XCTAssertEqual(integer(namespace, "\\WAIT"), nil)
  }

  func testTimerReadsTheMachinesMonotonicClock() {
    let host = MemoryHost()
    host.times = [1_234_567, 2_345_678]
    let namespace = loaded(
      [AML.method("NOW_", [AML.return(AML.timer)])], host: host)
    XCTAssertEqual(integer(namespace, "\\NOW_"), 1_234_567)
    XCTAssertEqual(integer(namespace, "\\NOW_"), 2_345_678)
    XCTAssertEqual(host.timerReads, 2)

    let timeless = loaded([AML.method("NOW_", [AML.return(AML.timer)])])
    XCTAssertEqual(timeless.evaluate("\\NOW_"), .failure(.unsupported(opcode: 0x5b33)))
  }

  func testEventsCountSignalsAndWaitsFailClosed() {
    let host = MemoryHost()
    let event = AML.path("EVT0")
    let namespace = loaded(
      [
        AML.event("EVT0"),
        AML.method("SIG2", [AML.signal(event), AML.signal(event), AML.return(AML.integer(0))]),
        AML.method("WTIN", [AML.return(AML.wait(event, timeout: 0xffff))]),
        AML.method("WT3_", [AML.return(AML.wait(event, timeout: 3))]),
        AML.method(
          "RSTW",
          [AML.signal(event), AML.signal(event), AML.reset(event),
            AML.return(AML.wait(event, timeout: 0))]),
        AML.method(
          "THRU", arguments: 1,
          [AML.signal(AML.argument(0)), AML.return(AML.wait(AML.argument(0), timeout: 0xffff))]),
      ], host: host)

    // An unsignaled finite wait is a timeout after the requested real time;
    // an unsignaled infinite wait can never complete in one AML thread.
    XCTAssertEqual(integer(namespace, "\\WT3_"), UInt64.max)
    XCTAssertEqual(host.waits, [3_000])
    XCTAssertEqual(namespace.evaluate("\\WTIN"), .failure(.wouldBlock))
    XCTAssertEqual(host.waits, [3_000])

    // Events are counting semaphores: two signals satisfy two waits.
    XCTAssertEqual(integer(namespace, "\\SIG2"), 0)
    XCTAssertEqual(integer(namespace, "\\WTIN"), 0)
    XCTAssertEqual(integer(namespace, "\\WTIN"), 0)
    XCTAssertEqual(namespace.evaluate("\\WTIN"), .failure(.wouldBlock))

    // Reset discards pending signals, and a zero timeout is only a poll.
    XCTAssertEqual(integer(namespace, "\\RSTW"), UInt64.max)
    XCTAssertEqual(host.waits, [3_000])

    // A synchronization object passed by reference is the same object.
    XCTAssertEqual(integer(namespace, "\\THRU", [.reference(.name("\\EVT0"))]), 0)
  }

  func testMutexesCountAcquisitionAndRefuseUnbalancedRelease() {
    let mutex = AML.path("MTX0")
    let namespace = loaded([
      AML.mutex("MTX0", syncLevel: 3),
      AML.method(
        "GOOD",
        [
          AML.store(AML.acquire(mutex), AML.local(0)),
          AML.store(AML.acquire(mutex), AML.local(1)),
          AML.release(mutex),
          AML.release(mutex),
          AML.return(AML.add(AML.local(0), AML.local(1))),
        ]),
      AML.method("BAD_", [AML.release(mutex), AML.return(AML.integer(1))]),
      AML.method(
        "THRU", arguments: 1,
        [
          AML.store(AML.acquire(AML.argument(0)), AML.local(0)),
          AML.release(AML.argument(0)),
          AML.return(AML.local(0)),
        ]),
    ])

    // Recursive acquisition succeeds while the object is held, and both
    // balanced releases leave it available.
    XCTAssertEqual(integer(namespace, "\\GOOD"), 0)
    XCTAssertEqual(integer(namespace, "\\GOOD"), 0)
    XCTAssertEqual(namespace.evaluate("\\BAD_"), .failure(.mutex))
    XCTAssertEqual(integer(namespace, "\\THRU", [.reference(.name("\\MTX0"))]), 0)
  }

  func testMutexSyncLevelsOrderAndInterpreterExitReleases() {
    let low = AML.path("LOW0")
    let high = AML.path("HGH0")
    let first = AML.path("SMA0")
    let second = AML.path("SMB0")
    let namespace = loaded([
      AML.mutex("LOW0", syncLevel: 1),
      AML.mutex("HGH0", syncLevel: 2),
      AML.mutex("SMA0", syncLevel: 1),
      AML.mutex("SMB0", syncLevel: 1),
      AML.method(
        "ORD_",
        [
          AML.store(AML.acquire(high), AML.local(0)),
          AML.store(AML.acquire(low), AML.local(1)),
          AML.return(AML.integer(0)),
        ]),
      AML.method(
        "SAME",
        [
          AML.store(AML.acquire(first), AML.local(0)),
          AML.store(AML.acquire(second), AML.local(1)),
          AML.release(first),
          AML.release(second),
          AML.return(AML.add(AML.local(0), AML.local(1))),
        ]),
      AML.method("ACQH", [AML.store(AML.acquire(high), AML.local(0)), AML.return(AML.local(0))]),
      AML.method("RELH", [AML.release(high), AML.return(AML.integer(0))]),
      AML.method(
        "BOTH",
        [
          AML.store(AML.call("ACQH"), AML.local(0)),
          AML.store(AML.call("RELH"), AML.local(1)),
          AML.return(AML.add(AML.local(0), AML.local(1))),
        ]),
    ])

    // Holding level 2 forbids acquiring level 1, even though only one thread
    // exists. The failed evaluation's force-release leaves later work usable.
    XCTAssertEqual(namespace.evaluate("\\ORD_"), .failure(.mutex))
    XCTAssertEqual(integer(namespace, "\\SAME"), 0)

    // Nested methods are one AML thread, so one may acquire and another may
    // release under the same public evaluation.
    XCTAssertEqual(integer(namespace, "\\BOTH"), 0)

    // A public evaluation leaving the interpreter force-releases what it
    // forgot; the next evaluation is a new thread and cannot release it.
    XCTAssertEqual(integer(namespace, "\\ACQH"), 0)
    XCTAssertEqual(namespace.evaluate("\\RELH"), .failure(.mutex))
  }

  func testTheHostAnswersInterfaceQueries() {
    let host = MemoryHost()
    host.interfaces = ["Windows 2015"]
    let body: [AML.Code] = [
      AML.method(
        "ASKS", arguments: 1,
        [AML.if(AML.call("_OSI", [AML.argument(0)]), [AML.return(AML.integer(1))]),
          AML.return(AML.integer(0))]),
      AML.method("RAW_", arguments: 1, [AML.return(AML.call("_OSI", [AML.argument(0)]))]),
    ]
    let wide = loaded(body, host: host)
    let narrow = loaded(body, revision: 1, host: host)
    let windows = AMLValue.string(Array("Windows 2015".utf8))
    XCTAssertEqual(integer(wide, "\\ASKS", [windows]), 1)
    XCTAssertEqual(integer(wide, "\\ASKS", [.string(Array("Linux".utf8))]), 0)
    // Ones follows the caller table's integer width, as the Ones opcode does.
    XCTAssertEqual(integer(wide, "\\RAW_", [windows]), UInt64.max)
    XCTAssertEqual(integer(narrow, "\\RAW_", [windows]), 0xffff_ffff)
    XCTAssertEqual(integer(narrow, "\\RAW_", [.string(Array("Linux".utf8))]), 0)
    // The predefined object itself evaluates as the method it is, in the
    // integer width of the machine's first definition block.
    XCTAssertEqual(try wide.evaluate("\\_OSI", arguments: [windows]).get(), .integer(UInt64.max))
    XCTAssertEqual(try narrow.evaluate("\\_OSI", arguments: [windows]).get(), .integer(0xffff_ffff))
  }

  func testRunawayFirmwareIsStoppedNotFollowed() {
    let namespace = loaded([
      AML.method(
        "SPIN",
        [AML.store(AML.integer(0), AML.local(0)), AML.while(AML.ones, [AML.increment(AML.local(0))])]),
      AML.method("DEEP", [AML.return(AML.call("DEEP"))]),
      AML.method("ZERO", [AML.return(AML.divide(AML.integer(1), AML.integer(0)))]),
      // A package that swallows itself every turn.
      AML.method(
        "NEST",
        [
          AML.store(AML.list([AML.integer(0)]), AML.local(0)),
          AML.while(AML.ones, [AML.store(AML.list([AML.local(0)]), AML.local(0))]),
        ]),
      // A buffer that doubles every turn.
      AML.method(
        "GROW",
        [
          AML.store(AML.buffer([1, 2, 3, 4]), AML.local(0)),
          AML.while(AML.ones, [AML.concatenate(AML.local(0), AML.local(0), AML.local(0))]),
        ]),
      // A reference that points at itself.
      AML.method(
        "SELF",
        [
          AML.store(AML.list([AML.integer(0)]), AML.local(0)),
          AML.store(AML.index(AML.local(0), AML.integer(0)), AML.local(0)),
          AML.return(AML.dereference(AML.local(0))),
        ]),
      AML.method("GONE", [AML.return(AML.call("NOPE"))]),
      AML.method("FINE", [AML.return(AML.integer(42))]),
    ])
    for method in ["SPIN", "DEEP", "NEST", "GROW", "SELF"] {
      XCTAssertEqual(namespace.evaluate("\\" + method), .failure(.limit), method)
    }
    XCTAssertEqual(namespace.evaluate("\\ZERO"), .failure(.divideByZero))
    XCTAssertEqual(namespace.evaluate("\\GONE"), .failure(.undefined("NOPE")))
    // None of it damaged the namespace.
    XCTAssertEqual(integer(namespace, "\\FINE"), 42)
  }

  func testATableThatIsNotADefinitionBlockIsRefused() {
    let good = AML.table([AML.name("ONE_", AML.integer(1))])
    var flipped = good
    flipped[40] ^= 1
    var truncated = good
    truncated.removeLast()
    for bad in [flipped, truncated, AML.table([], signature: "FACP"), [], Array(good[..<20])] {
      let namespace = AMLNamespace()
      XCTAssertEqual(failure(namespace.load(table: bad)), .notADefinitionBlock)
      XCTAssertNil(namespace.kind(of: "\\ONE_"))
    }
    // A block that stops making sense keeps what it defined before that.
    let namespace = AMLNamespace()
    let broken = AML.table([AML.name("ONE_", AML.integer(1)), [0x14, 0x3f], AML.name("TWO_", AML.integer(2))])
    XCTAssertNotNil(failure(namespace.load(table: broken)))
    XCTAssertEqual(integer(namespace, "\\ONE_"), 1)
    XCTAssertNil(namespace.kind(of: "\\TWO_"))
  }
}
