import KwiftLog
import Testing

extension LogRuntimeSuites {
  @Suite("per-subsystem filtering")
  struct SubsystemFilteringTests {
    @Test func subsystemOverridesCanRaiseAndLowerThresholds() {
      withRecordingLog { recorder in
        LogRuntime.configure { configuration in
          configuration.defaultMinimumLevel = .warning
          configuration.subsystemMinimumLevels["verbose"] = .info
          configuration.subsystemMinimumLevels["quiet"] = .critical
        }

        #log(.info, "verbose progress", in: "verbose")
        #log(.error, "quiet error", in: "quiet")
        #log(.critical, "quiet critical", in: "quiet")
        #log(.notice, "default notice", in: "unconfigured")
        #log(.warning, "default warning", in: "unconfigured")

        #expect(recorder.events.map(\.message) == ["verbose progress", "quiet critical", "default warning"])
      }
    }

    @Test func clearingAnOverrideRestoresTheDefaultThreshold() {
      withRecordingLog { recorder in
        LogRuntime.setMinimumLevel(.error)
        LogRuntime.setMinimumLevel(.info, for: "mutable")

        #log(.info, "before clear", in: "mutable")
        LogRuntime.clearMinimumLevel(for: "mutable")
        #log(.info, "after clear", in: "mutable")

        #expect(recorder.events.map(\.message) == ["before clear"])
      }
    }
  }
}
