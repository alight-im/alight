import ArgumentParser
import Foundation
import KCodeCore

/// `kcode doctor`: what a build would resolve — toolchain, SDKs, the
/// KiOS tree, PATH and the shims — for debugging an installation.
struct Doctor: ParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "doctor",
    abstract: "Report what KCode resolves: toolchain, SDKs, KiOS, PATH."
  )

  func run() throws {
    let driver = SwiftPMDriver()
    let environment = ProcessInfo.processInfo.environment
    print("KCode \(KCodeVersion.current)")

    print("\nToolchain:")
    if let toolchain = try driver.toolchain() {
      print("  \(toolchain.name) (\(toolchain.origin.rawValue)) at \(toolchain.url.path)")
      print("  swift: \(toolchain.swift)")
    } else {
      print("  none resolved; `swift` on PATH: \(ExecutableLocator.find("swift") ?? "not found")")
    }
    let selected = driver.store.selected()
    print("  selected: \(selected?.name ?? "none")")
    print("  toolchains directory: \(driver.store.directory.path)")
    print("  bundled directory: \(ToolchainStore.bundledDirectory.path)")

    print("\nSDKs:")
    let sdks = driver.sdkStore.all(in: try driver.toolchain())
    if sdks.isEmpty {
      print("  none (SDKs directory: \(driver.sdkStore.directory.path))")
    }
    for sdk in sdks {
      print("  \(sdk.name)\(sdk.version.map { " \($0)" } ?? "") at \(sdk.url.path) (\(sdk.origin.rawValue))")
    }

    print("\nKiOS tree:")
    let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
    if let tree = KiosTree.locate(from: here) {
      print("  \(tree.url.path) — \(tree.packages.count) packages")
    } else {
      print("  not found (set KCODE_KIOS or KiOSTree in kcode.klist)")
    }

    print("\nEnvironment:")
    for key in ["KCODE_TOOLCHAIN", "KCODE_SWIFT", "KCODE_SDK", "KCODE_SDKS",
                "KCODE_TOOLCHAINS", "KCODE_HOME", "KCODE_KIOS", "KCODE_NO_KIOS"]
    where environment[key] != nil {
      print("  \(key)=\(environment[key] ?? "")")
    }

    print("\nPATH:")
    let path = (environment["PATH"] ?? "").split(separator: ":").map(String.init)
    let home = FileManager.default.homeDirectoryForCurrentUser
    print("  ~/.kcode/bin on PATH: \(path.contains(home.appending(path: ".kcode/bin").path) ? "yes" : "no")")
    print("  ~/.kcode/shims on PATH: \(path.contains(home.appending(path: ".kcode/shims").path) ? "yes" : "no")")
    print("  kcode resolves to: \(ExecutableLocator.find("kcode") ?? "nothing")")
    print("  xcodebuild resolves to: \(ExecutableLocator.find("xcodebuild") ?? "nothing")")
  }
}
