# DARK OWL STRATEGY V3
**Wait in Silence. Strike with Precision.**

Flutter trading-alert app for XAUUSD, EURUSD, GBPUSD and BTCUSD.

## Build APK
Push to `main`, then open **Actions → Android APK Build**. Download the `dark-owl-strategy-apk` artifact from a successful run.

## Data
The app uses the Biquote REST URLs configured in `lib/main.dart`. Provider response formats and access rules may change; the app displays a data error rather than fabricating prices when a response cannot be parsed.

## Important
- Alerts only: no broker login and no automatic trade execution.
- Scanning runs while the app is open. Android may restrict background work when the app is closed.
- Push delivery needs a configured push provider and credentials; this initial build uses in-app alerts.
- Strategy logic is a prototype. Validate every setup on a demo account before considering live use. No signal is guaranteed.
