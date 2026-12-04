# Grove Tab: one place to approve and steer local agents

Status: 2026-12-03. Swift app shell on branch `grove/tab`, uncommitted. No hooks installed.
Mock: https://claude.ai/artifact/92P9dUhwby2qPox891G6nW (four artboards; not rendered or viewed by the author, so layout is unchecked).

## Goal

In the user's words (2026-12-03): quickly provide Claude with what it needs to continue working. The measure is how long an agent sits stopped. A feature belongs only if it shortens that.

An agent can need six things: a yes, a choice, an answer to a plain-language question, something only the user can do (sign-in, secret), the next instruction, or a way back (out of context, usage limit, crash). Each gets a card with a one-step answer; see the "What an agent can need" artboard.

Decisions the same day: no app code until the canvas is approved; iPhone app parked (Claude Remote Control already pushes prompts and takes messages), Watch parked with it and may allow non-high requests when built; conversation view is native.

Spike: the on-device model sorted seven sample final messages into done / asking / needs action / offers next step and got five right. It may label a card; it must never hide the message or decide anything.

## What it is

A small native macOS panel docked to the screen edge that lists every Claude Code session running on this machine, turns orange the moment one of them needs you, and lets you answer or send it a message without finding its terminal tab.

Claude Code only. macOS only.

## Objections first

1. **This exists.** Muster (MIT, native AppKit, 30 stars) answers permission requests, questions and plan approvals from the menu bar. Redlight Greenlight, Hawky, CC Gate and CC-Beeper cover parts of it. None of the ones read describe sending text to a session or running sessions themselves. Decided 2026-12-03: build. What Grove adds: sessions it runs itself, steering, the thread registry, and a decision path agents cannot reach (Muster uses a localhost HTTP port plus token, which any agent with Bash can call).
2. **An agent can approve itself.** Agents run as you. Anything reachable from a shell (an HTTP endpoint, a token file, a CLI subcommand) is reachable by the agent asking for permission. See Security.
3. **Steering an idle terminal session has no hook.** Hooks only fire while a session is doing something. A session you started in a terminal and left at its prompt can only be reached by typing into that terminal. Ghostty 1.4 exposes this over AppleScript; other terminals may not. Sessions Grove runs do not have this problem.
4. **Not every session can be answered from the panel.** Sessions in auto or bypass mode never ask. Sessions whose hooks did not load ask only in their terminal.
5. **A second approval surface makes mistakes cheaper.** A stray Return must never approve a command. See Keyboard.

## What was checked, and what was not

Checked on this machine (Claude Code 2.1.335, `claude -p`, scratch project):

| Case | Result |
| --- | --- |
| PermissionRequest hook returns allow | Command ran |
| Hook returns deny with a message | Command blocked; the agent quoted the message verbatim |
| Hook waits 20 s, then allows | Command ran after 29 s total; the session simply waited |
| Hook exits with no decision | Denied in `-p` (nobody to ask). Interactive behaviour not tested |

The hook input carried `session_id`, `transcript_path`, `cwd`, `permission_mode`, `tool_name`, the full `tool_input`, and `permission_suggestions`. It carries no `tool_use_id`.

Ghostty 1.4.0 scripting dictionary lists `terminal` objects with `tty` and `pid`, plus `input text`, `send key` and `focus`. Not exercised: doing so would type into a live session.

Not checked; each must pass before adopted sessions (milestone 4) are built:

- In an interactive session, does the terminal's own prompt stay answerable while the hook is pending, and does answering there cancel the hook? Muster's README says yes ("first answer wins"). Docs do not say.
- With no decision from the hook, does an interactive session fall through to its normal prompt? Muster's README says yes.
- Do running sessions pick up newly installed hooks? Muster's README says recent versions reload on settings change.
- Answering AskUserQuestion and ExitPlanMode through PreToolUse (docs: return `permissionDecision: "allow"` with `updatedInput`). PreToolUse runs before the tool, so the terminal may show nothing while the panel holds it.
- Ghostty `input text` followed by `send key` actually submits a prompt to an idle session.
- `asyncRewake` as a terminal-independent way to wake an idle session.

## Two kinds of session

Grove handles sessions it started and sessions you started in a terminal. They get different mechanisms because they offer different guarantees.

