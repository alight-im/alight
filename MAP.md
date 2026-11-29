# Map of Alight

What this mirror of the Alight monorepo holds. The monorepo lives in Cairn;
this mirror publishes the folders in `GITHUB_MIRROR_ALLOW_LIST.txt`.

| Folder | Holds |
| --- | --- |
| [`apps/`](apps/MAP.md) | KCode (the KiOS Xcode) and Kira Live |
| [`infrastructure/`](infrastructure/MAP.md) | Cairn (`cairn-swift`), the version control and review server this repository lives in, and MeshScale, the WireGuard mesh |
| [`kios/`](kios/MAP.md) | `KCompression`, Apple's Compression framework for Linux and Windows |
| [`kira-packages/`](kira-packages/MAP.md) | Kira libraries: UI, layout, rendering, the database, IPC, the AI SDK, the system packages, argument parsing, KiraCode and the skill bench |
| [`languages/`](languages/MAP.md) | The Kira Language Framework (KLF) and the languages hosted on it: Kira, KArc |
| [`swift-packages/`](swift-packages/MAP.md) | Swift libraries: the AI SDK, ModelBoard, ChatGPT subscriptions, AlightKeys, KwiftDB, Kten, Klist, KwiftLog, SwallowedErrorCheck |
| [`tessera-packages/`](tessera-packages/MAP.md) | Tessera OS itself, as packages: the Tarwin kernel, boot loader, architecture ports, drivers and conformance suite under `tarwin/`, and the Linux-based system build with its services, command-line tools and system apps |

Files at the top:

- `.github/workflows/`: the mirror's CI — `ci.yml` builds and tests the
  published Swift packages a push dirties (`.github/scripts/detect_dirty.swift`
  walks the mirror's package graph) and uploads the registered release
  products' latest Linux binaries as Actions artifacts on every push. Its
  weekly scheduled run treats every package as dirty, so environmental drift
  in otherwise undisturbed packages gets a full-matrix verdict that belongs to
  no push. `release.yml` makes a tagged binary release of one published
  package on demand, after registered validation, reproducible scratch builds
  and exact asset verification pass.
- `AGENTS.md`: rules for every agent working here.
- `README.md`: what is here and how to build it.
- `RELEASES.md`: the release policy: CI publication gates, Tarwin train
  metadata, package versions and release-note rotation.
- `GITHUB_MIRROR_ALLOW_LIST.txt`: what this mirror publishes.
