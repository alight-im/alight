# 26.11.2

**Project:** KwiftDB  
**Release week:** 2026-11-09 – 2026-11-15

## Highlights

- KwiftDB, the replicated database with its sync server, replicas and sync over QUIC (`KwiftDBQUIC`), moved into the Tessera monorepo and is published as `tessera-os/kwift-db`.

- New tables are written in the **KIRADB02** sorted-table format: entries store only the key suffix past the previous key's shared prefix, data blocks are LZ4-compressed when that shrinks them (raw otherwise), and the block index keeps each block's shortest separator instead of its full last key. On document-shaped data a table shrinks about **6×** (654 KB → 103 KB in the format test). Data blocks grew to 32 KiB with a smaller block cache. All KIRADB01 tables remain readable, and the KiraDB spec (section 5.5) now documents both formats.

## Added

- `SyncHost` can opt in to transient bidirectional streams on an authenticated
  sync connection. `SyncLink.withTransientStream` opens one after the welcome;
  bytes are not stored or replayed, writes respect backpressure, and the
  application negotiates support and frames its own data. Existing sync-only
  hosts still reject additional streams. Replacing or ending a session closes
  its streams, and a per-connection limit bounds the number in use.

- `Replica.keepLingering(_:)`: keeps up to a given number of queries subscribed after `unsubscribe`, newest kept. Subscribing again with the same name and arguments takes the lingering query back with its current result and readiness, so a page opened again shows at once with no round trip. Lingering queries report no events; the oldest past the limit are unsubscribed for real. The default, 0, keeps the spec's behaviour. `names` limits it to some queries, so one-off subscriptions (a search per keystroke) end at once instead of pushing the others out.

- `ReplicationCoordinator.changeMembers(_:)`: appends one addition or removal to the group membership as the leader and answers with the committed index once this member has applied it, so applications can change the group without reaching past the coordinator to `ReplicationNode`.

- CI on macOS 27, the iOS 27 simulator and Linux (x86_64 and aarch64), and the weekly source release.

## Validation

- The new CI had not run yet when these notes were written.
