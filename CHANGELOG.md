# Changelog

Notable changes to Dewey, newest first.

The project is not versioned or released, so entries are grouped by the date
the work landed on `main` rather than by version number. Format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) loosely: each entry
says what changed from a user's point of view, not which files moved.

## 2026-12-22

### Added

- **An "Others Waiting" card shows checkouts someone else has on hold.**
  These items won't auto-renew, so their due date is when they have to go
  back. The card counts them on the dashboard and each patron page; click it
  to list only those checkouts, and click again to show everything. The
  filter combines with the format and type filters and stays on as you move
  between patrons. `/api/status` and `/api/patron/:name` accept `?waiting=1`
  too, and their stats include a `checkouts_waiting` count.

## 2026-12-09

### Fixed

- **Checkouts on a second page are no longer duplicated or mixed up.** The
  library moved its checkouts page, and its old page-2 address now shows page
  2 briefly before switching back to page 1. Dewey read page 2 while it
  switched, so a patron with more than 25 checkouts saw items from page 1
  listed twice. Page-2 items were flagged "not seen", and some rows got
  another book's author and cover. Dewey now follows the library's own link to
  each page. If a page ever repeats items from an earlier page, the scrape is
  thrown away instead of saved, and the previous data stays on screen.

### Changed

- **The format chips now count checked-out items only.** Holds no longer add
  to the number beside each format, so "DVD 3" means three DVDs at home. A
  format you only have on hold still gets a chip, at 0, and choosing it still
  shows those holds. The `types` counts from `/api/status` and
  `/api/patron/:name` change the same way.

## 2026-12-03

### Fixed

- **A patron with nothing checked out and no holds now appears in the
  header.** The header built its patron links from the items on file, so a
  new or empty account was scraped every hour but had no link to its page.
  Every patron set in `.env` is now listed, at zero if they have nothing out.

## 2026-11-30

### Added

- **The dashboard and patron pages can show a single format, such as DVDs,
  eBooks or graphic novels.** A row of chips under the page title lists every
  format in the current data, with a count beside each. Choosing one narrows
  the tables and stat cards to it. Choosing it again goes back to the whole
  group. Under Physical or Digital, only that group's formats are listed. The
  choice is kept in the URL and carries over when moving between patrons.
  `/api/status` and `/api/patron/:name` accept `?type=` (for example
  `?type=DVD`) and now return the per-format counts as `types`.

## 2026-11-20

### Changed

- **The Docker image now runs on Ruby 4.0.10** (from 4.0.9), picking up the
  fixes for Ruby's 2026-11-18 advisory: seven memory bugs in the regular
  expression engine and in string case conversion, some with proof-of-concept
  remote code execution. Dewey lowercases and matches text scraped from the
  library's site, so it is in the path. Nothing changes in how Dewey behaves.

## 2026-11-18

### Added

- **Books link to StoryGraph.** Every book, graphic novel, eBook and
  eAudiobook in the checkouts and holds tables has a "StoryGraph ↗" link
  under the author, which opens a StoryGraph search for its title and author.
  It is a search rather than the book's own page because Dewey doesn't know
  ISBNs. DVDs, CDs and magazines get no link.

## 2026-11-10

### Added

- **The dashboard and patron pages can show only physical or only digital
  items.** An All / Physical / Digital toggle beside Refresh narrows the
  tables and every stat card (overdue, due soon, ready for pickup) to the
  chosen format. The choice is kept in the URL, so it can be bookmarked and
  it carries over when moving between patrons. `/api/status` and
  `/api/patron/:name` accept the same `?format=physical|digital`.

### Fixed

- **Online magazines are now counted as digital.** They were counted as
  physical items in the stat cards' physical/digital breakdown, and would
  have appeared under the new Physical filter.

## 2026-10-26

### Changed

- **The Docker image now runs on Ruby 4.0.9** (from 4.0.6), picking up the
  October 2026 security fixes: Ruby's regex-engine memory bugs, Node 24.22.1's
  Brotli decoder fix (CVE-2026-111497) and its updated CA store, which no
  longer trusts the compromised eMudhra intermediates, and Debian's patched
  libbrotli1. Nothing changes in how Dewey behaves.

## 2026-10-20

