# Kaidō Fleet design rules

For the manager dashboard (web) and the driver app (iOS). Based on the SmartHR and freee design specs
(design-refs-jp) and Impeccable's craft floor. Goal: an ops tool a Japanese office uses all day,
calm and dense, with nothing that reads as generated.

## Type
- Web: system stack (-apple-system, Hiragino Sans, BIZ UDPGothic, Yu Gothic UI, Meiryo). No web fonts.
- App: San Francisco + Hiragino via the system; Dynamic Type scaling on every size.
- Steps (web): page title 24/700, section 16/700, body 14/400, small 12-13. Line height 1.5 body, 1.25 headings. Letter spacing 0.
- Numbers: tabular figures in tables and times only. No giant "hero" numbers; a figure is as big as the sentence it sits in.
- No kicker or eyebrow lines above titles. No monospace outside data.

## Colour
- Warm stone neutrals, never pure grey or pure black text: text #23221e / #edece9, muted #6b6862 / #a3a09a.
- One ground: the page and sidebar share it; panels (white / #151514) sit on it with a 1px border. No card inside a card.
- Van colours carry the map; amber means "needs a person" (warnings, speeding); green means done. No red.

## Space
- 8px scale: 4, 8, 16, 24, 32, 40. More space above a heading than below it.

## Components
- Buttons 6px radius, 600 weight; one primary per area.
- App: native large titles on top-level tabs (same spot, collapse on scroll), system sheets, 44pt targets.
- Map: one solid line per van; small pins without text (numbered visits, depot, amber gauge for speeding, P for stops);
  times and names live in the timeline bar, never on the map.
- Add forms (車両, 検知器, 招待, 安全運転管理者) open in a dialog from a button in the page or section header; the list comes first.
- Status columns show only exceptions (ロック中, 無効, 位置情報オフ); a normal row leaves the cell empty.
