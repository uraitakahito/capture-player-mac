# capture-player-mac

Capture Player for Mac replays BrowserHive WACZ files (web archives that follow the
[BrowserHive WACZ Profile](https://github.com/uraitakahito/browserhive-specs)) on a Mac.
It wraps the viewer of [capture-player](https://github.com/uraitakahito/capture-player) in a native window:
the app serves the viewer and the WACZ file you open from a loopback HTTP server inside the app, and shows
them in a `WKWebView` that is meant to reach nothing else.

The app is being built. There is nothing to run yet.

## License

AGPL-3.0-or-later, the same as capture-player, whose viewer the app carries. See [LICENSE](LICENSE) and
[NOTICE.md](NOTICE.md).
