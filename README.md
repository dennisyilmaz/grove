<p align="center">
  <img src="docs/images/icon.png" width="128" height="128" alt="Grove">
</p>

<h1 align="center">Grove</h1>

<p align="center">
  One small tab for every Claude Code agent on your Mac.<br>
  See which one needs you, and give it what it needs in one step.
</p>

<p align="center">
  <a href="https://github.com/dennisyilmaz/grove/releases/latest/download/Grove.dmg"><b>Download Grove for macOS</b></a>
  ·
  <a href="https://github.com/dennisyilmaz/grove/releases">All releases</a>
</p>

<p align="center">
  <img src="docs/images/panel.png" width="400" alt="Grove's panel: a command waiting for approval, and every agent with its state">
</p>

Running several Claude Code agents means tabbing through terminals to find the one that stopped
to ask something. Grove sits at the right edge of the screen instead. When an agent needs you, the
tab turns orange. Hover it to see who, or press **⌥Space**, answer, and the agent carries on.

It drives your own signed-in Claude Code. There is no API key, no account and no server: nothing
leaves your Mac except what Claude Code itself sends.

## Install

1. Download **[Grove.dmg](https://github.com/dennisyilmaz/grove/releases/latest/download/Grove.dmg)**.
2. Open it and drag Grove to Applications.
3. Open Grove. A short setup checks for Claude Code, connects the sessions in your terminals, and
   can start Grove when you log in.

Requires macOS 26 and [Claude Code](https://claude.com/claude-code), signed in. Grove is signed
and notarized by Apple, and runs on Apple Silicon and Intel.

## What it does

<img src="docs/images/tab.png" width="372" align="right" alt="Hovering the tab shows every agent and what it is doing">

- **Every agent in one place.** Sessions you start from Grove, and Claude Code already running in
  your terminals, with what each is doing right now.
- **Approvals you can read.** A command is shown exactly as it will run, with risky parts such as
  `--force` or `rm -rf` marked. An edit is shown as a diff.
- **Touch ID, no clicking.** When an agent is blocked, the system Touch ID prompt appears on its
  own with the request beside it. Touch the sensor to allow; nothing needs focus.
- **Questions answered in one step.** Multiple-choice questions, plans, and questions asked in
  plain words each get a card with the answer one keystroke away.
- **Conversations.** Open an agent to read its conversation, rendered as Markdown with each tool
  step expandable, and message it. Start a message with `!` to run a shell command in its project.
- **Stop and end.** Stop a turn with ⌘., or end an agent outright, whether Grove started it or it
  runs in a terminal.
- **Sessions that survive.** If Grove quits or a session dies, Grove offers to resume it where it was.

<br clear="right">

<p align="center">
  <img src="docs/images/approval.png" width="600" alt="An edit approval: only the changed lines, with the unchanged ones folded">
</p>

## How it works

- **Sessions Grove starts** run Claude Code's `stream-json` mode, so every permission prompt,
  question and reply comes straight to Grove.
- **Sessions in your terminals** are found through Claude Code's own registry in
  `~/.claude/sessions`. When you press Connect in setup, Grove adds three hooks to
  `~/.claude/settings.json` (with a backup beside it): permission requests, turn ends and new
  prompts reach Grove over a local socket. While Grove is closed the hooks do nothing and Claude
  Code asks in the terminal as usual.
- **Messages to a terminal session** are typed into its terminal. This works with
  [Ghostty](https://ghostty.org); macOS asks once for permission.
- **Grove never decides for you.** A request is answered only after you act, and the full command
  is always shown. An on-device estimate, using Apple Intelligence when it is available, can only
  add a Touch ID step, never skip one.

## Keyboard

| Key | What it does |
| --- | --- |
| ⌥Space | Open or close Grove |
| Return | Allow the request in front (Touch ID first when it looks risky) |
| Escape | Deny it, or close the panel |
| 1 to 9 | Pick an answer to a question |
| ⌘. | Stop the current turn of a session Grove started |

## Uninstall

Open Grove's **…** menu, choose **Set Up Grove…**, and press **Disconnect Terminal Sessions**.
Then quit Grove and move it to the Trash.

## Build from source

Needs Xcode 26 or later.

```sh
cd apps/tab
swift test                       # unit tests
scripts/bundle.sh --install      # signed, universal Grove.app, copied to ~/Applications and opened
Grove --smoke <folder>           # a session Grove runs, end to end, on real Claude Code
Grove --smoke-hooks <folder>     # a terminal-style session reaching Grove through its hooks
scripts/release.sh 0.1.1         # notarized Grove.dmg, published to GitHub Releases
```

| Path | What it is |
| --- | --- |
| `apps/tab` | Grove, the macOS app. Swift, AppKit and SwiftUI. |
| `apps/cli` | The optional `grove` command: session handoff across `/clear`, and project memory. |
| `docs` | The spec. Start with [docs/grove-tab.md](docs/grove-tab.md). |

The `grove` command needs Node 24 and pnpm: `pnpm install && pnpm build`, then
`node apps/cli/scripts/install.mjs`. `pnpm test` and `pnpm check` cover it.

[AGENTS.md](AGENTS.md) has the rules for agents working in this repository.
