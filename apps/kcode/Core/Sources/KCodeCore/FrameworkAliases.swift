/// One Apple framework module and the KiOS module that stands in for it.
public struct FrameworkAlias: Sendable, Equatable {
  /// The module a source file imports, spelled as on Apple platforms.
  public var appleModule: String
  /// The KiOS module compiled in place of `appleModule`.
  public var kiosModule: String
  /// The package directory under `kios/` that provides `kiosModule`.
  public var kiosPackage: String

  /// Creates an alias where the KiOS package, module and directory share
  /// the Apple framework's name behind a `K` prefix.
  public init(_ appleModule: String, as kiosModule: String? = nil, package kiosPackage: String? = nil) {
    self.appleModule = appleModule
    self.kiosModule = kiosModule ?? "K" + appleModule
    self.kiosPackage = kiosPackage ?? self.kiosModule
  }
}

/// The Apple→KiOS framework alias table, applied to every build unless the
/// caller opts out (`--no-kios`, or `KCODE_NO_KIOS=1`).
///
/// The table follows `kios/MAP.md`: every KiOS package whose module stands
/// in for an Apple framework of the same or near name, so that sources
/// written against `import SwiftUI`, `import UIKit`, `import WebKit` and so
/// on compile against Kios with no edits. `Foundation` is deliberately
/// absent: `KFoundation` replaces the toolchain's Foundation rather than
/// aliasing it, which is a workspace-level (`--kios-toolchain`) concern,
/// not a module alias. `CoreFoundation` is likewise absent: replacement
/// Foundation carries a Swift overlay module of that platform spelling,
/// which re-exports the implementation Clang target.
public enum FrameworkAliases {
  /// Every alias KCode injects, in a stable order.
  public static let all: [FrameworkAlias] = [
    // The UI stack.
    FrameworkAlias("SwiftUI", as: "KwiftUI"),
    FrameworkAlias("SwiftUICore"),
    FrameworkAlias("UIKit"),
    FrameworkAlias("UIKitCore"),
    FrameworkAlias("UIKitServices"),
    FrameworkAlias("UIKitMacHelper"),
    FrameworkAlias("UIFoundation"),
    FrameworkAlias("AppKit"),
    FrameworkAlias("AttributeGraph"),
    FrameworkAlias("RenderBox"),
    // Drawing and media.
    FrameworkAlias("CoreGraphics"),
    FrameworkAlias("QuartzCore"),
    FrameworkAlias("CoreImage"),
    FrameworkAlias("CoreText"),
    FrameworkAlias("CoreVideo"),
    FrameworkAlias("CoreSVG"),
    FrameworkAlias("CoreUI"),
    FrameworkAlias("CoreMaterial"),
    FrameworkAlias("ColorSync"),
    FrameworkAlias("Compression"),
    FrameworkAlias("ImageIO"),
    FrameworkAlias("IOSurface"),
    FrameworkAlias("Metal"),
    // Layout, text and input.
    FrameworkAlias("CoreAutoLayout"),
    FrameworkAlias("TextInput"),
    FrameworkAlias("RemoteTextInput"),
    FrameworkAlias("Gestures"),
    FrameworkAlias("PointerUIServices"),
    FrameworkAlias("Accessibility"),
    FrameworkAlias("AXCoreUtilities"),
    // Icons and symbols.
    FrameworkAlias("IconFoundation"),
    FrameworkAlias("IconRendering"),
    FrameworkAlias("IconServices"),
    FrameworkAlias("DesignLibrary"),
    FrameworkAlias("Symbols"),
    // SpringBoard and the system shell.
    FrameworkAlias("SpringBoard"),
    FrameworkAlias("SpringBoardFoundation"),
    FrameworkAlias("SpringBoardHome"),
    FrameworkAlias("SpringBoardServices"),
    FrameworkAlias("SpringBoardUI"),
    FrameworkAlias("SpringBoardUIServices"),
    FrameworkAlias("ControlCenter"),
    FrameworkAlias("WallpaperKit"),
    FrameworkAlias("WidgetKit"),
    FrameworkAlias("Ambient"),
    // Scenes and processes.
    FrameworkAlias("FrontBoard"),
    FrameworkAlias("FrontBoardServices"),
    FrameworkAlias("BackBoardServices"),
    FrameworkAlias("BaseBoard"),
    FrameworkAlias("BoardServices"),
    FrameworkAlias("RunningBoardServices"),
    FrameworkAlias("SceneHosting"),
    FrameworkAlias("GraphicsServices"),
    // Hardware.
    FrameworkAlias("IOKit"),
    FrameworkAlias("IOMobileFramebuffer"),
    // Language, networking, cryptography, data.
    FrameworkAlias("NaturalLanguage"),
    FrameworkAlias("Network"),
    FrameworkAlias("CryptoKit"),
    FrameworkAlias("SwiftData", as: "KwiftData"),
    // KCloudKit carries the CloudKit module surface. KloudKit remains a
    // separate implementation dependency of KwiftData's mirroring support.
    FrameworkAlias("CloudKit"),
    // Mac and system compatibility.
    FrameworkAlias("ServiceManagement"),
    FrameworkAlias("os", as: "Kos"),
    // Remaining Apple-named frameworks.
    FrameworkAlias("UniformTypeIdentifiers"),
    FrameworkAlias("CoreTransferable"),
    FrameworkAlias("Contacts"),
    FrameworkAlias("CoreLocation"),
    FrameworkAlias("CoreML"),
    FrameworkAlias("CoreMedia"),
    FrameworkAlias("Security"),
    FrameworkAlias("LocalAuthentication"),
    FrameworkAlias("AuthenticationServices"),
    FrameworkAlias("SafariServices"),
    FrameworkAlias("AVFAudio"),
    FrameworkAlias("AVFoundation"),
    FrameworkAlias("Speech"),
    FrameworkAlias("AVKit"),
    FrameworkAlias("StoreKit"),
    FrameworkAlias("Photos"),
    FrameworkAlias("PhotosUI"),
    FrameworkAlias("Vision"),
    FrameworkAlias("VisionKit"),
    FrameworkAlias("PDFKit"),
    FrameworkAlias("WebKit"),
    FrameworkAlias("BackgroundTasks"),
    // Application services used by SwiftUI apps outside the curated UIKit
    // umbrella itself.
    FrameworkAlias("ActivityKit"),
    FrameworkAlias("AppIntents"),
    FrameworkAlias("Charts"),
    FrameworkAlias("Combine"),
    FrameworkAlias("MapKit"),
    FrameworkAlias("WeatherKit"),
  ]