### Added

- **Each title on the dashboard now links to its page on the library's
  catalogue**, opening in a new tab, so details, other formats and the hold
  queue are one click away. Items already on the page pick up their link at
  the next scrape.

## 2026-09-02

### Changed

- **The Docker image is 22% smaller**, 2.87GB down to 2.24GB. Gems are now
  built in a separate stage so the C toolchain needed to compile them is no
  longer shipped to production. Deploys pull faster and the server holds more
  than a couple of images at a time.

### Added

- **The header now shows how many items each family member has checked out**,
  as a count beside their name, so the split across the family is visible from
  any page without opening each patron in turn. A patron with holds but no
  checkouts shows zero.

## 2026-08-20

### Changed

- **Items now survive five missed scrapes instead of three** before being
  dropped from the interface. Two items had been recorded missing for four
  consecutive scrapes and later came back, meaning they had disappeared from
  the page and silently reappeared with nothing to indicate they had ever
  gone. A blip that long is rare, but dropping an item that is still checked
  out is worse than showing it flagged for an extra couple of hours. Set
  `MISSING_SCRAPES_BEFORE_REMOVAL` to change it.

## 2026-08-17

### Added

- **A favicon**, so Dewey is recognisable among pinned tabs instead of showing
  the browser's blank page icon. It is the same 📚 the dashboard already uses
  when a patron has nothing out.

### Fixed

- **Items sharing a due date no longer reshuffle between scrapes.** Checkouts
  borrowed together share a due date, and holds often share a queue position;
  those rows had no defined order, so they could swap places from one scrape to
  the next with nothing about them having changed. Tied items are now ordered
  by title, and by item id for two copies of the same title.

- **Fewer scrapes lost to slow library pages.** A patron's scrape was thrown
  away whenever BiblioCommons took more than 30 seconds to finish serving a
  page's images, fonts and third-party scripts, even though the item list
  itself had rendered almost immediately. Over one recent day this cost five
  scrapes across all four patrons, mostly on the second page of a long list.
  Navigations now stop waiting once the page's HTML has been parsed and wait
  on the item list instead, which is what the scrape actually reads.

### Changed

- **Scrapes are about 40% faster**, roughly 2 minutes down to 65 seconds for
  four patrons. Fixed delays after each page load were replaced with waits on
  the item list itself: `page.goto` had already returned, and the list was
  measurably present within a few hundredths of a second, so the delay was
  idling rather than letting anything settle. The scrape also uses one browser
  for the whole run instead of launching a fresh one per patron; each patron
  still gets its own browser context, so sessions stay isolated.
  `PAGE_SETTLE_SECONDS` is now the courtesy gap between requests and defaults
  to 0.5s.

## 2026-08-16

### Added

- **Renewal count on checked-out items**, shown as "2 of 4". Items auto-renew
  on their due date until they reach the library's limit, so an item at 4 of 4
  will not renew again; those are highlighted. BiblioCommons omits the label
  until an item has renewed once, which reads as zero.
- **"N people waiting"** on checked-out items another patron has requested.
  Such an item will not auto-renew however many renewals it has left, so the
  count is highlighted alongside the renewals — an item can read 0 of 4 and
  still be genuinely due.

## 2026-08-13

### Fixed

- **Times displayed in UTC.** The container runs without a timezone set, so
  "Last updated" and scrape times read several hours off — 22:10 rather than
  5:10 PM. Times now render in US Central with the zone shown, and follow
  daylight saving. Set `DISPLAY_TIME_ZONE` (or `TZ`) to use a different zone.

### Changed

- The site title in the header links back to the dashboard from any page.

## 2026-08-12

### Added

- **Back-to-top button.** Appears once the page is scrolled a screenful down
  and returns to the top. Works without JavaScript.
- **"Ready for Pickup" stat card**, counting holds waiting to be collected.
  Cards are now ordered checkouts-then-holds, with each linking to the table
  it summarises.
- **Missing-item marking.** An item the latest scrape did not return stays on
  the page, tinted and badged with how many scrapes have missed it, and is
  only dropped after `MISSING_SCRAPES_BEFORE_REMOVAL` scrapes (default 3).
  BiblioCommons intermittently serves a short list whose own page totals agree
  with it, so a single absence is not evidence an item is gone.
