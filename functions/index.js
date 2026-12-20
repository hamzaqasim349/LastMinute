/**
 * LastMinute payment backend.
 *
 * All sensitive Stripe operations live here. The iOS app only receives client
 * secrets and presents Stripe's PaymentSheet; it never handles or stores raw
 * card data.
 */

const crypto = require("crypto");
const admin = require("firebase-admin");
const Stripe = require("stripe");
const { logger } = require("firebase-functions");
const { onCall, onRequest, HttpsError } = require("firebase-functions/v2/https");
const { defineSecret } = require("firebase-functions/params");

admin.initializeApp();
const db = admin.firestore();

const REGION = process.env.FUNCTIONS_REGION || "europe-west2";
const CURRENCY = "gbp";
const PLATFORM_COMMISSION_RATE = 0.15;
const MIN_JOB_FEE_PENCE = 30;

// Pin the Stripe API version so field shapes are deterministic. Webhook
// payloads may still use the endpoint's configured version, so the helpers
// below accept both the classic and newer (Basil+) invoice/subscription shapes.
const STRIPE_API_VERSION = process.env.STRIPE_API_VERSION || "2024-06-20";

const stripeSecretKey = defineSecret("STRIPE_SECRET_KEY");
const stripeWebhookSecret = defineSecret("STRIPE_WEBHOOK_SECRET");

let stripeSingleton = null;

