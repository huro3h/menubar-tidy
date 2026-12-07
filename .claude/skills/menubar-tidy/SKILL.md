---
name: menubar-tidy
description: menubar-tidy(メニューバーのアイコンを隠す・並びを保存して戻す・間隔を変える常駐ツール)の仕組みとハマりどころ。menubar-tidy.swift・setup.sh を改修するとき、並びが戻らない・隠れないといった不具合を調べるときに使う。macOS 27 以降(MenuBarAgent)は「メニューバーに表示を許可」の trackedApplications を書き換えて隠し、26 以前は区切りで押し出して隠す、と仕組みが分かれている。
---

# menubar-tidy

Swift 1ファイル(`menubar-tidy.swift`)を `swiftc` でビルドし、`setup.sh` で LaunchAgent
`local.menubar-tidy` に登録する。構成と署名は `launch-indicator` と同じ型(証明書「Local Code Signing」、
識別子はラベルと同じ)。

隠す仕組みは macOS のバージョンで分かれる(`usesAllowList`、`#available(macOS 27, *)` で判定)。

| | macOS 26 以前 | macOS 27 以降 |
|---|---|---|
| 隠す | 区切りの `length` で画面外へ押し出す | 「メニューバーに表示を許可」(`trackedApplications`)の `isAllowed` を切り替える |
| 隠す対象 | 区切りより左にある項目 | 設定 `HiddenApps` に入れたアプリ(メニューの「設定…」で開くウィンドウで選ぶ) |
| 並びの保存と復元 | 各アプリの `Preferred Position` を書き戻し、ずれたアプリを起動し直す | MenuBarAgent の `TrailingItemPreferredPositions` を書き戻す(再起動なし) |
| 要る許可 | なし | `build/menubar-tidy` へのフルディスクアクセス |

## 着手時

- 動作確認の前に、メニューバーを整理する他のアプリ(Ice など)が動いていないか確かめる。両方が隠すと、
  どちらが何を隠しているか分からなくなる
- `sw_vers` で macOS のバージョンを確かめる。27 以降かどうかで、下のどの説明が当てはまるかが変わる
- `build/menubar-tidy --list` で並びを一覧できる。macOS 26 以前はメニューバーに項目を出しているアプリと各アプリに保存されている位置、
  macOS 27 は `TrailingItemPreferredPositions` の中身(フルディスクアクセスが要るので、下の `--tracked` と同じく launchd から起動する)
- `build/menubar-tidy --save` で並びを保存し、`--restore`(macOS 27 のみ)で保存した並びに戻す
- `build/menubar-tidy --tracked` で、macOS 27 の `trackedApplications` を一覧できる(`on`/`off` と、menubar-tidy が
  オフにした印 `*`)。ターミナルから起動すると iTerm2 側の許可で判定されて読めないので、launchd から起動する。
  `launchctl submit -l local.menubar-tidy.probe -o <ログ> -e <ログ> -- <絶対パス>/build/menubar-tidy --tracked` で
  起動し、読んだら `launchctl remove local.menubar-tidy.probe`
- 実際の配置(macOS 26 以前): `CGWindowListCopyWindowInfo` で、レイヤー 25(`kCGStatusWindowLevel`)のウィンドウの x と幅を見れば
  分かる。画面収録の許可がなくても、持ち主のアプリ名と位置は取れる。ディスプレイが複数あると同じ項目が画面の数だけ出る
- 実際の配置(macOS 27): CGWindowList には出ない。`probes/ax-items.swift` で Accessibility API から測る(下の「調べるための道具」)

## macOS 27 のメニューバー

- **メニューバーの項目は `MenuBarAgent`(`/System/Library/CoreServices/MenuBarAgent.app`)が1本のバーにまとめて描く。**
  各アプリの `NSStatusBarWindow` は AppKit 上は存在するが、`windowNumber` が `4294967296` のようなダミーで、
  WindowServer のウィンドウ一覧(CGWindowList)には出ない。一部のアプリだけレイヤー 25 の窓が残っていることがあるが当てにならない
- **区切りの `length` を大きくしても、左の項目は画面外へ押し出されない。** 区切りが収まる範囲では左の項目が左へずれ、
  収まりきらない項目はノッチの裏と同じ扱いで消える。長すぎて収まらないと区切りの幅がないものとして扱われ、左の項目が全部元に戻る
  (10000 はこれに当たり、AX では幅 5002 と報告されるのに実際の並びでは幅ゼロ)。全部隠れる長さの範囲は数十 px しかなく、
  手前のアプリのメニューの幅とディスプレイの幅で変わるうえ、区切りの長さは全ディスプレイ共通なので、長さの調整では直せない
