# Copilot スキル

VS Code で Astrux を開き、Copilot Chat の入力欄で `/` を入力します。候補からスキルを選び、続けて依頼を書いて送信します。

## APM・Git

| コマンド | 説明 | 入力例 |
| --- | --- | --- |
| `/apm-usage` | APM の設定・復元・トラブル対応 | `/apm-usage 固定済みの依存を復元する手順を教えて` |
| `/git-commit` | 選んだ変更を実際にコミットする | `/git-commit 今回のドキュメント変更だけコミットして。push はしないで` |

## 日本語の技術文書

| コマンド | 説明 | 入力例 |
| --- | --- | --- |
| `/japanese-tech-writing` | 日本語の技術記事や解説の執筆・推敲 | `/japanese-tech-writing この解説の論理と段落構成を見直して` |
| `/natural-japanese` | 翻訳調や不自然な言い回しを推敲 | `/natural-japanese この説明を自然な日本語に直して` |

[`japanese-tech-writing`](.apm/skills/japanese-tech-writing/SKILL.md) は [k16shikano の Gist](https://gist.github.com/k16shikano/fd287c3133457c4fd8f5601d34aa817d/8f2d57610a73efc97d743c9b0b0ecb1002e09fa4)（Unlicense）を取り込んだローカルスキルです。フォルダ名を変える場合は、`.apm/skills/` 配下のフォルダ名と `SKILL.md` の `name:` を揃え、[`apm.yml`](./apm.yml) の `includes` 内のパスも更新してから `apm install` を実行します。

## Swift・SwiftUI

| コマンド | 説明 | 入力例 |
| --- | --- | --- |
| `/write-swift` | Swift の型設計・並行処理・テスト | `/write-swift この非同期処理のデータ競合を確認して` |
| `/swift-concurrency` | actor 分離や `Sendable` の診断、Swift 6 への移行 | `/swift-concurrency 画像処理タスクで出る Sendable の警告を調べて` |
| `/swiftui-pro` | SwiftUI の API やアクセシビリティをレビュー | `/swiftui-pro TaskRow.swift の VoiceOver 対応をレビューして` |
| `/swiftui-performance-audit` | SwiftUI の描画やスクロールが遅い原因を調査 | `/swiftui-performance-audit タイムラインがカクつく原因を調べて` |
| `/swiftui-view-refactor` | SwiftUI のビューを整理 | `/swiftui-view-refactor DayWorkspace.swift の長いビューを挙動を変えずに分割して` |
| `/swiftui-iphone-duo` | iPhone Duo の画面サイズとレイアウトに対応 | `/swiftui-iphone-duo 外側・内側の画面でサイドバーを確認して` |
| `/swiftui-liquid-glass` | Liquid Glass を実装・レビュー | `/swiftui-liquid-glass ツールバーのガラス表現をレビューして` |

## Axiom

[Axiom](https://github.com/CharlesWiltgen/axiom) の Codex 向けスキルから Astrux に関連する7個を追加しています。プラグイン全体や、別スキルとして配布される監査コマンドは追加していません。`/swift-concurrency` は [Swift Concurrency Agent Skill](https://github.com/AvdLee/Swift-Concurrency-Agent-Skill) から追加しています。

| コマンド | 説明 | 入力例 |
| --- | --- | --- |
| `/axiom-swift` | Swift の言語機能や標準 API の使い方を確認 | `/axiom-swift このデータ型のコピーを減らす方法を調べて` |
| `/axiom-swiftui` | SwiftUI の状態管理やレイアウトを見直す | `/axiom-swiftui 画像プレビューの状態管理を見直して` |
| `/axiom-concurrency` | Swift の並行処理の設計と診断 | `/axiom-concurrency 画像処理のキャンセルが正しく伝播するか確認して` |
| `/axiom-graphics` | Metal やシェーダーの実装と診断 | `/axiom-graphics 画像合成を Metal で処理する場合の設計を比較して` |
| `/axiom-performance` | CPU やメモリのボトルネックを調査 | `/axiom-performance スタック処理中のメモリ使用量を調べて` |
| `/axiom-testing` | Swift Testing や XCTest でテストを設計 | `/axiom-testing 画像比較結果の回帰テストを設計して` |
| `/axiom-build` | Xcode のビルドや Swift Package Manager の問題を診断 | `/axiom-build Xcode のビルドエラーの原因を調べて` |

## UI・アニメーション

| コマンド | 説明 | 入力例 |
| --- | --- | --- |
| `/frontend-design` | Web ページの見た目や導線を設計 | `/frontend-design docs/index.html の見出しと導線を改善して` |
| `/ask-emil` | UI の課題に合うスキルを選ぶ | `/ask-emil メニューの開閉を自然にしたい。どのスキルが合う？` |
| `/emil-design-eng` | ボタンやメニューの操作感を磨く | `/emil-design-eng モバイルメニューの押下時の反応を見直して` |
| `/apple-design` | Apple の UI 設計原則を Web に応用 | `/apple-design Web のパネルに奥行きと一貫した動きを持たせて` |
| `/mobile-native` | スマホでの Web の使い勝手を改善 | `/mobile-native iPhone でサイトのメニューが操作しづらい原因を調べて` |
| `/break-ui` | 長文や空データで UI の崩れを検証 | `/break-ui 空の一覧と長いタイトルでレイアウトを確認して` |
| `/prototype` | UI の複数案を試作して比較 | `/prototype サイトのトップ見出しを3案試作して` |
| `/pick-ui-library` | Web UI ライブラリを選定 | `/pick-ui-library キーボード操作に対応したメニュー用ライブラリを比較して` |
| `/ask-sonner` | React の Sonner トーストを実装・調査 | `/ask-sonner 保存に失敗したときだけトーストを出したい` |
| `/learn-taste` | デザイン修正で得た判断をルール化 | `/learn-taste 今回のボタン修正から再利用できるルールをまとめて` |
| `/animate` | Web のアニメーションを実装 | `/animate Web のメニューを自然に開閉させて` |
| `/animate-expo` | React Native / Expo のアニメーションを実装 | `/animate-expo Expo のシートをスワイプで閉じられるようにして` |
| `/choreograph` | 複数の要素の動きを調整 | `/choreograph 見出しとカードが順に現れるようにして` |
| `/gestures` | ドラッグやスワイプを実装・改善 | `/gestures Web のドロワーを指に追従させて` |
| `/animation-performance` | Web アニメーションのフレーム落ちを調査 | `/animation-performance メニューを開くときのカクつきを調べて` |
| `/animation-vocabulary` | 動きの用語を調べる | `/animation-vocabulary スクロールの端で伸びて戻る動きの名前は？` |
| `/review-animations` | 既存のアニメーションをレビュー | `/review-animations モバイルメニューの開閉をレビューして。変更はしないで` |
| `/improve-animations` | 画面全体の動きを監査し、改善計画を作る | `/improve-animations サイト全体の動きを監査し、改善点を優先順にまとめて` |
| `/find-animation-opportunities` | 動きを追加すると役立つ箇所を提案 | `/find-animation-opportunities サイトで動きを足すと操作が分かりやすくなる箇所を探して` |
| `/remove-animations` | 不要なアニメーションを削除 | `/remove-animations 繰り返し操作の邪魔になるアニメーションを削除して` |
