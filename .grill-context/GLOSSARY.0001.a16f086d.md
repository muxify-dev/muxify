---
fragment: a16f086d
generation: 0001
branch: muxify-propose-read-mode-for
---

+ Chat View
  A Pane where an Agent runs, shown as a native chat of the Agent's conversation. In it, the user reads the Entries, answers the Approvals, and sends text to the Agent from an input, as a paste into the Agent's Pane.
  avoid: Read Mode, conversation mode, chat mode
  under: Agents

+ Terminal View
  A Pane shown as its terminal, as Muxify has always shown it. Every Pane has a Terminal View; a Pane where an Agent runs also has a Chat View.
  avoid: raw view, terminal mode
  under: Agents

+ Approval
  A question from an Agent that waits for the user: a tool permission, a choice question, or a plan to accept. The first answer wins, from a Chat View or from the terminal.
  avoid: permission prompt (when you mean all three kinds), ask, request
  under: Agents

+ Chat Adapter
  The part that turns one kind of Agent into Entries, Status and Approvals, and takes the user's answers back to it. Muxify has one for Claude Code and one for Codex; any other Agent can bring its own.
  avoid: decoder (when you mean the whole), integration, connector, Extension (which only reports)
  under: Agents

+ Conversation Feed
  The Host Server's live stream of one Agent conversation: its Entries after an index the app names, its Status, and its open Approvals.
  avoid: transcript stream, chat subscription
  under: Agents
