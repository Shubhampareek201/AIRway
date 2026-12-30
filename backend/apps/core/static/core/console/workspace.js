// Progressive enhancements. Django owns permissions, form submissions and data.
(() => {
  function filterNavigation(rail) {
    const field = rail.querySelector("#aw-nav-search");
    const groups = [...rail.querySelectorAll(".aw-group")];
    const links = [...rail.querySelectorAll(".aw-scroll a")];
    const before = new Map();
    const normal = value => value.trim().toLocaleLowerCase();
    const targets = links.map(link => {
      const groupName = link.closest("details")?.dataset.name || "";
      return normal([link.textContent, link.dataset.keywords || "", groupName].join(" "));
    });
    function apply() {
      const q = normal(field.value);
      if (q && !before.size) groups.forEach(group => before.set(group, group.open));
      links.forEach((link, i) => {
        link.hidden = !q.split(/\s+/).every(word => targets[i].includes(word));
      });
      groups.forEach(group => {
        group.hidden = !group.querySelector("a:not([hidden])");
        if (q) group.open = !group.hidden;
        else if (before.has(group)) group.open = before.get(group);
      });
      if (!q) before.clear();
      const heading = rail.querySelector(".aw-kicker");
      if (heading) heading.hidden = groups.every(group => group.hidden);
      rail.querySelector(".aw-miss").hidden = links.some(link => !link.hidden);
      rail.querySelector(".aw-scroll").scrollTop = 0;
    }
    field.addEventListener("input", apply);
    field.addEventListener("keydown", event => {
      if (event.key === "Escape" && field.value) {
        event.preventDefault();
        event.stopPropagation();
        field.value = "";
        apply();
      } else if (event.key === "ArrowDown" || event.key === "Enter") {
        event.preventDefault();
        const first = links.find(link => !link.hidden && link.getClientRects().length);
        if (first) event.key === "Enter" ? first.click() : first.focus();
      }
    });
    if (field.value) apply();
    else rail.querySelector('[aria-current="page"]')?.scrollIntoView({block: "nearest"});
  }

  // Hide only secondary, read-only columns. Never hide errors, editors or a sort key.
  function columnToggle(header) {
    const secondary = {
      "bookings.booking": "variant booking_mode actual_contribution_status actual_contribution created_at",
      "bookings.bookingquote": "worker_payout_amount version responded_at",
      "bookings.customercampaign": "allow_stacking discount_type booking_sequence budget_reserved budget_spent",
      "catalog.service": "booking_mode pricing_type audience updated_at",
      "workers.workerprofile": "service_summary base_summary",
      "workers.workerwithdrawalrequest": "payout_reference paid_at paid_by",
      "workers.workerearning": "extra_work settlement_batch withdrawal_request commission_rate commission_amount adjustment_amount payout_reference paid_at paid_by",
      "payments.payment": "appointment_group extra_work gateway_fee_amount gateway_fee_tax_amount gateway_fee_recorded_at",
      "payments.paymentrefund": "dispute extra_work wallet_amount gateway_amount wallet_component_status gateway_component_status requested_by gateway_refund_id",
    }[header.dataset.model];
    const table = document.getElementById("result_list");
    if (!secondary || !table || table.querySelector(".errorlist, .errors")) return;
    const extra = [];
    for (const name of secondary.split(" ")) {
      const th = table.querySelector("th.column-" + name);
      const cells = [...table.querySelectorAll("tr.data-row .field-" + name)];
      if (!th || th.matches(".sorted, [aria-sort]") || !cells.length ||
          cells.some(cell => cell.querySelector("input, select, textarea, button"))) continue;
      extra.push(th, ...cells);
    }
    if (!extra.length) return;
    const button = header.querySelector("[data-columns]");
    const key = "airway.admin.columns." + header.dataset.model;
    function show(all) {
      extra.forEach(cell => cell.classList.toggle("aw-secondary", !all));
      button.textContent = all ? "Fewer columns" : "All columns";
      button.setAttribute("aria-expanded", String(all));
    }
    let all = false;
    try { all = localStorage.getItem(key) === "all"; } catch { /* storage is optional */ }
    show(all);
    button.hidden = false;
    button.addEventListener("click", () => {
      all = !all;
      show(all);
      try { localStorage.setItem(key, all ? "all" : "simple"); } catch { /* session only */ }
    });
  }

  function statusBadges() {
    const tones = {
      approved: "approved", paid: "approved", verified: "approved",
      completed: "approved", resolved: "approved", confirmed: "approved",
      rejected: "rejected", failed: "rejected", disputed: "rejected",
      pending: "pending", open: "pending", "in review": "pending",
      "review required": "pending", "awaiting manual payment": "pending",
      "in progress": "progress", assigned: "progress", processing: "progress",
      suspended: "suspended", refunded: "suspended", cancelled: "neutral",
    };
    for (const cell of document.querySelectorAll("#result_list .field-status, #result_list .field-state")) {
      if (cell.childElementCount) continue;
      const value = cell.textContent.trim();
      const tone = tones[value.toLowerCase()];
      if (typeof tone !== "string") continue;
      const badge = document.createElement("span");
      badge.className = "aw-badge " + tone;
      badge.textContent = value;
      cell.replaceChildren(badge);
    }
  }

  function sectionJump(jump) {
    const select = jump.querySelector("select");
    const headings = [...jump.closest("form").querySelectorAll("fieldset.module h2")]
      .filter(h => h.offsetHeight > 0 && !h.closest(".empty-form, .inline-related:not(.tabular)"));
    if (headings.length < 3) return;
    headings.forEach((heading, i) => select.add(new Option(heading.textContent.trim(), String(i))));
    jump.hidden = false;
    select.addEventListener("change", () => {
      if (!select.value) return;
      const target = headings[Number(select.value)];
      const details = target.closest("details");
      if (details) details.open = true;
      const focus = target.closest("summary") || target;
      if (!focus.hasAttribute("tabindex")) focus.tabIndex = -1;
      focus.focus({preventScroll: true});
      focus.scrollIntoView({
        block: "start",
        behavior: matchMedia("(prefers-reduced-motion: reduce)").matches ? "instant" : "smooth",
      });
      select.value = "";
    });
  }

  document.addEventListener("DOMContentLoaded", () => {
    const reveal = document.querySelector("[data-password]");
    const password = document.getElementById("id_password");
    if (reveal && password) {
      reveal.hidden = false;
      reveal.addEventListener("click", () => {
        password.type = password.type === "password" ? "text" : "password";
        reveal.textContent = password.type === "password" ? "Show" : "Hide";
      });
    }
    const nav = document.querySelector(".aw-rail");
    if (nav) filterNavigation(nav);
    const header = document.querySelector(".aw-list-head");
    if (header) {
      statusBadges();
      columnToggle(header);
    }
  });
  window.addEventListener("load", () => {
    const jump = document.querySelector(".aw-jump");
    if (jump) sectionJump(jump);
  });
})();
