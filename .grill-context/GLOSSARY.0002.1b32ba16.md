---
fragment: 1b32ba16
generation: 0002
branch: muxify-chat-adapter-process
---

~ Agent
  A coding-agent program running in a Pane that names itself to Muxify through its Extension: Claude Code, Codex, OpenCode, Pi, or any other, such as Membr. The agent's own conversation is a "conversation", never a Session.
  was: A coding-agent CLI (Claude Code, Codex, OpenCode or Pi) running in a Pane, which reports its Status to Muxify through its Extension. The agent's own conversation is a "conversation", never a Session.
  under: Agents

+ Adapter process
  The Chat Adapter of an Agent that Muxify has none built in for: a program that the Config names for the Agent, which Muxify starts for one conversation and talks to in newline JSON on stdin and stdout.
  avoid: plugin, bridge, Extension (which only reports)
  under: Agents

+ Say
  A request that gives the text typed in a Chat View to an Agent through its Adapter process, as the user's turn, in place of a paste into its Pane.
  avoid: send (when you mean this route), paste
  under: Agents

~ Chat View
  A Pane where an Agent runs, shown as a native chat of the Agent's conversation. In it, the user reads the Entries, answers the Approvals, and sends text to the Agent from an input: as a Say when the Agent's Adapter process takes it, else as a paste into the Agent's Pane.
  was: A Pane where an Agent runs, shown as a native chat of the Agent's conversation. In it, the user reads the Entries, answers the Approvals, and sends text to the Agent from an input, as a paste into the Agent's Pane.
  under: Agents
