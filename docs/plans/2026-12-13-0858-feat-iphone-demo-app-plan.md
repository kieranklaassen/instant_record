---
title: The Demo Site as One iPhone App - Plan
type: feat
date: 2026-12-13
topic: iphone-demo-app
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
---

# The Demo Site as One iPhone App - Plan

## Goal Capsule

- **Objective:** Someone with an iPhone can open one app and use what instant-record.kieranklaassen.com shows: Todo, Chat, Inbox, Assistant and Auth, each with native controls, each drawn from the phone so that what is on it and what is written show with no network, each in step with the website.
- **Means:** More Ruby screens in `demo/app/screens`, drawn by the app that already draws the Inbox (KTD1, KTD2).
- **Authority:** This plan, then `AGENTS.md`, then `docs/ios`. The website's pages settle what a demo says and does.
- **Execution profile:** One branch, landed the way `AGENTS.md` says: tests on the merged result, a merge commit to `main`, no pull request.
- **Stop conditions:** The sync protocol or a migration has to change. The library does not build on `main`, and the break takes more than a small fix in `lib/instant_record/compiler`.

---

## Product Contract

### Summary

The iPhone app opens on the demos instead of on one inbox. Four demos that had no native screens get them. The Inbox stays as it is and is reached from the list. Ship v2 and Console are links to the website.

### Problem Frame

The site makes its case in a browser. The gem also compiles the same models and screens to an iPhone app, and the only thing that shows it is the Inbox. A visitor who asks what their own app would be like as a native one has one example, of the most special kind: a partitioned database and two hand-written SwiftUI views. Todo, Chat, Assistant and Auth show the ordinary case, a model and a screen, and they are the demos people try first.

### Requirements

**The app**

- R1. The app opens on a screen that lists the demos by the website's names and says what each shows.
- R2. Todo, Chat, Assistant and Auth open over that screen, and Back returns to it. The Inbox opens as a chosen teammate and inbox, and leads back to the list.
- R3. Ship v2 and Console are listed as links that open the website in the browser, and say so before they are tapped.
- R4. Every screen draws from the phone's own database. A write shows at once, with or without a network, and goes out when there is one.
- R5. A write the server has not taken yet, or has sent back, says so beside its record.

**Todo**

- R6. Issues are added, ticked, unticked and deleted. Open and done are counted. Titling one "reject me" shows the server's refusal and lets the person amend it.

**Chat**

- R7. Channels and direct messages are listed. A conversation shows its newest messages at the bottom and loads older ones when the reader scrolls up.
- R8. A message can be sent, and replied to in a thread. Replies from the demo's people arrive without a refresh.

**Assistant**

- R9. Saved chats are listed, with a way to start one. A question is kept the moment it is asked, and its answer arrives on the same record. Answers show paragraphs, lists and code as the website does.
- R10. A person's chats are private to their phone. The three example chats reach everyone.

**Auth**

- R11. A person signs in as Ada, Ben or Cleo, and that person's notes arrive. Signing out takes them off the phone.
- R12. The session is the server's own cookie session. The screen shows who is signed in, the role, and how many notes the server has against how many this session may be sent.
- R13. A note can be written with an audience, and any listed note can be deleted. Deleting another person's note goes, is refused, and comes back.
- R14. The sign-in outlives a restart of the app.

**Keeping what works**

- R15. The Inbox's behaviour, its saved databases and its launch arguments keep working.

### Key Flows

- F1. Open the app, tap Todo, add an issue offline, see it waiting, go online, see the mark go.
- F2. Open Chat, open a channel, scroll up past the first 50 messages, come back, send a message, see an answer, open its thread and reply.
- F3. Open Auth, sign in as Ada, see the admins' notes, sign out, see only the public one.
- F4. Open the Inbox as Maya in Support, then return to the demos from its menu.

### Acceptance Examples

