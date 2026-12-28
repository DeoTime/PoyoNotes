# OwlLuna design notes

The look is Clothbound: the library is a shelf of cloth-bound notebooks, and the editor a quiet, warm desk round the page. Print is a second cover style, taken from riso printing. Of the other directions we tried, only Drafting Table's tabular numerals stayed.

## Principles

- The canvas stays quiet. Paper and ink only, and nothing moves while you write.
- Controls are bound like the notebooks: plates ruled onto bars, boards standing on the desk, wells pressed into it, and cloth for the action that finishes a task. No Liquid Glass and no blur of our own.
- We draw our own menus, alerts, lists, switches, progress and empty states. Only the library sidebar (a `List`, for its selection and drag and drop), the calendar a homework's due day is chosen on and the share sheet are system.
- Cut square. Controls use the corner scale below, never capsules.
- Each control lives in one place. The exceptions: the tool tray's shortcuts are also in the Add and More menus, and a text box's Bold, Italic and Underline are on its Text Style card and in the arrange bar where it has room. While a text box is typed in, the type strip on the keyboard repeats the card's most used controls (typeface, size, Bold, Italic, Underline, list, text colour), because the bar over the page goes unnoticed then. A folder's menu opens from its row in the sidebar and from its slipcase, and a folder inside another can be made from that menu, from New and from New Folder, because the menu alone went unfound.
- Colour never carries meaning alone. Favourites get a starred flag and a spoken label, selection gets stitching and a check mark, and a wash that marks something has an edge too.
- Printed matter keeps its colours at night: covers, labels, tags, stickers, index cards.

## Colour tokens

Tokens live in `OwlLuna/Assets.xcassets` with light, dark and Increase Contrast variants. Use the asset symbols (`Color.paper`, `UIColor.ink`).

| Token | Light | Dark | Use |
|---|---|---|---|
| Paper | `#F1EDE4` | `#181613` | Library and Settings ground |
| Desk | `#E7E2D7` | `#121110` | Round the page in the editor |
| Surface | `#F8F6F1` | `#211F1B` | Sidebar, sheets, menus, Settings cards |
| Ink | `#1B2230` | `#ECE6DA` | Text |
| TextSecondary | `#404656` | `#BDB6A9` | Secondary text, placeholders, `.metaStyle()`. Holds 7:1 |
| InkSecondary | `#5A6070` | `#A8A194` | Thumb and knob edges with Increase Contrast |
| AccentColor | `#2747B8` | `#8FA8FF` | Cobalt ink: tint, links, focus, the tool in hand |
| SidebarTint | `#2747B8` | `#4466DD` | Sidebar icons on Surface (3:1) |
| Tomato | `#C9452F` | `#FF7B61` | Favourite flag, recording, destructive icons |
| OnTomato | `#FFFFFF` | `#181613` | Text on Tomato. White fails on dark tomato (2.5:1) |
| Mustard | `#E8B023` | `#F0BE45` | Highlights, stitched selection, chosen tags |
| OnMustard | `#1B2230` | `#1B2230` | Text on Mustard |
| LabelCream | `#F7F1E3` | `#E9E1CE` | Cover labels and tags, light at night too |
| LabelInk, LabelInkSecondary | `#1B2230`, `#5A6070` | `#1B2230`, `#505665` | Text on labels |
| Hairline | Ink at 15% | Ink at 15% | Rules and edges. 32% with Increase Contrast |
| Board | `#FAF7F0` | `#2A2722` | Raised panels, tab thumbs. Lighter than a dark sheet, so it lifts at night |
| Well | `#5A4526` at 9% | Black at 38% | Fields and tracks. 14% and 55% with Increase Contrast |
| PrimaryCloth, OnPrimaryCloth | `#2747B8`, `#F1EDE4` | `#3A5BB8`, `#ECE6DA` | The finishing button. Deeper than the tint at night |
| DestructiveCloth, OnDestructiveCloth | `#C9452F`, `#FFFFFF` | `#A83E2B`, `#ECE6DA` | Stop recording, confirm a deletion |

`DesignTokenTests.testEveryTextPairReachesAA` checks every text pair in all four appearances. The lowest:

| Pair | Light | Light + IC | Dark | Dark + IC |
|---|---|---|---|---|
| InkSecondary on Desk | 4.86 | 6.62 | 7.36 | 10.97 |
| OnTomato on Tomato | 4.80 | 6.52 | 7.10 | 9.06 |
| LabelInkSecondary on LabelCream | 5.58 | 8.29 | 5.64 | 8.27 |
| Accent on Desk | 6.07 | 7.72 | 8.27 | 10.59 |
| TextSecondary on Desk | 7.30 | 9.19 | 9.37 | 12.40 |

