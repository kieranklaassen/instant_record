---
title: Prefer Stimulus for InstantRecord demo JavaScript
date: 2026-07-22
category: conventions
module: demo
problem_type: convention
component: frontend_stimulus
severity: medium
applies_when:
  - "adding or changing JavaScript in the InstantRecord Slack demo"
  - "choosing between vanilla JS modules and Stimulus for demo UI behavior"
  - "wiring Turbo navigation lifecycle to client-side conversation UI"
tags:
  - stimulus
  - hotwire
  - turbo
  - rails-javascript
  - demo
  - slack
  - convention
related_components:
  - hotwire_turbo
  - rails_view
---

# Prefer Stimulus for InstantRecord demo JavaScript

## Context

InstantRecord's Swiss Slack demo needed scrollback, live morphing, and composer behavior that felt like Rails, not a hand-rolled SPA. The first cut lived in `demo/app/javascript/slack_conversation.js` (removed by this conversion): a vanilla ES module with module-level state, `turbo:load` initialization, document-level submit delegation, and an `IntersectionObserver` wired outside any framework lifecycle. That worked, but it fought Turbo Drive (the conversation root used a `data-turbo="false"` escape hatch so navigations stayed full loads) and forced manual "am I ready?" bookkeeping whenever the page was restored or morphed.

