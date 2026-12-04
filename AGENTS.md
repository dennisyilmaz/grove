# grove

> Grove is one small tab for every Claude Code agent running on a Mac. When an agent stops and
> needs something, the tab says so and the answer is one step away. The whole goal: quickly give
> Claude what it needs to continue working. It drives the user's own signed-in Claude Code.

`apps/tab` is Grove, the macOS app: an edge tab and a panel, native Swift, no web UI. It runs
sessions itself over Claude Code's stream-json pipe, and reaches sessions in the user's terminals
through hooks (`Grove --hook <event>` over `~/.grove/tab.sock`) and Ghostty's AppleScript.
Build and sign with `apps/tab/scripts/bundle.sh`; publish with `apps/tab/scripts/release.sh <version>`
(notarized `Grove.dmg` on GitHub Releases). Check with `swift test`,
`Grove --smoke <dir>` and `Grove --smoke-hooks <dir>`; both drive a real Claude session.
Spec: `docs/grove-tab.md`.

Grove never decides for the user. A decision is only written after the user acts in the app, the
full command is always shown, and the on-device estimate can only add a Touch ID step.

The `grove` CLI (`apps/cli`) is session continuity: `grove handoff` / `grove agents`.
Zero runtime dependencies on purpose: it runs inside a SessionStart hook, where startup
cost is a pause before the user can type. Install and verify with
`node apps/cli/scripts/install.mjs`.

Memory is automatic: every prompt is recorded by the hooks as it is typed, and what the
graph knows for it is injected above the prompt. Never run grove to remember something or
to check that it was recorded. To ask for more, one command, under 100 ms:
`grove know <symbol|path|"question">`.
