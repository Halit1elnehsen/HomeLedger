# Android expense notifications

HomeLedger uses Firebase Cloud Messaging (FCM) for Android notifications while
the app is in the background or closed. The app stores device tokens in the
private `softhome_private` schema. A signed-in Edge Function checks that the
caller created the expense, then sends a short notification to other members of
that same home. Receipt photos and email addresses are never included.

## One-time setup

1. In Firebase Console, create a Firebase project and register an Android app
   with package name `com.softhome.app`.
2. Download `google-services.json` and put it at
   `mobile/android/app/google-services.json`. This file is ignored by Git. The app
   builds without it, but push registration stays disabled until it is present.
   For GitHub releases, create the Actions repository secret
   `HOMELEDGER_FIREBASE_CONFIG_JSON` with the full file contents. You can add it
   without printing the contents:

   ```powershell
   $googleServicesJson = Get-Content -Raw .\mobile\android\app\google-services.json
   gh secret set HOMELEDGER_FIREBASE_CONFIG_JSON --repo Halit1elnehsen/HomeLedger --body "$googleServicesJson"
   Remove-Variable googleServicesJson
   ```

   The release workflow writes this config only on its runner and removes it
   after the job.
3. In Firebase Project Settings → Service accounts, create a private key for a
   service account that has the **Firebase Cloud Messaging API Admin** role.
   Keep the downloaded JSON private; never put it in the repository, APK, or a
   chat message.
4. Open PowerShell in the repository root. This repository does not currently
   contain a Supabase CLI config file, so initialize it once, sign in and link
   the local folder to the existing project:

   ```powershell
   npx supabase init
   npx supabase login
   npx supabase link --project-ref stcvyvqejczrlbbbzsxm
   ```

   `login` may ask for a Supabase access token. Create it from your Supabase
   account and enter it only in the terminal prompt; never send it in chat.
   Linking may ask for the database password; enter it in the terminal prompt.
   Do not paste either value into a message.
5. Check which migrations are pending before changing the live database. Recent Supabase CLI versions require `--remote` for database commands; without it, they target the local stack. Review the list before applying anything:

   ```powershell
   npx supabase migration list --remote
   ```

   Confirm only the migrations you expect are pending. The relevant sequence is
   `20261204115405_android_push_notifications.sql`, the later HomeLedger issue
   fixes, and `20261209232316_receipt_ownership_and_push_abuse_controls.sql`.
   If an earlier migration is unexpectedly pending, stop and review that list
   before applying anything. Preview the remote plan first:

   ```powershell
   npx supabase db push --remote --dry-run
   ```

   If the target and pending migrations are correct, apply them:

   ```powershell
   npx supabase db push --remote
   ```

6. Allow only the production web app origins that should call the browser
   functions. Use exact HTTPS origins, comma-separated if there is more than
   one. Android WebView and local development origins are already handled by
   the functions:

   ```powershell
   npx supabase secrets set ALLOWED_ORIGINS="https://your-homeledger-site.example"
   ```

   This setting is shared by the receipt and push functions. Never use `*` or
   put credentials in the origin list. If the web app has not been published,
   this secret can be omitted for native Android; the app WebView origin is
   already allowed.
7. Add the service account JSON as the Supabase Edge Function secret. In
   PowerShell, from the repository root:

   ```powershell
   $fcmServiceAccountJson = Get-Content -Raw "$env:USERPROFILE\Downloads\homeledger-fcm-service-account.json"
   npx supabase secrets set FCM_SERVICE_ACCOUNT_JSON="$fcmServiceAccountJson"
   Remove-Variable fcmServiceAccountJson
   ```

   The command sends the value directly to Supabase; do not print it or paste it
   into chat. Supabase already provides the project URL and server key to
   Edge Functions.
8. Confirm that the secret name `FCM_SERVICE_ACCOUNT_JSON` appears in
   `npx supabase secrets list`. The command lists names only; never display,
   copy, or share secret values.
9. Deploy both functions after the migration is applied:

   ```powershell
   npx supabase functions deploy softhome-push
   npx supabase functions deploy softhome-receipts
   ```

10. Build and install the Flutter Android APK. After a user creates a home or joins one with an invite code, HomeLedger shows a one-time explanation if notifications are not already allowed. Android's notification permission appears only if the user chooses **Bildirimleri aç**. Choosing **Şimdi değil** does not block the app. Each housemate enables notifications on their own phone; a declined permission can later be changed in Android's app notification settings.

## What to expect

- When an expense is saved, other registered Android phones in that home get a
  notification with the member name, expense title, and amount. The person who
  added it does not get their own push.
- A push can be delivered only once per expense, with a limit of 10 distinct
  expense notifications per member in a rolling one-minute window.
- Tapping the notification opens HomeLedger. In-app notifications remain
  available too.
- Android notification permission must be allowed, and the phone needs network
  access. A powered-off phone can receive the notification after it reconnects.
- The web version keeps its existing in-app notifications; this setup adds
  native Android push.
