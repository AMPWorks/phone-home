# Development Log — phone-home

A timestamped narrative of how phone-home was designed and built. Forward
chronological — oldest at the top, newest appended at the bottom. Each entry
captures substantive decisions, milestones, trade-offs, and discoveries; routine
implementation activity (file moves, typos) is out of scope — Git carries that.

Maintained by Adam and any AI agents on the project. Entries use ISO 8601 UTC
headers to the second (`## YYYY-MM-DD HH:MM:SS UTC — Subject`). This log was
started 2026-06-07; the entries below are written as the work landed.

This log is source material for a future technical writeup on building a
phone-to-home-server dictation relay.

---

## 2026-06-07 — Genesis: from "amp-say" to "phone-home"

The mechanism was first sketched in a Claude Code session under the working title
**amp-say** and copied into this repo as a build plan (`docs/build-plan-v2.md`):
voice on an iPhone → injected into a registered `tmux` Claude Code session on the
Mac mini → the phone redirected to that session's viewer. Adam renamed it
**phone-home** (the phone reaching its home server) and set the scope: build as
much as possible in one round on the Mac mini itself, generalize it to **any**
`tmux --remote-control` session (not just the amp-agent one), and package it so
others can reproduce the setup standalone.

Six open questions from the build plan were resolved up front. The biggest —
"what is a session's viewer, and is a web terminal wanted?" — collapsed a large
chunk of the plan: amp-agent already runs `claude --remote-control`, so the viewer
is simply the iOS Claude Code app reached by a `claude://code/{id}` deep-link.
**No web terminal**; the public surface is just a redirect. Auth for v1 is a
shared token (deliberately minimal — "insecure is OK for a bit, security comes
next"), tracked as an explicit hardening follow-up.

## 2026-06-07 — The relay, and versioning everything

The core is `phone_home.py`, a stdlib-only (Python 3.9) HTTP relay that is a
registry + router: local sessions self-register over loopback; the phone lists
them, picks one, and `/say` injects + 302-redirects. Two safety properties are
load-bearing and were carried verbatim from the v1 sketch: dictated text reaches
tmux via **`send-keys -l`** (literal, so words like "enter" aren't parsed as
keys) over **argv, never a shell**. Added: a per-session **fingerprint**
(pane pid+start-time) re-checked before every inject, so a tmux-server restart
that reuses pane ids can't misroute dictation; and a **strict idle-prompt guard**
— since the target session runs with permission prompts disabled, that heuristic
is the only thing between a stray phrase and tool execution.

Adam then asked that **every wire/file format be versioned** so future changes
are non-breaking — the same forethought the agentmesh protocol got. Endpoints
moved under `/v1/`, the registry file and registration payload carry versions,
responses carry a version header, and a deprecation policy (additive within a
major; a breaking change is a new version served alongside the old) is documented.
The installed iOS Shortcut embeds `/v1/`, so a future `/v2/say` can ship without
breaking it. 29 unit + loopback-integration tests cover it.

## 2026-06-07 — Live on the box

`register.sh`/`deregister.sh` + SessionStart/End hooks let a session self-register
generically; an on-box smoke test (real tmux, real relay) passed. `install.sh`
deploys everything, generates the token + register-secret into the macOS Keychain,
and runs the relay as a per-user LaunchAgent — the relay is **live on the Mac mini**
(`127.0.0.1:8765`). One discovery worth recording: `launchctl bootstrap user/$uid`
failed with `5: Input/output error` on the headless/Aqua mini, while the legacy
`launchctl load -w` succeeded — so the installer tries bootstrap and falls back to
`load -w`. `cloudflare-setup.sh` exposes only `/v1/say` + `/v1/sessions` at
`phone-home.ampworksstudio.com` via a Cloudflare Tunnel, keeping register/deregister
loopback-only as defense-in-depth over the relay's own in-process check.

## 2026-06-07 — Self-review caught four deployment bugs

A fresh-eyes review of the whole diff (PR #1) surfaced four real bugs — none in
the load-bearing safety properties (literal `-l` send, loopback-only register,
pid+start fingerprint, fail-closed token compare all held), but three of them
would have bitten on the very first deploy to the actual Mac mini:

1. **Deregister was scoped by `pane_id` alone, not `(socket, pane_id)`.** Since the
   first pane of every tmux server is `%0`/`%1`, a SessionEnd hook in one tmux
   server could silently deregister an unrelated live session in another. Fixed to
   require the socket: a pane match is always socket-scoped, and a bare `pane_id`
   now matches nothing (fail-closed) — `deregister.sh` resolves + sends the socket.
2. **The LaunchAgent had no `PATH`,** so the relay's bare `tmux` calls would fail on
   the Apple-Silicon mini (brew `tmux` is in `/opt/homebrew/bin`, which launchd
   excludes) — every registration would report "pane does not exist." The run
   wrapper now prepends the brew + system bin dirs.
3. **`/say` only caught `CalledProcessError`,** so a missing `tmux` (bug #2) would
   500 with a traceback instead of a clean 502. Now catches `OSError` too, with the
   strict idle-guard moved inside the same try.
4. **Replay-nonce vs. the documented Shortcut:** enabling `PHONE_HOME_REPLAY_TTL`
   would 409 every dictation because the README's iOS Shortcut sends no `&nonce`.
   Documented the UUID step required when replay protection is turned on.

The takeaway worth recording: unit tests with a mocked tmux layer can't catch a
launchd `PATH` gap or a cross-server pane collision — those live in the seams
between the process and its environment. Added regression tests for the
socket-scoped deregister and the missing-`tmux` 502 path (32 tests, all green).

## 2026-06-10 — On-box end-to-end testing: three real corrections

Live testing on the Mini + iPhone (the dominant Testing-Required work) drove three
fixes the mocked tests couldn't surface — the first two are course-corrections on
original design assumptions:

1. **The viewer is a web session URL, not a deep-link.** The build assumed the
   viewer was `claude://code/{session_id}` (Open Question Q1). On the phone it
   opened the Claude app but never the right session: there is **no
   per-session `claude://` deep-link scheme**, and the id we used was the local
   transcript UUID, not the remote-control id. The correct viewer is the
   **`https://claude.ai/code/session_XXX`** URL Claude prints at
   `--remote-control` start. Fixed: `register.sh`'s template defaults to that, and
   the SessionStart hook now polls the session transcript for the URL (it lands
   just after remote-control connects, post-SessionStart) and registers with it —
   falling back to the generic Code tab if it never appears. The hook also now
   supplies the Keychain register-secret (registration would otherwise be rejected).

2. **The strict guard treated the idle `❯` prompt as a menu.** The amp-agent TUI
   draws `❯` as its *idle input-prompt* glyph, but the guard listed `❯` (and bare
   `1.`/`2.`) as danger signals → it 409'd **every** injection, idle or not. Reworked
   to detect real menus (≥2 numbered option markers) and a `❯` used as a *selection
   cursor* (followed by option text) — while treating a bare `❯` as idle. A
   self-review then caught a fail-open in the rework (a `Continue?\n❯` confirmation
   read as idle); closed by also refusing when a recent line ends in `?`.

3. **The iOS Shortcut must URL-encode the dictation.** Without a URL-encode step the
   first space ended the `q` value, so only the first dictated word reached the
   relay. Documented in the Shortcut instructions.

The meta-lesson: the parts that broke were all at the boundary with systems the
test harness mocks away — the iOS app's URL handling, the live TUI's exact glyphs,
and Shortcuts' URL building. The relay logic was sound; the integration seams were
where the assumptions were wrong.

## 2026-12-16 — Copyright notice, SPDX headers and two checkers

The published copies named no copyright owner: `LICENSE` is the stock Apache-2.0 text
and no file had a header. The owner line (`Copyright 2026 AMP Works, LLC`) now lives in
a new `NOTICE`, not in an edited `LICENSE`. The `[yyyy] [name of copyright owner]` line
in the licence is its own template for file headers, an unmodified `LICENSE` keeps
GitHub's licence detection working, and Apache-2.0 §4(d) makes redistributors keep
`NOTICE`. Every code file has the two SPDX lines; files that take no header (Markdown,
JSON, `.gitignore`, `NOTICE`) are covered by `REUSE.toml`, and `LICENSES/Apache-2.0.txt`
is the copy of the licence the REUSE specification requires.

Two checkers, because neither covers everything. CI runs `reuse lint` (pinned, through
`pipx`, no third-party action): it fails on a file with no copyright or licence
information, but accepts any owner name. `tests/check_copyright.sh` checks the exact
owner string and licence id, but only where claude-skills is checked out, so it is a
habit before pushing, not a gate. Its tool, `copyright-audit.py`, is not copied here:
it is all-rights-reserved code and this repo is public. The script prints `SKIP:` and
passes when the tool is missing.

Copyright registration: decided not to file now. The three-month window after first
publication (June 2026) has passed, so a filing today would not bring statutory damages
or fees for infringement that began before it, and this change adds notices, not new
code. Revisit at the next release that adds code.