function stripe() {
  if (stripeSingleton) return stripeSingleton;

  const key = stripeSecretKey.value();
  if (!key) {
    throw new HttpsError(
      "failed-precondition",
      "Stripe is not configured. Set the STRIPE_SECRET_KEY secret before deploying."
    );
  }

  stripeSingleton = new Stripe(key, {
    apiVersion: STRIPE_API_VERSION,
    maxNetworkRetries: 2,
    appInfo: { name: "lastminute", version: "1.0.0" },
  });
  return stripeSingleton;
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------

function callable(handler) {
  return async (request) => {
    try {
      return await handler(request);
    } catch (error) {
      if (error instanceof HttpsError) throw error;

      logger.error("Payment function error", error);
      const message =
        error && typeof error.message === "string"
          ? error.message
          : "An unexpected payment error occurred.";
      throw new HttpsError("failed-precondition", message);
    }
  };
}

function requireAuth(request) {
  if (!request.auth || !request.auth.uid) {
    throw new HttpsError("unauthenticated", "You must be signed in to continue.");
  }
  return request.auth.uid;
}

async function getUser(uid) {
  const snapshot = await db.collection("users").doc(uid).get();
  if (!snapshot.exists) {
    throw new HttpsError("not-found", "Your account could not be found.");
  }
  return { uid, data: snapshot.data() || {} };
}

async function requireBusiness(uid) {
  const user = await getUser(uid);
  if (user.data.role !== "business") {
    throw new HttpsError("permission-denied", "Only business accounts can perform this action.");
  }
  return user;
}

async function requireWorker(uid) {
  const user = await getUser(uid);
  if (user.data.role !== "worker") {
    throw new HttpsError("permission-denied", "Only worker accounts can perform this action.");
  }
  return user;
}

function safeApiVersion(value) {
  if (typeof value === "string" && /^\d{4}-\d{2}-\d{2}/.test(value)) {
    return value;
  }
  // Matches the API version pinned by the Stripe iOS SDK in this project.
  return "2020-08-27";
}

function toPence(pounds) {
  return Math.round(Number(pounds) * 100);
}

function fromPence(pence) {
  return Number((pence / 100).toFixed(2));
}

function resolveJobFeePence(job) {
  let pounds = typeof job.jobFee === "number" ? job.jobFee : null;
  if (!pounds || pounds <= 0) {
    const numeric = String(job.pay || "").replace(/[^0-9.]/g, "");
    pounds = Number(numeric);
  }
  return toPence(pounds);
}

function timestampNow() {
  return admin.firestore.Timestamp.now();
}

function timestampFromUnix(seconds) {
  if (!seconds) return null;
  return admin.firestore.Timestamp.fromMillis(Number(seconds) * 1000);
}

function unixFromTimestamp(value) {
  if (!value) return null;
  if (typeof value.toMillis === "function") {
    return Math.floor(value.toMillis() / 1000);
  }
  if (typeof value === "number") return value;
  return null;
}

function idOf(value) {
  if (!value) return null;
  return typeof value === "string" ? value : value.id || null;
}

// Stripe moved the billing period from the subscription to its items in the
// 2025-03-31 "Basil" API version. Support both shapes.
function subscriptionPeriodEnd(subscription) {
  if (subscription && subscription.current_period_end) {
    return subscription.current_period_end;
  }
  const items =
    subscription && subscription.items && Array.isArray(subscription.items.data)
      ? subscription.items.data
      : [];
  const ends = items
    .map((item) => item.current_period_end)
    .filter((value) => typeof value === "number");
  return ends.length ? Math.max(...ends) : null;
}

// `invoice.subscription` (classic) or `invoice.parent.subscription_details`.
function invoiceSubscriptionId(invoice) {
  if (!invoice) return null;
  const direct = idOf(invoice.subscription);
  if (direct) return direct;
  const parent = invoice.parent && invoice.parent.subscription_details;
  return parent ? idOf(parent.subscription) : null;
}

// `invoice.payment_intent` (classic) or the newer `invoice.payments` list.
function invoicePaymentIntentId(invoice) {
  if (!invoice) return null;
  const direct = idOf(invoice.payment_intent);
  if (direct) return direct;
  const payments =
    invoice.payments && Array.isArray(invoice.payments.data)
      ? invoice.payments.data
      : [];
  for (const entry of payments) {
    const paymentIntent = entry && entry.payment && entry.payment.payment_intent;
    const id = idOf(paymentIntent);
    if (id) return id;
  }
  return null;
}

async function retrieveInvoicePaymentIntent(invoice) {
  if (invoice && invoice.payment_intent) {
    if (typeof invoice.payment_intent === "string") {
      return stripe().paymentIntents.retrieve(invoice.payment_intent);
    }
    if (invoice.payment_intent.client_secret) {
      return invoice.payment_intent;
    }
  }

  const intentId = invoicePaymentIntentId(invoice);
  return intentId ? stripe().paymentIntents.retrieve(intentId) : null;
}

function requireEnv(name) {
  const value = process.env[name];
  if (!value) {
    throw new HttpsError(
      "failed-precondition",
      `Stripe configuration is incomplete. Set ${name}.`
    );
  }
  return value;
}

function cashSubscriptionPriceId() {
  return requireEnv("STRIPE_CASH_SUBSCRIPTION_PRICE_ID");
}

async function assertCashSubscriptionPrice(priceId) {
  const price = await stripe().prices.retrieve(priceId);
  const recurring = price.recurring || {};
  const valid =
    price.active === true &&
    price.unit_amount === 3000 &&
    price.currency === CURRENCY &&
    recurring.interval === "month" &&
    (recurring.interval_count == null || recurring.interval_count === 1);

  if (!valid) {
    throw new HttpsError(
      "failed-precondition",
      "The configured Cash plan price must be an active £30.00 GBP monthly recurring price."
    );
  }

  return price;
}

function connectReturnURL() {
  return requireEnv("STRIPE_CONNECT_RETURN_URL");
}

function connectRefreshURL() {
  return requireEnv("STRIPE_CONNECT_REFRESH_URL");
}

function billingPortalReturnURL() {
  return requireEnv("STRIPE_BILLING_PORTAL_RETURN_URL");
}

async function customerForBusiness(uid, userData) {
  const stripeClient = stripe();

  if (userData.stripeCustomerId) {
    try {
      const customer = await stripeClient.customers.retrieve(userData.stripeCustomerId);
      if (customer && !customer.deleted) return customer;
    } catch (error) {
      if (error.code !== "resource_missing") throw error;
    }
  }

  const fullName = [userData.firstName, userData.lastName]
    .filter(Boolean)
    .join(" ")
    .trim();

  const customer = await stripeClient.customers.create({
    email: userData.email || undefined,
    name: fullName || userData.name || undefined,
    metadata: { uid, role: "business" },
  });

  await db.collection("users").doc(uid).set(
    {
      stripeCustomerId: customer.id,
      updatedAt: timestampNow(),
    },
    { merge: true }
  );

  return customer;
}

async function ephemeralKeyForCustomer(customerId, apiVersion) {
  const key = await stripe().ephemeralKeys.create(
    { customer: customerId },
    { apiVersion: safeApiVersion(apiVersion) }
  );
  return key.secret;
}

async function findUserByCustomer(customerId) {
  const snapshot = await db
    .collection("users")
    .where("stripeCustomerId", "==", customerId)
    .limit(1)
    .get();

  if (snapshot.empty) return null;
  const doc = snapshot.docs[0];
  return { uid: doc.id, data: doc.data() || {} };
}

async function syncSubscriptionToUser(subscription, uidOverride) {
  const stripeClient = stripe();
  let uid = uidOverride || (subscription.metadata && subscription.metadata.uid);

  if (!uid) {
    const customerId =
      typeof subscription.customer === "string"
        ? subscription.customer
        : subscription.customer && subscription.customer.id;
    if (customerId) {
      const user = await findUserByCustomer(customerId);
      if (user) uid = user.uid;
    }
  }

  if (!uid) {
    logger.warn("Unable to map subscription to a user", { subscriptionId: subscription.id });
    return null;
  }

  const updates = {
    stripeSubscriptionId: subscription.id,
    subscriptionStatus: subscription.status,
    subscriptionCurrentPeriodEnd: timestampFromUnix(subscriptionPeriodEnd(subscription)),
    paymentMethod: "cash",
    updatedAt: timestampNow(),
  };

  if (subscription.status === "active" || subscription.status === "trialing") {
    updates.paymentSetupCompleted = true;
    updates.paymentPlan = "cash";
  }

  await db.collection("users").doc(uid).set(updates, { merge: true });
  logger.info("Synced subscription", { uid, subscriptionId: subscription.id, status: subscription.status });
  return uid;
}

async function retrieveInvoice(invoice) {
  if (!invoice) return null;
  if (typeof invoice === "string") {
    return stripe().invoices.retrieve(invoice, {
      expand: ["payment_intent"],
    });
  }
  return invoice;
}

async function findReusableSubscription(customerId, userData) {
  const stripeClient = stripe();

  if (userData.stripeSubscriptionId) {
    try {
      return await stripeClient.subscriptions.retrieve(userData.stripeSubscriptionId, {
        expand: ["latest_invoice.payment_intent"],
      });
    } catch (error) {
      if (error.code !== "resource_missing") throw error;
    }
  }

  const subscriptions = await stripeClient.subscriptions.list({
    customer: customerId,
    status: "all",
    limit: 5,
    expand: ["data.latest_invoice.payment_intent"],
  });

  if (subscriptions.data.length === 0) return null;
  subscriptions.data.sort((a, b) => b.created - a.created);
  return subscriptions.data[0];
}

// ---------------------------------------------------------------------------
// Business onboarding
// ---------------------------------------------------------------------------

exports.prepareBusinessPaymentSetup = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    const user = await requireBusiness(uid);
    const userData = user.data;

    const requestedMethod = request.data && request.data.paymentMethod;
    const method = requestedMethod || userData.paymentMethod;
    if (method !== "cash" && method !== "card") {
      throw new HttpsError("invalid-argument", "Choose either Cash Payment or Card Payment.");
    }

    if (
      userData.paymentSetupCompleted &&
      userData.paymentMethod &&
      userData.paymentMethod !== method
    ) {
      throw new HttpsError(
        "failed-precondition",
        "Your payment method is already set. Contact support if you need to change it."
      );
    }

    const customer = await customerForBusiness(uid, userData);
    const customerId = customer.id;
    const apiVersion = request.data && request.data.apiVersion;
    const ephemeralKey = await ephemeralKeyForCustomer(customerId, apiVersion);

    if (userData.paymentMethod !== method) {
      await db.collection("users").doc(uid).set(
        { paymentMethod: method, updatedAt: timestampNow() },
        { merge: true }
      );
    }

    if (method === "card") {
      if (userData.paymentSetupCompleted && userData.stripeCustomerId) {
        return {
          mode: "active",
          customerId,
          message: "Your card is already saved.",
        };
      }

      const setupIntent = await stripe().setupIntents.create({
        customer: customerId,
        usage: "off_session",
        payment_method_types: ["card"],
        metadata: { uid, kind: "business_card_setup" },
      });

      return {
        mode: "setup",
        setupIntentId: setupIntent.id,
        setupIntentClientSecret: setupIntent.client_secret,
        customerId,
        ephemeralKey,
      };
    }

    // Cash businesses pay a recurring £30 subscription.
    // "incomplete" is deliberately not listed: an unpaid first invoice (for
    // example after the PaymentSheet was dismissed) is retried in-app below
    // by reusing the same subscription's PaymentIntent, so no duplicate
    // subscription or charge is created.
    if (
      ["past_due", "unpaid"].includes(userData.subscriptionStatus) &&
      userData.stripeSubscriptionId
    ) {
      return {
        mode: "billing_portal",
        subscriptionStatus: userData.subscriptionStatus,
        subscriptionId: userData.stripeSubscriptionId,
        customerId,
        message: "Update your payment method or retry the subscription payment in Stripe billing.",
      };
    }

    const existing = await findReusableSubscription(customerId, userData);
    if (existing) {
      if (existing.status === "active" || existing.status === "trialing") {
        await syncSubscriptionToUser(existing, uid);
        return {
          mode: "active",
          subscriptionStatus: existing.status,
          subscriptionId: existing.id,
          customerId,
          message: "Your subscription is active.",
        };
      }

      if (existing.status === "past_due" || existing.status === "unpaid") {
        await syncSubscriptionToUser(existing, uid);
        return {
          mode: "billing_portal",
          subscriptionStatus: existing.status,
          subscriptionId: existing.id,
          customerId,
          message: "Your subscription needs attention. Manage billing to restore access.",
        };
      }

      if (existing.status === "incomplete") {
        const invoice = await retrieveInvoice(existing.latest_invoice);
        if (invoice && invoice.status === "paid") {
          await syncSubscriptionToUser(existing, uid);
          return {
            mode: "active",
            subscriptionStatus: existing.status,
            subscriptionId: existing.id,
            customerId,
          };
        }

        const intent = invoice ? await retrieveInvoicePaymentIntent(invoice) : null;
        if (invoice && invoice.status === "open" && intent && intent.client_secret) {
          await db.collection("users").doc(uid).set(
            {
              stripeSubscriptionId: existing.id,
              subscriptionStatus: existing.status,
              updatedAt: timestampNow(),
            },
            { merge: true }
          );
          return {
            mode: "subscription",
            subscriptionId: existing.id,
            paymentIntentClientSecret: intent.client_secret,
            customerId,
            ephemeralKey,
            subscriptionStatus: existing.status,
          };
        }

        return {
          mode: "billing_portal",
          subscriptionStatus: existing.status,
          subscriptionId: existing.id,
          customerId,
          message: "Complete the subscription payment in Stripe billing.",
        };
      }

      if (existing.status === "paused") {
        return {
          mode: "billing_portal",
          subscriptionStatus: existing.status,
          subscriptionId: existing.id,
          customerId,
          message: "Resume your subscription in Stripe billing.",
        };
      }
    }

    const priceId = cashSubscriptionPriceId();
    await assertCashSubscriptionPrice(priceId);
    const subscription = await stripe().subscriptions.create({
      customer: customerId,
      items: [{ price: priceId }],
      payment_behavior: "default_incomplete",
      payment_settings: { save_default_payment_method: "on_subscription" },
      collection_method: "charge_automatically",
      proration_behavior: "none",
      expand: ["latest_invoice.payment_intent"],
      metadata: { uid, kind: "business_cash_subscription" },
    });

    await db.collection("users").doc(uid).set(
      {
        stripeCustomerId: customerId,
        stripeSubscriptionId: subscription.id,
        subscriptionStatus: subscription.status,
        paymentMethod: "cash",
        updatedAt: timestampNow(),
      },
      { merge: true }
    );

    const invoice = await retrieveInvoice(subscription.latest_invoice);
    const intent = invoice ? await retrieveInvoicePaymentIntent(invoice) : null;

    if (invoice && invoice.status === "paid") {
      await syncSubscriptionToUser(subscription, uid);
      return {
        mode: "active",
        subscriptionStatus: subscription.status,
        subscriptionId: subscription.id,
        customerId,
      };
    }

    if (!intent || !intent.client_secret) {
      throw new HttpsError(
        "failed-precondition",
        "Stripe did not create the subscription payment. Check the configured subscription price."
      );
    }

    return {
      mode: "subscription",
      subscriptionId: subscription.id,
      paymentIntentClientSecret: intent.client_secret,
      customerId,
      ephemeralKey,
      subscriptionStatus: subscription.status,
    };
  })
);

