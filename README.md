# Alight

**An operating system, the language it's written in, and the version
control system it lives in. Built by a very small team working with a lot of
agents.**

This is the public mirror of the [Alight](https://alight.im) monorepo. The
repository itself doesn't live in git: it lives in **Cairn**, our own version
control and review system, which mirrors these folders here. What's published
is exactly what [`GITHUB_MIRROR_ALLOW_LIST.txt`](GITHUB_MIRROR_ALLOW_LIST.txt)
lists.

Projects carry the Library or Platform tier of the Alight Public Source
License unless their own notices say otherwise. The Platform tier restricts
certain commercial hosting and device distribution; see each project's
license and third-party notices for its terms.

## What's here

| | |
| --- | --- |
| **[Cairn](infrastructure/cairn-external)** | Version control and review, rebuilt from the ground up in Swift. One history on a server, no staging area, per-path review, and workspaces that are a real file system (FSKit on macOS, FUSE on Linux, Cloud Files on Windows) and download a file only when something opens it. It mirrors any folder to git; this repository is that mirror. |
| **[Tessera OS](tessera-packages/tessera)** | An operating system on the Linux kernel with a userland of its own, written in Kira: no inherited init, shell or package manager. Services, drivers, a display server, apps, an installer. |
| **[Kira](languages/klf-kira)** | The language Tessera is written in, hosted on the **[Kira Language Framework](languages/kira-language-framework)** (KLF), which also hosts **[KArc](languages/karc)**. |
| **[Kira libraries](kira-packages)** | GPU UI, layout, rendering, animation, IPC, a database and an AI SDK for Kira programs. |
| **[MeshScale](infrastructure/meshscale)** | A mesh VPN in pure Swift: its own WireGuard engine, NAT traversal, relays, Magic DNS, and federation between meshes. |
| **[kcode](apps/kcode)** | Our build tool. |

### Swift libraries

| | |
| --- | --- |
| [KwiftDB](swift-packages/kwift-db) | A sorted key-value store with replication |
| [Kten](swift-packages/kten) | A typed binary encoding |
| [kwift-log](swift-packages/kwift-log) | Structured logging |
| [AI SDK](swift-packages/ai-sdk) | One Swift API over many model providers |
| [model-board](swift-packages/model-board) | Models, providers and what they support |
| [ai-subscriptions](swift-packages/ai-subscriptions) | Use a ChatGPT subscription from Swift |
| [swallowed-error-check](swift-packages/swallowed-error-check) | A build check for errors that are caught and dropped |
| [KCompression](kios/KCompression) | Apple's Compression framework (LZFSE) in pure Swift, for Linux and Windows |

## How it's built

- **Agents do most of the typing.** Every project has an `AGENTS.md`, and
  they're all here, along with every `MAP.md`. The rules are strict:
  - Swift 6 with full concurrency checking and no escape hatches;
  - typed errors, never `try?`;
  - tests that check behavior, never constants.
- **Review is per path.** A change lands once every file it touches is
  approved by someone who may review that path.
- **Everything scales with the change, not the repository.** Status, sync,
  review and mirroring cost what changed.

Commits here are titled **Sync Cairn to GitHub Repo** and credit the people
behind them as co-authors.

Versions are Year.Month.Week (`26.12.1`).
