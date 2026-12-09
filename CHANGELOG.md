# Changelog

## Unreleased

- Studio Matte look (the suite's standard for professional apps): one dark, opaque theme of neutral greys with white text, never the system blue or a focus ring. No title bar: a 40 pt top bar with round symbol buttons (same buttons and order as the old toolbar), the folder name in the middle.
- Viewer background as in Lightroom Classic: right-click the empty area around the photo for Black, Grey 13%, Mid Grey, Light Grey or White (kept in the settings; the matte well 0.06 until one is chosen). The photo has no shadow or border.
- Counter, zoom and tags in dark capsules readable on black and on white; photo info and histogram in a floating dark blurred panel (histogram in a recessed well, channels at 50 %, faint quarter lines).
- Thumbnails: rounded picture corners (4 in the filmstrip, 6 in the gallery), a sharp 2 pt white frame on the selected one without shadow, labels as a 6 pt desaturated dot, rejects dimmed; desaturated label and reject colours everywhere.
- Statistics, Organize, card chooser and Settings in the matte style: no cards, hairlines between groups, neutral switches, segmented control, fields, pop-ups and buttons, a thin progress bar and the suite's spinner.
- Fixes: the Organize sheet no longer reads the first photo's metadata on every redraw; the resize cursor no longer sticks when the filmstrip hides under the pointer; the filmstrip button is off with no folder open; "100 %" no longer wraps in Statistics; folder access prompts (Desktop, Documents, Downloads, network drives) explain why; two compiler warnings removed.
- Plain hyphens instead of en/em dashes everywhere in the interface (ranges, times, lens bands, shortcuts line).
- Statistics: hovering the histogram no longer shifts the caption (fixed blocks for start, end, count and "photos"); times always HH:mm (13:00, 09:05).
- Pointer over the photo as in Lightroom Classic: the system zoom-in magnifier only on the photo while it fits (click zooms in; the background around it and windows above it, such as Statistics, keep the arrow), an open hand while zoomed, closed while the button is down.
- Statistics (i button, left of the gallery button, ⌘I): a small histogram of when the photos were taken (hover a bar for its time and count, click it to go to its first photo), and the most used lenses, bodies, focal lengths, apertures, shutter speeds and ISO. Counts the photos the filter shows; the shooting data is read from the file headers once per folder (a pair from its JPG).
- Counter shows the photo's number / photos shown (no flag); photo info always on (I and its button removed).
- Labels on 6–9 as in Lightroom (⌘1–⌘5 removed); 0 = no stars.
- Click = 100 % at the pointer, click again = fit, centred; ⌘ + wheel zooms up to 300 %. Press-and-hold zoom and the zoom button removed.
- Gallery: wall of all photos (grid button, ⌘G), double-click opens one; − / + and ⌘− / ⌘+ size the thumbnails.
- Memory cards recognised on insertion (DCF layout, maker from the folder names): one photo folder opens at once, several are offered in a chooser with All Photos; a card button in the toolbar.
- The mouse wheel (and a pinch) zooms without ⌘; the zoom reached is remembered and a click toggles between fit and it. The wheel no longer changes photo.
- Cross-fade between the photo and the gallery; the gallery scrolls smoothly to a photo cut by the edge.
- Filmstrip: glides to follow the selection (keys) or to centre a clicked thumbnail (display-linked, 0.25 s ease-out; NSClipView's animator scrolling was unreliable); slides in and out; its top edge drags it between 50 % and 150 % of its height, thumbnails resizing around the selected one, which stays put on screen. The gallery's scrolling uses the same glide.
- F: full screen without the toolbar (bubble, filmstrip, info and histogram stay); Esc fits a zoomed photo first, then leaves full screen. The window allows full screen at all (SwiftUI's Window scene had it off).
- The middle mouse button zooms and pans like the left one.
- The wheel moves the zoomed photo up and down, Shift + wheel left and right (smooth with Smooth); ⌘ + wheel and a pinch zoom, and the zoom reached is what a click goes to.
- Click (and Z, Esc) zoom is animated: 0.2 s, fast then easing, from what is on screen (a second click mid-way turns back smoothly); the wheel and pinch stay immediate.
- Gallery: floating bubble with the range of photos in the window ("34–102"); counters change with rolling digits and an eased width.
- White selection frame in the filmstrip and the gallery.
- Filmstrip centred vertically (NSCollectionView kept turning a scroll bar back on, which took 15 pt).

## 1.0

- First version: culling from the keyboard (flags, ratings, labels, undo), embedded-JPEG previews with a sliding cache, 100 % zoom at the pointer, filmstrip, always-on histogram and picked / total counter, filters, Organize (copy, move, trash with templates), RAW + JPG pairs, XMP sidecars.
