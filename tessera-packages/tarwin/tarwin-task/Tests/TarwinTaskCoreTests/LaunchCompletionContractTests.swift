import Testing
@testable import TarwinTaskCore

@Test func launchCompletionAcceptsTheThreeExactAnswerShapes() {
  let success = LaunchCompletionContract.assess(
    launch: 0x11, id: 0x1122_3344_5566_7788, status: 0,
    process: 0x22, channel: 0x33)
  #expect(
    success == .valid(
      LaunchCompletionContract(
        launch: 0x11,
        answer: .success(
          id: 0x1122_3344_5566_7788,
          process: 0x22,
          channel: 0x33))))

  let one = LaunchCompletionContract.assess(
    launch: 0x11, id: 0x1122_3344_5566_7788, status: 26,
    process: 0, channel: 0)
  #expect(
    one == .valid(
      LaunchCompletionContract(
        launch: 0x11,
        answer: .failOne(id: 0x1122_3344_5566_7788, error: 26))))

  let all = LaunchCompletionContract.assess(
    launch: 0x11, id: 0, status: UInt64(UInt32.max), process: 0, channel: 0)
  #expect(
    all == .valid(
      LaunchCompletionContract(
        launch: 0x11,
        answer: .failAll(error: UInt32.max))))
}

@Test func launchCompletionRoundtripsTheFiveScalarWordsExactly() {
  let success = LaunchCompletionContract(
    launch: 0x11,
    answer: .success(id: 0x1122_3344_5566_7788, process: 0x22, channel: 0x33))
  var successWords = [UInt64](repeating: 0xffff, count: LaunchCompletionContract.argumentCount)
  let wroteSuccess = successWords.withUnsafeMutableBufferPointer { output in
    success.writeArguments(into: output)
  }
  #expect(wroteSuccess)
  #expect(successWords == [0x11, 0x1122_3344_5566_7788, 0, 0x22, 0x33])

  let failure = LaunchCompletionContract(
    launch: 0x11,
    answer: .failOne(id: 0x1122_3344_5566_7788, error: 26))
  var failureWords = [UInt64](repeating: 0xffff, count: LaunchCompletionContract.argumentCount)
  let wroteFailure = failureWords.withUnsafeMutableBufferPointer { output in
    failure.writeArguments(into: output)
  }
  #expect(wroteFailure)
  #expect(failureWords == [0x11, 0x1122_3344_5566_7788, 26, 0, 0])

  let bulk = LaunchCompletionContract(launch: 0x11, answer: .failAll(error: UInt32.max))
  var bulkWords = [UInt64](repeating: 0xffff, count: LaunchCompletionContract.argumentCount)
  let wroteBulk = bulkWords.withUnsafeMutableBufferPointer { output in
    bulk.writeArguments(into: output)
  }
  #expect(wroteBulk)
  #expect(bulkWords == [0x11, 0, UInt64(UInt32.max), 0, 0])
}

@Test func launchCompletionArgumentWritingIsExactAndAtomic() {
  let contract = LaunchCompletionContract(
    launch: 0x11,
    answer: .success(id: 0x22, process: 0x33, channel: 0x44))

  var short = [UInt64](repeating: 0xa5, count: LaunchCompletionContract.argumentCount - 1)
  let wroteShort = short.withUnsafeMutableBufferPointer { output in
    contract.writeArguments(into: output)
  }
  #expect(!wroteShort)
  #expect(short == [UInt64](repeating: 0xa5, count: LaunchCompletionContract.argumentCount - 1))

  var long = [UInt64](repeating: 0xa5, count: LaunchCompletionContract.argumentCount + 1)
  let wroteLong = long.withUnsafeMutableBufferPointer { output in
    contract.writeArguments(into: output)
  }
  #expect(!wroteLong)
  #expect(long == [UInt64](repeating: 0xa5, count: LaunchCompletionContract.argumentCount + 1))
}