Cloth colours (`ClothColor`): Oxblood `#6E2A2A`, Tomato `#C9452F`, Mustard `#D6A02A`, Moss `#3D5A40`, Jade `#2F7D6B`, Cobalt `#2F4DA0`, Navy `#1E2A45`, Plum `#5A2F52`, Slate `#56606B`, Rose `#C98A86`, Oat `#CDBF9F`. They are cover and spine content, never text grounds, so they live in code. Ribbon text uses `onCloth`.

Riso inks (`RisoInk`): pink `#FF48B0`, yellow `#FFE800`, teal `#00838A`, blue `#0078BF`, black `#1C1C21`, on paper stock `#F7F4EC`. Only on Print covers and the Print icon, never on controls.

## Type

- Fraunces (SIL OFL): library headings, empty states, cover labels, and text boxes set in it. Use `.displayFont(_:relativeTo:)` for headings and `.displayTextFont(_:relativeTo:)` for running text: `Font.custom` on `Fraunces-SemiBold` and `Fraunces-Regular`, so they scale with Dynamic Type, one weight heavier with Bold Text. Cover labels (`OwlLunaFonts.coverLabel`) are SOFT 50, WONK 1; typed text (`OwlLunaFonts.text`) is SOFT 0, WONK 0. Only the upright is bundled, so italic is a slant.
- Bricolage Grotesque (SIL OFL): Print cover titles only, condensed ExtraBold (wdth 75, wght 800) through the axes (`OwlLunaFonts.printTitle`), since there's no named condensed instance.
- STIX Two Math (SIL OFL, part of iOS and macOS, not bundled): formulas in text boxes, sized to the x-height of the box's typeface.
- SF Pro: all other UI. Metadata uses `.metaStyle()`: small caps, tracking, tabular digits.

The fonts are bundled unmodified from google/fonts in `OwlLuna/Resources/Fonts`, beside their `OFL-*.txt`, and Settings › Acknowledgements shows each. `OwlLunaFonts.register()` registers them at launch with `CTFontManagerRegisterFontURLs`, because Xcode writes the Info.plist from build settings. No licence declares a Reserved Font Name, and we neither instance nor rename the fonts. Widgets don't bundle them and use the system serif.

## Spacing, shape, motion

- Spacing: a 4 pt grid, `Space.x1` (4) to `Space.x12` (48).
- Corners (`Radius`, and the shapes `RoundedRectangle.plate`, `.thumb`, `.track`, `.bar`): `plate` 4 for buttons, chips, fields, cards, menus and notices; `thumb` 3 for what slides inside something; `track` 6 for the well it slides in; `bar` 8 for boards floating over a page; `sheet` 12, which every `.sheet` gets through `.presentationCornerRadius(Radius.sheet)`. No other radii for controls.
- Covers: 3:4. Spine corners 1.3% of the width and fore-edge corners 3.5% in the renderer; `Radius.coverSpine` and `Radius.coverEdge` in SwiftUI.
- Motion: `Motion.standard` (0.18 s ease-out), `Motion.quick` (0.15 s), and a spring for the favourite flag and the ink dish (`Motion.ribbon`). Opening a notebook zooms out of what was touched: a cover, the open spread, a search result. With Reduce Motion, `Motion.adaptive` makes all of it a short cross-fade.

## Materials

In `Design/Surfaces.swift`. Boards never sit inside scrolling grids or lists, where their shadows would be drawn live.

- Plate (`.plate(in:fill:)`): flat, ruled in ink at 35% (70% with Increase Contrast), no shadow. Bars, menus, notices and ledgers are cut from it.
- Board (`.board(in:)`): Board fill, a Hairline edge, a lit top edge and an umber shadow (`Elevation.shade`, black at night). For what stands clear of the ground: floating bars, tab thumbs, buttons outside bars. Pressed, it sinks into a well; disabled, it is an edgeless slab at half strength.
- Well (`.well(in:focused:)`): an inner shadow and a lit lower lip, for fields and tracks. A 1.5 pt accent ring while focused.
- Cloth: PrimaryCloth or DestructiveCloth with the covers' weave (`ClothWeave`) and a bevel. Increase Contrast drops the weave, the bevel and the board's lit edge.

## Controls

