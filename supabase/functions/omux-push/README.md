# Omux Android push

Apply the device-directory migration before the push migration and deploy the `omux-push` Edge Function in the same Omnix Supabase project. Enable Firebase Cloud Messaging for the Firebase project and give its service account permission to send FCM messages. Store its JSON in the Supabase Edge Function secret `OMUX_FIREBASE_SERVICE_ACCOUNT`.

Register the Android application ID in Firebase. Use `in.co.omnix.workspace.debug` for debug builds and `in.co.omnix.workspace` for release builds. Set the matching values from that Firebase Android app in the user's Gradle properties or pass them to Gradle with `-P`.

| Gradle property | Firebase value |
| --- | --- |
| `omux.firebase.app_id` | Android app ID |
| `omux.firebase.project_id` | Project ID |
| `omux.firebase.sender_id` | Project number |
| `omux.firebase.api_key` | Android client API key |

Android users verify their Omnix account in Control, then opt in under **Agent inbox → Turn on push alerts**. Alerts work for Macs published to the same account. Tapping an alert reuses Omux's existing connection and checks that the event still belongs to the terminal before it opens the session. If the Mac is offline, the phone displays the device picker.

## Offline tests

From the repository root, run the handler tests with Deno 2. They use synthetic account, database, and provider responses and require no credentials.

```sh
deno test --cached-only --no-prompt supabase/functions/omux-push/handler_test.ts
```
