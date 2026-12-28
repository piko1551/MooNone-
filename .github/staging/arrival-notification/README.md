# Arrival notification staging candidate — DO NOT DEPLOY

This branch is a non-production integration candidate based on main 58319f8cd95bcd8231fc620faae72a0bed7dae84. It adds the customer arrival panel, cast arrival tab and admin list to the existing pages. Existing SMS confirmation and pricing logic is left unchanged. The existing SMS-generated private booking URL provides access to the new panel. No SMS is sent by arrival itself.

The root files retain their original deployment configuration for later review; **do not publish, open against the production API, or merge this branch yet**. Tests below substitute the network and use synthetic data. For real integrated browser testing, use the isolated Supabase project only and a separately configured test site with a synthetic phone number. The production project was not changed.

## Verified 2026-12-28
- Isolated DB `lypwrpfzlmxpsfhryrvh`: ran `03_isolated_tests.sql`, which rolls back synthetic data; explicit PASS for customer/cast separation, role checks, duplicate arrival/acknowledgment, reassignment, reschedule, cancellation, inactive cast, expired/invalid tokens, and direct table denial.
- `node .github/staging/arrival-notification/tests/ui-logic.mjs`: PASS (DOM test double).
- `node .github/staging/arrival-notification/tests/site-integration.mjs`: PASS (actual customer-booking module, mocked DOM/network; confirmation SMS draft and URL, cast RPC, arrival, duplicate click, acknowledgment, cancellation SMS draft). No live SMS.
- `git diff --check` and `node --check` passed.
- GitHub Actions runs `ui.cjs` on a standard public-repository runner with fully mocked responses. First run reached customer/cast acknowledgment then timed out on the manager fixture; UTF-8 encoding corrected and rerun requested. See [rerun](https://github.com/piko1551/MooNone-/actions/runs/52273173186) for actual final status.
- **Real isolated HTTP API smoke test: PASS**. Temporarily created two synthetic casts and two synthetic bookings in the isolated DB with random expiring tokens; used copies of the actual customer page module and cast RPC adapter with an isolated-only config. Actual HTTP requests verified customer summary, arrival availability, arrival click/double-click, per-cast separation, other-cast acknowledgment rejected (HTTP 400), assigned-cast acknowledgment and customer status updated. No production requests or SMS; checked cleanup returned 0 remaining test reservations/casts.
- `tests/actual-isolated-api.mjs` is the smoke test source. To reproduce, copy the test alongside `cast-shift.mjs`, `customer-booking.mjs`, `customer-arrival.mjs`, `booking-link.mjs`, and `customer-booking.html` in a temporary directory. Provide private `runtime.json` with `origin` (isolated URL), `key` (isolated publishable key), `id` (unique synthetic prefix), `a,b` (cast tokens), and `c,d` (customer tokens); create a matching isolated-only `release-config.mjs`. Generate synthetic fixtures following the test SQL, commit them only in the isolated DB for HTTP access, and always clean them up. Do not commit runtime.json or any token.
- Existing `cast_shift_summary` RPC is absent in the isolated DB. The arrival RPC and actual cast adapter passed, but the whole existing cast portal is not yet verified with this DB; restore its existing dependencies in isolation before a complete integration test.

## Remaining gates
1. Full browser regression and isolated DB-connected separate-device test (including active admin login).
2. iPhone Safari and existing SMS shortcut confirmation, using synthetic test records and no paid service.
3. Review production schema compatibility and release/rollback plan before any merge/deploy. Do not run the staging fixture SQL in production. No actual SMS delivery or push notification is verified. Cast views poll while open, not lock-screen push.
