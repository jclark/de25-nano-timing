"use strict";
const $ = id => document.getElementById(id);
const store = {
  get(k, d) { try { return JSON.parse(localStorage.getItem(k)) ?? d; } catch { return d; } },
  set(k, v) { try { localStorage.setItem(k, JSON.stringify(v)); } catch { /* private mode */ } },
};
let rot = store.get("rotation", 0);
let beepOn = store.get("beep", true);
let Layout = null, Board = null, state = null, chosen = null, audio = null, lastPhase = null, lastCurrent = null;
const drawn = {};

// Replace a part of the page only when it changes, so that animations and
// focus survive the polling.
function put(id, html) {
  if (drawn[id] === html) return false;
  drawn[id] = html;
  $(id).innerHTML = html;
  return true;
}

async function send(name, arg = null) {
  try {
    const r = await fetch("/api/" + name, {
      method: "POST", headers: { "Content-Type": "application/json" }, body: JSON.stringify(arg) });
    const { error } = await r.json();
    showError(error);
  } catch { /* the poll reports it */ }
  await poll();
}
function showError(e) { $("error").hidden = !e; $("error").textContent = e || ""; }

function beep(freqs) {
  if (!beepOn || !audio) return;
  freqs.forEach((hz, i) => {
    const o = audio.createOscillator(), g = audio.createGain(), t = audio.currentTime + i * 0.14;
    o.frequency.value = hz;
    g.gain.setValueAtTime(0.0001, t);
    g.gain.exponentialRampToValueAtTime(0.2, t + 0.02);
    g.gain.exponentialRampToValueAtTime(0.0001, t + 0.13);
    o.connect(g).connect(audio.destination);
    o.start(t); o.stop(t + 0.14);
  });
}

const ps = v => { const n = Math.round(v); return (n > 0 ? "+" : n < 0 ? "−" : "") + Math.abs(n); };
const where = ch => { const p = Board.input(ch); return `${p.header} pin ${p.n}`; };
const esc = s => String(s).replace(/[&<>"]/g, c => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;" }[c]));

const bold = s => esc(s).replace(/\*\*(.+?)\*\*/g, "<b>$1</b>");
// The connectors that have inputs, and the channels on each.
function groups() {
  const out = {};
  for (const ch of Layout.inputs) (out[Board.input(ch).header] ??= []).push(ch);
  return out;
}

// ------------------------------------------------------------------ setup

function setup() {
  const busy = new Set(state.busy);
  if (!chosen) chosen = new Set(Layout.inputs.filter(c => !busy.has(c)));
  for (const c of busy) chosen.delete(c);
  const row = ch => `<label class="${busy.has(ch) ? "busy" : ""}"><input type="checkbox" data-ch="${ch}" ` +
    `${chosen.has(ch) ? "checked" : ""} ${busy.has(ch) ? "disabled" : ""}>pin ${Board.input(ch).n} ` +
    `<small>${busy.has(ch) ? "in use" : "channel " + ch}</small></label>`;
  const group = ([name, channels]) => `<fieldset><legend>${name} <button class="link" data-all="${name}">all</button> ` +
    `<button class="link" data-none="${name}">none</button></legend>${channels.map(row).join("")}</fieldset>`;
  put("instructions", `
    <h2>Before you start</h2>
    <ol class="prep">
      <li><b>Turn the drawing</b> until it matches the board in front of you.</li>
      <li>${bold(Layout.setup)}</li>
      <li>${bold(Layout.jumper[0])}</li>
      <li><b>Unplug everything</b> from <b>${esc(state.pin)}</b> and from the inputs you are going to measure.</li>
      <li>${bold(Layout.jumper[1])}</li>
    </ol>
    <h3>Inputs to measure</h3>
    <div class="inputs">${Object.entries(groups()).map(group).join("")}</div>
    ${busy.size ? `<p class="note">Inputs in use belong to another program, such as chrony. Stop it and reload this page to measure them.</p>` : ""}`);
  put("closeup", ""); put("status", "");
  const n = chosen.size;
  put("actions", `<button id="start" class="main" ${n < 2 ? "disabled" : ""}>Start</button>
    <span class="note">${n < 2 ? "Choose at least two inputs." : `${n} inputs, about ${Math.max(1, Math.round((n + 1) * 20 / 60))} minutes`}</span>`);
  put("board", Board.full(rot, { chosen, busy }));
}

