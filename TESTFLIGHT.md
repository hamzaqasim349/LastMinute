# TestFlight text

Copy each section into App Store Connect → Last Minute Shifts → TestFlight.
Do not write passwords or contact details in this file. Enter those directly in App Store Connect.

## Beta App Description (Test Information)

Last Minute connects UK businesses that need staff at short notice with workers looking for shifts nearby.

Businesses post a job, choose from the workers who apply and pay by card or cash. Workers find nearby jobs, apply, and get paid when the job is completed.

This is a test version. All payments run in test mode, so no real money is taken or paid out. Please don't enter real card or bank details.

## What to Test (for each build)

Please try signing up, posting or applying for a job, and completing it.

You need a business account and a worker account to try the whole flow. You can use two email addresses, or team up with another tester nearby.

AS A BUSINESS
1. Sign up and choose Card or Cash.
2. When asked for a card, use the test card 4242 4242 4242 4242 with any future expiry date and any CVC.
3. Post a job, then accept a worker who applies.
4. When the work is done, give the worker the completion code shown on the job.

AS A WORKER
1. Sign up and tap "Set Up Payouts with Stripe". Use these test details:
   - Phone: 000 000 0000, SMS code: 000000
   - Date of birth: 01/01/1901
   - Address line 1: address_full_match
   - Sort code: 108800, account number: 00012345
2. Allow location access so you can see nearby jobs.
3. Apply for a job. Once accepted, enter the business's completion code in Current Jobs.

GOOD TO KNOW
- Job listings close 24 hours after they are posted.
- Workers see jobs within about 5 miles that match their skills.

Please tell us about anything confusing, broken or slow. A screenshot helps a lot.

## Beta App Review notes

Last Minute is a marketplace for in-person, short-notice work in the UK. Businesses post shifts and workers apply for them.

PAYMENTS
All payments are for real-world services performed in person, so they are handled by Stripe rather than In-App Purchase. The cash plan (£30/month) gives businesses access to hire workers for in-person jobs. This build uses Stripe test mode and no real money moves.

SIGNING IN
Two accounts are provided because the app has two sides:
- Business account: see the sign-in details provided. A test card is already saved.
- Worker account: [WORKER EMAIL AND PASSWORD - enter in App Store Connect only]. Payout setup is already complete.

HOW TO TEST THE MAIN FLOW
1. Allow location access when asked.
2. Sign in as the business and post a card job for £100 at a full address (street, town and postcode) near you, choosing "Cashier" as the required skill (the worker account has this skill).
3. Sign out, sign in as the worker, open the job and apply.
4. Sign in as the business, accept the worker and confirm the payment. A completion code appears on the job.
5. Sign in as the worker, open Current Jobs and enter the code to complete the job.

If you add a new card, use 4242 4242 4242 4242 with any future expiry date and any CVC.

LOCATION
Location is used while the app is open, to show workers which jobs are near them. A job is placed at the address the business types.
