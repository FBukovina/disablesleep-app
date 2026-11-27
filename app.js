(function () {
  // Interactive Popover & Menu Bar Simulator
  const popover = document.getElementById("sim-popover");
  const menubarBtn = document.getElementById("sim-menubar-btn");
  const menubarIcon = document.getElementById("sim-menubar-icon");
  const menubarTimer = document.getElementById("sim-menubar-timer");
  const iconAwake = document.getElementById("sim-icon-awake");
  const iconSleep = document.getElementById("sim-icon-sleep");
  const statusTitle = document.getElementById("sim-status-title");
  const statusSub = document.getElementById("sim-status-sub");
  const toggleBtn = document.getElementById("sim-toggle-btn");
  const sectionCountdown = document.getElementById("sim-section-countdown");
  const quitLabel = document.getElementById("sim-quit-label");
  const badgeToggle = document.getElementById("sim-badge-toggle");
  const chipBtns = Array.from(document.querySelectorAll(".pop-chip"));
  const cutoffBtns = Array.from(document.querySelectorAll(".pop-segmented button"));

  const SHIELD_BOLT_SVG =
    '<svg viewBox="0 0 20 20" width="14" height="14" fill="currentColor"><path d="M10 1.8 3.5 4.5v4.8c0 4.55 2.77 8.67 6.5 9.9 3.73-1.23 6.5-5.35 6.5-9.9V4.5L10 1.8Zm.65 4.2-.95 3.1h2.2l-2.55 4.9.65-3.3H7.8l2.85-4.7Z"/></svg>';
  const MOON_SVG =
    '<svg viewBox="0 0 20 20" width="14" height="14" fill="currentColor"><path d="M9.7 2.7a7.4 7.4 0 1 0 7.6 9.5.62.62 0 0 0-.85-.73A6.15 6.15 0 0 1 8.7 3.7a.62.62 0 0 0 .12-.98.64.64 0 0 0 .88-.02Z"/></svg>';

  let isAwake = true;
  let selectedDurationSecs = 7200; // 2h default in preview
  let remainingSecs = 7200;

  function formatCountdown(total) {
    const s = Math.max(0, total);
    const h = Math.floor(s / 3600);
    const m = Math.floor((s % 3600) / 60);
    const sec = s % 60;
    const mm = String(m).padStart(2, "0");
    const ss = String(sec).padStart(2, "0");
    return h > 0 ? `${h}:${mm}:${ss}` : `${mm}:${ss}`;
  }

  function formatCompact(total) {
    const s = Math.max(0, total);
    const h = Math.floor(s / 3600);
    const m = Math.floor((s % 3600) / 60);
    if (h > 0) return `${h}h${String(m).padStart(2, "0")}m`;
    if (m > 0) return `${m}m`;
    return `${s}s`;
  }

  function renderSim() {
    if (!popover) return;
    popover.classList.toggle("is-awake", isAwake);
    menubarBtn.classList.toggle("is-active", isAwake);
    menubarIcon.innerHTML = isAwake ? SHIELD_BOLT_SVG : MOON_SVG;

    iconAwake.classList.toggle("hidden", !isAwake);
    iconSleep.classList.toggle("hidden", isAwake);

    if (isAwake) {
      statusTitle.textContent = "Lid-Closed Awake";
      toggleBtn.textContent = "Turn Off";
      quitLabel.innerHTML = "&#9211; Restore Sleep &amp; Quit";
      if (selectedDurationSecs > 0) {
        const formatted = formatCountdown(remainingSecs);
        statusSub.innerHTML = `Safe to close lid &bull; ${formatted} left`;
        statusSub.classList.add("is-accent");
        sectionCountdown.textContent = formatted;
      } else {
        statusSub.innerHTML = "Safe to close lid &bull; Agents stay active";
        statusSub.classList.remove("is-accent");
        sectionCountdown.textContent = "";
      }

      if (badgeToggle && badgeToggle.checked) {
        menubarTimer.textContent =
          selectedDurationSecs > 0 ? formatCompact(remainingSecs) : "ON";
        menubarTimer.classList.remove("hidden");
      } else {
        menubarTimer.classList.add("hidden");
      }
    } else {
      statusTitle.textContent = "Normal Sleep";
      statusSub.textContent = "Mac sleeps when lid is closed";
      statusSub.classList.remove("is-accent");
      toggleBtn.textContent = "Turn On";
      sectionCountdown.textContent = "";
      quitLabel.innerHTML = "&#9211; Quit";
      menubarTimer.classList.add("hidden");
    }
  }

  function toggleAwake() {
    isAwake = !isAwake;
    if (isAwake && selectedDurationSecs > 0 && remainingSecs <= 0) {
      remainingSecs = selectedDurationSecs;
    }
    renderSim();
  }

  if (toggleBtn) toggleBtn.addEventListener("click", toggleAwake);
  if (menubarBtn) menubarBtn.addEventListener("click", toggleAwake);
  if (badgeToggle) badgeToggle.addEventListener("change", renderSim);

  chipBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      chipBtns.forEach((b) => b.classList.remove("is-selected"));
      btn.classList.add("is-selected");
      selectedDurationSecs = parseInt(btn.getAttribute("data-duration") || "0", 10);
      remainingSecs = selectedDurationSecs;
      renderSim();
    });
  });

  cutoffBtns.forEach((btn) => {
    btn.addEventListener("click", () => {
      cutoffBtns.forEach((b) => b.classList.remove("is-selected"));
      btn.classList.add("is-selected");
    });
  });

  setInterval(() => {
    if (isAwake && selectedDurationSecs > 0 && remainingSecs > 0) {
      remainingSecs -= 1;
      renderSim();
    }
  }, 1000);

  renderSim();

  // Copy button for quarantine helper snippet
  document.querySelectorAll("[data-copy-target]").forEach((btn) => {
    btn.addEventListener("click", async () => {
      const targetId = btn.getAttribute("data-copy-target");
      const el = targetId ? document.getElementById(targetId) : null;
      if (!el) return;
      try {
        await navigator.clipboard.writeText(el.textContent.trim());
        const prev = btn.textContent;
        btn.textContent = "Copied!";
        setTimeout(() => {
          btn.textContent = prev;
        }, 1600);
      } catch (_) {}
    });
  });

  // Hydrate latest version, file size, and SHA-256 from latest.json
  fetch("./latest.json", { cache: "no-store" })
    .then((res) => (res.ok ? res.json() : null))
    .then((data) => {
      if (!data) return;
      if (data.version) {
        document.querySelectorAll("[data-version-pill]").forEach((el) => {
          el.textContent = `v${data.version}`;
        });
        document.querySelectorAll("[data-version-text]").forEach((el) => {
          el.textContent = data.version;
        });
      }
      if (data.dmg && data.dmg.latestUrl) {
        document.querySelectorAll("[data-dmg-link]").forEach((el) => {
          el.setAttribute("href", data.dmg.latestUrl);
        });
      }
      if (data.zip && data.zip.latestUrl) {
        document.querySelectorAll("[data-zip-link]").forEach((el) => {
          el.setAttribute("href", data.zip.latestUrl);
        });
      }
      if (data.dmg && data.dmg.sha256) {
        const shaEl = document.querySelector("[data-dmg-sha]");
        if (shaEl) shaEl.textContent = data.dmg.sha256;
      }
      if (data.dmg && data.dmg.sizeBytes && data.version) {
        const kb = Math.max(100, Math.round(data.dmg.sizeBytes / 1024));
        const sizeLabel = kb >= 1024 ? `${(kb / 1024).toFixed(1)} MB` : `${kb} KB`;
        const metaEl = document.querySelector("[data-release-meta]");
        if (metaEl) {
          metaEl.innerHTML = `Version ${data.version} &bull; Universal (Apple Silicon &amp; Intel) &bull; ${sizeLabel} DMG`;
        }
      }
    })
    .catch(() => {});
})();