exports.confirmBusinessPaymentSetup = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    const user = await requireBusiness(uid);
    const userData = user.data;
    const method = (request.data && request.data.paymentMethod) || userData.paymentMethod;

    const customerId = userData.stripeCustomerId;
    if (!customerId) {
      throw new HttpsError("failed-precondition", "Set up your payment account first.");
    }

    if (method === "card") {
      const setupIntentId = request.data && request.data.setupIntentId;
      if (!setupIntentId) {
        throw new HttpsError("invalid-argument", "The card setup reference is missing.");
      }

      const intent = await stripe().setupIntents.retrieve(setupIntentId);
      if (intent.customer !== customerId) {
        throw new HttpsError("permission-denied", "This card setup does not belong to your account.");
      }
      if (!intent.metadata || intent.metadata.uid !== uid) {
        throw new HttpsError("permission-denied", "This card setup does not belong to your account.");
      }
      if (intent.status !== "succeeded") {
        return {
          active: false,
          message: "Your card has not been verified yet. Please try again.",
        };
      }

      const paymentMethodId =
        typeof intent.payment_method === "string"
          ? intent.payment_method
          : intent.payment_method && intent.payment_method.id;

      if (!paymentMethodId) {
        throw new HttpsError("failed-precondition", "Stripe did not return a saved card.");
      }

      await stripe().customers.update(customerId, {
        invoice_settings: { default_payment_method: paymentMethodId },
      });

      await db.collection("users").doc(uid).set(
        {
          paymentMethod: "card",
          paymentPlan: "card",
          paymentSetupCompleted: true,
          stripeDefaultPaymentMethodId: paymentMethodId,
          paymentSetupAt: timestampNow(),
          updatedAt: timestampNow(),
        },
        { merge: true }
      );

      return { active: true, paymentMethod: "card" };
    }

    if (method === "cash") {
      const subscriptionId =
        (request.data && request.data.subscriptionId) || userData.stripeSubscriptionId;
      if (!subscriptionId) {
        throw new HttpsError("failed-precondition", "No subscription was found for this account.");
      }

      const subscription = await stripe().subscriptions.retrieve(subscriptionId, {
        expand: ["latest_invoice.payment_intent"],
      });

      if (subscription.customer !== customerId) {
        throw new HttpsError("permission-denied", "This subscription does not belong to your account.");
      }

      const invoice = await retrieveInvoice(subscription.latest_invoice);

      if (
        subscription.status === "active" ||
        subscription.status === "trialing" ||
        (invoice && invoice.status === "paid")
      ) {
        // Ensure renewals can charge off-session even if the subscription's
        // default payment method was not persisted automatically.
        if (invoice && invoice.status === "paid") {
          const paidIntent = await retrieveInvoicePaymentIntent(invoice);
          const paymentMethodId = paidIntent ? idOf(paidIntent.payment_method) : null;
          if (paymentMethodId) {
            await stripe().customers.update(customerId, {
              invoice_settings: { default_payment_method: paymentMethodId },
            });
            await db.collection("users").doc(uid).set(
              {
                stripeDefaultPaymentMethodId: paymentMethodId,
                updatedAt: timestampNow(),
              },
              { merge: true }
            );
          }
        }

        await syncSubscriptionToUser(subscription, uid);
        return {
          active: true,
          subscriptionStatus: subscription.status,
          paymentMethod: "cash",
        };
      }

      return {
        active: false,
        subscriptionStatus: subscription.status,
        message: "The initial subscription payment has not completed yet.",
      };
    }

    throw new HttpsError("invalid-argument", "Unknown payment method.");
  })
);

exports.getBusinessBillingStatus = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    await requireBusiness(uid);

    let user = await getUser(uid);

    if (user.data.stripeSubscriptionId) {
      try {
        const subscription = await stripe().subscriptions.retrieve(
          user.data.stripeSubscriptionId
        );
        await syncSubscriptionToUser(subscription, uid);
        user = await getUser(uid);
      } catch (error) {
        if (error.code !== "resource_missing") throw error;
        logger.warn("Stored subscription is missing", { uid });
        await db.collection("users").doc(uid).set(
          {
            stripeSubscriptionId: null,
            subscriptionStatus: "canceled",
            updatedAt: timestampNow(),
          },
          { merge: true }
        );
        user = await getUser(uid);
      }
    }

    return {
      paymentMethod: user.data.paymentMethod || null,
      paymentSetupCompleted: user.data.paymentSetupCompleted === true,
      stripeCustomerId: user.data.stripeCustomerId || null,
      stripeSubscriptionId: user.data.stripeSubscriptionId || null,
      subscriptionStatus: user.data.subscriptionStatus || null,
      subscriptionCurrentPeriodEnd: unixFromTimestamp(
        user.data.subscriptionCurrentPeriodEnd
      ),
    };
  })
);

exports.createBillingPortalSession = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    const user = await requireBusiness(uid);

    if (!user.data.stripeCustomerId) {
      throw new HttpsError("failed-precondition", "Set up your payment account first.");
    }

    const session = await stripe().billingPortal.sessions.create({
      customer: user.data.stripeCustomerId,
      return_url: billingPortalReturnURL(),
    });

    return { url: session.url };
  })
);

// ---------------------------------------------------------------------------
// Job payments (platform commission + worker transfer)
// ---------------------------------------------------------------------------

async function recordJobPayment(intent) {
  const jobId = intent.metadata && intent.metadata.jobId;
  if (!jobId) return null;

  const jobRef = db.collection("jobs").doc(jobId);
  const transactionRef = db.collection("transactions").doc(`job_${jobId}`);
  const totalPence = Number(intent.amount);
  const platformPence = Number(
    intent.application_fee_amount != null
      ? intent.application_fee_amount
      : (intent.metadata && intent.metadata.platformFeePence) || 0
  );
  const workerPence = totalPence - platformPence;

  return db.runTransaction(async (transaction) => {
    const jobSnapshot = await transaction.get(jobRef);
    if (!jobSnapshot.exists) {
      throw new HttpsError("not-found", "The job for this payment could not be found.");
    }

    const job = jobSnapshot.data() || {};
    if (job.paymentStatus === "paid") {
      return { transactionId: job.transactionId || transactionRef.id, alreadyPaid: true };
    }

    transaction.set(
      transactionRef,
      {
        type: "job_payment",
        businessId: intent.metadata.businessId || job.postedBy || null,
        workerId: intent.metadata.workerId || job.acceptedWorkerId || null,
        jobId,
        amount: fromPence(totalPence),
        amountPence: totalPence,
        currency: intent.currency || CURRENCY,
        platformFee: fromPence(platformPence),
        platformFeePence: platformPence,
        workerAmount: fromPence(workerPence),
        workerAmountPence: workerPence,
        stripePaymentIntentId: intent.id,
        stripeChargeId: typeof intent.latest_charge === "string" ? intent.latest_charge : null,
        destinationAccountId:
          intent.transfer_data && intent.transfer_data.destination
            ? intent.transfer_data.destination
            : null,
        status: "succeeded",
        paidAt: timestampNow(),
        updatedAt: timestampNow(),
        createdAt: timestampNow(),
      },
      { merge: true }
    );

    transaction.set(
      jobRef,
      {
        paymentStatus: "paid",
        paidAt: timestampNow(),
        platformFee: fromPence(platformPence),
        workerPayout: fromPence(workerPence),
        paymentIntentId: intent.id,
        transactionId: transactionRef.id,
        paymentFailureReason: admin.firestore.FieldValue.delete(),
        updatedAt: timestampNow(),
      },
      { merge: true }
    );

    return {
      transactionId: transactionRef.id,
      alreadyPaid: false,
      amount: fromPence(totalPence),
      platformFee: fromPence(platformPence),
      workerAmount: fromPence(workerPence),
    };
  });
}

async function markJobPaymentFailed(intent) {
  const jobId = intent.metadata && intent.metadata.jobId;
  if (!jobId) return;

  const jobRef = db.collection("jobs").doc(jobId);
  const transactionRef = db.collection("transactions").doc(`job_${jobId}`);
  const failureMessage =
    (intent.last_payment_error && intent.last_payment_error.message) ||
    "The card payment failed.";

  await db.runTransaction(async (transaction) => {
    const jobSnapshot = await transaction.get(jobRef);
    if (!jobSnapshot.exists) return;

    const job = jobSnapshot.data() || {};
    if (job.paymentStatus === "paid") return;

    transaction.set(
      transactionRef,
      {
        type: "job_payment",
        businessId: intent.metadata.businessId || job.postedBy || null,
        workerId: intent.metadata.workerId || job.acceptedWorkerId || null,
        jobId,
        amount: fromPence(intent.amount || 0),
        currency: intent.currency || CURRENCY,
        platformFee: fromPence(intent.application_fee_amount || 0),
        workerAmount: fromPence(
          (intent.amount || 0) - (intent.application_fee_amount || 0)
        ),
        stripePaymentIntentId: intent.id,
        status: "failed",
        failureMessage,
        updatedAt: timestampNow(),
      },
      { merge: true }
    );

    transaction.set(
      jobRef,
      {
        paymentStatus: "failed",
        paymentFailureReason: failureMessage,
        paymentIntentId: intent.id,
        updatedAt: timestampNow(),
      },
      { merge: true }
    );
  });
}

