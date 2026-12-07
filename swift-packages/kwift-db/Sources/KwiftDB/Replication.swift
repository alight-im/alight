import Foundation

/// One durable member of a replication group.
public struct Member: Sendable, Equatable {
  /// A stable, never-reused member id.
  public var id: String
  /// The address used by the application's transport binding.
  public var address: String

  /// Creates a member descriptor.
  public init(id: String, address: String) {
    self.id = id
    self.address = address
  }
}

/// The configured membership and local identity of one replication process.
public struct Group: Sendable, Equatable {
  /// Members in their current declaration order.
  public var members: [Member]
  /// Id of the local process.
  public var me: String

  /// Validates unique ids and requires `me` to name one configured member.
  public init(members: [Member], me: String) throws {
    guard !members.isEmpty, Set(members.map(\.id)).count == members.count,
          members.allSatisfy({ !$0.id.isEmpty }), members.contains(where: { $0.id == me }) else {
      throw KwiftDBError.invalidSchema("replication group needs unique member ids and a local member")
    }
    self.members = members
    self.me = me
  }

  /// The number of acknowledgements required to form a majority.
  public var majority: Int { members.count / 2 + 1 }
}

/// A persisted replication log entry.
public struct ReplicationEntry: Sendable, Equatable {
  /// Its one-based index in the group log.
  public var index: Number
  /// The term in which its leader appended it.
  public var term: Number
  /// A `WriteBatchCodec` payload with sequence zero.
  public var batch: Data
  /// Application-owned notes carried with the log entry.
  public var notes: [Value]
  /// A membership change, absent for ordinary entries.
  public var members: [Member]?

  /// Creates an entry, encoding a typed write batch into the replication format.
  public init(index: Number, term: Number, batch: WriteBatch, notes: [Value] = [], members: [Member]? = nil) {
    self.index = index
    self.term = term
    self.batch = WriteBatchCodec.encode(batch)
    self.notes = notes
    self.members = members
  }

  /// Creates an entry from an already encoded batch payload.
  public init(index: Number, term: Number, batchPayload: Data, notes: [Value] = [], members: [Member]? = nil) throws {
    _ = try WriteBatchCodec.decode(batchPayload)
    self.index = index
    self.term = term
    self.batch = batchPayload
    self.notes = notes
    self.members = members
  }

  /// Decodes the entry's ordered database operations.
  public func writeBatch() throws -> WriteBatch { try WriteBatchCodec.decode(batch) }
}

/// The last replicated entry compacted out of a member's log.
public struct ReplicationSnapshot: Sendable, Equatable {
  /// The last included log index.
  public var index: Number
  /// The term of the last included entry.
  public var term: Number
  /// Membership in effect at the snapshot.
  public var members: [Member]

  /// Creates a snapshot marker.
  public init(index: Number, term: Number, members: [Member]) {
    self.index = index
    self.term = term
    self.members = members
  }
}

/// The persistent term, vote, and compacted prefix for a replication log.
public struct ReplicationPersistentState: Sendable, Equatable {
  /// Highest term this member has seen.
  public var term: Number
  /// The member voted for in `term`, or `nil`.
  public var vote: String?
  /// The compacted log prefix, or `nil` before its first snapshot.
  public var snapshot: ReplicationSnapshot?
}

/// The durable newest position of a replication log.
///
/// `members` and `membershipIndex` describe the newest membership entry still
/// retained in the log, not membership inherited from the snapshot or the
/// configured group. Keeping that distinction lets a truncation roll an
/// uncommitted membership change back to the correct earlier state.
struct ReplicationLogPosition: Sendable, Equatable {
  var index: Number
  var term: Number
  var membershipIndex: Number?
  var members: [Member]?
}

