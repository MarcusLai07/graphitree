[‹ Graphitree](../README.md)

# Notes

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
