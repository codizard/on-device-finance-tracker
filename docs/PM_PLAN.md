# PM plan — v0.1–v0.2 (summary)

History only; nothing here is a current rule. 2026-10-05/06, before this repo's git history (it
starts at `12aa17d`, "v0.2.0 + Mac bring-up fixes"): a PM agent built spec Phase 1 + 2 hands-off on
Linux with parallel worker agents (disjoint file ownership, max 3 at a time) and fresh-context
compile reviewers, verified only by `swift test` on FinanceCore + `swiftc -parse` of the app files
(`scripts/verify-linux.sh`). v0.1.0 took ~67 min and 12 subagents; v0.2.0 added onboarding, sample
data, recurring suggestions, the bill calendar, the review queue, vs-last-month, the Log Expense
shortcut and an accessibility pass. Actor isolation was the #1 compile-error class in every review
round. The decisions that still hold (XcodeGen, iOS 17 + Swift 5 mode, zero dependencies, `Decimal`
money, folder backups without sample records, staged restore, one shared container) are in
`ARCHITECTURE.md`; the conventions in `AGENT_GUIDE.md`. The full plan is in this file's git history.