- **並び順は MenuBarAgent が1か所にまとめて覚える。** ⌘ドラッグで並べ替えられ、アプリを起動し直しても残る。ただし各アプリの
  `NSStatusItem Preferred Position` には書かれない(macOS 26 以前に書かれた値が残っているだけ)。記録先は下の
  「並びの記録先(macOS 27)」

### 並びの記録先(macOS 27)

- グループコンテナ `~/Library/Group Containers/com.apple.MenuBar` の、アプリ ID `com.apple.MenuBar`、キー `TrailingItemPreferredPositions`
  (ファイルは `Library/Preferences/com.apple.MenuBar.plist`)。`trackedApplications` とは別のコンテナ
- 値は辞書。キーは他社アプリが `status:<バンドル ID か実行ファイル名>::<autosaveName>`(例: `status:au.id.haroldchu.mac.Bandwidth::Item-0`、
  `status:menubar-tidy::menubar-tidy-icon`)、標準の項目が `module:<名前>`(`module:Clock`・`module:WiFi`・`module:Battery` など)。
  数値は右端からの距離で、大きいほど左(macOS 26 以前の `Preferred Position` と同じ向き)。`module:Clock` が 0
- 「メニューバーに表示を許可」でオフになっているアプリは入っていない
- `_CFPreferencesSetValueWithContainer` で辞書を書き換えて同期すると、MenuBarAgent がすぐに並べ直す(アプリの再起動は要らない)。
  `MenuBarCore.DefaultsKVO` でこのキーを監視しているため
- 読み書きには `trackedApplications` と同じく、フルディスクアクセスが要る
- `com.apple.MenuBarAgent`(`~/Library/Preferences`)には分析用の値しかなく、`~/Library/Containers/com.apple.MenuBarAgent` は空に近い

### 並びの保存と復元(macOS 27 以降)

- **保存**: `TrailingItemPreferredPositions` の辞書をそのまま `menubar-tidy-layout.json` の `menuBar` に書く。
  `apps`(macOS 26 以前の並び)は前の内容を残すので、同じファイルを 26 以前の Mac と使い回せる。26 以前で保存するときは逆に `menuBar` を残す
- **ずれ**: 保存した項目のうち、いまの辞書にもあって値が 0.5 より離れているもの(`MenuBarPositions.drifted`)。
  いまの辞書にない項目(隠しているアプリ・入れていないアプリ)は数えない
- **復元**: いまの辞書を読み、ずれた項目だけ保存した値に置き換えて辞書ごと書き戻す。いまの辞書にない項目は書き足さない。
  MenuBarAgent がすぐ並べ直すので、確認ダイアログもアプリの再起動もない
- 共通の読み書きは `ContainerPrefs`(`_CFPreferences…WithContainer` を dlsym で引く)。`TrackedApps` も同じものを使う

## 仕組み

### 隠す(macOS 27 以降)

システム設定 > コントロールセンターの、アプリごとの「メニューバーに表示を許可」を切り替える。手で切り替えるのと同じで、
約 250ms でフェードして消え、空いた場所も詰まる。アプリの再起動は要らない。オフのアプリが起動して項目を作っても描かれない。

