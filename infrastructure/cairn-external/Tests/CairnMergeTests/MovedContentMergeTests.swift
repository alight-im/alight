import Foundation
import Testing

@testable import CairnMerge

/// Carrying edits to content that moved: the `Support/*.swift` →
/// `swift-packages/harmony-ui` case, with edits on both sides.
@Suite("moved content")
struct MovedContentMergeTests {
  /// The app's file before main moved it.
  let toastCenterBase = """
    import SwiftUI

    /// A short message shown at the top of the window.
    @MainActor
    @Observable
    final class ToastCenter {
      /// The message on screen, or `nil`.
      private(set) var message: String?

      /// Shows `text`, replacing any message on screen.
      func show(_ text: String) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { message = text }
      }

      /// Hides the message.
      func dismiss() {
        withAnimation(.easeOut(duration: 0.22)) { message = nil }
      }
    }

    """

  /// Main: moved into the package, made public, one doc line reworded.
  let toastCenterInPackage = """
    import SwiftUI

    /// A short message shown at the top of the window, for any Harmony app.
    @MainActor
    @Observable
    public final class ToastCenter {
      /// The message on screen, or `nil`.
      public private(set) var message: String?

      public init() {}

      /// Shows `text`, replacing any message on screen.
      public func show(_ text: String) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { message = text }
      }

      /// Hides the message.
      public func dismiss() {
        withAnimation(.easeOut(duration: 0.22)) { message = nil }
      }
    }

    """

  /// The workspace: a different animation in `dismiss` and a new method.
  let toastCenterEdited = """
    import SwiftUI

    /// A short message shown at the top of the window.
    @MainActor
    @Observable
    final class ToastCenter {
      /// The message on screen, or `nil`.
      private(set) var message: String?

      /// Shows `text`, replacing any message on screen.
      func show(_ text: String) {
        withAnimation(.spring(response: 0.32, dampingFraction: 0.86)) { message = text }
      }

      /// Hides the message.
      func dismiss() {
        withAnimation(.snappy(duration: 0.2)) { message = nil }
      }

      /// Whether a message is on screen.
      var isShowing: Bool { message != nil }
    }

    """

  private func data(_ text: String) -> Data { Data(text.utf8) }

  @Test func testEditsFollowAFileMovedIntoAnotherPackage() throws {
    let result = carryMovedEdits(
      base: data(toastCenterBase), edited: data(toastCenterEdited),
      candidates: [
        MoveCandidate(
          path: "swift-packages/harmony-ui/Sources/HarmonyUI/Banners/ToastCenter.swift",
          content: data(toastCenterInPackage)),
        MoveCandidate(
          path: "swift-packages/harmony-ui/Package.swift",
          content: data("// swift-tools-version: 6.2\nimport PackageDescription\n")),
      ])
    guard case .carried(let moved) = result else {
      Issue.record("expected the edits carried, got \(result)")
      return
    }
    #expect(moved.count == 1)
    let merged = String(decoding: try #require(moved.first).content, as: UTF8.self)
    #expect(moved.first?.path == "swift-packages/harmony-ui/Sources/HarmonyUI/Banners/ToastCenter.swift")
    // Main's side: public API, the init and the reworded doc.
    #expect(merged.contains("public final class ToastCenter"))
    #expect(merged.contains("public init() {}"))
    #expect(merged.contains("for any Harmony app."))
    // The workspace's side: the new animation and the new member.
    #expect(merged.contains("withAnimation(.snappy(duration: 0.2)) { message = nil }"))
    #expect(merged.contains("var isShowing: Bool { message != nil }"))
    #expect(!merged.contains(".easeOut(duration: 0.22)"))
  }

  @Test func testEditsFollowContentSplitBetweenFiles() throws {
    let base = """
      import SwiftUI

      extension Color {
        /// The page background.
        static let pageBackground = Color(white: 0.98)
        /// The card background.
        static let cardBackground = Color(white: 1.0)
      }

      enum ThemeMode: String {
        case light
        case dark
        case system
      }

      """
    let edited = """
      import SwiftUI

      extension Color {
        /// The page background.
        static let pageBackground = Color(white: 0.96)
        /// The card background.
        static let cardBackground = Color(white: 1.0)
      }

      enum ThemeMode: String {
        case light
        case dark
        case system
        case highContrast
      }

      """
    let colors = """
      import SwiftUI

      extension Color {
        /// The page background.
        public static let pageBackground = Color(white: 0.98)
        /// The card background.
        public static let cardBackground = Color(white: 1.0)
      }

      """
    let theme = """
      /// How Harmony picks light or dark.
      public enum ThemeMode: String {
        case light
        case dark
        case system
      }

      """
    let result = carryMovedEdits(
      base: data(base), edited: data(edited),
      candidates: [
        MoveCandidate(path: "ui/Palette/HarmonyColors.swift", content: data(colors)),
        MoveCandidate(path: "ui/Palette/ThemeMode.swift", content: data(theme)),
      ])
    guard case .carried(let moved) = result else {
      Issue.record("expected the edits carried, got \(result)")
      return
    }
    let byPath = Dictionary(
      uniqueKeysWithValues: moved.map { ($0.path, String(decoding: $0.content, as: UTF8.self)) })
    let colorText = try #require(byPath["ui/Palette/HarmonyColors.swift"])
    let themeText = try #require(byPath["ui/Palette/ThemeMode.swift"])
    #expect(colorText.contains("public static let pageBackground = Color(white: 0.96)"))
    #expect(!colorText.contains("ThemeMode"))
    #expect(themeText.contains("public enum ThemeMode: String"))
    #expect(themeText.contains("case highContrast"))
    #expect(!themeText.contains("pageBackground"))
  }

  @Test func testOverlappingEditStaysUnresolvedButNamesTheDestination() {
    // Main and the workspace both rewrote `dismiss`'s body.
    let mainVersion = toastCenterInPackage.replacingOccurrences(
      of: ".easeOut(duration: 0.22)", with: ".smooth")
    let result = carryMovedEdits(
      base: data(toastCenterBase), edited: data(toastCenterEdited),
      candidates: [MoveCandidate(path: "ui/Banners/ToastCenter.swift", content: data(mainVersion))])
    #expect(result == .unresolved(destinations: ["ui/Banners/ToastCenter.swift"]))
  }

  @Test func testUnrelatedFilesAreNotAMove() {
    let result = carryMovedEdits(
      base: data(toastCenterBase), edited: data(toastCenterEdited),
      candidates: [
        MoveCandidate(path: "Other.swift", content: data("import SwiftUI\n\nstruct Other: View {}\n"))
      ])
    #expect(result == .notMoved)
  }

  @Test func testLinesEveryViewFileHasAreNoEvidence() {
    let base = "import SwiftUI\n\nstruct Tiny: View {\n  var body: some View {\n    EmptyView()\n  }\n}\n"
    let edited = base.replacingOccurrences(of: "EmptyView()", with: "Text(\"hi\")")
    let views = (0..<6).map { index in
      MoveCandidate(
        path: "Views/View\(index).swift",
        content: data("import SwiftUI\n\nstruct View\(index): View {\n  var body: some View {\n    Color.red\n  }\n}\n"))
    }
    #expect(carryMovedEdits(base: data(base), edited: data(edited), candidates: views) == .notMoved)
  }
}
