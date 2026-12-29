# The rail has two letters of a Host

Decided on 2026-12-29, at Gleb's request.

> Changes the letters of the Sidebar rail of [ADR-0149](0149-each-place-names-the-host-of-what-it-shows.md).

A cell of the Sidebar rail had the first letter of the Host's name, and a second one only when two Hosts had the same first letter. M2 was "M", which does not look like its name.

## Decision

- **A cell has at most two letters.** A name of one word gives its first two characters: M2. A longer name gives the initials of its first two words: HW for Hetzner Workbench. A space, a hyphen and each other sign end a word, but not an apostrophe: Anna's Mac is AM. The first letter and the initials are capitals.
- **When two Hosts have the same letters, the second letter is their first character that is different.** Hetzner and Hetman are Hz and Hm. A name with no such character keeps its letters: Home and Homes are Ho and Hs. When that gives the letters of another Host, the next free character is taken. A Host whose letters no other one shares always keeps them.

Every Host of the Config still counts, so a show switch changes no letter. The order in the Config changes none either. A Local card has no letters.

## Alternatives

- **A label of each Host in the Config, such as "2" for M2.** Rejected: one more key to set, and two letters are enough.
- **The second letter only when two Hosts need it, as before.** Rejected: a single letter does not name M2.
