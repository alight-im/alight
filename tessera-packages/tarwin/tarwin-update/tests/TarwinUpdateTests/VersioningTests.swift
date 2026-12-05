import Foundation
import TarwinBoot
import TarwinUpdate
import Testing

@Suite struct VersioningTests {
  @Test func sha256MatchesTheStandardVectors() {
    func hex(_ d: Digest256) -> String {
      bytes(of: d).map { byte in
        let digits = Array("0123456789abcdef")
        return String([digits[Int(byte >> 4)], digits[Int(byte & 15)]])
      }.joined()
    }
    #expect(
      hex(digest(""))
        == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    #expect(
      hex(digest("abc"))
        == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(
      hex(digest("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"))
        == "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    #expect(
      hex(digest([UInt8](repeating: 0x61, count: 1_000_000)))
        == "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
  }

  @Test func sha256IsTheSameHoweverTheInputIsSplit() {
    let input = (0..<777).map { UInt8(truncatingIfNeeded: $0 &* 13 &+ 5) }
    let whole = digest(input)
    for split in [0, 1, 55, 56, 63, 64, 65, 128, 700, 777] {
      var hasher = SHA256()
      input[0..<split].withUnsafeBytes { hasher.update($0) }
      input[split...].withUnsafeBytes { hasher.update($0) }
      #expect(hasher.finish() == whole)
    }
  }

  @Test func trainTextRoundTripsAndRejectsNonCanonicalSpellings() {
    for version in [train(26, 11, 1), train(27, 1, 5), train(99, 12, 3), train(1, 2, 3)] {
      var buffer = [UInt8](repeating: 0, count: 16)
      let count = buffer.withUnsafeMutableBytes { version.write(into: $0) }
      #expect(count > 0)
      let parsed = buffer[0..<count].withUnsafeBytes { TarwinTrainVersion(text: $0) }
      #expect(parsed == version)
    }
    for text in [
      "", "26", "26.11", "26.11.", "26.11.1.2", "26.011.1", "26.11.01", "26.13.1", "26.11.6",
      "0.11.1", " 26.11.1", "26.11.1 ", "26-11-1", "+26.11.1", "126.11.1", "26..1",
    ] {
      let parsed = Array(text.utf8).withUnsafeBytes { TarwinTrainVersion(text: $0) }
      #expect(parsed == nil, "\(text)")
    }
    var small = [UInt8](repeating: 0x7e, count: 3)
    let written = small.withUnsafeMutableBytes { train(26, 11, 1).write(into: $0) }
    #expect(written == 0)
    #expect(small.allSatisfy { $0 == 0x7e })
  }

  @Test func trainsOrderByYearThenMonthThenWeek() {
    let ordered = [train(26, 11, 1), train(26, 11, 2), train(26, 12, 1), train(27, 1, 1)]
    for i in ordered.indices {
      for j in ordered.indices {
        #expect(ordered[i].precedes(ordered[j]) == (i < j))
      }
    }
  }

  @Test func windowHoldsExactlyTheTrainsEndingAtItsOwn() {
    let all = trainSequence(60)
    var current = TrainWindow(first: all[0])
    for index in 1..<all.count {
      current = current.advanced(to: all[index])!
      let oldest = max(0, index - 51)
      #expect(current.current == all[index])
      #expect(current.previous == all[index - 1])
      for probe in 0..<all.count {
        #expect(current.contains(all[probe]) == (probe >= oldest && probe <= index))
      }
    }
    #expect(current.advanced(to: all[10]) == nil)
    #expect(current.advanced(to: current.current) == nil)
  }

  @Test func windowRejectsHistoriesThatAreNotStrictlyAscendingOrTooLong() {
    func make(_ trains: [TarwinTrainVersion]) -> TrainWindow? {
      trains.withUnsafeBufferPointer { TrainWindow(history: $0) }
    }
    let all = trainSequence(53)
    #expect(make([]) == nil)
    #expect(make(all) == nil)
    #expect(make(Array(all[1...])) != nil)
    #expect(make([all[1], all[0]]) == nil)
    #expect(make([all[0], all[0]]) == nil)
  }

  @Test func bootBlockIsAcceptedOnlyFromProducersInsideTheWindow() {
    let all = trainSequence(60)
    let kernel = window(Array(all[8..<60]))
    func admit(_ header: [UInt8]) -> BootBlockAdmission {
      header.withUnsafeBytes { admitBootBlock(header: $0, window: kernel) }
    }
    func header(_ t: TarwinTrainVersion, revision: UInt8 = 1) -> [UInt8] {
      [0x54, 0x42, 0x49, 0x42, t.year, t.month, t.week, revision]
    }
    #expect(admit(header(all[59])) == .accepted(producer: all[59]))
    #expect(admit(header(all[8])) == .accepted(producer: all[8]))
    #expect(admit(header(all[7])) == .producerOutsideWindow(all[7]))
    // A block from a train newer than the kernel is not one of "the 52 ending at T".
    let newer = train(all[59].year + 1, 1, 1)
    #expect(admit(header(newer)) == .producerOutsideWindow(newer))
    #expect(admit(Array(header(all[59]).dropLast())) == .truncated)
    var wrong = header(all[59])
    wrong[0] = 0x55
    #expect(admit(wrong) == .wrongMagic)
    #expect(admit(header(all[59], revision: 2)) == .unsupportedRevision(2))
    #expect(admit([0x54, 0x42, 0x49, 0x42, 26, 13, 1, 1]) == .malformedTrain)
  }

  @Test func bootBlockAdmissionAgreesWithTheBootDecoderOnRealBlocks() {
    // Parity with TarwinBoot's own acceptance over an encoded Appendix A.1 block.
    let all = trainSequence(55)
    let history = Array(all[3..<55])
    let kernel = window(history)
    for producer in [all[0], all[2], all[3], all[30], all[54]] {
      var info = emptyBootInfo()
      info.year = producer.year
      info.month = producer.month
      info.week = producer.week
      let header = (0..<8).map { bootInfoByte(info, offset: UInt64($0)) }
      let mine = header.withUnsafeBytes { admitBootBlock(header: $0, window: kernel) }
      let theirs = history.withUnsafeBufferPointer {
        bootTrainAccepted(
          producerYear: producer.year, producerMonth: producer.month,
          producerWeek: producer.week, current: all[54], history: $0)
      }
      #expect((mine == .accepted(producer: producer)) == theirs)
    }
  }

  @Test func driverWindowIsTheTwelveVersionsEndingWithTheTrainsMonth() {
    func api(_ y: UInt8, _ m: UInt8) -> DriverAPIVersion { DriverAPIVersion(year: y, month: m)! }
    let late = DriverAPIWindow(train: train(28, 3, 2))
    #expect(late.supports(api(28, 3)))
    #expect(late.supports(api(27, 4)))
    #expect(!late.supports(api(27, 3)))
    #expect(!late.supports(api(28, 4)))
    var supported = 0
    for year in UInt8(26)...29 {
      for month in UInt8(1)...12 where late.supports(api(year, month)) { supported += 1 }
    }
    #expect(supported == late.count)

    // Nothing precedes the first Driver API version.
    let early = DriverAPIWindow(train: train(27, 2, 1))
    #expect(early.supports(.first))
    #expect(!early.supports(api(26, 10)))
    var earlySupported = 0
    for year in UInt8(26)...27 {
      for month in UInt8(1)...12 where early.supports(api(year, month)) { earlySupported += 1 }
    }
    #expect(earlySupported == early.count)
    #expect(early.count < late.count)
    #expect(DriverAPIVersion(year: 26, month: 13) == nil)
    #expect(DriverAPIVersion(year: 26, month: 0) == nil)
  }

  @Test func theFirstRequiredDriverOutsideTheWindowBlocksTheTrain() {
    func api(_ y: UInt8, _ m: UInt8) -> DriverAPIVersion { DriverAPIVersion(year: y, month: m)! }
    let inventory = ModelDrivers(drivers: [
      RequiredDriver(identifier: 10, api: api(27, 6)),
      RequiredDriver(identifier: 11, api: api(26, 12)),
      RequiredDriver(identifier: 12, api: api(26, 11)),
    ])
    #expect(driverBlocking(train: train(27, 10, 4), inventory: inventory) == nil)
    #expect(driverBlocking(train: train(27, 11, 1), inventory: inventory)?.identifier == 12)
    #expect(driverBlocking(train: train(27, 12, 1), inventory: inventory)?.identifier == 11)
    #expect(driverBlocking(train: train(27, 10, 1), inventory: ModelDrivers()) == nil)
  }

  @Test func libTesseraIsAdmittedOnlyByTheKernelItShippedWith() {
    let table = digest("calls")
    let kernel = SystemCallInterface(train: train(27, 1, 2), table: table)
    #expect(admitLibTessera(kernel: kernel, library: kernel) == .admitted)
    #expect(
      admitLibTessera(
        kernel: kernel, library: SystemCallInterface(train: train(27, 1, 1), table: table))
        == .wrongTrain)
    #expect(
      admitLibTessera(
        kernel: kernel,
        library: SystemCallInterface(train: train(27, 1, 2), table: digest("other")))
        == .wrongTable)
    let empty = SystemCallInterface(train: train(27, 1, 2), table: .zero)
    #expect(admitLibTessera(kernel: empty, library: empty) == .wrongTable)
  }

  @Test func hypervisorDeclarationsStayAvailableOnceIntroduced() {
    func abi(_ y: UInt16, _ m: UInt8) -> LibTesseraABIVersion {
      LibTesseraABIVersion(year: y, month: m)!
    }
    let introduced = abi(2027, 3)
    #expect(!hypervisorDeclarationAvailable(introduced: introduced, kernel: abi(2027, 2)))
    for kernel in [abi(2027, 3), abi(2027, 12), abi(2031, 1), abi(2040, 6)] {
      #expect(hypervisorDeclarationAvailable(introduced: introduced, kernel: kernel))
      #expect(hypervisorClientSupported(client: introduced, kernel: kernel))
    }
    #expect(!hypervisorClientSupported(client: abi(2028, 1), kernel: abi(2027, 12)))
    #expect(hypervisorInfoVersionServed(requested: 1, newest: 4))
    #expect(hypervisorInfoVersionServed(requested: 4, newest: 4))
    #expect(!hypervisorInfoVersionServed(requested: 5, newest: 4))
    #expect(!hypervisorInfoVersionServed(requested: 0, newest: 4))
    #expect(LibTesseraABIVersion(year: 2026, month: 13) == nil)
  }

  @Test func deprecatedHypervisorDeclarationsResolveDirectlyForFourYearsThenThroughTheShim() {
    func abi(_ y: UInt16, _ m: UInt8) -> LibTesseraABIVersion {
      LibTesseraABIVersion(year: y, month: m)!
    }
    let declaration = HypervisorDeclaration(
      introduced: abi(2026, 10), deprecated: abi(2029, 1), compatibilityShim: abi(2033, 1))!

    #expect(declaration.resolution(in: abi(2026, 9)) == .unavailable)
    #expect(declaration.resolution(in: abi(2026, 10)) == .current)
    #expect(declaration.resolution(in: abi(2028, 12)) == .current)
    #expect(declaration.resolution(in: abi(2029, 1)) == .deprecated)
    // December 2032 is the last monthly version before four years have
    // elapsed since January 2029; January 2033 is the shim.
    #expect(declaration.resolution(in: abi(2032, 12)) == .deprecated)
    #expect(declaration.resolution(in: abi(2033, 1)) == .compatibilityShim)
    #expect(declaration.resolution(in: abi(2040, 6)) == .compatibilityShim)
    #expect(!hypervisorDeclarationAvailable(declaration, kernel: abi(2026, 9)))
    for kernel in [abi(2026, 10), abi(2029, 1), abi(2032, 12), abi(2033, 1)] {
      #expect(hypervisorDeclarationAvailable(declaration, kernel: kernel))
    }

    // The four-year direct window may cross calendar years.
    let crossing = HypervisorDeclaration(
      introduced: abi(2027, 1), deprecated: abi(2029, 10), compatibilityShim: abi(2033, 10))!
    #expect(crossing.resolution(in: abi(2033, 9)) == .deprecated)
    #expect(crossing.resolution(in: abi(2033, 10)) == .compatibilityShim)

    // A declaration never deprecated stays in the ABI. The impossible
    // lifecycles are not representable.
    let current = HypervisorDeclaration(
      introduced: abi(2026, 10), deprecated: nil, compatibilityShim: nil)!
    #expect(current.resolution(in: abi(2040, 6)) == .current)
    #expect(
      HypervisorDeclaration(
        introduced: abi(2029, 1), deprecated: abi(2028, 12), compatibilityShim: abi(2032, 12))
        == nil)
    #expect(
      HypervisorDeclaration(
        introduced: abi(2026, 10), deprecated: nil, compatibilityShim: abi(2030, 10)) == nil)
    #expect(
      HypervisorDeclaration(
        introduced: abi(2026, 10), deprecated: abi(2029, 1), compatibilityShim: nil) == nil)
    #expect(
      HypervisorDeclaration(
        introduced: abi(2026, 10), deprecated: abi(2029, 1), compatibilityShim: abi(2032, 12))
        == nil)
  }
}

