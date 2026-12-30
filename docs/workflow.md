[‹ Graphitree](../README.md)

# Workflow

Workflow shows how work moves from an idea to production, as one line of stations: Orient, Shape, Plan, Build, Prove, Review, Integrate, Ship and After it ships. Each station has a job and a gate for when work leaves it, and some list their steps. Ways in are drawn in orange above the line, and paths back are dashed below it. Routes by size say which stations a quick fix, a change or a project goes through. The default line has no skills in it, so anyone can start from it.

It has five tabs, and opens on the one you used last:

- **Line:** the drawing, the station you click, and **Change the workflow**.
- **Routes:** ways in, routes by size and paths back.
- **Team:** one session or a team, and how a team works.
- **Skills:** every skill you have, by the station that uses it, then the ones for all work and the ones on no station. You read, change, add and remove them here, and it has the ways to find and make more.
- **Repos:** the repos that follow the workflow, and how each one runs.

Import, Export and Reset are in the menu at the top.

**Nothing you change here goes out until you've reviewed it.** Changes wait, also when you close Workflow or quit, and a bar on every tab says how many there are. **Review…** lists each change in words, with a changed skill's old and new text, and what it does in every served repo. **Save and Update** then saves the workflow and its skills and brings those repos up to date, and names any it couldn't. **Discard…** goes back to what's saved. Until you save, your repos, `graphitree workflow`, Serve Repos… and Export all go by the saved one. Import… shows its own preview and saves at once, so it asks you to save or discard waiting changes first. Undoing an import asks first, then saves at once too. A skill the Playbook's chat writes waits here for your review; to rewrite one, it's sent the full text of each skill you name in the chat. How one repo runs and which stations its own skills cover are that repo's settings, and are saved as you set them.

- **By hand:** click a station to rename it, change its job, gate and steps, move it, add one beside it, or remove it. Removing a station also removes its ways in and paths back, after you confirm. Ways in, paths back and routes are edited in Routes.
- **By prompt:** say what to change in **Change the workflow**. The model that answers your chats in AI Models (Claude Code, an API key or a model on this Mac) sends back the whole workflow with the change. You see what changes and the new line before choosing Apply or Discard. Applied, it waits for your review like any other change, and Undo takes it back until then. Claude Code runs with no tools for this.
- **Skills on a station:** click a skill's name to read what it does, and its × to take it off.
- **Finding and making skills:** two ready prompts with your workflow written in. **Use skills as they are** finds skills for your stations and installs the ones you pick without changing them. **Make skills your own** saves the original, tests before and after, and records every cut. Copy one into your AI tool, or use **Start in Terminal…** to pick a folder and open Claude Code there. The prompt goes through a temporary file, which is removed when Claude Code exits. Either prompt ends by asking whether your workflow should change, as a request you paste into Change the workflow. **Add Skills from a Folder…** brings the finished skills back: pick a skill's folder, a folder of skills, a repo, or a plugin or bundle of plugins (`skills/`, `plugins/<plugin>/skills/`), read each one, pick the station it's for (or **Suggest Stations**), and they wait for your review with their other text files, on their stations. A skill you have already stays unless you replace it.

The workflow and its skills are kept in `playbook.json`, so they're backed up with the playbook. Until you change it, nothing is written and you get Graphitree's current default. **Reset…** puts the default back, once you've reviewed that too.

## Import and Export

**Export…** writes the workflow and the skills it uses to a new folder: `workflow.json` at the top, and each skill in `skills/<name>/`. Skills set for personal repos or named repos only stay behind, along with their names, and so do drafts. Export says which.

**Import…** reads a folder like that. You see the incoming line, what it changes, and each skill with its text and where the workflow uses it, and nothing is saved until you choose Import. A skill you have already stays unless you tick it, and ones that are the same word for word are left off the list. Importing the same folder again later shows only what changed. Undo… puts back both your workflow and your skills, until you save another change or close Workflow.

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

## One session or a team

The switch in **Team**, also at the top of **Repos**, says how work runs. **One session**, the default, does all of it. As a **Team**, the session you open leads: it splits a station's work between workers when that pays, checks what they bring back and joins it. Stations that may split are drawn as parallel tracks.

