# 見本の WACZ

[capture-player](https://github.com/uraitakahito/capture-player) の `test-e2e/fixtures/` から、変えずに写した物
（2026-12-23・capture-player の `main` の f5f7eec）。どれも、試験のために作ったページ（capture-fixtures）を BrowserHive が
撮った WACZ で、本物のサイトの記録は無い。ページの host は、loopback（`127.0.0.1:19461`・`:19471`）と、撮った時の
コンテナの中の名（`capture-fixtures….browserhive`・`capture-fixtures.capture-ledger`）だけ。

撮り方・作り方・何を見る見本かは、capture-player の
[`test-e2e/fixtures/README.md`](https://github.com/uraitakahito/capture-player/blob/main/test-e2e/fixtures/README.md) に在る。
ライセンスは capture-player と同じ AGPL-3.0-or-later。

| file                          | 試験で見る事                                                |
| ----------------------------- | ----------------------------------------------------------- |
| `viewport-picture-width.wacz` | 記録したページが出る・撮った時の倍率で、記録に在る絵を選ぶ  |
| `signed-der.wacz`             | DER の署名を照合できる                                      |
| `signed-tampered.wacz`        | 1 ビット変えた署名は照合に落ちる                            |
| `random-pick.wacz`            | 記録した乱数で、撮った時に選んだ物を選ぶ                    |
| `frame-snapshots.wacz`        | 写しの中の枠を、子の写しで開く                              |
| `truncated-document.wacz`     | 本文を残さなかった文書の知らせ                              |
| `with-screenshots.wacz`       | ページの一覧の絵・検索                                      |
| `language.wacz`               | 撮った時の言語をページに返す（Mac の言語に依らず出る）      |

`language.wacz` だけは、BrowserHive が撮った物でなく、capture-player v0.8.0 の `test-e2e/fixtures/make-language.ts` が手で組んだ作り物（2026-12-24 に tag `v0.8.0` から写した。host は `fixture.test`）。
