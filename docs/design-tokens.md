# Design tokens

Every colour, type size, gap and size in the apps comes from the
`MinusEmailDesign` package (`swift/Sources/MinusEmailDesign`). A screen
names a token; it does not write a number. The sources are the reference:
this page says what is there and why.

The aims behind the values:

- One type family. Size, weight and line height carry the hierarchy, never
  decoration.
- Near-monochrome, with one accent. No gradients, and a shadow only
  under what floats over the page.
- Generous room where mail is read and written, a tighter rhythm in lists.
- Motion only to show that something changed, and never longer than 200 ms.
- Light and dark are equals: every colour exists in both.

## Type (`Typography.swift`)

SF Pro throughout. SF Mono appears only in keyboard hints. A style has a
size for touch devices and a smaller one for the Mac, where the phone's
sizes read large; the Mac keeps the same proportion of line to letter.

| Token | Size / line height | On the Mac | Weight | Use |
|---|---|---|---|---|
| `display` | 32 / 38 | 28 | semibold | Empty screens, one large line |
| `title` | 24 / 30 | 21 | semibold | A thread's subject, a sheet's title |
| `headline` | 20 / 26 | 17 | semibold | Section heads |
| `body` | 16 / 24 | 14 | regular | Reading and writing |
| `callout` | 15 / 21 | 13 | regular | The second line of a row |
| `footnote` | 13 / 18 | 12 | regular | Dates, counts |
| `keyboardHint` | 12 / 16 | 11 | medium | Key hints |
| `caption` | 11 / 15 | 10 | medium | Small labels |

## Colour (`Color.swift`)

| Token | Light | Dark | Role |
|---|---|---|---|
| `background` | `#FFFFFF` | `#111214` | The page |
| `surface` | `#F7F7F5` | `#191B1E` | Sidebars, the list |
| `surfaceElevated` | `#FFFFFF` | `#202327` | Sheets |
| `textPrimary` | `#16181D` | `#F2F3F5` | Mail |
| `textSecondary` | `#5B606B` | `#A6ABB4` | Dates, people |
| `textTertiary` | `#686E79` | `#8A909B` | Hints |
| `separator` | `#E6E7E9` | `#2A2D31` | Hairlines |
| `accent` | `#2F5BEA` | `#6D8BFF` | The main action, focus |
| `accentPressed` | `#2447C4` | `#8AA2FF` | The accent while held |
| `focusRing` | `#2F5BEA` | `#9DB3FF` | Keyboard focus |
| `selection` | `#E8EEFF` | `#1F2A4D` | A selected row |
| `danger` | `#C4382B` | `#FF6B5E` | Deleting |
| `onAccent` | `#FFFFFF` | `#111214` | Words and symbols on the accent |
| `success` | `#1E7F4F` | `#4CC38A` | Something went through |
| `warning` | `#9A5B00` | `#F0B34A` | Something needs the reader |
| `scrim` | black, 32% | black, 50% | What dims the screen behind a sheet |

The accent is for a screen's main action. Close, back and menu buttons are
drawn in the text colour.

## Spacing, corners and layout (`Spacing.swift`)

- `MinusEmailSpacing`: a scale from 0 to 64 (`none`, `hairline` 2, `xxs` 4,
  `xs` 6, `sm` 8, `md` 12, `lg` 16, `xl` 20, `xxl` 24, `xxxl` 32 and
  `colossal` 64).
- `MinusEmailRadius`: `small` 4, `medium` 6, `large` 10, `xlarge` 14 for
  cards and sheets, `xxlarge` 24 for a box that floats over mail, and
  `pill`.
- `MinusEmailFocus`: a 2-point ring with 2 points of room.
- `MinusEmailLayout`: the reading column is at most 680 wide; a list row is
  at least 44 high.

## Sizes (`Sizes.swift`)

- `MinusEmailIconSize`: `tiny`, `small`, `medium` and `large`, each with a
  touch and a Mac value. `tiny` is for a mark beside words, such as a
  disclosure arrow. A symbol in a bar is `medium` and of regular weight.
- `MinusEmailAvatarSize`: 22, 30 and 36.
- `MinusEmailControlSize`: 28 for a button in a row, 36 for a button in a
  bar, 44 for anything a finger must hit.
- `MinusEmailSheetWidth`: 420, 520 and 640, for a question, a form and a
  message. `MinusEmailSheetHeight`: 200, 520 and 640. Both are for the Mac;
  elsewhere the system sizes a sheet.
- `MinusEmailLine`: 0.5 between rows, 1 around a field, 2 for the focus
  ring.
- `MinusEmailOpacity`: `disabled`, `pressed`, `tint`, `fill` for an event's
  block, and `veil` and `thinVeil` for a page seen through a bar. A main button is
  never faded because something is still to be filled in: it stays full and
  says what is missing when pressed. It fades only while it is busy.
- `MinusEmailBar`: the room around a bar, the size of its round buttons
  and the height of a row of actions. A sheet's bar and its fields share
  one distance from the sides.
- `MinusEmailMark`: what is drawn, not typed: the unread dot, the dots
  under a day, the circle round a day's number, an account's coloured
  edge.
- `MinusEmailShadow`: `raised`, `floating`, `menu` and `onPhoto`. Nothing
  that sits on the page has a shadow.
- `MinusEmailMaxWidth`, `MinusEmailSwitchWidth` and `MinusEmailRowHeight`:
  how wide a chip, a menu or a switch may grow, and how high a pressed row
  is at least.

A few numbers stay beside the code they belong to, each as a named
constant with its reason: the height of an hour in the calendar, the
widths of the Mac's window and panels, and the distances a swipe must
travel.

## Motion (`Motion.swift`)

`quick` is 120 ms, `standard` 180 ms, and `maximum` 200 ms.

## What the tests hold to

`swift test` in `swift/` (macOS only, since the package imports SwiftUI)
checks that the spacing and type scales rise in order, that a line is never
shorter than its letters, that text and accent meet WCAG AA contrast in
both palettes, and that no duration passes 200 ms.
