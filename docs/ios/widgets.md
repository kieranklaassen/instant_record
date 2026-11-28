# Widgets

A home screen or lock screen widget is one short Ruby class.

```ruby
# app/screens/stock_widget_screen.rb
class StockWidgetScreen < InstantRecord::Native::Widget
  def body
    stat_tile "Stock", Product.count.to_s, note: "products", icon: "shippingbox"
    tile_opens "catalog"
  end
end
```

```sh
bin/rails generate instant_record:ios Shop --screen catalog --widgets stock,orders
bin/rails "instant_record:native[iphonesimulator]"
```

Sizes follow a colon: `--widgets stock:small+accessoryCircular,orders`. Without them a widget is small, medium and large. The sizes are `small`, `medium`, `large`, `extraLarge`, `accessoryCircular`, `accessoryRectangular` and `accessoryInline`, the last three on the lock screen. Run the generator again, with all its options and `--force`, after adding one. In an app made before its widgets, add one line to `ShopApp.swift`, before `host.start()` (`app.widgets` and `app.start()` in a hybrid app with Ruby screens):

```swift
host.widgets = appWidgets
```

It leaves the entitlements Xcode keeps and your `WidgetLinks.swift` as they are. If the app had an entitlements file before, add the App Group in Xcode.

An app can have 80 widgets.

## How it works

A widget is drawn by another process, with about 30 MB, no Ruby and no database. So the app draws ahead. After its data changes it renders each widget once for every size, and writes the JSON to a folder the two share, an App Group. The extension the generator writes reads that file and draws it. Nothing in it is yours to write.

- Changes within two seconds are drawn as one, and when the app leaves the front.
- iOS is told only when the JSON is another than it was, because it limits how often a widget is drawn again.
- A widget shows what the app last drew. While the app is not running nothing changes, apart from `countdown` and `count_up`, which iOS keeps going.
- A widget that raises, or is over 128 KB, keeps its last good snapshot and is written to the log. Another account's database empties them all. After signing out, call `host.clearWidgets()` (`app.clearWidgets()` in a hybrid app).
- Snapshots can be read while the phone is locked, as the lock screen needs. Mark what should not be seen there with `.styled("private")`.
- A hybrid app with no Ruby screens has nothing to draw its widgets. It can write a snapshot itself: `appWidgets.snapshots.write(json, widget: "stock", size: .small)`.

## The gallery

Each takes strings, and draws what fits the size. Rows are one string with a line for each, `"Tea=3\nMilk=5"`: what follows the last `=` is the value. Most also take `color:`.

| Layout | One line of Ruby |
|---|---|
| Stat | `stat_tile "Stock", "128", note: "products", icon: "shippingbox"` |
| Trend chart | `trend_tile "Sales", "$1,204", "Mon=3\nTue=5\nWed=9"` |
| Progress ring | `ring_tile "Read", "72"` |
| List | `list_tile "Orders", "Tea=3\nMilk=5", icon: "cart"` |
| Countdown | `countdown_tile "Launch", launch.utc.iso8601` |
| Quote | `quote_tile "Less, but better.", author: "Dieter Rams"` |
| Weather | `weather_tile "Utrecht", "12°", "Cloudy", high: "14°", low: "7°", hours: "14=12°\n15=11°"` |
| Next event | `event_tile "Standup", meeting.utc.iso8601, place: "Room 2"` |
| Streak | `streak_tile "Days in a row", "5", days: "1101111"` |
| Checklist | `checklist_tile "Today", "Milk=done\nTea="` |
| Two stats | `two_stat_tile "In", "12", "Out", "7"` |
| Leaderboard | `leaderboard_tile "Top", "Rae=120\nSam=90"` |
| Profile | `profile_tile "Rae Stone", role: "Support", note: "On call"` |
| Battery | `battery_tile "Phone", "64"` |
| Pie | `pie_tile "Spent", "Rent=900\nFood=400"` |
| Timer | `timer_tile "Focus", started.utc.iso8601` |
| Progress bars | `bars_tile "Habits", "Read=40\nWrite=70"` |
| Month | `month_tile "November", days: "30", starts: "6", today: "28", marked: "3,12"` |
| Goal | `goal_tile "Saved", "450", "1000", unit: "euro"` |
| Ticker | `ticker_tile "TEA", "41.20", "-1.3%", points: "1=40\n2=43"` |
| Status board | `status_tile "Systems", "API=ok\nMail=slow\nJobs=down"` |
| Big number | `number_tile "42", label: "unread"` |
| Link | `link_tile "New order", "page:/orders/new"` |
| Table | `table_tile "Hours", "Day", "Open", "Mon=8:00\nTue=9:30"` |

These are 24 layouts, not a hundred, and they make more than a hundred widgets. Each comes in 7 sizes, so there are 168 ways for one to look. And a widget is a layout with data in it: `stat_tile` is stock, sales, unread mail or open tickets, each a file of its own. Two layouts for each of ten models in three sizes are sixty entries in the widget picker's carousel, from twenty short files.

## Your own

A widget is a screen, so use its elements, with or without a layout's parts (`tile_frame`, `tile_head`, `tile_value`, `tile_note`, `tile_chart`, `tile_rows`):

```ruby
def body
  tile_backdrop "indigo purple"
  tile_frame do
    tile_head "Orders", "cart", "white"
    Order.open.limit(tile_room).each do |order|
      row link: "order", params: { "id" => order.id.to_s } do
        text order.name, lines: 1
      end
    end
  end
end
```

`tile_size` is the size being drawn, `wide_tile?` and `lock_screen_tile?` tell them apart, and `tile_room` is how many lines fit.

What can be drawn: `text`, `date`, `image`, `stack`, `spacer`, `divider`, `row`, `grid`, `layers`, `card`, `group_box`, `labeled`, `labeled_value`, `gauge`, `progress`, `chart`, `countdown`, `count_up`, `data_table`, `shape_view`, `gradient`, `first_that_fits`, and `avatar_image` as initials. Anything else draws nothing: a widget has no controls, no pictures from the web and no SwiftUI views of yours. `styled` works, apart from gestures, buttons, lists, animation and glass.

A widget is not told who is looking: it has no params but its size. What it needs it reads from the database.

## Where a tap leads

`tile_opens` takes an address as a row's `link:` does: `"product"` with `params:`, `"swift:MapView"` or `"page:/orders/1"`. In the medium and larger sizes a `row` with a `link:` leads to its own.

It travels as a URL of the app's own scheme, its bundle identifier in lower case: `com.example.shop://open?to=product&p.id=7`. Any app or page can open such a URL, so the app checks it:

List what it may open in `WidgetLinks.swift`, which is yours. It starts empty, and a tap then opens the app at its first screen:

```swift
let widgetLinks: Set<String> = ["product", "swift:MapView", "page:/orders"]
```

`page:/orders` is that page of your server and those under it. Anything not listed is ignored. A link opens a place and names no action. The screen hears of it as `perform("open", { "from" => "link" }, {})`, so change nothing there that a stranger's link should not.

## On a device

Choose your team for both targets in Xcode. It registers the App Group, `group.<bundle id>`. Without it, as in a build that is not signed, the app works and its widgets say "Open the app".

Widgets are for iPhone and iPad. A hybrid app still builds for the Mac, without them.