- **Test suite**: 117 tests covering the tracker, the data store, the
  scraper's browser-free logic, item extraction against saved BiblioCommons
  markup, and the app's scrape guard. Previously there were none.
- **CI**: a Tests workflow running the suite and StandardRB on every push and
  pull request.
- Stat cards are clickable on patron pages, not just the dashboard.
- Patron pages show only that patron's scrape failures.
- `/health` reports whether a scrape is currently running.

### Fixed

- **Truncated scrapes no longer wipe out data.** A timeout on a later page
  raised nothing, so the partial list was saved as if complete and every
  missing item was recorded as an unexpected disappearance. Roughly 22% of one
  patron's scrapes were corrupting their data this way. Such a scrape is now
  rejected and logged as a failure.
- **Holds pagination.** A patron whose holds exactly filled one page looked
  like they had a second page, because the "next page" check matched the
  "Select next month" buttons in every hold's date-picker calendar. The scrape
  then ran into an empty page and failed on nearly every run.
- **Duplicate disappearance reports.** An item missing for N scrapes recorded
  N identical disappearances, and its return was not recorded at all. Now
  reported once, with a matching event when it comes back.
- **Manual refresh could collide with a scheduled scrape**, starting a second
  concurrent login and ending the first session mid-run. `/refresh` now goes
  through the same guard as the scheduled runs.
- **Overdue items were also counted as due soon.** The two counts are now
  mutually exclusive, matching how individual rows were already coloured.
- **Mobile layout.** Tables ran off the side of the screen with no way to
  scroll to the cut-off columns. Rows now reflow into stacked cards on phones,
  and stat cards fit two across.
- Long scraper errors in the alert banner no longer push the page sideways.
- Container image attestation, which had been failing on every push to `main`
  because the job did not grant the OIDC permissions it needed.

### Changed

- **Upgraded to Ruby 4.0.6**, Node 24.19.0, Puma 8 and current gems.
  `playwright-ruby-client` is deliberately held at `~> 1.60.0`; 1.62.0 fails
  on browser launch even with its matching driver.
- GitHub Actions updated to versions that run on Node 24.
- Scrape failures are collapsed behind a count and expand on click, rather
  than filling the top of the page.

## 2026-08-11

### Fixed

- Transitions compared each scrape against the previous one rather than two
  scrapes back, which had reported items as disappeared while they were still
  present.
- Overlapping concurrent scrapes: Puma ran two workers, each with its own
  scheduler, so every scheduled scrape ran twice at once.
- Runaway pagination. BiblioCommons serves page 1 for out-of-range page
  numbers instead of a 404, so the scraper could page forever.
- Linux/Debian 13 deployment.

## 2026-08-05

### Added

- Physical vs digital breakdown on the checkout and hold stat cards.

## 2026-01-14

### Added

- Automatic thumbnail cleanup with configurable retention
  (`THUMBNAIL_RETENTION_DAYS`, default 90).

## 2026-01-13

### Added

- **SQLite item lifecycle tracking**, replacing the JSON-based missing-item
  log: snapshots of every scrape plus recorded state transitions, so
  unexpected disappearances can be told apart from normal returns.
- Alert banner surfacing recent scrape failures and their errors.
- Separate "Overdue" stat card.
- Configurable due-soon threshold (`DUE_SOON_DAYS`, default 5), and patron
  navigation is alphabetised.

## 2026-01-11

### Added

- Holds table with format, checkout-by dates and status-aware sorting: ready
  holds first by pickup deadline, then queued, then paused.
- Subtitles on scraped items, and clickable stat cards on the dashboard.

### Fixed

- Due-date comparisons use calendar days rather than 24-hour periods, so "due
  tomorrow" means tomorrow's date.

## 2026-01-09

### Changed

- Dashboard converted from a card grid to a compact table layout.
- Scraper performance and reliability work, including faster thumbnail
  extraction that no longer times out on large lists.

## 2026-01-06

### Added

- Initial release: BiblioCommons scraping for multiple patrons, a family
  dashboard and per-patron pages, a JSON API for Home Assistant, thumbnail
  caching, and scheduled scraping in Docker.