@Suite struct ChangeLogTests {
  static let headings = [
    "Additions", "Removals", "Semantic changes", "Encoding changes", "Producer notes",
    "System calls", "Driver API", "Boot protocol", "Security",
  ]

  func entry(_ version: String, omit: String? = nil, bold: Bool = false) -> String {
    var text = "## \(version)\n\n"
    for heading in ChangeLogTests.headings where heading != omit {
      text += bold ? "**\(heading):** something changed.\n\n" : "\(heading):\n- none\n\n"
    }
    return text
  }

  func check(_ text: String, required: TarwinTrainVersion) -> ChangeLogFinding {
    Array(text.utf8).withUnsafeBytes { checkChangeLog($0, required: required) }
  }

  @Test func completeEntriesConformInEitherPresentation() {
    let log = "# Changes\n\nIntro.\n\n" + entry("26.11.2", bold: true) + entry("26.11.1")
    #expect(check(log, required: train(26, 11, 2)) == .conforming(entries: 2))
    #expect(check(log.replacingOccurrences(of: "\n", with: "\r\n"), required: train(26, 11, 1))
      == .conforming(entries: 2))
  }

  @Test func everyHeadingIsRequiredInEveryEntry() {
    for (index, heading) in ChangeLogTests.headings.enumerated() {
      let log = entry("26.11.2") + entry("26.11.1", omit: heading)
      #expect(
        check(log, required: train(26, 11, 2))
          == .missingHeading(train(26, 11, 1), ChangeLogHeading(rawValue: UInt8(index))!))
    }
    // A heading mentioned mid-line, or belonging to another entry, does not count.
    let inline = entry("26.11.1", omit: "Security") + "The Security: heading is absent.\n"
    #expect(check(inline, required: train(26, 11, 1)) == .missingHeading(train(26, 11, 1), .security))
    let split = entry("26.11.2", omit: "Removals") + entry("26.11.1")
    #expect(check(split, required: train(26, 11, 2)) == .missingHeading(train(26, 11, 2), .removals))
  }

  @Test func theTrainBeingBuiltMustHaveAnEntry() {
    let log = entry("26.11.2") + entry("26.11.1")
    #expect(check(log, required: train(26, 12, 1)) == .missingEntry(train(26, 12, 1)))
    #expect(check("", required: train(26, 11, 1)) == .missingEntry(train(26, 11, 1)))
  }

  @Test func repeatedOrDisorderedOrMalformedEntriesAreFound() {
    #expect(
      check(entry("26.11.1") + entry("26.11.1"), required: train(26, 11, 1))
        == .misorderedEntry(train(26, 11, 1)))
    #expect(
      check(entry("26.11.3") + entry("26.11.1") + entry("26.11.2"), required: train(26, 11, 1))
        == .misorderedEntry(train(26, 11, 2)))
    #expect(
      check(entry("26.11.1") + entry("26.11.2") + entry("26.12.1"), required: train(26, 11, 1))
        == .conforming(entries: 3))
    #expect(
      check(entry("26.11.1") + "## Unreleased\n", required: train(26, 11, 1))
        == .malformedEntry(line: entry("26.11.1").split(separator: "\n", omittingEmptySubsequences: false).count))
  }

  @Test func bytesThatAreNotTextRefuseTheLogWhereverTheyStand() {
    func checkBytes(_ bytes: [UInt8], required: TarwinTrainVersion) -> ChangeLogFinding {
      bytes.withUnsafeBytes { checkChangeLog($0, required: required) }
    }
    let log = Array((entry("26.11.2") + entry("26.11.1")).utf8)
    // Zero bytes in a paragraph, the damage the log once carried, refuse it
    // even inside an entry whose headings are whole.
    var zeroed = log
    if let newline = zeroed.firstIndex(of: 0x0a) {
      zeroed.insert(contentsOf: [UInt8](repeating: 0, count: 4), at: newline + 1)
    }
    let required = train(26, 11, 2)
    #expect(checkBytes(zeroed, required: required) == .nonTextBytes(line: 2))
    // The delete byte and control bytes other than the tab are damage; a
    // carriage return is a line ending only at the end of its line.
    var deleted = log
    deleted.insert(0x7f, at: 2)
    #expect(checkBytes(deleted, required: required) == .nonTextBytes(line: 1))
    var bell = log
    bell.insert(0x07, at: 2)
    #expect(checkBytes(bell, required: required) == .nonTextBytes(line: 1))
    var midReturn = log
    midReturn.insert(0x0d, at: 2)
    #expect(checkBytes(midReturn, required: required) == .nonTextBytes(line: 1))
    // Tabs, carriage-return line endings and non-ASCII text are text.
    #expect(checkBytes(log + [0x09, 0x0a], required: required) == .conforming(entries: 2))
    #expect(
      check(entry("26.11.2") + entry("26.11.1") + "café — naïve\n", required: required)
        == .conforming(entries: 2))
  }
}

@Suite struct TrainChangeLogConformance {
  /// §33.6 against the kernel's real change log.
  @Test func tarwinChangesRecordsTheCurrentTrainWithEveryHeading() throws {
    let log = URL(fileURLWithPath: #filePath)
      .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("TARWIN-CHANGES.md")
    let text = try Data(contentsOf: log)
    let finding = text.withUnsafeBytes { checkChangeLog($0, required: .current) }
    guard case .conforming = finding else {
      Issue.record("TARWIN-CHANGES.md does not conform: \(finding)")
      return
    }
  }
}
