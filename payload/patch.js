(async () => {
  const sleep = ms => new Promise(r => setTimeout(r, ms));
  const log = (...a) => console.log("[adpatch]", ...a);

  log("loaded in", location.href, "| top window:", window === window.top);
  if (window !== window.top) return; // skip embedded iframes

  let q;
  for (let i = 0; i < 600 && !q; i++) {
    q = window.rspackChunk || window.webpackChunkclient_web || window.rspackChunkclient_web;
    if (!q) await sleep(100);
  }
  if (!q) return log("chunk queue not found in", location.href, "| window keys:", Object.keys(window).filter(k => /chunk|webpack|rspack/i.test(k)));
  // wait until the app is fully rendered before touching any modules
  log("chunk queue found, waiting for UI");
  while (document.readyState !== "complete") await sleep(200);
  for (let i = 0; i < 100 && !document.querySelector(".Root, #main, [data-testid='main'], .main-view-container"); i++) await sleep(200);
  await sleep(5000);
  log("UI ready, scanning modules");

  const req = q.push([[Symbol()], {}, r => r]);

  let svc = {}, transports = [];
  for (let attempt = 0; attempt < 60; attempt++) {
    svc = {}; transports = [];
    for (const id of Object.keys(req.m)) {
      let m; try { m = req(id); } catch { continue; }
      if (!m || typeof m !== "object") continue;
      try {
        for (const v of Object.values(m)) {
          if (typeof v === "function" && v.SERVICE_ID) svc[v.SERVICE_ID] = v;
          else if (v && typeof v === "object" && v.transport) transports.push(v.transport);
        }
      } catch {}
    }
    if (svc["spotify.ads.esperanto.proto.Slots"] && transports.length) break;
    if (attempt % 5 === 0) log("waiting for ad services... attempt", attempt, "services:", Object.keys(svc).length, "transports:", transports.length);
    await sleep(1000);
  }
  const Slots = svc["spotify.ads.esperanto.proto.Slots"];
  const Settings = svc["spotify.ads.esperanto.proto.Settings"];
  const Testing = svc["spotify.ads.esperanto.proto.Testing"];
  if (!Slots || !Settings || !transports.length) return log("services not found | Slots:", !!Slots, "Settings:", !!Settings, "transports:", transports.length);

  let transport = null, slots = null;
  for (const t of transports) {
    try { const c = new Slots(t); await c.getSlots(); transport = t; slots = c; break; } catch {}
  }
  if (!transport) return log("no working transport");
  const settings = new Settings(transport);
  const testing = Testing ? new Testing(transport) : null;

  // timeInterval is bigint or string depending on client version
  const both = async fn => { for (const v of [0n, "0"]) { try { await fn(v); return; } catch {} } };

  async function apply() {
    try {
      const { adSlots } = await slots.getSlots();
      for (const s of adSlots) {
        const id = s.slotId || s.slot_id;
        try { await slots.clearAllAds({ slotId: id }); } catch {}
        try { await settings.updateAdServerEndpoint({ slotIds: [id], url: "http://localhost/no/thanks" }); } catch {}
        try { await settings.updateSlotEnabled({ slotId: id, enabled: false }); } catch {}
        await both(v => settings.updateStreamTimeInterval({ slotId: id, timeInterval: v }));
        await both(v => settings.updateDisplayTimeInterval({ slotId: id, timeInterval: v }));
      }
    } catch (e) { log("apply failed", e); }
  }

  try { if (testing) await testing.addPlaytime({ seconds: -1e11 }); } catch (e) { log("playtime failed", e); }
  const hasAd = s => !!(s.hasActiveAd || s.hasAvailableAds || (s.availableAds && s.availableAds.length));
  const stats = { checks: 0, seen: 0, blocked: 0, leaked: 0 };
  window.__adpatchStats = stats;
  let busy = false;

  async function check() {
    if (busy) return;
    busy = true;
    try {
      stats.checks++;
      const { adSlots } = await slots.getSlots();
      const bad = adSlots.filter(hasAd);
      if (bad.length) {
        const names = bad.map(s => s.slotId || s.slot_id).join(", ");
        stats.seen++;
        log("AD DETECTED in slot(s):", names, bad.map(s => ({ active: s.hasActiveAd, available: s.hasAvailableAds, count: (s.availableAds || []).length })));
        await apply();
        const after = (await slots.getSlots()).adSlots.filter(hasAd);
        if (after.length) {
          stats.leaked++;
          log("STILL PRESENT after clearing:", after.map(s => s.slotId || s.slot_id).join(", "), "(ad may play)");
        } else {
          stats.blocked++;
          log("AD BLOCKED (slots clean). total blocked:", stats.blocked);
        }
      }
    } catch (e) { log("check failed", e); }
    busy = false;
  }

  await apply();
  setInterval(check, 1500);
  setInterval(apply, 15000);
  setInterval(() => log("alive. checks:", stats.checks, "| ads seen:", stats.seen, "| blocked:", stats.blocked, "| leaked:", stats.leaked), 60000);
  log("started. Stats available as window.__adpatchStats");
})();