exports.createJobPaymentIntent = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    const business = await requireBusiness(uid);
    const jobId = request.data && request.data.jobId;
    if (!jobId || typeof jobId !== "string") {
      throw new HttpsError("invalid-argument", "A job reference is required.");
    }

    const jobRef = db.collection("jobs").doc(jobId);
    const jobSnapshot = await jobRef.get();
    if (!jobSnapshot.exists) {
      throw new HttpsError("not-found", "The job could not be found.");
    }

    const job = jobSnapshot.data() || {};
    if (job.postedBy !== uid) {
      throw new HttpsError("permission-denied", "You can only pay for jobs you posted.");
    }
    if (job.paymentMethod !== "card") {
      throw new HttpsError("failed-precondition", "This job uses cash payment, so no card charge applies.");
    }
    if (job.status !== "completed") {
      throw new HttpsError(
        "failed-precondition",
        "The job must be completed before the card payment can be taken."
      );
    }

    const totalPence = resolveJobFeePence(job);
    const platformPence = Math.round(totalPence * PLATFORM_COMMISSION_RATE);
    const workerPence = totalPence - platformPence;

    if (job.paymentStatus === "held") {
      throw new HttpsError(
        "failed-precondition",
        "This job's payment is already held and is released to the worker automatically."
      );
    }
    if (job.paymentStatus === "paid") {
      return {
        alreadyPaid: true,
        paymentIntentId: job.paymentIntentId || null,
        amount: fromPence(totalPence),
        platformFee: fromPence(platformPence),
        workerAmount: fromPence(workerPence),
      };
    }
    if (totalPence < MIN_JOB_FEE_PENCE) {
      throw new HttpsError("failed-precondition", "The job fee is too small to charge.");
    }

    if (!business.data.stripeCustomerId || business.data.paymentSetupCompleted !== true) {
      throw new HttpsError(
        "failed-precondition",
        "Add and verify your card in payment settings before paying a job."
      );
    }

    const workerId = job.acceptedWorkerId;
    if (!workerId) {
      throw new HttpsError("failed-precondition", "This job has no accepted worker.");
    }

    const worker = await getUser(workerId);
    const destination = worker.data.stripeConnectAccountId;
    if (!destination) {
      throw new HttpsError(
        "failed-precondition",
        "The worker has not connected a Stripe payout account yet."
      );
    }

    const account = await stripe().accounts.retrieve(destination);
    const transfersActive =
      account.capabilities && account.capabilities.transfers === "active";
    if (!transfersActive || !account.details_submitted) {
      throw new HttpsError(
        "failed-precondition",
        "The worker's Stripe payout onboarding is not complete yet."
      );
    }

    const ephemeralKey = await ephemeralKeyForCustomer(
      business.data.stripeCustomerId,
      request.data && request.data.apiVersion
    );

    let existingIntent = null;
    if (job.paymentIntentId) {
      try {
        existingIntent = await stripe().paymentIntents.retrieve(job.paymentIntentId);
      } catch (error) {
        if (error.code !== "resource_missing") throw error;
      }
    }

    if (existingIntent) {
      if (existingIntent.status === "succeeded") {
        const recorded = await recordJobPayment(existingIntent);
        return {
          alreadyPaid: true,
          paymentIntentId: existingIntent.id,
          customerId: business.data.stripeCustomerId,
          ephemeralKey,
          amount: fromPence(totalPence),
          platformFee: fromPence(platformPence),
          workerAmount: fromPence(workerPence),
          transactionId: recorded && recorded.transactionId,
        };
      }

      // A processing payment may still succeed, so never create a second
      // charge alongside it. The webhook records the outcome.
      if (existingIntent.status === "processing") {
        throw new HttpsError(
          "failed-precondition",
          "A payment for this job is already processing. Please check back shortly."
        );
      }

      const reusableStatuses = [
        "requires_payment_method",
        "requires_confirmation",
        "requires_action",
      ];
      const matchesTerms =
        existingIntent.amount === totalPence &&
        existingIntent.currency === CURRENCY &&
        existingIntent.metadata &&
        existingIntent.metadata.workerId === workerId &&
        idOf(existingIntent.transfer_data && existingIntent.transfer_data.destination) === destination;

      if (reusableStatuses.includes(existingIntent.status) && matchesTerms) {
        return {
          clientSecret: existingIntent.client_secret,
          paymentIntentId: existingIntent.id,
          customerId: business.data.stripeCustomerId,
          ephemeralKey,
          amount: fromPence(totalPence),
          platformFee: fromPence(platformPence),
          workerAmount: fromPence(workerPence),
        };
      }

      // The old intent no longer matches the job (fee, worker or payout
      // account changed). Cancel it so its client secret can never be
      // confirmed later, then create a replacement below.
      if (reusableStatuses.includes(existingIntent.status)) {
        await stripe().paymentIntents.cancel(existingIntent.id, {
          cancellation_reason: "abandoned",
        });
        logger.info("Canceled stale job PaymentIntent", {
          jobId,
          paymentIntentId: existingIntent.id,
        });
      }
    }

    const idempotencyKey = existingIntent
      ? `job-payment-${jobId}-retry-${Date.now()}`
      : `job-payment-${jobId}`;

    const intent = await stripe().paymentIntents.create(
      {
        amount: totalPence,
        currency: CURRENCY,
        customer: business.data.stripeCustomerId,
        payment_method_types: ["card"],
        application_fee_amount: platformPence,
        transfer_data: { destination },
        description: `Job payment – ${String(job.title || "LastMinute job").slice(0, 120)}`,
        receipt_email: business.data.email || undefined,
        metadata: {
          kind: "job_payment",
          jobId,
          businessId: uid,
          workerId,
          platformFeePence: String(platformPence),
          workerAmountPence: String(workerPence),
        },
      },
      { idempotencyKey }
    );

    await jobRef.set(
      {
        paymentIntentId: intent.id,
        paymentStatus: "pending",
        platformFee: fromPence(platformPence),
        workerPayout: fromPence(workerPence),
        updatedAt: timestampNow(),
      },
      { merge: true }
    );

    return {
      clientSecret: intent.client_secret,
      paymentIntentId: intent.id,
      customerId: business.data.stripeCustomerId,
      ephemeralKey,
      amount: fromPence(totalPence),
      platformFee: fromPence(platformPence),
      workerAmount: fromPence(workerPence),
    };
  })
);

exports.confirmJobPayment = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    await requireBusiness(uid);

    const jobId = request.data && request.data.jobId;
    const paymentIntentId = request.data && request.data.paymentIntentId;
    if (!jobId || !paymentIntentId) {
      throw new HttpsError("invalid-argument", "Job and payment references are required.");
    }

    const intent = await stripe().paymentIntents.retrieve(paymentIntentId);
    if (!intent.metadata || intent.metadata.jobId !== jobId) {
      throw new HttpsError("permission-denied", "This payment does not belong to that job.");
    }
    if (intent.metadata.businessId !== uid) {
      throw new HttpsError("permission-denied", "This payment does not belong to your account.");
    }

    if (intent.status === "succeeded") {
      const recorded = await recordJobPayment(intent);
      return {
        paid: true,
        processing: false,
        transactionId: recorded && recorded.transactionId,
        amount: fromPence(intent.amount),
        platformFee: fromPence(intent.application_fee_amount || 0),
        workerAmount: fromPence(
          intent.amount - (intent.application_fee_amount || 0)
        ),
      };
    }

    if (intent.status === "processing") {
      return {
        paid: false,
        processing: true,
        paymentIntentId: intent.id,
        amount: fromPence(intent.amount),
        platformFee: fromPence(intent.application_fee_amount || 0),
        workerAmount: fromPence(
          intent.amount - (intent.application_fee_amount || 0)
        ),
      };
    }

    return {
      paid: false,
      processing: false,
      paymentIntentId: intent.id,
      amount: fromPence(intent.amount),
      platformFee: fromPence(intent.application_fee_amount || 0),
      workerAmount: fromPence(
        intent.amount - (intent.application_fee_amount || 0)
      ),
    };
  })
);

// ---------------------------------------------------------------------------
// Worker Stripe Connect
// ---------------------------------------------------------------------------

