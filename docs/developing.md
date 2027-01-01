[‹ Graphitree](../README.md)

# For developers

Everything below is for working on Graphitree itself.

## Build from source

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

## Release

1. Put the new version in `MARKETING_VERSION` in `project.yml`. The build number follows it, and copies of Graphitree update when it's higher than theirs.
2. Write what's new in a Markdown file. It's shown in the update window and on the release page.
3. Commit and push.
4. Run:

```bash
Scripts/release.sh --notes whats-new.md
```

It builds the disk image with `Scripts/package.sh` and signs it with the update key. It writes `appcast.xml`, the update feed, then shows what it will publish and asks. On a yes it creates the GitHub release `v<version>` with the disk image and the feed. The feed's address, in `SUFeedURL`, is the newest release's `appcast.xml`, so every copy sees the release right away. `--dry-run` makes everything in `dist/` and publishes nothing. The repo has to be public, and the GitHub CLI signed in as its owner.

Once the release is out, it runs `Scripts/clean.sh`, which clears the build folder, the lab's build output, older disk images and what stopped checks left behind. Run it yourself after building or testing without a release. `--dry-run` says what would go. `dist/` keeps the three newest versions, and an older disk image goes only when GitHub has the same file.

After adding, removing or updating a dependency, run `Scripts/notices.py`. It rewrites `THIRD_PARTY_NOTICES.md` and the copy the app shows in About Graphitree, and `package.sh` won't make a release while they're out of date.

`Scripts/package.sh` alone makes `dist/Graphitree-<version>.dmg` and checks it. The app inside is a clean Release build for Apple silicon and Intel, with Sparkle for updates, signed with the project's Apple team, and with no entitlement that lets other programs debug it. It has to verify inside the disk image. Neither script ever opens Graphitree. The signature names the team's Apple Development certificate, which includes its Apple account's email, and anyone can read it with `codesign -dv`.

The app ships without its debug names. `dist/Graphitree-<version>.symbols.zip` has them, for reading a crash report of that version with `atos`. Don't publish it: it holds the paths of the Mac that built it.

**Going back.** Every release stays on GitHub with its disk image and its feed, its code is at the tag `v<version>`, and `dist/` has the last three disk images. An update only ever goes to a higher version, so a bad release takes two steps:

1. Stop offering it. The feed is the one of the release marked latest, so mark the one before:

   ```bash
   gh release edit v<the version before> --latest --repo MarcusLai07/graphitree
   curl -fsSL https://github.com/MarcusLai07/graphitree/releases/latest/download/appcast.xml | grep sparkle:version
   ```

   The second line shows what copies are offered now, which should be the version before. Copies that haven't updated then stay where they are, and new people download the good version. One that installs updates by itself may already have downloaded the bad one.
2. Reach the copies that did update: take the bad change out with `git revert`, give it a version higher than the bad one, and release that.

To put one Mac back, quit Graphitree and drag the app from the older disk image into Applications. Do step 1 first, or it offers the bad version again. An older version makes its index again when the layout differs. It may not read other files a newer one saved, so check that before relying on it.

**The update key.** Updates are signed with a private key in the owner's login Keychain, under the account `graphitree`. The app holds its public half, `SUPublicEDKey` in `project.yml`. The first time `release.sh` signs, the Keychain asks whether `sign_update` may use the key: choose Always Allow. Keep a backup somewhere safe, such as a password manager. Without the key, copies already out there can't update from inside the app, and people would have to download the next version themselves. To export it, after a build:

```bash
build.noindex/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_keys --account graphitree -x graphitree-update-key.txt
```

On another Mac, import it with `-f` in place of `-x`, or pass the file to `release.sh --key-file`. Delete the exported file once it's stored.

## Test

```bash
Scripts/test.sh            # every check, in two to three minutes
Scripts/test.sh backup     # only the groups with that word in their name. Several words work too
```

It prints what failed and the count. Every line is in `build.noindex/checks/`. The groups are named in `Tests/main.swift`. The checks use made-up repos and a stand-in for codegraph. To run the real one on made-up repos too, which takes a few minutes:

```bash
Scripts/test.sh --codegraph ~/Library/Application\ Support/Graphitree/codegraph/1.6.7/bin/codegraph
```

Do that before a release that changes codegraph's version (`Shared/Codegraph/CodegraphSetup.swift`). Graphitree reads codegraph's database, and the stand-in can't notice a new layout.

`Scripts/shot.sh <panel> out.png` draws a screen without opening a window. Pictures come from a made-up home folder, which it makes the first time, so none can show your projects or settings. `Scripts/test.sh --made-up <folder>` makes one somewhere else, and `MADE_UP_HOME=<folder>` tells `shot.sh` to use it.

`Scripts/readme-pictures.sh` draws the README's film of the map, its "how it works" picture and the card for shared links again, from that same made-up home.

## Graph pane

The pane is sigma.js in a web view, bundled with no network access. After editing `Web/src/graph.js`:

```bash
cd Web && npm install && npm run build
```

## Playbook lab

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

## Usage page

The engine is in `Shared/Usage/` (Codex's reader is `CodexSessions.swift`, Antigravity's `AntigravityUsage.swift`) and the views are in `App/Views/Usage/`. `Tests/UsageChecks.swift`, `Tests/CodexChecks.swift` and `Tests/AntigravityChecks.swift` cover them. Running now is `RunningSessions.swift` and `RunningNowView.swift`, and `App/MenuBar/RunningNowMenu.swift` in the menu, covered by `Tests/RunningSessionsChecks.swift`; `Scripts/shot.sh running out.png` draws it from made-up sessions, and `GraphitreeChecks --running` prints what it reads on this Mac, to hold against `top`. `Scripts/shot.sh usage out.png -usageTab requests` renders a tab, without asking the keychain. The made-up home has no calls in it, so add `-usage.provider codex -codexHome <folder>` to draw Codex from a folder that has some.

The menu bar is in `App/MenuBar/`: `UsageFeed.swift` keeps both plans read while the app runs and writes the widgets' feed (`Shared/Usage/WidgetFeed.swift`), and `AlertSender.swift` sends what `Shared/Usage/UsageAlerts.swift` finds due. The widget extension is `Widget/`, which compiles only the usage files its drawing needs (see `GraphitreeWidget` in `project.yml`). Its app group is `<team ID>.com.marcuslai.Graphitree`, which macOS lets both use without a provisioning profile; `Scripts/package.sh` fails if a profile ends up in the app. `Tests/WidgetChecks.swift` covers the feed, the notification rules, the login job and the history import. `Scripts/shot.sh widgets <folder>/` draws the menu bar, its menu and every widget size (`-sample YES` for made-up figures, without which there are none, `-plan codex`, `-showLeft YES`), `Scripts/shot.sh usagesettings out.png` the settings sheet, and `Scripts/shot.sh toolcard <folder>/` Antigravity's limits card from made-up readings, read, then with agy closed.
