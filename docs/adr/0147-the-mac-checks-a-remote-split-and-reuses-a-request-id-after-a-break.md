# The Mac checks a remote split and reuses a Request id after a break

Gleb confirmed D4 and N4 on 2026-12-26.

## A split can run before the link breaks

A remote split used to go through the Host Server. If the reply was lost, the Mac could not tell whether tmux had made the Pane.

With native Panes the Mac sends the split through their control Client. The Client numbers the splits and records the last number and Pane on the Session. Each Client uses its own option names across reconnects. A guard in the same tmux command line refuses a second copy.

After a break, the Mac reads the number before it sends anything else for that split. If tmux ran split 7, the Mac accepts 7. If the last number is 6, it sends 7 again. On a server restart, or with tmux older than 3.2, the Mac reports an unconfirmed split and drops it. The normal Terminal keeps its old path.

## A Host Write can lose its reply too

The Mac declares `request` (ADR 0093) and `say-request` (ADR 0145). On a Host that supports them, the Mac sends an Environment change or a Chat turn with a Request id. An Approval uses its own Request id under `approvals`.

Each Host orders Board writes. A Chat turn waits for earlier turns in its conversation. When a channel ends, the Outbox waits up to 30 seconds for a replacement on that link. It checks the capabilities again and sends the same request once more with the same id. The Host ledger decides whether to return an answer, apply the change or report doubt.

A new id would make the copy a new change. A blind retry could also duplicate a Git operation. Commands without a Request id keep their single attempt. A link that the App Window retires cannot send pending writes to another Host.
