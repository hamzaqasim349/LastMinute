# Running LastMinute in Xcode

## Requirements
- A Mac with **Xcode 16 or newer**
- iPhone or simulator on **iOS 18.5 or newer**
- An internet connection (Xcode downloads the Firebase and Stripe libraries on first open)

The backend (Firebase and Stripe test mode) is already set up and running, so nothing else needs installing.

## Steps
1. Unzip the folder and double-click **`lastminute.xcodeproj`**.
2. Wait for Xcode to finish **"Resolving Package Graph"** (bottom of the left panel). The first time takes a few minutes.
3. Select the **lastminute** project in the left panel → **lastminute** target → **Signing & Capabilities** → choose your own **Team**.
4. At the top of the window, choose a simulator (e.g. **iPhone 16**) or your connected iPhone.
5. Press **▶ Run** (or ⌘R).

### Running on your own iPhone
- Connect it with a cable and select it in step 4.
- The first time, turn on **Developer Mode** on the iPhone (Settings → Privacy & Security → Developer Mode) and restart it.
- If the iPhone says the developer isn't trusted: Settings → General → VPN & Device Management → trust your Apple ID.
- If Xcode says the bundle identifier is unavailable, change **Bundle Identifier** in Signing & Capabilities to something unique (e.g. `com.yourname.lastminute`).

## Testing payments (Stripe test mode, no real money)
- Card: **4242 4242 4242 4242**, any future expiry date, any CVC.
- Worker payout setup (Stripe's page): phone `000 000 0000`, SMS code `000000`, date of birth `01/01/1901`, address line 1 `address_full_match`, sort code `108800`, account number `00012345`.

See `STRIPE_SETUP.md` for the full payment setup and go-live steps.