| | Run by Grove | Adopted from a terminal |
| --- | --- | --- |
| Started | Plus button in the panel, pick a folder | You run `claude` as today |
| Process | `claude -p` with JSON streams on a pipe Grove owns | Yours, in Ghostty |
| Approvals | Arrive on the pipe; answered on the pipe | Hooks to a Unix socket (not built yet) |
| Can the agent approve itself | Not through the pipe; only Grove holds it. Unverified: a process Grove launches may inherit Grove's Automation or Accessibility grants and could script the panel | Not through the socket; see Security |
| Message while working | Lands in the current turn | Next tool call, via hook |
| Message while idle | Starts the next turn | Ghostty typing only |
| Questions and plans | Arrive as ordinary requests | Need the PreToolUse gate |
| Claude Code terminal interface | None. Grove shows the conversation | Unchanged |
| Works from a phone | Yes, events are structured | Approvals only |

This is not the old fleet. The fleet was an orchestrator (planner, workers, review) running sessions inside the daemon through the Agent SDK; it ran 11 tasks and 44 of 60 escalations were daemon restarts killing in-process sessions. Here there is no orchestration. Each session is the unmodified `claude` binary in its own process, and if Grove quits, `claude --resume <id>` picks the session up in a terminal.

### Checked for Grove-run sessions (Claude Code 2.1.335)

| Case | Result |
| --- | --- |
| Permission request arrives on the pipe with full input and suggestions | Ran |
| Allow, and deny with a message the agent quotes back | Ran |
| AskUserQuestion arrives the same way; answer returned in `updatedInput.answers` | Ran |
| Second message continues the same session | Ran |
| Message sent mid-turn is acted on in that turn | Ran |
| `claude --resume` from a terminal after Grove's process exits | Ran |
| `claude --resume` while Grove's process is still alive | Ran without error; two writers on one session, so treat as unsafe until studied |
| Same flow from the Swift app (`GroveTab --smoke --smoke-session <dir>`) | Ran |
| Interrupt | Not tested (the test command was blocked before it started) |
| Plan approval, Always Allow via `updatedPermissions` | Not tested |

Risks: `--permission-prompt-tool stdio` is not listed in `claude --help`, so it is an internal protocol and Grove must pin and re-test per Claude Code version. Driving your own `claude` login on your own Mac is ordinary CLI use; distributing Grove to others re-opens the subscription-terms question recorded on 2026-11-06.

Still open: hosting the interactive terminal interface inside Grove (a pseudo-terminal Grove owns) instead of a native conversation view. That keeps Claude Code's own interface and gives stdin for idle steering, but approvals go back to hooks. Only worth building if you miss the terminal interface in Grove-run sessions.

## Adopted sessions

```
Claude Code session ──hook──▶ grove-hook (tiny client) ──unix socket──▶ Grove.app
                                   ▲                                      │
                                   └────────── decision JSON ─────────────┘
```

Grove.app listens on a Unix socket at `~/.grove/tab.sock` (mode 0600). Hooks are written by Grove's own setup window when the user presses Connect, each with an explicit timeout. Built so far: PermissionRequest, Stop and UserPromptSubmit. The rest of this table is the plan:

| Event | Purpose | Blocking |
| --- | --- | --- |
| PermissionRequest, matcher `*` | Tool permission card. Holds until answered. | Yes, 1 h |
| PreToolUse, matcher `AskUserQuestion\|ExitPlanMode` | Question and plan cards (after gate) | Yes, 1 h |
| PreToolUse / PostToolUse, all tools | Deliver queued messages as `additionalContext`; report current activity | No, 2 s |
| Stop | Mark "finished"; deliver a queued message as `decision: block` + reason | No, 2 s |
| Notification | `idle_prompt`, `elicitation_dialog`: attention only | No |
| SessionStart / SessionEnd | Registered with hooks loaded; drives "watch only" | No |

The roster comes from Claude Code's own registry, `~/.claude/sessions/<pid>.json` (pid, session, folder, busy or idle), joined with `ps` to keep only live processes that own a terminal. It needs no CLI. A request maps to a row by the terminal it came from. If the app is not running or anything errors, `grove-hook` exits 0 with no output within 200 ms: it never denies and never hangs.

## Security

- **No decide endpoint on the Mac.** Allow and deny originate from a click or key press inside the app process, or from a paired phone's signed decision (see Away from the Mac). The socket accepts requests and returns decisions on the same connection; nothing sent to the socket can resolve another connection's request.
- **Peer check.** The app reads the peer pid of each socket connection and requires its ancestry to include a `claude` process. This limits forged cards; it does not make forging impossible, and a forged card can only ask, not approve.
- **Always Allow is heavier than Allow.** It opens a scope sheet (this session, or this project), shows the exact rule taken from `permission_suggestions`, and is never bound to Return. Session scope is the default. It is returned as `updatedPermissions`; the app never edits settings files itself.
- **The whole input is shown.** Commands wrap and scroll; they are never truncated. Edits show the diff.
- **Typing into terminals** needs macOS Automation permission for Ghostty. The app sends text only to a terminal whose tty matches the row, and only on an explicit Send.

