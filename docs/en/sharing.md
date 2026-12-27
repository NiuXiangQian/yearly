# Expiring timeline shares

[简体中文](../sharing.md) | **English** · [Home](../../README.en.md)

Preview guest-visible media, journals, dates, ages and counts before creating or copying a link. Previewing creates no public URL and records no visit. Changes to the reviewed selection can require a new preview. Dynamic scopes include newly eligible items until the link expires. [API](family-updates.md)

On mobile, the guest preview shows up to 20 items per page in four columns by default. Swipe sideways or use the arrows to change pages. The outer buttons go to the first and last pages. Tap the range in the middle to jump to a page. For more than 200 items, choose a group first. Open any photo or journal to browse across pages. Closing the viewer returns to the last item you viewed and highlights it.

- **Individual items** have separate family visibility and link-sharing controls. Turning off link sharing preserves signed-in access for authorized family members.
- **Folders, timeline days and journals** hidden from family members are excluded from links. Per-item and batch restrictions still apply after a scope is made visible.
- Administrators can set a **named batch** to **Administrators only** in the iOS batch settings. This hides the whole batch from family members and existing share links, including media added later. Making the batch visible again restores access subject to each item's, folder's, and day's settings.
- A named batch also has an independent **Allow link sharing** setting. Turning it off hides the batch from public links. Signed-in family members retain access under their existing permissions. Dedicated batch links become unavailable when no shareable media remains and resume if access is restored before expiry.

In timeline filters, select **Access → Link sharing blocked** to find media you can view that is blocked from share links. Administrators can also select **Visible to administrators only** to find media hidden from family members. Both filters include restrictions inherited from a batch, folder, or archive day. The photo map uses the same access filter.

Media records in the timeline, media list and detail, photo map results, and search results include `admin_only`, which accounts for visibility restrictions from the media item, batch, folder, and archive date. On iOS, a slashed eye indicates administrator-only media, which is also excluded from share links. A lock indicates a link sharing restriction alone.

Changes apply to **all existing and new share links**. Blocking link sharing for an item or named batch preserves access for authorized family members. An administrator-only setting or a hidden parent folder or day also prevents ordinary members, including the uploader, from accessing the item through lists, details, previews, downloads or editing. Allowing sharing again does not create a link.

Click **Share timeline**:

1. Choose **Earliest, One year ago, Six months ago, or Custom date** for the start. Earliest uses the first archive date among currently shareable content. Relative dates use the local calendar and clamp to valid month-end dates (February 29 becomes February 28 one year earlier). The end date is inclusive, with a Today shortcut. Date links start with the timeline’s selected archive dates. Review and confirm any omitted filters, such as a search term, media type or a requirement that all selected people appear together.
2. **People to share** keeps the selected people and pets from the timeline. With no selection, child profiles are preselected. Check any unavailable profiles. If all are unavailable, choose people or explicitly select all content. Media and diaries linked to any selected profile appear once. Choose **All content** to include untagged items in the range. Selected-media shares on mobile can also be filtered by profile.
3. Choose **1–168 hours (up to 7 days)** from successful creation.
4. Review the guest preview, counts, photos and journal entries before creating and copying the link. Refresh the preview if content changes.
5. Revoke links under **Manage recent shares**. Members manage their own links and can share their own content. Administrators manage all links and may share all authorized content. Day-wide sharing settings require an administrator. The list shows the latest 100. Viewers cannot create or modify sharing settings.

Shares update with the timeline and saved permissions, including new content allowed for sharing. To change a link's date range, revoke it and create a new link.

Open a batch in the iOS app and choose **Share this batch** to set a title, a lifetime, and optional people. The link follows eligible media as it joins or leaves the named batch. Selecting people limits the link to media associated with at least one selected profile.

Media cards in both date-range and selected-media shares show each tagged child's display name and age at capture. Ages use the capture date, including any correction. A missing capture date, missing birthday, or disabled growth tracking omits the corresponding age.

Recipients need no account. The shared timeline follows the iOS archive layout. Authorized media from folders appear directly under their date, and folder sharing permissions still apply. Each day shows eight items at first and expands on demand. Selected-media links keep their chosen order in a flat list.

Public lists return `duration_ms` when a video has a recorded duration. The card and player show that duration before the video loads on play.

The app timeline shows each file’s cumulative views from the app, the signed-in website, and public share links. Opening or swiping to a file records one view when the photo, video poster or first frame appears. Failed previews do not count. Retrying or switching quality does not add extra views. App timeline cards update when the server confirms the view. Refresh the timeline to see views from another device or a share page.

Signed-in previews record a view with `POST /api/media/{id}/visits`, which returns `visit_count`. The public share page records a view with `POST /api/public/shares/{token}/media/{id}/visits`. The app reads each file's `visit_count` with `GET /api/timeline?include_media_visits=true`. The total includes share views recorded since migration `0035_media_share_visits`.

The **Archive** menu switches between newest first and oldest first. The browser remembers the choice. Changing direction reloads from that end while preserving manual item priority.

Tap a month to expand or collapse it. The top-right menu refreshes the timeline or expands and collapses both the months and the extra items within each day. Month headers show the number of loaded days.

The left rail appears when the share has multiple dates. Dragging follows dates already loaded, and releasing fetches an unloaded target date and opens its month. Tap a marker or use the arrow keys, Home, or End to jump. Ordinary scrolling updates the date marker.

Open media fullscreen and use swipes, arrow keys, or the previous and next buttons to browse across days. The viewer shows the item’s position within its day and the share. Journals open in a separate fullscreen reader.