ほかの方式として、非公開の `MenuBarClientCore.framework` の試験運用モード(`MBAssessmentModeConfiguration` /
`MBAssessmentModeAssertion`)で許可したもの以外を全部消す方法もあるが、採らない。有効な間は時計・Wi-Fi・コントロールセンターの
操作が効かなくなるうえ、.app バンドルで Developer ID 署名でないと使えない(素のバイナリからは呼べても何も隠れず、
自前の証明書だと自分のアイコンまで消える)。どちらの方式も Ice の非公式な macOS 27 対応
([jordanbaird/Ice#995](https://github.com/jordanbaird/Ice/pull/995)、`RabenkoYevhenii/Ice` の `macos-27-support` ブランチの
`Ice/MenuBar/MacOS27/`)を参考にした。

`trackedApplications` の扱い(`TrackedApps`):

- 保存場所: グループコンテナ `~/Library/Group Containers/group.com.apple.controlcenter` の、アプリ ID `group.com.apple.controlcenter`、
  キー `trackedApplications`
- 読み書きは非公開の `_CFPreferencesCopyValueWithContainer` / `_CFPreferencesSetValueWithContainer` /
  `_CFPreferencesSynchronizeWithContainer` を `dlsym` で引いて使う(引数はキー、値、アプリ ID、`kCFPreferencesCurrentUser`、
  `kCFPreferencesAnyHost`、コンテナのパス)。**パスを指定した `defaults write` ではファイルは変わるが MenuBarAgent が気づかず、
  MenuBarAgent を再起動するまで反映されない**
- 値は Data で、中身はバイナリ plist。Swift の `[Key: Value]` を Codable でエンコードしたもので、キーと値が交互に並ぶ平らな配列になっている
  - キー: `{"bundle": {"_0": "<bundle id>"}}`。チームの署名がない素のバイナリ(launch-indicator・menubar-tidy 自身)は
    `{"adhocBinary": {"_0": {"relative": "file:///…"}}}`。menubar-tidy の中ではバンドル ID か実行ファイルのパスを ID として扱う
  - 値: `{"location": <キー>, "menuItemLocations": [<キー>, …], "isAllowed": <Bool>}`
  - 書き換えるのは `isAllowed` だけにして、ほかは受け取ったまま書き戻す
- 設定ウィンドウには、`trackedApplications` の項目をそのまま並べる(menubar-tidy 自身は除く)。アイコンを出すプロセスと
  スイッチの ID が違うアプリ(Docker Desktop はアイコンが `com.electron.dockerdesktop`、スイッチが外側の `Docker.app`)があるので、
  プロセスから ID を引かず、スイッチの ID で持つ
- 一度も項目を出していないアプリは一覧になく、オフにできない。アプリの起動を `didLaunchApplicationNotification` で受けて
  3 秒後と 10 秒後に、さらに 60 秒ごとに適用し直す
- グループコンテナはほかのアプリのデータとして保護されていて、フルディスクアクセスがないと `Operation not permitted` で読めない。
  許可は `build/menubar-tidy` に与える。TCC は署名の識別子と証明書で照合するので、同じ証明書で署名し直す限り、ビルドし直しても許可は残る
- 関数が引けない・読めないときは何もせず、ウィンドウに「設定を読めません」とフルディスクアクセスの設定を開くボタンを出す

設定ウィンドウ(メニューの「設定…」。`HideSettings` / `HideSettingsView` / `Palette` / `AppTile`):

- SwiftUI のビューを `NSHostingView` で `NSWindow` に載せる。1ファイルを `swiftc` でビルドする構成を変えずに済むため。
  アプリは `.accessory` のままで、開くときに `NSApp.activate` で前に出す
- 上に「表示」、下に「非表示」のパレットを置き、アプリをアイコンと名前のタイルで並べる。タイルを `.draggable(id)`(文字列)で
  もう一方のパレットの `.dropDestination(for: String.self)` へ落とすと、すぐ `HiddenApps` を書き換えて `applyRevealState` を呼ぶ。
  隠している間に非表示へ移したアプリはその場で消える。タイルの右クリックメニューの「非表示に移す」「表示に移す」も同じ処理
- パレット内の並びは名前順で、並べ替えは受け付けない。メニューバーの並びは ⌘ドラッグで変える
- 状態の注記(「システム設定でオフになっています」「メニューバーに出ていません」)はアイコンを薄くして名前の下に出す
- ウィンドウが前に来るたび(`didBecomeKeyNotification`)に `trackedApplications` を読み直す。閉じても破棄せず使い回す
- **`@State` は使わない。** macOS 27 の SDK では `@State` がマクロ(`SwiftUIMacros.StateMacro`)になっていて、Command Line Tools の
  `swiftc` ではプラグインが見つからずビルドできない。ビューの状態(ドロップ先の強調 `dropTarget` など)は `ObservableObject` に持たせる
- ウィンドウを開くのは AX で試せる(メニューは右クリックで開くので、開くときだけ `CGEvent` でアイコンを右クリックし、
  メニュー項目に `AXPress`)。ただしタイルのドラッグは `CGEvent` の合成では受け付けられず、SwiftUI の右クリックメニューは
  `AXShowMenu` に出てこないので、パレット間の移動は手で試す

記録と戻し方(`Concealer`):

- 設定 `HiddenApps`(隠すアプリの ID)と `ConcealedApps`(menubar-tidy がオフにした ID)を menubar-tidy の領域に持つ
- **ユーザーが自分でオフにしたスイッチは触らない。** 隠すときにオフにするのは、いま `isAllowed` が true のものだけ。
  オフにした ID を書き込む前に `ConcealedApps` に記録し、戻すときは記録した分だけを true にする
- メニューの「終了」・SIGTERM(`launchctl bootout`)・自身の起動し直しの前に、記録分を全部 true に戻す(`shutdown`)。
  落ちたときは launchd が起動し直し、起動時の適用で記録と一致させるので、隠れたままにはならない
- アイコンの画像は、表示中は `line.3.horizontal.decrease.circle.fill`、隠している間は塗りなし

### 隠す(macOS 26 以前)

自分の `NSStatusItem` を2つ置く。アイコン(`menubar-tidy-icon`)と区切り(`menubar-tidy-separator`)。
区切りの `length` を 10000 にすると、区切りより左の項目が画面外へ押し出される。表示するときは
`variableLength` に戻して `‹` の画像を見せる。macOS は区切りの幅を約 5000 で頭打ちにするが、隠すには足りる。
macOS 27 以降では区切りを作らない。

どれを隠すかは「区切りより左にあるか」だけで決まり、menubar-tidy 側には隠す対象の一覧を持たない。
⌘ドラッグで区切りをまたがせるだけで済み、macOS が覚える並びと食い違いようがないため。

新しく作られた項目はメニューバーの左端に入るので、アイコン → 区切りの順に作ると、初回は区切りがアイコンの左に来る。

### 並びの保存と復元(macOS 26 以前)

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

**macOS 27 では、この設定は他社アプリの項目にしか効かない。** 時計・Wi-Fi・コントロールセンターなど MenuBarAgent が描く標準の項目は、
ログインし直しても再起動しても間隔が変わらない(標準の項目同士は 16pt、コントロールセンターの前は 7pt。他社アプリ同士は設定どおり詰まる)。
標準の項目の間隔は MenuBarAgent 内部の `layoutParameters`(`leadingItemSpacing` / `trailingItemSpacing`)で決まり、
混んできたときに MenuBarAgent 自身が詰める作りになっている。外から変える入口は、非公開のものを含めて見つかっていない。

- MenuBarAgent・ControlCenter の実行ファイルに `NSStatusItemSpacing` の文字列がない。MenuBarAgent が設定から読むキー
  (`MenuBarCore.DefaultsKVO` の並び)は `ShowSoftwareNotch` や Siri・バナーの表示調整で、間隔のキーはない
- 共有キャッシュにある `NSStatusItemShowSpacing`(AppKit)は、`NSStatusItemShowShadows` などと並ぶデバッグ表示のスイッチで、
  値は変えない。`MenuBarShowRegionEdgePadding` は自動的に隠すメニューバーが出てくる判定範囲で、間隔とは関係ない
- 標準の項目の AX の位置とサイズは書き換えられない。MenuBarAgent を killall で起動し直しても変わらない
- Bartender(macOS 27 版)の間隔の設定も、Ice 系のフォークも、標準の項目は変えられていない。Ice のフォークは
  「macOS が持つ項目は間隔の設定を無視する」と注記している。標準の項目を隠して自前の代わりを出すアプリ(Thaw)もあるが、
  時計とコントロールセンターは残るので採らない

「再起動して反映」の対象は CGWindowList から集めるので、27 ではほとんど対象に入らない。27 では反映にログインし直しが要る。

## 調べるための道具(`probes/`)

どれも `swiftc <ファイル> -o <scratchpad>/<名前>` でビルドして使う。実行するターミナルにアクセシビリティの許可が要る。

- `ax-items.swift`: メニューバーの項目を Accessibility API(各アプリの `AXExtrasMenuBar` の子)で列挙し、x 順に「x+幅 アプリ名」で出す。
  座標はそのとき AX が返すディスプレイのもの(内蔵か外部かは測るたびに変わることがあるので、x の範囲で判断する)。
  **macOS 27 で `isAllowed` をオフにしたアプリは、AX では消えた後も古い位置で出続ける。** 消えたかは、その左の項目が
  幅の分だけ右へ詰まったかで判断する
- `press-icon.swift`: 常駐中の menubar-tidy のアイコンに `AXPress` を送り、クリックと同じく表示と非表示を切り替える
- 区切りの長さを振る試験(macOS 26 以前の方式を調べるとき): `menubar-tidy.swift` の `collapsedLength` を
  `CGFloat(Double(ProcessInfo.processInfo.environment["MBT_LEN"] ?? "") ?? 10_000)` に置き換えた写しを、
  **実行ファイル名を `menubar-tidy` のまま**(設定の領域と autosave の位置を共有するため)別の場所にビルドする。
  `launchctl bootout gui/$(id -u)/local.menubar-tidy` で常駐を止めてから `MBT_LEN=<長さ>` で起動し、`ax-items` で測る。
  終わったら `launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/local.menubar-tidy.plist` で常駐を戻す
