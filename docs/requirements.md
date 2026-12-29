# lab-booking: requirements (draft 4, 29 Dec 2026)

Requirements say what the system must do, not how. Boundaries, tables and code are yours to derive.
Changes: draft 2 added real payments and a frontend (a booking has a payment step, so there is a temporary hold). Draft 3 makes payments provider-agnostic: Razorpay first, Stripe second, both in test mode, behind one provider boundary. Draft 4 folds in decisions D1 to D30: several resources per booking, resource groups, accounts, late-payment rules and showcase deliverables.

## Scope
Bookable resources (rooms, equipment or seats) reserved for a time range, paid online. Each resource is booked whole, and one booking can cover several resources (D9). Backend HTTP API, payment provider integrations, and a web frontend.

## Actors
- Member: signs up, books, pays, cancels their own bookings.
- Admin: manages resource groups, resources and prices, can cancel and refund any booking at any time. The admin account is seeded by hand.
- Payment providers (Razorpay and Stripe, test mode): real external systems that can be slow, fail, retry and send events twice or out of order.

## Provider-agnostic payments
- PR1. The booking logic never mentions a provider by name or uses a provider's types. Providers are replaceable behind one boundary that you design.
- PR2. Razorpay is built first, end to end. Stripe is added second without changing any booking code. If adding Stripe forces a change inside booking logic, the boundary was wrong; write down what you changed and why.
- PR3. Resources are organised into resource groups, and the payment provider is configured per group (D23). All resources in one booking share a group (D24). A booking records which provider took the payment, so a refund always goes to the right one.
- PR4. A fake in-memory provider exists for tests and can be told to fail, time out, delay, duplicate or reorder events. All concurrency and failure tests run against it first.
- PR5. The same acceptance suite runs against the fake, Razorpay test mode and Stripe test mode, with the same expected outcomes.
- PR6. Provider differences are handled at the edge and never leak inward. At least these differ and you must handle them: how amounts and currencies are expressed (Razorpay works in paise, INR first), how a payment is created and confirmed on the client, how success is verified (signature checks differ), the event names and shapes, event delivery and retry behaviour, how refunds and partial refunds work, and how a payment that was authorised but not captured is treated. Read each provider's docs for these; do not assume they match.
- PR7. Currency: INR must work. The model must not assume one currency globally.
- PR8. A provider outage degrades cleanly: new holds for resources in groups that use that provider are refused with a clear message, existing bookings and the other provider keep working.

## Booking states
held (slots reserved, unpaid, expires) -> confirmed (paid) | expired (not paid in time) | cancelled. A refunded confirmed booking is cancelled with a refund attached. A booking covering several resources stays confirmed while some of them are cancelled (D10).

Required behaviour diagrams (system treated as one box; its insides are yours to design and draw).

```mermaid
stateDiagram-v2
    [*] --> held: start booking (slot free)
    held --> confirmed: paid within the hold
    held --> expired: hold timeout, no payment
    expired --> confirmed: late payment, all slots still free and not started
    held --> cancelled: member cancels the hold
    confirmed --> cancelled: cancel (refund per policy)
    expired --> [*]
    cancelled --> [*]
    confirmed --> [*]: end time passes
```

```mermaid
sequenceDiagram
    participant A as Member A
    participant B as Member B
    participant S as System
    A->>S: start booking, slot X
    B->>S: start booking, slot X (same instant)
    S-->>A: held (10 min)
    S-->>B: conflict
    Note over S: exactly one hold exists for slot X
```

```mermaid
sequenceDiagram
    participant M as Member
    participant S as System
    participant P as Provider
    M->>S: start booking
    S-->>M: held + payment details
    M->>P: pays
    P-->>M: success (client side)
    M->>S: asks status
    S-->>M: confirming
    P->>S: payment event (may be late, duplicated or out of order)
    S-->>M: confirmed
    Note over M,S: client success alone never confirms a booking
```

