@testable import TarwinTCP

/// Test owner of a fixed-memory listener's tables. Keeping the owner and
/// core together mirrors kernel composition ownership and prevents the test
/// from copying table state.
final class TcpListenerFixture {
  let storage: TcpListenerHostedStorage
  var core: TcpListenerCore

  init(
    configuration: TcpListenerConfiguration = TcpListenerConfiguration(), secret: [UInt8]
  ) {
    guard
      let storage = TcpListenerHostedStorage(
        backlogCapacity: max(configuration.backlogCapacity, 1),
        acceptCapacity: max(configuration.acceptCapacity, 1)),
      let core = TcpListenerCore(
        configuration: configuration, secret: secret,
        halfOpenStorage: storage.halfOpen, acceptStorage: storage.accept)
    else { fatalError("valid test listener storage rejected") }
    self.storage = storage
    self.core = core
  }
}
