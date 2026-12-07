import CairnAPIExternalFramework
import Foundation

/// What a Cairn server says about itself at `GET /api/health`.
public struct ServerHealth: Sendable, Hashable {
  /// The server answered that it is serving.
  public var isServing: Bool
  /// The server's release.
  public var version: String
  /// The last sequence its store wrote.
  public var lastSequence: UInt64
  /// The member of the server group that answered.
  public var member: String
  /// The member that leads the group.
  public var leader: String
  /// How long the answer took, measured by the app.
  public var roundTrip: Duration

  public init(
    isServing: Bool, version: String, lastSequence: UInt64, member: String, leader: String, roundTrip: Duration
  ) {
    self.isServing = isServing
    self.version = version
    self.lastSequence = lastSequence
    self.member = member
    self.leader = leader
    self.roundTrip = roundTrip
  }

  /// The answering member leads the group.
  public var answeredByLeader: Bool { member == leader }

  init(json: JSONValue, roundTrip: Duration) {
    isServing = json.isSet("ok")
    version = json.optionalText("version") ?? ""
    lastSequence = json["store"]?.optionalUnsigned("lastSequence") ?? 0
    let cluster = json["cluster"] ?? .null
    member = cluster.optionalText("member") ?? ""
    leader = cluster.optionalText("leader") ?? ""
    self.roundTrip = roundTrip
  }
}
