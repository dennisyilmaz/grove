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

Requires macOS 26, Xcode 26 or later, and a signed-in [Claude Code](https://claude.com/claude-code).

```sh
apps/tab/scripts/bundle.sh --install   # builds, signs, copies to ~/Applications, adds the hooks
open ~/Applications/Grove.app
```

The hooks are what let Grove answer permission prompts from sessions in your own terminals. They
go in `~/.claude/settings.json`, with a backup beside it, and do nothing while Grove is closed.
Remove them with `node apps/tab/scripts/install-hooks.mjs <path to Grove> --remove`.

The command line tool needs Node 24 and pnpm:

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
cd apps/tab && swift test                       # unit tests
Grove --smoke <folder>          # a session Grove runs, end to end, on real Claude Code
Grove --smoke-hooks <folder>    # a terminal-style session reaching Grove through hooks
pnpm test                                       # command line tool tests
pnpm check                                      # lint and typecheck
```

[AGENTS.md](AGENTS.md) has the rules for agents working in this repository.
