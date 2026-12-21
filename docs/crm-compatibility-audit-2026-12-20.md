# CRM compatibility audit — December 20, 2026

Compared native main 2be2499 with CRM main 3fa49b90. Scope is the app's existing field workflows, not feature parity with every office tool.

## Findings addressed

- Auth: API-driven token refresh updated credentials but left the cached user/role stale. Publish refreshed profiles to AuthManager; refresh permissions and company feature settings when foregrounding.
- Uploads: the generic multipart transport bypassed 401 refresh/retry. Reuse authenticated transport and preserve cancellation when identity changes.
- Account isolation: company switching guarded pending writes and cleared caches, but logout/login did not enforce the same boundary. Bind caches and pending writes to company/user; block a different account while work remains unsynced. Invalidate old responses on sign-out.
- Schedule: additional assignees were omitted from employee filters and offline serialization. Preserve and match all assigned users. Reject stale overlapping load results; refresh on tab return/foreground.
- Customers: canceled/older searches could replace newer results. Keep only the latest request and refresh when returning to the tab.
- Visits: authorization failures could silently fall back to cached details. Surface access failure instead of cached visit data.
- Checklists: iOS decoded a bare array while CRM returns an envelope; offline decoding had the same problem. Accept both current envelopes and legacy cached arrays.
- Checklist assignment: the template catalog path and POST assignment operation were absent. Add a read-only staff catalog and idempotent same-company assignment with field visit access checks. Apply field access to checklist reads, item changes and completion.
- Checklist responses: native scalar answers did not match CRM response objects. Use current note/number/checkbox/select/pass-flag-fail/photo response shapes and configured choice labels; preserve unchecked state even when a server completion timestamp exists.
- Holiday quotes: preserve current JSON fields and pricing snapshots, expose internal strand color, and apply option-wide color changes to existing measured areas as the web builder does.

- Company AI: mirror current company enablement and allowed roles; provide the CRM browser review/memory page so pending AI actions can be reviewed under the existing browser-session rules. No approval endpoint or permission checks are bypassed.

- Crash feedback: downloaded the November 3 build-48 launch crash and October 30 build-46 messaging crash. Both symbolicated stacks fail in `VoiceManager.startIncomingCalls` weak token-provider capture, called by unisolated async registration. Confine registration/provider/device state to MainActor, retain provider snapshots across suspension, and capture APIClient instead of a weak VoiceManager. Provider replacement/logout regression check passes. Physical-device verification remains necessary.

## Areas inspected

108 native API paths and 108 directly resolved HTTP method/path contracts; mobile authentication/company switching; schedules/visit timing and offline queues; customer/property records; checklist completion; price-book permissions; holiday option/photo/preview persistence; estimates/send/employee approval/financing/payment entry points; inbox media/read state; push and VoIP registration/caller/company routing.

## Review preparation

Apple rejected build 44 under 2.5.4 because VoIP was unavailable in the isolated demo company. The November 3 physical-iPhone recording remains in the reviewer conversation. November 13 requested an updated developer agreement; the owner confirmed acceptance. November 25 requested resubmission. Preserve private Custom App distribution for Storm Sprinklers, ABM organization 81777852, and the isolated reviewer account. Attach the existing recording directly to App Review Information and explain calling navigation/background modes.

## Validation limits

API-route inventory and automated transport/model/server tests do not prove real provider delivery or device UX. Local simulator service access is unavailable in this environment. Incoming/outgoing audio, locked-device VoIP/push, camera, GPS timeout, and live Stripe/financing delivery still require a physical device. No live customer messages, calls, payments, or AI-image requests were sent for this audit.

## Automated results

- CRM TypeScript typecheck: passed using the repository's package-lock dependencies.
- Full CRM test suite: 618/619 passed. The unchanged main-branch `leads/form-details.test.ts` test for Meta `field_data` labels fails because `how_many_trees` is returned without humanizing the label; unrelated to mobile/checklist changes.
- Focused mobile/holiday/messaging/payment/voice checks: 62/62 passed; new checklist catalog/assignment checks: 2/2 passed.
- Native transport/checklist-envelope checks: passed, including refresh/retry, rotated profile/token publication, stale-identity cancellation, and unchecked structured responses.
- Native quote/map/schedule model checks: passed, including pricing snapshot and strand color preservation.
- Route inventory: all 108 native API paths and 108 directly resolved HTTP method/path contracts match current CRM routes.
