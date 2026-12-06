---
name: menubar-tidy
description: menubar-tidy(メニューバーのアイコンを隠す・並びを保存して戻す・間隔を変える常駐ツール)の仕組みとハマりどころ。menubar-tidy.swift・setup.sh を改修するとき、並びが戻らない・隠れないといった不具合を調べるときに使う。
---

# menubar-tidy

Swift 1ファイル(`menubar-tidy.swift`)を `swiftc` でビルドし、`setup.sh` で LaunchAgent
`local.menubar-tidy` に登録する。構成と署名は `launch-indicator` と同じ型(証明書「Local Code Signing」、
識別子はラベルと同じ)。

## 着手時

- 動作確認の前に、メニューバーを整理する他のアプリ(Ice など)が動いていないか確かめる。両方が区切りを置くと、
  どちらが何を隠しているか分からなくなる
- `build/menubar-tidy --list` で、メニューバーに項目を出しているアプリと、各アプリに保存されている位置を一覧できる
- 実際の配置は `CGWindowListCopyWindowInfo` で、レイヤー 25(`kCGStatusWindowLevel`)のウィンドウの x と幅を見れば
  分かる。画面収録の許可がなくても、持ち主のアプリ名と位置は取れる。ディスプレイが複数あると同じ項目が画面の数だけ出る

## 仕組み

### 隠す

自分の `NSStatusItem` を2つ置く。アイコン(`menubar-tidy-icon`)と区切り(`menubar-tidy-separator`)。
区切りの `length` を 10000 にすると、区切りより左の項目が画面外へ押し出される。表示するときは
`variableLength` に戻して `‹` の画像を見せる。macOS は区切りの幅を約 5000 で頭打ちにするが、隠すには足りる。

どれを隠すかは「区切りより左にあるか」だけで決まり、menubar-tidy 側には隠す対象の一覧を持たない。
⌘ドラッグで区切りをまたがせるだけで済み、macOS が覚える並びと食い違いようがないため。

新しく作られた項目はメニューバーの左端に入るので、アイコン → 区切りの順に作ると、初回は区切りがアイコンの左に来る。

### 並びの保存と復元

各アプリの `NSStatusItem` の位置は、そのアプリの設定領域に `NSStatusItem Preferred Position <autosaveName>` として
macOS が保存している。値は右端からの距離で、大きいほど左。⌘ドラッグで並べ替えるとこの値が書き換わる。

- **保存**: メニューバーに項目を出しているプロセスを CGWindowList から集め、各アプリの領域の上のキーを
  `menubar-tidy-layout.json` に書き出す。保存先は menubar-tidy の領域の `LayoutPath`(なければ `~/Library/Application Support/menubar-tidy/menubar-tidy-layout.json`)。
  dotfiles などからシンボリックリンクで置けるように、書き込む前に最後の要素のリンクをたどってリンク先へ書く。
  `.atomic` の書き込みは一時ファイルとの置き換えなので、リンクのパスへそのまま書くとリンクが普通のファイルに変わってしまう。
  ファイル内のホームフォルダのパスは `~` に縮めて書き、読むときに戻す(別の Mac で使い回せるように)
- **復元**: 保存した値とずれているアプリだけ、終了 → 値を書き戻す → 起動し直す。項目の位置は起動時に読まれるので、
  起動中のアプリに書き込んでも並びは変わらない

Ice などのように ⌘ドラッグをマウス操作で再現する方式は採らない。意図した位置に並ばずに止まることがあるため。
代わりに、復元のたびに対象のアプリが再起動する。

新しく入れたアプリの項目は左端に入るので、区切りより左の隠す側に入る。

設定の領域の決め方(`prefsDomain`):

| アプリ | 領域 |
|---|---|
| サンドボックス化されたアプリ | `~/Library/Containers/<id>/Data/Library/Preferences/<id>.plist` のパス。CFPreferences はパスをそのまま領域として扱える |
| 普通のアプリ | バンドル ID |
| バンドルのない素のバイナリ(menubar-tidy 自身・launch-indicator) | 実行ファイル名 |

終了と起動し直しの順番(`relaunch`):

- **普通のアプリ**: `terminate()` で終了を待ってから書き込み、起動し直す。終了時にアプリが位置を書き戻す可能性があるため、書き込みは終了の後
- **`com.apple.*` とバンドルのないプロセス**: 先に書き込んでから SIGTERM。launchd がすぐ起動し直すので、終了を待ってから書くと間に合わない。SIGTERM なら終了時の書き戻しも起きない
- 普通のアプリでも launchd が起動し直すエージェントは、終了直後に勝手に起動し直して古い値を読むことがある。書き込んだ時点で起動し直されていたら、もう一度 SIGTERM して読み直させる
- もともと起動していなかったアプリは、値を書くだけで起動はしない
- menubar-tidy 自身は最後に値を書いて終了コード 75 で終わり、launchd に起動し直させる。`KeepAlive` を `SuccessfulExit = false` にしてあるので、メニューの「終了」(終了コード 0)では起動し直されない

`NSRunningApplication` の一覧は main のランループで更新されるので、バックグラウンドのスレッドから読むときは
`onMain` を通す。プロセスが終わったかは `kill(pid, 0)` で見る。

### 間隔

全アプリ共通の `-currentHost` の `NSStatusItemSpacing` と `NSStatusItemSelectionPadding` に同じ値を書く。
「macOS の既定」は両方のキーを消す。各アプリは起動時に読むので、反映にはメニューバーのアプリの再起動かログアウトが要る。