// ------------------------------------------------------------------ steps

const isStep = () => ["connect", "measure", "check"].includes(state.phase);

function guide() {
  const g = state.guide;
  put("instructions", (state.current === null ? "" : `<p class="count">Step ${state.current + 1} of ${state.steps.length}</p>`) +
    `<h2>${esc(g.title)}</h2>` + g.text.map(t => `<p>${esc(t)}</p>`).join(""));
  put("status", `<div class="signal ${g.tone}"><span class="dot"></span><span>${esc(g.message)}</span></div>` +
    (g.progress === null ? "" : `<div class="bar"><i></i></div>`));
  const fill = document.querySelector("#status .bar i");
  if (fill) fill.style.width = g.progress * 100 + "%";
}

function starting() {
  guide();
  put("closeup", ""); put("actions", "");
  put("board", Board.full(rot, {}));
}

function step() {
  guide();
  const s = state.steps[state.current], to = Board.input(s.channel);
  const from = state.from === null ? null : Board.input(state.from);
  const arrived = state.phase !== "connect" || state.verdict === "right" || state.from === s.channel;
  const o = arrived ? { at: to } : { at: from, to };
  put("board", Board.full(rot, o));
  put("closeup", Board.closeup(rot, o));

  const skip = s.kind === "reference" ? "" : `<button class="quiet" data-cmd="skip">Skip this ${s.kind === "repeat" ? "step" : "input"}</button>`;
  put("actions", (state.phase === "check"
    ? `<button class="main" data-redo="${state.current}">Measure again</button><button class="quiet" data-cmd="accept">Keep it anyway</button>`
    : skip) + `<label class="beep"><input type="checkbox" id="beep" ${beepOn ? "checked" : ""}>Beep when it is time for the next pin</label>`);
}

function done() {
  const f = state.file, n = state.results.channels.filter(c => "skew" in c).length;
  put("instructions", `<h2>Calibration finished</h2>
    <p>${n} inputs measured. You can remove the jumper. The results are in one file:</p>
    <p class="file"><a class="main button" href="/api/file" download>Download</a> <code>${esc(f.name)}</code></p>
    ${f.path ? `<p>There is a copy ${state.dry_run ? "on this machine" : "on the board"}. To apply one, run this on the board:</p>
      <pre>sudo ./mctc-skew load ${esc(/^[\w./~-]+$/.test(f.path) ? f.path : "'" + f.path.replaceAll("'", "'\\''") + "'")}</pre>`
    : `<p class="note">${esc(f.error)} Copy the download to the board to load it.</p>`}
    ${state.dry_run ? `<p class="note">The numbers are invented, so <code>load</code> refuses this file.</p>`
    : `<p class="note">Load it again each time the board restarts. Calibrate again after changing the FPGA image.</p>`}`);
  put("closeup", ""); put("status", "");
  put("actions", `<button class="quiet" data-cmd="stop">New calibration</button>`);
  put("board", Board.full(rot, {}));
}

function results() {
  const r = state.results, show = r && (state.steps.some(s => s.done));
  $("results").hidden = !show;
  if (!show) return;
  const now = state.current === null ? null : state.steps[state.current].channel;
  const can = ["connect", "check", "done"].includes(state.phase);
  const rows = r.channels.map(c => {
    const status = "skew" in c
      ? `<td>${ps(c.skew)}</td><td>${c.spread.toFixed(0)}</td>`
      : `<td colspan="2" class="muted">${c.skipped ? "skipped" : c.channel === now ? "now" : ""}</td>`;
    const redo = can && ("skew" in c || c.skipped)
      ? `<button class="link" data-redo="${c.step}">Measure again</button>` : "";
    const mark = c.step === 0 ? " (reference)" : c.warnings && c.warnings.length ? " (doubtful)" : "";
    return `<tr class="${c.channel === now ? "now" : ""}"><th scope="row">${where(c.channel)}${mark}</th><td>${c.channel}</td>${status}<td>${redo}</td></tr>`;
  }).join("");
  const rep = r.repeat ? `<p>Unplugging and reconnecting it changed the reference by <b>${ps(r.repeat.change)} ps</b>. Every number here is uncertain by at least that much.</p>` : "";
  put("results", `<h2>Results so far</h2>`.replace(" so far", state.phase === "done" ? "" : " so far") +
    `<div class="scroll"><table><thead><tr><th>Input</th><th>Channel</th><th>Skew (ps)</th><th>Spread (ps)</th><th></th></tr></thead>
    <tbody>${rows}</tbody></table></div>${rep}
    <p class="note">Positive skew: the input reports an edge late. Only rising edges are timed. Spread is the standard deviation of single measurements.</p>`);
}

