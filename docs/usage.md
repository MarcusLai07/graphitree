[‹ Graphitree](../README.md)

# Usage

The Usage page, under AI Models in the rail, is ported from [Claude Usage](https://github.com/MarcusLai07/claude-usage-widget). It shows the AI tools AI Models lists under Connected, today Claude and Codex, and a switch in its header picks one when there's more than one. A tool that isn't listed there doesn't show on the page, in the menu bar, on the widgets or in alerts.

**Claude**
- **Plan limits**: session, weekly and per-model percentages from `api.anthropic.com/api/oauth/usage`, the endpoint behind Claude Code's `/usage`. They cover the whole account: claude.ai, the desktop app's chat, mobile and Claude Code on every device. The request uses Graphitree's own sign-in once you sign in to Claude (**Sign In…** on the Usage page, or in Menu Bar & Alerts): you sign in on Anthropic's page in your browser and paste back the code it shows, and Graphitree renews it itself with `console.anthropic.com/v1/oauth/token`. Until then it borrows Claude Code's sign-in from the keychain, read only. Only Claude Code's terminal command renews that one, not the Code tab in Claude's desktop app, so borrowed readings stop about eight hours after the command last ran. Once a reading has worked, Graphitree reads again every 5 minutes while it's open and keeps the history for the left-over-time chart.
- **Claude Code on this Mac**: every call from `~/.claude/projects` and Claude Desktop's local-agent sessions, with tokens, cost at Anthropic API list prices, sessions and the Context tab's auto-compact and prompt-cache advice. Chat in claude.ai or the desktop app leaves no transcript, so it shows only in the limits.
- **Running now**, at the top of the Sessions tab: the Claude Code sessions open on this Mac, and the memory and processor Claude takes in all and in each. A session's figures count its own process and everything it started, and a click on its row lists them by name. The Claude app has a row for its own processes, since its sessions share its window. Memory is the figure `top` and Activity Monitor show. Processor is a share of one core, as they show it, so several busy processes pass 100%. Both are read every 3 seconds, only while the list is on screen. Tokens and cost are since the session began, and as fresh as the rest of the page.
  - **Open** shows a session in the Claude app. A session the app didn't start, such as one in a terminal, has no button.
  - The list comes from `~/.claude/sessions`, Claude Code's own files, whose shape Anthropic doesn't publish. Each is held against the live process before it's shown, and the list says when one couldn't be read. "Remote Control on" shows when the file says so. Nothing shows otherwise, since the file can't prove that it's off.
  - A process that cut itself loose from its session, as background services do, can't be traced back to it and isn't counted.

**Codex**
- Everything comes from Codex's own session logs, so there's no sign-in, keychain or network. Each reply logs the plan's 5-hour and weekly limits (`rate_limits` on `token_count`), so the limits are as of Codex's last reply and the left-over-time chart is drawn from the logs themselves. Signed in with an API key, Codex has no plan limits.
- Calls come from `token_usage_record` lines (one per response, newer Codex) or else `token_count` events, counted once even when a forked session repeats them. Cost is at OpenAI API list prices, long-context rates included. The format follows Codex's source (openai/codex, `codex-rs/protocol` and `codex-rs/history`).

**Gemini CLI**
- Calls come from Gemini CLI's chat logs, `~/.gemini/tmp/<project>/chats` (and `~/.cache/.gemini/tmp` when it runs in its macOS sandbox): each session's `.jsonl`, older single-file `.json` sessions, and subagents' logs. Tokens are fresh input + output + cached input, with thinking inside output. Gemini CLI records no cost, and Graphitree has no Gemini prices yet, so its calls show without one. The format follows Gemini CLI's source (google-gemini/gemini-cli, `chatRecordingService.ts`).
- Plan limits come only for Code Assist Standard and Enterprise accounts. Google ended Gemini CLI's sign-in for personal accounts, including AI Pro and Ultra, on 18 June 2026, and an API key has no plan limits to read. Graphitree borrows Gemini CLI's sign-in from `~/.gemini/oauth_creds.json`, read only, and asks Google's `cloudcode-pa.googleapis.com` (`loadCodeAssist`, then `retrieveUserQuota`) for each model's daily quota. It never renews Gemini CLI's sign-in: when that runs out, open Gemini CLI.

**Antigravity**
- Plan limits are agy's quota as its `/models` screen shows it: a bar for each bucket, titled by its group of models and its window, such as "Gemini Models · weekly", with the plan's name beside them. While agy runs, it serves its own language server on this Mac and writes its port and a local pass to `~/.gemini/antigravity-cli/daemon`. Graphitree asks that server for `GetUserQuotaSummary`, and `GetUserStatus` for the plan's name, and reads nothing else from either answer. There's no Google sign-in to borrow and no keychain prompt. When agy isn't running, the last reading stays, marked old; after Graphitree restarts, the bars wait for agy to run. The Antigravity app keeps a `daemon` folder too, read the same way, but that hasn't been checked with the app running. The shapes are agy's own, taken from its program, since Google publishes neither.
- Calls aren't counted: agy keeps no record of them that Graphitree can read.

**GitHub Copilot**
- Plan limits are the monthly premium requests, or AI Credits on the monthly plans that moved to them in June 2026, from GitHub's `api.github.com/copilot_internal/user`, the endpoint Copilot itself reads. Graphitree asks the GitHub CLI for its sign-in (`gh auth token`, so sign in with `gh auth login`); it never reads Copilot CLI's own sign-in. The account is whichever one `gh` has active.
- Calls come from Copilot CLI's session logs, `~/.copilot/session-state/<session>/events.jsonl`. They record each reply's output tokens only, and no cost. Copilot in your editor and on github.com count toward the same requests but leave no trace here.

**OpenCode**
- Calls come from OpenCode's database, `~/.local/share/opencode/opencode.db` (or `$OPENCODE_DB`), opened read only: OpenCode 2's `session_message` and `session_v2`, 1.x's `message` and `session`, and before that its `storage` JSON files, each call counted once. Cost is what OpenCode recorded. Calls it sent through your Claude or ChatGPT plan also count toward those plans' limits, shown under Claude and Codex.
- Plan limits come only with an OpenCode Go plan: its 5-hour, weekly and monthly limits from `opencode.ai/zen/go/v1/usage`. The request uses OpenCode's own sign-in to OpenCode Console, read from the same database's `credential` table and never renewed or changed. The scan of calls never reads that table.

**Menu bar, widgets and notifications**

The Usage page's **Menu Bar & Alerts** button sets these up.

- **Menu bar**: Graphitree's mark with Session over Weekly beside it, for a connected tool you pick. Its menu shows each connected tool's limits, resets and pace. While it's on, Graphitree keeps running when you close its window and leaves the Dock until you open it again; quit it from the menu. **Open at login** starts it in the menu bar only.
- **Desktop widgets**: Plan Limits as bars or rings, small, medium or large, for a connected tool (edit the widget to pick; it offers only connected ones). The large bars add the week's left-over-time curve. macOS requires widgets to be sandboxed, which keeps Claude Code's sign-in and Codex's logs out of their reach, so Graphitree writes its readings to a folder it shares with them and they draw that. They're as current as Graphitree's last reading; when Graphitree isn't running they say so.
- **Notifications**: when a window passes the share you set (80% to start), when one reaches its limit, when the week is on pace to run out more than six hours early, and when the week is about to reset with much of it unused. Each comes once per cycle, and clicking it opens the Usage page.