## Keyboard

- A new request never takes keyboard focus. The panel is a non-activating panel; your terminal stays key.
- A global shortcut (default Option-Space, user-configurable) makes the panel key and focuses the first request. Pressed again, focus returns to the previous app.
- While the panel is key: Return allows, Escape denies, Command-D denies with a message, Down/Up move between requests, Tab moves to the message field.
- **Arming delay.** A card accepts Return only after it has been frontmost for 400 ms. Answering one card does not arm the next until that delay passes, so a double Return cannot approve an unread request.

## What "needs you" means

| Need | How Grove knows | Answer |
| --- | --- | --- |
| A yes | Permission request | Allow / Deny, Touch ID if estimated high |
| A choice | AskUserQuestion | Keys 1 to 3 |
| An answer | Turn ended on a plain-language question (on-device model; Claude Code's `agent_needs_input` notification unchecked) | Reply field on the card |
| Your hands | Turn ended asking the user to do something | Run in Terminal, then Done |
| The next instruction | Turn ended, nothing asked | Reply, or accept its offer |
| A way back | Context nearly full, usage limit, crash | Save notes and start fresh; resume |

The first four and the last turn the tab orange. Finished is blue. Nothing else moves or makes sound.

## Sending a message

The field says where the message will land before you send it.

| Target state | Route | Field says |
| --- | --- | --- |
| Working | Queue; next tool hook returns it as `additionalContext` | Delivered at its next step |
| Blocked on a request | Queue; delivered after you answer. Deny with Message goes in the denial itself | Delivered at its next step, after you answer |
| Just finished (Stop firing) | Stop hook returns `block` + reason. Capped at 8 in a row; two Stop gates already exist | Delivered now |
| Idle at prompt, Ghostty | AppleScript `input text` + Return to the matching tty | Typed into its terminal as a new prompt |
| Idle at prompt, other terminal | Not possible | Show Terminal |

## Interface

See the mock. Summary:

- **Collapsed:** a glass tab on the right screen edge, draggable vertically. Idle (thin), Working (green dot + count), Finished (blue dot + count), Waiting on you (solid orange + count), New request (slides out with who and what for four seconds). A menu bar item carries the same count and opens the same panel.
- **Panel, 400 pt wide:** requests on top (first one expanded, the rest as one-line rows), then all agents, then the message field. Default button on the right, as in macOS alerts.
- **Request cards:** command, file diff, question (radio options), plan (steps + Read Full Plan). Options menu holds Always Allow…, Deny with Message…, Show Terminal.
- **Watch only:** a row whose requests cannot be answered here, with the reason in its second line.

Visual language: system font, system colours (orange waiting, green working, blue finished and default button), vibrancy material, capsule controls. This machine runs macOS 27.3, so the target is Liquid Glass with the system doing the rendering; the mock approximates it in CSS. The three-dot glyph is a placeholder.

## Away from the Mac

Parked 2026-12-03: no iPhone app yet, and the Watch waits with it. Claude Remote Control covers the phone. The design below is kept for when that changes.

The fast path is Grove's: a push, the exact request, Allow or Deny, one line of steering. The full conversation is Claude's: `claude --remote-control` exists for interactive sessions and the Claude app already shows them. Grove should link to that, not rebuild it. Whether a Grove-run session can be opened in Remote Control is untested.

- **Companion app** for iPhone and Watch, same Apple team (a Developer ID and development identities are on this Mac).
- **Transport without a server:** CloudKit private database. The Mac writes a request record; a query subscription pushes it to the phone; the phone writes a decision record; the Mac is pushed back. CloudKit delivery is usually seconds and is not guaranteed.
- **The relay is untrusted.** Pair once by QR code. The phone holds a Secure Enclave key; each decision is a signature over a digest of the exact request (session, tool, full input), released by Face ID. The Mac verifies before answering the agent. Request contents are encrypted to the paired phone's key, since commands can contain secrets.
- **Routing by presence:** requests go to the phone only when the Mac is locked or has had no input for a few minutes.
- **Lock Screen:** a Live Activity per working agent, ending in "finished" or "waiting on you". The Watch gets the same notification actions.
- **The Mac must stay awake** while Grove-run sessions work: a power assertion held only while a session is mid-turn.

## Experiments

| Idea | Status |
| --- | --- |
| Grove runs sessions over a pipe it owns | Ran, Python and Swift |
| On-device model labels a command's risk under the card (Foundation Models; 0.5 to 2 s, offline) | Ran. Labelled a database migration "high", `ls` "low". A hint, never a gate |
| Non-activating panel, edge tab, menu bar item, Option-Space | Compiles; not launched or looked at |
| Arming delay against double Return | Logic ran in self-test; not tried by hand |
| Touch ID before approving anything labelled high risk | Paper |
| Each Grove-run session in its own worktree (`grove wt`), so several can work one repository | Paper; the CLI piece exists |
| When a session finishes: show its diff, offer Ship (`grove pap`) | Paper |
| Shortcuts and Spotlight actions: start an agent in a folder, ask what agents are doing. No approve action | Paper |
| Focus filter: in a chosen Focus only blocking requests surface | Paper |
| Desktop and StandBy widget with agent states | Paper |
| Handoff: the session open on the Mac is offered on the phone | Paper |
| Dictate a steering message | Free: system dictation works in the message field |

## Stack

Native Swift, approved 2026-12-03. `apps/tab` is a Swift package targeting macOS 26 and later.

- AppKit `NSPanel` (non-activating, floating, all Spaces) hosting SwiftUI; `NSStatusItem`; accessory activation policy.
- Foundation Models for the risk label. No third-party dependencies yet.
- Global shortcut is registered with Carbon directly. Replace with `KeyboardShortcuts` when there is a settings window to record a custom one.
- Needs an app bundle and signing before it can be a login item or request Automation permission; today it is a bare executable.

The Tauri shell, the web UI and the daemon behind them were deleted on 2026-12-03.

## Milestones

1. **Shell, Grove-run sessions and terminal sessions.** Built 2026-12-03 on branch `grove/tab`, uncommitted. Edge tab with hover peek, panel with need cards, menu bar item, Option-Space, New Session, restart recovery. Terminal sessions: permission cards through a PermissionRequest hook, asking and finished cards through the Stop hook, messages typed into Ghostty. No sessions window; the tab and panel are the whole interface. Checked by `swift test` (22 tests), `Grove --smoke` and `Grove --smoke-hooks` from the signed bundle against real Claude sessions, and typing into a throwaway Ghostty terminal by tty. Not checked: anything on screen, and the hooks inside an interactive terminal session (whether the terminal prompt stays answerable while Grove holds the request). Not built: Always Allow, out-of-room and usage-limit cards, file drop, Settings, first run, choices and plans from terminal sessions (those send you to the terminal).
2. **Look at it.** Launch it, compare with the mock, fix what is off. App bundle, signing, login item.
3. **Conversation view** for Grove-run sessions (today only the last line shows), interrupt, plan approval, Always Allow scope sheet.
4. **Adopted sessions.** The six gates under "Not checked", then `grove-hook`, socket, cards.
5. **Phone.** Parked.

## Open decisions

1. Decided: native conversation view.
2. Decided: iPhone app parked.
3. Glyph and name. Which part of the current branding do you dislike: colour, the tree mark, the name?
4. Default global shortcut. Option-Space collides with some launchers.
5. Decided: old daemon, web UI and Tauri shell deleted.

## Sources

- Claude Code hooks reference: https://code.claude.com/docs/en/hooks
- Muster: https://github.com/josefchen/muster
- tauri-nspanel: https://github.com/ahkohd/tauri-nspanel
- Apple, non-activating panel style mask: https://developer.apple.com/documentation/appkit/nsnonactivatingpanelmask.md
- Menu bar apps in Swift, 2026: https://malukenho.github.io/post/2026/04/04/swift-macos-menu-bar-apps.html
- SwiftUI floating panel patterns: https://fazm.ai/blog/swiftui-floating-panel
- KeyboardShortcuts: https://relatedrepos.com/gh/sindresorhus/KeyboardShortcuts
- Component library comparison: https://dev.to/jake_kim_bd3065a6816799db/shadcnui-vs-radix-ui-vs-base-ui-2026-the-complete-react-component-library-comparison-p0m
- Granola floating indicator, third-party reference: https://cdn.jsdelivr.net/npm/@agent-native/core@0.124.6/corpus/templates/clips/desktop/design-refs/granola-ux.md
- Hawky, CC Gate, Redlight Greenlight listings: https://alternativeto.net/software/hawky/about/ , https://awesome.ecosyste.ms/projects/github.com%2Fai-fresh%2Fccgate , https://www.producthunt.com/products/redlight-greenlight-for-claude-code
