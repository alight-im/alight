# Kira Live

Kira Live is a shell you push an app to while you write it. It runs a device
that accepts `kira push <address>` from any machine that can reach it and runs
each version of the app as it lands, with its status and an event log on
screen.

| Directory | What it holds |
| --- | --- |
| `app/Device` | The live device: the runtime that runs pushed apps, and its events |
| `app/Models` | The device's status |
| `app/Views` | The window: the push command, the status card and the event log |

Kira Live is a KiraUI app (`kind: .App`) built with the LLVM backend for the
host:

```sh
kira build
```

It depends on KiraUI by path (`../../kira-packages/kira-ui`), so it builds in
the Tessera monorepo layout. `RELEASE.md` holds the current week's notes;
end-to-end execution of pushed apps is not verified yet. Kira Live is
developed in the Tessera monorepo and mirrored here by Cairn.
