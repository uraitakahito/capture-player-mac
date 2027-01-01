/// ページの JavaScript より先に、中の枠でも走らせる script。
public enum PageScripts {
  /// WebRTC の入口を消す。
  ///
  /// 外への通信を止める規則（`ContentRules`）は WebRTC に効かず、WKWebView に WebRTC を切る公開の設定も無い。
  /// 再生したページが `RTCPeerConnection` を作ると、STUN の UDP が外へ出る（macOS 27.3 で確かめた）。
  /// 消した後に、書き替えも作り直しもできない形で置き直すので、ページは取り戻せない。
  ///
  /// 消せなかった名が在っても、この script は黙って進む（ページの中からアプリへ知らせる道を作らないため）。
  /// 消えている事は、結合の試験が見る: ページ・その場で作った空の枠・読み込んだ枠と、中の枠に通す 3 つの形
  /// （`data:`・`blob:`・`srcdoc`）の文書の中に、5 つの名が 1 つも残らない（macOS 27.3）。
  /// WebKit のバージョンが上がって、どれかの枠に script が入らなくなれば、その試験が赤くなる。
  public static let removeWebRTC = """
    for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'RTCSessionDescription', 'RTCIceCandidate']) {
      try {
        delete window[name];
        Object.defineProperty(window, name, { value: undefined, configurable: false, writable: false });
      } catch {}
    }
    """
}
