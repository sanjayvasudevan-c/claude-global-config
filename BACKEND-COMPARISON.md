# Library-CIT: `final-branch` vs `devmain` backend

Repo: https://github.com/Raghunath-Balaji/Library-CIT

## Verdict: use `final-branch`

| | `devmain` | `final-branch` |
|---|---|---|
| Commits | 6 | 192 |
| Backend size | 1 router, about 106 lines | about 10,000 lines of Python in `library-app/backend/app/`, plus about 80 test files |
| Storage | Reads and writes a local `books.json` file | Firestore, with versioned compressed "packs" for student reads |
| Login and roles | None. Anyone can create, edit or delete books. CORS is `*` | Firebase ID-token check, roles (`admin`, `editor`, `club_owner`, `student`), college-domain check, audit log |
| Features | Book CRUD only | CMS, packs, shelf placement, catalog import, loan renewals, notices, roadmaps, requests, Tech Weekly, assistant |
| Tests | None | pytest, Jest and Firebase emulators, with a CI workflow |
| Frontend | Screens call Firestore directly. The FastAPI backend is a leftover | Same screens, reorganised into `features/` and `services/` repositories |

`devmain` is the early MVP (6 commits, last one "explore page"). `final-branch` is its direct descendant: the two share the commit `a9cd50b`, and `final-branch` then added the whole production backend. The old MVP app was deleted, and `library-app/` is now the only app. The old `devmain` endpoints still exist in `final-branch`, but only in dev mode (`app/api/dev_mock.py`).

**Build your frontend on `final-branch`.** Branch from it: `git checkout -b my-frontend origin/final-branch`.

Most of the app lives in `library-app/`, with `FEATURES.md` and `FUTURE.md` beside it. The repo root holds book summaries (`books/`, `data/`). The frontend code is in `library-app/frontend/src/`.

---

## How the backend is organised

```
Student app (Expo / React Native)
   |  reads published packs + Firestore; writes loans/requests via Firestore rules
   v
Firebase (Auth + Firestore)  <---- FastAPI (admin routes, run on the owner's PC in free edition)
```

- **Two editions**, switched by the `EDITION` env var (backend) and `EXPO_PUBLIC_EDITION` (app).
  - `free` (the default) runs on the Firebase Spark plan with no billing account. FastAPI serves admin routes only, via `backend/admin_local.py` on the owner's computer.
  - `full` turns back on Cloud Run, Cloud Scheduler, email, push and the optional ML model. These are parked and documented in `FUTURE.md`.
  - How it works: `app/edition.py` lists the routes that only exist in `full` (`FULL_ONLY_LANE_PATHS`), and `app/settings.py` refuses to start in `free` if paid config is set.
- **Router assembly**: `backend/main.py` builds the app, and `app/api/v1/__init__.py` builds the `/v1` router for the chosen edition.
- **Dev only**: the `/api/*` JSON CRUD (the old `devmain` backend) and the `/v1/dev/*` emulator helpers, mounted only when `APP_ENV=dev`.

---

## Features: what, how it was added, how it works

Paths are under `library-app/backend/` unless noted.

### 1. Auth, roles and access control
- **What**: college-email login, with the role set by an admin.
- **Added in**: `app/auth.py`, `app/roles.py`, `scripts/set_role.py` (generalised from `set_admin.py`), `POST /v1/admin/roles`, `GET /v1/me`.
- **How it works**:
  - The app sends the Firebase ID token as `Authorization: Bearer ...`.
  - `require_user`, `require_admin` and `require_roles(...)` verify the token (revocation is checked) and read the `role` custom claim.
  - `email_in_domain` only accepts the configured `COLLEGE_DOMAIN`. An empty domain denies everyone (fail closed).
  - `grant_role` sets the claim, needs a verified email, and needs a `clubId` for `club_owner`.
  - The role claim is the only source of admin rights, and an admin cannot change their own role.
  - Every role change is written to the server-only `auditLog` collection.
  - Firestore access rules are built from `firestore.rules.tmpl` by `scripts/build-rules.cjs`.
- **Frontend hook**: `App.tsx` picks the screen by role. `student` gets the map, `admin` gets the catalog screen, and `editor` and `club_owner` get the content screens.

### 2. Catalog import (4,223 titles, 22,840 copies)
- **What**: loads the Excel accession register into Firestore as titles, copies and availability.
- **Added in**: `app/catalog/` (`importer.py`, `model.py`, `plan.py`, `sections.py`), `scripts/import_catalog.py`, `scripts/first_load.py` (throttled and resumable), and the admin route `POST /v1/admin/import/register`.
- **How it works**:
  - `importer.py` is pure: it turns the workbook (`openpyxl`) into title, copy and availability documents.
  - `plan.py` works out what changed since the last import.
  - The scripts then write only the changes. There is a daily write cap to stay inside Spark limits.

