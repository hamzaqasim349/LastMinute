# Stripe Payments Setup

This project now supports two business payment methods:

| Method | Signup charge | Ongoing | Job payment | Commission |
| --- | --- | --- | --- | --- |
| **Cash** | £30 today (first month) | £30/month recurring subscription | Paid directly in cash between business and worker | None |
| **Card** | None | None | Business's saved card is charged automatically when they accept a worker; the money is held until the job is completed | 15% platform fee; 85% transferred automatically to the worker's Stripe account on completion |

All card data, charges, subscriptions and Connected-account transfers are handled by **Stripe** from a **Firebase Cloud Functions** backend (`functions/index.js`). The iOS app only presents Stripe's `PaymentSheet` with client secrets; it never sees or stores card numbers.

There is **no mock payment mode**. Until the configuration below is completed, the app shows a clear "Stripe is not configured" / "payment service returned an unexpected response" error and business dashboard access stays locked.

---

## 1. What you must provide (cannot be done from this repo)

These require your own Stripe/Firebase accounts and production decisions:

1. **Stripe account** with **Connect** enabled (Express accounts, transfers capability).
2. **Stripe secret key** stored as a Firebase secret: `STRIPE_SECRET_KEY`.
3. **Stripe webhook signing secret**: `STRIPE_WEBHOOK_SECRET`.
4. **£30/month recurring Price ID** for the Cash plan: `STRIPE_CASH_SUBSCRIPTION_PRICE_ID`.
5. **Stripe Customer Portal** configuration (payment-method updates, cancellation, invoice history).
6. **Public HTTPS URLs** for Connect onboarding return/refresh and portal return.
7. **Stripe publishable key** in the iOS app (`lastminute/StripeConfig.plist`).
8. **Firebase project access** to deploy functions and Firestore rules.

No real keys are committed. `functions/.env.example` and `lastminute/StripeConfig.plist` contain placeholders only.

---

## 2. Firebase / tooling prerequisites

- Node.js 20 and npm
- Firebase CLI (`npm i -g firebase-tools`)
- Logged in to the correct project: `firebase login` and `firebase use lastminute-ebdab`

Install backend dependencies:

```bash
cd functions
npm install
```

---

## 3. Create the Cash plan price

In **Stripe Dashboard → Product catalog**:

1. Create a product, e.g. `LastMinute Business – Cash Plan`.
2. Add a **recurring monthly** price:
   - Currency: **GBP**
   - Amount: **£30.00** (`3000` pence)
   - Billing period: **Monthly**
3. Copy the price ID (`price_...`).

> The subscription is created with `payment_behavior: "default_incomplete"`, so the first £30 invoice must be paid in the app before the account is activated. The price must be a recurring monthly price, otherwise subscription creation fails.

---

## 4. Configure non-secret function settings

Copy the example file and fill in your values:

```bash
cp functions/.env.example functions/.env
```

| Variable | Purpose |
| --- | --- |
| `FUNCTIONS_REGION` | Must stay `europe-west2` to match `StripeConfig.functionsRegion` in the iOS app |
| `STRIPE_API_VERSION` | Optional. Defaults to `2024-06-20`; keep it pinned so response shapes stay stable |
| `STRIPE_CASH_SUBSCRIPTION_PRICE_ID` | The `price_...` ID from step 3 |
| `STRIPE_CONNECT_RETURN_URL` | HTTPS page shown after a worker finishes Connect onboarding |
| `STRIPE_CONNECT_REFRESH_URL` | HTTPS page used if the onboarding link expires |
| `STRIPE_CONNECT_COUNTRY` | `GB` |
| `STRIPE_BILLING_PORTAL_RETURN_URL` | HTTPS page returned to after the Customer Portal |

`functions/.env` is git-ignored. The Connect/portal return pages can be simple static pages on Firebase Hosting (or any public HTTPS site); they do not need app deep links for the flow to function, because the app re-checks status when it becomes active again. For a better experience, use Universal Links/deep links back into the app.

---

## 5. Create the secrets

```bash
firebase functions:secrets:set STRIPE_SECRET_KEY
# paste sk_test_... (or sk_live_... when going live)

firebase functions:secrets:set STRIPE_WEBHOOK_SECRET
# paste whsec_... from the webhook endpoint you create in step 7
```

Secrets are stored in Google Secret Manager, not in `functions/.env`. `firebase.json` deploys them with the functions that declare them.

