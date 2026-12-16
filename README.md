# MOONone
メンズエステ店舗向け公式サイト・予約・店舗管理システム。
2026-12-16 時点の引き継ぎ資料。

## 構成
- index.html: お客様向けSPA、キャスト、出勤、ニュース、クーポン、求人
- reserve.js: 予約枠計算、仮押さえ、SMS起動
- admin.html: 店舗管理、予約、報酬、売上
- supabase/migrations/: 既存DBへの差分SQL（完全な初期構築SQLではない）
- supabase/audits/: 読み取り監査SQL

## 運用
現在は [GitHub Pages](https://piko1551.github.io/MooNone-/) で検証。正式公開先はmixhost予定、既存Supabaseを継続使用。iPhone中心、Supabase無料プランを基本とする。
[管理画面](https://piko1551.github.io/MooNone-/admin.html) / [Supabase](https://supabase.com/dashboard/project/zrheibaczldgsiniimgq)

## 引き継ぎ資料
- [CLAUDE.md](CLAUDE.md): AI作業ルール
- [仕様書](docs/SPECIFICATION.md)
- [検証記録](docs/VERIFICATION.md)
- [移行・バックアップ手順](docs/MIGRATION.md)

開業前。店舗・正式キャストは未確定。予約・報酬・売上のテストデータは2026-12-16に全件削除し各0件を確認。出勤・キャスト等は維持。
公開リポジトリに顧客情報、秘密鍵、DBバックアップを置かないこと。
