# NBA Fee Calculator: Technical Spec

Derived from the client brief `NBA_FEE_CALCULATOR_APP.docx`. This document translates that brief into something buildable and flags what is missing.

## 0. Blocking questions

Do not start Phase 2 until these are answered by the client. Items 1, 5 and 8 make the product impossible to build correctly, not just harder.

1. **The Scale of Fees itself is not in the brief.** The entire app is a calculator and the calculation rules are absent. See section 11 for what has been established about the Order from public sources and what still has to come from the client.
2. **Activation fee contradiction.** Section 2.0 states ₦300,000 in the activation paragraph and ₦500,000 in the discount paragraph. One number is wrong.
3. **BAIN format.** Is it branch scoped or national? Proposed default if unanswered: `NBA/{BRANCH_CODE}/{YEAR}/{6-digit sequence}`. Sequence must be gapless per branch per year, which has implications for how it is generated.
4. **Certificate number format.** Separate sequence from BAIN, or the same value? Assume separate unless told otherwise.
5. **How is the amount payable to the branch derived from the remuneration?** The receipt shows "Total amount payable to the NBA Branch" but the brief never says what portion of the calculated professional fee that is. A percentage? A separate scale? Without this the receipt cannot be generated.
6. **Individual users have no branch.** Individual subscribers get the calculator and receipt generation, but a receipt requires a branch account name, account number and bank. Whose account appears on an individual user's receipt? Either individual users must still select a branch, or receipts are branch-only and individuals get calculation exports instead.
7. **Chairman signature.** Uploaded per branch as an image by whom, and re-uploaded when the chairmanship changes? Certificates carry legal weight, so signature custody matters.
8. **Does a lapsed subscription revoke access to already-issued certificates?** Recommendation: no. Issued certificates stay downloadable forever. Only new issuance is gated.
9. **Verification of authenticity.** The brief has no mechanism for a third party (land registry, buyer's counsel) to confirm a Certificate of Compliance is genuine. Strongly recommend adding a public lookup by BAIN plus a QR code on the certificate. Without it the certificate is trivially forgeable and the product's core value is undermined.

## 1. What this is

A multi-tenant subscription platform for Nigerian legal practitioners and NBA branches. It calculates statutory remuneration for title documents, collects branch fees, verifies payment, issues Bar Association Identification Numbers, and generates Certificates of Compliance.

This is not a single-user local app. It has money, roles, tenancy, document generation and audit requirements.

## 2. Platform decision

Split the surfaces by who uses them:

| Surface | Users | Build |
|---|---|---|
| Mobile app | Lawyers | Expo, React Native |
| Web portal | Branch admins, super admin | Extend the existing NBA Remuneration Portal |
| Public verification page | Anyone | Single web route, no auth |

Rationale: lawyers calculate fees and photograph payment slips on their phones. Branch admins verify batches of payments, which is desktop work. Building an admin experience into a mobile app would waste weeks and produce something worse.

### The app store billing problem

Read this before writing any payment code.

Apple requires digital subscriptions sold inside an iOS app to use In-App Purchase, at 15 to 30 percent commission. Google Play has an equivalent requirement. Routing subscription payments through Paystack inside the app will get the app rejected.

Options:

- **Recommended for v1:** Sell subscriptions on the web only. The mobile app checks entitlement and, if unsubscribed, shows a message directing the user to the portal, with no link and no purchase button. This is the "reader app" pattern and it is compliant if done exactly this way.
- Ship Android first via Play Billing and defer iOS.
- Ship as a PWA and skip the stores entirely. Given the existing portal already exists, this is a serious option and cuts the most schedule risk.

Decide this before Phase 3, because it determines the entire subscription architecture.

## 3. Stack

| Layer | Choice |
|---|---|
| Mobile | Expo, React Native, TypeScript, Expo Router, NativeWind |
| Auth, database, storage | Supabase with row level security |
| Application backend | FastAPI on Render |
| PDF generation | WeasyPrint or Playwright, server side |
| Payments | Paystack, web checkout, webhook confirmed |
| Email | Resend |
| Errors | Sentry |

Nothing here is new to the team. Same shape as the NBA Anaocha portal.

## 4. Roles

| Role | Can |
|---|---|
| `individual` | Calculate fees, generate receipts if subscribed |
| `branch_member` | The above, plus submit proof of payment and receive BAIN and certificates |
| `branch_admin` | Verify or reject proofs, view branch transactions, manage branch profile and bank details |
| `super_admin` | Activate branches, issue branch codes, view all, manage fee scale versions |

## 5. Data model

Postgres via Supabase. Every table gets `created_at`, `updated_at`. Row level security on all of them, scoped by `branch_id` or `user_id`.

### `branches`
`id`, `name`, `branch_code` (unique), `activation_status` (`inactive`, `active`, `expired`), `activated_at`, `expires_at`, `account_name`, `account_number`, `bank_name`, `logo_url`, `chairman_name`, `chairman_signature_url`

### `profiles`
`id` (matches auth user), `full_name`, `email`, `phone`, `scn` (Supreme Court Number, unique), `branch_id` (nullable), `role`, `membership_status` (`pending`, `approved`, `rejected`), `membership_reviewed_by`, `membership_reviewed_at`, `membership_rejection_reason`, `bank_account_name`, `bank_account_number` (ten digit NUBAN), `bank_name` (where the branch sends the practitioner's share; required before an invoice can be generated)

### `fee_scales`
Versioned so historical calculations stay reproducible when the Order is amended.
`id`, `order_name`, `effective_from`, `effective_to` (nullable), `is_active`

### `fee_scale_bands` (dropped)
Planned as the bands in data, never seeded, and dropped on 22 October 2026. The bands are code: `public.professional_fee_for` in the database, mirrored by `mobile/lib/fees/scale-2023.ts` and the practitioner web app's `lib/fees/legal-fees.ts`.

Bands are **marginal**, not flat. The rate for a band applies only to the portion of the consideration falling inside that band, the way income tax works. See section 11.

### `state_bands`
`state` (all 36 plus FCT), `band` (1, 2 or 3). Seeded from the Schedule to the Order. A practitioner's applicable band depends on where they practise or where the transaction is performed, so `profiles` needs a `practice_state` and the calculator takes a state as input.

### `subscriptions`
`id`, `user_id`, `plan` (`weekly`, `monthly`, `quarterly`, `yearly`), `rate_type` (`standard`, `branch_discounted`), `amount`, `starts_at`, `expires_at`, `status` (`active`, `expired`, `cancelled`), `paystack_reference`

### `calculations`
`id`, `user_id`, `fee_scale_id`, `document_type`, `consideration`, `professional_fee`, `branch_fee`, `net_fee` (generated: professional fee less branch fee), `breakdown` (jsonb), `created_at`

Free tier. No subscription required.

### `transactions`
`id`, `user_id`, `branch_id`, `calculation_id`, `parties`, `document_type`, `consideration`, `amount_payable` (what the client pays into the branch account: the professional fee), `branch_fee` (what the branch keeps: 2% of it), `due_to_practitioner` (generated: the difference), `remitted_at`, `remitted_by`, `remittance_reference`, `remitted_to` (the branch's record of sending the practitioner their share), `invoice_number` (unique, formerly `receipt_number`), `proof_url`, `status` (`awaiting_payment`, `pending_verification`, `verified`, `rejected`), `rejection_reason`, `verified_by`, `verified_at`, `bain` (unique, nullable), `bain_issued_at`

### `certificates`
`id`, `transaction_id` (unique), `certificate_number` (unique), `issued_at`, `pdf_url`, `emailed_at`, `revoked_at`, `revocation_reason`

### `audit_log`
`id`, `actor_id`, `action`, `entity_type`, `entity_id`, `before` (jsonb), `after` (jsonb), `ip`, `created_at`

Every verification, rejection, BAIN issuance and certificate generation writes here. These are quasi-legal records and the log is not optional.

## 6. Core flows

### Membership approval
A signup names its branch by code and starts `pending`. Until an administrator of that branch approves it in the web portal, the app shows the member only a waiting screen and the database refuses them an invoice. A rejection carries a reason the member sees; they may correct their name, phone, SCN or branch and resubmit. Administrators are exempt. Everyone registered before approval was introduced is approved.

Once approved, a member's SCN is locked on their profile. To change it they send a request (new SCN and a reason) from Edit Profile; an administrator of their branch, or a super administrator, approves or rejects it under Membership Requests, and the member is notified. The SCN changes only on approval, and only to a number no other account holds. One request may be pending at a time, the member may withdraw it, and every request is kept as the SCN's history. Each certificate keeps the SCN it was issued with, copied at issue; an approved change applies to certificates issued afterwards, including for transactions already in progress, and never to those already issued. A certificate issued with a wrong SCN can only be revoked, on the lawyer's application. Registration warns that an SCN error is fatal and asks for the SCN twice. (Branch ruling, 4 December 2026.) (Branch request, 3 December 2026, after the NBA Anaocha portal.)

### Fee calculation
User selects document type, enters consideration, gets a breakdown: the professional fee, which is what the client pays; the branch fee, which is deducted from it; and the net fee the practitioner keeps. Calculation snapshots the `fee_scale_id` used. Free, works without a subscription, and should work offline with a cached scale.

### Invoice
Subscribed user converts a calculation into a transaction. Server generates a sequential `invoice_number` and a PDF carrying the NBA logo, practitioner name, the remuneration (the professional fee), branch account name, account number, bank name and reference. The client pays the whole remuneration into the branch account by bank transfer outside the app.

### Proof upload
Lawyer submits practitioner name, SCN, parties, document type, consideration, and a file (PDF, JPG, PNG, maximum 10MB). Status moves to `pending_verification`. Files go to a private Supabase bucket, never a public URL.

### Verification
Branch admin reviews on the web portal, approves or rejects with a reason. On approval the server issues the BAIN inside a database transaction so the sequence cannot gap or collide under concurrency, then generates the Certificate of Compliance PDF and emails it.

### Remittance
Once the client's payment is verified, the branch keeps its fee (2% of the remuneration) and transfers the balance to the practitioner's bank account from their profile. The branch records the transfer in the web portal, with an optional bank reference; the practitioner sees it on the transaction. Recording moves no money and cannot be undone.

### Certificate
Contains practitioner name, SCN, BAIN, parties, document type, consideration, certificate number, date of issue, chairman signature image, and a QR code linking to the public verification page. Downloadable from the app permanently.

### Public verification
`/verify/{bain}` returns issued or not found, with practitioner name, document type, issue date and status. No consideration amount, no party names. It confirms authenticity without leaking client information.

## 7. Subscription pricing

| Plan | Standard | Branch discounted |
|---|---|---|
| Weekly | ₦7,000 | ₦5,000 |
| Monthly | ₦20,000 | ₦16,000 |
| Quarterly | ₦50,000 | ₦43,000 |
| Yearly | ₦180,000 | ₦162,000 |

Branch activation: see blocking question 2. Discounted rate applies automatically when the user registered with a valid branch code and that branch's activation is currently `active`. If a branch activation lapses, existing subscriptions run to their expiry at the rate already paid, then renew at standard rates.

## 8. Build order

**Phase 0.** Get answers to section 0. Nothing below is safe to build without items 1, 5 and 8.

**Phase 1.** Supabase schema, migrations, row level security policies, auth, registration with and without a branch code. Verify RLS with tests that attempt cross-branch reads and expect failure.

**Phase 2.** Fee calculation engine as a pure, dependency-free module with full unit tests over every band boundary. This is the heart of the product and a wrong number here is a professional liability for the lawyer using it. Test the edges of every band explicitly.

**Phase 3.** Subscriptions and Paystack, webhook driven, idempotent. Entitlement checks on the server, never trusted from the client.

**Phase 4.** Receipt generation, sequential numbering, PDF output.

**Phase 5.** Proof upload with private storage, and the admin verification queue on the web portal.

**Phase 6.** BAIN issuance under transaction locking, certificate generation, email delivery.

**Phase 7.** Public verification page and QR codes.

**Phase 8.** Mobile polish, offline calculator, store submission.

## 9. Conventions

- TypeScript strict, no `any`
- Money as integer kobo in the database, formatted for display only. Never floats for currency.
- All timestamps `timestamptz`, UTC
- Fee logic pure and isolated from database and UI
- Entitlement and role checks server side only
- Every state change on a transaction or certificate writes to `audit_log`
- No em dashes in code, comments, UI copy or documentation

## 10. What the Remuneration Order actually says

Established from public sources. This changes the data model in ways the brief does not anticipate.

**Correct citation.** The instrument is the Legal Practitioners (Remuneration for Business, Legal Services and Representation) Order, 2023, made under section 15(3) of the Legal Practitioners Act by the Legal Practitioners Remuneration Committee, chaired by the Attorney General of the Federation. It commenced 16 May 2023 and replaced the 1991 Order. It is commonly called the NBA Remuneration Order but it is not an NBA instrument. Use the correct title in UI copy and certificates.

**Five scales, not one.** Scale 1 consultations and legal opinions, Scale 2 incorporation and business name registration, Scale 3 litigation, Scale 4 property transactions including mortgages, Scale 5 everything else. Title documents fall under Scale 4. The app could later cover the others without schema changes.

**Three State Bands.** Fees vary by state, not just document type. Band 3 is Lagos and the FCT. Band 2 covers a group including Akwa Ibom, Bayelsa, Benue, Cross River and Delta. Band 1 is the remainder. The brief does not mention bands at all. Without a state input the calculator will return the wrong figure for most of the country.

**Rates are marginal and tiered.** In conveyancing and assignment, the reported structure for the top band is a minimum of 10 percent on the first N50m, then 5 percent on the portion between N50m and N100m, and so on. This is not a flat percentage lookup. The engine must sum across bands rather than pick one.

**Fees are minimums and are stated as non-negotiable.** A practitioner intending to charge below scale must apply to the Bar Remuneration Committee. The app should label its output as the prescribed minimum, never as "the fee", or it will mislead users.

**Terms of engagement within 14 days.** The Order requires written terms of engagement to be issued to the client within 14 days of instructions. Generating that letter from the calculation is an obvious and cheap feature addition.

### Still required from the client

The full Schedule is published by the NBA as scanned images and a non machine-readable PDF, so the complete band tables could not be extracted programmatically. We need, for Scale 4 at minimum:

- Every consideration band with its rate, for all three State Bands
- Which document types are covered and whether each has its own sub-scale (assignment, mortgage, lease, sublease, deed of gift, power of attorney)
- Whether the assignee's and assignor's practitioners are charged differently
- The mapping of all 36 states plus FCT to bands
- Whether VAT at 7.5 percent is added to the displayed figure

The branch portion is separate from all of this. Branch-level deed registration and payment protocols are set by branch resolution, not by the Order, which is why question 5 above can only be answered by the branch.

## 11. Definition of done for v1

A lawyer in the Anaocha branch calculates a fee on their phone, generates a receipt, pays, uploads the slip, and receives a Certificate of Compliance by email the same day. A third party scans the QR code and confirms it is real.

## 12. Personal assistant

Planned 9 November 2026. A longer-term feature: a chat assistant inside the practitioner app that answers questions about the signed-in user's own work, for paying subscribers only, announced by email and an in-app announcement.

### Scope: personal, not a general pool

The assistant knows only what concerns the person asking. "What is pending for me?" returns that practitioner's pending items and nothing else. There is no shared knowledge base built from other users' data, no answer drawn from another practitioner's records, and nothing learned from one user is shown to another.

The only shared content is the Remuneration Order itself (section 10), which is public law. The assistant needs it to explain how a fee on the user's own invoice was reached.

### How personal scope is enforced

The scope is enforced by the database, not by the model's instructions.

- A Supabase edge function receives the chat message with the user's JWT and calls Claude with a fixed set of tools.
- Every tool queries Supabase **as that user**, with their JWT, so the row level security that already isolates practitioners applies to every answer. The function never holds the service role key.
- A confused or manipulated model therefore cannot reach another user's rows. The worst it can do is misdescribe the user's own.
- The model never computes money. Fees come from `professional_fee_for()`, totals from SQL.

### Tools (v1, read only)

| Tool | Answers |
|---|---|
| `pending_items()` | What needs attention: invoices `awaiting_payment` (proof not yet uploaded), proofs `pending_verification` with the branch, `rejected` proofs with the reason, a subscription ending within 7 days, a membership still under review |
| `list_transactions(status?, from?, to?, document_type?)` | "Show my deeds of assignment from October" |
| `get_transaction(id)` | Status, rejection reason, RBIN, certificate, invoice link |
| `list_certificates(revoked?)` | Issued, revoked and restored certificates |
| `spend_summary(from, to)` | Totals paid to the branch, split by document type |
| `payouts_received(from?, to?)` | What the branch has paid the practitioner (`payouts`) |
| `subscription_status()` | Plan, expiry, renewal window |
| `quote_fee(document_type, consideration, state)` | A prescribed minimum from `professional_fee_for()`, labelled as a minimum (section 10) |

Answers link into the app (for example to `/transactions/<id>`) so the user can act. Write actions such as creating an invoice or uploading proof are out of scope for v1.

### Rules for the assistant

- Answers only about the user's own records, their subscription, and how the Order applies to their fees. Anything else, including legal advice, is politely declined.
- Says "I can't find that" rather than guessing. Never invents a status, an amount or an RBIN.
- Copy follows section 9: no em dashes, money in naira formatted from kobo.

### Data and privacy

- `chat_messages` table: `user_id`, `role`, `content`, `created_at`. RLS: owner reads and deletes; inserts only through the edge function.
- Transaction details (parties, consideration, description of property) are sent to the model provider. The client has agreed to sign off on this; the privacy policy is updated and a zero data retention arrangement is used before launch (Nigeria Data Protection Act 2023).
- **Paying subscribers only** (client decision, 9 November 2026). The edge function checks for an active row in `subscriptions` on every request, server side; the chat screen shows non-subscribers the plans page instead. A subscription that lapses mid-conversation stops the next reply.
- Per user rate limit in the database: 20 messages an hour, 100 a day. Clearing the conversation hides it but does not reset the limit.
- Model: Claude Haiku 5.5 (chosen 9 November 2026 for cost), overridable with the `ASSISTANT_MODEL` secret, for example `claude-opus-5-5` if answers fall short. Judge this against a test set of 15 to 20 real practitioner questions supplied by the client, run against seeded accounts, including questions that try to reach another user's data.

### Launch announcement

Email plus the in-app inbox. Push notifications were considered and deferred on 9 November 2026 as not important enough to build for this.

- New notification kind `announcement`, sent to all practitioners through a super administrator only `broadcast_announcement()` function and a console screen. It lands in every inbox.
- The same announcement is emailed through Resend once it is live (see the email work in progress). Email could target subscribers and non-subscribers differently: subscribers are told it is ready, others are told it comes with a plan.

### Where the work lives

| Work | Repo |
|---|---|
| Migrations, RLS, tests, assistant edge function, broadcast console screen, announcement email | NBA APP |
| Chat screen | NBA-WEB-APP, in its own session, under its prompt and approval process |
| Chat screen | NBA APP `mobile/`, after the store build |

### Order

1. Assistant backend here: tools, subscription check, `chat_messages`, rate limit, test set.
2. Chat screen in NBA-WEB-APP, internal beta on test accounts.
3. Broadcast: `announcement` kind, `broadcast_announcement()`, console screen.
4. Launch: enable for subscribers, send the announcement to inboxes and by email (needs Resend).
