# Manchikz

The website remains the source of truth for the game. Capacitor packages the same
page for Android and iOS; the web build keeps the existing browser sign-in flow.

## Native app setup

1. Install Node.js 24 or newer and run `npm ci`.
2. Run `npm run cap:sync` after changing `index.html`.
3. Open `android` in Android Studio, or `ios/App/App.xcodeproj` in Xcode, to
   build and sign the app.

Google sign-in in native builds uses the system browser and returns to
`ir.manchikz.app://auth/callback`. Add that exact URI to the Supabase project's
Authentication URL Configuration > Redirect URLs. Keep the Google OAuth
provider's Supabase callback URL unchanged.

The app identifier and callback scheme must stay `ir.manchikz.app` in the
Capacitor configuration and both native projects.
