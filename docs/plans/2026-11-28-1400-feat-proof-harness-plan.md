---
title: Proof Harness - Plan
type: feat
date: 2026-11-28
topic: proof-harness
artifact_contract: ce-unified-plan/v1
product_contract_source: ce-plan-bootstrap
execution: code
---

# Proof Harness - Plan

## Goal Capsule

- **Objective:** Every headline claim about an InstantRecord iOS app is proven by a scripted scenario that anyone can run again, and a generated table says what passed, where, and what did not run.
- **Means:** Two small Rails apps and their XCUITests kept in `native/ios/proof`, a Ruby runner behind `bundle exec rake native:prove`, and GitHub Actions workflows.
- **Execution profile:** Branch `feat/proof-harness` from `282d47c`. Commits only: no push, no merge, no pull request. The real device is never signed for or used.
- **Stop conditions:** A build lock that cannot be had, or a product bug that is not small. The bug is then listed, and its scenario is recorded as failed.

---

## Product Contract

### Summary

Earlier work on the iOS side was proven by throwaway apps that were then deleted. This keeps the apps and the scenarios, runs them with one command, and publishes what happened.

### Requirements

- R1. `bundle exec rake native:prove` runs every scenario. `bundle exec rake "native:prove[hybrid]"` runs the named ones (several are separated by spaces), and `native:prove:list` names them.
- R2. The runner makes its own working copy, simulator and SQLite server, and removes or stops each of them, also after a failure or Control-C. It leaves every other simulator alone.
- R3. Scenarios: `hybrid` (tabs, bar, menu, form and Back, segments, toast, confirm, links between pages, Ruby screens, SwiftUI views, sheets), `gallery` on iPhone, iPad and iPhone Duo, `mac`, `compiled` (no server: page, form write, kill and relaunch, styles), `release`, `broken_release` (refused, and rolled back), `standalone`, `accounts`, `widgets`.
- R4. `standalone` uses a model that is not Syncable and reports whether it keeps an outbox.
- R5. A development team (`TEAM=`) and a device (`DEVICE=`) run a scenario on an attached iPhone. Never used here.
- R6. `docs/ios/proof.md` is written from recorded results: scenario, check, device, OS, date, commit, and pass, fail or not run with the reason. It says when a commit had uncommitted changes. A scenario that has never run is in the table as not run.
- R7. Workflows: gem tests on Ruby 3.3 and 3.4, demo tests with Postgres, node tests, `swift test` and an iOS Simulator build, and a scheduled or manual job for the scenarios that need no toolchain.
- R8. A scenario that needs the toolchain is not run, with that reason, where there is none. It is never counted as passed.

### Scope Boundaries

- Not built: retries. A flaky scenario is seen as failed.
- Not built: a hosted history of results. The table is the last run of each check.
- Not done: signing or using a real iPhone, pushing the workflows.
- Product bugs are fixed only when small and clear, each in a commit with a test. The rest are listed.

---

## Planning Contract

### Key Technical Decisions

- KTD1. **The apps are kept, and Xcode projects are generated each run.** A run copies `native/ios/proof/apps/<app>` to `tmp/proof/<app>`, which holds the kept Swift and UI tests in `native/ios/<Name>`, and runs the real generator there. The project lists the Swift files it finds, so they must be there first. No project file is committed. A run in which a listed check never ran is a failure.
- KTD2. **`Shop` proves the hybrid flows with no toolchain.** Its Ruby screens are asked of Rails through `HTTPEngine`, as `-dev YES` does, and it links no library. It is generated with `--hybrid` alone, with a kept `ShopApp.swift` that makes the `AppHost`, and its server sets `native_dev`. `standalone` keeps the generated app file, so that file is under test. The same flows with the library are what `compiled` and the others add. The table says which engine drew the screens.
- KTD3. **SQLite and Puma.** The fixture apps need no Postgres.
- KTD4. **A test reaches outside the simulator through a signal file,** as `native/ios/ui-test.sh` does: stop or start the server, publish a release, or damage a file. It works only where the simulator shares the Mac's disk, so a scenario that needs it is not run on a device.
- KTD5. **Results come from `xcresulttool`,** one row for each test method, and are kept in `native/ios/proof/results.json`. A scenario whose build or setup failed records its checks as failed with the reason.
- KTD6. **One compile for each app,** under a lock file (`/tmp/ir-compile.lock`, `PROOF_LOCK` to change it), reused while the sources' digest is unchanged.
- KTD7. **A release is the same app compiled with another word on its page.** The broken one is that release with damaged WebAssembly, damaged before it is signed, taken after a good one: a first release that cannot start is put off and not refused, and a later one is refused after 45 seconds. Rollback needs a release that passed its trial and has not yet been seen to open (`opening`), so its files are damaged between the two. The review of this plan found that a page whose WebAssembly does not start may still count as seen. The scenario asserts what the guide says, and fails if it is so.
- KTD8. **The Mac app is proven by its own requests:** built, started, and seen by the server with a macOS user agent while its process is alive. A UI test on the Mac needs Accessibility permission, which a script should not ask for.
- KTD9. **Actions are pinned by SHA only where the tag was resolved with the GitHub API.**