### 3. Packs (the cheap way students read data)
- **What**: published content is bundled into compressed, versioned JSON files. The app downloads only the packs that changed.
- **Added in**: `app/packs/` (`builder.py`, `publisher.py`, `rebuild.py`, `catalog.py`, `content.py`, `hub.py`, `search_kinds.py`, storage back ends, `kinds/`), and `admin_packs.py` (`GET /packs`, `POST /packs/publish-pending`, `/packs/{name}/rebuild`, `/packs/{name}/rollback`).
- **How it works**:
  - `builder.py` gzips the rows and hashes them (SHA-256).
  - `publisher.py` uploads the file first and then re-points `meta/manifest`, so readers never see a half-published state. It keeps the last 5 versions so you can roll back.
  - A lock makes manifest writes single-writer.
  - Storage is pluggable: in-memory (tests), GCS (full edition) or Firestore (free edition).
  - The app reads `meta/manifest`, downloads the packs whose version changed (`services/packs/`, `fflate`), checks the hash, and caches them in AsyncStorage.
- **Frontend hook**: read data through `services/*Repository.ts`. Do not query Firestore directly for catalog, content or hub data.

### 4. CMS (content and settings)
- **What**: staff manage clubs, articles, podcasts, events, reels, roadmaps, Tech Weekly issues, topics, settings and loan rules. They can publish, unpublish and schedule content.
- **Added in**: `app/cms/` (`specs.py`, `validate.py`, `service.py`, `store.py`, `firestore_store.py`, `importers.py`, `registry.py`) and `api/v1/admin_content.py`.
- **Routes**: `POST /v1/admin/content/{type}/validate`, `/approve`, `/{id}/publish`, `/{id}/unpublish`, `/content/run-due`, `/content/remove-samples`, `/import/{type}`, `/settings`, `/loan-rules`, `/titles/{id}/topics`.
- **How it works**:
  - Each content type has a spec (`SPECS`) that drives validation. `validate.py` checks fields and references, for example that an article's topic, title and club exist.
  - `service.py` runs validate, then publish. Publishing writes the document and rebuilds the packs that depend on that type.
  - `run-due` publishes anything whose scheduled time has passed.
  - The `CmsStore` interface has Firestore and in-memory versions, which makes it testable with emulators.
  - Every action is audited.
- **Frontend hook**: the admin UI is in `features/admin/cms/` and `services/cms/`. Sample fixtures are in `seed/fixtures/cms-valid/*.json`, which is a good reference for the shape of each content type.

### 5. Loans, renewals and notices
- **What**: a student can renew once. Renewal is refused if the loan is overdue or someone else is waiting. Due-soon and overdue notices are generated.
- **Added in**: `app/ops/` (`core.py`, `service.py`, `notify.py`, `stats.py`) and `api/v1/loans.py` (`POST /v1/loans/{id}/renew`, full edition only).
- **How it works**:
  - `ops/core.py` holds pure rules with no IO. `OpsRules` has defaults of 14 loan days, 14 renewal days, 1 max renewal, a 1-day reminder lead, an overdue repeat every 3 days and at most 5 notices. Each value is clamped to safe bounds, so one bad setting cannot stop renewals.
  - Dates use IST.
  - `service.renew_loan` loads the loan, checks the owner (`not_your_loan` gives 403), applies the rules (violations give 409 with a code) and writes the new due date.
  - In the free edition the same rules run on the device (`services/loanRenewal.ts`), and notices are computed from the student's own loans.
- **Frontend hook**: `screens/CollectionsScreen.tsx`, `features/notifications/`.

### 6. Shelf placement and audit
- **What**: suggests the shelf, bay and row for a book with a reason, audits a shelf, and learns usual places.
- **Added in**: `app/shelf/` (`placement.py`, `callno.py`, `config.py`, `csvio.py`, `model_job.py`), `seed/shelf-config.json`, `scripts/seed_placement.py`, `scripts/run_shelf_model.py`.
- **How it works**:
  - `callno.py` normalises call numbers into sort keys.
  - `placement.py` fills each section in call-number order up to a fill target (`fillTarget`) and records the rule used for each placement. Anything it cannot place goes in `unplaced`.
  - `config.py` validates the shelf layout file.
  - `model_job.py` learns where each department's books usually sit, so later suggestions follow real practice.
- **Frontend hook**: `features/admin/shelf/`, `services/shelf/`.

### 7. Topics and tagging
- **What**: tags every title with topics for search and roadmaps.
- **Added in**: `app/topics/` (`tagger.py`, `vocab.py`), `scripts/tag_titles.py`, `scripts/gen_topics_seed.py`, `seed/topics/topics.csv` (365 topics).
- **How it works**: `vocab.py` holds the topic vocabulary, and `tagger.py` scores each title against it. Staff can override topics through the `POST /v1/admin/titles/{id}/topics` route.

