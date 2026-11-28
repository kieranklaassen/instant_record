# Motion in Ruby screens: what building it corrected

Date: 2026-11-28. Plan: `docs/plans/2026-11-28-1400-feat-ruby-motion-gestures-plan.md`. Seen on iOS 26.2 in the simulator.

## What was believed and was wrong

- **`onGeometryChange` inside an `.offset` reports where the layout put the view.** `frame(in: .named(...))` includes the transforms of what stands around it. `DragOrder` worked its offset out from a frame read inside that offset, so each moved the other without end, and the main thread hung. Unit tests and drawing to an image said nothing. Read the frame outside the offset. Only a drag in the simulator showed it.
- **An `.animation(value:)` on the child animates its going.** What has gone carries nothing. The container has to be keyed on what it holds.
- **A screen that names its zoom is in time.** Its description comes after the push has begun. The link has to say it.
- **A style on an element wins over its default.** Of two, SwiftUI takes the inner. `text` left named styles alone and `image` did not, so `styled("color")` on an image did nothing.

## How to look

A UI test that waits for the app to be idle hangs for 60 seconds at a `phases` loop, which is no fault, and longer at a layout that never settles, which is. `sample` the process: the second has `NodeView.body` on the main thread in every stack.