### High-Level Technical Design

```mermaid
flowchart LR
  R[rake native:prove] --> P[runner]
  A[kept apps] -->|copy| W[tmp/proof]
  P --> G[generator] --> W
  P --> C[compile, under the lock] --> W
  P --> S[Puma and SQLite]
  P --> X[xcodebuild test]
  X <-->|signal file| P
  X --> B[xcresult] --> J[results.json] --> D[docs/ios/proof.md]
```

### Assumptions

- Publishing the results file in git is wanted, since the table names commits.
- The scheduled job runs what needs no toolchain, weekly.
- A partial run changes only its own rows.

### Risks

- The simulator is slow and shared. Waits are generous, and a failure is reported and not retried.
- GitHub's macOS image may have no Xcode 27. The workflow cannot be verified without a push.

---

## Implementation Units

### U1. Runner and table

- **Requirements:** R1, R2, R5, R6, R8. **Files:** `native/ios/proof/lib/*.rb`, `native/ios/proof/README.md`, `Rakefile`, `test/native_proof_test.rb`.
- **Test scenarios:** an unknown name is an error that lists the names; results merge by check and device; the table shows a never-run check as not run; a toolchain scenario with no toolchain records not run with the reason; a dirty tree is marked; a test that fails is never recorded as passed; `docs/ios/proof.md` is what `results.json` renders to; a real device is refused for scenarios that need the signal file.
- **Verification:** `bundle exec rake test`.

### U2. Shop, hybrid flows, gallery and Mac

- **Requirements:** R3. **Dependencies:** U1. **Files:** `native/ios/proof/apps/shop/**`.
- **Test expectation:** the XCUITests are the tests.
- **Verification:** `rake "native:prove[hybrid gallery mac]"` in the simulator.

### U3. Compiled scenarios

- **Requirements:** R3, R8. **Dependencies:** U2. **Files:** `native/ios/proof/apps/shop/**`.
- **Approach:** with no server ever seen the app has one tab, at `/`, so the compiled root page holds the form. The build keeps Xcode's simulator signing, which is what gives it the App Group.
- **Verification:** `rake "native:prove[compiled accounts widgets release broken_release]"`.

### U4. Standalone

- **Requirements:** R3, R4. **Files:** `native/ios/proof/apps/standalone/**`.
- **Verification:** `rake "native:prove[standalone]"`, and the outbox read from the phone's SQLite file.

### U5. Workflows

- **Requirements:** R7. **Files:** `.github/workflows/ci.yml`, `.github/workflows/proof.yml`.
- **Verification:** YAML parsed and checked, and each command run locally.

### U6. Docs

- **Files:** `docs/ios/proof.md` (generated), `docs/ios/README.md`, `CHANGELOG.md`.

---

## Verification Contract

- `bundle exec rake test`, on Ruby 3.3 and 3.4.
- `swift test`, and an iOS Simulator build of the package.
- `node --test compiled/web/src/*.test.js`, and the demo's tests if its files changed.
- Each scenario run here, with its result in the table as it came out.

## Definition of Done

- Every scenario has a row, and no row claims more than was run.
- Nothing of the run is left: no simulator, server, process or file outside `tmp`.
- Product bugs found are fixed as R-scope allows, or listed in the report.
