import ArgumentParser
import KCodeCore

/// The `kcode` command line: KCode's own API, the default way to drive it.
@available(macOS 10.15, macCatalyst 13, iOS 13, tvOS 13, watchOS 6, *)
struct KCode: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "kcode",
    abstract: "The KiOS Xcode: builds SwiftPM packages against the K frameworks.",
    discussion: """
      By default kcode speaks its own API (`kcode build`, `kcode test`, …). \
      The xcodebuild API is available for tools that need it: run \
      `kcode xcodebuild …`, pass `--xcodebuild` first, or invoke the binary \
      under the name `xcodebuild`.

      Apple framework imports resolve to KiOS (SwiftUI → KwiftUI, UIKit → \
      KUIKit, …) on every build. Pass --no-kios to build against the real \
      SDK instead.
      """,
    version: KCodeVersion.current,
    subcommands: [Build.self, Test.self, Run.self, Clean.self, List.self,
                  New.self, AppBundle.self, Settings.self, Deps.self,
                  Resolve.self, Update.self, Toolchains.self, SDKs.self,
                  Kios.self, Doctor.self, Xcodebuild.self],
    defaultSubcommand: Build.self
  )
}