/// A peer-to-peer consensus or forwarding message.
public enum ReplicationMessage: Sendable {
  /// Requests a vote for a candidate's term and log position. A member that
  /// heard from a leader within the election timeout refuses it without
  /// adopting the term, unless `transfer` says the leader asked the
  /// candidate to stand (``transfer(term:index:)``).
  case vote(term: Number, candidate: String, lastIndex: Number, lastTerm: Number, transfer: Bool = false)
  /// Answers a vote request.
  case voted(term: Number, granted: Bool)
  /// Asks whether the member would vote for the candidate in `term`, the
  /// candidate's next term, without changing anyone's term or vote: a
  /// candidate stands only once a majority would elect it, so a member cut
  /// off or starved of time cannot inflate the group's term and depose a
  /// working leader.
  ///
  /// Rolling upgrades: this message, ``preVoted(term:granted:)`` and the
  /// transfer flag of ``vote(term:candidate:lastIndex:lastTerm:transfer:)``
  /// (request #26091) came before receivers skipped unknown message types
  /// (``decodeFrame(_:)``). A node from before both fails the connection on
  /// them, so upgrade a group to #26091 all at once, or followers first and
  /// the leader last.
  case preVote(term: Number, candidate: String, lastIndex: Number, lastTerm: Number)
  /// Answers a pre-vote: `term` is the asked term when granted, else the
  /// member's own.
  case preVoted(term: Number, granted: Bool)
  /// Sends a leader's contiguous log suffix and commit index.
  case append(term: Number, leader: String, previousIndex: Number, previousTerm: Number, entries: [ReplicationEntry], commit: Number, live: [String])
  /// Answers an append request with the last accepted index.
  case appended(term: Number, success: Bool, last: Number)
  /// Installs a piece of a consistent database snapshot.
  case install(term: Number, leader: String, index: Number, indexTerm: Number, members: [Member], offset: Number, pairs: [KeyValue], done: Bool)
  /// Acknowledges an installed snapshot.
  case installed(term: Number)
  /// Asks a caught-up follower to stand for election in the next term.
  case transfer(term: Number, index: Number)
  /// Forwards an application mutation to the known leader.
  case forward(batch: Data, notes: [Value])
  /// Answers a forwarded mutation after application or refusal.
  case forwarded(index: Number?, failure: String?)

  /// Encodes the message as the ordered document format used by replication.
  public func encodedValue() throws -> Data {
    let fields: [DocumentField]
    switch self {
    case .vote(let term, let candidate, let lastIndex, let lastTerm, let transfer):
      fields = [DocumentField("type", .text(transfer ? "transferVote" : "vote")), DocumentField("term", .number(term)), DocumentField("candidate", .text(candidate)), DocumentField("lastIndex", .number(lastIndex)), DocumentField("lastTerm", .number(lastTerm))]
    case .voted(let term, let granted):
      fields = [DocumentField("type", .text("voted")), DocumentField("term", .number(term)), DocumentField("granted", .bool(granted))]
    case .preVote(let term, let candidate, let lastIndex, let lastTerm):
      fields = [DocumentField("type", .text("preVote")), DocumentField("term", .number(term)), DocumentField("candidate", .text(candidate)), DocumentField("lastIndex", .number(lastIndex)), DocumentField("lastTerm", .number(lastTerm))]
    case .preVoted(let term, let granted):
      fields = [DocumentField("type", .text("preVoted")), DocumentField("term", .number(term)), DocumentField("granted", .bool(granted))]
    case .append(let term, let leader, let previousIndex, let previousTerm, let entries, let commit, let live):
      fields = [
        DocumentField("type", .text("append")), DocumentField("term", .number(term)), DocumentField("leader", .text(leader)),
        DocumentField("previousIndex", .number(previousIndex)), DocumentField("previousTerm", .number(previousTerm)),
        DocumentField("entries", .list(try entries.map { .document(try Self.entryDocument($0)) })),
        DocumentField("commit", .number(commit)), DocumentField("live", .list(live.map(Value.text))),
      ]
    case .appended(let term, let success, let last):
      fields = [DocumentField("type", .text("appended")), DocumentField("term", .number(term)), DocumentField("success", .bool(success)), DocumentField("last", .number(last))]
    case .install(let term, let leader, let index, let indexTerm, let members, let offset, let pairs, let done):
      let pairValues = try pairs.map { try Document([DocumentField("key", .bytes($0.key)), DocumentField("value", .bytes($0.value))]) }
      fields = [
        DocumentField("type", .text("install")), DocumentField("term", .number(term)), DocumentField("leader", .text(leader)),
        DocumentField("index", .number(index)), DocumentField("indexTerm", .number(indexTerm)),
        DocumentField("members", .list(try Self.memberValues(members))), DocumentField("offset", .number(offset)),
        DocumentField("pairs", .list(pairValues.map(Value.document))), DocumentField("done", .bool(done)),
      ]
    case .installed(let term):
      fields = [DocumentField("type", .text("installed")), DocumentField("term", .number(term))]
    case .transfer(let term, let index):
      fields = [DocumentField("type", .text("transfer")), DocumentField("term", .number(term)), DocumentField("index", .number(index))]
    case .forward(let batch, let notes):
      fields = [DocumentField("type", .text("forward")), DocumentField("batch", .bytes(Array(batch))), DocumentField("notes", .list(notes))]
    case .forwarded(let index, let failure):
      if let index { fields = [DocumentField("type", .text("forwarded")), DocumentField("index", .number(index))] }
      else if let failure { fields = [DocumentField("type", .text("forwarded")), DocumentField("failure", .text(failure))] }
      else { throw KwiftDBError.invalidEncoding("forwarded reply needs an index or failure") }
    }
    return try ValueCodec.encode(.document(Document(fields: fields)))
  }