async function refreshWorkerAccount(uid, account) {
  const transfersActive =
    account.capabilities && account.capabilities.transfers === "active";
  const onboardingCompleted =
    Boolean(account.details_submitted) && Boolean(transfersActive) && Boolean(account.payouts_enabled);

  await db.collection("users").doc(uid).set(
    {
      stripeConnectAccountId: account.id,
      connectOnboardingCompleted: onboardingCompleted,
      connectDetailsSubmitted: Boolean(account.details_submitted),
      connectChargesEnabled: Boolean(account.charges_enabled),
      connectPayoutsEnabled: Boolean(account.payouts_enabled),
      connectTransfersActive: Boolean(transfersActive),
      connectRequirementsDue:
        account.requirements && Array.isArray(account.requirements.currently_due)
          ? account.requirements.currently_due
          : [],
      connectStatusUpdatedAt: timestampNow(),
    },
    { merge: true }
  );

  return {
    onboardingCompleted,
    payoutsEnabled: Boolean(account.payouts_enabled),
    chargesEnabled: Boolean(account.charges_enabled),
    detailsSubmitted: Boolean(account.details_submitted),
    transfersActive: Boolean(transfersActive),
  };
}

exports.createConnectOnboardingLink = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    const worker = await requireWorker(uid);

    let accountId = worker.data.stripeConnectAccountId;
    if (!accountId) {
      const account = await stripe().accounts.create({
        type: "express",
        country: process.env.STRIPE_CONNECT_COUNTRY || "GB",
        email: worker.data.email || undefined,
        capabilities: { transfers: { requested: true } },
        metadata: { uid },
      });
      accountId = account.id;
      await db.collection("users").doc(uid).set(
        {
          stripeConnectAccountId: accountId,
          connectOnboardingCompleted: false,
          updatedAt: timestampNow(),
        },
        { merge: true }
      );
    }

    const account = await stripe().accounts.retrieve(accountId);
    const status = await refreshWorkerAccount(uid, account);

    if (status.onboardingCompleted) {
      return { alreadyOnboarded: true, ...status };
    }

    const link = await stripe().accountLinks.create({
      account: accountId,
      refresh_url: connectRefreshURL(),
      return_url: connectReturnURL(),
      type: "account_onboarding",
    });

    return { url: link.url, ...status };
  })
);

exports.refreshConnectStatus = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    const worker = await requireWorker(uid);

    if (!worker.data.stripeConnectAccountId) {
      return {
        onboardingCompleted: false,
        payoutsEnabled: false,
        chargesEnabled: false,
        detailsSubmitted: false,
        transfersActive: false,
      };
    }

    const account = await stripe().accounts.retrieve(worker.data.stripeConnectAccountId);
    return refreshWorkerAccount(uid, account);
  })
);

// ---------------------------------------------------------------------------
// Job lifecycle with held card payments
// ---------------------------------------------------------------------------
//
// Card jobs use "separate charges and transfers":
//   1. When the business accepts a worker, the backend charges the business's
//      saved card for the full job fee. The money stays in the platform's
//      Stripe balance (paymentStatus "held").
//   2. When the worker enters the business's completion code, the backend
//      transfers 85% to the worker's connected account. The 15% commission
//      stays with the platform (paymentStatus "paid").
//   3. If the business cancels before completion, the held charge is refunded.
// Cash jobs have no Stripe money movement; the same functions only move the
// job through its statuses.
//
// Accepting, completing and cancelling all happen here rather than on the
// device, so the completion code is never readable by the worker and a job's
// status can only change together with its payment.

const ACCEPT_LOCK_MS = 2 * 60 * 1000;
const COMPLETION_CODE_ALPHABET = "ABCDEFGHJKLMNPQRSTUVWXYZ23456789";
const MAX_COMPLETION_CODE_ATTEMPTS = 10;
const REUSABLE_INTENT_STATUSES = [
  "requires_payment_method",
  "requires_confirmation",
  "requires_action",
];

function generateCompletionCode(length = 6) {
  let code = "";
  for (let i = 0; i < length; i += 1) {
    code += COMPLETION_CODE_ALPHABET[crypto.randomInt(COMPLETION_CODE_ALPHABET.length)];
  }
  return code;
}

function completionCodeRef(jobId) {
  return db.collection("jobs").doc(jobId).collection("private").doc("completion");
}

function candidateFromJob(job, workerId) {
  const candidates = Array.isArray(job.candidates) ? job.candidates : [];
  return candidates.find((candidate) => candidate && candidate.id === workerId) || null;
}

function acceptedCandidateData(candidate) {
  return {
    id: candidate.id,
    name: candidate.name || "",
    surname: candidate.surname || "",
    experience: candidate.experience || "",
    age: typeof candidate.age === "number" ? candidate.age : 0,
    number: candidate.number || "",
  };
}

function jobSplit(job) {
  const totalPence = resolveJobFeePence(job);
  const platformPence = Math.round(totalPence * PLATFORM_COMMISSION_RATE);
  return { totalPence, platformPence, workerPence: totalPence - platformPence };
}

function splitResponse(split) {
  return {
    amount: fromPence(split.totalPence),
    platformFee: fromPence(split.platformPence),
    workerAmount: fromPence(split.workerPence),
  };
}

function isFirestoreNotFound(error) {
  return error && (error.code === 5 || error.code === "not-found");
}

// Updates a job only if it still exists, so late webhooks never recreate a
// job the business has cancelled.
async function updateJobIfExists(jobId, data) {
  try {
    await db.collection("jobs").doc(jobId).update(data);
    return true;
  } catch (error) {
    if (isFirestoreNotFound(error)) return false;
    throw error;
  }
}

async function workerPayoutAccount(workerId) {
  const worker = await getUser(workerId);
  const accountId = worker.data.stripeConnectAccountId;
  if (!accountId) {
    throw new HttpsError(
      "failed-precondition",
      "This worker hasn't set up payouts yet, so they can't be hired for a card job."
    );
  }

  const account = await stripe().accounts.retrieve(accountId);
  await refreshWorkerAccount(workerId, account);
  const transfersActive =
    account.capabilities && account.capabilities.transfers === "active";
  if (!transfersActive || !account.details_submitted) {
    throw new HttpsError(
      "failed-precondition",
      "Stripe is still verifying this worker's payout account. Please try again later or choose another worker."
    );
  }
  return accountId;
}

async function claimAcceptLock(jobRef, uid, workerId) {
  return db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(jobRef);
    if (!snapshot.exists) {
      throw new HttpsError("not-found", "The job could not be found.");
    }

    const job = snapshot.data() || {};
    if (job.postedBy !== uid) {
      throw new HttpsError("permission-denied", "You can only accept workers for jobs you posted.");
    }
    if (job.status !== "open") {
      if (job.status === "accepted" && job.acceptedWorkerId === workerId) {
        return { job, alreadyAccepted: true };
      }
      throw new HttpsError("failed-precondition", "This job is no longer open.");
    }
    if (!candidateFromJob(job, workerId)) {
      throw new HttpsError("failed-precondition", "That worker hasn't applied for this job.");
    }

    const lock = job.acceptInProgress;
    const lockedAt = lock && lock.at && typeof lock.at.toMillis === "function" ? lock.at.toMillis() : 0;
    if (lock && Date.now() - lockedAt < ACCEPT_LOCK_MS) {
      throw new HttpsError(
        "failed-precondition",
        "This job is already being accepted. Please wait a moment and try again."
      );
    }

    transaction.update(jobRef, {
      acceptInProgress: { workerId, by: uid, at: timestampNow() },
    });
    return { job, alreadyAccepted: false };
  });
}

async function releaseAcceptLock(jobRef) {
  try {
    await jobRef.update({ acceptInProgress: admin.firestore.FieldValue.delete() });
  } catch (error) {
    if (!isFirestoreNotFound(error)) {
      logger.warn("Could not release accept lock", { jobId: jobRef.id, error: error.message });
    }
  }
}

// Moves an open job to "accepted" for the given worker and creates its
// completion code in the poster-only private subcollection.
async function markJobAccepted(jobId, workerId, extra = {}) {
  const jobRef = db.collection("jobs").doc(jobId);
  const codeRef = completionCodeRef(jobId);

  return db.runTransaction(async (transaction) => {
    const snapshot = await transaction.get(jobRef);
    if (!snapshot.exists) return { accepted: false, reason: "missing" };

    const job = snapshot.data() || {};
    if (job.status === "accepted" && job.acceptedWorkerId === workerId) {
      if (extra.paymentIntentId && job.paymentIntentId && job.paymentIntentId !== extra.paymentIntentId) {
        return { accepted: false, reason: "duplicate" };
      }
      return { accepted: true, alreadyAccepted: true };
    }
    if (job.status !== "open") return { accepted: false, reason: "not_open" };

    const candidate = candidateFromJob(job, workerId);
    if (!candidate) return { accepted: false, reason: "not_candidate" };

    transaction.set(codeRef, {
      code: generateCompletionCode(),
      workerId,
      failedAttempts: 0,
      createdAt: timestampNow(),
    });
    transaction.update(jobRef, {
      ...extra,
      status: "accepted",
      acceptedWorkerId: workerId,
      acceptedCandidate: acceptedCandidateData(candidate),
      acceptedAt: timestampNow(),
      completionCode: admin.firestore.FieldValue.delete(),
      acceptInProgress: admin.firestore.FieldValue.delete(),
      updatedAt: timestampNow(),
    });
    return { accepted: true, alreadyAccepted: false };
  });
}