The link card and the shared page use the same cover. Date-range and selected-media shares show the Yearly logo when no profiles are selected. When several profiles are selected, the cover uses up to nine avatars in profile-list order. Batch covers use the selected people and pets. With **All content**, the cover combines the avatars of people and pets linked to media the recipient can view, one tile per profile. Each profile without an available avatar gets a placeholder in its profile color. When there are no profiles for the cover, it shows the Yearly logo.

On iOS, **Generate card copy with AI** is on by default when you create a link or create a new link from an existing share. Once you confirm what you are sharing, OpenAI drafts three options in the tone of a family chat. Pick one to create the link, generate a fresh set, or tap **Create with default copy**. Tap a selected option again to clear your selection. Small shares can use eligible media titles, existing scene descriptions, display names of people linked to the media, and diary titles. For larger selections or those spanning several days, the server summarizes all eligible content after applying the selected profile filters. It uses the actual timeline span, content types, people, and activities that recur across dates. If you enter a title, the card uses it.

Generation uses the server's existing OpenAI configuration and monthly smart-search budget. A fresh round uses previous drafts for the current scope to avoid repeats. Creating the link saves the chosen copy and the sources needed to validate it. The card shows default copy if those sources leave the sharing scope or the names or associations used in the copy change. The default title uses your custom title or the selected profiles.

## Preview

On iPhone, choose the profiles and link lifetime, then check the guest preview. These examples use fictional family data.

<a href="../images/demo-ios-share.png"><img src="../images/preview/ios-share.webp" width="230" alt="Choosing profiles, a title and a link lifetime"></a>
<a href="../images/demo-ios-guest.png"><img src="../images/preview/ios-guest.webp" width="230" alt="A four-column guest preview of nine media items and a journal before creating a link"></a>

Guests see a read-only timeline with dates and ages at capture.

[![Read-only shared timeline](../images/demo-share-en.png)](../images/demo-share-en.png)

## Privacy and bandwidth

- Anyone with a link can read it. Share only with trusted recipients. This does not prevent screenshots or saving visible content.
- Public lists, date indexes, counts, and media URLs enforce scope, content permissions, expiry, revocation, and creator permissions on the server. The server selects the signed object from the authorized media record; client-supplied object paths, other file IDs, or download flags cannot expand access. Share tokens do not authenticate private original-download endpoints.
- Only compressed thumbnails and previews are served. There is no original-download entry point. Unavailable video previews ask readers to retry; they never fall back to originals.
- Media cards may include `child_ages`, with each child's display `name` and capture `age`. Regular list payloads omit accounts, child profile IDs, birthdays, original filenames, GPS, EXIF, and storage details. Recipients load covers, thumbnails, photos, videos and Live Photo previews from the family site. Previews use short-lived site URLs and the server serves cached files directly.
- **Custom titles and diary text are shared content.** Review private writing before sharing. Diaries do not expose original media associations or covers that could reveal excluded files.
- Expiry and revocation block new API access immediately. Previously issued preview URLs remain valid for at most 60 seconds, never beyond the share's remaining lifetime. Loaded or saved content cannot be recalled.
- The database stores only SHA-256 digests of random link tokens. Portable backups omit share links. Deactivating a creator or removing their editing role also disables their links. Changing a role revokes existing links. Copying another account’s link preserves its original content ownership scope.
- The frontend suppresses Referrer headers and requests no search indexing. The sample Nginx access log redacts share tokens; API access logging is disabled. Treat other proxy, monitoring, and error logs as sensitive.

## Migration

Alembic revision `0008` adds `share_allowed` to media, folders, and diaries, and stores day permissions in `timeline_day`. It removes per-link file selections and revokes old links with nonempty exclusions so their scope cannot silently expand. Portable backups retain these permissions and remain compatible with older backups. Manual initialization SQL is updated too. Migrate test and production separately:

```bash
./scripts/manage.sh test migrate
# Back up production first; run during deployment:
./scripts/manage.sh production migrate
```

Submit multiple profiles as the `profile_ids` array in `POST /api/shares`. An empty array includes all content in the selected range. Deploy with migration `0027` to preserve existing link tokens and profile scopes. For selected-media shares, the server applies the media selection, profiles, and sharing permissions together.

Migration `0029` adds batch settings to the database and portable backups. `GET /api/media-batches` searches and paginates named batches visible to the current account. `GET /api/media-batches/detail?name=…` returns the counts and dates, and `GET /api/media?batch_name=…` lists media in an exact named batch. Administrators can update `hidden`, `note`, or `timeline_date` with `PATCH /api/media-batches/settings?name=…`. A null archive date switches back to the capture date. Media responses expose the inherited `batch_hidden` restriction and retain `share_allowed` as the individual setting.

Migration `0030` adds the batch-level `share_allowed` setting and the batch share scope. Send `batch_name`, `title`, `hours`, and `profile_ids` to `POST /api/shares` to create a share with `scope: batch`. A batch name, a date range, and `media_ids` are mutually exclusive. Batch details expose `shareable_count` for the current account. Media responses expose the batch link policy as `batch_share_allowed`.

Migration `0034_share_card_copy` stores the chosen copy and its sources. `POST /api/shares/card-copy-options` takes the new sharing scope, and `POST /api/shares/{id}/copy/card-copy-options` uses the original scope. Both return three options and a `round_token` and accept `previous_round` for regeneration. `POST /api/shares` and `POST /api/shares/{id}/copy` accept an optional `card_copy` with a `round_token` and a zero-based `index`. Share history, public pages, and link previews use `card_title` and `card_description`.

The signed-in `GET /api/timeline` accepts an optional `batch_name`. Pass the full name to list individual media the account can view in that batch, including items inside folders. Totals, date indexes, and pagination use the same filters.

Deploy the backend, frontend build, and Nginx changes together. A link pointing to your own localhost is not reachable by external recipients; use a publicly reachable HTTPS deployment domain for real sharing.
