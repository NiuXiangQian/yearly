# Family uploads and memories

[简体中文](../family-updates.md) · [Home](../../README.en.md)

[Album](../images/demo-ios-timeline.png) · [Updates](../images/demo-ios-updates.png) · [Photo viewer](../images/demo-ios-preview.png)

Open **Updates** in the bottom bar on iPhone or Android, or the bell on the web timeline. Uploads from other accounts appear newest first. The apps group photos and videos by upload confirmation, even if the album labels match. Tap the unread count to start with the first unread photo. Tap a still photo to hide or show the controls. Open the archive date below a photo to find it on the timeline, then go back to the same photo. Use a separate account for each person. Read status follows the account across devices. An item becomes read when its photo, video poster or first frame appears on the active page. Failed previews can be retried. Preloading adjacent items leaves them unread. The batch total includes all items visible to your account across pages, even when filtering for unread items. Bulk actions only mark the loaded entries. Items that are no longer visible disappear from the inbox. Uploads before this feature went live do not generate notifications. A Live Photo creates one entry when both resources pass verification. Avatars, duplicates and unfinished uploads do not generate entries.

**Recently added** includes your own uploads. **This upload** lists successful additions by confirmation. Retries stay in the original batch. Failed, cancelled and duplicate items are excluded. Adding an old photo leaves it on its archive day.

## Alerts

- Each confirmation creates one batch. Each receiving client gets one alert after the entire batch finishes. Tap the uploader’s name and counts to see just that batch. Paused and retrying items keep the batch open. Duplicates, cancellations and inaccessible items do not count. A Live Photo counts once.
- The account nickname takes priority. With one active child profile, a Chinese family title such as 爸爸 can appear as 糖果的爸爸. With multiple children, set the preferred display name as the account nickname. Lock screen previews may show this name and the counts.

- On iPhone and Android, alerts for new family uploads are on by default. Allow notifications when prompted after sign-in. Tap the bell in **Updates** to turn them off. The app remembers your choice. The apps check about every 30 seconds in the foreground. Tap the alert above the tab bar to see new uploads. Dismissing the alert leaves the photos unread.
- Local notifications depend on iOS background refresh and can be delayed. This build does not use APNs remote notifications. Android also relies on system scheduling for background checks.
- For web push on iOS 16.4 or later, open the family site in Safari, choose **Share → Add to Home Screen**, open the new icon, sign in and enable notifications in the inbox. Grant permission separately on each device. Choose one alert channel to avoid duplicate reminders. Re-enable web push after signing out or when starting a new session.
- The site needs HTTPS, an accurate `ALLOWED_ORIGIN` and both `manifest.webmanifest` and `family-sw.js` in the app’s base path. Run migrations through `0041_upload_batches` and install the pinned backend requirements. When `WEB_PUSH_PRIVATE_KEY_PATH` is unset the in-app inbox still works.
- Generate a dedicated P-256 VAPID key once with `openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256` under `umask 077`. Keep the PEM file private, outside the web root. Mount it read-only and point `WEB_PUSH_PRIVATE_KEY_PATH` at the path inside the API container. Keep the key stable across releases. Never publish it, include it in a portable manifest or upload it to media storage.
- The API checks every 5 seconds and can send alerts about 15 seconds after completion. It rechecks the user, session, unread status and media visibility. One encrypted event can carry up to six batch IDs with display names, media counts and receipt cursors. Each batch has a separate notification. No media, filenames or access links are included. Only approved Apple, Google and Mozilla subscription endpoints are accepted. Redirects are disabled. Temporary failures have bounded retries. Expired subscriptions are removed. The service worker does not cache content.

## Browsing

The mobile album groups photos by date in a three-column grid. Open Recently Added, Favorites or Map at the top. In Family, tap a portrait or name for photos, or Profile for details. Administrators can open Organize in Album or Smart Organization under Me to review matches and select highlights.

If your account is linked to a family profile, open **Memories with me** from the family page. Add your own profile to the timeline filter to find memories with both you and the selected people.