- Buttons: `.owlLuna` is Ink on a board, or on a plate in a bar (`inBar: true`). `.owlLuna(.primary)` is cobalt cloth, for the one action that finishes a task: Done, Create, Save, Share. `.owlLuna(.destructive)` is tomato cloth, for stopping a recording and confirming a deletion. Anything else that deletes is a tomato icon or an Ink word, and asks first or can be undone.
- Bar icons: `.barIcon` is a 44 pt Ink icon that presses into a small well. `BarGroup` rules a run of them onto one plate. `.plateIcon` is one icon on its own plate, and `.plateIcon(lifted: true)` stands it on a board over a page.
- Bars: `.boardBackground()` drops the system glass from a toolbar item, and `.barGround(_:)` keeps a bar its ground colour under scrolling content. Bar controls stop growing at the largest standard text size and show the Large Content Viewer. A field or tabs that don't fit take a row under the bar, never the overflow menu.
- Fields: `OwlLunaSearchField` in bars (Escape clears it, then leaves it); `.owlLunaField(focused:)`, a well, in sheets.
- Tabs: `OwlLunaSegmentedPicker`, equal segments on a track with a board thumb that slides. The chosen label is Ink semibold, the rest TextSecondary.
- Switches: `.toggleStyle(.owlLuna)`, the Slab. A 54 by 30 pt track and a square knob; on, the track is woven PrimaryCloth. VoiceOver and tests see an ordinary switch.
- Selection: `StitchedSelection`, a mustard dashed outline with a check, on covers and thumbnails. On the page, mustard dashes over an ink line, so it shows on any paper.
- Tags: `TagChip`, a LabelCream paper label with a punched hole (`TagHole`), Mustard with a check when chosen, a dashed edge when only some notebooks carry it.

## Named components

Each was picked from a set of mocks and replaces the system piece.

