# iPhone SMS automation — staging only

First stage: auto-confirm an existing 30-minute hold after a verified shop device receives the reservation request. This is not deployed. The current production reservation flow is unchanged.

POST /rest/v1/rpc/shortcut_confirm_received_sms (on the intended staging project)
Headers: apikey: the staging project's public anon key; Content-Type: application/json.
JSON fields: message (received SMS content), sender (SMS sender telephone), device_key (random key issued by an authenticated administrator in the staging DB). Never use a Supabase service-role key on the phone and never copy the device key into screenshots or GitHub.
 
The DB matches a random confirmation code to an active hold, validates the sender, checks overlap and the shift, and consumes the code once. SMS content is not authoritative for price/time. Default disabled. Invalid messages fall back to manual handling. A separate production review, actual-schema integration test, and locked-iPhone test are required before enabling. The fixture uses synthetic data; no live customer info is used.

Next stage: test iPhone sending without prompts; cancellation and change are separate and both use a one-hour cutoff. Do not use this isolated candidate for real bookings.

## Second stage: confirmation reply
A successful, fresh confirmation now returns status=confirmed, should_send=true, recipient, reply_body (includes the existing customer-page URL with a private fragment token). The reservation, hashed access token, and consumed confirmation code commit together. Only the authenticated shop device sees the plaintext reply once; a repeat request does not return a reply. Do not log SMS bodies/tokens or enable sending on other statuses. When the network fails after a commit, use manual recovery from the admin screen, not a blind resend. Exact delivery cannot be inferred from a successful RPC. No phone SMS was sent in tests.

## Third stage: cancellation
A valid private link completes cancellation without admin approval up to one hour before the scheduled start. It uses the same lock and deletion approach as the previous admin-approved flow and preserves the customer access record as approved. Settled bookings and expired/invalid links cannot be cancelled. The legacy admin route is not replaced here. For a confirmation SMS, the customer page offers a one-time notice SMS to the store (the customer must press Send); the shop iPhone can then reply automatically using the same RPC and should_send flag. No extra SMS provider. A pure web action alone cannot trigger an immediate iPhone SMS without a separate reliable notification mechanism. Actual iPhone behavior, live schema integration, and browser UI are not yet verified.

## Fourth stage: customer date/time changes
The existing change eligibility and slot checks now use one hour before both original and target start times. Existing constraints (same cast/course/price, same date for discounted reservations until coupon policy changes, 15-minute buffer, 7-day booking period) are retained. The previous slot remains if no replacement is available. When a change succeeds, the page can generate a one-time notice SMS to the store; customer must send it. Shop device reply is limited to the latest change, correct saved sender and current booking time. No external SMS API or live SMS is used; actual phone workflow and production integration are separate.
