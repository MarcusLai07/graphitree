[‹ Graphitree](../README.md)

# Playbook lab

The Playbook Lab window is a composer for trying UI libraries before you verify them in the Playbook. It starts with an empty canvas:

- Add components (toast, drawer, KPI number, hero, agent step…).
- Pick which library draws each one, set its options, and add extras such as Motion entrance animations or reduced motion.
- Choices that can't run on the canvas, or that go against a Playbook rule, say why. Examples: a library that needs Motion when it's off, a Radix component in a Base UI app, two toast libraries, or a marketing-only effect on an app screen.
- Each block shows its install commands and code, and the canvas copies them all at once.

Library cards show Try It, which opens that library on a fresh canvas. The lab also has a Verdicts table and the older side-by-side notes pages.

The window's toolbar switches between two canvases.

**React · Web** tries web libraries. **SwiftUI · Mac** tries SwiftUI and Swift Charts, and warns when a choice needs a newer macOS than the app supports.
