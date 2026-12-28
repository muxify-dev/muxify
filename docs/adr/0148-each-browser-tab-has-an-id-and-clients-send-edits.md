# Each Browser Tab has an id, and clients send edits of the list

Decided on 2026-12-27, at Gleb's request.

> Extends [ADR-0003](0003-browser-state-lives-on-the-tmux-window.md) and [ADR-0134](0134-the-window-stores-the-title-of-each-tab-with-its-url.md): the Window also stores an id for each Tab, and a revision. Extends [ADR-0127](0127-the-host-server-pushes-each-windows-browser-tabs-in-the-snapshot-and-topic-items.md): the pushed Tabs have their ids.

Two machines can show the same Window. Each App Window wrote its whole list of Tabs over the Window's options. A Tab that one machine closed came back when the other one wrote its older list, for example after it picked a Tab. On 2026-12-27, 20 closes at the same moment on tmux 3.8a, each one a read and a plain write, left 16 to 17 of the closed Tabs open. The same closes as edits with a check left none.

## Decision

- **Each Tab has an id.** The client that opens a Tab makes its UUID. `@muxify_tab_ids` holds the ids in the order of `@muxify_tabs`. The id stays when the Tab gets another page or moves to another Window.
- **A client sends what it changed.** An edit opens, closes, moves, places, navigates or retitles Tabs, and names them by id. An edit of a Tab that is gone changes nothing, and so does a second copy of an edit. For a navigate and a place, the last one to arrive wins.
- **A page is on a Window one time.** An open of a page that the Window shows already opens no second Tab, and the answer names the Tab that is there. An open with `again` does open it: the Mac's Browser looks for the page itself first, and the user can still put a page in two Tabs. The other edits do not join two Tabs.
- **`WindowTabEditor` writes.** It reads the Tabs and `@muxify_tabs_rev`, applies the edits, and gives tmux one `if-shell -F` command that writes the result and the next revision only while the revision is still the one that it read. Else it reads again. tmux runs no other client's command inside that command. A move writes both Windows in one command.
- **The Host Server takes edits.** The `edit_tabs` command of an `environment` request puts all of its edits on one Window, or none. It needs the capability `edit-tabs`. Its answer has the Tabs and the revision of each Window that it named. The `snapshot` and `topic` items have the id of each Tab and `tabs_revision`, as optional keys.
- **An App Window follows the list.** It shows the list that the server had last with its own unanswered edits on top, so an older read never undoes an edit. A Tab closed elsewhere closes here with its page. A Tab opened elsewhere comes with no Focus and shows no Browser. A page that shows here stays when another client loads another page into the Tab, because the user may be reading it. A Tab whose page is not loaded, or did not load, takes the new address.
- **A page that only the Host can load shows a note.** `localhost`, `*.localhost`, `127.0.0.1`, `0.0.0.0`, `[::1]` and `file:` name another page on each machine. A Tab with such an address is on the list as every Tab is. The App Window of a Host loads nothing for it and says that the page is on the Host, also when a link or a redirect goes there. The Browser commands that need a page fail with the same reason. The Tab takes the new address that any client gives it.
- **Edits wait for the server.** They outlive the link, so an edit made while SSH is down goes through the next link, with the same Request id. They end with the tmux server that they name. A page's address waits 300 ms, so a chain of redirects is one edit.
- **The Window keeps its closed Tabs.** `@muxify_closed_tabs` holds the last 20 Closes as JSON, in at most 8 KB. The oldest go first. One Close is one entry, with each Tab's id, address, title and place, whatever number of Tabs it took. The `reopen` edit brings back a whole entry with the same ids, and needs the capability `reopen-tabs`. So Reopen Closed Tab brings back the newest Close of any client, also after Muxify quits. The Mac that closed a Tab still has its history. Another client loads the page new. An empty Tab is not kept. Close Other Tabs, and Close Tabs… in each Window, make one Close. When a Close has more pages than 8 KB can hold, the App Window says how many cannot come back.
- **A Close and a Reopen are two writes.** The Tabs and the closed Tabs do not always fit in one command. A Close first keeps its entry and then takes the Tabs out. A Reopen first puts the Tabs back and then forgets the entry. A client that stops between the two loses no Tab: Reopen skips an entry whose Tabs are all open.
- **What a Window shows is not on the list.** The active Tab and the shown side go by `set_browser_view`, which leaves the Tabs alone. Another client does not follow it. It is only for a Browser that is made later.
- **The CLI edits the list when no app runs.** `muxify browser open`, `open --tab`, `close` and `tabs` ask the app first. When no app shows the server, `StoredBrowserService` answers them from the Window, through `WindowTabEditor`. `open` also makes its Tab the active one and shows the Browser, for the App Window that comes next. So a page that an Agent opens on a Host with no Mac is on the phone at once, with an id, and can be closed there. The CLI does not write `@muxify_open` any more. The app still opens what another program or an older CLI puts there.
- **An older Host gets the whole list.** A Host with no Host Server, or with one that has no `edit-tabs` or no `reopen-tabs`, gets `set_browser` as before, until protocol 3.
- **An older Muxify can still write its whole list.** It writes neither the ids nor the revision. So each edit also stores a copy of the addresses, `@muxify_tabs_copy`. When the addresses differ from the copy, an older Muxify wrote them: a page that is still there keeps its id, and a new page gets one. The next edit stores them.
- **Tabs with no id get the same one from every client.** The id comes from the Window, the address, and the count of that address before it. So a client can name such a Tab before anything has stored its id.
- **There is a limit.** tmux takes a command of at most 16 KB from a client. An edit whose result does not fit is refused with a reason, and changes nothing. A Window takes no address over 4 KB, with a space, or with a control character.

## Considered Options

- **A list of closed Tabs beside the whole-list write.** Rejected: it stops one of the lost changes. A Tab that another machine opened, moved or navigated would still be lost.
- **A lock option on the Window.** Rejected: a client that ends while it holds the lock stops every other one. The check needs no cleanup.
- **The Host Server keeps the list, and is its only writer.** Rejected: a Mac with no Host Server running, the CLI and an older Muxify also write the Window. tmux is the one place that all of them reach.
- **The id is the position or the address.** Rejected: a close moves every later position, and a page changes its address while another client closes its Tab.

## Consequences

- A Window that no edit has changed keeps its options as they were, so an older Muxify and a new one read the same list.
- An older Muxify still brings back a Tab that it did not see close. This ends when every Mac has the App Windows that send edits.
- The active Tab is stored by its id too, in `@muxify_active_tab_id`, so it stays right when another client closes a Tab before it. The position stays for an older Muxify.
