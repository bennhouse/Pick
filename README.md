<img src="Resources/icon-preview.png" width="96" alt="Pick icon">

# Pick

**Status:** Stable · part of [Selfmade Utilities](https://github.com/bennhouse)

Pick is a fast photo culler for macOS Sequoia, in the suite's dark Studio Matte look: open a folder or a memory card, go through the shots with the arrow keys, flag, rate and label them from the keyboard, check focus at 100 %, then copy or move the picks and send the rejects to the Trash. It never demosaics a RAW to show it: it shows the JPEG the camera stored inside the file, so changing photo takes a few milliseconds.

## Culling

- **Open**: drop a folder (or a photo, to start on it) on the window or the Dock icon, or use **Open Folder…** (⌘O).
- **Memory cards** are recognised as they are inserted: the start screen lists each one with its maker and photo count ("SONY A7IV — Sony · 2 folders · 340 photos"), and the card button in the top bar opens one while another folder is open. A card is read through the DCF layout every camera uses: photos live in `DCIM/<3 digits><5 characters>` (`100MSDCF` Sony, `100CANON`, `100NCD50` / `100NIKON`, `100_FUJI`, `100OLYMP`, `100_PANA`, `100PENTX`, `100LEICA`, `100GOPRO`, `100MEDIA` DJI…); video folders such as `PRIVATE/M4ROOT` are ignored. With one photo folder, its photos open at once; with several, Pick asks which one (name, maker, number of photos, dates, a preview), or *All Photos* for the whole card.
- **Move**: ← → (one photo per key, repeating while held), Home / End, Space, or a click in the filmstrip.
- **Filmstrip**: slides in and out (top bar button); drag its top edge to make it shorter or taller (50–150 % of the default 90 pt, thumbnails follow, the height is kept); while you drag, the selected thumbnail stays put and the others grow or shrink around it. With the arrow keys it follows the selection as far as needed, gliding (a held key makes it slide steadily); a clicked thumbnail glides to the middle.
- **Gallery** (grid button, right of the filmstrip button, ⌘G): every photo in a wall, opened and closed with a short cross-fade. Click selects (a photo cut by the edge slides into view), double-click (or Return) opens the photo in the single view; ← → ↑ ↓ move and the culling keys work there too. The − / + magnifiers in the top bar (⌘− / ⌘+) make the thumbnails smaller or larger. The current photo has a white frame, here and in the filmstrip. A floating bubble at the top left (where the single view shows "12 / 400") gives the range of photos in the window, e.g. "34–102", as you scroll; counters roll their digits and ease to their new width instead of jumping.
- **Keys**:

| Key | |
| --- | --- |
| P / X / U | Pick / Reject / Unflag |
| 1 – 5 | star rating; 0 (or ~) = no stars |
| 6 – 9 | Red, Yellow, Green, Blue label, as in Lightroom (again to remove it); Purple from the Photo menu |
| wheel / Shift + wheel | move the zoomed photo up and down / left and right (two-finger scroll on a trackpad) |
| pinch / ⌘ + wheel | zoom at the pointer, from fit up to 300 %; the zoom reached is remembered |
| click (left or middle button) | the remembered zoom (100 % until the wheel sets another) at the pointer; click again to fit, centred. The picture glides there in 0.2 s (fast, then easing in) |
| drag (left or middle button) / two-finger scroll | pan |
| Z | same as a click |
| F | full screen: no top bar, the photo to the edges; the counter bubble, filmstrip and info stay. F again (or Esc) leaves it |
| Esc | back to fit when zoomed, else out of full screen |

With Smooth (or Mac Mouse Fix) the wheel arrives as smooth scrolling and still pans, Shift + wheel pans sideways, and ⌘ + wheel arrives as a pinch, so it zooms; the middle button stays whatever Smooth maps it to.
| ⌘Z / ⇧⌘Z | undo / redo every flag, rating and label, and the batch actions |

- **On screen**: the photo's number / the number of photos shown (top left, with the zoom when zoomed), the photo's flag, stars and label (bottom left), and the photo info (name, focal length, aperture, shutter speed, ISO, camera, lens) with an RGB histogram (or Luminance, in Settings) of the picture on screen, always visible (bottom right). The filmstrip shows the same marks on every thumbnail; rejects are dimmed. The top bar shows the folder name (and, in the gallery, the photo's name). Right-click the empty viewer around the photo to set its background: Black, Grey 13%, Mid Grey, Light Grey or White.
- **Statistics** (i button, left of the gallery button, ⌘I): a popover with the number of photos and when they were taken, a small histogram of photos per round time step (hover a bar for its time and count, click it to go to its first photo), and the most used lenses, bodies, focal lengths, apertures, shutter speeds and ISO, each with its count and share. It counts the photos the filter shows (Picks only, for instance). The data is read from each file's header the first time (a RAW + JPG pair from its JPG), then kept for the folder.
- **Filter** (top bar): All, Picks, Rejects, Unflagged, at least 1–5 stars, or one label.
- **Organize** (top bar): *Copy Picks* or *Move Picks* into a destination folder, in a subfolder made from a template (`Picks/{date}` by default; tokens `{date}` 2026-11-20 from the capture date, `{year}`, `{month}`, `{day}`, `{folder}` the original folder's name, `{camera}`), or *Move Rejects to Trash*. A RAW, its JPG and its sidecar always travel together; a name already taken gets `-1`, `-2`… on all of them. Undo puts the files back.

## Settings (Pick › Settings…, ⌘,)

| Setting | Default | |
| --- | --- | --- |
| Advance after flag or rating | off | P, X, U and 1–5 move to the next photo |
| Treat RAW + JPG as one photo | on | files sharing a base name are one photo; the JPG is shown |
| Write XMP sidecars | off | flag, rating and label also go to `NAME.xmp` next to the photo |
| Include subfolders | off | memory cards are always read in full |
| True 1:1 zoom for RAW | on | when a RAW holds only a small preview, zoom decodes the RAW itself |
| Sort by | File Name | or Capture Time |
| Histogram | RGB | or Luminance |
| Photos kept ready | 3 on each side | or 2 |

Tags are saved as you go in `~/Library/Application Support/Pick/` (one file per folder), never on the card. **XMP sidecars** follow the Lightroom / Capture One naming (`IMG_0001.xmp`, one for a RAW + JPG pair). An existing sidecar is merged: only Pick's fields change, everything else (develop settings, keywords) is kept. `xmp:Rating` holds the stars (`-1` for a reject, the Adobe convention), `xmp:Label` the label by name, and `pick:Flag` the flag. No standard XMP field exists for *Pick*, so only Pick reads that one back; Lightroom Classic reads ratings and labels from sidecars but never flags. When sidecars are on, the ones already in the folder are read when it opens. The photos themselves are never written.

## How the speed is made

- **Previews**: for a RAW, Pick reads the file's structure itself (TIFF IFDs and SubIFDs for ARW, NEF, CR2, DNG, ORF, RW2, PEF and SRW, the header for RAF, the first track for CR3) and decodes the largest embedded JPEG. ImageIO alone only hands out the small preview (1616 × 1080 on a Sony A7 IV, whose ARW also holds a full-size 7008 × 4672 JPEG). While that sharp picture decodes, ImageIO's small preview is shown first. A RAW with no large JPEG (Lightroom's HDR DNGs hold 1024 px) is rendered at screen size by Core Image.
- **Sliding window**: the current photo and the three before and after it are decoded at the window's size, the current one also at full size so Z is ready before it is pressed. Everything outside the window is freed at once (on a background queue), so memory stays around 250 MB whatever the size of the folder; under memory pressure the window shrinks to one on each side.
- **Zero work on the main thread**: decoding, the histogram, and the copy into an IOSurface (the format the compositor shows directly, colour-matched on the GPU) all happen on four background threads. Putting a ready photo on screen is one layer change: about 1 ms from key to screen, measured. No transition is animated.
- The filmstrip is an AppKit collection view, so 2000 thumbnails cost only the visible ones.

## Building

```bash
scripts/setup-signing.sh   # once: local signing identity in signing/
scripts/build-app.sh       # build, sign, install in /Applications, launch
```

`NO_INSTALL=1` builds `build/Pick.app` only. The icon comes from the suite's artwork (`Resources/icon-source.png`, resized by `scripts/make-icon.swift`).

**Tests**: `Pick --card <volume>` prints how a memory card is read (folders, maker, photos, dates; read only). `Pick --selftest <folder> [scratch]` times preview extraction on every photo of a folder (screen size, full size, thumbnail) and checks XMP round trip and merge, RAW + JPG pairing and the organizer (copy, name clashes, move, undo) on copies in a scratch folder; the photos in the folder are only read. Development hooks: `PICK_OPEN=<folder>`, `PICK_KEYS="right,p,3,z,undo,gallery,grid+,open,click,wheel+,zoom300,card1,cardall,…"` (one key every `PICK_KEY_INTERVAL` s), `PICK_TIMING=<file>` (key-to-screen times), `PICK_SNAPSHOT=<folder>` (PNG of the window every second; `PICK_SNAPSHOT_INTERVAL=<s>` below 1 keeps numbered frames), `PICK_DEBUG=1` (tags and undo state after each test key; with `strip`, `stripclick<n>`, `click`: the animation sampled every 20–25 ms), `PICK_STRIPLOG=1` (filmstrip offset after each key), `PICK_STATS=1` (open the statistics), `PICK_CGIMAGE=1` (hand CGImages instead of IOSurfaces, to compare).