- **Where it may split:** each station is never split, split between read-only workers that look things up and report, or split into one worker per lane of the plan, each building in its own worktree. Shape and Review start as read-only, Build by lane, and the rest never split.
- **Most workers at once:** one to five, three to start with.
- **Where workers open:** one setting for all of them. As sub-sessions in the Claude app, where pictures and pages show and you click a card to start each one; as terminals in Herdr, which start by themselves; or inside the lead's session, where nothing opens. **Let the lead choose**, the default, leaves it to what the lead's app has. Only places on your Mac are offered, and a role can have a place of its own.
- **Who runs on what:** a model and an effort for each role: the Lead, Scouts who look things up, Builders, Designers who build what people see, and Reviewers. The models are those of the AIs you've connected in AI Models: Claude, and GPT through Codex, whose own list of your account's models is read from `~/.codex`. The efforts are the ones the picked model has. A Claude session can't run a GPT worker, nor a GPT session a Claude one, so a worker on a different AI from the lead opens in Herdr. Nothing is set until you set it, and a worker that isn't set follows the lead, which is told to start it on its own model and effort. **Use Suggested** fills in a starting point: Opus to lead, look up and review, where a miss costs most, and Sonnet to build, which passed the same checks in small tests at about half the cost. The lead passes these on when it starts a worker, and what you say in a task wins for that task.
- **How to lead:** Graphitree's short instructions, or a skill of yours. The short instructions run every worker inside the lead's session. Herdr and the Claude app need a skill that knows how to run them.
- **One lead:** the session you open leads. A session that another one started does its piece, starts and offers no others, and reports what's still needed to the session that started it. The one exception is a task of two unrelated pieces, each big enough for workers of its own: the lead can then start one lead per piece, within the same limit on workers.
- **Names:** the short instructions name each worker by role first, then its part, then the task, such as `Scout · store · stock list`, `Reviewer · …` or `Builder · …`, so a list that cuts long names short still says who is who. The lead calls itself `Lead · <task>` where the app lets a session rename itself.
- **Cost:** in tests, a read-only split used about three times the tokens of one session, and a two-lane build one and a half to two times, in about the same time.

`graphitree workflow` and `get_workflow` tell the session which it is. Working as a team lets the lead commit on the task's own branches, and nothing more: it merges into your main branch or pushes only when you ask. Every served repo follows the switch, unless you set it apart in Repos.

## Serving it to repos

A station can name skills from the Skills tab, and so can **For all work**, for skills that belong to no one station, such as house rules. **Serve Repos…** in the Repos tab makes repos follow the workflow without copying skill files in. Tick the ones you want, or **Select All** for every repo that's only yours, and pick how they run. If one can't be served, the rest still are, and it says why. A repo's notes move from Claude Code to Graphitree with it, and its row says how many ([more about notes](notes.md)). Only git repos can be served: **Not listed**, at the end, names every other project folder, why it isn't there and what gets it listed.

