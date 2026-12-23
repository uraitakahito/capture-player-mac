# capture-player-mac

Capture Player for Mac replays BrowserHive WACZ files (web archives that follow the
[BrowserHive WACZ Profile](https://github.com/uraitakahito/browserhive-specs)) on a Mac.
It wraps the viewer of [capture-player](https://github.com/uraitakahito/capture-player) in a native window:
the app serves the viewer and the WACZ file you open from a loopback HTTP server inside the app, and shows
them in a `WKWebView` that is meant to reach nothing else.

It is made for use on your own Mac. It opens WACZ files on disk; it does not load archives from a URL.

## Build and run

You need macOS 27 and the Xcode Command Line Tools (`xcode-select --install`). Xcode itself is not needed.

```sh
scripts/bundle.sh
open "build/Capture Player for Mac.app"
```

`scripts/bundle.sh` builds the app, puts the bundle together under `build/` and signs it ad hoc, which is
enough to run it on the Mac that built it. To give the app to someone else it has to be signed with a
Developer ID and notarized, which this script does not do.

To open `.wacz` files by double-clicking them, copy the app to `/Applications` and open it once, so that
macOS learns that the app opens them.

## Opening an archive

- **File → Open…** (⌘O), or **File → Open Recent**
- drop a `.wacz` file on a window of the app, or on its Dock icon
- double-click a `.wacz` file in the Finder (after the step above)

Each archive opens in its own window. What you see in the window is the capture-player viewer: the list
of pages with their screenshots, the replay, the result of the signature and hash checks, the BrowserHive
section of Archive Info, and the bars above the replay. [What capture-player changes](https://uraitakahito.github.io/capture-player/what-it-changes/)
describes them.

## Capture scale

BrowserHive captures a page in a window with a device pixel ratio of 1 unless it is told otherwise, and
the archive holds only what that window asked for. On a Retina display a page that picks images by pixel
ratio (`srcset`, `<picture>`, `image-set()`) asks for the 2x images, which are not in the archive, and
they come out missing. The viewer's own answer to this (CSS `zoom` on the replay frame) works in Chrome
but not in WebKit, which is what a Mac app renders with.

So the app shows an archive in a window whose scale is 1, the scale of the capture. The page then picks
the images that were recorded. The price is that everything in the window is drawn at 1x and looks coarser
on a Retina display.

**View → Show at Capture Scale (1x)** turns this off and on. Off, the window is as sharp as any other,
and pages that pick images by pixel ratio may miss them. Turn it off for an archive that was captured at
a pixel ratio of 2: the bar above the replay says which it was (`Capture window 1280×800 · DPR 1`).

This relies on WebKit reading the scale of the window it is in, which Apple does not document. If a
later macOS stops doing so, the images go missing again, and a test in this repository fails.

## How the replay is kept off the network

The viewer already answers every request of a replayed page from the archive, in a service worker. The
app adds its own layers around the viewer, and since it only opens files on disk it needs no exception in
any of them:

- **Content rules.** A `WKContentRuleList` blocks every request, then lets through only the app's own
  server, `blob:` URLs of that origin, `data:` and `about:`. If the rules cannot be compiled, the archive
  is not opened.
- **Navigation.** The window can only go to the app's own server. Frames can also go to `about:`, `data:`
  and `blob:` of that origin. New windows are not created and downloads are refused. A link that leaves
  the archive is not opened; when one is followed (by a click, or by a script's `click()`), the app
  shows its address so that you can copy it.
- **WebRTC.** Content rules do not stop WebRTC, and `WKWebView` has no setting that does. A script that
  runs before the page's own, in the page and its frames, removes `RTCPeerConnection` and its relatives.
- **The server.** It listens on `127.0.0.1` only, answers `GET` and `HEAD` only, refuses a request whose
  `Host` is not its own, and serves an opened file only under a path with a random token.
- **Nothing kept.** The page's data (IndexedDB, caches, cookies) lives in memory and goes with the window.

The tests open a page that tries each way out (fetch, images, beacons, WebSocket, frames, a service
worker, a worker, WebRTC) with a listener standing in for the outside, and expect nothing to arrive; the
same page in an unguarded web view is the control, and there everything arrives.

### Limits

- What was counted is TCP requests and UDP datagrams arriving at that listener. Name lookups were not
  observed: whether the host names of a replayed page reach your resolver is not known.
- The WebRTC layer is a script in the page. It was seen to hold in the page, in frames it loads, in
  empty frames it creates, and in `data:`, `blob:` and `srcdoc` frames (macOS 27.3). It does not run in
  workers (`RTCPeerConnection` is offered to windows only).
- The app is not sandboxed.
- Pages are rendered by WebKit, not by the Chrome that captured them, so a page can look different from
  the same archive in capture-player in Chrome.

## What comes with the viewer, and does not work here

The window shows the whole capture-player viewer, so some things are there that the app does not support:

- **Resources.** The tab is there. With the sample archives its list came out empty; why is not known.
  Downloading a resource does nothing, because the app refuses downloads.
- **Collections.** An archive made of several WACZ files (a crawl's `replay.json`) cannot be opened: it
  needs the store and the capture-player server.
- **Links out of the viewer** (the profile, the source, the documentation) are not opened; see above.
- **The viewer's own "load an archive" page** is not used. Use File → Open….

## The viewer

`Viewer/` holds the build of the capture-player viewer that the app carries, unmodified.
`Viewer/viewer.lock.json` says which tag it is, and `scripts/check-viewer.sh` fails if a file differs
from the copy that was taken.

To take a newer one, name the tag. The build comes from
[capture-player's releases](https://github.com/uraitakahito/capture-player/releases) (v0.7.0 and later):

```sh
scripts/update-viewer.sh v0.7.0
```

A running capture-player works too: `scripts/update-viewer.sh http://127.0.0.1:8897`.

It stops without writing anything unless the build names a tag and its revision is that tag's commit. For a
release, the archive must also match its SHA-256 and be the build of the tag you named. The hash comes from
the same release as the archive, so it shows that the download is whole, not who built it: read the
difference in `Viewer/` before you commit it. Also read what gitleaks finds in the new files, as
[`.gitleaksignore`](.gitleaksignore) says.

After it, bring the version in [NOTICE.md](NOTICE.md) up to date and run the tests: they hold what
capture-player's own end-to-end tests expect of the sample archives, and show what a new viewer breaks in
WebKit.

## Development

```sh
swift build
swift test
```

| Target             | What it is                                                                               |
| ------------------ | ---------------------------------------------------------------------------------------- |
| `ViewerServer`     | the loopback HTTP server                                                                 |
| `ReplayGuard`      | the content rules, the navigation policy, the WebRTC script, the guarded configuration   |
| `PlayerKit`        | the web view, the windows, the menus                                                     |
| `CapturePlayerMac` | the executable                                                                           |

The tests use Swift Testing. The integration tests run the real server, guard and viewer in a `WKWebView`
in a window placed off screen; nothing appears on the display. A window off screen gets no animation
frames, which the viewer waits for, so the tests replace `requestAnimationFrame` with a timer. On screen
this is not needed. The sample archives are copies of capture-player's test fixtures
([`Tests/IntegrationTests/Fixtures/README.md`](Tests/IntegrationTests/Fixtures/README.md)).

The app writes to the unified log under the subsystem `io.github.uraitakahito.capture-player-mac`.

### Checks

Building the app, running its tests and putting the bundle together need a Mac, and no CI does it.
**CI being green does not mean that the app builds or that its tests pass.** Whoever changes the code runs
these on their own Mac before every push, from the top of the repository, and pushes only if all of them pass:

```sh
git diff --check 4b825dc642cb6eb9a060e54bf8d69288fbee4904 HEAD   # whitespace, in what is committed
scripts/check-viewer.sh                                          # Viewer/ is still the copy that was taken
swift format lint --strict --recursive Package.swift Sources Tests
swift build
swift test
scripts/bundle.sh
```

`roster push` (the tool the maintainers push with) runs the same list, from
[`.claude/roles/config.jsonc`](.claude/roles/config.jsonc), and does not push if one of them fails. Say in the
pull request that they passed; when you take a pull request from someone else, run them on its branch
before merging.

CI runs on Linux, on every pull request and push to `main`. It looks at the viewer files, at whitespace, and
at whether the scripts and `Info.plist` parse. GitHub's macOS runners are not used: jobs waited a long
time for one, or were cancelled without ever getting it.

## License

AGPL-3.0-or-later, the same as capture-player, whose viewer the app carries. See [LICENSE](LICENSE) and
[NOTICE.md](NOTICE.md).
