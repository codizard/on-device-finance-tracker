// My Private Tally desktop page (DESKTOP1). Talks only to the iPhone that served it (same origin).
// Every value from the iPhone is written with textContent (never as HTML).
"use strict";

(function () {
  let csrf = null;
  let options = null;
  let current = "dashboard";

  const $ = (id) => document.getElementById(id);

  function h(tag, attrs, ...children) {
    const el = document.createElement(tag);
    for (const [k, v] of Object.entries(attrs || {})) {
      if (v === null || v === undefined || v === false) continue;
      if (k === "class") el.className = v;
      else if (k === "text") el.textContent = v;
      else if (k.startsWith("on")) el.addEventListener(k.slice(2), v);
      else el.setAttribute(k, v === true ? "" : String(v));
    }
    for (const c of children.flat()) {
      if (c === null || c === undefined || c === false) continue;
      el.append(c instanceof Node ? c : document.createTextNode(String(c)));
    }
    return el;
  }

  async function api(path, method, body) {
    const init = { method: method || "GET", credentials: "same-origin", cache: "no-store", headers: {} };
    if (init.method === "POST") {
      init.headers["Content-Type"] = "application/json";
      if (csrf) init.headers["X-CSRF-Token"] = csrf;
      init.body = JSON.stringify(body || {});
    }
    let res;
    try {
      res = await fetch(path, init);
    } catch (e) {
      return { status: 0, data: { error: "Can't reach your iPhone. Is Open on Desktop still running on it?" } };
    }
    let data = {};
    try { data = await res.json(); } catch (e) { data = {}; }
    if (res.status === 401 && path !== "/api/pair") showPair("Paired session ended. Type a new code from your iPhone.");
    return { status: res.status, data };
  }

  function toast(text) {
    const t = $("toast");
    t.textContent = text;
    t.hidden = false;
    clearTimeout(toast.timer);
    toast.timer = setTimeout(() => { t.hidden = true; }, 4000);
  }

  // MARK: Pairing

  function showPair(message) {
    csrf = null;
    options = null;
    $("nav").hidden = true;
    $("view").hidden = true;
    $("view").replaceChildren();
    $("pair").hidden = false;
    $("pair-status").textContent = message || "";
    $("pair-code").value = "";
    $("pair-code").focus();
  }

  async function pair(event) {
    event.preventDefault();
    const code = $("pair-code").value.replace(/\s+/g, "");
    $("pair-status").textContent = "Pairing…";
    const r = await api("/api/pair", "POST", { code });
    if (r.status === 200 && r.data.csrf) {
      csrf = r.data.csrf;
      $("pair").hidden = true;
      await showApp();
    } else {
      $("pair-status").textContent = r.data.error || "Couldn't pair.";
      $("pair-code").select();
    }
  }

  async function showApp() {
    $("nav").hidden = false;
    $("view").hidden = false;
    await loadOptions();
    show(current);
  }

  async function loadOptions() {
    const r = await api("/api/form");
    if (r.status === 200) options = r.data;
  }

  // MARK: Views

  function setCurrent(name) {
    current = name;
    for (const b of document.querySelectorAll("nav [data-view]")) {
      if (b.dataset.view === name) b.setAttribute("aria-current", "page"); else b.removeAttribute("aria-current");
    }
  }

  async function show(name) {
    setCurrent(name);
    const view = $("view");
    view.replaceChildren(h("p", { class: "note", text: "Loading…" }));
    if (name === "dashboard") await dashboard(view);
    else if (name === "transactions") await transactions(view, {});
    else if (name === "accounts") await accounts(view);
    else if (name === "budgets") await budgets(view, null);
    else if (name === "reports") await window.FTReports.show(reportUI, view);
    else if (name === "send") sendFileForm(view);
    else if (name === "add") addForm(view);
  }

  function failed(view, r) {
    if (r.status === 401) return true;
    if (r.status !== 200) {
      view.replaceChildren(h("p", { class: "message error", text: r.data.error || "Couldn't load." }));
      return true;
    }
    return false;
  }

  function card(title, value, sub, cls) {
    return h("div", { class: "card" }, h("h3", { text: title }), h("div", { class: "big " + (cls || ""), text: value }),
      sub ? h("div", { class: "note", text: sub }) : null);
  }

  function budgetList(lines) {
    if (!lines.length) return h("p", { class: "note", text: "No budgets. Set them in My Private Tally on your iPhone." });
    return h("div", {}, lines.map((b) => {
      const fill = h("div", { class: "fill " + b.status });
      fill.style.width = Math.round(Math.min(Math.max(b.fraction, 0), 1) * 100) + "%";
      return h("div", { class: "budget" },
        h("div", { class: "row" }, h("strong", { text: b.category }),
          h("span", { class: "status-" + b.status, text: b.remainingText })),
        h("div", { class: "track", role: "img", "aria-label": `${b.category}: ${b.spent.text} of ${b.limit.text}` }, fill),
        h("div", { class: "note", text: `${b.spent.text} of ${b.limit.text}` }));
    }));
  }

  async function dashboard(view) {
    const r = await api("/api/dashboard");
    if (failed(view, r)) return;
    const d = r.data;
    view.replaceChildren(
      h("h2", {}, d.monthTitle, d.isSample ? h("span", { class: "sample", text: "Sample data" }) : null),
      h("div", { class: "cards" },
        card("Spent this month", d.spentThisMonth.text, d.comparisonText),
        card("Net worth", d.netWorth.text, null, d.netWorth.value.startsWith("-") ? "negative" : ""),
        card("To review", String(d.reviewCount), d.reviewCount ? "Check them in My Private Tally on your iPhone." : "All checked.")),
      h("h3", { text: "Budgets closest to their limit" }),
      budgetList(d.budgets));
  }

  function select(id, label, items, value, onchange) {
    const s = h("select", { id, onchange });
    for (const [v, text] of items) {
      const o = h("option", { value: v, text });
      if (v === value) o.selected = true;
      s.append(o);
    }
    return h("div", {}, h("label", { for: id, text: label }), s);
  }

  function monthName(key) {
    const [y, m] = key.split("-").map(Number);
    return new Date(y, m - 1, 1).toLocaleDateString(undefined, { month: "long", year: "numeric" });
  }

  async function transactions(view, filter) {
    const q = new URLSearchParams();
    if (filter.month) q.set("month", filter.month);
    if (filter.account) q.set("account", filter.account);
    if (filter.category) q.set("category", filter.category);
    if (filter.q) q.set("q", filter.q);
    const r = await api("/api/transactions?" + q.toString());
    if (failed(view, r)) return;
    const list = r.data;
    const o = options || { months: [list.month], accounts: [], categories: [] };
    const refresh = (patch) => transactions(view, Object.assign({}, filter, patch));
    const search = h("input", { id: "f-q", type: "search", value: filter.q || "", placeholder: "Merchant, notes, tags…" });
    let timer = null;
    search.addEventListener("input", () => {
      clearTimeout(timer);
      timer = setTimeout(() => refresh({ q: search.value }), 350);
    });
    const rows = list.rows.map((t) => h("tr", {},
      h("td", { text: t.date }),
      h("td", {}, t.merchant || (t.type === "transfer" ? "Transfer" : "—"), t.needsReview ? h("span", { class: "review", text: "To review" }) : null,
        t.notes ? h("div", { class: "note", text: t.notes }) : null),
      h("td", { text: t.category || (t.type === "transfer" ? "" : "Uncategorized") }),
      h("td", { text: t.toAccount ? `${t.account} → ${t.toAccount}` : t.account }),
      h("td", { class: "num " + (t.type === "income" ? "income" : ""), text: t.amountText })));
    view.replaceChildren(
      h("h2", { text: "Transactions" }),
      h("div", { class: "filters" },
        select("f-month", "Month", o.months.map((m) => [m, monthName(m)]), list.month, (e) => refresh({ month: e.target.value })),
        select("f-account", "Account", [["", "All accounts"]].concat(o.accounts.map((a) => [a.id, a.name])), filter.account || "",
          (e) => refresh({ account: e.target.value })),
        select("f-category", "Category", [["", "All categories"]].concat(o.categories.map((c) => [c.id, c.group ? `${c.group} › ${c.name}` : c.name])),
          filter.category || "", (e) => refresh({ category: e.target.value })),
        h("div", {}, h("label", { for: "f-q", text: "Search" }), search)),
      h("p", { class: "note", text: `${list.matching} transactions · spent ${list.spent.text} · received ${list.received.text}`
        + (list.truncated ? ` · showing the newest ${list.rows.length}` : "") }),
      rows.length
        ? h("table", {}, h("thead", {}, h("tr", {}, h("th", { text: "Date" }), h("th", { text: "Merchant" }), h("th", { text: "Category" }),
          h("th", { text: "Account" }), h("th", { class: "num", text: "Amount" }))), h("tbody", {}, rows))
        : h("p", { class: "note", text: "No transactions match." }));
    if (filter.q !== undefined) { search.focus(); search.setSelectionRange(search.value.length, search.value.length); }
  }

  async function accounts(view) {
    const r = await api("/api/accounts");
    if (failed(view, r)) return;
    const d = r.data;
    view.replaceChildren(
      h("h2", { text: "Accounts" }),
      h("div", { class: "cards" }, card("Net worth", d.netWorth.text, null, d.netWorth.value.startsWith("-") ? "negative" : "")),
      h("table", {}, h("thead", {}, h("tr", {}, h("th", { text: "Account" }), h("th", { text: "Type" }), h("th", { class: "num", text: "Balance" }))),
        h("tbody", {}, d.accounts.map((a) => h("tr", {},
          h("td", {}, a.name, a.institution ? h("div", { class: "note", text: a.institution }) : null),
          h("td", { text: a.typeName }),
          h("td", { class: "num " + (a.balance.value.startsWith("-") ? "negative" : ""), text: a.balance.text }))))));
  }

  async function budgets(view, month) {
    const r = await api("/api/budgets" + (month ? "?month=" + encodeURIComponent(month) : ""));
    if (failed(view, r)) return;
    const d = r.data;
    const months = (options && options.months.length) ? options.months : [d.month];
    view.replaceChildren(
      h("h2", { text: "Budgets" }),
      h("div", { class: "filters" }, select("b-month", "Month", months.map((m) => [m, monthName(m)]), d.month, (e) => budgets(view, e.target.value))),
      h("p", { class: "note", text: `${d.totalSpent.text} of ${d.totalLimit.text} budgeted` }),
      budgetList(d.budgets));
  }

  // DESKTOP1.1: what reports.js uses (read-only GETs through the same api()).
  const reportUI = {
    h, api, failed, card, select, monthName,
    get options() { return options; },
    view: () => $("view"),
  };

  function addForm(view) {
    if (!options) { view.replaceChildren(h("p", { class: "message error", text: "Couldn't load the form. Reload the page." })); return; }
    const o = options;
    const message = h("p", { class: "message", role: "status", "aria-live": "polite" });
    const type = () => (form.querySelector("input[name=type]:checked") || {}).value || "expense";
    const categorySelect = h("select", { id: "a-category" });
    const fillCategories = () => {
      const t = type();
      const keep = categorySelect.value;
      const fitting = o.categories.filter((c) => c.fits.includes(t));
      const other = o.categories.filter((c) => !c.fits.includes(t));
      categorySelect.replaceChildren(h("option", { value: "", text: "No category" }));
      const group = (label, items) => {
        if (!items.length) return;
        const g = h("optgroup", { label });
        for (const c of items) g.append(h("option", { value: c.id, text: c.group ? `${c.group} › ${c.name}` : c.name }));
        categorySelect.append(g);
      };
      group(t === "income" ? "Income categories" : "Spending categories", fitting);
      group("Other categories", other);
      categorySelect.value = keep;
    };
    const radio = (value, text, checked) => h("label", {}, h("input", { type: "radio", name: "type", value, checked, onchange: fillCategories }), text);
    const form = h("form", { class: "add", autocomplete: "off" },
      h("div", { class: "seg", role: "radiogroup", "aria-label": "Type" }, radio("expense", "Expense", true), radio("income", "Income", false)),
      h("label", { for: "a-amount", text: `Amount (${o.currencyCode})` }),
      h("input", { id: "a-amount", inputmode: "decimal", required: true, placeholder: "0.00" }),
      h("label", { for: "a-date", text: "Date" }),
      h("input", { id: "a-date", type: "date", value: o.today, required: true }),
      h("label", { for: "a-merchant", text: "Merchant" }),
      h("input", { id: "a-merchant", maxlength: 200 }),
      h("label", { for: "a-category", text: "Category" }), categorySelect,
      h("label", { for: "a-account", text: "Account" }),
      h("select", { id: "a-account", required: true }, o.accounts.map((a) => h("option", { value: a.id, text: a.name }))),
      h("label", { for: "a-notes", text: "Notes" }),
      h("textarea", { id: "a-notes", rows: 3, maxlength: 2000 }),
      h("div", { class: "actions" }, h("button", { type: "submit", class: "primary", text: "Save" })),
      message);
    fillCategories();
    let confirmDuplicate = false;
    const fields = () => ({
      type: type(), amount: $("a-amount").value, date: $("a-date").value, merchant: $("a-merchant").value,
      categoryId: categorySelect.value, accountId: $("a-account").value, notes: $("a-notes").value, confirmDuplicate,
    });
    form.addEventListener("input", () => { confirmDuplicate = false; });
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      message.className = "message";
      message.textContent = "Saving…";
      const r = await api("/api/transactions", "POST", fields());
      if (r.status === 201) {
        confirmDuplicate = false;
        message.className = "message ok";
        message.textContent = r.data.message || "Saved.";
        $("a-amount").value = "";
        $("a-merchant").value = "";
        $("a-notes").value = "";
        $("a-amount").focus();
        toast(r.data.message || "Saved.");
      } else if (r.status === 409 && r.data.duplicate) {
        confirmDuplicate = true;
        message.className = "message warn";
        message.replaceChildren(document.createTextNode(r.data.duplicate + " Save it again anyway? "),
          h("button", { type: "submit", class: "primary", text: "Save anyway" }));
      } else if (r.status !== 401) {
        message.className = "message error";
        message.textContent = r.data.error || "Couldn't save.";
      }
    });
    view.replaceChildren(h("h2", { text: "Add transaction" }),
      h("p", { class: "note", text: "Saved straight into My Private Tally on your iPhone, like typing it there." }), form);
    $("a-amount").focus();
  }

  // DESKTOP2: send ONE file to the phone. The browser declares the kind from the fixed allowlist; the
  // file goes as one application/octet-stream body with the CSRF header. The phone opens it in the
  // import preview — nothing is saved until the user confirms there. Refusals show the phone's words.
  function sendFileForm(view) {
    const formats = [
      ["bank-csv", "Bank or card statement (CSV)"],
      ["ofx", "OFX file"],
      ["qfx", "QFX file"],
      ["qif", "QIF file"],
      ["xlsx", "Excel workbook (.xlsx)"],
      ["budgets", "Budgets"],
      ["values", "Account values"],
      ["positions", "Investment positions"],
    ];
    const message = h("p", { class: "message", role: "status", "aria-live": "polite" });
    const fileInput = h("input", { id: "u-file", type: "file" });
    const formatSelect = h("select", { id: "u-format" }, formats.map(([v, label]) => h("option", { value: v, text: label })));
    const send = h("button", { type: "submit", class: "primary", text: "Send to iPhone" });
    const form = h("form", { class: "add", autocomplete: "off" },
      h("label", { for: "u-file", text: "Choose one file" }), fileInput,
      h("label", { for: "u-format", text: "What kind of file is this?" }), formatSelect,
      h("div", { class: "actions" }, send), message);
    form.addEventListener("submit", async (event) => {
      event.preventDefault();
      const file = fileInput.files && fileInput.files[0];
      if (!file) { message.className = "message error"; message.textContent = "Choose a file first."; return; }
      if (file.size === 0) { message.className = "message error"; message.textContent = "That file is empty."; return; }
      if (file.size > 5 * 1024 * 1024) {
        message.className = "message error";
        message.textContent = "That file is larger than 5 MB. Send a smaller file.";
        return;
      }
      message.className = "message";
      message.textContent = "Sending…";
      send.disabled = true;
      let res;
      let data = {};
      try {
        const buffer = await file.arrayBuffer();
        const query = "?format=" + encodeURIComponent(formatSelect.value) + "&name=" + encodeURIComponent(file.name);
        const init = { method: "POST", credentials: "same-origin", cache: "no-store",
          headers: { "Content-Type": "application/octet-stream" }, body: buffer };
        if (csrf) init.headers["X-CSRF-Token"] = csrf;
        res = await fetch("/api/import" + query, init);
        try { data = await res.json(); } catch (e) { data = {}; }
      } catch (e) {
        send.disabled = false;
        message.className = "message error";
        message.textContent = "Can't reach your iPhone. Is Open on Desktop still running on it?";
        return;
      }
      send.disabled = false;
      if (res.status === 401) { showPair("Paired session ended. Type a new code from your iPhone."); return; }
      if (res.status === 200) {
        message.className = "message ok";
        message.textContent = data.message || "Sent — check your phone.";
        toast(data.message || "Sent — check your phone.");
        fileInput.value = "";
      } else {
        message.className = "message error";
        message.textContent = data.error || "Couldn't send the file.";
      }
    });
    view.replaceChildren(
      h("h2", { text: "Send a file to the phone" }),
      h("p", { class: "note", text: "Pick one file and send it to your iPhone. It opens there in the import preview — "
        + "nothing is saved until you confirm on the phone. Up to 5 MB." }),
      form);
  }

  async function signOut() {
    await api("/api/signout", "POST", {});
    showPair("Signed out.");
  }

  document.addEventListener("DOMContentLoaded", async () => {
    $("pair-form").addEventListener("submit", pair);
    $("signout").addEventListener("click", signOut);
    for (const b of document.querySelectorAll("nav [data-view]")) b.addEventListener("click", () => show(b.dataset.view));
    const r = await api("/api/session");
    if (r.status === 200 && r.data.csrf) {
      csrf = r.data.csrf;
      await showApp();
    } else if (r.status !== 401) {
      showPair(r.data.error || "Can't reach your iPhone.");
    }
  });
})();
