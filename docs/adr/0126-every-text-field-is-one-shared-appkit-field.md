---
status: accepted
---

# Every text field is one shared AppKit field

[ADR 0083](0083-appkit-owns-the-app-its-windows-and-its-long-lists.md) lets SwiftUI draw the content of a window, and names one exception: a long list that scrolls, animates every frame or drags. A text field is now a second exception, because a SwiftUI text field can show at the wrong height.

## The bug

SwiftUI keeps a cache of font line heights, `NSFont.Storage.cache`. Its key is the address of the `NSFont`, and the cache does not keep the font alive. A single-line `TextField` reads its height from this cache. When a view with a large font closes, SwiftUI frees that font. A new font for another field can then get the same address, and the field reads the line height of the old font.

An example: the Command Palette at Interface font size 18 closes, and its 36 pt font is freed. The Find bar opens, and its 11 pt font gets the same address. The Find field reads line height 43, adds its border and is 51 points high, not 21. The Command Palette has the same bug in the other direction: 13, 19 or 23 points high, not 28.

The evidence:

- With every cached font kept alive, 0 of 100 runs showed a bad field. Without, about 1 run in 20 did.
- A standalone program that frees a large font before it shows a small field gives the bad height each time. `.frame`, `.fixedSize` and `.lineLimit` do not correct it. `axis: .vertical` wraps the text.
- Muxify cannot keep the fonts alive itself: SwiftUI makes a new `NSFont` from each `Font(nsFont)`.

The e2e check `interface_font_size` sees the bug as a flaky failure under load. A user sees a field that is too high.

## Decision

- Every single-line text field of the app is one shared view: an AppKit `NSTextField` (or `NSSecureTextField`) in an `NSViewRepresentable`. No view uses SwiftUI's `TextField` or `SecureField`.
- The shared view takes the text as a binding, the prompt, the font, the bezel style, secure mode, the accessibility identifier and the named accessibility actions. It reports submit, Escape, key presses and focus changes through callbacks.
- Focus goes through a binding, so each caller keeps the focus model it has with `@FocusState` today.
- The font comes from the Interface font size ([ADR 0068](0068-one-interface-font-size-scales-muxifys-own-text.md)). AppKit measures the field's height from the `NSFont` it holds, so no cache can give it the height of another font.
- Each field keeps its accessibility identifier, because the e2e checks find fields by it.
- The rest of each view stays SwiftUI. ADR 0083's rule for new views changes in one point: a new text field uses the shared view.

## Considered Options

- **Keep SwiftUI's fields and correct the height.** Rejected: `.frame`, `.fixedSize` and `.lineLimit` do not correct it, and a fixed frame does not follow the Interface font size.
- **Keep every font alive so that no address is used again.** Rejected: the fonts are SwiftUI's, not Muxify's. Muxify can keep only its own fonts alive, and SwiftUI makes new ones from them.
- **Port only the two fields the e2e check sees, the Find field and the Command Palette search.** Rejected: every SwiftUI field reads the same cache, so each field can show the bug when a font of another size closes. Two kinds of field would also need two sets of focus and key rules.
- **Wait for Apple to correct the cache.** Rejected: the deployment target stays macOS 14, so a correction in a newer macOS does not help our users.

## Consequences

- The ten fields in the Command Palette, the Git View, the Browser's address bar, the Approval card, the Find bar and the Settings window move to the shared view. `SearchableSelect.swift` goes, because no view uses it.
- Focus, submit, Escape, key presses and the named accessibility actions are written once, in the shared view, not in each caller.
- A Swift test in a hosted window proves that a bordered field keeps its AppKit height after a field with a larger font closed.
