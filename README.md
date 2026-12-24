# Graphitree

A native macOS app that maps the code in all your projects, answers your AI tools' questions about it, and keeps the Playbook and workflow they follow.

It reads your code with [codegraph](https://github.com/colbymchenry/codegraph) by Colby Mchenry. See [Credits](#credits).

## Install

Graphitree runs on macOS 15 or later, on Apple silicon or Intel. The first time you open it, it asks to download codegraph, the program that reads your code (60 MB, about 300 MB unpacked).

### Download

1. Download `Graphitree-<version>.dmg` from the [latest release](https://github.com/MarcusLai07/graphitree/releases/latest).
2. Open it and drag **Graphitree** onto **Applications**. Open Graphitree from Applications, not from the disk image or Downloads: macOS runs a copy opened there from a temporary place, and the `graphitree` command and AI tool settings it sets up would point there.
3. Open Graphitree. The first time, macOS stops it and says Apple couldn't verify it's free of malware. That's because Graphitree is signed with its developer's free Apple account, which can't have Apple notarize it. Click **Done**, not Move to Trash.
4. Open **System Settings › Privacy & Security** and scroll down to **Security**. Next to "“Graphitree.app” was blocked to protect your Mac", click **Open Anyway**, confirm, and enter your login password. The button stays for about an hour after step 3. If it's gone, open Graphitree again.
5. Graphitree walks you through the rest. First it offers to install codegraph. **Install** downloads one version from codegraph's releases on GitHub, checks it, and keeps it in Graphitree's own folder. Your shell and your AI tools aren't changed, and a codegraph you installed yourself is never used or changed. Then you choose the folder your projects are in, and it indexes them.

From then on it opens normally.

Instead of steps 3 and 4 you can run this in Terminal. It removes the mark macOS puts on downloads, so macOS skips its check, which is why it's only for a copy from the link above:

```bash
xattr -dr com.apple.quarantine /Applications/Graphitree.app
```

### Coming from 0.11 or earlier

Those versions showed graphs made by graphify, and kept Graphitree's own files in graphify's folder, `graphify-out/`. The first time you open a newer one, it installs codegraph, then copies your Playbook, folder labels, separate graphs, cleanup decisions, left-out folders and served workflow to a folder of its own beside it, `graphitree-data/`. It lists what moved and anything that couldn't, and shows each change to your AI tools' settings before making it.

The old folder stays as it is until you delete it. graphify stays too, and the last step says how to remove it. codegraph reads code only, so documents, images and AI memory notes are no longer on the map. The files themselves aren't touched.

### Updates

Graphitree checks for a new version once a day. **Graphitree › Check for Updates…** checks now. When there is one, it shows what's new, and **Install Update** downloads it, checks it was signed with Graphitree's release key by the same developer, replaces the app and reopens it. Updates don't need steps 3 and 4 again, and you keep your settings and permissions. A copy built from source, below, gets the same offers once a release is newer.

## Uninstall

Choose **Graphitree › Uninstall Graphitree…**. It lists what it removes and what it keeps, and does nothing until you confirm. If the app won't open, run `graphitree uninstall` in a terminal to see the same list, then `graphitree uninstall --yes` to do it, with Graphitree quit. Without the `graphitree` command, use `/Applications/Graphitree.app/Contents/MacOS/graphitree-cli uninstall`.

It removes:

- Graphitree's lines in your AI tools' instructions files, your rules among them, and its MCP server in chat apps. A copy of each file as it was goes to the Trash.
- The lines that tell Claude Code to keep its notes in Graphitree. The notes go back to where Claude Code had them first. Any that can't are named, and stay in `graphitree-data/notes/`.
- The `graphitree` command link, the background job, and the open-at-login job.
- Its AI keys and its own sign-in to Claude in the Keychain. These can't be put back. Claude Code's sign-in stays.
- Its Privacy & Security permissions. macOS doesn't let it reset the `graphitree` command's own Documents access, which the background job asks for, so if you turned that job on, check System Settings › Privacy & Security › Files & Folders afterwards.
- Each project's index (`.graphitree/`), worktrees' included, and any `codegraph.json` Graphitree wrote. These are deleted rather than moved to the Trash, since they can be made again from your code.
- The app, its copy of codegraph, its settings, Application Support folder, the folder it shares with its widgets and the widgets' own sandbox folder, caches and logs, and the backup copies it made of other tools' files. All of these go to the Trash.

It keeps `graphitree-data/`, with your Playbook and decisions, and any Playbook lines in your repos, which are part of each repo. If an earlier Graphitree installed graphify for you, that stays too, and the list says how to remove it. `Shared/Uninstall.swift` has the full list.

A downloaded copy is removed from wherever it is, Downloads included. The disk image you downloaded stays, so delete it yourself.

## What it reads and writes

| File | Owner | Notes |
|---|---|---|
| `.graphitree/` in each project and worktree | codegraph, for Graphitree | The project's index. Kept out of git. It's brought up to date before each answer about that project, and removed when you leave the project out. |
| `codegraph.json` in a project | The app | Only where codegraph would otherwise index something you left out. Kept out of git by a line in `.git/info/exclude`. One of your own is never changed. |
| `graphitree-data/` beside your projects | You, through the app | Your Playbook (`playbook.json`, `PLAYBOOK.md`), folder labels, separate graphs, what's left out, and the guide your AI tools read. |
| `graphitree-data/curation.jsonl` | You, through the app | Append-only cleanup decisions. Undo adds a `revoke` line. |
| `graphitree-data/notes/` | You and your AI tools | Only once you move notes here. A folder for each project, with one file for each note and Claude Code's index (`MEMORY.md`), and `places.json`, which says whose each folder is. |
| `.claude/settings.local.json` in a project, your projects folder and your home folder | Claude Code, then the app | Only for notes you move. One setting, `autoMemoryDirectory`, tells Claude Code where they are. A copy of the file as it was is kept in `~/Library/Application Support/Graphitree/Settings Copies`, and a new one is kept out of git by a line in `.git/info/exclude`. A file that git tracks is never changed. |
| `~/Library/Application Support/Graphitree/codegraph` | The app | Its copy of codegraph. |
| `~/Library/Application Support/Graphitree/Indexes` | The app | One index read from all the projects' own, for the map and for questions across projects. Disposable. |
| `~/.claude/projects`, `~/Library/Application Support/Claude/local-agent-mode-sessions` | Claude Code, Claude Desktop | Read by the Usage page, to count Claude Code's calls on this Mac, and by Notes, for the notes in each project's `memory/`. Those only change when you put notes back or move Claude's old copies to the Trash. |
| Your AI tools' instructions files, such as `~/.claude/CLAUDE.md` and `~/.gemini/GEMINI.md` | You, and the app where you add something | Only between Graphitree's markers: the pointer to its guide, and your Always and Never rules from the Playbook, each added in AI Models. |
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
| `graphitree-data/served/skills/` | The app | Only once the workflow is served to a repo. The Playbook skills its stations name, rewritten when the Playbook or the workflow is saved. Served repos link here. |
| `graphitree-data/workflow-draft.json` | The app | Only while changes to the workflow wait for your review. Removed when you save or discard them. Not backed up. |
| `graphitree-data/workflow-serving.json` | The app | Which repos the workflow is served to, with the station each repo's own skills cover, and the links, notice and exclude lines Graphitree added. |
| A served repo's `.agents/skills/`, `.claude/skills/`, `AGENTS.md` or `CLAUDE.md`, and `.git/info/exclude` | The app, then you | Only when you serve the workflow to that repo. Links to served skills, a notice written once, and again only when you choose Update Notice, and exclude lines for the links. Stop Serving takes them away. Graphitree commits and pushes the notice only when you choose it, and only that file. |

From a terminal, `graphitree ask "<question>"` answers about the project you're in, and `graphitree affected "<name>"` says where something is used. Your AI tools ask the same things with that command or Graphitree's MCP server. In a git worktree the answer is about the worktree. In a folder that holds projects, such as `work/`, it's names and places across those, and anywhere else across all of them, with your cleanup decisions applied.

codegraph runs with its tracking, update check, background process and file watcher off. Your code stays on this Mac. Parts of it reach an AI model only when a tool of yours asks for them.

## Playbook lab

The Playbook Lab window is a composer for trying UI libraries before you verify them in the Playbook. It starts with an empty canvas:

- Add components (toast, drawer, KPI number, hero, agent step…).
- Pick which library draws each one, set its options, and add extras such as Motion entrance animations or reduced motion.
- Choices that can't run on the canvas, or that go against a Playbook rule, say why. Examples: a library that needs Motion when it's off, a Radix component in a Base UI app, two toast libraries, or a marketing-only effect on an app screen.
- Each block shows its install commands and code, and the canvas copies them all at once.

Library cards show Try It, which opens that library on a fresh canvas. The lab also has a Verdicts table and the older side-by-side notes pages.

The window's toolbar switches between two canvases.

**React · Web** tries web libraries. **SwiftUI · Mac** tries SwiftUI and Swift Charts, and warns when a choice needs a newer macOS than the app supports.

## Workflow

Workflow shows how work moves from an idea to production, as one line of stations: Orient, Shape, Plan, Build, Prove, Review, Integrate, Ship and After it ships. Each station has a job and a gate for when work leaves it, and some list their steps. Ways in are drawn in orange above the line, and paths back are dashed below it. Routes by size say which stations a quick fix, a change or a project goes through. The default line has no skills in it, so anyone can start from it.

It has five tabs, and opens on the one you used last:

- **Line:** the drawing, the station you click, and **Change the workflow**.
- **Routes:** ways in, routes by size and paths back.
- **Team:** one session or a team, and how a team works.
- **Skills:** every station's skills in one list, the ones for all work, and the ways to find, make and add more.
- **Repos:** the repos that follow the workflow, and how each one runs.

Import, Export and Reset are in the menu at the top.

**Nothing you change here goes out until you've reviewed it.** Changes wait, also when you close Workflow or quit, and a bar on every tab says how many there are. **Review…** lists each change in words, and what it does in every served repo. **Save and Update** then saves the workflow and brings those repos up to date, and names any it couldn't. **Discard…** goes back to the saved workflow. Until you save, your repos, `graphitree workflow`, Serve Repos… and Export all go by the saved one. Import… and Add Skills from a Folder… show their own preview and save at once, so they ask you to save or discard waiting changes first. Undoing an import asks before it does the same. How one repo runs and which stations its own skills cover are that repo's settings, and are saved as you set them.

- **By hand:** click a station to rename it, change its job, gate and steps, move it, add one beside it, or remove it. Removing a station also removes its ways in and paths back, after you confirm. Ways in, paths back and routes are edited in Routes.
- **By prompt:** say what to change in **Change the workflow**. The model that answers your chats in AI Models (Claude Code, an API key or a model on this Mac) sends back the whole workflow with the change. You see what changes and the new line before choosing Apply or Discard. Applied, it waits for your review like any other change, and Undo takes it back until then. Claude Code runs with no tools for this.
- **Skills on a station:** click a skill's name to read what it does, and its × to take it off.
- **Skills:** two ready prompts with your workflow written in. **Use skills as they are** finds skills for your stations and installs the ones you pick without changing them. **Make skills your own** saves the original, tests before and after, and records every cut. Copy one into your AI tool, or use **Start in Terminal…** to pick a folder and open Claude Code there. The prompt goes through a temporary file, which is removed when Claude Code exits. Either prompt ends by asking whether your workflow should change, as a request you paste into Change the workflow. **Add Skills from a Folder…** brings the finished skills back: pick a skill's folder, a folder of skills, a repo, or a plugin or bundle of plugins (`skills/`, `plugins/<plugin>/skills/`), read each one, pick the station it's for (or **Suggest Stations**), and they go into Playbook › Skills with their other text files, on their stations, in one save. A skill the Playbook already has stays unless you replace it.

The workflow is kept in `playbook.json` as `workflow`, so it's backed up with the playbook. Until you change it, nothing is written and you get Graphitree's current default. **Reset…** puts the default back, once you've reviewed that too.

### Import and Export

**Export…** writes the workflow and the skills it uses to a new folder: `workflow.json` at the top, and each skill in `skills/<name>/`. Skills set for personal repos or named repos only stay behind, along with their names, and so do drafts. Export says which.

**Import…** reads a folder like that. You see the incoming line, what it changes, and each skill with its text and where the workflow uses it, and nothing is saved until you choose Import. A skill your Playbook has already stays unless you tick it, and ones that are the same word for word are left off the list. Importing the same folder again later shows only what changed. Undo… puts back both your workflow and your skills, until you save another change or close Workflow.

The folder can be a repo: skills are also found in `.agents/skills`, `.claude/skills` and `plugins/<plugin>/skills`. A folder with skills and no `workflow.json` adds only the skills. Hooks in it are named and left out, since they run code on your Mac.

A `workflow.json` can be written by hand. Only `stations` is needed, each with an `id` and a `name`:

```json
{
  "stations": [
    { "id": "build", "name": "Build", "job": "One slice at a time.", "gate": "the tests pass.", "skills": ["tdd"], "split": "lanes" },
    { "id": "ship", "name": "Ship" }
  ],
  "entries": [{ "name": "Bug report", "station": "build", "watch": "Make it fail first." }],
  "returns": [{ "from": "ship", "to": "build", "label": "rollback" }],
  "routes": [{ "name": "Quick", "when": "small and clear", "stations": ["build", "ship"] }],
  "always": ["house-rules"],
  "team": {
    "isOn": false, "workers": 3, "leadSkill": "lead", "host": "herdr",
    "roles": { "builder": { "model": "codex/gpt-6.3-astra", "effort": "high" }, "designer": { "model": "sonnet", "effort": "high", "host": "sessions" } }
  }
}
```

`split` is `never`, `read` or `lanes`. `host`, where workers open, is `auto`, `subagents`, `herdr` or `sessions`. `roles` can name `lead`, `scout`, `builder`, `designer` and `reviewer`, each with any of a `model` (`sonnet`, `opus` or `fable`, or `codex/` and the name Codex gives it), an `effort` (`medium`, `high`, `xhigh` or `max`) and a `host` of its own. What it leaves out isn't set. In a file with no `roles`, `host` is only for the workers that build, as it was up to 0.13.1.

### One session or a team

The switch in **Team**, also at the top of **Repos**, says how work runs. **One session**, the default, does all of it. As a **Team**, the session you open leads: it splits a station's work between workers when that pays, checks what they bring back and joins it. Stations that may split are drawn as parallel tracks.

- **Where it may split:** each station is never split, split between read-only workers that look things up and report, or split into one worker per lane of the plan, each building in its own worktree. Shape and Review start as read-only, Build by lane, and the rest never split.
- **Most workers at once:** one to five, three to start with.
- **Where workers open:** one setting for all of them. As sub-sessions in the Claude app, where pictures and pages show and you click a card to start each one; as terminals in Herdr, which start by themselves; or inside the lead's session, where nothing opens. **Let the lead choose**, the default, leaves it to what the lead's app has. Only places on your Mac are offered, and a role can have a place of its own.
- **Who runs on what:** a model and an effort for each role: the Lead, Scouts who look things up, Builders, Designers who build what people see, and Reviewers. The models are those of the AIs you've connected in AI Models: Claude, and GPT through Codex, whose own list of your account's models is read from `~/.codex`. The efforts are the ones the picked model has. A Claude session can't run a GPT worker, nor a GPT session a Claude one, so a worker on a different AI from the lead opens in Herdr. Nothing is set until you set it, and a worker that isn't set follows the lead, which is told to start it on its own model and effort. **Use Suggested** fills in a starting point: Opus to lead, look up and review, where a miss costs most, and Sonnet to build, which passed the same checks in small tests at about half the cost. The lead passes these on when it starts a worker, and what you say in a task wins for that task.
- **How to lead:** Graphitree's short instructions, or a skill from your Playbook. The short instructions run every worker inside the lead's session. Herdr and the Claude app need a skill that knows how to run them.
- **One lead:** the session you open leads. A session that another one started does its piece, starts and offers no others, and reports what's still needed to the session that started it. The one exception is a task of two unrelated pieces, each big enough for workers of its own: the lead can then start one lead per piece, within the same limit on workers.
- **Names:** the short instructions name each worker by role first, then its part, then the task, such as `Scout · store · stock list`, `Reviewer · …` or `Builder · …`, so a list that cuts long names short still says who is who. The lead calls itself `Lead · <task>` where the app lets a session rename itself.
- **Cost:** in tests, a read-only split used about three times the tokens of one session, and a two-lane build one and a half to two times, in about the same time.

`graphitree workflow` and `get_workflow` tell the session which it is. Working as a team lets the lead commit on the task's own branches, and nothing more: it merges into your main branch or pushes only when you ask. Every served repo follows the switch, unless you set it apart in Repos.

### Serving it to repos

A station can name skills from Playbook › Skills, and so can **For all work**, for skills that belong to no one station, such as house rules. **Serve Repos…** in the Repos tab makes repos follow the workflow without copying skill files in. Tick the ones you want, or **Select All** for every repo that's only yours, and pick how they run. If one can't be served, the rest still are, and it says why. Only git repos can be served: **Not listed**, at the end, names every other project folder, why it isn't there and what gets it listed.

- A repo's own skills come first. **Change Stations…** in its ⋯ menu says which station each one covers, or **Suggest Stations** asks your AI model and you check its picks. Graphitree's skills for those stations stay out.
- Stations its own skills leave empty get Graphitree's skills as links: `.agents/skills/<name>` for every tool, and `.claude/skills/<name>` for Claude Code, which doesn't read `.agents/skills` yet. The links point at `graphitree-data/served/skills/`, which Graphitree rewrites from the Playbook, so a change there reaches every served repo. Nothing is linked over a file or skill already there, and drafts aren't served. Where one of the two folders is a link to the other, each skill is linked once. A skills folder that links to somewhere outside the repo is left alone: when that's `.claude/skills`, other tools still get the skills and Claude Code doesn't, and the app says so.
- The links are listed in the repo's `.git/info/exclude`, so git doesn't see them.
- A notice is written once into `AGENTS.md`, or into `CLAUDE.md` when that's the only one. It tells AI tools to run `graphitree workflow` or call the MCP tool `get_workflow` before anything bigger than a quick fix, and before any plan or review. Both always answer with the workflow as it is now. Inside a served repo they also say which of its own skills to use where. A repo with no agent file gets a new `AGENTS.md`. A repo served by an earlier version keeps the notice it has, and it still works. Workflow › Repos says which have an older one, and **Update Notices**, or **Update Notice** in a repo's **···** menu, swaps it for the new one where it stands. Then commit and push it like the first one. A notice you changed yourself stays as it is.
- Claude Code starts a new worktree from what's on the remote, so a session there sees the notice only once it's committed and pushed. **Commit the notice and push it** does that as you serve, and each repo's line says first what will happen there. **Commit and Push…** does it later. Only the notice's file goes in the commit, and your other changes stay as they are. Graphitree never forces a push, pulls or merges. It doesn't commit on a branch other than main, and doesn't push when commits of yours are waiting on main, since they would go too.
- Each served repo shows **Needs setup** until it's [set up](#setting-a-served-repo-up), then **Ready**. Before new sessions can see the notice it shows **Not committed** or **Not pushed**, with why when you point at it. **Older notice** means the notice is from an earlier version, and still works.
- AI tools need a way to ask: the `graphitree` command or the MCP server. When neither is set up, Workflow says so and can install the command.
- A shared repo (a Work or Client folder, or a remote under someone else's GitHub account) isn't in Select All and asks you to confirm first. Skills for personal repos only stay out of it, and a new `AGENTS.md` is kept out of git there. Nothing is committed unless you choose Commit and Push… for that repo.
- Served repos keep up on their own. Each time you save the workflow after a review, or change a skill in the Playbook, a skill added to a station is linked in every served repo, and one taken off is unlinked. Only links change: a notice you took out stays out. Renaming a skill in Playbook › Skills keeps it on its stations. A served repo moved or renamed in Graphitree keeps its place; one moved some other way shows as not there any more, gets nothing written, and can be forgotten. **Update** remakes a link that broke. **Stop Serving…** takes the links and exclude lines away, and the notice too if you haven't changed it, and can commit and push that. Tick several repos to change how they run or stop serving them together.

Repos you haven't served are left alone, with one exception: a starter (Playbook › Starters) for a repo that's only yours follows the workflow from the start. Skills a station uses are linked instead of copied, its `AGENTS.md` carries the notice, and the repo shows in Repos. Every other skill is copied as before, and the repo owns it. A shared repo's starter copies everything; serve it by hand if you want to.

### Setting a served repo up

The workflow is general, so each served repo gets one session that works out with you what it means there. Graphitree checks what the repo has of its own: instructions (`AGENTS.md`, `CLAUDE.md` and other tools' files), rules, skills, commands and agents. Its own notice, its links and unchanged starter files don't count. **Set Up…**, after serving and on the repo's row, shows what it found and what the session does:

- **A repo with instructions of its own:** the session reads them all, shows where they and your workflow agree, clash or leave gaps, and goes through those with you. The repo's rules win unless you say otherwise.
- **A repo with none:** it reads the code and says what it worked out, asks what it can't see, then shows your general workflow and asks what's different here.

Either way it asks one question at a time, shows the change before writing, and asks before committing. What you settle goes in the repo's agent file under "Workflow in this repo", where every later session reads it.

- **Open in Claude** opens a session in the Claude app with the folder and prompt filled in. Claude asks you to confirm the folder, and you press send. **Start in Terminal** opens Claude Code there, and **Copy Prompt** is for any other tool. Graphitree writes nothing in the repo for this, and never starts a session by itself.
- The session is called `Setup · <repo>`. Terminal starts it with that name. Elsewhere the prompt asks it to name itself, where the app allows that.
- Until a repo is set up, `graphitree workflow` and `get_workflow` also ask the session to offer it once before its first task. "Not now" is fine, and it isn't offered to a session that another one started, or to Claude Code runs with nobody there to answer. `graphitree workflow --setup`, or `get_workflow` with `setup`, gives any tool the prompt.
- **Needs setup** clears when "Workflow in this repo" is on the repo's main branch, as far as this Mac knows. In a shared repo it's enough that the agent file has it. **Mark as Set Up** clears it without a session, for several ticked repos too, and **Set Up Again…** in the ⋯ menu goes over it once more.
- Stop Serving leaves that section in place, since it's the repo's own.

## Notes

Claude Code writes down what it learns about a project and reads it again at the start of the next session. It keeps those notes in its own folder, where other AI tools don't look and a new Claude Code setup has none. **Notes** lists them project by project, and moves the ones you choose into `graphitree-data/notes/`. Nothing moves until you press **Move** or **Move All**.

- **After a move,** Claude Code reads and saves that project's notes in Graphitree, as it did before. They're plain files, so this works with Graphitree closed. Claude's old copies stay until you move them to the Trash. What a session that was still open saves at the old place comes over when you next open Graphitree or come back to it.
- **Put Back** returns a project's notes to Claude Code with everything added since, and takes the setting out again. Graphitree's copy goes to the Trash.
- **A project you move** in Folders takes its notes along, and so does one you rename in Finder. When you move one into another main folder in Finder, or somewhere that Graphitree lists no projects, the page asks whose the notes are, because the two can be for different people. Until you answer, Graphitree tells no AI tool about them and puts them in no backup. Claude Code still reads them in the repo that has its setting.
- **A copy of a project** has that setting too, so Claude Code reads and saves the same notes there. The page names the copy and can take the setting out of it.
- **Notes about you,** such as how you like things explained, have **Add to Playbook**, which puts a line in How You Work.

Your other AI tools use the same notes. `graphitree notes` lists what's known about the project you're in, and `graphitree notes <words>` gives the notes that fit. The MCP server's `get_notes` does the same. `graphitree ask` names the notes that may help under its answer. To save one:

```bash
echo "Round once, on the total." | graphitree notes save --name round-once --about "Round the total once" --kind project --by Codex
```

A note that looks like it has a key or password in it is refused. AI Models has **Add Your Rules** for each tool: your Always and Never lines from the Playbook and, for tools other than Claude Code, when to read and save notes.

**Whose notes show where.** A session sees the notes of the project it's in. With `--all` it also sees those of projects that go with it: in the same separate graph, and for a Work or Client folder, or one without a label, only from inside that folder.

**In a backup.** Folders › Back Up has **Include notes**, with a tick for each main folder and one for the general notes. All are off until you tick them, and a tick goes off when its folder moves to another graph or graphs are made one. With separate graphs, a note goes only in its own graph's backup. A note stays on this Mac, and is named there, when it looks like it has a key or password in it, or names a project from another graph. Names are the folders' own: `work/shop` always counts, `shop` alone is taken for a word, and a client's names count however they're written: the names of a Client folder's projects, and a Work or Client folder's own. General words such as `app` or `jobs` never count alone. When the notes of a ticked folder, or `places.json`, have gone missing, that backup stops and the last one stays as it is. Read a backup in **Review** before the first one goes to an account that others can read. **Restore from Backup…** adds the notes you don't have and leaves the ones you do. A repo that isn't on that Mac yet gets its notes when it is.

## Usage

The Usage page, under AI Models in the rail, is ported from [Claude Usage](https://github.com/MarcusLai07/claude-usage-widget). It shows the AI tools AI Models lists under Connected, today Claude and Codex, and a switch in its header picks one when there's more than one. A tool that isn't listed there doesn't show on the page, in the menu bar, on the widgets or in alerts.

**Claude**
- **Plan limits**: session, weekly and per-model percentages from `api.anthropic.com/api/oauth/usage`, the endpoint behind Claude Code's `/usage`. They cover the whole account: claude.ai, the desktop app's chat, mobile and Claude Code on every device. The request uses Graphitree's own sign-in once you sign in to Claude (**Sign In…** on the Usage page, or in Menu Bar & Alerts): you sign in on Anthropic's page in your browser and paste back the code it shows, and Graphitree renews it itself with `console.anthropic.com/v1/oauth/token`. Until then it borrows Claude Code's sign-in from the keychain, read only. Only Claude Code's terminal command renews that one, not the Code tab in Claude's desktop app, so borrowed readings stop about eight hours after the command last ran. Once a reading has worked, Graphitree reads again every 5 minutes while it's open and keeps the history for the left-over-time chart.
- **Claude Code on this Mac**: every call from `~/.claude/projects` and Claude Desktop's local-agent sessions, with tokens, cost at Anthropic API list prices, sessions and the Context tab's auto-compact and prompt-cache advice. Chat in claude.ai or the desktop app leaves no transcript, so it shows only in the limits.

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

## Credits

### codegraph

[codegraph](https://github.com/colbymchenry/codegraph) by Colby Mchenry, under the MIT License, reads your code. Every index, and so every map and answer in Graphitree, starts with it. If Graphitree is useful to you, please star [colbymchenry/codegraph](https://github.com/colbymchenry/codegraph) on GitHub.

### graphify

Graphitree began as a viewer for the knowledge graphs [graphify](https://github.com/Graphify-Labs/graphify) by Graphify Labs makes, and used them up to 0.11.

Graphitree is an independent app, not affiliated with or endorsed by either project. graphify is a trademark of Graphify Labs.

### Everything else

Graphitree also uses GRDB.swift, Sparkle, sigma.js and graphology. Its Playbook lab is built with React and components from shadcn/ui, Magic UI, Animate UI, Vercel AI Elements, blocks.so, Beautiful UI, [ShitUI](https://shitui.in) and Aceternity UI. The AI model logos belong to their companies. Every package the app includes, with its license, is in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) and in Graphitree › About Graphitree.

## License

Graphitree's own code is under the [MIT License](LICENSE). The third-party code it includes keeps its own license, listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## For developers

Everything below is for working on Graphitree itself.

### Build from source

You need Xcode (the app) and XcodeGen (`brew install xcodegen`).

```bash
Scripts/install.sh --launch
```

This builds a Release copy, installs it as `/Applications/Graphitree.app` and opens it. Without `--launch` it never opens Graphitree or quits a running one. If you aren't signed in to the project's Apple team, add `--sign-locally`, or put `DEVELOPMENT_TEAM=<your team ID>` in front. A copy signed with `--sign-locally` has no team, so its widgets have no shared folder and show nothing; the menu bar and notifications still work. `Scripts/install.sh --help` lists every option.

To work on it in Xcode:

```bash
xcodegen generate
open Graphitree.xcodeproj
```

### Release

1. Put the new version in `MARKETING_VERSION` in `project.yml`. The build number follows it, and copies of Graphitree update when it's higher than theirs.
2. Write what's new in a Markdown file. It's shown in the update window and on the release page.
3. Commit and push.
4. Run:

```bash
Scripts/release.sh --notes whats-new.md
```

It builds the disk image with `Scripts/package.sh` and signs it with the update key. It writes `appcast.xml`, the update feed, then shows what it will publish and asks. On a yes it creates the GitHub release `v<version>` with the disk image and the feed. The feed's address, in `SUFeedURL`, is the newest release's `appcast.xml`, so every copy sees the release right away. `--dry-run` makes everything in `dist/` and publishes nothing. The repo has to be public, and the GitHub CLI signed in as its owner.

After adding, removing or updating a dependency, run `Scripts/notices.py`. It rewrites `THIRD_PARTY_NOTICES.md` and the copy the app shows in About Graphitree, and `package.sh` won't make a release while they're out of date.

`Scripts/package.sh` alone makes `dist/Graphitree-<version>.dmg` and checks it. The app inside is a clean Release build for Apple silicon and Intel, with Sparkle for updates, signed with the project's Apple team, and with no entitlement that lets other programs debug it. It has to verify inside the disk image. Neither script ever opens Graphitree. The signature names the team's Apple Development certificate, which includes its Apple account's email, and anyone can read it with `codesign -dv`.

**The update key.** Updates are signed with a private key in the owner's login Keychain, under the account `graphitree`. The app holds its public half, `SUPublicEDKey` in `project.yml`. The first time `release.sh` signs, the Keychain asks whether `sign_update` may use the key: choose Always Allow. Keep a backup somewhere safe, such as a password manager. Without the key, copies already out there can't update from inside the app, and people would have to download the next version themselves. To export it:

```bash
build.noindex/package/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account graphitree -x graphitree-update-key.txt
```

On another Mac, import it with `-f` in place of `-x`, or pass the file to `release.sh --key-file`. Delete the exported file once it's stored.

### Test

```bash
Scripts/test.sh            # every check, in under a minute
Scripts/test.sh backup     # only the groups with that word in their name. Several words work too
```

It prints what failed and the count. Every line is in `build.noindex/checks/`. The groups are named in `Tests/main.swift`. The checks use made-up repos and a stand-in for codegraph. To run the real one on made-up repos too, which takes a few minutes:

```bash
Scripts/test.sh --codegraph ~/Library/Application\ Support/Graphitree/codegraph/1.6.7/bin/codegraph
```

Do that before a release that changes codegraph's version (`Shared/Codegraph/CodegraphSetup.swift`). Graphitree reads codegraph's database, and the stand-in can't notice a new layout.

`Scripts/shot.sh <panel> out.png` draws a screen without opening a window. Pictures come from a made-up home folder, which it makes the first time, so none can show your projects or settings. `Scripts/test.sh --made-up <folder>` makes one somewhere else, and `MADE_UP_HOME=<folder>` tells `shot.sh` to use it.

### Graph pane

The pane is sigma.js in a web view, bundled with no network access. After editing `Web/src/graph.js`:

```bash
cd Web && npm install && npm run build
```

### Playbook lab

**React · Web** is the React app in `playground/`. It's built into one script and stylesheet in `App/Resources` (`lab.html`, `lab.bundle.js`, `lab.css`) and loaded in a web view with no network access. `lab-manifest.json`, written by the same build from `playground/src/playground/catalog.ts`, lists the libraries the composer can place and the route that opens each (`try/<id>`).

**SwiftUI · Mac** is native, drawn by Graphitree itself. It works the same way, with SwiftUI and Swift Charts as the libraries:

- The main rule is availability. Each way of building a component knows the macOS it needs. The canvas warns when that's newer than the app's deployment target, with the `if #available` to add, and blocks anything this Mac can't draw.
- Extras are the animation style, entrance, Reduce motion, control size, tint and appearance. Each block shows its code.
- The model and rules are in `Shared/SwiftLab.swift`, with each adapter's options and code in `Shared/SwiftLabAdapters/`. Their views are in `App/Views/SwiftLab/`.
- `Scripts/shot.sh lab out.png -labSlots number,chart` renders the canvas, and `Scripts/shot.sh lab <dir>/` renders every slot.

Aceternity UI's components (3D card, aurora background, background beams, card hover effect, hero highlight, lamp, moving border, spotlight and text generate effect) aren't in the repo, since its license doesn't allow sharing their source. The compiled lab in `App/Resources` includes them. To rebuild the lab, copy them from [ui.aceternity.com](https://ui.aceternity.com) into `playground/src/components/ui/` first, under the file names listed in `.gitignore`.

To work on it in a browser, run `npm run dev` in `playground/` (http://localhost:5199). To rebuild what ships in the app:

```bash
cd playground && npm install && npm run build:app
```

### Usage page

The engine is in `Shared/Usage/` (Codex's reader is `CodexSessions.swift`, Antigravity's `AntigravityUsage.swift`) and the views are in `App/Views/Usage/`. `Tests/UsageChecks.swift`, `Tests/CodexChecks.swift` and `Tests/AntigravityChecks.swift` cover them. `Scripts/shot.sh usage out.png -usageTab requests` renders a tab, without asking the keychain. The made-up home has no calls in it, so add `-usage.provider codex -codexHome <folder>` to draw Codex from a folder that has some.

The menu bar is in `App/MenuBar/`: `UsageFeed.swift` keeps both plans read while the app runs and writes the widgets' feed (`Shared/Usage/WidgetFeed.swift`), and `AlertSender.swift` sends what `Shared/Usage/UsageAlerts.swift` finds due. The widget extension is `Widget/`, which compiles only the usage files its drawing needs (see `GraphitreeWidget` in `project.yml`). Its app group is `<team ID>.com.marcuslai.Graphitree`, which macOS lets both use without a provisioning profile; `Scripts/package.sh` fails if a profile ends up in the app. `Tests/WidgetChecks.swift` covers the feed, the notification rules, the login job and the history import. `Scripts/shot.sh widgets <folder>/` draws the menu bar, its menu and every widget size (`-sample YES` for made-up figures, without which there are none, `-plan codex`, `-showLeft YES`), `Scripts/shot.sh usagesettings out.png` the settings sheet, and `Scripts/shot.sh toolcard <folder>/` Antigravity's limits card from made-up readings, read, then with agy closed.
