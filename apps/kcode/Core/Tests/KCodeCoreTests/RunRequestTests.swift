import Foundation
import Testing
@testable import KCodeCore

@Suite("Run executable selection")
struct RunRequestTests {
  @Test func libraryEntryTargetSelectsTheExecutableSharingItsApplicationTarget() throws {
    let driver = SwiftPMDriver(console: .quiet)
    var request = BuildRequest(package: FileManager.default.temporaryDirectory)
    request.target = "HarmonyAppMain"

    let selected = try driver.runRequest(for: request, manifest: harmonyLikeManifest())

    #expect(selected.product == nil)
    #expect(selected.target == "Harmony")
  }

  @Test func libraryProductSelectsTheSameExecutable() throws {
    let driver = SwiftPMDriver(console: .quiet)
    var request = BuildRequest(package: FileManager.default.temporaryDirectory)
    request.product = "HarmonyiOS"

    let selected = try driver.runRequest(for: request, manifest: harmonyLikeManifest())

    #expect(selected.product == nil)
    #expect(selected.target == "Harmony")
  }

  @Test func executableSelectionsStayUnchanged() throws {
    let driver = SwiftPMDriver(console: .quiet)
    var byTarget = BuildRequest(package: FileManager.default.temporaryDirectory)
    byTarget.target = "Harmony"
    var byProduct = BuildRequest(package: FileManager.default.temporaryDirectory)
    byProduct.product = "harmony-tunnel"

    let manifest = try harmonyLikeManifest()
    let selectedTarget = try driver.runRequest(for: byTarget, manifest: manifest)
    let selectedProduct = try driver.runRequest(for: byProduct, manifest: manifest)
    #expect(selectedTarget.target == "Harmony")
    #expect(selectedTarget.product == nil)
    #expect(selectedProduct.product == "harmony-tunnel")
    #expect(selectedProduct.target == nil)
  }

  @Test func oneExecutableIsTheDefaultRunTarget() throws {
    let driver = SwiftPMDriver(console: .quiet)
    let request = BuildRequest(package: FileManager.default.temporaryDirectory)
    let manifest = try singleExecutableManifest()

    let selected = try driver.runRequest(for: request, manifest: manifest)

    #expect(selected.target == "Tool")
  }

  @Test func severalExecutablesNeedAnExplicitSelection() throws {
    let driver = SwiftPMDriver(console: .quiet)
    let request = BuildRequest(package: FileManager.default.temporaryDirectory)

    #expect(throws: KCodeError.self) {
      try driver.runRequest(for: request, manifest: harmonyLikeManifest())
    }
  }

  private func harmonyLikeManifest() throws -> PackageManifest {
    try manifest("""
      {
        "name": "HarmonyApp",
        "products": [
          { "name": "HarmonyiOS", "targets": ["HarmonyAppMain"] },
          { "name": "harmony-tunnel", "targets": ["HarmonyTunnel"] }
        ],
        "targets": [
          {
            "name": "HarmonyApp",
            "type": "regular",
            "dependencies": [{ "target": ["HarmonyTunnelAgent", null] }]
          },
          {
            "name": "HarmonyAppMain",
            "type": "regular",
            "dependencies": [{ "target": ["HarmonyApp", null] }]
          },
          {
            "name": "Harmony",
            "type": "executable",
            "dependencies": [{ "target": ["HarmonyApp", null] }]
          },
          { "name": "HarmonyTunnelAgent", "type": "regular", "dependencies": [] },
          {
            "name": "HarmonyTunnel",
            "type": "executable",
            "dependencies": [{ "target": ["HarmonyTunnelAgent", null] }]
          }
        ],
        "dependencies": []
      }
      """)
  }

  private func singleExecutableManifest() throws -> PackageManifest {
    try manifest("""
      {
        "name": "ToolPackage",
        "products": [],
        "targets": [
          { "name": "Tool", "type": "executable", "dependencies": [] }
        ],
        "dependencies": []
      }
      """)
  }

  private func manifest(_ json: String) throws -> PackageManifest {
    try JSONDecoder().decode(PackageManifest.self, from: Data(json.utf8))
  }
}