---

## 6. Enable Stripe Connect

In **Stripe Dashboard → Connect**:

1. Complete the Connect platform profile (business details, branding).
2. Enable **Express** accounts and the **Transfers** capability.
3. The backend creates Express accounts with `capabilities: { transfers: { requested: true } }` and requires `details_submitted` and `transfers: active` before a card job can be paid.

Workers open **Profile → Payouts → Set Up Payouts**, complete Stripe onboarding in the browser, then return to the app and tap **Refresh Payout Status**.

---

## 7. Create the webhook endpoint

After deploying the functions, add an endpoint in **Stripe Dashboard → Developers → Webhooks**:

```
https://europe-west2-lastminute-ebdab.cloudfunctions.net/stripeWebhook
```

Subscribe to these events:

- `payment_intent.succeeded`
- `payment_intent.payment_failed`
- `invoice.paid`
- `invoice.payment_failed`
- `invoice.payment_action_required`
- `customer.subscription.created`
- `customer.subscription.updated`
- `customer.subscription.deleted`
- `charge.refunded`

Copy the endpoint's signing secret (`whsec_...`) into `STRIPE_WEBHOOK_SECRET`.

Set the endpoint's **API version** to the same version as `STRIPE_API_VERSION` if Stripe offers the choice. The backend tolerates both classic and newer invoice/subscription event shapes.

---

## 8. Configure the Customer Portal

**Stripe Dashboard → Settings → Billing → Customer portal**:

- Allow customers to **update payment methods**
- Allow **cancel subscriptions**
- Allow viewing **invoice history**
- Set the business name/privacy links
- Save the configuration

The backend creates portal sessions with `return_url = STRIPE_BILLING_PORTAL_RETURN_URL`.

---

## 9. Add the publishable key to the iOS app

Edit `lastminute/StripeConfig.plist`:

```xml
<key>StripePublishableKey</key>
<string>pk_test_...</string>
```

Or, without editing the file, set the `STRIPE_PUBLISHABLE_KEY` environment variable in the Xcode scheme (Run → Arguments → Environment Variables). Both are read by `StripeConfig.publishableKey`.

Publishable keys are not secret, but are intentionally blank in source control so no key is committed.

---

## 10. Deploy

```bash
# From the repository root
cd functions && npm install && cd ..

firebase deploy --only functions
firebase deploy --only firestore:rules
```

Deploy the Firestore rules **with** the app update: clients can no longer write `paymentSetupCompleted`, subscription status, Stripe IDs, Connect status, or job payment fields directly.

---

## 11. Test flows

Use test mode keys and Stripe test cards.

### Cash business

1. Sign up as a business and choose **Cash Payment**.
2. On the payment screen tap **Start Subscription – £30/month**.
3. Pay with `4242 4242 4242 4242`, any future expiry, any CVC.
4. The dashboard unlocks only after the subscription is `active`/`trialing`.
5. In the Stripe Dashboard, cancel the subscription → the app should lock the business out on next refresh/sign-in.
6. Use **Manage Billing** to update the card or restart payment.

Relevant failure cards:

- `4000 0000 0000 0002` – generic decline
- `4000 0025 0000 3155` – requires 3-D Secure authentication

### Card business

1. Sign up as a business and choose **Card Payment**.
2. Tap **Add Card Securely** and complete the SetupIntent (no charge).
3. Sign up as a worker. The last signup step is **Set Up Payouts with Stripe** (Express onboarding; in test mode use phone `000 000 0000`, SMS code `000000`, date of birth `01/01/1901`, address line 1 `address_full_match`, sort code `108800`, account `00012345`).
4. As the business, post a job with a total job fee (e.g. £100). As the worker, apply.
5. As the business, **Accept** the worker and confirm **Pay £100.00**. The backend charges the saved card off-session (`acceptJobCandidate`) and the job shows **Payment held**. If the bank asks for authentication, PaymentSheet opens to confirm it (`confirmJobAcceptance`). Test with `4000 0027 6000 3184` to see this.
6. As the worker, enter the business's completion code (`completeJob`). The backend transfers £85 to the worker's Express account and the platform keeps £15; the job shows **Paid to worker**.
7. Cancelling (deleting) an accepted job before completion refunds the held payment in full (`cancelJob`).

Check **Stripe Dashboard → Payments** for the £100 charge (transfer group `job_{jobId}`), **Connect → Transfers** (or the connected account) for the £85 transfer, and **Balances** for the platform's remaining £15 minus Stripe's fee. Firestore records:

