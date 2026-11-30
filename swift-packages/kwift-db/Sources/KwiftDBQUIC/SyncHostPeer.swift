import Foundation
import KwiftDB
import NIOCore

/// The transient streams attached to one authenticated QUIC connection.
@available(anyAppleOS 27, *)
actor SyncHostPeer {
  private let limit: Int
  private var caller: Caller?
  private var streams: [UUID: any Channel] = [:]
  private var ended = false

  init(limit: Int) {
    self.limit = limit
  }

  func authenticate(_ caller: Caller) {
    guard !ended else { return }
    self.caller = caller
  }

  func admit(_ channel: any Channel) -> (UUID, Caller)? {
    guard !ended, let caller, streams.count < limit else { return nil }
    let streamID = UUID()
    streams[streamID] = channel
    return (streamID, caller)
  }

  func remove(_ streamID: UUID) {
    streams.removeValue(forKey: streamID)
  }

  func end() {
    ended = true
    caller = nil
    for channel in streams.values { channel.stopUnusedStream() }
    streams.removeAll()
  }
}
