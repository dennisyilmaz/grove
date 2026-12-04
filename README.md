# Grove

One small tab for every Claude Code agent running on your Mac.

Grove sits at the edge of the screen. When an agent stops and needs something from you, the tab
turns orange. Press Option-Space, answer, and it carries on. You do not go looking through
terminal tabs to find out who is stuck.

It runs on your own Claude Code install and subscription. There is no API key and no server.

## What you get

- **Every agent in one list.** Sessions Grove runs, and the ones already open in your terminals.
  Message any of them from the panel. For a terminal session, Grove types it into Ghostty for you.
- **Conversations.** Click an agent to read what it has said, rendered as Markdown, and reply there.
  Start a message with `!` to run a shell command in that agent's project.
- **One card per stopped agent.** A permission, a choice, a question it asked in plain words, a
  step only you can do, or an offer of what to do next. Each card is answered in one step.
- **The keyboard path.** Option-Space, then Return to allow or Escape to deny. A command that
  looks risky asks for Touch ID first.
- **Sessions that survive.** Quit Grove or lose a session, and it offers to resume where it was.
- **Memory between sessions.** The `grove` command keeps what a terminal knew across `/clear`.

## Install

1. Download **[Grove.dmg](https://github.com/dennisyilmaz/grove/releases/latest/download/Grove.dmg)**.
2. Open it and drag Grove to Applications.
3. Open Grove. A short setup checks for Claude Code, connects your terminal sessions, and can
   start Grove when you log in.

Requires macOS 26 and a signed-in [Claude Code](https://claude.com/claude-code). Grove is signed
and notarized by Apple, and runs on Apple Silicon and Intel.

Connecting terminal sessions adds three hooks to `~/.claude/settings.json`, with a backup beside
it. They do nothing while Grove is closed. Disconnect them from Grove's setup (… menu, Set Up Grove).

The optional `grove` command line tool needs Node 24 and pnpm:

```sh
pnpm install && pnpm build
node apps/cli/scripts/install.mjs   # links ~/.local/bin/grove and installs its hooks
```

## Layout

| Path | What it is |
| --- | --- |
| `apps/tab` | Grove, the macOS app. Swift, AppKit and SwiftUI. |
| `apps/cli` | The `grove` command: handoff, agent list, project memory. No runtime dependencies. |
| `docs` | The spec. Start with [docs/grove-tab.md](docs/grove-tab.md). |

## Development

```sh
cd apps/tab && swift test        # unit tests
apps/tab/scripts/bundle.sh       # signed, universal .build/Grove.app; --install copies and opens it
Grove --smoke <folder>           # a session Grove runs, end to end, on real Claude Code
Grove --smoke-hooks <folder>     # a terminal-style session reaching Grove through hooks
apps/tab/scripts/release.sh 0.1.0  # notarized Grove.dmg on GitHub Releases
pnpm test                        # command line tool tests
pnpm check                       # lint and typecheck
```

[AGENTS.md](AGENTS.md) has the rules for agents working in this repository.
