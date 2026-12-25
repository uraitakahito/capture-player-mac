# Notices

Capture Player for Mac is released under the GNU Affero General Public License,
version 3 or (at your option) any later version. See [LICENSE](LICENSE). There is
NO WARRANTY, to the extent permitted by law.

It is licensed this way because the app carries the viewer of
[capture-player](https://github.com/uraitakahito/capture-player), which is
AGPL-3.0-or-later.

## The viewer it carries

`Viewer/` holds a build of the capture-player viewer. The files are copied as
built and are not modified here; `scripts/check-viewer.sh` fails when one of them
differs from the copy that was taken.

| Files                                                               | Built from            | Source                                                       | License           |
| ------------------------------------------------------------------- | --------------------- | ------------------------------------------------------------ | ----------------- |
| `index.html`, `ui.js`, `sw.js`, `__version`, `SOURCE.txt`, `LICENSE` | capture-player v0.13.0 | <https://github.com/uraitakahito/capture-player/tree/v0.13.0> | AGPL-3.0-or-later |

`Viewer/viewer.lock.json` records the tag and its commit, and `Viewer/SHA256SUMS`
the hash of each file.

capture-player is itself a modified version of three works by Webrecorder:
ReplayWeb.page 2.5.8 and wabac.js 2.28.3, both Copyright (C) 2020 Webrecorder
Software, and wombat 3.11.6, Copyright (C) 2014-2020 Webrecorder Software,
Rhizome, and Contributors. All three are AGPL-3.0-or-later. What capture-player
changed in them, and when, is listed in its own
[NOTICE.md](https://github.com/uraitakahito/capture-player/blob/v0.13.0/NOTICE.md);
those changes are by the capture-player authors and under the same license.
`ui.js` and `sw.js` also bundle third-party packages. The notices that the build
keeps for them are in the banners inside the files.
