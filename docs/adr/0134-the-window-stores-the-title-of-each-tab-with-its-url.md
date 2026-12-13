# The Window stores the title of each Tab with its URL

Decided on 2026-12-08, at Gleb's request.

> Changes in part [ADR-0084](0084-browser-tabs-lists-the-stored-tabs-when-no-app-runs.md): a stored Tab's title comes first from tmux, and Browser History is the fallback.

Muxify Mobile showed the URL of most Mac Tabs, not their title. tmux kept only the URLs of a Window's Tabs ([0003](0003-browser-state-lives-on-the-tmux-window.md)). `browser tabs` and the Host Server's `browser_tabs` took a title only from Browser History. Browser History never records a page that an agent loads, a reload or a restored page, and it is empty when `browser.history` is off. On Gleb's Mac on 2026-12-08, 22 of 25 open Tabs had no title: agent PRs and Lavish pages.

## Decision

- **A Window option holds the titles.** `@muxify_tab_titles` is a JSON array of strings, one for each URL of `@muxify_tabs`, in the same order. A Tab with no title has `""`. When no Tab has a title, the app removes the option.
- **A title change writes tmux.** The Browser writes the option when a Tab's title changes, through the same coalesced write as a URL change. A restored Tab shows its stored title until its page loads.
- **A title is at most 200 characters.** The app cuts a longer title before it writes it, so a page cannot make the option big.
- **A bad value is no titles.** A reader drops the option when it is not a JSON array of strings, or when its count is not the count of the URLs. Then each Tab has no stored title.
- **The stored title comes first.** `browser tabs` with no app and `TabSummaries`, which the Host Server's push and `browser_tabs` use, give the stored title. With none, they give the Browser History title, as before. With neither, the title is empty.

## Considered Options

- **Browser History keeps the title of an agent load too.** Rejected: it fixes only the Mac with Browser History on, and History would then hold pages that the user never visited. A remote Host's Host CLI cannot read the Mac's database.
- **No desktop change: the phone shows the address.** Rejected: only a page opened on the phone would have a title.
- **A second space-joined option.** Rejected: a title can hold spaces and any other character. JSON keeps one parser.

## Consequences

- Every Tab has a title on every Host, also with `browser.history: false`. No protocol change: the push and `browser_tabs` already have a `title` key.
- An old Host CLI does not read the option, and falls back to Browser History. An old app writes no option, and a new Host CLI falls back to Browser History. Neither side needs the other to change first.
