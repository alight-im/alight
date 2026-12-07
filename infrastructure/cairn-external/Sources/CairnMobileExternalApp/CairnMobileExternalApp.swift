#if canImport(SwiftUI) && canImport(Security)
  import CairnMobileExternalFramework
  import CairnMobileExternalUI
  import Foundation
  import SwiftUI

  /// The open-source Cairn app for iPhone and iPad: the external UI over a
  /// token kept in the Keychain.
  @main
  struct CairnMobileExternalApp: App {
    @State private var session = CairnSession(
      store: KeychainCredentialStore(service: Bundle.main.bundleIdentifier ?? "cairn-mobile"))

    var body: some Scene {
      WindowGroup {
        CairnMobileRootView(session: session)
      }
    }
  }
#else
  import Foundation

  /// Without SwiftUI and the Keychain there is no app to show.
  @main
  enum CairnMobileExternalApp {
    static func main() {
      FileHandle.standardError.write(Data("The Cairn app needs SwiftUI; use the `cairn` command line here.\n".utf8))
    }
  }
#endif
