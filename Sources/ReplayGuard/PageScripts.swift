/// 頁の JavaScript より先に、全部の枠で走らせる script。
public enum PageScripts {
  /// WebRTC の入口を消す。
  ///
  /// 外への通信を止める規則（`ContentRules`）は WebRTC に効かず、WKWebView に WebRTC を切る公開の設定も無い。
  /// 再生した頁が `RTCPeerConnection` を作ると、STUN の UDP が外へ出る（macOS 27.3 で確かめた）。
  /// 消した後に、書き替えも作り直しもできない形で置き直すので、頁は取り戻せない。
  public static let removeWebRTC = """
    for (const name of ['RTCPeerConnection', 'webkitRTCPeerConnection', 'RTCDataChannel', 'RTCSessionDescription', 'RTCIceCandidate']) {
      try {
        delete window[name];
        Object.defineProperty(window, name, { value: undefined, configurable: false, writable: false });
      } catch {}
    }
    """
}