- AE1. Covers R6. "reject me" is listed at once. After a sync it leaves the list, because the server never had it, and the app's notice says why and offers to change the title and send it again. A refused change to an issue that exists says so in its row, with Amend, Retry and Let go.
- AE2. Covers R11. Signed in as Ben, "Ada's draft" and "Payroll runs on the 28th" are nowhere in the phone's database.
- AE3. Covers R10. A question asked on one phone is not in what another phone is sent.
- AE4. Covers R13. Ben deletes "Welcome". It leaves the list, and is back after the sync.

### Scope Boundaries

**Not in this work**

- Ship v2 and Console as native screens. The first migrates the database of a browser tab while it runs, and the second evaluates typed Ruby, which a compiled app cannot.
- Answers from a model on the phone. The website offers one in some browsers. Every question goes to Rails here.
- Auth's two proof buttons, the Chat demo's reset, and the receipts page.
- An App Store or TestFlight build, and any change to the deployed site.

**Considered and not built**

- A second app beside the Inbox. Two apps would carry the same library and the same screens. Evidence for one would be a wish to ship the Inbox alone.
- A line of our own that says the app is offline or has changes waiting. `AppView` already draws one over every screen.
- A busy state on the sign-in buttons. The answer takes one round trip, a second tap waits for the first, and a failure is said. Evidence for one would be a sign-in seen to take longer.

#### Deferred to Follow-Up Work

- Renaming `native/ios/Inbox`, its target and its bundle id, now that it is every demo's app.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **The Inbox app grows; there is no second one.** Folder, target and bundle id stay, since the installed app, the install script, the UI test script and the docs name them. The name under the icon becomes InstantRecord. Governs R1, R15.
- KTD2. **Screens are stock elements in Ruby.** No new SwiftUI view unless a stock element cannot do what a requirement says. The Inbox already shows the mixed way, and these show the plain one.
- KTD3. **Two kinds of database.** A partitioned sync session is sent one model, so each teammate's inbox keeps its own file. Todo, Chat, Assistant and Auth share one unpartitioned file, `demos.sqlite3`, which makes Back between them free. The app opens a file for the first screen only, so the Inbox is opened with `replace:` and the others with `link:`. Governs R2, R4, R15.
- KTD4. **Who is asking is said by the app and not by the screens.** The shared database's requests carry a visitor id made once per install (`X-Instant-Record-Scope`), which is what `sync_scope :visitor_id` reads, and the session cookie. An inbox's requests carry neither: a session there would change the server's idea of who asks and reset that inbox, with its unsent replies. Governs R10, R12, R15.
- KTD5. **Sign-in is two native capabilities the app registers**, `session.sign_in` and `session.sign_out`, with `session.show` for what the server sees. They talk to `/auth/session`, keep the cookie in the keychain and add it to later requests themselves. `URLSession` handles no cookies, on any request: the package's two sessions each hold a jar of their own, which would go on sending the cookie of a person who signed out. The event stream that is open when the person changes is asked again as the new one, which needs a public method on `AppHost`. The answer reaches the screen's `perform`, which writes it to the phone's key-value store so it can be drawn offline. Governs R11, R12, R14.
- KTD10. **After a reset the app syncs again at once, and keeps its file.** A changed person takes two passes: the server answers the first with a reset, which empties the notes, and the second starts over from a bootstrap. `AppHost` plans no second pass today, so the list would stay empty until a tap. And that bootstrap may today be taken as a prebuilt database, which replaces the whole file, with the refused to-dos and kept values of the other demos. A pass or an event that leaves a synced database without a bootstrap asks for another pass, and the library's sync plan says that the file was reset, so that only a file that never synced is replaced. Governs R11, R15.
- KTD6. **A bearer token goes only with the member it was made for.** Today it goes with every request. With a shared database and a menu of teammates, a token for Maya would be sent as Jo and refused. Governs R15.
- KTD7. **Shared words live in plain objects.** `assistant_blocks` and the audience labels move out of the view helpers, to a plain object and to `AuthNote`, where both the pages and the screens call them, because a module mixed into screens loosens the compiler's types (`docs/solutions/2026-11-19-native-screens-are-typed-twice.md`). Governs R9.
- KTD8. **A new chat's id is made before it is opened.** The list hands the next chat's id to the screen it opens, and keeps that id until a chat has it, so the list draws the same from one render to the next. Governs R9.
- KTD9. **A button may open a screen.** `button` takes `link:`, `replace:`, `sheet:` and `params:`, as a menu's `item` does. Without it the way back from the Inbox is a line in a menu, since `replace:` leaves nothing to go back to, and "New chat" cannot be a toolbar button. Governs R2, R9.