  /// A received frame: a message this node knows, or one a newer node sent.
  public enum Decoded: Sendable {
    /// A message of a type this node knows, with its fields validated.
    case known(ReplicationMessage)
    /// A typed message this node does not know, from a newer member. Raft
    /// tolerates lost messages, so a receiver drops it as one: adding a
    /// message type is then safe in a rolling upgrade.
    case unknown(type: String)
  }

  /// Decodes a complete replication message and validates its field order.
  ///
  /// - Throws: When the frame is not a typed document, when its type is
  ///   unknown, or when a known type's fields are malformed. Receivers use
  ///   ``decodeFrame(_:)``, which reports an unknown type instead.
  public static func decodeValue(_ data: Data) throws -> ReplicationMessage {
    switch try decodeFrame(data) {
    case .known(let message): return message
    case .unknown(let type): throw KwiftDBError.invalidEncoding("unknown replication message type \(type)")
    }
  }

  /// Decodes a received frame, reporting a well-formed message of an unknown
  /// type as ``Decoded/unknown(type:)`` rather than failing.
  ///
  /// - Throws: When the frame is not a typed document, or a known type's
  ///   fields are malformed: damage, not a newer peer.
  public static func decodeFrame(_ data: Data) throws -> Decoded {
    guard case .document(let document) = try ValueCodec.decode(data), case .text(let type)? = document["type"] else {
      throw KwiftDBError.invalidEncoding("replication message is not a typed document")
    }
    return try decodeKnown(type, document).map(Decoded.known) ?? .unknown(type: type)
  }

  private static func decodeKnown(_ type: String, _ document: Document) throws -> ReplicationMessage? {
    switch type {
    case "vote", "transferVote":
      try fields(document, ["type", "term", "candidate", "lastIndex", "lastTerm"])
      return .vote(term: try number("term", document), candidate: try text("candidate", document), lastIndex: try number("lastIndex", document), lastTerm: try number("lastTerm", document), transfer: type == "transferVote")
    case "voted":
      try fields(document, ["type", "term", "granted"])
      return .voted(term: try number("term", document), granted: try bool("granted", document))
    case "preVote":
      try fields(document, ["type", "term", "candidate", "lastIndex", "lastTerm"])
      return .preVote(term: try number("term", document), candidate: try text("candidate", document), lastIndex: try number("lastIndex", document), lastTerm: try number("lastTerm", document))
    case "preVoted":
      try fields(document, ["type", "term", "granted"])
      return .preVoted(term: try number("term", document), granted: try bool("granted", document))
    case "append":
      try fields(document, ["type", "term", "leader", "previousIndex", "previousTerm", "entries", "commit", "live"])
      guard case .list(let entryValues)? = document["entries"], case .list(let liveValues)? = document["live"] else {
        throw KwiftDBError.invalidEncoding("append has malformed lists")
      }
      let entries = try entryValues.map { value -> ReplicationEntry in
        guard case .document(let record) = value else { throw KwiftDBError.invalidEncoding("malformed append entry") }
        return try entry(record)
      }
      let live = try liveValues.map { value -> String in
        guard case .text(let id) = value else { throw KwiftDBError.invalidEncoding("malformed live member") }
        return id
      }
      return .append(term: try number("term", document), leader: try text("leader", document), previousIndex: try number("previousIndex", document), previousTerm: try number("previousTerm", document), entries: entries, commit: try number("commit", document), live: live)
    case "appended":
      try fields(document, ["type", "term", "success", "last"])
      return .appended(term: try number("term", document), success: try bool("success", document), last: try number("last", document))
    case "install":
      try fields(document, ["type", "term", "leader", "index", "indexTerm", "members", "offset", "pairs", "done"])
      guard case .list(let memberValues)? = document["members"], case .list(let pairValues)? = document["pairs"] else {
        throw KwiftDBError.invalidEncoding("install has malformed lists")
      }
      let members = try memberValues.map { try member($0) }
      let pairs = try pairValues.map { value -> KeyValue in
        guard case .document(let pair) = value, case .bytes(let key)? = pair["key"], case .bytes(let bytes)? = pair["value"] else {
          throw KwiftDBError.invalidEncoding("malformed snapshot pair")
        }
        return KeyValue(key: key, value: bytes)
      }
      return .install(term: try number("term", document), leader: try text("leader", document), index: try number("index", document), indexTerm: try number("indexTerm", document), members: members, offset: try number("offset", document), pairs: pairs, done: try bool("done", document))
    case "installed":
      try fields(document, ["type", "term"])
      return .installed(term: try number("term", document))
    case "transfer":
      try fields(document, ["type", "term", "index"])
      return .transfer(term: try number("term", document), index: try number("index", document))
    case "forward":
      try fields(document, ["type", "batch", "notes"])
      guard case .bytes(let batch)? = document["batch"], case .list(let notes)? = document["notes"] else {
        throw KwiftDBError.invalidEncoding("forward has malformed fields")
      }
      _ = try WriteBatchCodec.decode(Data(batch))
      return .forward(batch: Data(batch), notes: notes)
    case "forwarded":
      guard document.fields.first?.name == "type", document.fields.count == 2 else { throw KwiftDBError.invalidEncoding("malformed forwarded reply") }
      if case .number(let index)? = document["index"], document.fields[1].name == "index" { return .forwarded(index: index, failure: nil) }
      if case .text(let reason)? = document["failure"], document.fields[1].name == "failure" { return .forwarded(index: nil, failure: reason) }
      throw KwiftDBError.invalidEncoding("forwarded reply needs an index or failure")
    default: return nil
    }
  }