- Bookplate bar: the library bar, and the model for the rest. Ink-ruled plates with worded actions (Sort, Select) and one cloth button for the main action (New: tap to create, and a chevron cut off its end, or its foot in a vertical bar, that opens the menu; holding does too).
- Card menus (`Design/Menus.swift`, presented by `Design/PanelPresenter.swift`): every menu and popover. A Surface plate under a woven cloth band that names it, rows ruled like an index card. Use `OwlLunaMenu`, `OwlLunaPicker(_:selection:)`, `MenuBreak()`, `.menuChosen(_:)` and `.panel(_:isPresented:)` (`adapts: true` becomes a sheet when narrow). Long-press menus use `.heldMenu(_:when:draggable:)`, with `draggable: true` where the view can also be dragged.
- Stamp alerts (`.notice` in `Design/Notices.swift`): every alert and confirmation. A plate with a cloth edge down its leading side (tomato when something is destroyed), a flat Cancel and one cloth button. Write Cancel first and the main button last. A cancel-role button is its only way out.
- Ledger lists (`Ledger`, `.ledgerSwipe` in `Design/Ledger.swift`): lists in sheets. One ink-ruled plate per run of rows under a well band; a swipe uncovers cloth blocks.
- Thread progress (`ThreadProgressStyle`): every `ProgressView` wears `.thread`, set at the app root. A thin well with a cobalt thread.
- Bookplate empty states (`EmptyPlate`): an empty sheet or list. A plate with the symbol in a small square, a Fraunces title, one line. The library's own empty states are drawings (`ShelfIllustration`, `FlagIllustration`).
- Mixing strips (`InkMixer` in `Editor/PenOptions.swift`): a pen's custom colour, as a hue strip and a shade strip with square knobs beside a blot of the ink.
- Cloth sidebar row (`RowCloth`, `scoped(_:chosen:)` in `Library/LibrarySidebar.swift`): the chosen shelf on a woven PrimaryCloth plate. `CellFocusRing` removes UIKit's focus ring there.
- Bar-plate sync notice (`SyncNoticeButton` in `Library/SyncNotice.swift`): failures and conflicted copies, as a worded "iCloud" plate in the library bar with a count square (tomato for trouble) that opens a Card.
- Bar-thread sync progress (`SyncThread`, `UploadMark`, `SyncTicks`, same file): a 3 pt cobalt thread along the foot of the library bar once a pass has run 0.3 s, "Not uploaded yet" in words under a cover, and square ticks in Settings. A backup or a restore of several notebooks counts on the same ticks.
- Catalogue list (`NotebookCatalogueRow`, `ShelfListSort` in `Library/ShelfList.swift`): the library's List layout. Rows on the paper, a 44 pt cover, a Fraunces title, folder and tag labels, sort tabs over the rows.
- Slipcases (`Library/Slipcase.swift`): the folders inside the open one, standing on ledges of their own ahead of its notebooks. A cloth case the size of a cover and open at the top, with the heads of up to three of its notebooks and a cream label of its name and count. List and the large-text ledger show a small one in a row with a chevron. What it would take gives it a cobalt outline.
- Course page (`CourseSection` in `Library/Homework.swift`): a course is a folder at the top level and a unit is a folder inside one, and nothing else marks them. Under the folder's name come its homework (`HomeworkRow` on a `ShelfListBoard`: a `SelectionBox` that ticks it off, the day in words, a book that opens its page), its wrong questions, then its units' cases and its notebooks. With no homework there is only an Add Homework plate.
- Homework card (`HomeworkCard`): on the desk under the other cards while something is overdue or due within a week. It opens `HomeworkList`, a ledger with a band for each run of days.
- Folder drop marks (`FolderLandingMark` in `Library/FolderDrag.swift`): where a folder held over the sidebar would go. A cobalt outline round the row it would go inside (cream on the chosen row's cloth), or the mustard dashed rule of pages and tabs at the edge it would go beside.
- Large-text ledger (`NotebookLedgerRow`, `ShelfView.ledger(_:)`): Shelf at accessibility text sizes. A board per run, covers growing with the text up to 64 pt.
- Page selection (`PageSelectionTopBar`, `PageSelectionFootBar` in `Editor/PageSelectionBar.swift`): selecting pages in the navigator borrows the library's bars. The count is the title, and the worded plates at the foot drop to symbols where they don't fit. Ticked tiles are stitched and ticked rows have a `SelectionBox`. Several dragged together are a stack of up to three sheets under a cloth count square (`PageStackPreview`).
- Proof-strip export options (`ExportChoices`, `ProofStrip`, `PlatePair` in `Services/ExportChoices.swift`): page thumbnails with mustard ends dragged to choose the range, a pair of plates per either-or choice, a Slab for searchable handwriting, and a cloth "Export 9 Pages".
- Settings parts (`Settings/SettingsParts.swift`): no `Form`. Each `SettingsSection` is a Fraunces heading over one ruled Surface plate with a note beneath. Choices (`SettingsChoiceRow`) show their value on a small square well.
- Verdicts (`VerdictRow` in `Solve/SolveSheet.swift`): what this device's own check, or OpenAI's where this device can't check, made of an answer, its units or a line of working. OpenAI's say that they are. A symbol, a few words and the reason. Tomato only for what is proved wrong; what couldn't be checked is TextSecondary and says so.

## Covers

`CoverRenderer` draws each cover once per request, off the main thread, into an 80 MB LRU and `Caches/Covers` on disk. A render or disk read fades in (0.15 s); a memory hit appears at once. Nothing is blended or shadowed live in a scrolling grid. The favourite flag (`FavoriteFlag`, tucked behind the cover and out past its fore-edge) and selection are SwiftUI views, so they can animate. Ribbons mark places in a notebook, never favourites.

From 100 pt wide, a cover is a closed notebook: cream leaves past the board, a 1 px bevel, and a shadow baked into a 9-slice plate (`CoverShadowPlate`).

- Cloth: weave, rounded spine, hinge groove and a cream label with a double hairline, a Fraunces title and a small-caps meta line (shelf name or start month). Never the page count, which sits under the cover so a new page doesn't re-render it.
- Print: two riso inks overprinted on paper stock, saddle-stitched. Patterns come from `CoverRNG(id:seed:)`, misregistered by up to 0.3 pt. The uppercase Bricolage title sits on a paper-stock knockout, so the pattern never touches its contrast.
- First page: the page thumbnail behind a narrow cloth spine. Imported PDFs default to it.

At night the cover boards dim about 10% and labels stay light; paper and ink never invert. Increase Contrast drops the weave and shaded spine, adds a 1 pt Hairline outline, and gives Print two solid blocks.

## Library and editor

- Continue writing (`OpenBookSpread`) leads the library: the last notebook lying open. Below it, `ShelfMetrics.fit` picks columns for about 176 pt a cover (136 to 232), so there's never a gutter, and each row stands on a `ShelfLedge`.
- Search matches are bold on a highlighter band: mustard at night, ochre `#806113` under LabelCream by day, because Apple's audit reads a pale band as faint text.
- The tool tray (`ToolTray`) is one 48 pt board at the foot of the editor, over the desk, so it takes nothing from the page. Pens are labels with the ink as a blot: paper by day, wells at night with a lighter rim round the blot. The pen roll (`PenRoll`) and the ink dish (`InkDish`) draw ink the same way.
- Floating bars (arrange, link back, presenter, replay) are boards with `Radius.bar` corners and a compact cloth Done. They grow with the text.
- More is a few named rows (Page, View, Select, Study, Present), each opening a short card beside it. A card that would hold one row isn't made: the row stays in More. Export has its own button in the bar, and is a row of More in a narrow pane.
- A PDF's contents (`NotebookContents`) are set like a printed contents page: dots run from each title to its page number, chapters fold, and the entry the page falls under has an accent edge.
- Washes always have an edge: selected text (accent), find matches and the transcript's current line (mustard). The current find match also gets an Ink outline.
- Stickers (`Sticker`) are pastel paper with a deeper edge and a shadow of layered tints, not blurs, so they stay vector in a PDF. Study tape (`TapeArt`) is opaque washi; lifted, it leaves a dashed outline.
- A voice note (`VoiceNoteArt`) is a paper label with an Ink edge, the same by day and night like a sticker: a cobalt square to play it, its name in the cover serif, a wave of Ink strokes that fills as it plays and the time in monospaced digits. While it records the square is tomato with a stop mark and the wave grows from the left.
- A graph (`GraphArt`) lies on its own paper under the ink: white, or charcoal on dark paper, with a 1-2-5 grid, text colours for the curves and a line pattern for each, so they differ without colour too. Its type stays the size it is when the graph is made larger. Points measured from a curve take an ≈ unless they are exact, and are never called checked.
- Flashcards are cream index cards (`CardPaper`). In study, Show Answer and Good are cloth; Again and Easy are boards. A card made from study tape answers in place: its tape peels off the clipping (`TapeLiftClipping`). A sitting ends with a tally slip (`TallySlip`): a plate with a cloth edge, the counts, and this week's study days as squares, ticked where cards were studied. It never counts a run of days.
- A wrong question is a flashcard with the question cut from its page on the front, so it keeps the cards' looks and schedule. Its book (`WrongBook`) is a ledger whose rows show the question and keep the answer back until it is asked for. A part of a page circled with no ink in it has the lasso's own outline, without handles: it can be cut out, not moved. A practice sheet is plain black on white, for paper.
- Widgets use Paper and Ink, the system serif and small caps. This Week never frames a run of days as a streak to keep.

## App icon

The primary icon, Bookworm, is a picture: a pink reader in tears over a book, on light grey. It is only a file, `AppIcon.appiconset`, which nothing redraws. Dark and tinted have it cut out. The others are the owl.

A brown owl in round black glasses on a red pencil, in front of a full moon. Flat shapes, no outlines, glow or shadow: the system adds its own light. `Shared/OwlLunaArt.swift` draws it without UIKit or AppKit, so the icons, the Settings previews and the About mark share one source. The top of the website has an owl of its own, writing on a pad.

- Six skies in Settings › App Icon: Cobalt (`#2747B8`), Tomato, Moss, Oxblood, Mustard and Print. Each has its own moon and pencil; the owl never changes. The alternates are in `ASSETCATALOG_COMPILER_ALTERNATE_APPICON_NAMES`, checked by `AppIconTests`. The picker uses `IconPreview-*` tiles.
- Light has the sky and no alpha. Dark is the same art on transparent with a paler lead. Tinted is grey, each grey picked by hand, because the system tints by brightness and a true grey loses the pencil.
- The sets are PNGs, not Icon Composer files. Those look the same on the Home Screen and would add about 30 MB to the app, because Xcode also stores every look of each icon as a full-size picture.
- To redraw: `swiftc -O Scripts/AppIcon/*.swift Shared/OwlLunaArt.swift -o .build/make-icon && .build/make-icon OwlLuna/Assets.xcassets .build`. It rewrites every owl icon set and the previews, which are committed and come out the same each time, and puts a sheet of every icon in `.build/icon-sheet.png`. The README's and the website's icons are `AppIcon-Cobalt.png` scaled down.
- `OwlLunaMark` (`Design/OwlLunaMark.swift`) is the icon as a SwiftUI tile for Settings › About, drawn by `OwlLunaArt`. Cobalt by day, midnight blue `#1A2F7A` at night.

## Launch

Nothing plays. The window is bare Paper, the same as the launch screen, until the library is ready; then the library shows at once, or the notebook that was left open.
