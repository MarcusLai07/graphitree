<div align="center">
<img src="docs/images/icon.png" width="112" alt="Graphitree's icon: a small tree of joined dots">
<h1>Graphitree</h1>
<p><b>All your code as one map, and your AI tools can ask it.</b></p>
<p>A native Mac app for people who work with Claude Code, Codex, Gemini and the rest across more than one project.</p>
<a href="https://github.com/MarcusLai07/graphitree/releases/latest"><img src="docs/images/download.svg" height="52" alt="Download for Mac"></a>
<p><sub>macOS 15 or later · Apple silicon and Intel · free and open source</sub></p>
</div>

<picture>
<source media="(prefers-reduced-motion: reduce)" srcset="docs/images/map-still.webp">
<img src="docs/images/map.webp" width="100%" alt="The map starts with six projects as glowing dots around a gold centre. It flies into one of them, called shop, then into its cart folder, then into the file cart.ts, where each dot is a function.">
</picture>
<p align="center"><sub>From every project, to one project, to one folder, to the functions in one file. These projects are made up.</sub></p>

Graphitree maps the code in all your projects, answers your AI tools' questions about it, and keeps the Playbook and workflow they follow.

**What you're looking at:** every dot is a project, a folder, a file or a function. The lines show what's inside what, and which code uses which. Double-click a dot to go in.

## How it works

<p>
<picture>
<source media="(max-width: 600px) and (prefers-reduced-motion: reduce)" srcset="docs/images/how-it-works-tall-still.webp">
<source media="(max-width: 600px)" srcset="docs/images/how-it-works-tall.webp">
<source media="(prefers-reduced-motion: reduce)" srcset="docs/images/how-it-works-wide-still.webp">
<img src="docs/images/how-it-works-wide.webp" width="100%" alt="Graphitree reads the code in your projects and keeps one map of it on your Mac. Claude Code, Codex, Gemini CLI, Copilot and OpenCode ask it, and it answers.">
</picture>
</p>

1. **You choose the folder your projects are in.** Graphitree reads the code in all of them with [codegraph](https://github.com/colbymchenry/codegraph) by Colby Mchenry. See [Credits](#credits).
2. **It keeps one map, on your Mac.** A project is brought up to date before each answer about it.
3. **Your AI tools ask it.** They get the code involved, with its file and line, instead of searching for it file by file.

Your code stays on your Mac. Parts of it reach an AI model only when a tool of yours asks for them.

## Ask it anything about your code

You can ask too. Where do we submit an order?

```console
$ graphitree ask "where do we submit an order"
work/shop
  src/pay/checkout.ts:3  function  submitOrder
  src/app/[id]/page.ts:1  function  orderPage
  src/server.ts:7  function  createOrder
  src/server.ts:11  route  POST /orders
```

And what would break if I changed this?

```console
$ graphitree affected Cart.add
work/shop: method Cart::add, src/cart/cart.ts:6
  src/pay/checkout.ts:4  submitOrder  calls
1 place.
```

It works with Claude Code, Codex, Gemini CLI, Antigravity, GitHub Copilot CLI and OpenCode, and with apps that take an MCP server, such as Claude Desktop, Cursor and VS Code.

## What one AI learns, all of them know

Claude Code writes down what it learns about a project, in a place your other AI tools don't look. Move those notes into Graphitree and they can all read them, and add their own. [More about notes](docs/notes.md)

<img src="docs/images/notes.webp" width="100%" alt="The Notes page, with a made-up project called shop open. It lists what AI tools have learned, such as invoice-rounding, saved by Codex: round once, on the total, never on each line. Below the projects are your own rules and the general notes.">

## One line from idea to shipped

Your workflow is a line of stations, each with a job and a gate for when work leaves it. Make it yours, and the repos you choose follow it, so every AI session starts out knowing how you work. [More about the workflow](docs/workflow.md)

<img src="docs/images/workflow.webp" width="100%" alt="The Workflow page: a line of stations from Orient, Shape and Plan through Build, Prove and Review to Integrate, Ship and After it ships. Ways in are drawn above it, and paths back below.">

## Plan limits at a glance

See how much of your Claude, Codex and other AI plans is left, when it resets, and whether it will last. It's in the app, the menu bar and desktop widgets, and it can tell you before you run out. [More about usage](docs/usage.md)

<img src="docs/images/usage.webp" width="100%" alt="The Usage page with made-up numbers: session and weekly limits as bars, a chart of what's left over time, and the tokens, requests and cost of Claude Code on this Mac.">

## Your picks, in one Playbook

Which library do you use for dates? For toasts? What have you moved off? The Playbook holds your answers and your rules, and AI tools can look there before they build. It comes with [a lab](docs/playbook-lab.md) for trying libraries first.

<img src="docs/images/playbook.webp" width="100%" alt="The Playbook with made-up picks: a library for each job, such as Day.js for dates, with the ones left behind crossed out.">

## Download

1. Get `Graphitree-<version>.dmg` from the [latest release](https://github.com/MarcusLai07/graphitree/releases/latest), open it, and drag **Graphitree** onto **Applications**.
2. Open it from Applications. **The first time, macOS stops it** and says Apple couldn't verify it, because it's signed with its developer's free Apple account, which can't have Apple check it. Click **Done**, then go to **System Settings › Privacy & Security** and click **Open Anyway**.
3. Graphitree asks to download codegraph, the program that reads your code (60 MB, about 300 MB unpacked). Then you choose the folder your projects are in.

Later versions install from inside the app. [Every step in full](docs/install.md), and how to update, come from an older version or uninstall.

## Read more

| | |
|---|---|
| <a name="install"></a><a name="uninstall"></a>[Install, update and uninstall](docs/install.md) | Every step, and what uninstalling removes and keeps |
| <a name="what-it-reads-and-writes"></a>[What it reads and writes](docs/files.md) | Every file and sign-in it touches on your Mac, and why |
| <a name="notes"></a>[Notes](docs/notes.md) | Moving them, saving one, cleaning up, who sees which, and backups |
| <a name="workflow"></a>[Workflow](docs/workflow.md) | Changing it, serving it to repos, and working as a team of sessions |
| <a name="usage"></a>[Usage](docs/usage.md) | Where each tool's numbers come from, the menu bar, widgets and notifications |
| <a name="playbook-lab"></a>[Playbook lab](docs/playbook-lab.md) | Trying UI libraries before they go in the Playbook |
| <a name="for-developers"></a>[For developers](docs/developing.md) | Building from source, testing and releasing |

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
