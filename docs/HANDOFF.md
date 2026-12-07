# Device checks — smoke test and pre-release checks

What the simulator gate (`scripts/verify.sh`) can't check: the camera, real OCR on a photographed
receipt, Face ID / the lock cover, Siri, "Open in…" from other apps, Home / Lock Screen widgets
(step 23), and upgrades over real data on a phone. Run these by hand on an iPhone before a build goes on the phone with real data.

## 1. Setup

- Mac with Xcode (see `AGENT_GUIDE.md` / `README.md`), `brew install xcodegen`, `xcodegen generate`,
  `open FinanceTracker.xcodeproj`, scheme `FinanceTracker`.
- For a device: an Apple ID added in Xcode > Settings > Accounts (a free personal team is enough),
  then `FinanceTracker` target > Signing & Capabilities > Team. The bundle id is
  `com.codizard.financetracker`: **never change it on a phone that has data** — iOS keeps the app's
  data under the bundle id, so a new id is a new, empty app.
- **Back up before every new build** on a phone with data (Settings → Back up, save the folder to
  Files).

## 2. Manual smoke test (26 steps)

Run on a simulator first, then the device steps (9, 11, 17, 22, 23, 24, 25) on an iPhone. Start from a fresh
install (delete the app first) or on test data — never on the real data without a backup.

1. **Onboarding (fresh install).** The app opens on a full-screen welcome. Get Started → choose a
   currency → **Start empty** → add "Chase Checking" (checking, opening 1,000). The Dashboard shows
   the welcome card. More > Categories lists the defaults (Housing, Food, Transportation with
   children; Shopping, Entertainment, Healthcare, Travel, Subscriptions, Other > Childcare; Income >
   Salary / Other Income). More > Accounts shows "Cash" and "Chase Checking". Relaunch: onboarding
   does not return.
2. **Accounts and categories.** Add "Visa" (credit card, opening −200). Add a child category
   "Pharmacy" under Healthcare. Archive it, then unarchive. Net worth on the Dashboard is 800.
3. **Expense in 3 taps.** Tap (+) → keyboard is already up on the amount → type `12.50` → type
   "Costco", pick Food > Groceries, account Chase → Save. Add a second Costco expense: tap (+), type
   `130`, tap the "Costco" suggestion chip (category and account pre-fill), Save. That is three taps
   plus the amount.
4. **Income and transfer.** Add income 2,000 (Income > Salary) to Chase. Add a transfer of 300 from
   Chase to Visa: no category field, Visa balance rises, Dashboard income/expense unchanged.
5. **Edit and delete.** Add a throwaway expense (5, Shopping). Open it, Edit, change the amount,
   Save; then Delete from the detail screen. App returns to the list without crashing; balances
   are back to what they were.
6. **Recurring.** More > Recurring: add "Rent" 1,500 monthly, start date last month, mode
   Auto-create → its past occurrence(s) appear in Transactions immediately. Add "Gym" 40 weekly,
   Remind me, start two weeks ago → "Due now" shows the oldest occurrence (the Dashboard's Upcoming
   card shows it too, with Mark paid); Mark paid creates a transaction and the next one surfaces;
   Skip advances without creating one. Pause and resume a rule. Background and reopen the app: no
   duplicate Rent transactions.
7. **Budgets.** Budgets tab: set Food 150. With 142.50 spent it shows "approaching" (≥80%); add 10
   more → "over", remaining negative. A budget on the parent includes the Groceries child. Switch
   to the previous month and back.
8. **Search and reports.** Transactions search: `>100` lists only amounts over 100 (the 130 Costco,
   the 300 transfer, the 2,000 income, the Rent rows); `Costco` lists both Costco expenses; also try
   `#tag`, `account:visa`, `type:income`, the current month as `yyyy-MM`. More > Reports: open each
   of the five reports and each period; tap a category in Spending by category to drill into its
   transactions.
9. **Receipt scan (device).** Dashboard > Scan Receipt (the camera button) → photograph a real
   receipt in portrait → "Reading receipt…" → entry form pre-filled with total, merchant, date →
   Save. The detail shows the thumbnail, full-screen viewer and recognised text. Also attach a photo
   from the library to an existing transaction.
