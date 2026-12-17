## Workflow

This repo follows the owner's workflow from Graphitree: the stations work moves through from an idea to production, what each is for, when work leaves it, and which skill to use there. Before you start a task, run `graphitree workflow` or call Graphitree's MCP tool `get_workflow`, and follow what it says. The repo's own skills come first. Graphitree's skills for the stations they leave empty are linked into `.agents/skills/` and `.claude/skills/` and kept out of git, so don't commit them or copy them in.

## Workflow in this repo

Graphitree is a public, MIT-licensed Mac app that updates through Sparkle. Its owner is the only
person running it today. The README says what each screen does, and its For developers part has
the build detail. The Xcode project is generated from `project.yml`.

**Commands**

- Checks: `Scripts/test.sh`
- Before a release that changes codegraph's version: `Scripts/test.sh --codegraph <program>` too.
  The stand-in the other checks use can't notice a new layout of its database.
- Render a screen without a window: `Scripts/shot.sh <panel> <out.png>`. The top of
  `Shots/main.swift` lists the panels and their options.
- Graph pane, after editing `Web/src/graph.js`: `cd Web && npm install && npm run build`
- Playbook lab, after editing `playground/`: `cd playground && npm install && npm run build:app`
- Package without publishing: `Scripts/package.sh`

**Stations**

- **Orient:** run `git fetch`, then `git status -sb`, first. Work is often done in worktrees, so a checkout can be
  releases behind GitHub. If it is, say so and ask before pulling. Don't read code or start work
  on a stale checkout.
- **Shape and Plan:** designs, mock-ups, plans and release notes go in the main checkout's
  `notes/`, never a worktree's. `notes/` is git-ignored, so a worktree's copy is deleted with it.
  `git worktree list` names the main checkout first.
- **Build:** test-first. Logic goes in `Shared/`, with its checks in `Tests/`. Work on a branch,
  never on `main`: the worktree's own branch, or a new one in the main checkout. Commit locally as
  you go, one commit per phase when there's a plan, each ending with the `Co-Authored-By` trailer
  for the model that wrote it.
- **Prove:** `Scripts/test.sh`, and `Scripts/shot.sh` for anything on screen. There is no CI, so
  these are the only gates.
- **Integrate:** this repo uses no pull requests. Where the workflow or a skill says to open or
  merge one, or never to push `main`, do this instead: when the owner says yes to that push, merge
  the branch into `main` and push `main`. Do the merge in the main checkout, which has `main`
  checked out, after bringing it level with GitHub. Each push needs its own yes. Never force-push,
  and don't push the branch itself.
- **Ship:** the `mac-release` skill and README › Release. Notes go in `notes/release-<version>.md`,
  `Scripts/release.sh --dry-run` runs first, and the script asks before it publishes.
- **After it ships:** a mistake that came back gets a line under Gotchas.
- There is no server or database, so `deploy`, `backup-restore`, `postgres-standards`,
  `auth-standards`, `db-exposure` and `abuse-protection` don't apply.

**Never**

- Open or launch a built copy of the app. It shares the installed app's bundle ID and writes into
  the owner's real settings. Run `Scripts/install.sh` only when asked.
- Read or test against the owner's real graph folder or Playbook, or serve, commit to or push in
  their other repos. Use made-up folders and repos.
- Touch the update key in the Keychain, or `SUPublicEDKey` in `project.yml`.

**Gotchas**

- **Real names in a public repo.** Fixtures, examples and commit messages use made-up names. Before
  a commit, and again before a push, search the diff and the commit messages for the name of every
  other repo folder on the owner's Mac. From the main checkout, `ls ../.. ../../*` lists them. Read
  only the names, and never write the list into this repo.
- **A built app registers itself.** Building the app scheme registers that copy's widget and link
  handler with macOS. `Scripts/test.sh` and `Scripts/shot.sh` build tools, not app bundles, so
  prefer them. After any other app build, unregister the copy: `pluginkit -r` on its widget and
  `lsregister -u` on the app.
- **Dependencies.** After adding, removing or updating one, run `Scripts/notices.py`, or
  `Scripts/package.sh` refuses. Ask before adding one.
- **Kept out of git on purpose:** `notes/`, `.claude/`, Graphitree's links in `.agents/skills/`,
  and the Aceternity UI sources listed in `.gitignore`.
