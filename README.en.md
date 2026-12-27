<h1 align="center">
  <img src="frontend/public/yearly-icon.png" width="76" alt="">
  <br>Yearly
</h1>

<p align="center">
  <strong>Family album</strong> · iOS · Android · Web<br>A self-hosted timeline for photos, videos, Live Photos and journals.
</p>

<p align="center">
  <a href="README.md">中文</a> · <a href="#gallery">Gallery</a> · <a href="#features">Features</a> · <a href="#quick-start">Setup</a> · <a href="#mobile-installation">Apps</a> · <a href="#deployment-and-maintenance">Deploy</a>
</p>

<p align="center">
  <a href="docs/images/demo-ios-timeline.png"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/preview/ios-timeline-dark.webp"><img src="docs/images/preview/ios-timeline.webp" width="32%" alt="Three-column album with ages beside each date and the date rail open on the right"></picture></a>
  <a href="docs/images/demo-ios-preview.png"><img src="docs/images/preview/ios-preview.webp" width="32%" alt="A family photo at sunset with actions to add a note or jump to its archive date"></a>
  <a href="docs/images/demo-ios-diary.png"><picture><source media="(prefers-color-scheme: dark)" srcset="docs/images/preview/ios-diary-dark.webp"><img src="docs/images/preview/ios-diary.webp" width="32%" alt="A journal entry about a day at the beach, with its photos and video"></picture></a>
</p>

<p align="center">
  <sub>Album timeline　·　Photo viewer　·　Journal</sub>
</p>

## Gallery

Expand a section and select a screenshot to see it at full size.

<details>
<summary><strong>New uploads, family albums and profiles</strong></summary>

<p align="center">
  <a href="docs/images/demo-ios-updates.png"><img src="docs/images/preview/ios-updates.webp" width="32%" alt="Uploads grouped by batch with dots on unseen photos"></a>
  <a href="docs/images/demo-ios-family.png"><img src="docs/images/preview/ios-family.webp" width="32%" alt="People and pets with a shortcut to each album"></a>
  <a href="docs/images/demo-ios-profile.png"><img src="docs/images/preview/ios-profile.webp" width="32%" alt="Child profile with links to the timeline and age comparison"></a>
</p>

</details>

<details>
<summary><strong>Photo map, search and smart organization</strong></summary>

<p align="center">
  <a href="docs/images/demo-ios-map.png"><img src="docs/images/preview/ios-map.webp" width="32%" alt="Photo map with grouped thumbnails and a list of places"></a>
  <a href="docs/images/demo-ios-search.png"><img src="docs/images/preview/ios-search.webp" width="32%" alt="Filters and results for a search for a weekend by the sea"></a>
  <a href="docs/images/demo-ios-assistant.png"><img src="docs/images/preview/ios-assistant.webp" width="32%" alt="An administrator reviewing suggested matches before adding photos to an album"></a>
</p>

</details>

<details>
<summary><strong>Batch uploads, sharing and guest preview</strong></summary>

<p align="center">
  <a href="docs/images/demo-ios-upload.png"><img src="docs/images/preview/ios-upload.webp" width="32%" alt="Four photos ready for upload with a selected profile and batch name"></a>
  <a href="docs/images/demo-ios-share.png"><img src="docs/images/preview/ios-share.webp" width="32%" alt="Choosing profiles, a title and a link lifetime"></a>
  <a href="docs/images/demo-ios-guest.png"><img src="docs/images/preview/ios-guest.webp" width="32%" alt="A four-column guest preview of nine media items and a journal before creating a link"></a>
</p>

</details>

<details>
<summary><strong>Web sharing · The read-only timeline your guests see</strong></summary>

<a href="docs/images/demo-share-en.png"><img src="docs/images/demo-share-en.png" width="100%" alt="Read-only timeline for guests with photos, a video, a Live Photo and a journal grouped by date"></a>

</details>

Screenshots show the iPhone 15 simulator and web app with fictional profiles, dates and journals. The iOS screens are in Chinese. [Full gallery, dark mode and Pexels credits](docs/images/ios-screenshots.md)

## Features