  private static func entryDocument(_ entry: ReplicationEntry) throws -> Document {
    var fields = [
      DocumentField("index", .number(entry.index)), DocumentField("term", .number(entry.term)),
      DocumentField("batch", .bytes(Array(entry.batch))), DocumentField("notes", .list(entry.notes)),
    ]
    if let members = entry.members { fields.append(DocumentField("members", .list(try memberValues(members)))) }
    return try Document(fields)
  }

  private static func entry(_ document: Document) throws -> ReplicationEntry {
    guard case .number(let index)? = document["index"], case .number(let term)? = document["term"],
          case .bytes(let batch)? = document["batch"], case .list(let notes)? = document["notes"] else {
      throw KwiftDBError.invalidEncoding("malformed replication entry")
    }
    let members: [Member]?
    if case .list(let values)? = document["members"] { members = try values.map(member) }
    else { members = nil }
    return try ReplicationEntry(index: index, term: term, batchPayload: Data(batch), notes: notes, members: members)
  }

  fileprivate static func memberValues(_ members: [Member]) throws -> [Value] {
    try members.map { .document(try Document([DocumentField("id", .text($0.id)), DocumentField("address", .text($0.address))])) }
  }

  fileprivate static func member(_ value: Value) throws -> Member {
    guard case .document(let document) = value else { throw KwiftDBError.invalidEncoding("member is not a document") }
    return Member(id: try text("id", document), address: try text("address", document))
  }

  private static func fields(_ document: Document, _ names: [String]) throws {
    guard document.fields.map(\.name) == names else { throw KwiftDBError.invalidEncoding("replication fields are missing, extra, or out of order") }
  }

  private static func number(_ name: String, _ document: Document) throws -> Number {
    guard case .number(let value)? = document[name] else { throw KwiftDBError.invalidEncoding("replication field \(name) is not numeric") }
    return value
  }

  private static func text(_ name: String, _ document: Document) throws -> String {
    guard case .text(let value)? = document[name] else { throw KwiftDBError.invalidEncoding("replication field \(name) is not text") }
    return value
  }

  private static func bool(_ name: String, _ document: Document) throws -> Bool {
    guard case .bool(let value)? = document[name] else { throw KwiftDBError.invalidEncoding("replication field \(name) is not Boolean") }
    return value
  }
}

/// Encodes replication messages as length-prefixed database values.
public enum ReplicationFrameCodec {
  /// Creates one frame with a base-128 variable-length byte count.
  public static func encode(_ message: ReplicationMessage) throws -> Data {
    let payload = try message.encodedValue()
    var frame = Data(DatabaseUInt(UInt64(payload.count)).varintBytes())
    frame.append(payload)
    return frame
  }
}

