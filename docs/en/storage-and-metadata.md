# Object storage, originals, and metadata

[简体中文](../storage-and-metadata.md) | **English** · [Home](../../README.en.md)

## Tencent Cloud COS

Deploy the API and media workers in the same Tencent Cloud region as the private COS bucket. Set `COS_REGION`, `COS_BUCKET` (including the APPID suffix), `COS_SECRET_ID`, and `COS_SECRET_KEY` in the environment file.

Clients PUT parts directly to the public COS signing domain. Set `COS_CUSTOM_DOMAIN` to use an HTTPS domain bound to COS. The API, preview workers, search, and backups use `<BucketName-APPID>.cos-internal.<Region>.tencentcos.cn`. Clients use same-origin links for previews and original downloads. Verify access to the private hostname from the CVM. [COS private endpoints](https://cloud.tencent.com/document/product/436/67768)

When changing an existing site, preserve the recorded object keys and bytes, including `x-cos-meta-sha256` for originals. Copied previews are available independently. An original becomes available once its key exists in COS. Run `verify-cos` to check size, CRC64, and SHA-256 metadata.

## People and pet relationships

Profiles support all people and pets, who can share the same media or journal. The child association rules below also apply to other people and pets; see [People & pets](pets.md).

## Data flow and integrity

Clients calculate SHA-256 and CRC64/XZ and upload directly to COS. Resources up to 128 MiB use one signed PUT. Larger resources use 128 MiB parts, with a shorter final part allowed. A task with `part_size=0` uses whole-file PUT. Clients send the headers returned by the signing endpoint. The status endpoint reports whether a direct object already exists or lists uploaded parts. The API merges multipart uploads and verifies size, CRC64, and SHA-256 metadata over the private endpoint for both methods. Media appears after all resources are complete. New originals use `originals/YYYY/MM/UUID.ext`, uploaded previews use `previews/YYYY/MM/UUID.ext`, and avatars use `avatars/`. Direct PUT and multipart completion both request overwrite protection. A full backup rehashes the original bytes. [COS CRC64](https://intl.cloud.tencent.com/document/product/436/44906)

Clients resume using the parts confirmed by COS. Signatures last 15 minutes and tasks last seven days. The iOS background URLSession continues to send locally stored parts.

Lists, avatars, and journal covers use WebP thumbnails up to 480px. Details use WebP up to 1600px, and video lists use posters. The API streams and caches previews from the private COS endpoint. It streams originals from the same endpoint. `/media/{mid}/files/{fid}/url` returns a same-origin URL valid for five minutes. Use `purpose=original` to open an original or `download=true` to download it. Links support `HEAD` and single HTTP byte ranges. Trash previews use `status=deleted` and require visibility.

The server generates images and video covers in one thread and transcodes full videos in another. It attempts to extract a cover from each new original before transcoding it. During playback requests for videos and Live Photos, iOS shows the transcoding status and starts playback once the compressed preview is ready.

The separate `generate-previews` worker produces H.264 / AAC MP4 files with a long side no larger than 1280px, a short side no larger than 720px, up to 30fps, CRF 28, a 2.2 Mbps bitrate cap, and faststart. HLG / PQ inputs are tone-mapped to SDR using FFmpeg. SHA-256 deduplication lets unique videos share `previews/video-v1/{sha256}.mp4`. After generation, playback reads only the preview. The worker downloads to a temporary directory, checks size and actual SHA-256, transcodes, uploads, and removes temporary files. Cache state is stored in MySQL `video_preview`. These generated copies are excluded from original-file manifests and backups and can be regenerated. A MySQL named lock allows only one generator per database. On startup, the worker resumes interrupted `processing` tasks. It retries `failed` tasks every hour until they succeed. Use `generate-previews --retry-failed` to retry immediately. The worker automatically discovers both historical and newly completed uploads.

Images support button, wheel, and pinch zoom, plus panning when enlarged. The video player provides seeking, volume, playback speed, and fullscreen; it loads video data only after play is requested. Live Photos use the same compressed-video workflow when “播放 LIVE” (Play LIVE) is selected. The original-file button displays the file size. HEIC originals use `heic-to` compatibility decoding only when explicitly opened. Keep `worker-src 'self' blob:` in the production CSP. Unsupported previews show a message instead of automatically downloading originals. Original-video playback still depends on browser codec support; download the original to open it in a system player if needed.

To resume a browser task, select the original with the same size and SHA-256. Live Photo resources resume separately, and the media appears after the last resource completes.

Integrity errors return 409 and prevent publication. If an assembled object differs from the declaration, retain its record for investigation and create a new upload task. Daily cleanup aborts expired multipart uploads but retains completed objects for recovery and investigation. It does not automatically delete physical originals.

When the same uploader selects an original that already has a pending upload, the API returns 409 and identifies the pending media through `X-Yearly-Pending-Upload`. After confirmation, iOS sends `replace_pending_media_id` to expire that uploader’s matching pending tasks and create a new upload in one transaction. Existing cleanup handles abandoned parts. If the original upload has completed, the usual duplicate rules apply.

## Upload permissions

Upload creation and media editing accept `link_share_allowed` and `share_allowed`. Both default to `true` for new media. Set `link_share_allowed` to `false` to exclude media from share links while retaining family access. Set `share_allowed` to `false` for administrator-only viewing, including exclusion from public share links.

iOS submits restrictive choices to `POST /api/uploads/with-permissions` and uses the usual endpoints for parts and completion. Retries reuse the original permissions. A duplicate with different explicit permissions returns 409 and preserves the existing record. Apply migration `0032_link_sharing` before updating the API.

## Bucket permissions and browser CORS

- Use a private bucket. Scope the application's object and multipart permissions to `originals/`, `previews/`, and `avatars/`. Add restore permission if originals are archived.
- Use [the CORS template](../../deploy/cos-cors.xml) to allow PUT with `Content-Type`, `x-cos-meta-sha256`, and `x-cos-forbid-overwrite` from the site's exact browser origin. Add the upload signing domain to Nginx CSP's `connect-src`. Media reads stay on the site origin. [COS CORS](https://cloud.tencent.com/document/product/436/13318)
- Verify the browser's PUT destination and integrity check, then verify same-origin previews and original downloads.

## Photo metadata parsing

`exifr` uses a ranged Blob reader for EXIF / XMP / IPTC in JPEG, PNG, WebP, HEIC/HEIF, TIFF/DNG, and some TIFF-based RAW formats. Date strings are preserved so the browser does not convert timezone-free EXIF into UTC. Available Make, Model, LensModel, Software, Orientation, ISO, exposure, aperture, focal length, flash, white balance, and GPS fields are retained as parsed. Common time, coordinate, device, and dimension values are also stored separately.

Containers, vendor MakerNotes, and browser export behavior can leave fields missing. Complete parsing is not guaranteed for CR3 or vendor RAW formats. Originals can still be stored; unread fields remain unknown. Raw JSON contains what the browser actually parsed, not every vendor tag represented in the file. Metadata is limited to 1 MiB per logical media item. For larger metadata, preserve the original and inspect it offline.

Latitude and longitude come primarily from EXIF or QuickTime ISO6709. On iOS a paired Live Photo movie or the Photos library can supply a missing coordinate pair. Altitude is read where available. GPS time and direction remain in raw JSON. Manual place and GPS corrections change the database record while raw JSON retains the original values.

## iOS photo map

Tap Map on the timeline. Each time the map opens, it centers on your current location at city scale. When your location is unavailable, the map fits the coordinates of visible media. The map groups wide coverage by country or region, closer coverage by first-level administrative area such as a state or province, and nearby media by geographic proximity. The Places list opens below the map. Panning or zooming collapses the tray. Swipe up or tap the collapsed tray to reopen it. Each group is anchored to an actual capture coordinate. At street zoom up to 24 markers show up to three thumbnails each. Tap a thumbnail marker to open its full-screen gallery, then swipe to browse the group across pages. Count-only markers open the place’s media list. Use Zoom In to browse smaller areas, Back to return to the previous area, or Show All to restore the overview. Expand the media grid to browse more items, keep scrolling to load the next page, or swipe through loaded items in the preview. Filters cover people, pets, uploader, media type, and archive dates. Changes on the map preserve the timeline's filter settings.

On your first visit to the photo map, you can allow location access while using the app. A blue dot shows your position after permission is granted. Tap Current Location to zoom in on nearby media. Photo map browsing uses the capture coordinates.

The map reads coordinates saved on the media record and refreshes after that record changes. Media without a complete coordinate pair are available from the No Coordinates list, where saved place names are retained. A Live Photo counts as one item. The list and counts use active, visible family media.

In an individual media preview, open Media Actions or Media Info and choose View Capture Location. The pin marks the stored capture location. The media detail API includes an optional `capture_location` label generated from the bundled Natural Earth, Wikidata, and Audiala data. Nearby landmark labels indicate proximity, and Media Info shows when coordinates are unavailable. [Data by Audiala](https://audiala.com) · [Dataset and CC BY 4.0 license](https://github.com/audiala/open-data/tree/642436da66ccd372c858adc863aea49ca85b0999)

The photo map, the Media Info preview and the full capture map share one coordinate policy. If either the system region or time zone indicates mainland China, iOS applies GCJ‑02 once to mainland photo coordinates and camera bounds, then converts the visible area back to WGS‑84 for queries. MapKit draws its own current-location dot. Android uses WGS‑84 directly with OpenFreeMap and keeps double precision until it calculates screen positions. Both apps preserve the stored GPS coordinates, so existing photos need no reupload.

The bundled map also includes reference points for the Hall of Prayer for Good Harvests and the Asakusa neighbourhood, plus common Chinese aliases for the Eiffel Tower. [Getty CONA](https://www.getty.edu/cona/CONAFullSubject.aspx?subid=700089730) · [GeoNames](https://www.geonames.org/1865047/asakusa.html) · [Wikidata](https://www.wikidata.org/wiki/Q243)

The iOS app loads Apple MapKit. The server classifies points offline using bundled, simplified Natural Earth 5.1.2 country and first-level administrative boundaries. Unmatched coordinates still appear in geographic groups. Run `python3 scripts/build-map-boundaries.py <countries> <regions> backend/app/data/map-boundaries.jsonl.gz --ios-mainland ios/Yearly/MainlandMapBoundary.json` with `ne_10m_admin_0_countries.geojson` and `ne_10m_admin_1_states_provinces.geojson` to refresh the server and iOS boundaries. [Natural Earth v5.1.2](https://github.com/nvkelso/natural-earth-vector/tree/v5.1.2/geojson) · [Data terms](https://www.naturalearthdata.com/about/terms-of-use/)

Deploy the server before updating the iOS app. `GET /api/media/map` returns groups, counts, and camera bounds. Optional `south`, `west`, `north`, and `east` restrict the viewport in WGS‑84. Optional `include_covers=true` returns up to three `covers` each for the first 24 groups at the `local` level. Other levels return covers when the viewport has at most eight groups. A west edge greater than the east edge crosses the 180-degree meridian. `GET /api/media/map/items` pages media in the viewport, the selected group, or the No Coordinates list. Both endpoints share permission and archive-date filters. `start` is inclusive and `end` is exclusive.

## Video parsing and timestamp confidence

A bounded ISO-BMFF walker reads box ranges and skips `mdat`. Limits are depth 12, 12,000 boxes, 1 MiB per leaf, and 8 MiB of total metadata reads. Multi-gigabyte videos are not loaded entirely into memory. Common MOV / MP4 support includes `mvhd` duration, `tkhd` dimensions and rotation, `stsd` codec, `hdlr` audio tracks, `mdhd/stts` constant-frame-rate approximations, and dates, locations, and identifiers from QuickTime keyed metadata.

VFR, unusual tracks, legacy ©day or vendor-private fields, read-budget limits, and uncommon containers may prevent complete parsing. Extracted values are not always authoritative. Numeric QuickTime creation seconds remain in raw JSON; differences in vendor UTC/local conventions mean they are not forced into local capture times. Only interpretable CreationDate strings become reliable date candidates.

Timestamp priority is manual correction, EXIF DateTimeOriginal, EXIF CreateDate / reliable QuickTime CreationDate, file modification time with low confidence, then unknown. Timezone-free strings retain their local date; UTC is calculated only with an explicit offset. File modification time is interpreted in the device's current time zone and is only a fallback, not a claimed capture date.

The system stores the original time, offset, source, and a separate corrected time. Corrections do not overwrite original metadata. Clear a correction in the detail view to restore the original value. To mark a low-confidence timestamp as unknown, select “拍摄时间未知” (Capture time unknown) before uploading.

## Live Photos and iPhone limitations

Reliable pairing matches the photo's ContentIdentifier (including Apple MakerNote tag `0x0011`) with the MOV's `com.apple.quicktime.content.identifier`. Matching filenames alone do not trigger automatic pairing. A photo with a pairing identifier but no matching MOV displays “LIVE · Motion file missing” in the queue. Continuing uploads only the still photo; missing motion cannot be recovered. If the system also strips the identifier, the website cannot tell whether it was originally a Live Photo.

Without an identifier, use “手动配对” (Manual pairing) in the upload list to link a static HEIC/JPEG with its MOV. They become one logical media item with two separate `media_file` records; child associations apply to the logical item. Unpair them before uploading if needed. “播放 LIVE” (Play LIVE) immediately starts the compressed MP4 muted; sound can be enabled in the player. Each original has its own download entry; the original MOV loads only when explicitly requested.

iPhone Safari photo-picker files may be converted, exported with edits, or limited to the static resource. A web app cannot force access to PhotoKit originals and all pairedVideo resources. To preserve originals, export unmodified originals from Photos to Files and import both files. The system guarantees lossless transfer of the selected bytes, not camera-original authenticity based on extensions.

Dragging directly from Mac Photos usually supplies a still export. Use File → Export → Export Unmodified Original, then import both the photo and paired MOV; check for LIVE in the upload queue. Pairing reads Apple MakerNote identifiers and both QuickTime and ISO meta containers.

### Selection remains in the system photo picker

WebKit tracks [missing feedback while preparing multiple photos](https://bugs.webkit.org/show_bug.cgi?id=325067). The system picker can remain visible while downloading originals and converting formats, before any files reach the page. Single selections and other browsers can also be affected; this screen alone does not establish an iCloud cause. A website cannot observe this download progress or dismiss the system picker.

The upload page offers “Photo picker stuck? Paste your photos”: select photos in the Photos app → Share → Copy Photos, then return to the page, press and hold in the paste box, and choose Paste. A user-initiated paste event adds image files to the existing queue for review before upload. It bypasses the web photo picker and does not depend on the HTTPS-only programmatic clipboard API. Clipboard HTML and text are not inserted.

Pasting provides a system-generated copy that may be converted or omit the capture date and Live Photo motion. Queue items are labeled “Pasted copy”. Existing EXIF capture dates are preserved; modification-time-only or missing dates default to unknown so the copy time is not used as the capture date. Received bytes are uploaded without further compression. Use Import from Files when camera originals are required.

For batches, follow [Apple's original-download steps](https://support.apple.com/en-us/111762): select items in Photos → Share → Export Unmodified Originals, save to On My iPhone, and wait for downloading to finish. Then use Import from Files on the website and choose the system file-browsing option. There is no need to disable iCloud or download the entire library. The Files input omits the media accept filter; the upload API still validates supported formats.

File counts and hashing progress appear only after the browser delivers files. A read failure lists the affected filename while other files continue. Empty results show guidance without claiming to measure iCloud download progress.

### Native iPhone upload

Use the Upload tab in the native SwiftUI app (native login, timeline, profile filters and AVPlayer previews; no embedded website) to select many photos, videos and Live Photos in the system picker. PhotoKit reads original resource bytes, including iCloud downloads, into a bounded private cache. A Live Photo requires a matching-generation still and MOV; edited full-size fallback resources are explicitly labeled. Old web-shell sources are archived outside the app target.

Confirm filenames, sizes, original capture dates, people/pets, batch name and optional archive date before upload. The native queue persists resource/task identities, pauses in background, and resumes from authoritative server parts. It does not guarantee continued execution after force-quit. Photos metadata is kept separate from PhotoKit auxiliary values and archive dates.

The client reuses the existing upload, signing, completion, verification and deduplication API. An optional UUID `Idempotency-Key` uses receipts in existing media metadata to recover lost create responses without duplicating media. The client checks the existing upload-list endpoint's capability header before creating tasks; update the backend first. No database migration is required. Hashing uses 4 MiB blocks; upload uses the task's returned part size to choose whole-file PUT or multipart upload.

See the [Chinese iOS guide](../../ios/README.md) for architecture, tests, free Apple Personal Team installation and 7-day re-signing. See the guide and delivery report for actual build/install results; real iCloud and private-library acceptance still requires device testing. Automated checks use synthetic files and mocks only.

## Duplicate imports and child associations

Upload creation matches completed, non-recycled media by media type, original-file roles, SHA-256, and byte size. Renaming an identical original still reuses the existing record; Live Photos compare both static and motion originals. A match returns `duplicate=true`, an empty task list, and a message. The frontend shows “已存在” (Already exists), skips COS upload, preserves the existing timeline date and manual order, and merges the newly selected children into existing associations. An accompanying compatible preview is not saved again when originals already exist; the response explains this. Files with identical names but different contents remain separate. Recycled records are not automatically restored and do not replace a new upload result.

On first use, the upload page selects the child automatically if there is only one. An explicit empty “家庭时光” (Family time) selection is preserved. Child selection immediately applies to selected files whose upload tasks have not yet been created; each row shows its actual associations. Individual files can still have their associations changed in the detail view.

## Automatic duplicate detection

The preview worker scans existing media in batches and checks new uploads once their previews are ready. It compares photo composition and local details on thumbnails, and checks video duration, multiple frames, and audio samples on playback previews. Live Photos are checked against both still and motion content. Matches can span dates, folders, and upload batches.

On iOS, administrators can open Album → Organize → Suspected Duplicates to review pairs side by side and compare resolution, capture times, family associations, and active share links. Confirming a duplicate or marking a pair as different saves the decision and keeps both items. To recycle a copy, select it explicitly in the comparison view.

## Date confirmation when appending

When appending to a specified timeline date, the page checks selected files without created upload tasks before starting. It prefers a corrected local capture date, then a parsed capture / creation date. Modification-time-only dates are marked for confirmation; explicitly unknown dates are excluded. If dates differ, a dialog groups files by date and offers keeping the append date, assigning each file to its own date, or canceling. No tasks are created before confirmation. Unknown-date files stay on the append date. This changes only `timeline_date`, not original files or capture metadata. Per-day ordering follows the upload queue, subject to the default/manual-order rules below. Resumed tasks keep their previous archive date, and duplicate imports retain the existing position. The browser File API does not expose filesystem creation time; modification time must not be described as creation time.

## Daily folders

A folder belongs to one archive date and supports one level of classification, a custom name, and free ordering among the day's root-level photos and videos. By default, folders precede media that is not in a folder. Folder contents are not duplicated in the root list. The age timeline and recycle bin still show a flat media list. Child filtering searches associated media inside folders; empty folders are shared family items.

Media can be moved in bulk only into folders on the same day. Moving media to a different archive date automatically removes it from its old folder. Appending inside a folder uses the same date confirmation: keeping the day places files in the folder, while assigning their own dates puts them in those dates' root lists. Duplicate imports reuse existing media and positions without moving them automatically.

Deleting a folder removes only its classification. Its media, including recycled media, return to the day's root list; originals are unchanged. Portable backups include folders and membership and remain compatible with older manifests without folders.

## Independent avatars

Child profiles can upload JPG, PNG, WebP, or HEIC / HEIF images up to 20 MB. The selection is previewed locally and uploaded when saving the profile. The browser center-crops a square and compresses it to a JPEG no larger than 512×512, without original EXIF / GPS. Independent avatars retain only the compressed copy. Preserve the original family image through the normal media upload flow.

Avatars use private COS, whole-file integrity checks, and short-lived signed reads, isolated from regular media by `purpose=avatar`. They do not appear in media lists, calendar / age timelines, or memory counts. Objects are stored under `avatars/`, count toward actual storage, and are included in full backup / restore. An existing photo can also be used as an avatar. Replacing or clearing an avatar changes the profile reference without deleting family originals.

On iOS and Android, any account linked to a family profile can change or remove its own avatar in Account, including read-only accounts. The app uploads a photo with `purpose=avatar` using `POST /api/uploads`, then calls `PUT /api/children/{id}/avatar` with the completed avatar media ID, or with `{"avatar_media_id": null}` to remove it. The endpoint checks the current account's profile link and records the change in the audit log.

## Drag-and-drop organization and default ordering

In the calendar timeline, drag photos or videos to reorder them within a day. Dropping at the center of a same-day folder moves them inside; the left/right edges insert items in the root order. Dragging a selection moves selected media from that day. Drag a folder by its title or right-side handle to place it between photos and videos. Inside folders, multiple selected items can be reordered or dragged to the top drop area to return them to the day's root timeline. Cross-date drops do not move items; use the existing date controls to change dates.

Default media order is newest effective local capture time first, with manual corrections taking precedence. Equal timestamps use descending record ID; unknown times go last. Ordinary uploads preserve this rule; only manually adjusting the upload queue saves custom ordering. “恢复默认排序” (Restore default order) in the date bar clears custom order for that day's folders and all active media, including folder contents. Folders return to the beginning and media follow capture time. The same action inside a folder resets only that folder. Reset includes unloaded or filtered-out content, as stated in its confirmation. It does not change folder membership, original metadata, or other dates.

Root-level mixed ordering is saved through `POST /api/timeline/reorder`, identifying each item by both `kind` and `id`. The server calculates order against the complete day, preserving filtered-out and unloaded items. Existing media/folder reorder endpoints use the same root ordering rules; folder contents retain independent ordering. This reuses `sort_order` fields and requires no additional database migration.