### High-Level Technical Design

```mermaid
flowchart TB
  demos["demos (first screen)"]
  demos -->|link| todo
  demos -->|link| chat --> channel -->|"link, with a thread"| channel
  demos -->|link| assistant --> assistant_chat
  demos -->|link| auth
  demos -->|"replace, as a teammate"| mailbox --> thread
  mailbox -->|"replace, All demos"| demos
  demos -->|web_link| site["Ship v2, Console on the website"]
  subgraph shared["demos.sqlite3: visitor id and session cookie"]
    demos
    todo
    chat
    channel
    assistant
    assistant_chat
    auth
  end
  subgraph inbox["one file per teammate and inbox: partition and member"]
    mailbox
    thread
  end
```

### Assumptions

- "An iOS version of the site" means one app holding the demos, not one app for each. Told to the requester at the start, with no answer yet.
- A fresh app talks to the deployed site in a release build and to `localhost:3000` in a debug build, as long as the deployed server speaks this version's protocol. Where that cannot be checked, the default stays `localhost:3000` and the README says how to point it elsewhere.
- The website's words are used where they are true on a phone, and changed where they name a browser tab.

### Risks

- The demo's native build may not compile on current `main`. It was broken for a while in November. Build it before writing screens, so that a break is known to be old or new.
- Both compilers infer types from every screen, so one loose hash breaks all of them. Build after each demo's screens rather than at the end.
- The simulator is on the requester's Mac. If it cannot be reached, the app is proven on Linux by the compiled library and the Swift that could not be built is said to be unbuilt.

---

## Implementation Units

### U1. The library builds on main

- **Goal:** Know that today's demo compiles to the native library and passes its tests, before anything is added.
- **Requirements:** R15.
- **Dependencies:** None.
- **Files:** None expected; `lib/instant_record/compiler/*` only if the build is broken.
- **Approach:** Build the pinned compilers, build the Linux host, run the compiled Inbox tests.
- **Test expectation:** none -- it runs what is there.
- **Verification:** `demo/test/integration/native_inbox_test.rb` passes against the built host.

### U2. Todo and the list of demos

- **Goal:** The first screen, and the smallest demo behind it.
- **Requirements:** R1, R2, R3, R4, R5, R6.
- **Dependencies:** U1.
- **Files:** `lib/instant_record/native/screen.rb`, `sig/instant_record/native.rbs`, `native/ios/InstantRecordNative/Sources/InstantRecordNative/ScreenView.swift`, `docs/ios/ruby-screens.md`, the gem's native screen test; `demo/app/screens/demos_screen.rb`, `demo/app/screens/todo_screen.rb`, `demo/app/screens/mailbox_screen.rb`, `demo/test/screens/demos_screen_test.rb`, `demo/test/screens/todo_screen_test.rb`, `demo/test/screens/mailbox_screen_test.rb`, `demo/config/native_samples.yml`.
- **Approach:**
  1. `button` opens places (KTD9).
  2. `demos` lists the four linked demos, the Inbox with a menu of one line for each teammate and inbox `MailDirectory` allows ("Maya, Support"), and the two web links.
  3. `todo` lists open issues, then done ones, with a field pinned under them. The whole row ticks, and says whether it is done in words VoiceOver reads. Under the list stands the website's hint about "reject me".
  4. `mailbox` gets a button of its own, Demos, that leads back.
  5. An empty list says so. This holds for every list in U3 to U5. The first sync, the offline line and the count of waiting changes are `AppView`'s, as they are for the Inbox.
