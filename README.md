# DiscFill

Native macOS app that fills a blank CD-R, DVD-R, or BD-R with music, videos, and other files (Swift + SwiftUI). Data disc only — not a Red Book audio CD.

- Add folders of music, video, or other files
- Shows remaining space for the blank in the tray
- Burns with `hdiutil` / `drutil`
- Prefers a Pioneer burner if one is listed, otherwise the first optical device
- Will not write mounted volumes named Windows or Website

## Build

Command Line Tools are enough:

```bash
./build.sh
open build/DiscFill.app
```

The script writes `build/DiscFill.app` and ad-hoc signs it with bundle id `com.discfill.app`. It does not install to `~/Applications`.

If Gatekeeper blocks the app (it is ad-hoc signed, not notarized), check the bottom of **System Settings → Privacy & Security** for a blocked-app notice and click **Open Anyway**. Then:

```bash
xattr -cr build/DiscFill.app
open build/DiscFill.app
```

## Run

1. Insert a blank disc.
2. Open `build/DiscFill.app`.
3. Add folders, check **Read disc**, then **Burn**.

## License

MIT. Copyright (c) 2026 Nicklarious. See [LICENSE](LICENSE).

## See also

- [FrameLock](https://github.com/Nicklarious/framelock) — per-app or whole-Mac frame rate limiter
- [SpaceMove](https://github.com/Nicklarious/spacemove) — move Screenshots and leftover Downloads off the internal disk
- [FitSend](https://github.com/Nicklarious/fitsend) — shrink pictures to a site’s attach cap
