import Foundation
import MeshScaleCore
import MeshScaleRelay
import MeshScaleWireGuard

/// A ``WireGuardTransport`` that sends through a relay instead of direct
/// UDP — the adapter for peers marked relay-only. The endpoint argument is
/// ignored: the relay session knows its destination by peer ID.
public struct RelayTransport: WireGuardTransport {
  private let client: RelayClient
  private let peerID: PeerID

  public init(client: RelayClient, peerID: PeerID) {
    self.client = client
    self.peerID = peerID
  }

  public func send(_ datagram: Data, to _: Endpoint) async throws {
    try await client.send(datagram, to: peerID)
  }
}