async function refundHeldIntent(intent, reason) {
  try {
    await stripe().refunds.create(
      {
        payment_intent: intent.id,
        reason: "requested_by_customer",
        metadata: { kind: "job_payment_refund", jobId: intent.metadata.jobId, reason },
      },
      { idempotencyKey: `job-hold-refund-${intent.id}` }
    );
    logger.warn("Refunded held job payment", { paymentIntentId: intent.id, reason });
    return true;
  } catch (error) {
    if (error && error.code === "charge_already_refunded") return true;
    throw error;
  }
}

// Called once a hold PaymentIntent has succeeded, from the app or the
// webhook. Accepts the worker, or refunds the charge if the job changed.
async function finalizeHeldJobPayment(intent) {
  const metadata = intent.metadata || {};
  const { jobId, workerId } = metadata;
  if (!jobId || !workerId) return { accepted: false, reason: "metadata" };

  const totalPence = Number(intent.amount);
  const platformPence = Number(metadata.platformFeePence || 0);
  const workerPence = totalPence - platformPence;
  const chargeId = idOf(intent.latest_charge);

  const result = await markJobAccepted(jobId, workerId, {
    paymentStatus: "held",
    paymentIntentId: intent.id,
    stripeChargeId: chargeId,
    payoutAccountId: metadata.payoutAccountId || null,
    platformFee: fromPence(platformPence),
    workerPayout: fromPence(workerPence),
    heldAt: timestampNow(),
    paymentFailureReason: admin.firestore.FieldValue.delete(),
  });

  if (result.accepted && !result.alreadyAccepted) {
    await db.collection("transactions").doc(`job_${jobId}`).set(
      {
        type: "job_payment",
        flow: "hold",
        businessId: metadata.businessId || null,
        workerId,
        jobId,
        amount: fromPence(totalPence),
        amountPence: totalPence,
        currency: intent.currency || CURRENCY,
        platformFee: fromPence(platformPence),
        platformFeePence: platformPence,
        workerAmount: fromPence(workerPence),
        workerAmountPence: workerPence,
        stripePaymentIntentId: intent.id,
        stripeChargeId: chargeId,
        destinationAccountId: metadata.payoutAccountId || null,
        status: "held",
        heldAt: timestampNow(),
        createdAt: timestampNow(),
        updatedAt: timestampNow(),
      },
      { merge: true }
    );
  }

  if (!result.accepted) {
    // The job was cancelled, filled or changed while the card was being
    // charged. Never keep money for a job that wasn't accepted.
    await refundHeldIntent(intent, result.reason);
  }

  return result;
}

async function requiresActionResponse(intent, customerId, apiVersion, split, message) {
  const ephemeralKey = await ephemeralKeyForCustomer(customerId, apiVersion);
  return {
    accepted: false,
    requiresAction: true,
    clientSecret: intent.client_secret,
    paymentIntentId: intent.id,
    customerId,
    ephemeralKey,
    message,
    ...splitResponse(split),
  };
}

function cardErrorMessage(error) {
  const code = error && (error.code || (error.raw && error.raw.code));
  if (code === "authentication_required") {
    return "Your bank needs you to confirm this payment.";
  }
  const reason = (error && error.message) || "Your card was declined.";
  return `${reason} You can confirm the payment or choose another card.`;
}

async function holdCardPaymentForAcceptance({ request, uid, business, job, jobId, workerId }) {
  const jobRef = db.collection("jobs").doc(jobId);
  const customerId = business.data.stripeCustomerId;
  if (!customerId || business.data.paymentSetupCompleted !== true) {
    throw new HttpsError(
      "failed-precondition",
      "Add and verify your card in payment settings before accepting a worker."
    );
  }

  const split = jobSplit(job);
  if (split.totalPence < MIN_JOB_FEE_PENCE) {
    throw new HttpsError("failed-precondition", "The job fee is too small to charge.");
  }

  const payoutAccountId = await workerPayoutAccount(workerId);
  const apiVersion = request.data && request.data.apiVersion;

  if (job.paymentIntentId) {
    let existing = null;
    try {
      existing = await stripe().paymentIntents.retrieve(job.paymentIntentId);
    } catch (error) {
      if (error.code !== "resource_missing") throw error;
    }

    if (existing && existing.metadata && existing.metadata.flow === "hold") {
      if (existing.status === "succeeded") {
        const result = await finalizeHeldJobPayment(existing);
        if (result.accepted && existing.metadata.workerId === workerId) {
          return { accepted: true, ...splitResponse(split) };
        }
        throw new HttpsError("failed-precondition", "This job is no longer open.");
      }

      if (existing.status === "processing") {
        throw new HttpsError(
          "failed-precondition",
          "A payment for this job is already processing. Please check back shortly."
        );
      }

      if (REUSABLE_INTENT_STATUSES.includes(existing.status)) {
        const sameTerms =
          existing.amount === split.totalPence &&
          existing.currency === CURRENCY &&
          existing.metadata.workerId === workerId &&
          existing.metadata.payoutAccountId === payoutAccountId;
        if (sameTerms) {
          return requiresActionResponse(
            existing,
            customerId,
            apiVersion,
            split,
            "Please confirm this payment to accept the worker."
          );
        }
        await stripe().paymentIntents.cancel(existing.id, { cancellation_reason: "abandoned" });
      }
    }
  }

  const customer = await stripe().customers.retrieve(customerId);
  const paymentMethodId =
    business.data.stripeDefaultPaymentMethodId ||
    idOf(customer && customer.invoice_settings && customer.invoice_settings.default_payment_method);
  if (!paymentMethodId) {
    throw new HttpsError(
      "failed-precondition",
      "Add and verify your card in payment settings before accepting a worker."
    );
  }

  const params = {
    amount: split.totalPence,
    currency: CURRENCY,
    customer: customerId,
    payment_method: paymentMethodId,
    payment_method_types: ["card"],
    off_session: true,
    confirm: true,
    transfer_group: `job_${jobId}`,
    description: `Job payment – ${String(job.title || "LastMinute job").slice(0, 120)}`,
    receipt_email: business.data.email || undefined,
    metadata: {
      kind: "job_payment",
      flow: "hold",
      jobId,
      businessId: uid,
      workerId,
      payoutAccountId,
      platformFeePence: String(split.platformPence),
      workerAmountPence: String(split.workerPence),
    },
  };

  let intent;
  try {
    // The accept lock already prevents a double tap from charging twice.
    intent = await stripe().paymentIntents.create(params, {
      idempotencyKey: `job-hold-${jobId}-${workerId}-${Date.now()}`,
    });
  } catch (error) {
    const failedIntent = error && error.raw && error.raw.payment_intent;
    if (error && error.type === "StripeCardError" && failedIntent) {
      await jobRef.update({
        paymentIntentId: failedIntent.id,
        paymentFailureReason: error.message || "The card payment needs your confirmation.",
        updatedAt: timestampNow(),
      });
      const fullIntent = await stripe().paymentIntents.retrieve(failedIntent.id);
      return requiresActionResponse(fullIntent, customerId, apiVersion, split, cardErrorMessage(error));
    }
    throw error;
  }

  if (intent.status === "succeeded") {
    const result = await finalizeHeldJobPayment(intent);
    if (!result.accepted) {
      throw new HttpsError(
        "failed-precondition",
        "The job changed while your card was being charged, so the payment was refunded."
      );
    }
    return { accepted: true, ...splitResponse(split) };
  }

  await jobRef.update({ paymentIntentId: intent.id, updatedAt: timestampNow() });

  if (intent.status === "processing") {
    return { accepted: false, processing: true, paymentIntentId: intent.id, ...splitResponse(split) };
  }

  return requiresActionResponse(
    intent,
    customerId,
    apiVersion,
    split,
    "Your bank needs you to confirm this payment."
  );
}

exports.acceptJobCandidate = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    const business = await requireBusiness(uid);
    const jobId = request.data && request.data.jobId;
    const workerId = request.data && request.data.workerId;
    if (!jobId || typeof jobId !== "string" || !workerId || typeof workerId !== "string") {
      throw new HttpsError("invalid-argument", "A job and a worker are required.");
    }

    const jobRef = db.collection("jobs").doc(jobId);
    const { job, alreadyAccepted } = await claimAcceptLock(jobRef, uid, workerId);
    if (alreadyAccepted) return { accepted: true };

    try {
      if (job.paymentMethod !== "card") {
        const result = await markJobAccepted(jobId, workerId);
        if (!result.accepted) {
          throw new HttpsError("failed-precondition", "This job is no longer open.");
        }
        return { accepted: true, paymentMethod: "cash" };
      }

      return await holdCardPaymentForAcceptance({ request, uid, business, job, jobId, workerId });
    } finally {
      await releaseAcceptLock(jobRef);
    }
  })
);

