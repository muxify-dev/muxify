---
fragment: 5e2d9a71
generation: 0005
branch: muxify-mobile-chat-view
---

+ Missing Extension
  An Agent set up on this Mac with no Muxify part at all, which `install.sh --check` calls `not installed`. The Agent reports nothing, so its Pane stays at an Agent Start in the Chat View.
  avoid: Outdated Extension (which has at least one part)
  under: Agents

~ Extensions Button
  The button in the header of every App Window, left of the Update Button, that shows while an Outdated Extension or a Missing Extension exists. A click opens the Extensions Popover. "Not now" hides it until a later check finds other lines.
  was: The button in the header of every App Window, left of the Update Button, that shows while an Outdated Extension exists. A click opens the Extensions Popover. "Not now" hides it until a later check finds other outdated lines.
  under: Agents

~ Extensions Popover
  The popover that the Extensions Button opens in its own App Window, with each Agent whose Extension is outdated or missing, and two choices: Not now, and Update Extensions, or Install Extensions when none is outdated. Muxify never opens it by itself.
  was: The popover that the Extensions Button opens in its own App Window, with each outdated Agent and its parts, and two choices: Not now, and Update Extensions. Muxify never opens it by itself.
  under: Agents