10. **CSV export and import.** More > Import / Export > Export transactions → save to Files and
    open it (columns per `docs/DATA_FORMAT.md`). Import a file… → pick that file: it is detected as
    this app's format and the preview says every row is already in the app (nothing is added
    twice). Optionally import a Monarch or Mint export (its rows are flagged for review).
11. **Backup, restore, erase, Face ID (device).** Back up everything → save the folder to Files.
    Settings > Erase all data (two confirmations) → app is back to defaults, receipts gone. Restore
    from the backup folder → counts match, receipt images are back, no crash on any tab. Settings >
    App Lock on (authenticates first) → background the app → it locks and the app switcher shows
    the cover → unlock with Face ID; cancel once and use the Unlock button. Then Settings >
    Appearance Dark, accent Teal → lock again: the cover is dark and the Unlock button's white
    label is easy to read (THEME-2 cover acceptance; not UI-testable on a simulator without a passcode).
12. **Review queue.** The Rent rows from step 6 (and any Monarch / Mint rows from step 10) are
    flagged: the Dashboard shows "N transactions to review" and the rows have a review dot. Open the
    card: one transaction at a time, oldest first. Looks Good clears one; Edit → Save clears one,
    Edit → Cancel keeps it; Delete asks first. Transactions > Needs Review filter shows only flagged
    rows, combined with a search; swipe a row right to flag or clear it. Mark All Reviewed empties
    the queue and the card disappears.
13. **Spending vs last month.** With expenses this month and last month (enter one dated last
    month if needed), the Dashboard card shows this month so far, "vs <amount> last month" and a
    percent change. Add an expense and the numbers move.
14. **Sample data.** Settings > Load sample data → six months of transactions, extra accounts,
    recurring bills and budgets appear; no second "Cash" account. Settings > Clear sample data →
    every sample item is gone; Chase Checking, Visa and all your own transactions are untouched.
    Load it again and make a backup: the backup has no sample records (check the counts on restore).
15. **Recurring suggestions.** With sample data loaded, More > Recurring shows "Suggested" items
    (e.g. Netflix, Spotify). Add one as a reminder and one as auto-create: each becomes a
    rule starting at its next expected date, with no past transactions back-filled. Dismiss one:
    it stays gone after leaving and reopening the screen and after a relaunch.
16. **Bill calendar.** Recurring > Calendar: days with bills show dots; tap a day to list its
    bills; tap a bill to open its rule; previous/next month buttons work.