  /// Aliases as `-Xswiftc` arguments for `swift build` and `swift test`:
  /// `-Xswiftc -module-alias -Xswiftc SwiftUI=KwiftUI` for each entry
  /// whose KiOS module is in `availableModules`.
  ///
  /// An alias must never be emitted for a K module the build cannot see:
  /// `-module-alias X=Y` rewrites every reference to `X` — including ones
  /// inside the platform SDK's own module graph — so an unresolvable `Y`
  /// fails the compile (`cannot load module 'X' as 'X'`). Availability
  /// comes from the package's dependency graph (K products declared or
  /// reachable through local packages) or a `--kios-modules` directory.
  /// `extra` adds project-defined pairs (`Aliases` in `kcode.klist`),
  /// filtered by availability the same way.
  public static func swiftPMFlags(
    availableModules: Set<String>,
    extra: [String: String] = [:]
  ) -> [String] {
    var pairs = all.filter { availableModules.contains($0.kiosModule) }
      .map { ($0.appleModule, $0.kiosModule) }
    for (apple, kios) in extra.sorted(by: { $0.key < $1.key })
    where availableModules.contains(kios) && !pairs.contains(where: { $0.0 == apple }) {
      pairs.append((apple, kios))
    }
    return pairs
      .flatMap { ["-Xswiftc", "-module-alias", "-Xswiftc", "\($0.0)=\($0.1)"] }
  }

  /// The alias for an Apple module name, if one exists.
  public static func alias(for appleModule: String) -> FrameworkAlias? {
    all.first { $0.appleModule == appleModule }
  }
}
