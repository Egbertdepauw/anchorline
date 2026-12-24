# Certificates log

Date: 2026-11-29. Status: draft, for Egbert's approval. Issue: #318.
Medical documents are left out on purpose; they are on the backlog as
#319, pending a discussion with beta testers.

## 1. The problem

A diver's certifications sit in an agency app, a stack of plastic cards
or the photo roll. Dive centres and boats ask for them, often for a
specific level: "Hypoxic Trimix", or a rating on a particular unit.
Anchorline already holds the logbook, so the cards that the dives earned
belong next to it.

This changes a line in `ARCHITECTURE.md`. Until now, "Insurance /
certification card storage, training records" sat under **Out of scope**.
After this change, a simple certificates log is in scope. Insurance and
training records stay out (section 9).

## 2. Goals, non-goals, anti-goals

Goals:

- One entry per certification, with these fields:
  - title;
  - organisation;
  - date;
  - certificate number;
  - diver number;
  - images or PDFs of the card or certificate;
  - a link to the organisation;
  - a link to the online certificate, if there is one.
- It syncs across devices (principle 7) and is removed when the account
  is deleted.
- Before the first certificate is added, the diver reads a short notice
  about what is stored and where.

Non-goals:

- **Medical documents** (fit-to-dive statements). The form has no medical
  type, and the notice asks the diver not to add them (section 5). #319
  covers doing this properly, with explicit consent.
- **Checking certificates** against agency databases, or reading a card by
  OCR.
- **Expiry dates and reminders** (open question 1).
- **Training records:** courses in progress, training dives, instructor
  sign-offs.

Anti-goals:

- A store privacy label that no longer matches what the app collects.
- A certificate image reaching Sentry or a log.
- Deleting a certificate, or the account, leaves its files in R2.

## 3. Data model

### 3.1 `certifications` (new, synced)

The name matches the `parent_kind = 'certification'` that the attachment
table already allows (`0004_dive_attachments.sql`).

