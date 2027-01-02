#!/usr/bin/env node
// Drives the whole procedure in Chrome on a simulated board:
//
//   node test_browser.mjs [COMMAND...]
//
// COMMAND starts the program (default: skew.py --dry-run beside this file). The
// options for the address, port and results are added to it. Needs Node 22 or
// later and Chrome, and nothing else. CHROME names the browser.

import assert from "node:assert/strict";
import { spawn } from "node:child_process";
import { mkdtempSync, readFileSync, rmSync } from "node:fs";
import { createServer } from "node:net";
import { tmpdir } from "node:os";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";

const here = dirname(fileURLToPath(import.meta.url));
const command = process.argv.length > 2 ? process.argv.slice(2)
  : ["python3", join(here, "skew.py"), "--dry-run"];
const work = mkdtempSync(join(tmpdir(), "skew-browser-"));
const children = [];
const sleep = ms => new Promise(r => setTimeout(r, ms));

function start(cmd, args) {
  const p = spawn(cmd, args, { stdio: ["ignore", "ignore", "pipe"] });
  p.errors = "";
  p.stderr.on("data", d => { p.errors += d; });
  p.on("error", e => { p.errors += e; });
  p.ended = new Promise(r => { p.on("exit", r); p.on("error", r); });
  children.push(p);
  return p;
}

async function until(what, test, seconds = 20) {
  const end = Date.now() + seconds * 1000;
  let last;
  while (Date.now() < end) {
    try { if ((last = await test())) return last; } catch (e) { last = e; }
    await sleep(50);
  }
  throw new Error(`timed out waiting for ${what}: ${last}`);
}

const freePort = () => new Promise(r => {
  const s = createServer().listen(0, "127.0.0.1", () => {
    const { port } = s.address();
    s.close(() => r(port));
  });
});

