---
status: accepted
---

# The Host Server pushes each Window's Browser Tabs in the `snapshot` and `topic` items

Muxify Mobile lists the Tabs of each Window in its Edge Drawer and its Title Sheet. It got them with one `browser_tabs` request for each Window, each time the drawer opened ([ADR 0084](0084-browser-tabs-lists-the-stored-tabs-when-no-app-runs.md), [ADR 0093](0093-a-host-server-request-with-a-request-id-may-be-sent-again.md)). For each request, the Host Server started `tmux list-panes` and loaded the Config. So the Tabs came after the Panes, and a Tab that the Mac opened while the drawer was open did not show.

The Host Server already watches the Tab options of each Window. Its tmux subscription has `@muxify_tabs`, `@muxify_active_tab` and `@muxify_open`, so a change of a Tab makes it compute the `snapshot` and `topic` items again. But it sends an item only when the encoded item changes, and the items had no Tabs. So a change of only the Tabs sent nothing.

## Decision

- **The key.** Each Window of a `snapshot` item (`EnvironmentSnapshot.Window`) and of a `topic` item (`TopicDetail.Window`) has the key `browser_tabs`. Each Tab is `{url, title, active}`: the Tab that `browser_tabs` answers, without its `id`. The queued opens in `@muxify_open` are applied, with the same rule as `browser_tabs`. The Host Server sends all Tabs. The phone applies its own filter.
- **An empty list, not a missing key.** A Window with no Tabs has `"browser_tabs": []`. A missing key means that the Host Server does not push Tabs: the phone then reads them with `browser_tabs`, as before. So the phone can tell "no Tabs" from "an older Host CLI" with no new capability.
- **No capability.** The key is optional, so it follows change rule 1 of [ADR 0086](0086-the-mac-app-and-the-host-server-agree-on-a-protocol-and-capabilities-never-on-a-build.md). Every decoder ignores a key that it does not know. The Host Server sends the key to every client, also to a client of an older Board form. The fixtures are in `12-browser-tabs-in-push`.
- **Where the key is.** The `snapshot` items, the `topic` items, the Host Server's `show` and `environment show` answers, and the CLI's `topic show --json` and `environment show --json` have the key. So a `snapshot` item stays equal to `environment show --json`, and a `topic` item stays equal to `topic show --json`. A CLI command is one process, so it reads Browser History one time for the Tabs that it prints.

## The cost of the titles

The Host Server computes the items again on each tmux change, for example a change of a Window's name or of an Agent's status. A title comes from Browser History, which is in the state database. One read for each Tab on each change is too much. So the Host Server keeps what it read (`TabSummaries`):

- For each Window, the Tabs of its last tmux options. When the options of a Window do not change, the Host Server reads nothing for it.
- For each URL, the title that Browser History had. When the options of a Window change, the Host Server reads Browser History only for the URLs of that Window that have no title yet.
- When no Window has a URL in its Tabs, the Host Server forgets the title of that URL.

The results:

- A title that Browser History records after the first read does not show until the URL leaves every Tab, or until a new Host Server starts. For example, the Mac app writes the URL of a new Tab before the page loads and Browser History gets its title. The Tab shows its address until its Window's Tabs change again. `browser_tabs` gave the same result when the phone read before the page loaded.
- A URL with no title is read again each time its Window's Tabs change. It is not read again for other changes.
- With `browser.history: false`, the Host Server reads nothing and each title is empty, as for `browser_tabs`.

## Considered Options

- **The phone keeps the `browser_tabs` request, sent earlier, for example when the Listing comes.** Rejected: it is still one request for each Window, and a Tab that the Mac opens later does not show.
- **A new subscription for the Tabs of one Window.** Rejected: the phone already holds the `snapshot` and `topic` subscriptions, and the Host Server already computes them on each change of a Tab.
- **The push carries no titles, and the phone reads them.** Rejected: the phone would need a request for each Window again, and the titles would come late.
- **Read Browser History for each Tab on each push.** Rejected: most pushes are for changes that are not Tabs, such as an Agent's status. Each of them would read the state database.
- **A Window with no Tabs leaves the key out.** Rejected: the phone could not tell a Window with no Tabs from an older Host Server, so it would send a `browser_tabs` request for each Window with no Tabs.
- **A capability for the key.** Rejected: ADR 0086 gives a capability to a new request, event kind or enum value. An optional key needs none.

## Consequences

- The phone can show the Tabs of a Window in the same frame as its Panes, and a change of a Tab comes with the next push.
- A change of only the Tabs now sends a `snapshot` item and a `topic` item. A client that does not use the Tabs gets these items too.
- A `browser_tabs` request still answers as before, for older phones.
