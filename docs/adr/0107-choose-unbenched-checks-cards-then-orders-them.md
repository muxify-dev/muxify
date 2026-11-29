# Choose Unbenched… checks cards, then orders them

> Supersedes in part:
>
> - [ADR-0054 Choose In Play and Replace from Bench replace Snooze and Zen](0054-choose-in-play-and-replace-from-bench-replace-snooze-and-zen.md): "The second step is one choose-a-row for each place". The second step is one choose-a-row for each position above the Bench line.
> - [ADR-0064 In Play places stay open, and the Guests show in their own section](0064-in-play-places-stay-open-and-guests-show-in-their-own-section.md): "**Choose In Play** lists the Guest Topics too." There are no Guests and no places, and Choose Unbenched… replaces Choose In Play.

[ADR-0106](0106-one-movable-bench-line-replaces-in-play-the-guests-and-the-open-places.md) replaces the In Play places with one movable Bench line. Choose In Play… was a Check step ([ADR-0035](0035-a-check-step-checks-topics-for-snooze-and-unsnooze.md)), then one choose-a-row step for each place, with the rows in list order, so ↩ on each place kept the order and ⌫ went back one place. Without places, its second step has nothing to fill. The user wants the same two steps over the cards above and below the Bench line.

We replace Choose In Play… with **Choose Unbenched…**. It is an Action in the palette's view ([ADR-0014](0014-every-action-runs-in-the-palettes-view.md)): a Check step, then one choose-a-row step for each position.

- **Step 1, check.** The step lists every open card that is not Pinned, in Board order, which is the order of the Sidebar. The cards above the Bench line come first and start checked. The cards below it follow and start unchecked. Topics and Board Sessions are both cards. Pinned cards are not listed, because the Bench line never goes above them. The step has no Tag rows: a query such as `#work` narrows the rows, as in ADR-0054. The user checks and unchecks as many cards as they want, and ↩ goes on at any time.
- **Step 2, order.** The steps are "Position 1", "Position 2" and so on. Each step lists the checked cards that have no position yet, in list order, so ↩ on each step keeps the list order. When one card is left, it takes the last position and the Command ends. ⌫ in the empty field goes back one position, and from Position 1 back to the checks. ⌘↩ gives the other cards their list order and ends the Command.
- **The result.** The checked cards are the cards above the Bench line, in the order of step 2. The unchecked cards that were above the line go first below it, in their order, as Bench does to one card. A Board Session among them leaves the Board, because the Bench holds only Topics (ADR-0106). The other cards below the line keep their order. ↩ with no card checked goes on with the highlighted card (ADR-0035), so the result always has at least one card. To hide the rest, the user raises the Bench line.
- **The names.** The Command is "Choose Unbenched…". The ellipsis tells that steps follow. The palette finds it when the user types "choose", as it found Choose In Play…. The keybinding action `choose_in_play` becomes `choose_unbenched`, with the same default, ⌥⇧⌘S. A Config that binds `choose_in_play` shows a Config problem that names `choose_unbenched`.
- **Where it runs.** The Mac palette, and `muxify topic choose-unbenched <card>…`, which takes the cards in order. `muxify topic choose-in-play` fails with an error that names the new verb. The Host Server request is `choose_unbenched`. For a client without `bench-line`, the Host runs `choose_in_play` as Choose Unbenched… with the checked cards in list order (ADR-0106). Muxify Mobile has no Choose In Play, so it gets no Choose Unbenched….

## Considered Options

- **List only the Bench, and replace the Command that sets the cards that show.** Rejected: the user wants to choose from the cards above and below the line in one Command, as Choose In Play… did.
- **List only the Bench, and keep a second Command for the cards above the line.** Rejected: two Commands for one choice.
- **Choose Shown Cards…, a Check step only: the checked cards go above the line in their current order.** Rejected: the user wants to put the cards in order, as Choose In Play… did. "Shown" is also not a Board term.
- **Choose Above the Bench Line….** Rejected: the name is long in the palette.
- **"Unbenched picker".** Rejected: "picker" is on the _Avoid_ list of Pick list. The Commands that choose say "Choose".