- **Patterns to follow:** `mailbox_screen.rb` for `write_statuses` read once for a list.
- **Test scenarios:**
  - The home screen names every demo on the website's home page, and each link names a screen that exists.
  - The Inbox's menu offers each teammate only the inboxes they may open.
  - Adding a title creates an open issue; a blank one creates none.
  - Ticking an open issue finishes it, ticking again opens it, and an unknown id does nothing.
  - A render asks the same number of queries with 2 issues as with 20.
- **Verification:** The screens' tests pass, and the built host renders both.

### U3. Chat

- **Goal:** Channels, a conversation and a thread.
- **Requirements:** R4, R5, R7, R8.
- **Dependencies:** U2.
- **Files:** `demo/app/screens/chat_screen.rb`, `demo/app/screens/channel_screen.rb`, tests beside them in `demo/test/screens/`, `demo/config/native_samples.yml`.
- **Approach:** One screen draws a channel and, with a `thread`, one message and its replies, as the website's page does with `?thread=`. The conversation scrolls from the bottom. `more` stands above its oldest message, with the channel as the page's partition. The server counts and pages every message of a channel, replies included, so the phone does too: it assumes older ones when it holds 50 of any kind, and asks below the oldest it holds of any kind. The phone shows what it holds and the server shows its first 50, as the mailbox does. Names are read once per render.
- **Test scenarios:**
  - Messages read oldest first, replies are left out of the conversation and counted under their parent.
  - A message is written as the visitor, into the open channel, and a blank one is not written.
  - A reply is written under its parent. A parent from another channel, or one that is itself a reply, is refused.
  - A direct message is titled with the other person's name.
  - Opening a channel that does not exist says so and takes no message.
  - With thread replies among the newest 50, older messages are still offered, and the page is asked for below the oldest message held, reply or not.
- **Verification:** The built host pages through a channel of more than 50 messages and sends a message that reaches Rails.

### U4. Assistant

- **Goal:** Chats, a conversation, and answers drawn as the website draws them.
- **Requirements:** R4, R5, R9, R10.
- **Dependencies:** U2.
- **Files:** `demo/app/screens/assistant_screen.rb`, `demo/app/screens/assistant_chat_screen.rb`, `demo/app/models/assistant/reply_blocks.rb`, `demo/app/helpers/application_helper.rb`, tests in `demo/test/screens/`, `demo/config/native_samples.yml`.
- **Approach:** KTD7 and KTD8. A turn the server has not taken says it waits to be sent, one it has taken says it waits for Rails, and a refused one carries its standing. The three starters are buttons on an empty chat.
- **Test scenarios:**
  - The first question makes the chat, titled with its first 80 characters, and the turn. A second adds a turn only.
  - A starter asks its own words.
  - A reply with a paragraph, both kinds of list and fenced code gives one element for each, in order.
  - The next chat's id is the same across renders until a chat has it.
- **Verification:** On the built host, a question is answered by Rails and the answer arrives with the next sync. A host with another visitor id is not sent it.

### U5. Auth

- **Goal:** Sign-in, notes by person, and writing one.
- **Requirements:** R4, R5, R11, R12, R13.
- **Dependencies:** U2.
- **Files:** `demo/app/screens/auth_screen.rb`, `demo/app/models/auth_person.rb`, `demo/app/models/auth_note.rb`, `demo/app/helpers/auth_helper.rb`, `demo/test/screens/auth_screen_test.rb`, `demo/config/native_samples.yml`.
- **Approach:** The screen asks for `native:session.show` when it appears and keeps what comes back, so a session the server no longer knows reads as signed out. The form's owner is the person last heard of. The server decides regardless. Signing in or out with no network says that it needs one and changes nothing. The website's hint about deleting another person's note stands under the list.
- **Test scenarios:**
  - Signed out, the form is not offered and the buttons are.
  - An answer naming Ada shows her name, role and both counts. One with an `error` shows the error and changes nothing.
  - A note is written with the chosen audience and the signed-in owner.
  - Covers AE4. Any note can be deleted on the phone.