// After the business confirms a payment in PaymentSheet (for example 3D
// Secure), checks the PaymentIntent and accepts the worker.
exports.confirmJobAcceptance = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    await requireBusiness(uid);
    const jobId = request.data && request.data.jobId;
    const paymentIntentId = request.data && request.data.paymentIntentId;
    if (!jobId || !paymentIntentId) {
      throw new HttpsError("invalid-argument", "Job and payment references are required.");
    }

    const intent = await stripe().paymentIntents.retrieve(paymentIntentId);
    const metadata = intent.metadata || {};
    if (metadata.flow !== "hold" || metadata.jobId !== jobId || metadata.businessId !== uid) {
      throw new HttpsError("permission-denied", "This payment does not belong to that job.");
    }

    const split = {
      totalPence: Number(intent.amount),
      platformPence: Number(metadata.platformFeePence || 0),
      workerPence: Number(intent.amount) - Number(metadata.platformFeePence || 0),
    };

    if (intent.status === "succeeded") {
      const result = await finalizeHeldJobPayment(intent);
      if (!result.accepted) {
        return { accepted: false, refunded: true, ...splitResponse(split) };
      }
      return { accepted: true, ...splitResponse(split) };
    }
    if (intent.status === "processing") {
      return { accepted: false, processing: true, ...splitResponse(split) };
    }
    return { accepted: false, ...splitResponse(split) };
  })
);

// Transfers the worker's 85% from a held charge. Safe to call repeatedly:
// an existing transfer for the job is reused instead of paying twice.
async function releaseHeldJobPayment(jobId) {
  const jobRef = db.collection("jobs").doc(jobId);
  const snapshot = await jobRef.get();
  if (!snapshot.exists) return { released: false, error: "The job could not be found." };

  const job = snapshot.data() || {};
  if (job.paymentStatus === "paid") {
    return { released: true, alreadyReleased: true, transferId: job.transferId || null };
  }
  if (job.status !== "completed" || job.paymentStatus !== "held" || !job.paymentIntentId) {
    return { released: false, error: "This job's payment isn't ready to be released." };
  }

  const intent = await stripe().paymentIntents.retrieve(job.paymentIntentId, {
    expand: ["latest_charge"],
  });
  const metadata = intent.metadata || {};
  const charge = intent.latest_charge;
  const destination = metadata.payoutAccountId || job.payoutAccountId;
  const workerPence = Number(metadata.workerAmountPence || 0);

  if (intent.status !== "succeeded" || !charge || !destination || workerPence <= 0) {
    return { released: false, error: "The held payment for this job could not be found." };
  }
  if (charge.refunded || charge.amount_refunded > 0) {
    return { released: false, error: "This job's payment was refunded, so there is nothing to release." };
  }

  const transferGroup = `job_${jobId}`;
  let transfer = null;
  try {
    const existing = await stripe().transfers.list({ transfer_group: transferGroup, limit: 10 });
    transfer = existing.data.find((item) => !item.reversed && item.destination === destination) || null;

    if (!transfer) {
      const attempt = Number(job.payoutAttempts || 0);
      transfer = await stripe().transfers.create(
        {
          amount: workerPence,
          currency: intent.currency || CURRENCY,
          destination,
          source_transaction: charge.id,
          transfer_group: transferGroup,
          description: `Payout – ${String(job.title || "LastMinute job").slice(0, 120)}`,
          metadata: {
            kind: "job_payout",
            jobId,
            workerId: metadata.workerId || job.acceptedWorkerId || "",
            paymentIntentId: intent.id,
          },
        },
        { idempotencyKey: `job-payout-${jobId}-${attempt}` }
      );
    }
  } catch (error) {
    const message = (error && error.message) || "The worker payout failed.";
    logger.error("Job payout transfer failed", { jobId, error: message });
    await jobRef.update({
      payoutFailureReason: message,
      payoutAttempts: admin.firestore.FieldValue.increment(1),
      updatedAt: timestampNow(),
    });
    return { released: false, error: message };
  }

  await jobRef.update({
    paymentStatus: "paid",
    transferId: transfer.id,
    releasedAt: timestampNow(),
    paidAt: timestampNow(),
    payoutFailureReason: admin.firestore.FieldValue.delete(),
    updatedAt: timestampNow(),
  });
  await db.collection("transactions").doc(`job_${jobId}`).set(
    {
      status: "released",
      stripeTransferId: transfer.id,
      releasedAt: timestampNow(),
      paidAt: timestampNow(),
      updatedAt: timestampNow(),
    },
    { merge: true }
  );

  return { released: true, transferId: transfer.id };
}

exports.completeJob = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    await requireWorker(uid);
    const jobId = request.data && request.data.jobId;
    const code = request.data && request.data.code;
    if (!jobId || typeof jobId !== "string" || !code || typeof code !== "string") {
      throw new HttpsError("invalid-argument", "A job and its completion code are required.");
    }

    const jobRef = db.collection("jobs").doc(jobId);
    const codeRef = completionCodeRef(jobId);

    const outcome = await db.runTransaction(async (transaction) => {
      const [jobSnapshot, codeSnapshot] = await Promise.all([
        transaction.get(jobRef),
        transaction.get(codeRef),
      ]);
      if (!jobSnapshot.exists) {
        throw new HttpsError("not-found", "The job could not be found.");
      }

      const job = jobSnapshot.data() || {};
      if (job.acceptedWorkerId !== uid) {
        throw new HttpsError("permission-denied", "You can only complete jobs you were accepted for.");
      }
      if (job.status === "completed") return { job, alreadyCompleted: true };
      if (job.status !== "accepted") {
        throw new HttpsError("failed-precondition", "This job can't be completed right now.");
      }

      const codeData = codeSnapshot.exists ? codeSnapshot.data() || {} : {};
      // Jobs accepted before this change kept the code on the job itself.
      const expected = codeData.code || job.completionCode;
      if (!expected) {
        throw new HttpsError("failed-precondition", "This job has no completion code. Ask the business to contact support.");
      }
      if (Number(codeData.failedAttempts || 0) >= MAX_COMPLETION_CODE_ATTEMPTS) {
        throw new HttpsError(
          "resource-exhausted",
          "Too many incorrect codes. Ask the business to contact support."
        );
      }

      if (code.trim().toUpperCase() !== String(expected).toUpperCase()) {
        transaction.set(
          codeRef,
          { failedAttempts: admin.firestore.FieldValue.increment(1) },
          { merge: true }
        );
        return { job, wrongCode: true };
      }

      const isCard = job.paymentMethod === "card";
      let paymentStatus = "cash";
      if (isCard) {
        paymentStatus = ["held", "paid"].includes(job.paymentStatus) ? job.paymentStatus : "pending";
      }

      transaction.update(jobRef, {
        status: "completed",
        completedAt: timestampNow(),
        paymentStatus,
        completionCode: admin.firestore.FieldValue.delete(),
        updatedAt: timestampNow(),
      });
      return { job: { ...job, status: "completed", paymentStatus }, alreadyCompleted: false };
    });

    if (outcome.wrongCode) {
      throw new HttpsError("invalid-argument", "The completion code you entered is incorrect.");
    }

    const job = outcome.job;
    const response = {
      completed: true,
      alreadyCompleted: outcome.alreadyCompleted,
      paymentMethod: job.paymentMethod === "card" ? "card" : "cash",
      ...splitResponse(jobSplit(job)),
    };

    if (job.paymentMethod === "card" && ["held", "paid"].includes(job.paymentStatus)) {
      const payout = await releaseHeldJobPayment(jobId);
      response.payoutReleased = payout.released;
      if (!payout.released) response.payoutError = payout.error;
    } else if (job.paymentMethod === "card") {
      // Accepted before payments were held: the business pays from Job History.
      response.payoutReleased = false;
      response.awaitingBusinessPayment = true;
    }
    return response;
  })
);

// Retries the worker payout for a completed job whose transfer failed.
exports.releaseJobPayment = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    const jobId = request.data && request.data.jobId;
    if (!jobId || typeof jobId !== "string") {
      throw new HttpsError("invalid-argument", "A job reference is required.");
    }

    const snapshot = await db.collection("jobs").doc(jobId).get();
    if (!snapshot.exists) throw new HttpsError("not-found", "The job could not be found.");
    const job = snapshot.data() || {};
    if (job.postedBy !== uid && job.acceptedWorkerId !== uid) {
      throw new HttpsError("permission-denied", "You can't release the payment for this job.");
    }

    const payout = await releaseHeldJobPayment(jobId);
    if (!payout.released) {
      throw new HttpsError("failed-precondition", payout.error || "The payout could not be released.");
    }
    return { released: true, transferId: payout.transferId };
  })
);

