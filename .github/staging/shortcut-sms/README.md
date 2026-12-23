# iPhone SMS automation — staging only

First stage: auto-confirm an existing 30-minute hold after a verified shop device receives the reservation request. This is not deployed. The current production reservation flow is unchanged.

POST /rest/v1/rpc/shortcut_confirm_received_sms (on the intended staging project)
Headers: apikey: the staging project's public anon key; Content-Type: application/json.
JSON fields: message (received SMS content), sender (SMS sender telephone), device_key (random key issued by an authenticated administrator in the staging DB). Never use a Supabase service-role key on the phone and never copy the device key into screenshots or GitHub.
 
The DB matches a random confirmation code to an active hold, validates the sender, checks overlap and the shift, and consumes the code once. SMS content is not authoritative for price/time. Default disabled. Invalid messages fall back to manual handling. A separate production review, actual-schema integration test, and locked-iPhone test are required before enabling. The fixture uses synthetic data; no live customer info is used.

Next stage: issue the private booking link and return a confirmation-SMS draft, then test sending without prompts; cancellation and change are separate and both use a one-hour cutoff. Do not use this isolated candidate for real bookings.