- **Catch up on new uploads.** Open Updates on your phone or the bell on the web timeline. Even a photo taken years ago appears with the batch your family just uploaded. Start with the first unseen item or jump to its archive date. [Alerts and unread items](docs/en/family-updates.md)
- **Browse by day or place.** Group items in folders, save favorites or collapse a month. Scroll quickly or tap Timeline to show the transparent date rail on the right. You can move it to the left. Year labels sit at January 1. Tap one to reach the earliest photo or video that year, then return to your previous position. On iPhone, you can also [browse by location](docs/en/storage-and-metadata.md#ios-photo-map).
- **Follow a child’s milestones.** Create profiles for children, relatives and pets, and link an item to several profiles. Add a birthday and enable growth tracking to show the child’s age at capture beside each date. Compare photos at the same age, revisit this week in past years or browse a family yearbook. [Profiles and ages](docs/en/pets.md#ages-beside-album-dates)
- **Keep the originals.** Pause and resume batch uploads. On iPhone, a Live Photo keeps its still image and paired MOV together. Browsing uses thumbnails and previews while a private Tencent Cloud COS bucket holds the originals. [iPhone upload guide](ios/README.md)
- **Share with relatives.** Choose profiles, archive dates, a batch or individual items. Preview the guest view in four columns with up to 20 items per page and jump to any page before creating a link. Read-only links last from one hour to seven days and can be revoked early. [Sharing and access](docs/en/sharing.md)
- **Manage one family per site.** Give each person a separate account with member or read-only access. Review changes and recover deleted media or journals from the trash. [Account and management screen](docs/images/demo-ios-account.png)

> New upload alerts are on by default on mobile. iPhone uses local notifications. Background checks depend on iOS scheduling, so an alert may arrive late. Open Updates at any time to see unread items.

### Smart search and photo organization

Filter by person, pet or media type, or search for a scene such as “a weekend by the sea.” Mobile search shows text and visual matches in one grid as they arrive, with duplicates removed. Under Album → Organize, administrators can review suggested matches for people and dogs, swap shots from a burst and save [selected photos](docs/images/demo-ios-selection.png) as an editable journal. These journals are visible only to administrators by default.

Smart search is off by default. Visual search requires a server-side OpenAI key, a monthly budget, Qdrant and an indexing job. Indexing sends compressed photos or sampled video frames to OpenAI. Searches use the query and stored descriptions. [Search configuration and costs](docs/ai-search.md) · [Face matching and organization](docs/face-matching.md)

## Quick start

Local development requires Python 3.12, Node.js 22.12+, and MySQL 5.7.8+. Uploads and previews require a private Tencent Cloud COS bucket. The API and preview worker need access to its internal endpoint in the same region. [Create the MySQL database](docs/en/deployment.md#2-create-application-databases-in-mysql) · [Configure COS](docs/en/storage-and-metadata.md#tencent-cloud-cos)

1. Install dependencies and prepare the test configuration.

   ```bash
   git clone https://github.com/NiuXiangQian/yearly.git
   cd yearly
   python3.12 -m venv .venv
   .venv/bin/pip install -r backend/requirements.txt
   (cd frontend && npm ci)
   cp -n .env.test.example .env.test
   chmod 600 .env.test
   ```

2. Set the test MySQL connection, `SESSION_SECRET`, and object-storage values in `.env.test`. Use a dedicated database account and a database name ending in `_test`. Generate a random session secret locally.

   ```bash
   .venv/bin/python -c 'import secrets; print(secrets.token_urlsafe(48))'
   ```

3. Migrate the database, create the first administrator, and start the app.

   ```bash
   ./scripts/manage.sh test migrate
   ./scripts/manage.sh test create-admin your-admin-name
   ./scripts/start-local.sh
   ```

Open [http://127.0.0.1:5173/](http://127.0.0.1:5173/) to sign in. Press `Ctrl+C` to stop the frontend, API, and video preview worker together.

## Mobile installation

| Client | Build and install locally |
| --- | --- |
| [iOS 16+](ios/README.md) | Open `ios/Yearly.xcodeproj` in Xcode, select your development team and configure signing. Enable Developer Mode on your iPhone, connect it and run the app. The Home Screen name is 家庭相册. |
| [Android 8.0+](android/README.md) | Open `android/` in Android Studio, or use JDK 17 and Android SDK 34 and run `./android/gradlew -p android :app:assembleDebug` from the repository root. |

The local build produces `android/app/build/outputs/apk/debug/app-debug.apk`. Debug and Release use different signatures. To update an existing release, keep its original signing key. The `./scripts/android.sh release` script also publishes the APK over SSH.

Enter your family site’s full HTTPS address in the app, for example `https://example.com/yearly/`. Your phone must be able to reach the site and trust its certificate. Sign in with your family account.

## Deployment and maintenance

The server uses FastAPI, SQLAlchemy, Alembic and MySQL. The web client uses Vue 3 and TypeScript. The native apps use SwiftUI and Jetpack Compose.

- [Deploy a site](docs/en/deployment.md) · Use a separate `.env.production` and database for production. Nginx serves HTTPS. Systemd runs the API and preview worker.
- [Storage and metadata](docs/en/storage-and-metadata.md) · Manual corrections are stored separately from capture metadata. Generating previews leaves originals intact.
- [Backup and restore](docs/en/backup-restore.md) · Back up MySQL, the originals in COS and the checksum manifest before migrating a deployment. A manifest alone cannot restore your photos.

Run these checks separately. The full suite requires a dedicated test MySQL database. iOS checks require macOS and Xcode.

```bash
(cd frontend && npm test && npm run build)
./scripts/test.sh
./scripts/ios.sh verify
```

[Verification scope](docs/en/verification.md) · [Deployment templates](deploy/) · [Management scripts](scripts/)
