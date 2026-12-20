# Alight

**A language, an operating system, and the tools to build them.**

Alight brings together [Kira](languages/klf-kira), [Tessera](tessera-packages/tessera),
[Cairn](infrastructure/cairn-external), and the libraries and infrastructure
around them. The projects range from programming language tooling and graphics
to version control, networking, and storage.

This repository is developed with [Cairn VCS](infrastructure/cairn-external).

## Explore the projects

| Project | What you'll find |
| --- | --- |
| [Kira](languages/klf-kira) | A programming language built on the [Kira Language Framework](languages/kira-language-framework), alongside [KArc](languages/karc). |
| [Tessera](tessera-packages/tessera) | An operating system built on the Linux kernel with its own Kira userland, services, tools, and applications. |
| [Tarwin](tessera-packages/tarwin) | Kernel, boot loader, architecture ports, drivers, and conformance work. |
| [Cairn](infrastructure/cairn-external) | A Swift client for version control and review, with a CLI, workspace daemon, and filesystem integrations for macOS, Linux, and Windows. |
| [MeshScale](infrastructure/meshscale) | A Swift mesh networking system with WireGuard, peer discovery, relays, and DNS. |
| [KCode](apps/kcode) | Build tooling for Swift packages and KiOS destinations. |
| [Kira Live](apps/kira-live) | A live device and shell for receiving Kira app builds. |

## Libraries

The repository includes building blocks for applications and systems:

- [Ember](kira-packages/ember) is a graphics foundation for Kira, with Metal
  and Vulkan backends.
- [KiraDB](kira-packages/kira-db), [Kira IPC](kira-packages/kira-ipc),
  and [Kira System](kira-packages/kira-system) provide database, communication,
  and system interfaces for Kira programs.
- [KwiftDB](swift-packages/kwift-db) is a Swift key-value store with
  replication. [Kten](swift-packages/kten) is a typed binary encoding.
- The [Swift AI SDK](swift-packages/ai-sdk) and [ModelBoard](swift-packages/model-board)
  provide model-provider integrations and model metadata.
- [KwiftLog](swift-packages/kwift-log), [Klist](swift-packages/klist),
  [AlightKeys](swift-packages/alight-keys), and
  [SwallowedErrorCheck](swift-packages/swallowed-error-check) support logging,
  structured data, key management, and error checking.

## Getting started

Each project has its own source, build requirements, and instructions. A few
starting points:

- [Build the Cairn client](infrastructure/cairn-external/README.md)
- [Explore the Kira language](languages/klf-kira/README.md)
- [Explore Tessera](tessera-packages/tessera/README.md)
- [Build MeshScale](infrastructure/meshscale/README.md)
- [Explore KCode](apps/kcode/README.md)

These projects are at different stages of development. See the individual
project directories for their current capabilities and requirements.

## License

Projects use the Library or Platform tier of the Alight Public Source License
unless their own notices say otherwise. The Platform tier places conditions
on some commercial hosting and device distribution. See the applicable
project license and third-party notices for the full terms.