- `jobs/{jobId}`: `paymentStatus` (`held` → `paid`), `paymentIntentId`, `stripeChargeId`, `transferId`, `platformFee`, `workerPayout`, `heldAt`, `releasedAt`
- `jobs/{jobId}/private/completion`: the completion code (readable by the business only)
- `transactions/job_{jobId}`: amount, 15/85 split, Stripe IDs, status (`held` → `released`, or `refunded`)
- `transactions/invoice_{invoiceId}`: subscription invoices

Card jobs accepted before this flow was deployed still use the older path: after completion the business pays from **Job History → Pay** (destination charge).

### Edge cases covered by the backend

- Re-opening the payment screen reuses an incomplete subscription/invoice instead of charging twice.
- Accepting is locked per job while a charge is in progress, so a double tap can't charge twice. If a job is cancelled or filled while its card is being charged, the charge is refunded automatically.
- The worker payout reuses an existing transfer for the job, so retrying (`releaseJobPayment`, the **Retry Payout** button) never pays twice.
- Webhooks reconcile subscription state, failed payments, and refunds.
- Dashboard access fails closed when billing state cannot be read.

---

## 12. Security model

- Raw card data never touches the app or Firebase; it goes directly to Stripe via `PaymentSheet`.
- Client secrets and ephemeral keys are short-lived.
- Firestore rules block client writes to all billing/payment fields and to `transactions`.
- All amounts are computed server-side in pence; the client cannot choose the commission.
- The backend verifies the caller's Firebase Auth UID, business/worker role, job ownership, job status, worker Connected-account status, and the SetupIntent/Subscription ownership before acting.
- Cash jobs never create card charges; card jobs are charged only when a payout-ready worker is accepted, and paid out only after the backend has checked the completion code.
- Accepting, completing and cancelling jobs run on the backend; clients can no longer change a job's status, worker or payment fields. The completion code is stored where only the business can read it, and the backend locks a job after 10 wrong codes.

---

## 13. Known limitations

- **Existing business accounts must complete payment setup once.** The new rules require `paymentSetupCompleted` (and, for Cash, an active subscription) before the dashboard opens, and legacy `paymentPlan` values (`cash` / `payg`) are mapped to the new methods so users land on the correct setup screen.
- **Older app builds must be updated when the rules are deployed.** Job creation now requires the job's `paymentMethod` to match the business account's configured method, and older builds do not send that field.
- **Posting jobs is enforced on the server too.** The rules only let a business create a job while it has access (saved card, or an `active`/`trialing` subscription for Cash), and the app returns to the payment screen as soon as a webhook marks the subscription `past_due`, `unpaid` or `canceled`.
- **Workers apply by appending only their own entry** to an open job's `candidates`; the poster can edit other job details, but not its status, worker or payment.
- **Workers must connect a Stripe payout account** before they reach the dashboard (existing workers are asked on their next launch). Bank details are entered on Stripe's page, never in the app.
- **Held payments wait as long as the job does.** If an accepted card job is never completed or cancelled, the money stays in the platform balance. Stripe allows refunds for a limited time after a charge, so very old held jobs should be resolved manually.
- **Off-session charges may need authentication.** When the business's bank requires it, the business confirms the payment in the app before the worker is accepted.
- **One payment method per business account.** A Card business cannot post Cash jobs (and vice versa); this prevents avoiding the 15% commission or the £30 subscription by posting jobs under the other method. Changing method after setup is intentionally blocked.
- **No Apple Pay / Google Pay merchant setup** is included. Enable the Apple Pay capability and register your domain in Stripe if you want wallet payments in `PaymentSheet`.
- **Only full refunds on cancellation are initiated in the app.** Partial refunds or refunds after completion are issued from the Stripe Dashboard; `charge.refunded` keeps the records consistent.
- **Cash job payments are not tracked by Stripe** (by design: no commission, paid directly).
- **Stripe processing fees** for card job charges are paid from the platform's 15%, not deducted from the worker's 85%.
- **Universal Links / deep links** from the Stripe onboarding/portal return pages back into the app are not configured; the app reconciles when it becomes active again.
- **The webhook is required for full lifecycle accuracy** (renewals, cancellations, failures, refunds). Without it, the app still reconciles on launch and on the payment screen, but status changes may be delayed.
