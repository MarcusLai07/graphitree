## Workflow

This repo follows the owner's workflow from Graphitree. For a question or a quick fix (clear, small, reversible), go ahead and run the check that covers it. For anything bigger, and for any plan or review, run `graphitree workflow` or call `get_workflow` once before you start: it says which stations this size needs and which skill does each. This repo's own rules and skills win over it.

Prove a change once, at the end: the focused check while you work, the whole suite before the commit. A result stands until the code it covers changes, so don't run it again to be sure.

The skills linked into `.agents/skills/` and `.claude/skills/` are Graphitree's and kept out of git, so don't commit them.

## Workflow in this repo

A public, MIT-licensed Mac app that updates through Sparkle, so what's pushed or released reaches strangers. `docs/developing.md` has the build detail.

**Commands**

- `Scripts/test.sh <word>`: the check groups with that word in their name, while you work. They're named in `Tests/main.swift`.
- `Scripts/test.sh`: every check, in two to three minutes. There is no CI, so this is the only gate.
- `Scripts/shot.sh <panel> <out.png>`: draws a screen without a window. The top of `Shots/main.swift` lists the panels.
- After editing `Web/src/graph.js`: `cd Web && npm install && npm run build`. After editing `playground/`: `cd playground && npm install && npm run build:app`. The app ships the built copies.
- `Scripts/clean.sh`: clears the build folder, older disk images and what stopped checks left. `--dry-run` says what would go.
- Before a release that changes codegraph's version: `Scripts/test.sh --codegraph <program>`, because the stand-in the other checks use can't notice a new layout of its database.

**How work goes here**

- Run `git fetch` and `git status -sb` first, and ask before pulling. Work is often done in worktrees, so a checkout can be releases behind.
- Plans, designs and release notes go in the main checkout's `notes/` (the first in `git worktree list`). Git ignores it, so a worktree's copy is deleted with the worktree.
- Test-first, with logic in `Shared/`, where the checks can reach it.
- Ask before adding a dependency: its licence notice ships with the app.
- Work on a branch and commit as you go, one commit per phase, each with the `Co-Authored-By` trailer.
- No pull requests here, whatever a skill says. On the owner's yes to that push, bring the main checkout level with GitHub, merge the branch into `main` there and push `main`, never the branch itself. A yes covers one push. Never force-push.
- Release with the `mac-release` skill and `docs/developing.md` › Release. Notes go in `notes/release-<version>.md`.
- After a release, nothing temporary stays. `Scripts/release.sh` ends with `Scripts/clean.sh`; also delete the scratch copies and test builds you made. The last three disk images in `dist/` stay, as the way back (`docs/developing.md` › Going back).

**Never**

- Open a built copy of the app: it shares the installed app's bundle ID and writes into the owner's real settings. Run `Scripts/install.sh` only when asked.
- Read or test against the owner's real graph folder or Playbook, or serve, commit to or push their other repos: that's their real data. Make up folders and repos.
- Touch the update key in the Keychain, or `SUPublicEDKey` in `project.yml`: installed copies would refuse every later update.

**Gotchas**

- **Real names in a public repo.** Before a commit, and again before a push, search the diff and the messages for the name of every other repo folder on this Mac (`ls ../.. ../../*` from the main checkout). Read only the names, never write the list here, and use made-up names in fixtures.
- **A built app registers itself** with macOS, widget and link handler too. `Scripts/test.sh` and `Scripts/shot.sh` don't build the app, so prefer them. After any other app build, run `pluginkit -r` on its widget and `lsregister -u` on the app.