An earlier plan for the Slack demo had settled on HTML+Rails only and explicitly rejected Stimulus controllers ([docs/plans/2026-07-22-001-feat-slack-demo-multi-app-plan.md](../../plans/2026-07-22-001-feat-slack-demo-multi-app-plan.md)). After shipping windowed infinite scroll (PR #6, still on the vanilla module), the more Rails-like choice won: Stimulus for page behavior. The durable convention (as of this conversion): **use Stimulus for most demo JavaScript**.

## Guidance

Prefer Stimulus controllers for demo UI behavior—scrolling, live morph refresh, composer send, sidebar reset, assistant chat, auth session UI—rather than standalone modules that listen for `turbo:load` and manage global ready flags.

Keep InstantRecord gem / worker bridge helpers as plain JavaScript modules when they are infrastructure rather than presentation glue (for example `demo/app/javascript/controllers/history_page.js` and `demo/app/javascript/controllers/assistant_local_model.js`). Controllers call those helpers; they do not become a second ad-hoc app shell.

Pass view-owned endpoints or per-element configuration via Stimulus values (`static values = { url: String }`, as in `source_controller.js`, `auth_controller.js`, and `measure_controller.js`), while keeping purely internal scroll/timing constants (such as `LOAD_OLDER_AT_PX` in `conversation_controller.js`) next to the controller logic that uses them.

Wire the page with Hotwire idioms:

- `data-controller` on the root element
- Targets for panes, scrollers, message lists, and server-rendered slots (`pane`, `scroller`, `list`, `sentinel`, `threadPanel`, `threadList`)
- Window, scroll, click, and form actions for sync, scrollback, fragment navigation, and send
- A sibling `reset` controller on the sidebar form so morph-replaced sidebars reconnect automatically

Keep ephemeral layout slots server-rendered where injecting them in `connect()` would cause layout shift (the history sentinel is rendered in `demo/app/views/slack/channels/_pane.html.erb` and updated in place), and use `connect`/`disconnect` for lifecycle bookkeeping and cleanup across visits so cached or morphed DOM does not leak stale state. Drop `data-turbo="false"` escapes once controllers reconnect cleanly.

Remove the importmap pin for a one-off module once behavior lives under `demo/app/javascript/controllers/`; `pin_all_from "app/javascript/controllers", under: "controllers"` is enough ([demo/config/importmap.rb](../../../demo/config/importmap.rb)).

## Why This Matters

Rails-like front ends stay declarative at the HTML boundary. When scroll, fragment navigation, and sync logic live in Stimulus, controllers connect and disconnect cleanly across navigation and live morphs, and there is no parallel init path (`turbo:load` + manual flags) that drifts out of sync with the DOM. The split—Stimulus for page behavior, plain JS for worker/gem bridges—keeps Hotwire conventions without forcing every InstantRecord transport helper into a controller.

## When to Apply

- Adding or changing JavaScript in the InstantRecord demo apps
- Choosing between a vanilla JS module and Stimulus for demo UI behavior
- Wiring navigation and live-morph lifecycle to client-side UI
- Attaching listeners, timers, or fetch lifecycles that must clean up on leave
- Passing view-owned URLs or configuration from ERB to JS

Do not force Stimulus onto low-level InstantRecord worker messaging or gem client code that has no natural controller element.

## Examples

**Before — vanilla module.** The historical (pre-conversion, removed) file `demo/app/javascript/slack_conversation.js` held page size and state at module scope, initialized on `turbo:load`, delegated form submits from `document`, and owned an `IntersectionObserver` without Stimulus connect/disconnect. Importmap pinned the file explicitly. The conversation root used `data-turbo="false"` so channel navigation forced a full page load and re-ran that init path.

**After — Stimulus controllers.** Conversation behavior lives in [`demo/app/javascript/controllers/conversation_controller.js`](../../../demo/app/javascript/controllers/conversation_controller.js) with targets `pane`, `scroller`, `list`, `sentinel`, `threadPanel`, and `threadList`, and actions for sync, scrollback (`scrolled` checking `scrollTop <= LOAD_OLDER_AT_PX`), fragment navigation (`navigate` / `popstate`), and composer submission (`send`). The sentinel is server-rendered in [`demo/app/views/slack/channels/_pane.html.erb`](../../../demo/app/views/slack/channels/_pane.html.erb) so the first paint reserves its height and the list never shifts; `connect` initializes scroll state and `disconnect` invalidates in-flight navigations. The show view and pane partial wire it like this:

```erb
<%# demo/app/views/slack/channels/show.html.erb %>
<div class="slack <%= "thread-open" if @thread_parent %>"
     data-instant-refresh
     data-controller="conversation"
     data-action="instant-record:records-changed@window->conversation#sync click->conversation#navigate popstate@window->conversation#popstate">
  <%= render "sidebar" %>
  <%= render "pane" %>
</div>

<%# demo/app/views/slack/channels/_pane.html.erb %>
<main class="conversation" data-conversation-target="pane">
  …
  <div class="message-scroll"
       data-conversation-target="scroller"
       data-action="scroll->conversation#scrolled">
    <% if @has_more %>
      <div class="history-sentinel" data-state="idle" data-conversation-target="sentinel"></div>
    <% end %>
    <%= render "messages" %>
  </div>
  <%= form_with … data: { action: "conversation#send" } do |f| %>
```

The messages partial exposes `data-conversation-target="list"` and cursor data attributes. Sidebar reset uses `data-controller="reset"` and `data-action="reset#submit"` so a live morph that replaces `.sidebar` gets a fresh controller instance. Importmap pins controllers via `pin_all_from "app/javascript/controllers", under: "controllers"`.

## Related

- [docs/plans/2026-07-22-001-feat-slack-demo-multi-app-plan.md](../../plans/2026-07-22-001-feat-slack-demo-multi-app-plan.md) — earlier plan rejected Stimulus; this convention supersedes that stance for demo UI JS
- Hotwire Stimulus: controllers, targets, values, actions, and connect/disconnect lifecycle
- Fragment contract in [`demo/app/views/slack/channels/_messages.html.erb`](../../../demo/app/views/slack/channels/_messages.html.erb) (list dataset cursors / `has-more`) consumed by the conversation controller
- Plain JS worker/model helpers (`demo/app/javascript/controllers/history_page.js`, `demo/app/javascript/controllers/assistant_local_model.js`) remain plain functions; presentation lifecycle stays in Stimulus