// ------------------------------------------------------------------- page

function render() {
  if (!state) return;
  document.body.dataset.phase = state.phase;
  $("host").textContent = state.dry_run ? "simulated board" : `${state.host}, core ${state.core}`;
  $("dry").hidden = !state.dry_run;
  $("unplug").hidden = !isStep();
  $("stop").hidden = !isStep();
  if (state.error) showError(state.error);
  if (state.phase === "setup") setup();
  else if (state.phase === "starting") starting();
  else if (state.phase === "done") done();
  else step();
  results();
  if (lastPhase && state.phase !== lastPhase) {
    // Bring a new instruction into view on a small screen.
    if (state.current !== lastCurrent && $("panel").getBoundingClientRect().top < 0) $("panel").scrollIntoView();
    if (state.phase === "done") beep([660, 880, 1100]);
    else if (state.phase === "check") beep([330, 330]);
    else if (state.phase === "connect" && lastPhase === "measure" && state.current !== lastCurrent) beep([660, 880]);
  }
  lastPhase = state.phase;
  lastCurrent = state.current;
}

let polling = false;
async function poll() {
  if (polling) return;
  polling = true;
  try {
    if (!Board) {
      Layout = await (await fetch("/api/layout")).json();
      Board = makeBoard(Layout);
    }
    const r = await fetch("/api/state", { signal: AbortSignal.timeout(3000) });
    state = await r.json();
    $("offline").hidden = true;
    render();
  } catch (e) {
    if (e instanceof TypeError || e.name === "TimeoutError") $("offline").hidden = false;
    else throw e;
  } finally { polling = false; }
}

function turnBy(q) { rot = (rot + q + 4) % 4; store.set("rotation", rot); render(); }
$("cw").onclick = () => turnBy(1);
$("ccw").onclick = () => turnBy(-1);
$("stop").onclick = () => { if (confirm("Stop and discard these measurements?")) send("stop"); };
$("unplug").onclick = () => send("plug", null);

document.addEventListener("change", e => {
  if (e.target.id === "beep") { beepOn = e.target.checked; store.set("beep", beepOn); }
  if (e.target.dataset.ch) {
    const ch = +e.target.dataset.ch;
    e.target.checked ? chosen.add(ch) : chosen.delete(ch);
    render();
  }
});
document.addEventListener("click", e => {
  audio ??= window.AudioContext ? new AudioContext() : null;
  const b = e.target.closest("button"), p = e.target.closest("[data-pin]");
  if (b?.id === "start") send("start", [...chosen].sort((x, y) => x - y));
  else if (b?.dataset.cmd) send(b.dataset.cmd);
  else if (b?.dataset.redo) send("redo", +b.dataset.redo);
  else if (b?.dataset.all || b?.dataset.none) {
    for (const c of groups()[b.dataset.all ?? b.dataset.none])
      b.dataset.all && !state.busy.includes(c) ? chosen.add(c) : chosen.delete(c);
    render();
  } else if (p && state) {
    const ch = Layout.pins.find(q => `${q.header}-${q.n}` === p.dataset.pin).channel;
    if (state.phase === "setup" && ch !== null && !state.busy.includes(ch)) {
      chosen.has(ch) ? chosen.delete(ch) : chosen.add(ch);
      render();
    } else if (state.dry_run && isStep()) send("plug", ch);
  }
});
poll();
setInterval(poll, 250);