/// Persisted state and log access for one member's `replication` directory.
public actor ReplicationLog {
  private let database: Database
  /// Rows this log has read from its database: what a test counts to show an
  /// operation reads what it answers, not the whole log.
  nonisolated let rowsRead = RowCounter()

  /// Opens the separate durable database used for term/vote and log records.
  public init(directory: URL) throws { database = try Database(directory: directory) }

  /// What the log's database holds in memory outside the block cache
  /// (``StoreMemoryUse``), for a server's memory report.
  public func memoryUse() async -> StoreMemoryUse { await database.memoryUse() }

  /// Reads term, vote, and snapshot metadata, using the initial empty values when absent.
  public func state() async throws -> ReplicationPersistentState {
    let term = try await readNumber(Self.stateKey("term")) ?? .zero
    let voteValue = try await readValue(Self.stateKey("vote"))
    let vote: String?
    if case .text(let id)? = voteValue { vote = id } else { vote = nil }
    let snapshotValue = try await readValue(Self.stateKey("snapshot"))
    let snapshot: ReplicationSnapshot?
    if let snapshotValue { snapshot = try Self.decodeSnapshot(snapshotValue) } else { snapshot = nil }
    return ReplicationPersistentState(term: term, vote: vote, snapshot: snapshot)
  }

  /// Reads the durable newest log position, migrating an older log once when
  /// its position was never stored.
  ///
  /// Logs written before positions were durable need one compatibility scan.
  /// The scan's result is written back before it is returned, so later
  /// restarts, elections and truncations read only this metadata record.
  func position() async throws -> ReplicationLogPosition {
    if let position = try await readPosition() { return position }

    let snapshotValue = try await readValue(Self.stateKey("snapshot"))
    let snapshot = try snapshotValue.map { try Self.decodeSnapshot($0) }
    let afterSnapshot = snapshot?.index ?? .zero
    let (start, end) = try suffixRange(after: afterSnapshot)
    var tip: ReplicationEntry?
    var membershipEntry: ReplicationEntry?
    // The compatibility scan is linear once, but it does not materialize the
    // log a second time in memory while looking for two positions.
    try await database.scan(from: start, to: end) { row in
      rowsRead.add(1)
      // A key under the log's prefix that is not an entry key (`r/log/<n>`)
      // holds no entry, so it neither is the tip nor names the membership.
      // Decoding it as one threw, and the log could not take its first
      // append (ReplicationLogScanTests).
      guard (try? KeyDecoder.decodeTuple(row.key)) != nil else { return true }
      guard let entry = try Self.decodeEntryRow(row, after: afterSnapshot) else { return true }
      tip = entry
      if entry.members != nil { membershipEntry = entry }
      return true
    }
    let position: ReplicationLogPosition
    if let tip {
      position = ReplicationLogPosition(
        index: tip.index,
        term: tip.term,
        membershipIndex: membershipEntry?.index,
        members: membershipEntry?.members
      )
    } else if let snapshot {
      position = ReplicationLogPosition(index: snapshot.index, term: snapshot.term, membershipIndex: nil, members: nil)
    } else {
      // An empty log has no compatibility scan to amortize. Its first append
      // or snapshot writes the position in that operation's own batch.
      return ReplicationLogPosition(index: .zero, term: .zero, membershipIndex: nil, members: nil)
    }

    var batch = WriteBatch()
    try putPosition(position, into: &batch)
    try await database.writeBatch(batch)
    return position
  }

  /// Persists a new term and vote in one synced batch before messages are sent.
  public func store(term: Number, vote: String?) async throws {
    var batch = WriteBatch()
    batch.put(Array(try ValueCodec.encode(.number(term))), for: Self.stateKey("term"))
    batch.put(Array(try ValueCodec.encode(vote.map(Value.text) ?? .null)), for: Self.stateKey("vote"))
    try await database.writeBatch(batch)
  }

  /// Appends a log entry under its one-based index.
  public func append(_ entry: ReplicationEntry) async throws {
    try await append(contentsOf: [entry])
  }

  /// Appends contiguous log entries as one durable batch.
  ///
  /// A follower must make an append durable before acknowledging it, but the
  /// entries in one append share that acknowledgement: writing them together
  /// costs one synchronized commit rather than one per entry. The durable tip
  /// travels in the same batch, so recovery never rediscovers it by scanning
  /// the retained log.
  public func append(contentsOf entries: [ReplicationEntry]) async throws {
    guard !entries.isEmpty else { return }
    // A legacy log can meet its first new-format append before recovery has
    // migrated its metadata. `position()` performs that one scan first; using
    // the absent record as an empty log would rewind the durable tip and drop
    // the retained membership.
    let currentPosition = try await position()
    var membershipIndex = currentPosition.membershipIndex
    var members = currentPosition.members
    var tip = entries[0]
    for entry in entries {
      if entry.index > tip.index { tip = entry }
      if let entryMembers = entry.members {
        membershipIndex = entry.index
        members = entryMembers
      }
    }

    let position: ReplicationLogPosition
    if currentPosition.index > tip.index {
      position = currentPosition
    } else {
      position = ReplicationLogPosition(index: tip.index, term: tip.term, membershipIndex: membershipIndex, members: members)
    }

    var batch = WriteBatch()
    for entry in entries {
      batch.put(Array(try ValueCodec.encode(.document(Self.entryDocument(entry)))), for: try Self.entryKey(entry.index))
    }
    try putPosition(position, into: &batch)
    try await database.writeBatch(batch)
  }

  /// Reads one retained entry, or `nil` when it is outside the current log.
  public func entry(at index: Number) async throws -> ReplicationEntry? {
    guard let value = try await readValue(Self.entryKey(index)) else { return nil }
    return try Self.decodeEntry(index: index, value: value)
  }

  /// Reads the retained suffix strictly after `index`, in numeric order.
  public func entries(after index: Number = .zero) async throws -> [ReplicationEntry] {
    let (start, end) = try suffixRange(after: index)
    let rows = try await database.scanKeys(from: start, to: end)
    rowsRead.add(rows.count)
    return try rows.compactMap { try Self.decodeEntryRow($0, after: index) }.sorted { $0.index < $1.index }
  }

  /// Reads the retained entries after `index` through `last`, in numeric order.
  func entries(after index: Number, through last: Number) async throws -> [ReplicationEntry] {
    guard last > index else { return [] }
    let (start, _) = try suffixRange(after: index)
    let end = try Self.entryKey(last) + [0]
    let rows = try await database.scanKeys(from: start, to: end)
    rowsRead.add(rows.count)
    return try rows.compactMap { try Self.decodeEntryRow($0, after: index) }.sorted { $0.index < $1.index }
  }

  /// Reads the longest prefix of the retained suffix strictly after `index`
  /// whose stored keys and values fit in `maximumBytes`.
  ///
  /// One entry larger than the budget is still returned whole: a log entry is
  /// atomic, so splitting it would corrupt replication. The scan stops before
  /// the first entry that does not fit rather than reading the unbounded tail.
  func entries(after index: Number, maximumBytes: Int) async throws -> [ReplicationEntry] {
    guard maximumBytes > 0 else { return [] }
    let (start, end) = try suffixRange(after: index)
    var entries: [ReplicationEntry] = []
    var bytes = 0
    try await database.scan(from: start, to: end) { row in
      rowsRead.add(1)
      guard let entry = try Self.decodeEntryRow(row, after: index) else { return true }
      let entryBytes = row.key.count + row.value.count
      if !entries.isEmpty, bytes + entryBytes > maximumBytes { return false }
      entries.append(entry)
      bytes += entryBytes
      return true
    }
    return entries
  }

  /// Removes the entry at `index` and every later entry after a conflict.
  ///
  /// Membership rollback is the one place that still inspects retained entry
  /// history: the truncated suffix can contain the newest membership entry,
  /// and the replacement position has to name the membership before it. The
  /// scan is confined to entries before the conflict and happens only on this
  /// rare conflict path.
  public func truncate(from index: Number) async throws {
    let prefix = try KeyEncoder.encodeTuple([.text("r"), .text("log")])
    let snapshotValue = try await readValue(Self.stateKey("snapshot"))
    let snapshot = try snapshotValue.map { try Self.decodeSnapshot($0) }
    let firstRetained = try snapshot.map { try Self.incremented($0.index) } ?? Number(1)

    var tipEntry: ReplicationEntry?
    var membershipIndex: Number?
    var members: [Member]?
    if firstRetained < index {
      try await database.scan(from: try Self.entryKey(firstRetained), to: try Self.entryKey(index)) { row in
        rowsRead.add(1)
        guard let entry = try Self.decodeEntryRow(row, after: .zero), entry.index < index else { return true }
        tipEntry = entry
        if let entryMembers = entry.members {
          membershipIndex = entry.index
          members = entryMembers
        }
        return true
      }
    }

    let position: ReplicationLogPosition
    if let tipEntry {
      position = ReplicationLogPosition(index: tipEntry.index, term: tipEntry.term, membershipIndex: membershipIndex, members: members)
    } else if let snapshot {
      position = ReplicationLogPosition(index: snapshot.index, term: snapshot.term, membershipIndex: nil, members: nil)
    } else {
      position = ReplicationLogPosition(index: .zero, term: .zero, membershipIndex: nil, members: nil)
    }

    var batch = WriteBatch()
    try await database.scan(from: try Self.entryKey(index), to: DocumentCollection.upperBound(after: prefix)) { row in
      rowsRead.add(1)
      let tuple = try KeyDecoder.decodeTuple(row.key)
      if tuple.count == 3, case .number(let number) = tuple[2], number >= index { batch.delete(row.key) }
      return true
    }
    try putPosition(position, into: &batch)
    try await database.writeBatch(batch)
  }

  /// Replaces the snapshot marker and drops entries included by that snapshot.
  ///
  /// This is compaction: entries after the snapshot stay retained and the
  /// durable tip does not move. A membership entry compacted into the snapshot
  /// stops being the log's retained membership record; recovery then inherits
  /// the snapshot's membership exactly as a whole-log scan did.
  public func store(snapshot: ReplicationSnapshot) async throws {
    let value = try Self.snapshotValue(snapshot)
    var batch = WriteBatch()
    batch.put(Array(try ValueCodec.encode(value)), for: Self.stateKey("snapshot"))

    // Compaction can also be the first new-format write to a legacy log.
    // Migrate before moving the snapshot marker so a live tail after the
    // snapshot keeps its durable tip instead of being mistaken for absent.
    var position = try await position()
    if snapshot.index >= position.index {
      position = ReplicationLogPosition(index: snapshot.index, term: snapshot.term, membershipIndex: nil, members: nil)
    } else if let membershipIndex = position.membershipIndex, membershipIndex <= snapshot.index {
      position.membershipIndex = nil
      position.members = nil
    }
    try putPosition(position, into: &batch)

    // The lower bound is just past the previous snapshot: the entries it
    // covered were deleted when it was stored, so scanning from the start of
    // the log walked the tombstones of every entry ever compacted, on every
    // compaction (on a busy leader, nearly every commit). In Cairn's server
    // that scan was most of each commit (2026-12-07). The upper bound is
    // immediately after the snapshot's own hypothetical entry key. Retained
    // entries after it, including the live tail that can be arbitrarily
    // large, are outside the scan rather than read and filtered.
    let previous = try await readValue(Self.stateKey("snapshot")).map { try Self.decodeSnapshot($0) }
    let start: [UInt8]
    if let previous, previous.index < snapshot.index {
      start = try Self.entryKey(previous.index) + [0]
    } else {
      start = try KeyEncoder.encodeTuple([.text("r"), .text("log")])
    }
    let end = try Self.entryKey(snapshot.index) + [0]
    try await database.scan(from: start, to: end) { row in
      rowsRead.add(1)
      let tuple = try KeyDecoder.decodeTuple(row.key)
      if tuple.count == 3, case .number(let number) = tuple[2], number <= snapshot.index { batch.delete(row.key) }
      return true
    }
    try await database.writeBatch(batch)
  }

  /// Installs a snapshot as the complete log, discarding every retained entry.
  ///
  /// Followers receiving a leader snapshot must not keep a divergent suffix
  /// past the snapshot index. Deleting the suffix and writing the new position
  /// in the same batch makes installation atomic across a crash.
  public func install(snapshot: ReplicationSnapshot) async throws {
    let value = try Self.snapshotValue(snapshot)
    var batch = WriteBatch()
    batch.put(Array(try ValueCodec.encode(value)), for: Self.stateKey("snapshot"))
    try putPosition(ReplicationLogPosition(index: snapshot.index, term: snapshot.term, membershipIndex: nil, members: nil), into: &batch)
    let prefix = try KeyEncoder.encodeTuple([.text("r"), .text("log")])
    try await database.scan(from: prefix, to: DocumentCollection.upperBound(after: prefix)) { row in
      rowsRead.add(1)
      batch.delete(row.key)
      return true
    }
    try await database.writeBatch(batch)
  }

  /// Closes the replication log database.
  public func close() async throws { try await database.close() }

  /// The ordered byte range holding entry records strictly after `index`.
  private func suffixRange(after index: Number) throws -> (start: [UInt8], end: [UInt8]) {
    let prefix = try KeyEncoder.encodeTuple([.text("r"), .text("log")])
    // Same-arity tuple keys are never prefixes of one another, so appending a
    // zero byte starts immediately after the hypothetical entry at `index`
    // while still ordering before every later entry. Compacted entries in
    // front of it are never opened.
    return (try Self.entryKey(index) + [0], try DocumentCollection.upperBound(after: prefix))
  }

  /// Decodes one row when it is a live log entry after `index`.
  private static func decodeEntryRow(_ row: KeyValue, after index: Number) throws -> ReplicationEntry? {
    let tuple = try KeyDecoder.decodeTuple(row.key)
    guard tuple.count == 3, case .number(let number) = tuple[2], number > index else { return nil }
    guard case .document(let value) = try ValueCodec.decode(Data(row.value)) else {
      throw KwiftDBError.corruptStorage("replication entry value is not a document")
    }
    return try decodeEntry(index: number, value: .document(value))
  }

  private func readValue(_ key: [UInt8]) async throws -> Value? {
    rowsRead.add(1)
    guard let data = try await database.readKey(key) else { return nil }
    return try ValueCodec.decode(Data(data))
  }

  private func readNumber(_ key: [UInt8]) async throws -> Number? {
    guard let value = try await readValue(key) else { return nil }
    guard case .number(let number) = value else { throw KwiftDBError.corruptStorage("replication state is not numeric") }
    return number
  }

  private func readPosition() async throws -> ReplicationLogPosition? {
    guard let value = try await readValue(Self.stateKey("position")) else { return nil }
    return try Self.decodePosition(value)
  }

  private func putPosition(_ position: ReplicationLogPosition, into batch: inout WriteBatch) throws {
    batch.put(Array(try ValueCodec.encode(Self.positionValue(position))), for: Self.stateKey("position"))
  }

  private static func positionValue(_ position: ReplicationLogPosition) throws -> Value {
    var fields = [
      DocumentField("index", .number(position.index)),
      DocumentField("term", .number(position.term)),
    ]
    if let membershipIndex = position.membershipIndex, let members = position.members {
      fields.append(DocumentField("membershipIndex", .number(membershipIndex)))
      fields.append(DocumentField("members", .list(try ReplicationMessage.memberValues(members))))
    }
    return .document(try Document(fields))
  }

  private static func decodePosition(_ value: Value) throws -> ReplicationLogPosition {
    guard case .document(let document) = value, case .number(let index)? = document["index"],
          case .number(let term)? = document["term"] else {
      throw KwiftDBError.corruptStorage("malformed replication position")
    }

    let membershipIndex: Number?
    if let indexValue = document["membershipIndex"] {
      guard case .number(let number) = indexValue else {
        throw KwiftDBError.corruptStorage("replication position membership index is not numeric")
      }
      membershipIndex = number
    } else {
      membershipIndex = nil
    }

    let members: [Member]?
    if let membersValue = document["members"] {
      guard case .list(let values) = membersValue else {
        throw KwiftDBError.corruptStorage("replication position members are not a list")
      }
      members = try values.map(ReplicationMessage.member)
    } else {
      members = nil
    }
    guard (membershipIndex == nil) == (members == nil) else {
      throw KwiftDBError.corruptStorage("replication position membership is incomplete")
    }
    return ReplicationLogPosition(index: index, term: term, membershipIndex: membershipIndex, members: members)
  }

  private static func incremented(_ number: Number) throws -> Number {
    guard let text = number.unsignedIntegerText else { throw KwiftDBError.corruptStorage("replication counter is not unsigned") }
    return try Number(DatabaseUInt(text).incremented().description)
  }

  private static func stateKey(_ name: String) -> [UInt8] {
    KeyEncoder.encodeTextTuple(["r", name])
  }

  private static func entryKey(_ index: Number) throws -> [UInt8] {
    try KeyEncoder.encodeTuple([.text("r"), .text("log"), .number(index)])
  }

  private static func entryDocument(_ entry: ReplicationEntry) throws -> Document {
    var fields = [DocumentField("term", .number(entry.term)), DocumentField("batch", .bytes(Array(entry.batch))), DocumentField("notes", .list(entry.notes))]
    if let members = entry.members { fields.append(DocumentField("members", .list(try ReplicationMessage.memberValues(members)))) }
    return try Document(fields)
  }

  private static func decodeEntry(index: Number, value: Value) throws -> ReplicationEntry {
    guard case .document(let document) = value, case .number(let term)? = document["term"],
          case .bytes(let batch)? = document["batch"], case .list(let notes)? = document["notes"] else {
      throw KwiftDBError.corruptStorage("malformed persisted replication entry")
    }
    let members: [Member]?
    if case .list(let items)? = document["members"] { members = try items.map(ReplicationMessage.member) }
    else { members = nil }
    return try ReplicationEntry(index: index, term: term, batchPayload: Data(batch), notes: notes, members: members)
  }

  private static func snapshotValue(_ snapshot: ReplicationSnapshot) throws -> Value {
    .document(try Document([
      DocumentField("index", .number(snapshot.index)), DocumentField("term", .number(snapshot.term)),
      DocumentField("members", .list(try ReplicationMessage.memberValues(snapshot.members))),
    ]))
  }

  private static func decodeSnapshot(_ value: Value) throws -> ReplicationSnapshot {
    guard case .document(let document) = value, case .number(let index)? = document["index"],
          case .number(let term)? = document["term"], case .list(let values)? = document["members"] else {
      throw KwiftDBError.corruptStorage("malformed replication snapshot")
    }
    return ReplicationSnapshot(index: index, term: term, members: try values.map(ReplicationMessage.member))
  }
}

/// A count of rows read, safe to bump from any thread (``ReplicationLog/rowsRead``).
final class RowCounter: @unchecked Sendable {
  private let lock = NSLock()
  private var value = 0

  /// The rows counted so far.
  var count: Int {
    lock.lock()
    defer { lock.unlock() }
    return value
  }

  func add(_ rows: Int) {
    lock.lock()
    defer { lock.unlock() }
    value += rows
  }
}