// Cancels (deletes) a job. A held card payment is refunded in full first.
exports.cancelJob = onCall(
  { region: REGION, secrets: [stripeSecretKey], timeoutSeconds: 60 },
  callable(async (request) => {
    const uid = requireAuth(request);
    await requireBusiness(uid);
    const jobId = request.data && request.data.jobId;
    if (!jobId || typeof jobId !== "string") {
      throw new HttpsError("invalid-argument", "A job reference is required.");
    }

    const jobRef = db.collection("jobs").doc(jobId);
    const snapshot = await jobRef.get();
    if (!snapshot.exists) return { cancelled: true, refunded: false };

    const job = snapshot.data() || {};
    if (job.postedBy !== uid) {
      throw new HttpsError("permission-denied", "You can only cancel jobs you posted.");
    }
    if (job.status === "completed") {
      throw new HttpsError("failed-precondition", "Completed jobs can't be cancelled.");
    }

    let refunded = false;
    let refundAmount = 0;
    if (job.paymentIntentId) {
      let intent = null;
      try {
        intent = await stripe().paymentIntents.retrieve(job.paymentIntentId);
      } catch (error) {
        if (error.code !== "resource_missing") throw error;
      }

      if (intent && intent.status === "processing") {
        throw new HttpsError(
          "failed-precondition",
          "A payment for this job is still processing. Please try again in a few minutes."
        );
      }
      if (intent && intent.status === "succeeded") {
        refunded = await refundHeldIntent(intent, "job_cancelled");
        refundAmount = fromPence(intent.amount);
        await db.collection("transactions").doc(`job_${jobId}`).set(
          {
            status: "refunded",
            refundReason: "job_cancelled",
            refundedAt: timestampNow(),
            updatedAt: timestampNow(),
          },
          { merge: true }
        );
      } else if (intent && REUSABLE_INTENT_STATUSES.includes(intent.status)) {
        await stripe().paymentIntents.cancel(intent.id, { cancellation_reason: "abandoned" });
      }
    }

    await completionCodeRef(jobId).delete();
    await jobRef.delete();
    return { cancelled: true, refunded, refundAmount };
  })
);

// ---------------------------------------------------------------------------
// Stripe webhook
// ---------------------------------------------------------------------------

async function handleInvoicePaid(invoice) {
  const subscriptionId = invoiceSubscriptionId(invoice);
  if (!subscriptionId) return;

  const stripeClient = stripe();
  const subscription = await stripeClient.subscriptions.retrieve(subscriptionId);

  const uid = await syncSubscriptionToUser(subscription);

  const customerId =
    typeof invoice.customer === "string" ? invoice.customer : invoice.customer.id;

  let businessId = uid;
  if (!businessId) {
    const user = await findUserByCustomer(customerId);
    businessId = user ? user.uid : null;
  }

  if (businessId) {
    await db.collection("users").doc(businessId).set(
      {
        paymentMethod: "cash",
        paymentPlan: "cash",
        paymentSetupCompleted: true,
        subscriptionStatus: subscription.status,
        subscriptionCurrentPeriodEnd: timestampFromUnix(subscriptionPeriodEnd(subscription)),
        updatedAt: timestampNow(),
      },
      { merge: true }
    );
  }

  await db.collection("transactions").doc(`invoice_${invoice.id}`).set(
    {
      type: "subscription",
      businessId,
      amount: fromPence(invoice.amount_paid || 0),
      currency: invoice.currency || CURRENCY,
      stripeInvoiceId: invoice.id,
      stripeSubscriptionId: subscription.id,
      status: "succeeded",
      billingReason: invoice.billing_reason || null,
      paidAt: timestampNow(),
      createdAt: timestampNow(),
      updatedAt: timestampNow(),
    },
    { merge: true }
  );
}

async function handleInvoicePaymentFailed(invoice) {
  const customerId =
    typeof invoice.customer === "string" ? invoice.customer : invoice.customer.id;
  const user = await findUserByCustomer(customerId);
  if (!user) return;

  const subscriptionId = invoiceSubscriptionId(invoice);
  let subscriptionStatus = "past_due";
  if (subscriptionId) {
    try {
      const subscription = await stripe().subscriptions.retrieve(subscriptionId);
      subscriptionStatus = subscription.status;
      await syncSubscriptionToUser(subscription, user.uid);
    } catch (error) {
      logger.warn("Could not retrieve failed subscription", { error: error.message });
    }
  }

  await db.collection("users").doc(user.uid).set(
    {
      subscriptionStatus,
      updatedAt: timestampNow(),
    },
    { merge: true }
  );

  await db.collection("transactions").doc(`invoice_${invoice.id}`).set(
    {
      type: "subscription",
      businessId: user.uid,
      amount: fromPence(invoice.amount_due || 0),
      currency: invoice.currency || CURRENCY,
      stripeInvoiceId: invoice.id,
      stripeSubscriptionId: subscriptionId,
      status: "failed",
      failureMessage:
        (invoice.last_finalization_error && invoice.last_finalization_error.message) ||
        "The recurring subscription payment failed.",
      updatedAt: timestampNow(),
    },
    { merge: true }
  );
}

exports.stripeWebhook = onRequest(
  {
    region: REGION,
    secrets: [stripeSecretKey, stripeWebhookSecret],
    timeoutSeconds: 120,
  },
  async (req, res) => {
    if (req.method !== "POST") {
      res.status(405).send("Method not allowed");
      return;
    }

    const signature = req.headers["stripe-signature"];
    if (!signature) {
      res.status(400).send("Missing Stripe signature");
      return;
    }

    let event;
    try {
      event = stripe().webhooks.constructEvent(
        req.rawBody || req.body,
        signature,
        stripeWebhookSecret.value()
      );
    } catch (error) {
      logger.error("Webhook signature verification failed", error.message);
      res.status(400).send(`Webhook Error: ${error.message}`);
      return;
    }

    try {
      switch (event.type) {
        case "payment_intent.succeeded": {
          const intent = event.data.object;
          if (intent.metadata && intent.metadata.kind === "job_payment") {
            if (intent.metadata.flow === "hold") {
              await finalizeHeldJobPayment(intent);
            } else {
              await recordJobPayment(intent);
            }
          }
          break;
        }

        case "payment_intent.payment_failed": {
          const intent = event.data.object;
          if (intent.metadata && intent.metadata.kind === "job_payment") {
            if (intent.metadata.flow === "hold") {
              // The job stays open; the business can retry accepting.
              const failure =
                (intent.last_payment_error && intent.last_payment_error.message) ||
                "The card payment failed.";
              await updateJobIfExists(intent.metadata.jobId, {
                paymentFailureReason: failure,
                updatedAt: timestampNow(),
              });
            } else {
              await markJobPaymentFailed(intent);
            }
          }
          break;
        }

        case "invoice.paid":
          await handleInvoicePaid(event.data.object);
          break;

        case "invoice.payment_failed":
          await handleInvoicePaymentFailed(event.data.object);
          break;

        case "invoice.payment_action_required": {
          const invoice = event.data.object;
          const customerId =
            typeof invoice.customer === "string" ? invoice.customer : invoice.customer.id;
          const user = await findUserByCustomer(customerId);
          if (user) {
            await db.collection("users").doc(user.uid).set(
              {
                subscriptionStatus: "past_due",
                updatedAt: timestampNow(),
              },
              { merge: true }
            );
          }
          break;
        }

        case "customer.subscription.created":
        case "customer.subscription.updated":
        case "customer.subscription.deleted":
          await syncSubscriptionToUser(event.data.object);
          break;

        case "charge.refunded": {
          const charge = event.data.object;
          const intentId =
            typeof charge.payment_intent === "string"
              ? charge.payment_intent
              : charge.payment_intent && charge.payment_intent.id;
          if (intentId) {
            const intent = await stripe().paymentIntents.retrieve(intentId);
            const jobId = intent.metadata && intent.metadata.jobId;
            if (jobId) {
              // Cancelled jobs are deleted, so never recreate them here.
              await updateJobIfExists(jobId, {
                paymentStatus: "refunded",
                updatedAt: timestampNow(),
              });
              await db.collection("transactions").doc(`job_${jobId}`).set(
                {
                  status: "refunded",
                  refundedAt: timestampNow(),
                  updatedAt: timestampNow(),
                },
                { merge: true }
              );
            }
          }
          break;
        }

        default:
          logger.info("Unhandled Stripe event", { type: event.type });
      }

      res.json({ received: true });
    } catch (error) {
      logger.error("Webhook handler failed", error);
      res.status(500).send("Webhook handler failed");
    }
  }
);
