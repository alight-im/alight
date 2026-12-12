//! The FUSE shim's portable surface — `fuse.rs`'s wire constants,
//! marshalling helpers and `InodeJournal`'s path↔inode bookkeeping are
//! compiled on every POSIX host even though `CairnFuse` itself only
//! builds on Linux, so they are unit-tested here.

import Foundation
import Testing

@testable import CairnExternalFramework

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#endif

#if canImport(Darwin) || canImport(Glibc)

  @Suite("fuse shim")
  struct FuseShimTests {
    /// `FUSE_SET_ATTR_*` (`fuse_lowlevel.h`) — the `to_set` bits the
    /// kernel sends must line up with the names `setattr` reads.
    @Test
    func testSetAttrMasksMatchKernelBits() {
      #expect(FuseSetAttr.mode == 1 << 0)
      #expect(FuseSetAttr.size == 1 << 3)
      #expect(FuseSetAttr.atime == 1 << 4)
      #expect(FuseSetAttr.mtime == 1 << 5)
      #expect(FuseSetAttr.atimeNow == 1 << 7)
      #expect(FuseSetAttr.mtimeNow == 1 << 8)
    }

    /// `to_attr`'s `kind_of` — `S_IFDIR`, `S_IFLNK`, `S_IFREG`.
    @Test
    func testFileTypeBits() {
      #expect(fuseFileTypeBits(fileStat(isDirectory: true)) == 0o040_000)
      #expect(fuseFileTypeBits(fileStat(isSymbolicLink: true)) == 0o120_000)
      #expect(fuseFileTypeBits(fileStat()) == 0o100_000)
    }

    /// `mode & !umask` — what `mkdir`/`create` pass to the backing folder.
    @Test
    func testMaskedMode() {
      #expect(fuseMaskedMode(0o777, umask: 0o022) == 0o755)
      #expect(fuseMaskedMode(0o664, umask: 0o002) == 0o664)
      #expect(fuseMaskedMode(0o600, umask: 0) == 0o600)
    }

    /// sec+nsec marshalling — `setattr`'s `TimeOrNow` conversion.
    @Test
    func testAttrDate() {
      #expect(
        fuseAttrDate(seconds: 1_700_000_000, nanoseconds: 500_000_000)
          .timeIntervalSince1970 == 1_700_000_000.5)
      #expect(fuseAttrDate(seconds: -1, nanoseconds: 0).timeIntervalSince1970 == -1)
    }

    /// `Err::from` — the errno hides in the message's `strerror` text.
    @Test
    func testErrnoRecoveredFromStrerrorText() {
      let missing = ClientError(
        "stat /gone", underlying: ClientError(String(cString: strerror(ENOENT))))
      #expect(posixErrorCode(of: missing) == ENOENT)
      let directory = ClientError(
        "open /dir", underlying: ClientError(String(cString: strerror(EISDIR))))
      #expect(posixErrorCode(of: directory) == EISDIR)
      // Backing lookups manufacture their own not-found error; the kernel
      // must still see ENOENT so `open(O_CREAT)` proceeds to `create`.
      #expect(posixErrorCode(of: ClientError("no such file: /missing")) == ENOENT)
      #expect(posixErrorCode(of: ClientError("something else entirely")) == EIO)
    }

    /// `Inodes::ino` — the root is 1; every other path gets the next
    /// number, and asking again is stable.
    @Test
    func testInodeJournalAssignsStableNumbers() async {
      let journal = InodeJournal(journal: nil)
      #expect(await journal.number(for: "") == 1)
      #expect(await journal.number(for: "a") == 2)
      #expect(await journal.number(for: "a") == 2)
      #expect(await journal.number(for: "b/c") == 3)
      #expect(await journal.path(of: 3) == "b/c")
      #expect(await journal.path(of: 99) == nil)
    }

    /// `Inodes::forget` — the number is released and stops resolving.
    @Test
    func testInodeJournalForgetReleasesNumber() async {
      let journal = InodeJournal(journal: nil)
      let number = await journal.number(for: "gone")
      await journal.forget("gone")
      #expect(await journal.path(of: number) == nil)
      // Forgetting what was never numbered is a no-op.
      await journal.forget("never")
    }

    /// `Inodes::rename` — a moved directory keeps its numbers for itself
    /// and everything under it.
    @Test
    func testInodeJournalRenameMovesSubtree() async {
      let journal = InodeJournal(journal: nil)
      let directory = await journal.number(for: "d")
      let nested = await journal.number(for: "d/f.txt")
      let sibling = await journal.number(for: "dx")
      await journal.rename(from: "d", to: "e")
      #expect(await journal.path(of: directory) == "e")
      #expect(await journal.path(of: nested) == "e/f.txt")
      // `d` prefixes `dx` textually but is not its parent — untouched.
      #expect(await journal.path(of: sibling) == "dx")
      #expect(await journal.number(for: "e/f.txt") == nested)
    }

    /// The journal file replays: a restarted daemon hands out the numbers
    /// it had before.
    @Test
    func testInodeJournalReplaysJournal() async throws {
      let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("inodes-\(UUID().uuidString)")
      defer {
        do {
          try FileManager.default.removeItem(at: file)
        } catch {
          noteFailure("clean up \(file.path(percentEncoded: false))", error)
        }
      }
      let before = InodeJournal(journal: file)
      let known = await before.number(for: "x/y")
      let after = InodeJournal(journal: file)
      #expect(await after.number(for: "x/y") == known)
      #expect(await after.path(of: known) == "x/y")
      // New assignments continue above the replayed range.
      let fresh = await after.number(for: "z")
      #expect(fresh > known)
    }

    /// Dead rewrites compact while the journal is live, and appends after
    /// the replacement still replay: a build cannot grow the file without
    /// bound merely by creating and removing numbered files.
    @Test
    func testInodeJournalCompactsWhileRunning() async throws {
      let file = FileManager.default.temporaryDirectory
        .appendingPathComponent("inodes-\(UUID().uuidString)")
      defer {
        do {
          try FileManager.default.removeItem(at: file)
        } catch {
          noteFailure("clean up \(file.path(percentEncoded: false))", error)
        }
      }
      let running = InodeJournal(journal: file)
      for index in 0 ..< 600 {
        _ = await running.number(for: "temporary/\(index)")
        await running.forget("temporary/\(index)")
      }
      let survivor = await running.number(for: "temporary/survivor")
      let replayed = InodeJournal(journal: file)
      #expect(await replayed.number(for: "temporary/survivor") == survivor)
      let text = try String(contentsOf: file, encoding: .utf8)
      #expect(text.split(separator: "\n").count < 100)
    }

    private func fileStat(
      isFile: Bool = true, isDirectory: Bool = false,
      isSymbolicLink: Bool = false
    ) -> FileStat {
      FileStat(
        isFile: isFile, isDirectory: isDirectory,
        isSymbolicLink: isSymbolicLink, size: 0, mode: 0o644, inode: 0,
        owner: 0, group: 0, links: 1, modifiedSeconds: 0, modifiedNanoseconds: 0,
        accessedSeconds: 0, accessedNanoseconds: 0,
        changedSeconds: 0, changedNanoseconds: 0)
    }
  }

#endif