## Functional requirements
1. Admin creates, updates and deactivates a resource (name, capacity, description, price per slot in minor units, currency). Every resource belongs to a resource group. Capacity is information only (D9).
2. A resource has weekly opening hours, which can cross midnight (D22). A booking must fall fully inside them.
3. Member searches availability over a date range and sees free slots and the total price.
4. Slots are 30 minutes. A booking is 1 to 8 whole slots and starts at most 90 days ahead.
5. Member starts a booking of 1 to 6 resources from one group, all for the same time range. All are held for 10 minutes and the member is sent to pay. If any one is taken, the whole request is rejected immediately and nothing is held. The price is the one in force when the hold is created.
6. Payment made within the hold, judged by the time at the provider: the booking becomes confirmed and a confirmation message is sent. See D3, D4 and D11 when the system learns of it late.
7. Hold expires without payment: the booking becomes expired and its slots are free again.
8. Member cancels a confirmed booking, or individual resources in it, until 2 hours before start (inclusive). Refund rules: full refund if cancelled 24 hours or more before start, 50 percent from under 24 hours down to 2 hours. A refund that does not divide exactly is rounded up. Admin cancels any booking at any time, including after it has ended, with a full refund. Cancelled slots are freed immediately.
9. Member lists their bookings with state and payment status, paginated.
10. A member holds at most 3 active (held or confirmed) bookings per resource that have not yet ended, including ones in progress.
11. Confirmation, cancellation and refund messages go out. Configuration chooses a real email sender or a fake mailer. A send failure never changes booking or payment state.
12. Admin sees a list of payments with their state and can find any booking whose payment state and booking state disagree, including refunds flagged for manual settlement.
13. A member signs up with email and password, verifies their email, and can reset a forgotten password.
14. A member can cancel their own hold during checkout, which frees the slots immediately.
15. A hold can have several payment attempts. The first success confirms the booking and every other success is refunded in full.
16. A refund is shown as pending until it completes. A failed refund is retried a few times, then flagged for the admin to settle by hand.

## Invariants
- I1. Two active (held or confirmed) bookings never include the same resource at overlapping times.
- I2. A booking is never made outside opening hours or in the past.
- I3. Cancelled and expired bookings, and cancelled resources within a booking, never block a slot.
- I4. The per-resource limit counts held and confirmed bookings that have not ended, even under concurrency.
- I5. Deactivating a resource or shrinking opening hours never removes existing bookings. They are kept and honoured, and new bookings that the change rules out are refused.
- P1. A confirmed booking has exactly one successful payment that pays for it. Every successful payment either pays for a confirmed booking or is refunded.
- P2. Money is stored as integer minor units with a currency. Never floats.
- P3. A refund is never issued twice for the same cancellation, and refunds added together never exceed what was paid.
- P4. Card data never touches your servers or logs.
- P5. A provider's identifiers and raw payloads are stored for audit, but nothing outside the provider boundary depends on their shape.

## Concurrency and failure requirements
- C1. 100 concurrent hold requests for one slot: exactly one succeeds, the rest get a clear conflict, no 500s. Concurrent requests for overlapping sets of resources never leave a partial hold.
- C2. Overlapping ranges conflict. Adjacent ranges both succeed.
- C3. The client creates a UUID retry identifier per booking attempt and keeps it, across refreshes, until the attempt succeeds. A retry with the same identifier returns the first result, with no second hold. The same identifier with a different request is rejected with a clear error.
- C4. A provider sends the same event twice: handled once. Define what makes two events "the same" for each provider.
- C5. Provider events arrive out of order (for example a refund event before the payment event): end state is still correct.
- C6. Payment is made after the hold expired: the booking is confirmed only if all its slots are still free and it has not started. Otherwise the whole payment is refunded and the payer is told why. A payment for a hold the member cancelled is always refunded in full.
- C7. Payment at about the moment the hold expires: whether it is within the hold is judged by when the member paid at the provider. A booking already given to someone else is never taken away.
- C8. Your server is down when the provider sends an event: the event is not lost. The provider retries, and the system also asks the provider for the truth on its own, settling the booking within 5 minutes of the payment while the provider is reachable.
- C9. The provider API call fails or times out while creating a payment or refund: no money is lost or doubled, and the booking ends in a defined state.
- C10. Database dies mid-request: no half-created booking or payment record afterwards.
- C11. Cancel racing with payment confirmation: either order leaves a valid state.
- C12. Forged webhook calls are rejected, for each provider's own signature scheme.
- C13. The client reports success but the provider-side payment is not actually successful (tampered redirect or callback): the booking is not confirmed.

