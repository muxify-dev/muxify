# A say takes a Request id, and the Host Server sends its text once

Decided on 2026-12-21, at Gleb's request.

> Follows [ADR-0086](0086-the-mac-app-and-the-host-server-agree-on-a-protocol-and-capabilities-never-on-a-build.md) and the Request ledger of [ADR-0093](0093-a-host-server-request-with-a-request-id-may-be-sent-again.md). It is the Host's half of the phone's bad-connection work: a message that the phone sends again must not reach the Agent twice.

The phone sends a message with `say`. On a bad link, the phone does not know whether a `say` that got no answer reached the Agent. If it sends the message again, the Agent can hear it twice.

## Decision

- **A new capability, `say-request`.** The Host Server declares it. It adds one optional key, `request`, to `say`: a Request id, a UUID. A client sends it only to a server that declared the capability, and the server answers `unsupported` to a `say` with `request` from a client that did not declare it. A `say` with no `request` needs nothing and works as before, so an older phone is not changed.
- **The Request ledger keeps the answer.** The key is the id, the verb `say`, and the conversation and the text. The ledger is the one that Host CLI writes use, so the answer lives as long as theirs: 24 hours (`RequestTable.lifetime`). A second `say` with the same id, conversation and text gets the first answer (`ConversationSaid`) and the Agent does not hear the text again. A second send that starts while the first runs waits on the lock of the id and then finds the answer.
- **The same id with another conversation or text is `invalid`.** The message says that the id belongs to another message, as for `answer`.
- **Only a success is kept.** A failure is not in the ledger, so a second send tries again. A failure can leave the text in doubt (the Adapter can die after it took the text). Keeping the failure would hide a message that never arrived, which is worse for the user than a message that arrives twice after a failure.

## Alternatives

- **Put the Request id in the base protocol with no capability.** Rejected: an older server ignores the key and sends the text each time, and the phone cannot know it.
- **Keep failures too.** Rejected, as above.
