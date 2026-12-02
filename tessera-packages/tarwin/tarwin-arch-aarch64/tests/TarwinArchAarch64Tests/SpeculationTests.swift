import TarwinArchAarch64
import Testing

@Test func processPredictionBarrierIsRequiredOnlyAcrossDistinctValidJobs() {
  #expect(!armProcessPredictionBarrierRequired(fromJob: 42, toJob: 42))
  #expect(armProcessPredictionBarrierRequired(fromJob: 42, toJob: 43))
  #expect(armProcessPredictionBarrierRequired(fromJob: 1, toJob: UInt64.max))
}

@Test func processPredictionBarrierFailsClosedForUnknownJobIdentity() {
  #expect(armProcessPredictionBarrierRequired(fromJob: 0, toJob: 0))
  #expect(armProcessPredictionBarrierRequired(fromJob: 0, toJob: 42))
  #expect(armProcessPredictionBarrierRequired(fromJob: 42, toJob: 0))
}
