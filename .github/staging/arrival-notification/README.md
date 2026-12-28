# Arrival notification staging candidate — DO NOT DEPLOY

This branch is a non-production integration candidate based on main 58319f8cd95bcd8231fc620faae72a0bed7dae84. It adds the customer arrival panel, cast arrival tab and admin list to the existing pages. Existing SMS confirmation and pricing logic is left unchanged. The existing SMS-generated private booking URL provides access to the new panel. No SMS is sent by arrival itself.

The root files retain their original deployment configuration for later review; **do not publish, open against the production API, or merge this branch yet**. Tests below substitute the network and use synthetic data. For real integrated browser testing, use the isolated Supabase project only and a separately configured test site with a synthetic phone number. The production project was not changed.

## Verified 2026-12-28
- Isolated DB `lypwrpfzlmxpsfhryrvh`: ran `03_isolated_tests.sql`, which rolls back synthetic data; explicit PASS for customer/cast separation, role checks, duplicate arrival/acknowledgment, reassignment, reschedule, cancellation, inactive cast, expired/invalid tokens, and direct table denial.
- `node .github/staging/arrival-notification/tests/ui-logic.mjs`: PASS (DOM test double).
- `node .github/staging/arrival-notification/tests/site-integration.mjs`: PASS (actual customer-booking module, mocked DOM/network; confirmation SMS draft and URL, cast RPC, arrival, duplicate click, acknowledgment, cancellation SMS draft). No live SMS.
- `git diff --check` and `node --check` passed.
- Full-browser Playwright test not run: the available Chromium launcher has no browser executable. `ui.cjs` is included for a future browser-equipped environment and routes requests to local files and mocks.

## Remaining gates
1. Full browser regression and isolated DB-connected separate-device test (including active admin login).
2. iPhone Safari and existing SMS shortcut confirmation, using synthetic test records and no paid service.
3. Review production schema compatibility and release/rollback plan before any merge/deploy. Do not run the staging fixture SQL in production. No actual SMS delivery or push notification is verified. Cast views poll while open, not lock-screen push.
