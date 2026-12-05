# 26.12.1

**Project:** KwiftDB  
**Release week:** 2026-12-01 – 2026-12-07

## Highlights

- KwiftDB, the replicated database with its sync server, replicas and sync over QUIC (`KwiftDBQUIC`), moved into the Tessera monorepo and is published as `tessera-os/kwift-db`.

- New tables are written in the **KIRADB02** sorted-table format: entries store only the key suffix past the previous key's shared prefix, data blocks are LZ4-compressed when that shrinks them (raw otherwise), and the block index keeps each block's shortest separator instead of its full last key. On document-shaped data a table shrinks about **6×** (654 KB → 103 KB in the format test). Data blocks grew to 32 KiB with a smaller block cache. All KIRADB01 tables remain readable, and the KiraDB spec (section 5.5) now documents both formats.

## Fixed

- The QUIC replication fixture reserves loopback UDP ports through SwiftNIO instead of Darwin's `sockaddr_in6`, so the Linux CI test build uses the same portable socket implementation as the transport rather than failing on Apple-only C types.

- The QUIC transport tests generate their loopback P-256 root and server certificates in Swift when the test process starts, so end-to-end TLS coverage no longer depends on committed private-key material, expiring PEM fixtures or a shell regeneration script.

- Range scans now stream through the same bounded merge as `scanEach` instead of materializing every version in the range before sorting it, and scan/verification block reads use the separate scan cache rather than evicting hot point-read blocks.

- Database verification and table scrubbing read one sorted-table block at a time rather than materializing whole tables, so migration preflight and damage scrubbing stay bounded on databases larger than memory; validation also rejects entries ordered wrongly across a block boundary.

- Point reads are no longer CPU-bound on stores of a few hundred MiB: the point-read cache keeps 2,048 blocks (64 MiB) instead of 256 (8 MiB). At 256, nearly every lookup missed and decoded a whole 32 KiB block, which took over half of Cairn's CPU and made its listings take minutes.

- Replica sync transitions reconcile ordered holds with a streaming merge and stream release deletions instead of materializing each stored range first. A large unchanged hold now retains only the differences it must write rather than a second copy of every row in the range.

- Replication snapshot installation streams one consistent full keyspace in ordered byte-bounded pieces rather than encoding the whole database as one install frame. Full-keyspace scans and replacement cover keys at and beyond `[UInt8.max]`, and snapshot pieces with inconsistent metadata are rejected instead of installing a mixed snapshot.

- Replication-log suffix reads, conflict truncation and snapshot retention now scan only the numeric entry range they act on. Compacting or following a long log no longer reads entries that the operation is guaranteed to ignore.

- Replication append messages carry one byte-bounded piece of a long log suffix rather than the whole tail in one frame. Oversized single entries still replicate whole because entries are atomic, acknowledgements chain the next piece immediately instead of waiting for one heartbeat per piece, and commit advancement reads only the log prefix that can already have a majority.

- Followers no longer reread their whole retained replication log for every heartbeat or ordinary append, and the entries of one append are written as one durable batch instead of one synchronized commit per entry. Restarting or replaying an overlapping append keeps the newest logged membership rather than restoring an older one. Only a conflicting append, which can remove the entry that carried the current membership, scans that history again.

- Elections and vote decisions no longer reread the whole retained replication log to find the node's newest position: the node already tracks that position on every append, truncation and snapshot installation, so a vote round over a long log costs one point read for the newest entry's term rather than a scan of every entry.

- Replication recovery now persists the log tip and newest retained membership in the same synchronized batches that move them, so restarting a follower is constant in the retained log's length after a one-time compatibility migration. Installing a leader snapshot also discards a divergent retained suffix atomically instead of letting it reappear as the follower's newest log entries after restart.

## Added

- `Replica.keepLingering(_:)`: keeps up to a given number of queries subscribed after `unsubscribe`, newest kept. Subscribing again with the same name and arguments takes the lingering query back with its current result and readiness, so a page opened again shows at once with no round trip. Lingering queries report no events; the oldest past the limit are unsubscribed for real. The default, 0, keeps the spec's behaviour. `names` limits it to some queries, so one-off subscriptions (a search per keystroke) end at once instead of pushing the others out.

- `ReplicationCoordinator.changeMembers(_:)`: appends one addition or removal to the group membership as the leader and answers with the committed index once this member has applied it, so applications can change the group without reaching past the coordinator to `ReplicationNode`.

- CI on macOS 27, the iOS 27 simulator and Linux (x86_64 and aarch64), and the weekly source release.

## Validation

- Targeted `swift test --filter 'SortedTableValidationTests|StorageDamageContainmentTests'` passed all 4 tests.

- Targeted `swift test --filter ReplicationLogScanTests` passed all 3 tests.

- Targeted `swift test --filter ReplicationPositionTests` passed all 6 tests.

- The new CI had not run yet when these notes were written.