// The part of Chrome's DevTools protocol that this needs.
async function openPage(url) {
  const profile = join(work, "profile");
  start(process.env.CHROME ?? "google-chrome", ["--headless=new", "--no-first-run", "--remote-debugging-port=0",
    `--user-data-dir=${profile}`, "--window-size=1300,1000", "about:blank"]);
  const port = await until("Chrome", () => readFileSync(join(profile, "DevToolsActivePort"), "utf8").split("\n")[0]);
  const target = await until("a page", async () =>
    (await (await fetch(`http://127.0.0.1:${port}/json`)).json()).find(t => t.type === "page"));
  const ws = new WebSocket(target.webSocketDebuggerUrl);
  await new Promise((ok, bad) => { ws.onopen = ok; ws.onerror = bad; });
  const waiting = new Map(), faults = [], dialogs = [];
  let id = 0;
  const call = (method, params = {}) => new Promise((ok, bad) => {
    waiting.set(++id, { ok, bad });
    ws.send(JSON.stringify({ id, method, params }));
  });
  ws.onmessage = ({ data }) => {
    const m = JSON.parse(data);
    if (m.id) {
      const w = waiting.get(m.id);
      waiting.delete(m.id);
      m.error ? w.bad(new Error(m.error.message)) : w.ok(m.result);
    } else if (m.method === "Runtime.exceptionThrown") {
      const d = m.params.exceptionDetails;
      faults.push(d.exception?.description ?? d.text);
    } else if (m.method === "Page.javascriptDialogOpening") {
      dialogs.push(m.params.message);
      call("Page.handleJavaScriptDialog", { accept: true });
    }
  };
  await call("Runtime.enable");
  await call("Page.enable");
  const run = async expression => {
    const r = await call("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
    if (r.exceptionDetails) throw new Error(r.exceptionDetails.exception?.description ?? r.exceptionDetails.text);
    return r.result.value;
  };
  const load = async () => {
    await call("Page.navigate", { url });
    await until("the page", () => run(`document.readyState === "complete" && !!document.querySelector("#board svg")`));
  };
  await load();
  return { run, load, faults, dialogs };
}

const text = sel => page.run(`document.querySelector(${JSON.stringify(sel)})?.innerText ?? ""`);
const has = sel => page.run(`!!document.querySelector(${JSON.stringify(sel)})`);
const click = sel => page.run(`(() => { const e = document.querySelector(${JSON.stringify(sel)});
  if (!e) throw Error("nothing to click at " + ${JSON.stringify(sel)});
  e.dispatchEvent(new MouseEvent("click", { bubbles: true, cancelable: true })); })()`);
const sees = (sel, re, seconds) => until(`${re} in ${sel}`, async () => re.test(await text(sel)), seconds);
const state = async () => (await fetch(url + "api/state")).json();
let page, url;

async function main() {
  const port = await freePort();
  url = `http://127.0.0.1:${port}/`;
  const program = start(command[0], [...command.slice(1), "--bind", "127.0.0.1", "--port", String(port),
    "--pairs", "400", "--output", work]);
  await until("the program", async () => {
    if (program.exitCode !== null) throw new Error(program.errors);
    return (await fetch(url)).ok;
  });
  const layout = await (await fetch(url + "api/layout")).json();
  const inputs = layout.pins.filter(p => p.channel !== null).sort((a, b) => a.channel - b.channel);
  const plug = p => click(`#board [data-pin="${p.header}-${p.n}"]`);
  const pinName = p => `${p.header} pin ${p.n}`;
  const atStep = (n, kind = "connect") => until(`step ${n}`, async () => {
    const s = await state();
    if (s.error) throw new Error(s.error);
    return s.phase === kind && s.current === n;
  }).then(() => sees("#instructions", new RegExp(`^Step ${n + 1} of`)));
  page = await openPage(url);

  // Setup: the inputs on offer, and turning the drawing.
  assert.equal(await page.run(`document.querySelectorAll("[data-ch]").length`), inputs.length);
  assert.equal(await page.run(`document.querySelectorAll("[data-ch]:checked").length`), inputs.length);
  assert.equal(await page.run(`document.querySelectorAll("#board .p-source").length`), 1);
  const box = () => page.run(`document.querySelector("#board svg").getAttribute("viewBox")`);
  const views = [await box()];
  for (let i = 0; i < 4; i++) { await click("#cw"); views.push(await box()); }
  assert.equal(views[4], views[0]);
  assert.equal(new Set(views).size, 4);
  await click("#ccw");
  await page.load();
  assert.equal(await box(), views[3], "the rotation survives a reload");
  await click("#cw");

  // Choose four inputs: by list, and by clicking pins on the drawing.
  for (const b of await page.run(`[...document.querySelectorAll("[data-none]")].map(e => e.dataset.none)`))
    await click(`[data-none="${b}"]`);
  assert.equal(await page.run(`document.querySelectorAll("[data-ch]:checked").length`), 0);
  assert.ok(await page.run(`document.querySelector("#start").disabled`));
  const use = [inputs[0], inputs[1], inputs[2], inputs.at(-1)], wrong = inputs[3];
  await click(`[data-ch="${use[0].channel}"]`);
  await click(`[data-ch="${use[1].channel}"]`);
  await plug(use[2]);
  await plug(use[3]);
  assert.equal(await page.run(`document.querySelectorAll("[data-ch]:checked").length`), 4);
  await click("#start");

  await atStep(0);
  assert.match(await text("#instructions"), new RegExp(`Connect ${pinName(layout.pins.find(p => p.kind === "source"))} to ${pinName(use[0])}`));
  assert.ok(!await has(`[data-cmd="skip"]`), "the reference cannot be skipped");
  assert.ok(await has("#closeup svg"));
  await plug(use[0]);
  await atStep(1);
  assert.match(await text("#results"), /reference/);

  // A wrong pin, in every rotation, with both drawings showing the move.
  await plug(wrong);
  await sees("#status", new RegExp(`Wrong pin\\. That is ${pinName(wrong)}, not ${pinName(use[1])}`));
  for (let i = 0; i < 4; i++) {
    for (const part of ["#board", "#closeup"]) {
      assert.ok(await has(`${part} .jumper`), part);
      assert.ok(await has(`${part} path.move`), part);
      assert.ok(!/NaN|undefined/.test(await page.run(`document.querySelector("${part}").innerHTML`)), part);
    }
    await click("#cw");
  }

  // Pull it off during the measurement, then plug it in again.
  await plug(use[1]);
  await atStep(1, "measure");
  await click("#unplug");
  await sees("#status", /The signal was lost/);
  await plug(use[1]);
  await atStep(2);

  // Skip one input, and reload in the middle.
  await click(`[data-cmd="skip"]`);
  await atStep(3);
  await sees("#results", /skipped/);
  await page.load();
  await atStep(3);
  await plug(use[3]);
  await atStep(4);
  assert.match(await text("#instructions"), /first input again/);

  // Measure an earlier one again, then the repeat of the reference.
  await click(`#results [data-redo="1"]`);
  await atStep(1);
  await plug(use[1]);
  await atStep(4);
  await plug(use[0]);
  await sees("#instructions", /Calibration finished/);
  assert.match(await text("#instructions"), /3 inputs measured/);
  const file = await page.run(`fetch(document.querySelector(".file a").href).then(r => r.text())`);
  assert.deepEqual([...file.matchAll(/^channel(\d+) /gm)].map(m => +m[1]), [use[0], use[1], use[3]].map(p => p.channel));
  const { file: saved } = await state();
  assert.equal(readFileSync(saved.path, "utf8"), file);

  // A new calibration, cancelled.
  await click(`[data-cmd="stop"]`);
  await sees("#instructions", /Before you start/);
  await click("#start");
  await atStep(0);
  await click("#stop");
  await sees("#instructions", /Before you start/);
  assert.equal(page.dialogs.length, 1);
  assert.equal((await state()).phase, "setup");

  // The program goes away.
  program.kill("SIGINT");
  await program.ended;
  await until("the notice", () => page.run(`!document.querySelector("#offline").hidden`));
  assert.deepEqual(page.faults, []);
  assert.equal(program.errors, "");
  console.log("browser workflow: passed");
}

try {
  await main();
} catch (e) {
  console.error(e);
  process.exitCode = 1;
} finally {
  for (const p of children) if (p.exitCode === null) p.kill();
  await Promise.all(children.map(p => p.ended));
  rmSync(work, { recursive: true, force: true, maxRetries: 5 });
}
process.exit();
