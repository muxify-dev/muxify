---
status: accepted
---

# The e2e suite proves seams, journeys and mechanisms, from a catalogue

The e2e suite grew with each feature. A feature with a gesture, a drawing or a wire to tmux added its own check, and nothing counted how many checks already proved the same thing: a double-click on the header had 12 checks, one for each part, and most of them restarted the app twice. A cleanup took the suite from 680 to 481 checks, and 103 came back in 18 days. A reason on each check and a total budget slowed the growth, but they did not say which checks must exist.

We decide that Swift tests prove that the code is correct, and e2e checks prove only that the parts are connected. An e2e check assumes that the logic is right and asserts one visible result for each way through. `scripts/verify/catalogue.json` lists what only the running app can show: each **seam** (where the app meets a program or a file outside its own code), each **journey** (one user path across many seams, for each main area), each **mechanism** (one way of input, layout or focus, with one check that loops over its targets in a table) and each speed limit. Each entry has the most checks it may have, and the limits add up to 54. Each check names its entry with `@e2e('<kind>:<name>')`, and `make test` fails a check with no entry, or an entry with more checks than its limit.

A new behaviour gets a Swift test when a Swift test can see it. Otherwise it extends the check of its entry. A new kind of seam, journey or mechanism is a new entry with its limit, in the same change, so the reviewer sees what the suite proves, not only how many checks it has.

What a view contains, such as a note line, a tag chip or the order of rows, is not a seam. A Swift view test lays out the view and asserts it.

## Considered Options

- **A reason for each check and a total budget only.** Rejected: it slows the growth, but one area can still add many checks of one seam, and the total says nothing about what is missing.
- **No e2e checks; Swift tests and the App Harness only.** Rejected: a real gesture, a real tmux client, a real Ghostty surface and a real WKWebView are seen only in the running app.
- **A separate map from check to entry.** Rejected: a renamed check breaks the map far from the code. The entry is a mark on the check.
- **Delete the checks over a limit first, and write the merged checks later.** Rejected: an entry then has no check for a time, and the deleted checks are the specification of the merged check's table. The merged check comes first.

## Consequences

- The checks from before the catalogue that name no entry, and the entries with more checks than their limit, are listed in `scripts/verify/budget.json`. Each list only gets shorter.
- A merged, table-driven check passes the verify gate before the checks it replaces are deleted, in the same commit.
- `docs/testing.md` ("Which e2e checks exist") gives the rule to a developer, and `AGENTS.md` to an agent.
