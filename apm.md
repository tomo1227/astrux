# Copilot スキル

VS Code で StarStacker を開き、Copilot Chat の入力欄で `/` を入力します。候補からスキルを選び、続けて依頼を書いて送信します。

## APM・Git

| コマンド | 説明 | 入力例 |
| --- | --- | --- |
| `/apm-usage` | APM の設定・復元・トラブル対応 | `/apm-usage 固定済みの依存を復元する手順を教えて` |
| `/git-commit` | 選んだ変更を実際にコミットする | `/git-commit 今回のドキュメント変更だけコミットして。push はしないで` |

## 日本語の技術文書

| コマンド | 説明 | 入力例 |
| --- | --- | --- |
| `/japanese-tech-writing` | 日本語の技術記事や解説の執筆・推敲 | `/japanese-tech-writing この解説の論理と段落構成を見直して` |

[`japanese-tech-writing`](.apm/skills/japanese-tech-writing/SKILL.md) は [k16shikano の Gist](https://gist.github.com/k16shikano/fd287c3133457c4fd8f5601d34aa817d/8f2d57610a73efc97d743c9b0b0ecb1002e09fa4)（Unlicense）を取り込んだローカルスキルです。フォルダ名を変える場合は、`.apm/skills/` 配下のフォルダ名と `SKILL.md` の `name:` を揃え、[`apm.yml`](./apm.yml) の `includes` 内のパスも更新してから `apm install` を実行します。

## Swift・SwiftUI

| コマンド | 説明 | 入力例 |
| --- | --- | --- |
| `/write-swift` | Swift の型設計・並行処理・テスト | `/write-swift この非同期処理のデータ競合を確認して` |
| `/swiftui-pro` | SwiftUI の API やアクセシビリティをレビュー | `/swiftui-pro TaskRow.swift の VoiceOver 対応をレビューして` |
| `/swiftui-performance-audit` | SwiftUI の描画やスクロールが遅い原因を調査 | `/swiftui-performance-audit タイムラインがカクつく原因を調べて` |
| `/swiftui-view-refactor` | SwiftUI のビューを整理 | `/swiftui-view-refactor DayWorkspace.swift の長いビューを挙動を変えずに分割して` |
| `/swiftui-iphone-duo` | iPhone Duo の画面サイズとレイアウトに対応 | `/swiftui-iphone-duo 外側・内側の画面でサイドバーを確認して` |
| `/swiftui-liquid-glass` | Liquid Glass を実装・レビュー | `/swiftui-liquid-glass ツールバーのガラス表現をレビューして` |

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