## Non-functional targets
- Start-booking p99 under 200 ms at 50 requests per second with 100k existing bookings, excluding the provider call. Record real numbers.
- Provider calls have timeouts and bounded retries. No provider call inside an open database transaction.
- Graceful shutdown (10 seconds). Health and readiness endpoints. Readiness is false when the database is down.
- Secrets (every provider's keys and webhook secrets) come from the environment and never appear in the repo or logs.
- UTC everywhere. Opening hours in one named timezone per resource. Daylight saving changes, including skipped and repeated hours, are handled correctly.
- Structured logs with a booking identifier and payment identifier on every line of a flow.
- Showcase deliverables: a hosted demo with providers in test mode, a README with diagrams and design decisions, published results of the failure and concurrency tests, and load test numbers.

## Frontend requirements
Stack is your choice; whatever is in demand is fine. These are behaviours, not designs.
- F1. Screens: sign up, sign in, email verification, password reset, resource list, availability calendar for a resource, checkout (embedded payment form), my bookings, booking detail, admin (resource groups, resources, prices, payments).
- F2. Availability updates live without a page refresh when someone else books, using SSE.
- F3. Hold countdown and a cancel button visible during checkout. At expiry the UI says so and returns the user to the calendar.
- F4. Every failure has a visible, specific state: slot just taken, hold expired, payment declined, network lost mid-payment, session expired. No generic "something went wrong".
- F5. Double-click or refresh during booking or payment never creates two bookings. The client sends a retry identifier.
- F6. After paying, the UI shows "confirming" until the backend says confirmed, since the webhook may be late. It never trusts the redirect alone.
- F7. Loading, empty and error states for every list. Keyboard usable and sensible on a phone screen.
- F8. Money displayed correctly for the currency; times shown in the resource's timezone.

## Acceptance tests (plain statements)
1. Hold, pay, confirm: booking is confirmed, shows in the member's list and availability as taken.
2. Overlapping hold by another member: conflict.
3. Hold, do not pay for 10 minutes: expired, slot free, other member can book it.
4. Same provider event sent twice, for each provider: one confirmation, one message.
5. Events delivered out of order: correct final state.
6. 100 concurrent holds for one slot: one success, ninety-nine conflicts.
7. 100 concurrent holds from one member across 10 slots, limit 3: exactly 3 succeed.
8. Payment made after expiry with a slot taken: automatic refund, booking not confirmed.
9. Cancel 24 hours or more ahead: full refund. Under 24 hours, down to exactly 2 hours: half, rounded up. After that, a member is rejected.
10. Cancel request retried: one refund.
11. Webhook with a bad signature, for each provider: rejected, no state change.
11b. Switch the configured provider: the same booking flow works with no code change in booking logic.
11c. Refund a Razorpay booking and a Stripe booking: each goes to the provider that took the money.
12. Server killed after provider charged but before your database recorded it: after restart, reconciliation fixes the state.
13. Frontend: two browser windows on one slot, one books, the other sees it disappear and gets a clear message if it tries.
14. Frontend: refresh and double-click during checkout create one booking.
15. Book several resources where one is taken: rejected, none held.
16. Cancel one resource of a multi-resource booking: its slot is free, the rest stay confirmed, the refund is partial.
17. Payment made after expiry, slots free and not started: confirmed. Same after the start time: refunded.
18. Payment made within the hold but learned of after another member took the slot: the other member keeps it, the payer is refunded.
19. Payment succeeds for a cancelled hold: refunded.
20. Two successful payments for one hold: one confirms, the other is refunded.
21. Same retry identifier with a different request: rejected.
22. Price changes during a hold: the member pays the price from when the hold was created.
23. Refund keeps failing: flagged for the admin, member sees it as pending.
24. Webhook never arrives: the booking is settled within 5 minutes of payment.
25. Bookings across midnight and across daylight saving changes occupy the correct real time.
26. Booking more than 90 days ahead, or more than 6 resources: rejected.

## Decisions
- D1 (29 Dec 2026). Payment form: embedded for both Razorpay and Stripe. The member stays on the checkout screen, so the hold countdown, failure states and "confirming" stay visible (F3, F4, F6). The frontend flow has the same shape for both: the backend creates the payment, the provider's form opens, the frontend waits for the backend to confirm. Card fields are served by the provider, so card data never reaches our servers (P4). Accepted tradeoff: more frontend work than a redirect, and the provider's script runs on our page.
- D2 (29 Dec 2026). C7: whether a payment is within the hold is judged by when the member paid at the provider, not when our system learns of it.
- D3 (29 Dec 2026). A booking is never taken away to honour a late-arriving payment. If member A paid within their hold but we learn of it only after the slot has been held or booked by member B, B keeps it and A is refunded in full with the reason given. If nobody else has the slot when we learn of it, A's booking is confirmed (D2).
- D4 (29 Dec 2026). C6: if the payment was actually made after the hold expired and nobody else has the slot when we learn of it, the booking is confirmed. If someone else has it, the payer is refunded and told why. If the slot has already started when we learn of the payment, the payer is refunded in full and told why, even if the slot is free.
- D5 (29 Dec 2026). I5: when opening hours shrink or a resource is deactivated, existing held and confirmed bookings are kept and honoured. New bookings that the change rules out are refused. I2 is checked when a booking is made. The admin can still cancel any booking with a full refund (FR8).
- D6 (29 Dec 2026). F2: live availability uses SSE. Updates only flow from server to browser, and booking is already an ordinary HTTP request.
- D7 (29 Dec 2026). C3, F5: a retry identifier is a UUID generated by the client, one per booking attempt. The client keeps it, including across a page refresh, until the attempt succeeds. The same identifier with a different request is rejected with a clear error.
- D8 (29 Dec 2026). P1: one hold may have several payment attempts. The first successful payment confirms the booking, and every other successful payment for it is refunded in full.
- D9 (29 Dec 2026). A resource is booked whole, by one booking at a time (I1). Capacity is only information shown to members. A cinema seat could be a resource with capacity 1. One booking can cover several resources (for example several seats), paid in one payment. It is all or nothing: if any one of them is taken, the whole request is rejected and nothing is held. All resources in one booking share the same time range. One booking covers at most 6 resources.
- D10 (29 Dec 2026). A member can cancel individual resources out of a multi-resource booking and gets a partial refund. The rest of the booking stays.
- D11 (29 Dec 2026). D3 and D4 are all or nothing for a multi-resource booking: if any of its resources has been taken by someone else when we learn of a late payment, the whole booking is not confirmed and the whole payment is refunded.
- D12 (29 Dec 2026). When a booking, or one resource within it, is cancelled, the slot is freed immediately. The refund is processed independently and never blocks the slot. Until it completes, the member sees the refund as pending.
- D13 (29 Dec 2026). A failed refund is retried a few times. If it still fails, it is flagged for the admin, who settles it by hand. It is not complete until then, so the member keeps seeing it as pending (D12).
- D14 (29 Dec 2026). The price charged is the price in force when the hold was created. Later price changes do not affect that booking.
- D15 (29 Dec 2026). During checkout the member can cancel their hold. The slot is freed immediately. A hold that is simply abandoned ends when it expires.
- D16 (29 Dec 2026). If a payment succeeds for a hold the member cancelled, it is refunded in full, even if the slot is still free. D4 applies only to holds that expired.
- D17 (29 Dec 2026). FR10, I4: a booking counts toward the limit of 3 until its end time, including while it is in progress.
- D18 (29 Dec 2026). FR8: cancelling exactly 24 hours before start gives a full refund. A member can still cancel exactly 2 hours before start, with the 50 percent refund.
- D19 (29 Dec 2026). A partial refund that does not divide exactly is rounded up to the next minor unit, in the member's favour. Refunds never exceed what was paid (P3).
- D20 (29 Dec 2026). The admin can cancel any booking at any time, including after it has started or ended, with a full refund.
- D21 (29 Dec 2026). A booking can start at most 90 days ahead.
- D22 (29 Dec 2026). FR2: opening hours can cross midnight (for example 22:00 to 02:00), and a single booking can span two calendar days.
- D23 (29 Dec 2026). PR3: resources are organised into resource groups, and the payment provider is configured per resource group.
- D24 (29 Dec 2026). All resources in one booking belong to the same resource group, so one booking is always paid through one provider.
- D25 (29 Dec 2026). C8: if the webhook does not arrive, the system finds out the truth from the provider on its own and settles the booking within 5 minutes of the payment, as long as the provider is reachable.
- D26 (29 Dec 2026). Daylight saving changes are handled correctly for timezones that have them, including hours that are skipped or repeated.
- D27 (29 Dec 2026). Members sign up themselves with email and password. The admin account is seeded by hand.
- D28 (29 Dec 2026). Email verification and password reset are included.
- D29 (29 Dec 2026). This is a showcase project. It ships with a hosted demo (providers in test mode), a README with diagrams and design decisions, published results of the failure and concurrency tests, and load test numbers.
- D30 (29 Dec 2026). FR11: whether messages are sent by a real email sender or the fake mailer is a configuration setting, so the demo can use either.

## Open questions for you to decide and write down
- Where the provider boundary sits, and how provider-specific data is stored without leaking.