@Test func launchCompletionRejectsMalformedSuccessAuthorityFacts() {
  #expect(
    LaunchCompletionContract.assess(launch: 0, id: 1, status: 0, process: 2, channel: 3)
      == .refused(.zeroLaunchHandle))
  #expect(
    LaunchCompletionContract.assess(launch: 1, id: 0, status: 0, process: 2, channel: 3)
      == .refused(.successWithZeroRequestID))
  #expect(
    LaunchCompletionContract.assess(launch: 1, id: 1, status: 0, process: 0, channel: 3)
      == .refused(.successWithZeroProcessHandle))
  #expect(
    LaunchCompletionContract.assess(launch: 1, id: 1, status: 0, process: 2, channel: 0)
      == .refused(.successWithZeroChannelHandle))
}

@Test func launchCompletionRejectsMalformedFailureAuthorityFacts() {
  #expect(
    LaunchCompletionContract.assess(launch: 1, id: 2, status: 26, process: 3, channel: 0)
      == .refused(.failureWithProcessHandle(3)))
  #expect(
    LaunchCompletionContract.assess(launch: 1, id: 2, status: 26, process: 0, channel: 4)
      == .refused(.failureWithChannelHandle(4)))
}

@Test func launchCompletionRejectsWideStatusBeforeInterpretingAnyAnswerShape() {
  let wide = UInt64(1) << 32 | 26
  #expect(
    LaunchCompletionContract.assess(launch: 1, id: 2, status: wide, process: 3, channel: 4)
      == .refused(.statusOutOfRange(wide)))
  #expect(
    LaunchCompletionContract.assess(launch: 1, id: 0, status: UInt64(1) << 32, process: 0, channel: 0)
      == .refused(.statusOutOfRange(UInt64(1) << 32)))
}

@Test func launchCompletionAnswerExposesOnlyTheBulkFailureFact() {
  #expect(LaunchCompletionAnswer.failAll(error: 26).isBulkFailure)
  #expect(!LaunchCompletionAnswer.failOne(id: 1, error: 26).isBulkFailure)
  #expect(!LaunchCompletionAnswer.success(id: 1, process: 2, channel: 3).isBulkFailure)
}

@Test func launchCompletionWordAssessmentRequiresExactWidthAndUsesPublicOrder() {
  let words: [UInt64] = [0x11, 0x22, 0, 0x33, 0x44]
  let result = words.withUnsafeBufferPointer {
    LaunchCompletionContract.assess(words: $0)
  }
  #expect(
    result == .valid(
      LaunchCompletionContract(
        launch: 0x11,
        answer: .success(id: 0x22, process: 0x33, channel: 0x44))))

  for count in [0, 1, 4, 6] {
    var shaped = Array(words.prefix(min(count, words.count)))
    if count > words.count { shaped.append(0x55) }
    let refusal = shaped.withUnsafeBufferPointer {
      LaunchCompletionContract.assess(words: $0)
    }
    #expect(refusal == .refused(.wrongArgumentCount(actual: count)))
  }
}

@Test func launchCompletionWritingRevalidatesModuleConstructedContracts() {
  let invalid = LaunchCompletionContract(
    launch: 0x11,
    answer: .success(id: 0, process: 0x33, channel: 0x44))
  #expect(!invalid.isValid)
  var words = [UInt64](repeating: 0xa5, count: LaunchCompletionContract.argumentCount)
  let wrote = words.withUnsafeMutableBufferPointer { output in
    invalid.writeArguments(into: output)
  }
  #expect(!wrote)
  #expect(words == [UInt64](repeating: 0xa5, count: LaunchCompletionContract.argumentCount))

  #expect(
    LaunchCompletionContract(launch: 0x11, answer: .failOne(id: 1, error: 0)).isValid == false)
  #expect(LaunchCompletionContract(launch: 0x11, answer: .failAll(error: 0)).isValid == false)
  #expect(
    LaunchCompletionContract(
      launch: 0x11,
      answer: .success(id: 1, process: 2, channel: 3)).isValid)
}
