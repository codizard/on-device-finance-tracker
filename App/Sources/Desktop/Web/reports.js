// My Private Tally desktop page — DESKTOP1.1 "Reports in the browser". Read-only views: every
// request here is a GET of /api/reports/…; nothing is posted, downloaded or saved. Charts are small
// inline SVGs drawn here (no libraries); every chart has a data table under it and a text summary,
// and no status is shown by colour alone. Every value from the iPhone is set with textContent or as
// a number attribute (never as HTML).
"use strict";

(function () {
  // The SVG namespace, read from the page's own (empty) <svg> so no URL is spelled in this file.
  const SVG_NS = () => document.getElementById("svgns").namespaceURI;
  const STATUS = { under: "Under budget", approaching: "Close to the limit", over: "Over budget" };

  function svg(tag, attrs, ...children) {
    const el = document.createElementNS(SVG_NS(), tag);
    for (const [k, v] of Object.entries(attrs || {})) {
      if (v === null || v === undefined || v === false) continue;
      if (k === "class") el.setAttribute("class", v);
      else if (k === "text") el.textContent = v;
      else el.setAttribute(k, String(v));
    }
    for (const c of children.flat()) if (c) el.append(c);
    return el;
  }

  const num = (money) => (money ? Number(money.value) : 0);
  const safeColor = (hex) => (/^#[0-9a-fA-F]{6}$/.test(hex || "") ? hex : "#8E8E93");

  function dayName(key) {
    const [y, m, d] = key.split("-").map(Number);
    return new Date(y, m - 1, d).toLocaleDateString(undefined, { month: "short", day: "numeric" });
  }

  // A line chart: series = [{ values: [number], cls, label }] over the same x positions.
  // `marks` = horizontal reference lines [{ value, label, cls }]. Returns a <figure>.
  function lineChart(ui, title, xLabels, series, marks, summary) {
    const W = 720, H = 240, L = 8, R = 8, T = 16, B = 24;
    const all = series.flatMap((s) => s.values.filter((v) => v !== null)).concat((marks || []).map((m) => m.value));
    let lo = Math.min(...all), hi = Math.max(...all);
    if (!isFinite(lo) || !isFinite(hi)) { lo = 0; hi = 1; }
    if (lo === hi) { lo -= 1; hi += 1; }
    const pad = (hi - lo) * 0.08;
    lo -= pad; hi += pad;
    const n = Math.max(xLabels.length, 1);
    const x = (i) => L + (n === 1 ? (W - L - R) / 2 : (i * (W - L - R)) / (n - 1));
    const y = (v) => T + ((hi - v) * (H - T - B)) / (hi - lo);
    const chart = svg("svg", { viewBox: `0 0 ${W} ${H}`, class: "chart", role: "img", "aria-label": `${title}. ${summary}` });
    for (const m of marks || []) {
      chart.append(svg("line", { x1: L, x2: W - R, y1: y(m.value), y2: y(m.value), class: "mark " + (m.cls || "") }),
        svg("text", { x: W - R, y: y(m.value) - 4, "text-anchor": "end", class: "mark-label", text: m.label }));
    }
    for (const s of series) {
      const pts = s.values.map((v, i) => (v === null ? null : `${x(i).toFixed(1)},${y(v).toFixed(1)}`)).filter(Boolean);
      if (pts.length > 1) chart.append(svg("polyline", { points: pts.join(" "), class: "series " + (s.cls || "") }));
      s.values.forEach((v, i) => {
        if (v !== null && (n <= 40 || i === n - 1)) chart.append(svg("circle", { cx: x(i), cy: y(v), r: 3, class: "dot " + (s.cls || "") }));
      });
    }
    const step = Math.max(1, Math.ceil(n / 8));
    xLabels.forEach((label, i) => {
      if (i % step === 0 || i === n - 1) {
        chart.append(svg("text", { x: x(i), y: H - 6, "text-anchor": i === 0 ? "start" : i === n - 1 ? "end" : "middle", class: "axis", text: label }));
      }
    });
    const legend = series.length > 1
      ? ui.h("ul", { class: "legend" }, series.map((s) => ui.h("li", {}, ui.h("span", { class: "swatch " + (s.cls || ""), "aria-hidden": "true" }), s.label)))
      : null;
    return ui.h("figure", { class: "figure" }, chart, legend, ui.h("figcaption", { class: "note", text: summary }));
  }

  // Horizontal bars: rows = [{ label, values: [number], texts: [string], colors?: [hex] }].
  function barChart(ui, title, rows, seriesNames, summary) {
    const W = 720, rowH = 18 * seriesNames.length + 14, labelW = 190, valueW = 120;
    const H = Math.max(rows.length, 1) * rowH;
    const max = Math.max(1, ...rows.flatMap((r) => r.values.map(Math.abs)));
    const chart = svg("svg", { viewBox: `0 0 ${W} ${H}`, class: "chart", role: "img", "aria-label": `${title}. ${summary}` });
    rows.forEach((r, i) => {
      const top = i * rowH + 4;
      chart.append(svg("text", { x: 0, y: top + 13, class: "axis label", text: r.label }));
      r.values.forEach((v, j) => {
        const w = Math.max(1, (Math.abs(v) / max) * (W - labelW - valueW));
        const bar = svg("rect", { x: labelW, y: top + j * 18, width: w.toFixed(1), height: 14, rx: 3, class: "bar s" + j });
        if (j === 0 && r.colors && r.colors[0]) bar.setAttribute("fill", safeColor(r.colors[0]));
        chart.append(bar, svg("text", { x: labelW + w + 6, y: top + j * 18 + 11, class: "axis", text: r.texts[j] }));
      });
    });
    const legend = seriesNames.length > 1
      ? ui.h("ul", { class: "legend" }, seriesNames.map((s, j) => ui.h("li", {}, ui.h("span", { class: "swatch s" + j, "aria-hidden": "true" }), s)))
      : null;
    return ui.h("figure", { class: "figure" }, chart, legend, ui.h("figcaption", { class: "note", text: summary }));
  }

  function table(ui, caption, head, rows) {
    return ui.h("table", { class: "data" },
      caption ? ui.h("caption", { text: caption }) : null,
      ui.h("thead", {}, ui.h("tr", {}, head.map((c, i) => ui.h("th", { class: i ? "num" : "", scope: "col", text: c })))),
      ui.h("tbody", {}, rows.map((r) => ui.h("tr", {}, r.map((c, i) => (i === 0
        ? ui.h("th", { scope: "row", text: c })
        : (c instanceof Node ? ui.h("td", { class: "num" }, c) : ui.h("td", { class: "num", text: c }))))))));
  }

  const signed = (ui, money) => ui.h("span", { class: money.value.startsWith("-") ? "negative" : "", text: money.text });

  // MARK: Views

  async function netWorth(ui, view) {
    const r = await ui.api("/api/reports/net-worth");
    if (ui.failed(view, r)) return;
    const d = r.data;
    if (!d.points.length) { view.append(ui.h("p", { class: "note", text: "Add an account on your iPhone to track your net worth." })); return; }
    const summary = d.changeText ? `Now ${d.current.text}. ${d.changeText}.` : `Now ${d.current.text}.`;
    view.append(
      ui.h("div", { class: "cards" }, ui.card("Net worth now", d.current.text, d.changeText, d.current.value.startsWith("-") ? "negative" : "")),
      lineChart(ui, "Net worth over time", d.points.map((p) => p.label), [{ values: d.points.map((p) => num(p.balance)), cls: "s0", label: "Net worth" }],
        [], summary),
      table(ui, "Net worth at each month end", ["Month", "Net worth"], d.points.map((p) => [p.isNow ? "Now" : p.label, signed(ui, p.balance)])));
  }

  async function spending(ui, view, state) {
    const q = new URLSearchParams();
    if (state.month) q.set("month", state.month);
    q.set("parents", state.parents === false ? "0" : "1");
    const r = await ui.api("/api/reports/spending?" + q.toString());
    if (ui.failed(view, r)) return;
    const d = r.data;
    const months = (ui.options && ui.options.months.length) ? ui.options.months : [d.month];
    const toggle = ui.h("input", { id: "r-parents", type: "checkbox", checked: d.parents,
      onchange: (e) => reload(ui, "spending", { month: d.month, parents: e.target.checked }) });
    view.append(
      ui.h("div", { class: "filters" },
        ui.select("r-month", "Month", months.map((m) => [m, ui.monthName(m)]), d.month, (e) => reload(ui, "spending", { month: e.target.value, parents: d.parents })),
        ui.h("div", { class: "check" }, toggle, ui.h("label", { for: "r-parents", text: "Group into parent categories" }))),
      ui.h("div", { class: "cards" },
        ui.card(`Spent in ${d.monthTitle}`, d.total.text, d.totalChangeText),
        ui.card(`Spent in ${d.previousMonthTitle}`, d.previousTotal.text)));
    if (!d.rows.length) { view.append(ui.h("p", { class: "note", text: `No expenses in ${d.monthTitle} or ${d.previousMonthTitle}.` })); return; }
    const top = d.rows.slice(0, 12);
    view.append(
      barChart(ui, `Spending by category, ${d.monthTitle} and ${d.previousMonthTitle}`,
        top.map((row) => ({ label: row.name, values: [num(row.amount), num(row.previous)], texts: [row.amount.text, row.previous.text], colors: [row.colorHex] })),
        [d.monthTitle, d.previousMonthTitle],
        `${d.monthTitle}: ${d.total.text}. ${d.totalChangeText}.` + (d.rows.length > top.length ? ` The chart shows the top ${top.length}; the table has all ${d.rows.length}.` : "")),
      table(ui, "Spending by category", ["Category", d.monthTitle, d.previousMonthTitle, "Change", "Share"],
        d.rows.map((row) => [row.name, row.amount.text, row.previous.text, row.changeText, Math.round(row.fraction * 100) + "%"])));
  }

  async function cash(ui, view, state) {
    const days = state.days || 30;
    const r = await ui.api("/api/reports/cash?days=" + days);
    if (ui.failed(view, r)) return;
    const d = r.data;
    const seg = ui.h("div", { class: "seg", role: "group", "aria-label": "Days ahead" }, [30, 60, 90].map((n) =>
      ui.h("button", { type: "button", "aria-pressed": n === d.horizon ? "true" : "false", onclick: () => reload(ui, "cash", { days: n }), text: `${n} days` })));
    view.append(ui.h("div", { class: "filters" }, seg));
    if (!d.available) { view.append(ui.h("p", { class: "note", text: d.lowestText })); return; }
    const warn = (w) => ui.h("p", { class: "message " + (w.belowZero ? "error" : "warn") },
      ui.h("strong", { text: w.belowZero ? "Warning: below zero. " : "Warning: below your floor. " }), w.text);
    const marks = [{ value: 0, label: "Zero", cls: "zero" }];
    if (d.floor && num(d.floor) > 0) marks.push({ value: num(d.floor), label: `Floor ${d.floor.text}`, cls: "floor" });
    const series = [{ values: d.days.map((x) => num(x.balance)), cls: "s0", label: "With recurring items" }];
    if (d.days.some((x) => x.withTypical)) series.push({ values: d.days.map((x) => (x.withTypical ? num(x.withTypical) : null)), cls: "s1 dashed", label: "With typical spending" });
    view.append(
      ui.h("div", { class: "cards" },
        ui.card("Cash today", d.startBalance.text, d.accounts.join(", ")),
        ui.card(`Lowest in ${d.horizon} days`, d.lowest.text, d.lowestText, d.lowest.value.startsWith("-") ? "negative" : "")),
      d.warnings.map(warn), d.typicalWarnings.map(warn),
      d.lowestWithTypicalText ? ui.h("p", { class: "note", text: d.lowestWithTypicalText + (d.typicalPerDay ? ` (typical spending ${d.typicalPerDay.text} a day)` : "") }) : null,
      lineChart(ui, `Cash ahead, ${d.horizon} days`, d.days.map((x) => dayName(x.day)), series, marks,
        `${d.lowestText}.` + (d.warnings.length ? " " + d.warnings.map((w) => w.text).join(" ") : " It stays above zero.")),
      ui.h("h3", { text: "Coming up" }),
      d.events.length
        ? table(ui, null, ["Day", "Item", "Amount", "Balance after"], d.events.map((e) => [
          dayName(e.day) + (e.isOverdue ? " (overdue)" : ""), e.name, (e.type === "income" ? "+" : "−") + e.amount.text, signed(ui, e.balanceAfter)]))
        : ui.h("p", { class: "note", text: "No recurring items in this period." }),
      ui.h("p", { class: "note", text: "From your recurring items in My Private Tally. Set the floor on your iPhone." }));
  }

  async function subscriptions(ui, view) {
    const r = await ui.api("/api/reports/subscriptions");
    if (ui.failed(view, r)) return;
    const d = r.data;
    view.append(ui.h("div", { class: "cards" },
      ui.card("Each month", d.monthlyTotal.text, `${d.items.length} subscriptions`),
      ui.card("Each year", d.yearlyTotal.text, d.cancelledCount ? `${d.cancelledCount} look cancelled` : null)));
    if (!d.items.length) { view.append(ui.h("p", { class: "note", text: "No subscriptions found yet." })); return; }
    view.append(table(ui, null, ["Name", "Price", "Per month", "Last charged", "Next", "Notes"], d.items.map((s) => [
      s.name, `${s.amount.text} · ${s.frequency}`, s.monthly.text, s.lastCharged ? dayName(s.lastCharged) : "Not yet",
      s.nextExpected ? dayName(s.nextExpected) : "—",
      [s.looksCancelled ? "Looks cancelled (charges stopped)" : "", s.priceChangeText || "", s.isRule ? "Set up as recurring" : ""].filter(Boolean).join(". ") || "—"])),
    d.hiddenCount ? ui.h("p", { class: "note", text: `${d.hiddenCount} hidden on your iPhone (“Not a subscription”).` }) : null);
  }

  async function changes(ui, view) {
    const r = await ui.api("/api/reports/changes");
    if (ui.failed(view, r)) return;
    const d = r.data;
    const word = { above: "Up", below: "Down", onTrack: "On track", newMerchant: "New" };
    view.append(ui.h("p", { class: "note", text: `${d.monthTitle} so far, compared with the usual for this day of the month.` }));
    if (!d.lines.length) { view.append(ui.h("p", { text: "Nothing stands out this month." })); return; }
    view.append(ui.h("ul", { class: "insights" }, d.lines.map((l) => ui.h("li", {}, ui.h("strong", { text: (word[l.kind] || "") + ": " }), l.text))),
      table(ui, null, ["Category or merchant", "This month", "Usual by now"], d.lines.map((l) => [l.name, l.current.text, l.kind === "newMerchant" ? "—" : l.usual.text])));
  }

  async function month(ui, view, state) {
    const r = await ui.api("/api/reports/month" + (state.month ? "?month=" + encodeURIComponent(state.month) : ""));
    if (ui.failed(view, r)) return;
    const d = r.data;
    const months = (ui.options && ui.options.months.length) ? ui.options.months : [d.month];
    const list = months.includes(d.month) ? months : [d.month].concat(months);
    view.append(ui.h("div", { class: "filters" }, ui.select("r-month", "Month", list.map((m) => [m, ui.monthName(m)]), d.month, (e) => reload(ui, "month", { month: e.target.value }))));
    if (!d.hasActivity) { view.append(ui.h("p", { class: "note", text: `Nothing in ${d.monthTitle}: no income or spending was recorded that month.` })); return; }
    view.append(ui.h("div", { class: "cards" },
      ui.card("Income", d.income.text), ui.card("Spending", d.spending.text),
      ui.card(d.saved.value.startsWith("-") ? "Spent more than came in" : "Saved", d.saved.text.replace(/^[-−]/, ""), d.savingRateText ? `${d.savingRateText} of income saved` : null,
        d.saved.value.startsWith("-") ? "negative" : ""),
      d.netWorthChange ? ui.card("Net worth change", d.netWorthChange.text, `${d.netWorthStart.text} → ${d.netWorthEnd.text}`) : null));
    if (d.categories.length) {
      view.append(ui.h("h3", { text: "Where it went" }),
        barChart(ui, `Spending by category, ${d.monthTitle}`, d.categories.map((c) => ({ label: c.name, values: [num(c.spent)], texts: [c.spent.text], colors: [c.colorHex] })),
          ["Spent"], `${d.categories.length} of ${d.categoryTotal} categories, largest first.`),
        table(ui, null, ["Category", "Spent", "Budget", "Status"], d.categories.map((c) => [c.name, c.spent.text, c.budget ? c.budget.text : "—",
          c.status ? STATUS[c.status] : "No budget"])));
    }
    if (d.biggestExpenses.length) {
      view.append(ui.h("h3", { text: "Biggest expenses" }),
        table(ui, null, ["Merchant", "Day", "Category", "Account", "Amount"], d.biggestExpenses.map((t) => [t.merchant || "—", dayName(t.day), t.category || "Uncategorized", t.account, t.amount.text])));
    }
  }

  async function year(ui, view, state) {
    const r = await ui.api("/api/reports/year" + (state.year ? "?year=" + encodeURIComponent(state.year) : ""));
    if (ui.failed(view, r)) return;
    const d = r.data;
    const years = d.years.length ? d.years : [d.year];
    view.append(
      ui.h("div", { class: "filters" }, ui.select("r-year", "Year", years.map((y) => [String(y), String(y)]), String(d.year), (e) => reload(ui, "year", { year: e.target.value }))),
      ui.h("div", { class: "cards" }, ui.card("Income", d.income.text), ui.card("Spending", d.spending.text),
        ui.card(d.saved.value.startsWith("-") ? "Spent more than came in" : "Saved", d.saved.text, null, d.saved.value.startsWith("-") ? "negative" : "")),
      table(ui, `${d.year} by month`, ["Month", "Income", "Spending", "Net"],
        d.months.slice().reverse().map((m) => [m.title, m.income.text, m.spending.text, signed(ui, m.net)]).concat([["Total", d.income.text, d.spending.text, signed(ui, d.saved)]])),
      d.categories.length ? ui.h("h3", { text: "Spending by category" }) : null,
      d.categories.length ? table(ui, null, ["Category", "Spent", "Share"], d.categories.map((c) => [c.name, c.amount.text, Math.round(c.fraction * 100) + "%"])) : null,
      ui.h("p", { class: "note", text: "To export this year as a file, use My Private Tally on your iPhone." }));
  }

  async function household(ui, view, state) {
    const r = await ui.api("/api/reports/household" + (state.period ? "?period=" + encodeURIComponent(state.period) : ""));
    if (ui.failed(view, r)) return;
    const d = r.data;
    const months = (ui.options && ui.options.months.length) ? ui.options.months : [];
    const periods = [["3m", "Last 3 months"], ["year", "This year"]].concat(months.map((m) => [m, ui.monthName(m)]));
    view.append(ui.h("div", { class: "filters" }, ui.select("r-period", "Period", periods, d.period, (e) => reload(ui, "household", { period: e.target.value }))));
    if (!d.hasActivity) { view.append(ui.h("p", { class: "note", text: `Nothing recorded in ${d.periodTitle}.` })); return; }
    view.append(
      table(ui, d.periodTitle, ["", ...d.columns.map((c) => c.title), "Total"], [
        ["Income", ...d.columns.map((c) => c.income.text), d.totalIncome.text],
        ["Spending", ...d.columns.map((c) => c.spending.text), d.totalSpending.text],
        ["Saved", ...d.columns.map((c) => signed(ui, c.saved)), signed(ui, d.totalSaved)]]),
      ui.h("p", { class: "note", text: `Joint spending split 50/50: Me ${d.jointHalfMe.text}, ${d.partnerName} ${d.jointHalfPartner.text}.` }),
      barChart(ui, "Spending by person", d.columns.map((c) => ({ label: c.title, values: [num(c.spending)], texts: [c.spending.text] })), ["Spending"],
        d.columns.map((c) => `${c.title} ${c.spending.text}`).join(", ") + "."));
    for (const c of d.columns.filter((c) => c.categories.length)) {
      view.append(ui.h("h3", { text: `${c.title}: top categories` }), table(ui, null, ["Category", "Spent"], c.categories.map((x) => [x.name, x.amount.text])));
    }
    if (d.moves.length) view.append(ui.h("h3", { text: "Money moved between you" }), table(ui, null, ["From → to", "Amount", "Transfers"], d.moves.map((m) => [`${m.from} → ${m.to}`, m.amount.text, String(m.count)])));
    if (d.shared.length) view.append(ui.h("h3", { text: "Shared costs" }), ui.h("ul", {}, d.shared.map((s) => ui.h("li", {}, `${ui.monthName(s.month)}: ${s.text}`))));
  }

  async function investments(ui, view) {
    const r = await ui.api("/api/reports/investments");
    if (ui.failed(view, r)) return;
    const d = r.data;
    view.append(ui.h("div", { class: "cards" },
      ui.card("Value", d.value.text, d.newestDay ? `Holdings as of ${dayName(d.newestDay)}` : null),
      d.hasGain ? ui.card("Gain", (d.gain.value.startsWith("-") ? "" : "+") + d.gain.text, `${d.gainPercentText || ""} · ${d.coverageText}`, d.gain.value.startsWith("-") ? "negative" : "")
        : ui.card("Gain", "—", d.coverageText)));
    if (!d.hasHoldings) { view.append(ui.h("p", { class: "note", text: "No positions yet. Import a positions file on your iPhone to see the allocation." })); return; }
    view.append(
      barChart(ui, "Allocation", d.slices.map((s) => ({ label: s.title, values: [num(s.value)], texts: [`${s.value.text} (${s.shareText || "—"})`] })), ["Value"],
        d.slices.map((s) => `${s.title} ${s.shareText || ""}`).join(", ") + "."),
      table(ui, `Allocation, total ${d.allocationTotal.text}`, ["Class", "Value", "Share", "Holdings"], d.slices.map((s) => [s.title, s.value.text, s.shareText || "—", String(s.holdings)])),
      d.accountsWithoutHoldings ? ui.h("p", { class: "note", text: `${d.accountsWithoutHoldings} investment account(s) have no positions file (value only, not broken down).` }) : null);
  }

  const VIEWS = { "net-worth": netWorth, spending, cash, subscriptions, changes, month, year, household, investments };
  let reports = [];
  let chosen = "net-worth";

  async function reload(ui, id, state) {
    chosen = id;
    const view = ui.view();
    for (const b of view.querySelectorAll(".subnav button")) {
      if (b.dataset.report === id) b.setAttribute("aria-current", "page"); else b.removeAttribute("aria-current");
    }
    const body = view.querySelector("#report-body");
    body.replaceChildren(ui.h("h3", { class: "report-title", text: (reports.find((x) => x.id === id) || {}).title || "" }));
    await VIEWS[id](ui, body, state || {});
  }

  // Entry point (desktop.js's Reports button).
  window.FTReports = {
    async show(ui, view) {
      const r = await ui.api("/api/reports");
      if (ui.failed(view, r)) return;
      reports = r.data.reports.filter((x) => VIEWS[x.id]);
      if (!reports.some((x) => x.id === chosen)) chosen = reports.length ? reports[0].id : "net-worth";
      const sub = ui.h("nav", { class: "subnav", "aria-label": "Reports" }, reports.map((x) =>
        ui.h("button", { type: "button", "data-report": x.id, onclick: () => reload(ui, x.id, {}), text: x.title })));
      view.replaceChildren(ui.h("h2", { text: "Reports" }), sub, ui.h("div", { id: "report-body", "aria-live": "polite" }));
      await reload(ui, chosen, {});
    },
  };
})();
