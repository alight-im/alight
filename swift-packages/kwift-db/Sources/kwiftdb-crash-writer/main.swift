import Foundation
import KwiftDB

// The writer `ReplicationCrashRecoveryTests` kills mid-write: a lone
// replication member that writes `key-<n>` = `value-<n>` from a starting `n`,
// one acknowledged write after another, and records each acknowledged `n`
// in a progress file, until it is killed. A small log retention makes the
// log compact every few writes, so a kill lands in and around compactions.
//
// Usage: kwiftdb-crash-writer <data dir> <replication dir> <progress file> <first n>
let arguments = CommandLine.arguments
guard arguments.count == 5, let first = Int(arguments[4]) else {
  FileHandle.standardError.write(Data("usage: kwiftdb-crash-writer <data> <replication> <progress> <first>\n".utf8))
  exit(2)
}
let database = try Database(directory: URL(fileURLWithPath: arguments[1]))
let group = try Group(members: [Member(id: "solo", address: "http://127.0.0.1:1")], me: "solo")
let node = try ReplicationNode(
  group: group, database: database, replicationDirectory: URL(fileURLWithPath: arguments[2]),
  logRetention: ReplicationLogRetention(retainedAppliedEntries: 16, compactionStep: 32))
try await node.start()
FileManager.default.createFile(atPath: arguments[3], contents: nil)
let progress = try FileHandle(forWritingTo: URL(fileURLWithPath: arguments[3]))
var index = first
while true {
  var batch = WriteBatch()
  batch.put(Array("value-\(index)".utf8), for: Array(String(format: "key-%08d", index).utf8))
  // A second key in the same batch, so a batch is never half applied.
  batch.put(Array("pair-\(index)".utf8), for: Array(String(format: "pair-%08d", index).utf8))
  guard case .appended = try await node.submit(batch) else {
    FileHandle.standardError.write(Data("the lone leader refused write \(index)\n".utf8))
    exit(1)
  }
  try progress.write(contentsOf: Data("\(index)\n".utf8))
  index += 1
}