### 8. Roadmaps and book requests
- **What**: staged reading paths with live availability and your own stages. Students request and vote for books.
- **Added in**: `app/roadmaps/` (`service.py`, `suggest.py`, `custom.py`, `requests.py`, `insights.py`, `ratelimit.py`) and `api/v1/lanes/v8.py`.
- **Routes**: `POST /admin/roadmaps/recompute`. Full edition only: `/roadmaps/custom-stage`, `/requests`, `/requests/mine`, `/requests/{id}/vote`, `/admin/requests/{id}/status`, `/insights/misses`, `/admin/insights`.
- **How it works**:
  - `recompute` reads the published catalog, content, chapters and topics packs, suggests titles for each stage (`suggest_stage`), and writes the suggestions and coverage back into the roadmap documents.
  - In the free edition, requests and custom stages run as client Firestore transactions (`requestsFree.ts`) instead of server routes.

### 9. Tech Weekly
- **What**: a weekly issue of reads and repositories, edited by staff.
- **Added in**: `app/jobs/tech_weekly.py`, `app/jobs/news_sources.py`, `api/v1/lanes/v6.py` (`POST /v1/admin/tech-weekly/draft`).
- **How it works**:
  - News sources and the note writer sit behind two interfaces (`NewsSource` and `ModelPort`), and by default they are offline and deterministic.
  - The job cleans URLs (strips tracking parameters), drops duplicates, scores usefulness for students, writes a short original note and saves up to 20 candidates into a **draft** issue.
  - It never publishes. Staff pick items in `TechWeeklyEditor` and publish through the CMS.
  - Live fetching needs `TECH_WEEKLY_LIVE=1`.

### 10. Reels
- **What**: short study cards, with optional ambient sound, a daily limit and quiet hours.
- **Added in**: `app/reels/ambient_seed.py`, `scripts/seed_ambient.py`, CMS type `reel` (templates for analogy, club, concept, fact, hook, myth, quiz, roadmap, stat, where). Sample cards: `seed/fixtures/cms-valid/reel-*.json`.
- **Frontend hook**: `features/reels/`, `services/reels/`. "Generate from book" is written but not mounted.

### 11. Assistant (no paid AI)
- **What**: answers questions from library data only.
- **Added in**: `app/assistant/` (about 20 files) and `api/v1/lanes/v9.py` (`POST /v1/assistant/ask`, `GET /v1/admin/assistant/stats`, full edition).
- **How it works**:
  - `text.py` and `lexicon.py` clean and normalise the question, and `classifier.py` infers the intent.
  - `index.py` and `retrieve.py` do BM25 retrieval over the packs.
  - `policy.py` decides what to answer, and `templates.py` writes the reply. `guard.py` filters the output.
  - Limits: 300 characters per question, 10 per minute and 100 per day per user. Nothing about the question is stored or logged.
  - `packbuild.py` builds a small intent-weight pack (about 54 KB gzipped) that the app downloads.
  - The free edition runs the same engine on the device (`features/assistant/`), tested for identical results against Python "golden" fixtures. The full edition can add an optional ONNX MiniLM model (`neural.py`, `model.py`).

### 12. Jobs, stats and notifications (parked in free)
- **Added in**: `app/api/internal/__init__.py` (`/internal/jobs/morning`, `/nightly`, `/weekly`, `/publish-due`), called by Cloud Scheduler with Google OIDC tokens.
- **What they do**: morning sends reminders, nightly runs leaderboard and stats and publishes due content, and weekly drafts Tech Weekly. In the free edition, due content is published from `admin_local.py`.

### 13. Samples and seeding (for development)
- **Added in**: `app/samples/` and `scripts/seed_emulator.py`, `seed_content.py`, `load_samples.py`.
- **Use**: load a realistic demo dataset into the Firebase emulator, so you can build the frontend without real data.

---

## Running it (for your frontend work)

```bash
git clone https://github.com/Raghunath-Balaji/Library-CIT && cd Library-CIT
git checkout final-branch
cd library-app/frontend
cp .env.example .env     # set EXPO_PUBLIC_EDITION=free and the Firebase emulator settings
npm install
npx expo start
```

Backend and tests (Python 3.12):

```bash
cd library-app/backend
pip install -r requirements.txt
APP_ENV=dev pytest
```

To run against the Firebase emulator, use `scripts/seed_emulator.py`. `infra/README.md` has the deployment steps.

## Notes
- Run `cat library-app/frontend/.env.example` first to see which variables you need.
- This summary comes from reading the code and `FEATURES.md`. I did not run the app or the test suite.
- Features marked "partial" in `FEATURES.md` (Explore and search, Title info, Dashboard) are the best places to put your frontend work. Review moderation is not built yet.