17. **Log Expense shortcut (device, plus simulator via the Shortcuts app).** With the app open on
    the Transactions list, run "Log an expense in Finance Tracker" from Siri or Shortcuts: give an
    amount and "Costco" → the dialog says "Logged …"; switch back to the app and the new row is
    already in the list, flagged for review, with Costco's last category and account. Run it again
    with the app force-quit: the row is there on next launch. Try amount 0: it is refused. Check
    whether it runs from the Lock Screen (no authentication policy is set, so that is iOS's default).
18. **VoiceOver.** Turn on VoiceOver and swipe through the Dashboard (cards read as one element
    with numbers and status, e.g. "Spending up 12 percent") and the entry form (every field and
    button has a label; the category picker and amount field are announced sensibly). Also swipe
    through one chart in Reports: each bar or slice speaks a name and value.
19. **Largest Dynamic Type.** Settings > Accessibility > Larger Text at the maximum size: the entry
    form's amount and fields stay usable without clipped text; on Budgets, check that amounts and
    the status text are readable, not truncated.
20. **App lock over an open sheet (device or simulator with passcode).** With the lock on, open
    (+) and type an amount, then background the app. The lock screen covers the sheet (the sheet
    is not visible in the app switcher either); after unlocking the sheet is still there with the
    amount, and the keyboard was dismissed while locked.
21. **Airplane mode.** Enable airplane mode (and on the simulator disconnect the Mac's network)
    and repeat steps 3, 8, 9 and 17: everything works and nothing waits on the network.
22. **Open in / AirDrop (device).** Send a CSV export to the phone by Mail and by AirDrop, and open
    one from Files: "Open in Finance Tracker" opens the import preview over whatever screen shows
    (with a sheet open, the "A file is ready to import" banner waits until it closes). With App Lock
    on, force-quit the app and open a file (cold launch): the preview shows only after unlocking.
23. **Widgets (WIDGET1, device; a simulator can't add widgets from tests).** Signing first: both
    the `FinanceTracker` and the `FinanceTrackerWidget` targets need the same Team, and the App Group
    `group.com.codizard.financetracker` must be accepted by automatic signing (if a free personal team
    refuses App Groups, the app still runs and writes nothing; the widgets say "Open Finance Tracker
    to see your numbers"). Then: long-press the Home Screen → + → Finance Tracker: "This month"
    (small, medium), "To review" (small, medium); Lock Screen → Customize → "Spent this month"
    (circular, rectangular). With your data: the numbers match the Dashboard's "Spending vs last
    month" card, Budgets and the review card (the widgets are household-wide: compare with the person
    filter on Everyone). Add an expense, wait ~2 s, go Home: the widgets update. Tap "To review": the
    app opens on the review queue; tap "This month": the app opens. Open a CSV with "Open in…" after
    that: the import preview still comes up (deep links don't swallow files). Load sample data: the
    widgets show a "Sample" tag; Clear sample data: the tag and the sample numbers go. Turn App Lock
    on and go Home: every widget says "Locked — open Finance Tracker" (also on the Lock Screen),
    tapping opens the lock cover; turn it off: numbers return. Restart the iPhone and look at the Lock
    Screen before unlocking: the widget may show its placeholder until the first unlock (file
    protection), never an error. Erase all data: widgets show zeros. On the 1st of the next month,
    before opening the app: "New month — open Finance Tracker to update". VoiceOver on a widget reads
    the title and amount together. Dark mode and Increase Contrast: budget colours stay readable.

24. **Open on Desktop (DESKTOP1, device + a Mac on the same Wi-Fi).** iPhone on Wi-Fi (not only
    cellular), test data. Settings → Open on Desktop → Start. **Local Network prompt** appears once
    ("…find and connect to devices on your local network") → Allow (decline once on a test install:
    the screen says how to allow it in Settings → Privacy & Security → Local Network). The screen shows
    `https://192.168.x.y:5xxxx`, a QR code, "Starts with ABCD EF01 …" and an 8-digit code with a 2:00
    countdown. On the Mac, type the address in **Safari**: "This Connection Is Not Private" → Show
    Details → view the certificate → **SHA-256 fingerprint starts with the same characters** as the
    phone (compare all 16) → visit this website → the pairing page. Type a wrong code once: "Wrong code. 4
    tries left." and the phone shows "1 wrong code typed". Type the right code: the Dashboard; the phone
    shows "Connected: Safari on Mac". Check: Dashboard numbers = the phone's Dashboard (Everyone);
    Transactions month / account / category filters and search; Accounts with balances and net worth;
    Budgets. **Add a transaction** (expense, $4.75, "Corner Cafe", a category, Checking): "Saved…";
    on the phone it appears at once in Transactions, not in To review. Add the same again: "Already
    saved on … in Checking. Save it again anyway?" → Save anyway → a second one. Repeat the address in
    **Chrome** (Advanced → Proceed; Not secure → Certificate is not valid → Details → SHA-256): it gets
    the pairing page, and pairing is refused while Safari is connected ("Another browser is connected").
    Disconnect on the phone → Safari's next click shows the pairing page. **Auto-stop:** press the
    side button (lock) → unlock → the screen says "Stopped when your iPhone locked." (or "…left Finance
    Tracker") and Safari can't reach it. Start again, swipe up to Home → stopped. Start, leave the
    screen (back) → stopped. Start, wait 10 minutes without clicking (keep the phone awake) → "Stopped
    after 10 minutes without use." With App Lock on: Start, go Home and back → stopped and locked; Start
    is disabled until unlocked. Type 5 wrong codes → "Stopped: a browser typed 5 wrong codes…". Turn
    Wi-Fi off while running → "Stopped: this iPhone left the Wi-Fi network." Join another Wi-Fi →
    Start: a new address and a NEW fingerprint (the certificate follows the address). On cellular only:
    Start → "Couldn't start: connect this iPhone to Wi-Fi…". From the Mac, `curl -k
    https://<address>/api/dashboard` → 401; `curl -k -H "Host: evil.example" https://<address>/` → 421.

25. **Reminders (NOTIFY1, device; own test data, not sample).** Settings → Reminders → turn on → the iOS
    prompt "…Would Like to Send You Notifications" → Allow. (On a test install, Don't Allow once: the
    switch stays off and the screen says notifications are off in iOS Settings, with Open iOS Settings.)
    Add a recurring expense "Test bill", Remind me, due **tomorrow**; set Time to 2 minutes from now and
    turn on "Also the day before": within 2 minutes, "Test bill is due tomorrow · $…" arrives (Lock the
    phone first: it shows on the Lock Screen). Tap it → unlock → Recurring with "Due now"/Upcoming.
    Budget: a budget of $50, add expenses until it passes $40 → within seconds "… is close to its budget
    · $40 of $50" (once; another expense doesn't repeat it); pass $50 → "… budget used up"; tap → Budgets.
    Turn on "Waiting in To review", leave an item in To review, Time = 2 minutes ahead → "1 item is
    waiting in To review"; tap → the review queue. **App Lock on** → lock the phone, wait for the next
    one: "A bill is due tomorrow — open Finance Tracker" — no name, no amount, also in Notification
    Center after unlocking. Load sample data: no reminder for sample bills or budgets. Turn Reminders
    off → nothing more arrives. A file opened from Mail ("Open in…") still starts an import (the deep
    links share `onOpenURL`). Optional: change the time zone (Settings → General → Date & Time) and
    check a bill still arrives at the chosen local time.
26. **Ask Finance Tracker (ASK1, device; Siri needs a real iPhone).** Sample data loaded, App Lock off,
    iPhone unlocked. "Hey Siri, how much have I spent this month in Finance Tracker" → "You've spent $… this
    month — $… less/more than this time last month. This includes sample data." (the same figure as the
    Dashboard's Spending vs last month card). Also: "Hey Siri, how much is left in my Groceries budget in
    Finance Tracker" (the Budgets row's left / over), "What's my net worth in Finance Tracker" (Dashboard net
    worth), "What's my balance in Checking in Finance Tracker" (the Accounts row; an archived account is not
    offered), "What bills are due this week in Finance Tracker", "How many transactions are to review in
    Finance Tracker" (the To review count). The app does NOT open. **Locked iPhone:** ask again → Siri asks
    you to unlock first and says nothing before. **App Lock on** (Settings): every question → "Open Finance
    Tracker to see that." — no number, and the Shortcuts app's category / account pickers are empty. In the
    Shortcuts app: the 9 Finance Tracker shortcuts are listed (Log Expense, Add Bank Alert, Add Wallet
    Transaction + the six questions); "Spent This Month" with Category and Person (Everyone / Me / your
    partner's name once one is set) answers for that slice. During a restore (start one, ask at once) → "…Try
    again in a moment." Airplane mode: every answer still works (on device only).

What to watch while doing the steps (device-only behaviour the simulator can't prove): the lock
window not appearing, not going away after unlock, eating touches after unlock, or an unlock prompt
loop when the Face ID prompt itself makes the scene inactive; a portrait photo read as garbage text
(Vision orientation); a backup saved as a package or zip instead of a real folder, or a backup in
iCloud Drive that is not downloaded yet failing to restore; a shortcut missing from the Shortcuts app
(look for App Intents metadata warnings in the build log).

**Automatic backup (AB1, device).** Settings → Automatic Backup → Back up every day → Choose
Folder… → a new folder "Finance Tracker Backups" in iCloud Drive. The first backup runs at once;
Files shows `FinanceTrackerBackup-…-xxxx` with backup.json, receipts, four CSVs (transactions, values, balances, holdings), inprogress.json and
backup-info.json. The Last backup row says "today …" and "Saved on this iPhone, waiting to upload",
later "Uploaded to iCloud" — or no upload words at all if iOS doesn't report for that folder (note
which). An On My iPhone folder shows its footer and never upload words. Lock the phone right after
leaving the app with a big change → "didn't finish", then a good backup next time. Kill the app
during a big backup; reboot (the bookmark still works); airplane mode (backup still written). Restore
one automatic backup end to end. On a second device try to restore a backup that is still uploading
→ "This backup is incomplete". Rename the backup folder in Files → the next run says "Can't reach
the backup folder…" → Choose Folder Again… picks it again. After a reboot, check the bookmark still
resolves to the same path (no "Can't reach"). Restore a MANUAL backup saved in iCloud Drive end to
end (manual folders restore as before). Before installing a new build: Settings → Automatic Backup says
"today"; if not, tap Back up now.

## 3. Before a release (device)

**Upgrade over real data.** Install the release over the previous build that has data on a device
and launch it. The store must open without a crash and keep every record (`MigrationGuardrailTests`
opens real old stores in the simulator on every gate run — this confirms it on real hardware).

**Never run an older build over a newer store without a backup.** A 0.3 build opens a store written
by the portfolio build (0.4) without an error but permanently DROPS the account values table and the
investment-kind column (SwiftData removes entities it doesn't know; checked 2026-10-12). A P1 (0.4)
build opening a P2a store silently and permanently drops every holding and every remembered
positions-file mapping (checked 2026-10-13). Before installing an older build on a phone with data:
Settings → Back up, save the folder to Files. Backups are refused by older apps (schemaVersion 3 by
a 0.3 app, 4 by a 0.4 app); restore them with a build that reads them.

**From the store-generation build on (GR-13, 2026-10-15; generation 5)** an older build REFUSES a
newer store instead of dropping data: it shows "Nothing has been changed. Your data was saved by a
newer version of Finance Tracker. Install that version to open it." and opens nothing (the Log
Expense shortcut says the same and logs nothing); reinstall the newer build and everything is
there. This only protects from this build on: builds made BEFORE it (0.3, 0.4/P1, P2a without the
marker) have no check and still silently drop newer data — back up first whenever one of those
might be installed over a newer store. Device check before a release: install the release over a
build with a HIGHER generation (e.g. a test build with `storeGeneration` 7 that has opened the
store) → the refusal screen shows; reinstall the higher build → all data is there.

**Accounts & net worth A2 (generation 6, balance updates).** Once the A2 build has opened the store,
every earlier build with the marker (P2a … I2, A1: generation 5) shows the refusal screen above —
nothing is changed; reinstall A2. Why refuse although no column changed: an older build would show
checking / card balances WITHOUT the user's balance updates (the old formula) — a wrong number that
looks right. A backup made by A2 is still schemaVersion 4: an older build restores it, keeps every
balance update in the file's records and ignores them (old-formula balances); restore it again with
A2 to use them.

**Accounts & net worth A3 (generation 7, backup v5: bank names, loans, property).** Once the A3
build has opened the store, A2 (generation 6) and every earlier build with the marker show the
refusal screen — nothing is changed; reinstall A3. A3 backups are schemaVersion 5: A2 and older
refuse them with "update the app". **Back up first** (Settings → Back up) before installing A3 over
real data, and never put a build from before the marker (0.3, 0.4/P1, P2a) on an A3 store: it would
drop the bank names and read loans and property as Other — permanently.

**Accounts & net worth A4 (generation 8: balances from a screenshot).** Once the A4 build has opened
the store, A3 (generation 7) and older builds with the marker show the refusal screen — nothing is
changed; reinstall A4. Backups stay schemaVersion 5. Back up first. On the device: Update Balances →
Read from a screenshot → pick a real bank screenshot (Photos opens without a permission prompt);
check the filled numbers against the screen, then Cancel — no file appears in Files / the app
container, nothing is on the clipboard.

**Restore failure safety (optional).** Restore from a backup folder whose `backup.json` you have
edited to break (e.g. delete a closing brace). The app reports the problem and nothing changes. Then
check the app container (Xcode > Devices > Download Container) for stray `Receipts-restore-*` /
`Receipts-previous-*` folders: nothing cleans them up at launch, so a restore killed half-way or a
failed delete of the old folder leaves one behind (harmless to data, but it uses space).

Report any step that fails with the step number, what you saw, and a screenshot or crash log.

**Backups and older builds:** never restore a backup made by a newer version into an older one. An older build keeps every record but may misread newer data (measured 2026-10-24: an I1b build restoring an A2 backup kept all balance updates but its values export writes them out). From A3 on, backup v5 is refused by older builds.
