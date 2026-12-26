# Family uploads and memories

[简体中文](../family-updates.md) · [Home](../../README.en.md)

[Album](../images/demo-ios-timeline.png) · [Updates](../images/demo-ios-updates.png) · [Photo viewer](../images/demo-ios-preview.png)

Open **Updates** in the bottom bar on iPhone or Android, or the bell on the web timeline. Uploads from other accounts appear newest first. The apps group consecutive uploads from the same person and batch within ten minutes. Tap the unread count to start with the first unread photo. Tap a still photo to hide or show the controls. Open the archive date below a photo to find it on the timeline, then go back to the same photo. Use a separate account for each person. Read status follows the account across devices. Opening an item marks it read. Bulk actions only mark the loaded entries. Items that are no longer visible disappear from the inbox. Uploads before this feature went live do not generate notifications. A Live Photo creates one entry when both resources pass verification. Avatars, duplicates and unfinished uploads do not generate entries.

**Recently added** includes your own uploads. **This upload** shows the new items that completed in that batch. Adding an old photo leaves it on its archive day.

## Alerts

- On iPhone and Android, alerts for new family uploads are on by default. Allow notifications when prompted after sign-in. Tap the bell in **Updates** to turn them off. The app remembers your choice. The apps check about every 30 seconds in the foreground. Tap the alert above the tab bar to see new uploads. Dismissing the alert leaves the photos unread.
- Local notifications depend on iOS background refresh and can be delayed. This build does not use APNs remote notifications. Android also relies on system scheduling for background checks.
- For web push on iOS 16.4 or later, open the family site in Safari, choose **Share → Add to Home Screen**, open the new icon, sign in and enable notifications in the inbox. Grant permission separately on each device. Choose one alert channel to avoid duplicate reminders. Re-enable web push after signing out or when starting a new session.
- The site needs HTTPS, an accurate `ALLOWED_ORIGIN` and both `manifest.webmanifest` and `family-sw.js` in the app’s base path. Run migrations through `0040_web_push` and install the pinned backend requirements. When `WEB_PUSH_PRIVATE_KEY_PATH` is unset the in-app inbox still works.
- Generate a dedicated P-256 VAPID key once with `openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256` under `umask 077`. Keep the PEM file private, outside the web root. Mount it read-only and point `WEB_PUSH_PRIVATE_KEY_PATH` at the path inside the API container. Keep the key stable across releases. Never publish it, include it in a portable manifest or upload it to media storage.
- The API combines uploads for about 15 seconds and polls for pending deliveries every 5 seconds. It rechecks the user, session, unread status and media visibility before sending a generic encrypted event. Only approved Apple, Google and Mozilla subscription endpoints are accepted. Redirects are disabled. Temporary failures have bounded retries. Expired subscriptions are removed. The service worker does not cache content.

## Browsing

The mobile album groups photos by date in a three-column grid. Open Recently Added, Favorites or Map at the top. In Family, tap a portrait or name for photos, or Profile for details. Administrators can find Photo Assistant under Me.

If your account is linked to a family profile, open **Memories with me** from the family page. Add your own profile to the timeline filter to find memories with both you and the selected people.

Personal yearbooks and past-week memories respect hidden people, dates and photos. Choose a new monthly cover or print a yearbook on the web. Compare children at the same age using a birthday and a known capture date. Reversible burst grouping can collapse three or more eligible photos from the same account and camera in a ten-second interval on days with more than eight entries. Multi-select shows all originals.

Family notes follow the visibility of the underlying item. Editors can add notes and edit their own. Administrators can also edit other notes. Drafts stay on the device. Public shares omit notes. Portable manifests include saved notes and map authors to the target account on restore. They omit personal settings, inbox entries and push subscriptions. Storage health reports successful CLI backups and metadata checks, with no automatic scan.

Text search covers titles, locations, batches, notes on the media record and journal text even if scene search is unavailable. New video indexes may include a playback offset when a matching scene has a verified sample timestamp. No automatic reanalysis of previously indexed videos is required.

## Authenticated API

Paths below are relative to `/api`. Writes require origin and CSRF checks.

| Route | Contract |
| --- | --- |
| GET `/family/updates/summary` | Unread count and latest visible unread ID |
| GET `/family/updates` | Optional `unread_only`, `before`, `limit`. Use `next_cursor` for older entries. Each row includes `notice_id`, `unread` and `uploaded_at` |
| POST `/family/updates/read` | `ids` holds 1–200 notification IDs. Idempotent |
| POST `/family/selection` | `ids` holds 1–200 media IDs in display order. Hidden items are omitted |
| GET, PUT, DELETE `/family/push` | Availability and public key, registration with a PushSubscription, removal for this session |
| GET, PUT `/family/preferences` | `enabled`, `hidden_media`, `hidden_profiles`, `hidden_days`, `covers` keyed by year and month |
| GET `/family/memories` | `today=YYYY-MM-DD`, optional `year` for yearbook and `month` with `offset` for cover choices |
| GET, POST `/family/media/{id}/notes`, PUT `/family/media/{id}/notes/{note_id}` | Page via `before`. Writes take `text` with a 500-character limit |
| GET `/family/health` | Administrators only. Returns `complete`, `pending`, `bytes` and `checks` |
| GET `/timeline` | Use `years_only=true` for years, `date_basis=upload` for recent uploads or `date_basis=capture` with one `child_id`, `age_months` and `age_span=year` or `month` |
| POST `/shares/preview`, `/shares/{id}/copy/preview` | Preview in pages of 40 via `offset`. Supply `preview_revision` when creating or copying. If membership or ordering changes, HTTP 409 requires another preview |