- A repo's own skills come first. **Change Stations…** in its ⋯ menu says which station each one covers, or **Suggest Stations** asks your AI model and you check its picks. Graphitree's skills for those stations stay out.
- Stations its own skills leave empty get Graphitree's skills as links: `.agents/skills/<name>` for every tool, and `.claude/skills/<name>` for Claude Code, which doesn't read `.agents/skills` yet. The links point at `graphitree-data/served/skills/`, which Graphitree rewrites from your skills, so a change you've reviewed and saved reaches every served repo. Nothing is linked over a file or skill already there, and drafts aren't served. Where one of the two folders is a link to the other, each skill is linked once. A skills folder that links to somewhere outside the repo is left alone: when that's `.claude/skills`, other tools still get the skills and Claude Code doesn't, and the app says so.
- The links are listed in the repo's `.git/info/exclude`, so git doesn't see them.
- A notice is written once into `AGENTS.md`, or into `CLAUDE.md` when that's the only one. It tells AI tools to run `graphitree workflow` or call the MCP tool `get_workflow` before anything bigger than a quick fix, and before any plan or review. Both always answer with the workflow as it is now. Inside a served repo they also say which of its own skills to use where. A repo with no agent file gets a new `AGENTS.md`. A repo served by an earlier version keeps the notice it has, and it still works. Workflow › Repos says which have an older one, and **Update Notices**, or **Update Notice** in a repo's **···** menu, swaps it for the new one where it stands. Then commit and push it like the first one. A notice you changed yourself stays as it is.
- Claude Code starts a new worktree from what's on the remote, so a session there sees the notice only once it's committed and pushed. **Commit the notice and push it** does that as you serve, and each repo's line says first what will happen there. **Commit and Push…** does it later. Only the notice's file goes in the commit, and your other changes stay as they are. Graphitree never forces a push, pulls or merges. It doesn't commit on a branch other than main, and doesn't push when commits of yours are waiting on main, since they would go too.
- Each served repo shows **Needs setup** until it's [set up](#setting-a-served-repo-up), then **Ready**. Before new sessions can see the notice it shows **Not committed** or **Not pushed**, with why when you point at it. **Older notice** means the notice is from an earlier version, and still works.
- AI tools need a way to ask: the `graphitree` command or the MCP server. When neither is set up, Workflow says so and can install the command.
- A shared repo (a Work or Client folder, or a remote under someone else's GitHub account) isn't in Select All and asks you to confirm first. Skills for personal repos only stay out of it, and a new `AGENTS.md` is kept out of git there. Nothing is committed unless you choose Commit and Push… for that repo.
- Served repos keep up on their own. Each time you save after a review, a skill added to a station is linked in every served repo, and one taken off is unlinked. Only links change: a notice you took out stays out. A renamed skill keeps its stations. One you remove leaves them. A served repo moved or renamed in Graphitree keeps its place; one moved some other way shows as not there any more, gets nothing written, and can be forgotten. **Update** remakes a link that broke. **Stop Serving…** takes the links and exclude lines away, and the notice too if you haven't changed it, and can commit and push that. The repo's notes stay in Graphitree, and **Put Back** in Notes returns them. Tick several repos to change how they run or stop serving them together.

Repos you haven't served are left alone, with one exception: a starter (Playbook › Starters) for a repo that's only yours follows the workflow from the start. Skills a station uses are linked instead of copied, its `AGENTS.md` carries the notice, and the repo shows in Repos. Every other skill is copied as before, and the repo owns it. A shared repo's starter copies everything; serve it by hand if you want to.

## Setting a served repo up

The workflow is general, so each served repo gets one session that works out with you what it means there. Graphitree checks what the repo has of its own: instructions (`AGENTS.md`, `CLAUDE.md` and other tools' files), rules, skills, commands and agents. Its own notice, its links and unchanged starter files don't count. **Set Up…**, after serving and on the repo's row, shows what it found and what the session does:

- **A repo with instructions of its own:** the session reads them all, shows where they and your workflow agree, clash or leave gaps, and goes through those with you. The repo's rules win unless you say otherwise.
- **A repo with none:** it reads the code and says what it worked out, asks what it can't see, then shows your general workflow and asks what's different here.

Either way it asks one question at a time, shows the change before writing, and asks before committing. What you settle goes in the repo's agent file under "Workflow in this repo", where every later session reads it.

- **Open in Claude** opens a session in the Claude app with the folder and prompt filled in. Claude asks you to confirm the folder, and you press send. **Start in Terminal** opens Claude Code there, and **Copy Prompt** is for any other tool. Graphitree writes nothing in the repo for this, and never starts a session by itself.
- The session is called `Setup · <repo>`. Terminal starts it with that name. Elsewhere the prompt asks it to name itself, where the app allows that.
- Until a repo is set up, `graphitree workflow` and `get_workflow` also ask the session to offer it once before its first task. "Not now" is fine, and it isn't offered to a session that another one started, or to Claude Code runs with nobody there to answer. `graphitree workflow --setup`, or `get_workflow` with `setup`, gives any tool the prompt.
- **Needs setup** clears when "Workflow in this repo" is on the repo's main branch, as far as this Mac knows. In a shared repo it's enough that the agent file has it. **Mark as Set Up** clears it without a session, for several ticked repos too, and **Set Up Again…** in the ⋯ menu goes over it once more.
- Stop Serving leaves that section in place, since it's the repo's own.
