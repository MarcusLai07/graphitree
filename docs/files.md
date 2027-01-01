[‹ Graphitree](../README.md)

# What it reads and writes

| File | Owner | Notes |
|---|---|---|
| `.graphitree/` in each project and worktree | codegraph, for Graphitree | The project's index. Kept out of git. It's brought up to date before each answer about that project, and removed when you leave the project out. |
| `codegraph.json` in a project | The app | Only where codegraph would otherwise index something you left out. Kept out of git by a line in `.git/info/exclude`. One of your own is never changed. |
| `graphitree-data/` beside your projects | You, through the app | Your Playbook (`playbook.json`, `PLAYBOOK.md`), folder labels, separate graphs, what's left out, and the guide your AI tools read. |
| `graphitree-data/curation.jsonl` | You, through the app | Append-only cleanup decisions. Undo adds a `revoke` line. |
| `graphitree-data/notes/` | You and your AI tools | Only once you move notes here or serve a project. A folder for each project, with one file for each note and Claude Code's index (`MEMORY.md`), and `places.json`, which says whose each folder is and when it was last cleaned up. A clean-up keeps the old wording of what it changed in `history/` there. |
| `graphitree-data/rules/me.md` | You | Only once you move your own rules here, in Notes. The text you had in `~/.claude/CLAUDE.md`. `moved.json` beside it says how that file was, so that Put Back can return it as it was. It is about this Mac only, so no backup has it. |
| `.claude/settings.local.json` in a project, your projects folder and your home folder | Claude Code, then the app | Only for notes that are kept in Graphitree. Two settings: `autoMemoryDirectory` tells Claude Code where they are, and an entry in `permissions.additionalDirectories` lets it open that one folder without asking. Both come out again with **Put Back**. A copy of the file as it was is kept in `~/Library/Application Support/Graphitree/Settings Copies`, and a new one is kept out of git by a line in `.git/info/exclude`. A file that git tracks is never changed. |
| `~/Library/Application Support/Graphitree/codegraph` | The app | Its copy of codegraph. |
| `~/Library/Application Support/Graphitree/Indexes` | The app | One index read from all the projects' own, for the map and for questions across projects. Disposable. |
| `~/.claude/projects`, `~/Library/Application Support/Claude/local-agent-mode-sessions` | Claude Code, Claude Desktop | Read by the Usage page, to count Claude Code's calls on this Mac, and by Notes, for the notes in each project's `memory/`. Those only change when you put notes back or move Claude's old copies to the Trash. |
| `~/.claude/sessions/*.json` | Claude Code | Read only, by Usage › Running and the menu bar's menu, while either is on screen, for which sessions are running, their titles, folders and whether they're busy. The private `.key` files beside them are never opened. |
| Your AI tools' instructions files, such as `~/.claude/CLAUDE.md` and `~/.gemini/GEMINI.md` | You, and the app where you add something | Only between Graphitree's markers: the pointer to its guide, and your Always and Never rules from the Playbook, each added in AI Models. When you move your own rules to Graphitree, the text outside the markers in `~/.claude/CLAUDE.md` becomes one line that points to them. A copy of the file as it was stays beside it. |
| `~/.codex/sessions`, `~/.codex/archived_sessions` | Codex | Read only, by the Usage page, for Codex's calls and its plan's limits. Compressed logs (`.jsonl.zst`) are read with Homebrew's `zstd` when it's installed. |
| `~/.codex/models_cache.json` | Codex | Read only, by Workflow › Team, for the models your account has and their efforts, while AI Models lists Codex under Connected. |
| `~/.gemini/tmp`, `~/.cache/.gemini/tmp`, `~/.gemini/projects.json` | Gemini CLI | Read only, by the Usage page, for Gemini CLI's calls, while AI Models lists it under Connected. |
| `~/.gemini/oauth_creds.json`, `~/.gemini/settings.json`, `~/.gemini/.env` | Gemini CLI | Read only, to ask Google for a Code Assist plan's daily limits. Never refreshed or changed. |
| `~/.gemini/antigravity-cli/daemon/*.json`, `~/.gemini/antigravity/daemon/*.json` | agy (Antigravity's CLI), the Antigravity app | Read only, while AI Models lists Antigravity under Connected, for the port and local pass of agy's own server on this Mac. The pass goes only to that port, only while the process named in the same file is alive, and is never kept. |
| `~/.copilot/session-state` | Copilot CLI | Read only, by the Usage page, for Copilot CLI's calls, while AI Models lists it under Connected. |
| `gh auth token` | GitHub CLI | Run for Copilot's limits; the token goes only to `api.github.com`. Copilot CLI's own sign-in isn't read. |
| `~/.local/share/opencode/opencode.db`, `~/.local/share/opencode/storage` | OpenCode | Read only, by the Usage page, for OpenCode's calls, and its Console sign-in for an OpenCode Go plan's limits, while AI Models lists it under Connected. |
| Keychain item `Claude Code-credentials` | Claude Code | Read only, by the Usage page, to ask Anthropic for the plan's limits until you sign Graphitree in to Claude. Never refreshed or changed, so it can't sign Claude Code out. |
| Keychain item `Graphitree Claude sign-in` | The app | Only once you sign in to Claude in Graphitree. Its own tokens for the plan's limits, renewed by Graphitree. Apart from Claude Code's, so renewing it can't sign Claude Code out. Sign Out in Menu Bar & Alerts deletes it. |
| `~/Library/Application Support/Graphitree/ClaudeUsage` | The app | The last plan reading, a reading every 5 minutes while the app runs (`usage-history.jsonl`, with older ones set aside in numbered files for a year), and a disposable transcript cache. |
| `~/Library/Group Containers/<team>.com.marcuslai.Graphitree/widget-feed.json` | The app | The latest readings, for the desktop widgets, rewritten after each reading. The widgets only read it. |
| `~/Library/LaunchAgents/com.marcuslai.Graphitree.menubar.plist` | The app | Only with Open at login on. Starts Graphitree in the menu bar when you log in. |
| `graphitree-data/served/skills/` | The app | Only once the workflow is served to a repo. The skills its stations name, rewritten when the workflow or a skill is saved. Served repos link here. |
| `graphitree-data/workflow-draft.json` | The app | Only while changes to the workflow or its skills wait for your review. Removed when you save or discard them. Not backed up. |
| `graphitree-data/workflow-serving.json` | The app | Which repos the workflow is served to, with the station each repo's own skills cover, and the links, notice and exclude lines Graphitree added. |
| A served repo's `.agents/skills/`, `.claude/skills/`, `AGENTS.md` or `CLAUDE.md`, and `.git/info/exclude` | The app, then you | Only when you serve the workflow to that repo. Links to served skills, a notice written once, and again only when you choose Update Notice, and exclude lines for the links. Stop Serving takes them away. Graphitree commits and pushes the notice only when you choose it, and only that file. |

From a terminal, `graphitree ask "<question>"` answers about the project you're in, and `graphitree affected "<name>"` says where something is used. Your AI tools ask the same things with that command or Graphitree's MCP server. In a git worktree the answer is about the worktree. In a folder that holds projects, such as `work/`, it's names and places across those, and anywhere else across all of them, with your cleanup decisions applied.

codegraph runs with its tracking, update check, background process and file watcher off. Your code stays on this Mac. Parts of it reach an AI model only when a tool of yours asks for them.

A repo can come from anyone, and git runs programs that a repo's own settings name. So while Graphitree looks at a repo, macOS keeps git from starting anything but git: no hooks, no filters. The rest is still read. Where a filter is needed to tell whether a file changed, as can happen with Git LFS or git-crypt, Tidy Up says git can't read the repo and doesn't offer to delete it.

Tidy Up asks a repo's remotes what they have, and Workflow asks for a file a partial clone doesn't have yet. Both go to the remote's address from an empty repo in the temporary folder, with your git settings and none of that repo's. Settings you keep for one remote only go to that one. A remote inside the repo doesn't count for Tidy Up, because it would be deleted too. A remote that only that repo's own settings can reach, such as with a key of its own, doesn't answer then. When you choose Commit and Push, git runs as it would by hand, with that repo's hooks, filters and keys.

Inside an AI tool's own sandbox, macOS can't add that limit. There `graphitree ask` looks at the settings first, and answers from the last index when they name a program.

A `graphitree-data/` can come with a repo too. Graphitree asks before it opens one it has no record of opening on this Mac, because what's in it counts as yours from then on. Only the one in `Documents/GitHub` opens without asking.