Open a new diary from the same date and original selection to resume its local draft. Drafts are scoped to the site and account. They retain text, dates, people, pets, media order, cover and visibility. Check any warning about unavailable attachments or profiles. Choose visibility explicitly if the draft has no setting. When family visibility and link sharing are off, only administrators can see the saved diary, even if a member wrote it.

Personal yearbooks and past-week memories respect hidden people, dates and photos. Restoring hidden items affects only those listed on your device. If another device changes the same monthly cover, refresh and select again. Opening an age comparison from a profile selects that child in the first column. Choose a new monthly cover or print a yearbook on the web. Compare children at the same age using a birthday and a known capture date. Reversible burst grouping can collapse three or more eligible photos from the same account and camera in a ten-second interval on days with more than eight entries. Multi-select shows all originals.

Family notes follow the visibility of the underlying item. Editors can add notes and edit their own. Administrators can also edit other notes. Drafts stay on the device. Public shares omit notes. Portable manifests include saved notes and map authors to the target account on restore. They omit personal settings, inbox entries and push subscriptions. Storage health reports successful CLI backups and metadata checks, with no automatic scan.

Text search covers titles, locations, batches, notes on the media record and journal text even if scene search is unavailable. New video indexes may include a playback offset when a matching scene has a verified sample timestamp. No automatic reanalysis of previously indexed videos is required.

## Authenticated API

Paths below are relative to `/api`. Writes require origin and CSRF checks.

| Route | Contract |
| --- | --- |
| POST `/uploads`, `/uploads/with-permissions` | All items in a confirmation share an `upload_batch` with a UUID `id` and logical item count `size`. Keep the group and per-item idempotency key across retries. |
| POST `/family/upload-batches/{batch_id}/finish` | The owner sends the actual positive count `completed` when the queue has settled with skips or cancellations. Idempotent. Full batches close automatically. All-skipped batches require no request. |
| GET `/family/updates/summary` | Unread count and latest visible unread ID. With `after`, returns up to 20 unread `batches` including `batch_id`, `uploader`, `photos`, `videos` and the next per-device receipt cursor `last_id`. |
| GET `/family/updates` | Optional `batch_id`, `unread_only`, `before`, `limit`. Use `next_cursor` for older entries. Each row includes `upload_batch_id`, `upload_batch_total` (all visible items in the batch), `notice_id`, `unread` and `uploaded_at` |
| POST `/family/updates/read` | `ids` holds 1–200 notification IDs. Idempotent |
| POST `/family/selection` | `ids` holds 1–200 media IDs in display order. Hidden items are omitted |
| GET, PUT, DELETE `/family/push` | Availability and public key, registration with a PushSubscription, removal for this session |
| GET, PATCH `/family/preferences` | `enabled`, `hidden_media`, `hidden_profiles`, `hidden_days`, `covers` keyed by year and month |
| GET `/family/memories` | `today=YYYY-MM-DD`, optional `year` for yearbook and `month` with `offset` for cover choices |
| GET, POST `/family/media/{id}/notes`, PUT `/family/media/{id}/notes/{note_id}` | Page via `before`. Writes take `text` with a 500-character limit |
| GET `/family/health` | Administrators only. Returns `complete`, `pending`, `bytes` and `checks` |
| GET `/timeline` | Use `years_only=true` for years, `date_basis=upload` for recent uploads or `date_basis=capture` with one `child_id`, `age_months` and `age_span=year` or `month` |
| POST `/shares/preview`, `/shares/{id}/copy/preview` | Preview in pages of 40 via `offset`. Supply `preview_revision` when creating or copying. If membership or ordering changes, HTTP 409 requires another preview |

### Updating recall preferences

`PATCH /api/family/preferences` accepts one change and returns the merged preferences. The server serializes updates per account.

- Send `{"kind":"enabled","value":false}` to disable past-week memories.
- To hide dates, send `{"kind":"hidden_days","hidden":true,"values":["2026-04-03"]}`. Use numeric IDs for `hidden_media` and `hidden_profiles`. Set `hidden` to `false` and include only the values to restore.
- To replace a monthly cover, send `{"kind":"cover","month":"2026-04","media_id":25,"previous_id":12}`. Send `null` for `previous_id` when no cover was selected. A conflicting change for the same month returns 409. Repeating the same selection succeeds.
