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

    @Test func subsystemOverridesInheritDownTheDotHierarchy() {
      withRecordingLog { recorder in
        LogRuntime.configure { configuration in
          configuration.defaultMinimumLevel = .warning
          configuration.subsystemMinimumLevels["tessera"] = .info
          configuration.subsystemMinimumLevels["tessera.net"] = .error
        }

        #log(.info, "boot progress", in: "tessera.boot")
        #log(.info, "transport progress", in: "tessera.net.transport")
        #log(.error, "transport failure", in: "tessera.net.transport")
        #log(.info, "unrelated progress", in: "tesseraflux")

        #expect(recorder.events.map(\.message) == ["boot progress", "transport failure"])
      }
    }

    @Test func exactSubsystemOverrideWinsOverInheritedPrefix() {
      withRecordingLog { recorder in
        LogRuntime.configure { configuration in
          configuration.defaultMinimumLevel = .critical
          configuration.subsystemMinimumLevels["tessera"] = .error
          configuration.subsystemMinimumLevels["tessera.net"] = .info
        }

        #log(.info, "exact transport progress", in: "tessera.net")
        #log(.warning, "inherited transport warning", in: "tessera.net.transport")
        #log(.error, "inherited subsystem failure", in: "tessera.boot")

        #expect(recorder.events.map(\.message) == [
          "exact transport progress",
          "inherited transport warning",
          "inherited subsystem failure",
        ])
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