| column | type | meaning |
|---|---|---|
| `id` | text | random |
| `owner_id` | uuid | `references auth.users(id) on delete cascade` |
| `title` | text, not null | "Advanced Mixed Gas CCR Diver" |
| `organisation` | text | "TDI", "IANTD", "GUE", "CMAS/NOB", … (free text) |
| `certified_on` | text | civil date `'2024-06-12'` or month `'2024-06'` (as #317: no time-zone shift) |
| `certificate_number` | text | |
| `diver_number` | text | the diver's member or diver number at that organisation |
| `organisation_url` | text | `https://` only |
| `verification_url` | text | the online or e-card page, `https://` only |
| `notes` | text | for example the instructor, or the unit for a CCR rating |
| `display_order` | integer | for manual sorting; null sorts by date |
| sync columns | | `created_at`, `updated_at`, `deleted_at`, `version`, `sync_status` |

Primary key `(owner_id, id)`.

The numbers are stored as text: agencies use letters, dashes and leading
zeros.

There is deliberately no field for the diver's **name**, **date of
birth** or **photo**. The card image shows them, but structured fields
would add data types to the store labels (section 6).

### 3.2 Files

Images and PDFs use the existing `dive_attachments` table with
`parent_kind = 'certification'` and `parent_id = <certification id>`. They
go through the same R2 path as dive attachments:

- the same MIME allow-list;
- the same size limits and quota;
- the same signer, uploader, downloader and cache.

A certificate can have several files, for example the front and back of a
card.

What changes:

- **`dive_attachments_dao.dart`:** queries that hard-code `parent_kind =
  'dive'` get a parent-kind parameter. The purge and restore paths in
  `dive_dao.dart` stay dive-only, and certificates get their own.
- **Worker (`worker/src/validation.ts`, `r2.ts`):** `sign-upload` accepts
  an optional `parent_kind` (default `'dive'`). The object key then
  becomes `attachments/<owner>/certification/<id>/<uuid>.<ext>`, so a
  certificate's files are kept apart from dive files. Older builds send no
  `parent_kind` and get today's key.
- **Deleting a certificate** soft-deletes its attachments with the same
  `deleted_at`, as deleting a dive does. The existing purger then removes
  the R2 objects. **Reset Everything** already covers them:
  `AttachmentObjectWiper` deletes every storage key in `dive_attachments`,
  whatever its parent kind. **Deleting the account** removes the rows
  through the `owner_id` cascade. Its R2 objects follow whatever account
  deletion does for dive files today; the plan checks that path.

Attachments are a paid cloud feature today (`docs/PRIVACY.md`, section 4).
Certificate files follow the same rule as dive files, with no new gate.

### 3.3 Links

- Only `https://` links are accepted. Anything else is refused in the form
  with "Use an https:// link".
- A link opens in the system browser (`url_launcher`, already a
  dependency), never inside a web view in the app.
- The link text is shown in full under the button, so the diver sees
  where it goes.

## 4. UI

**Where:** a **Certificates** card on the **Equipment** landing screen,
after Dive computers. A logbook tab or a "Diver" section was considered,
but the Equipment tab is where the other things a diver carries live. Open
question 2.

**List:**

- each certificate's title, organisation and date, plus the thumbnail of
  its first image;
- sorted by date, newest first, or by `display_order` once the diver has
  moved items;
- grouped by organisation when there are more than 8 (open question 3).

**Detail and edit:**

- all the fields, the files, **Add photo** (camera), **Add file** (photos
  and PDF) and the two links;
- the certificate number and diver number each have a copy button: a dive
  centre form asks for them;
- **Diver number** suggests the number last used for the same
  organisation;
- **Organisation** suggests the organisations already entered;
- **Organisation link** suggests the link last used for that organisation;
- the delete icon asks first, and the app shows **Saved** after ✓, as on
  the other equipment screens.

**Showing a card:** tapping an image shows it full-screen at the device's
brightness, for holding up at a dive centre. Viewing works offline once
the file is cached (`attachment_cache.dart`).

**Numeric input:** none. The numbers are text fields, not `NumberField`:
they are identifiers, not quantities.

## 5. The notice

The notice uses the planner warning's mechanism: `user_acknowledgements`
(#184) and a gate like `PlannerWarningGate` (`lib/ui/widgets/planner_warning.dart`).

- Subject `certificates_notice`, `kCertificatesNoticeVersion = 1`.
- It shows when the diver taps **+** for the first time, before the form
  opens. Viewing the list doesn't need it.
- **I understand** records the acknowledgement. It syncs per account, so
  the other devices don't ask again. **Not now** closes the notice without
  adding a certificate.
- When the wording changes, the version is bumped and the diver is asked
  again.

Text (version 1):

> **Before you add a certificate**
>
> Certificates you add are stored on this device and, when you're signed
> in, in Anchorline's cloud (EU) so your other devices have them.
>
> Card images and PDFs often show your name, photo and date of birth.
> They are stored like dive attachments: protected by your account, not
> end-to-end encrypted.
>
> You choose what you upload. Anchorline is designed for dive
> certifications, not medical documents. If you store a fit-to-dive
> statement or other health document, you do so by your own choice.
>
> You can delete a certificate at any time. Deleting your account removes
> them all.
>
> [I understand] [Not now]

The planner warning has a public page (`anchorline.eu/planner-warning`).
The notice doesn't need one; it is information, not a safety text.

## 6. Privacy and the stores

**App Store.** `ios/Runner/PrivacyInfo.xcprivacy`, and the App Privacy
answers in `docs/APP_STORE_SUBMISSION.md`, already declare **Photos or
Videos** and **Other User Content**: linked to the user, not used for
tracking, for App Functionality. A certificate's fields are user content
and its files are attachments, so no new data type is needed.

**Google Play.** Check the Data safety form for the same two kinds
(photos, and files and docs) before release. It isn't in the repo.

**Changes that would affect the labels:**

- a name or date-of-birth field, which would be Contact Info or Other
  Personal Info;
- a medical type, which would be Health (#319).

Both are left out by design.

**Privacy policy.** `docs/PRIVACY.md` section 3 ("Equipment data you
record") or a new section needs one paragraph. Egbert edits and
publishes it, with a new "Last updated" date. Proposed text:

> **Certificates.** Dive certifications you add: title, organisation,
> date, certificate and diver numbers, links, and the images or PDFs you
> attach. Card images may show your name, photo and date of birth. Same
> handling and legal basis as dive data; files are stored like
> attachments. Anchorline is not designed for medical documents.

**Sentry.** Nothing new. Events carry no error text (`sentryBeforeSend`),
and file bytes never pass through it.

## 7. Sync and the migration

`supabase/migrations/0031_certifications.sql`. The number follows `0029`
and `0030` from the rebreather and service specs; renumber if this lands
first. It must pass `lint_migrations.sh`.

- `certifications` with `owner_id … on delete cascade`, `primary key
  (owner_id, id)`, RLS, `revoke all` then the `grant` to `authenticated,
  service_role`, and the guarded publication line.
- An index on `certifications (owner_id, deleted_at)`.
- `notify pgrst, 'reload schema'`.

No change to `dive_attachments`: its check constraint already allows
`'certification'`.

In the app:

- **`powersync_schema.dart`:** the table.
- **`infra/powersync-sync-streams.yaml`:** a `user_data` line.
- **`cloud_data_wiper.dart` and `owner_id_backfiller.dart`:** the table.

**Order:**

1. Deploy the migration, the sync stream and the Worker change.
2. Check them live with the REST check in `ARCHITECTURE.md`.
3. Then ship the build.

**Older builds:**

- They don't see the table.
- Their attachment queries filter on `parent_kind = 'dive'`, so they don't
  show certificate files as dive files.
- Their purger and wiper only touch dive attachments. They leave
  certificate files alone, which is safe, and the new build purges them.

## 8. Testing

- **DAO:**
  - add, edit, soft-delete and restore;
  - deleting a certificate soft-deletes its attachments with the same
    `deleted_at`;
  - dive attachment queries don't return certificate files, and the other
    way round;
  - the diver-number and link suggestions per organisation.
- **Worker** (`vitest`):
  - `parent_kind` absent gives today's key;
  - `'certification'` gives the certification prefix;
  - an unknown value is a 400.
- **Validation:** `https://` only; text numbers keep leading zeros.
- **Notice:**
  - shown on the first **+**;
  - not shown again after **I understand**, also on a second device after
    sync;
  - shown again after a version bump;
  - **Not now** adds nothing.
- **Sync:**
  - the schema and stream tests;
  - the wiper and backfiller lists;
  - `lint_migrations.sh`.
- **Widgets:** the list, the detail with the copy buttons, the full-screen
  view.
- **In the app:** add a certificate with a camera photo and a PDF, view it
  offline, delete it, and check the purge.

## 9. `ARCHITECTURE.md`

The "Out of scope" line changes. From:

> - Insurance / certification card storage, training records, etc.
>   Adjacent but not core.

To:

> - Insurance, training records and course tracking. Adjacent but not
>   core. A certificates log is in scope (#318): the diver's certifications
>   with their card or certificate, no medical documents by design (#319).

## 10. User manual

- **New page:** `docs/user/certificates.md`, with screenshots and the
  notice text.
- **`equipment.md`:** the new card.

## 11. Open questions

1. **Expiry dates.** Some certifications expire: instructor ratings, O₂
   provider, first aid, some CCR unit ratings. Should there be an
   optional "valid until" field, with the due-date logic from #317?
   Proposed: yes, as a follow-up, together with #319.
2. **Where the card lives.** The Equipment tab, or a new "Diver" section
   (later with #319 and profile details)? Proposed: Equipment now.
3. **Grouping.** Group by organisation in the list, or just sort?
4. **Sharing.** A dive centre may ask you to email the card. Should there
   be a share button that exports the image or PDF through the system
   share sheet? It is local and the diver chooses, so it doesn't count as
   the "social / sharing" the out-of-scope list means. Proposed: yes.
