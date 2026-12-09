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
5. Check which migrations are pending before changing the live database. Review the list before running `db push`; this command changes the linked production project:

   ```powershell
   npx supabase migration list
   ```

   Confirm the new `20261204120000_android_push_notifications.sql` migration
   is pending. If older migrations also show as pending, stop and review that
   list first. Apply only migrations you have reviewed and intend to release.
   Push notifications require the Android push migration and the later HomeLedger
   issue-fix migration to be applied in timestamp order:

   ```powershell
   npx supabase db push
   ```

6. Add the service account JSON as the Supabase Edge Function secret. In
   PowerShell, from the repository root:

   ```powershell
   $fcmServiceAccountJson = Get-Content -Raw "$env:USERPROFILE\Downloads\homeledger-fcm-service-account.json"
   npx supabase secrets set FCM_SERVICE_ACCOUNT_JSON="$fcmServiceAccountJson"
   Remove-Variable fcmServiceAccountJson
   ```

   The command sends the value directly to Supabase; do not print it or paste it
   into chat. Supabase already provides the project URL and server key to
   Edge Functions.
7. Deploy the function:

   ```powershell
   npx supabase functions deploy softhome-push
   ```

8. Build and install the Flutter Android APK. On first signed-in use, choose **Bildirimleri aç** and allow notifications in Android. Each housemate does this on their own phone. Later, change the choice from **Profil → Telefon bildirimleri**.

## What to expect

- When an expense is saved, other registered Android phones in that home get a
  notification with the member name, expense title, and amount. The person who
  added it does not get their own push.
- Tapping the notification opens HomeLedger. In-app notifications remain
  available too.
- Android notification permission must be allowed, and the phone needs network
  access. A powered-off phone can receive the notification after it reconnects.
- The web version keeps its existing in-app notifications; this setup adds
  native Android push.
