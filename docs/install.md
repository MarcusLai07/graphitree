[‹ Graphitree](../README.md)

# Install, update and uninstall

Graphitree runs on macOS 15 or later, on Apple silicon or Intel. The first time you open it, it asks to download codegraph, the program that reads your code (60 MB, about 300 MB unpacked).

## Download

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

## Coming from 0.11 or earlier

Those versions showed graphs made by graphify, and kept Graphitree's own files in graphify's folder, `graphify-out/`. The first time you open a newer one, it installs codegraph, then copies your Playbook, folder labels, separate graphs, cleanup decisions, left-out folders and served workflow to a folder of its own beside it, `graphitree-data/`. It lists what moved and anything that couldn't, and shows each change to your AI tools' settings before making it.

The old folder stays as it is until you delete it. graphify stays too, and the last step says how to remove it. codegraph reads code only, so documents, images and AI memory notes are no longer on the map. The files themselves aren't touched.

## Updates

Graphitree checks for a new version once a day. **Graphitree › Check for Updates…** checks now. When there is one, it shows what's new, and **Install Update** downloads it, checks it was signed with Graphitree's release key by the same developer, replaces the app and reopens it. Updates don't need steps 3 and 4 again, and you keep your settings and permissions. A copy [built from source](developing.md#build-from-source) gets the same offers once a release is newer.

## Uninstall

Choose **Graphitree › Uninstall Graphitree…**. It lists what it removes and what it keeps, and does nothing until you confirm. If the app won't open, run `graphitree uninstall` in a terminal to see the same list, then `graphitree uninstall --yes` to do it, with Graphitree quit. Without the `graphitree` command, use `/Applications/Graphitree.app/Contents/MacOS/graphitree-cli uninstall`.

It removes:

- Graphitree's lines in your AI tools' instructions files, your Always and Never lines among them, and its MCP server in chat apps. A copy of each file as it was goes to the Trash.
- The settings that tell Claude Code to keep its notes in Graphitree and let it open them. The notes go back to where Claude Code had them first, and your own rules to `~/.claude/CLAUDE.md`. Any that can't are named, and stay in `graphitree-data/`.
- The `graphitree` command link, the background job, and the open-at-login job.
- Its AI keys and its own sign-in to Claude in the Keychain. These can't be put back. Claude Code's sign-in stays.
- Its Privacy & Security permissions. macOS doesn't let it reset the `graphitree` command's own Documents access, which the background job asks for, so if you turned that job on, check System Settings › Privacy & Security › Files & Folders afterwards.
- Each project's index (`.graphitree/`), worktrees' included, and any `codegraph.json` Graphitree wrote. These are deleted rather than moved to the Trash, since they can be made again from your code.
- The app, its copy of codegraph, its settings, Application Support folder, the folder it shares with its widgets and the widgets' own sandbox folder, caches and logs, and the backup copies it made of other tools' files. All of these go to the Trash.

It keeps `graphitree-data/`, with your Playbook and decisions, and any Playbook lines in your repos, which are part of each repo. If an earlier Graphitree installed graphify for you, that stays too, and the list says how to remove it. `Shared/Uninstall.swift` has the full list.

A downloaded copy is removed from wherever it is, Downloads included. The disk image you downloaded stays, so delete it yourself.