- **Verification:** Covers AE2. On the built host with Rails' own cookie, Ada's notes arrive, switching to Ben takes them away, and signing out leaves the public one.

### U6. The app

- **Goal:** The iPhone app opens on the demos, holds the session, and keeps the Inbox's arguments.
- **Requirements:** R1, R2, R10, R11, R14, R15.
- **Dependencies:** U2, U3, U4, U5.
- **Files:** `native/ios/Inbox/Inbox/InboxApp.swift`, `native/ios/Inbox/Inbox/DemoSession.swift`, `native/ios/Inbox/Inbox/Info.plist`, `native/ios/Inbox/Inbox.xcodeproj`, `native/ios/Inbox/InboxUITests/InboxUITests.swift`, `native/ios/Inbox/InboxUITests/DemosUITests.swift`, `native/ios/InstantRecordNative/Sources/InstantRecordNative/AppHost.swift` and `lib/instant_record/compiler/entry_builder.rb` with their tests, `native/ios/ui-test.sh`, `demo/db/seeds/native_ui.rb`.
- **Approach:**
  1. The first screen is `demos`, and `-screen mailbox` starts in the Inbox as before. The UI tests of the Inbox pass it.
  2. `store:` picks the file and headers by the screen (KTD3).
  3. `DemoSession` owns the visitor id, the cookie and the three capabilities (KTD4, KTD5), and prepares requests (KTD6). The stream is asked again once the kept cookie has changed and before the screen is answered.
  4. `AppHost` follows a reset with another pass, and takes no prebuilt database for a file that was reset (KTD10).
- **Test scenarios:**
  - F1 to F4 as UI tests against the script's own server, which the script stops for the offline part as it does for the Inbox.
  - Covers AE1. "reject me" is listed, then the notice gives the server's reason, and an amended title is taken.
  - Covers R11 and R15. With no restart: sign in as Ada, switch to Ben, sign out. Each sees their own notes and no one else's, and a reply left unsent in an inbox is still there.
  - A reset that arrives in a pass, and one that arrives on the stream, are each followed by a bootstrap with no tap, with no prebuilt database asked for, and what else the file holds is still there.
  - A channel of more than 100 messages loads page after page while scrolling up, and the reader keeps their place.
  - Each demo's first screen at the largest text size.
  - Covers R14. Signed in, the app is closed and opened, and is still signed in.
  - The Inbox's existing UI tests pass.
- **Verification:** The UI tests pass in the simulator and leave a picture of each screen.

### U7. Say so

- **Goal:** Someone who reads the docs finds the app as it is.
- **Requirements:** R1, R15.
- **Dependencies:** U6.
- **Files:** `native/ios/README.md`, `docs/guides/demo.md`, `docs/ios/README.md`, `README.md` where it names the Inbox as the app, `CHANGELOG.md`.
- **Test expectation:** none -- prose, held by the docs' own link test.
- **Verification:** The gem's documentation test passes.

---

## Verification Contract

| Gate | Command | When |
|---|---|---|
| The gem | `bundle exec rake test` | on the result of merging `origin/main` |
| The demo | `cd demo && bin/rails test` | same |
| The compiled library on Linux | `ruby compiled/pipeline/build_native.rb`, then the demo's native integration tests with `INSTANT_RECORD_NATIVE_HOST` | after U2, U3, U4, U5 |
| The app | `native/ios/ui-test.sh` on a Mac after `build_native.rb iphonesimulator` | after U6 |

## Definition of Done

- Every requirement is met by a test or by a run that was watched, and what did not run is named.
- The compiled library on Linux passes the Inbox's tests and the new ones.
- The app has been built for the simulator and its flows run there, or the report says it has not.
- The website's pages draw what they drew before.
- No code of an abandoned attempt is left in the diff.
