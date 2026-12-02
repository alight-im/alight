import KwiftLog
import Testing

extension LogRuntimeSuites {
  @Suite("compile-time gates")
  struct CompileTimeGateTests {
    @Test func lowLevelGatesReflectTheBuildConfiguration() {
      #if DEBUG
        #expect(LogCompileTimeGate.allowsTrace)
        #expect(LogCompileTimeGate.allowsDebug)
      #else
        #expect(!LogCompileTimeGate.allowsTrace)
        #expect(!LogCompileTimeGate.allowsDebug)
      #endif
      #expect(LogCompileTimeGate.allowsInfo)
    }
  }
}
