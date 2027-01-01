"use strict";
// Draws the board as SVG from the data in layout.py. Units are millimetres.

function makeBoard(L) {
  const W = L.width, H = L.height, PITCH = L.pitch, PINS = L.pins;
  const pin = (header, n) => PINS.find(p => p.header === header && p.n === n);
  const input = ch => PINS.find(p => p.channel === ch);
  const SOURCE = pin(...L.source);

  // Rotation by quarter turns clockwise. Text is placed at turned positions
  // but always drawn upright.
  const turn = (r, x, y) => [[x, y], [H - y, x], [W - x, H - y], [y, W - x]][r];
  const turnDir = (r, x, y) => [[x, y], [-y, x], [-x, -y], [y, -x]][r];
  function box(r, x, y, w, h) {
    const [ax, ay] = turn(r, x, y), [bx, by] = turn(r, x + w, y + h);
    return { x: Math.min(ax, bx), y: Math.min(ay, by), w: Math.abs(ax - bx), h: Math.abs(ay - by) };
  }
  const f = v => +v.toFixed(2);
  const rect = (b, cls, round = 0.4, extra = "") =>
    `<rect class="${cls}" x="${f(b.x)}" y="${f(b.y)}" width="${f(b.w)}" height="${f(b.h)}" rx="${round}" ${extra}/>`;
  const text = (r, x, y, size, cls, s) => {
    const [tx, ty] = turn(r, x, y);
    return `<text class="${cls}" x="${f(tx)}" y="${f(ty + size * 0.35)}" font-size="${size}">${s}</text>`;
  };
  const direction = (r, dx, dy) => {
    const [x, y] = turnDir(r, dx, dy);
    return Math.abs(x) > Math.abs(y) ? (x > 0 ? "right" : "left") : (y > 0 ? "down" : "up");
  };

  // Cubic curves through turned points: a start, then three points for each.
  function curve(r, pts) {
    const p = pts.map(([x, y]) => turn(r, x, y).map(f).join(" "));
    let d = "M" + p[0];
    for (let i = 1; i < p.length; i += 3) d += ` C${p[i]} ${p[i + 1]} ${p[i + 2]}`;
    return d;
  }
  const outward = h => (h === "JP1" ? -1 : 1);
  // y at a distance d outside the board, along the edge with this header
  const off = (h, d) => (h === "JP1" ? -d : H + d);

  // A socket pushed onto a pin, drawn lying outwards so that it hides no
  // other pin. It repeats the number of the pin it covers.
  const TIP = 5;
  function socket(r, p, detail, moving) {
    const y = p.y - outward(p.header) * 1.2, tip = off(p.header, TIP);
    const slot = p.y + outward(p.header) * 2.6;
    return `<g class="socket${moving ? " moving" : ""}">` + rect(box(r, p.x - 1.2, Math.min(y, tip), 2.4, Math.abs(y - tip)), "body", 0.35) +
      rect(box(r, p.x - 0.45, Math.min(slot, slot + outward(p.header) * 1.5), 0.9, 1.5), "slot", 0.1) +
      text(r, p.x, p.y, detail ? 1.15 : 1.25, "num", p.n) + "</g>";
  }
  // The jumper has slack, so it loops. To reach the other header it crosses
  // the board where there are no pins, beside the headers.
  function jumperPath(r, p) {
    const a = SOURCE.x, b = p.x, t = -TIP;
    // Mirror the wire vertically when the fixed socket is on JP2.
    const route = pts => curve(r, SOURCE.header === "JP1" ? pts : pts.map(([x, y]) => [x, H - y]));
    if (p.header === SOURCE.header) return route([[a, t], [a, t - 3.5], [b + 4.5, t - 2.2], [b + 3.5, t - 6.5],
      [b + 2.8, t - 10], [a - 3, t - 10.5], [a - 3.5, t - 6.5], [a - 4, t - 2.8], [b, t - 4.5], [b, t]]);
    const e = H + TIP;
    return route([[a, t], [a, t - 6], [20.4, t - 6.5], [20.4, 1], [20.4, 16], [25, 24], [23.4, 36],
      [22, 47], [20.4, 52], [20.4, 66], [20.4, e + 7], [b, e + 6.5], [b, e]]);
  }
  const jumper = (r, p, detail, moving) => {
    const d = jumperPath(r, p);
    return `<g class="jumper"><path class="casing" d="${d}"/><path d="${d}"/>` +
      socket(r, SOURCE, detail) + socket(r, p, detail, moving) + "</g>";
  };

  // Marks for the move, in a colour of their own.
  const frame = (r, p) => rect(box(r, p.x - 1.5, p.y - 1.5, 3, 3), "target", 0.6);
  const arrow = d => `<defs><marker id="head" viewBox="0 0 4 4" refX="2.6" refY="2" markerWidth="4" markerHeight="4" ` +
    `orient="auto"><path d="M0 0L4 2L0 4z"/></marker></defs><path class="move" d="${d}" marker-end="url(#head)"/>`;
  function along(r, a, b) {               // from the side of one socket to a pin of the same header
    const h = b.header, s = Math.sign(b.x - a.x), x = a.x + s * 1.35;
    return curve(r, [[x, off(h, 3)], [x + s * 0.6, off(h, 5.2)], [b.x, off(h, 5.2)], [b.x, off(h, 0.4)]]);
  }

  function drawPin(r, p, o, detail) {
    const chosen = o.chosen && p.kind === "input" ? (o.chosen.has(p.channel) ? " chosen" : " unchosen") : "";
    const busy = o.busy && p.kind === "input" && o.busy.has(p.channel) ? " busy" : "";
    let s = `<g class="pin p-${p.kind}${chosen}${busy}" data-pin="${p.header}-${p.n}">` +
      `<title>${p.header} pin ${p.n}: ${p.long}</title>` +
      rect(box(r, p.x - 1.14, p.y - 1.14, 2.28, 2.28), "cell", 0.35);
    s += detail ? text(r, p.x, p.y, 1.05, "num", "").replace("></text>", ` dy="-.28">${p.n}</text>`) +
                  text(r, p.x, p.y, 0.62, "fn", "").replace("></text>", ` dy=".68">${p.short}</text>`)
                : text(r, p.x, p.y, 1.25, "num", p.n);
    return s + "</g>";
  }

  function base(r, o, detail) {
    let s = rect(box(r, 0, 0, W, H), "pcb", 2.5);
    for (const [x, y, w, h, label, cls] of L.parts) {
      s += rect(box(r, x, y, w, h), "part " + cls, 0.6);
      if (label) s += text(r, x + w / 2, y + h / 2, cls === "die" ? 2.4 : 2.6, "label on-" + cls, label);
    }
    s += text(r, 90.5, 57.9, 2.3, "silk halo", "Switches");
    for (const [x, y, rad] of L.holes) {
      const [cx, cy] = turn(r, x, y);
      s += (rad > 2 ? `<circle class="ring" cx="${f(cx)}" cy="${f(cy)}" r="${rad}"/>` : "") +
        `<circle class="hole" cx="${f(cx)}" cy="${f(cy)}" r="1.75"/>`;
    }
    // The small header in line with JP2 is easy to mistake for part of it.
    s += rect(box(r, 5.9, 62.4, 12.9, 5.2), "header", 0.4);
    for (let i = 0; i < 5; i++)
      for (const y of [63.76, 66.3]) s += rect(box(r, 7.27 + PITCH * i - 0.35, y - 0.35, 0.7, 0.7), "stub", 0.1);
    s += text(r, 12.3, 59.6, 2, "silk", "ADC");
    for (const [h, y] of [["JP1", 0.35], ["JP2", 62.4]]) {
      s += rect(box(r, 21.95, y, 50.96, 5.25), "header", 0.4);
      s += text(r, 76.8, y + 2.6, 3.2, "silk name", h);
    }
    for (const p of PINS) s += drawPin(r, p, o, detail);
    return s;
  }

  // Whole board. o.at: the input the jumper is on. o.to: the next one.
  // o.chosen and o.busy: sets of channels.
  function full(r, o) {
    const b = box(r, -3.5, SOURCE.header === "JP1" ? -17 : -11, W + 7, H + 28);
    let s = base(r, o, false);
    const now = o.at || o.to;
    if (now) s += jumper(r, now, false, o.at && o.to);
    if (o.to && o.at) {
      const [a, t] = [o.at, o.to], inner = p => p.y - outward(p.header) * 6.5;
      s += arrow(a.header === t.header ? along(r, a, t)
        : curve(r, [[a.x, inner(a)], [a.x, 34], [t.x, 34], [t.x, inner(t)]]));
    }
    if (o.to) s += frame(r, o.to) + (o.at ? "" : frame(r, SOURCE));
    return `<svg viewBox="${b.x} ${b.y} ${b.w} ${b.h}" role="img" aria-label="The board from above">${s}</svg>`;
  }

  // Part of one header, enlarged, with the move drawn on it.
  function closeup(r, o) {
    const to = o.to || o.at, h = to.header, out = outward(h);
    const same = o.to && o.at && o.at.header === h, first = o.to && !o.at;
    const cols = [to.col, same ? o.at.col : first ? (h === SOURCE.header ? SOURCE.col : to.col) : to.col];
    const span = Math.max(8, Math.abs(cols[0] - cols[1]) + 5);
    const mid = pin(h, 1).x - out * PITCH * (cols[0] + cols[1]) / 2, half = span * PITCH / 2;
    // room on the board side for the labels, which are upright
    const inner = r % 2 ? 11.5 : 8;
    const b = box(r, mid - half, h === "JP1" ? -9.5 : H - inner, 2 * half, inner + 9.5);

    let s = base(r, o, true) + jumper(r, o.at || o.to, true, o.at && o.to);
    if (o.to) s += frame(r, to) + (first ? frame(r, SOURCE) : "");
    if (o.to && o.at) {
      const start = [to.x, off(h, 7)], end = [to.x, off(h, 0.4)];
      s += arrow(same ? along(r, o.at, to) : curve(r, [start, start, end, end]));
      const lift = off(h, 5), a = o.at;
      const path = same ? curve(r, [[a.x, a.y], [a.x, lift], [to.x, lift], [to.x, to.y]])
                        : curve(r, [start, start, [to.x, to.y], [to.x, to.y]]);
      if (!matchMedia("(prefers-reduced-motion: reduce)").matches) {
        const g = box(r, -1.2, h === "JP1" ? -TIP - 1.7 : -1.2, 2.4, TIP + 2.9);
        // box() turns about the board, so move the shape back to the origin
        const [ox, oy] = turn(r, 0, 0);
        s += `<g class="traveller">` + rect({ x: g.x - ox, y: g.y - oy, w: g.w, h: g.h }, "", 0.35) +
          `<animateMotion dur="2.6s" repeatCount="indefinite" calcMode="spline" keyTimes="0;.15;.65;1" ` +
          `keyPoints="0;0;1;1" keySplines="0 0 1 1;.4 0 .2 1;0 0 1 1" path="${path}"/></g>`;
      }
    }

    // Which way pin 1 lies, by something visible on the board.
    const arrows = { left: "◀", right: "▶", up: "▲", down: "▼" };
    [["pin 1", out], ["pin 40", -out]].forEach(([name, dx], i) => {
      const dir = direction(r, dx, 0), a = arrows[dir], mark = L.landmarks[h][i];
      const [ox, oy] = turn(r, 0, off(h, r % 2 ? -8.5 : -6.8));
      const put = (x, y, anchor, t) => `<text class="hint" x="${f(x)}" y="${f(y)}" font-size=".95" style="text-anchor:${anchor}">${t}</text>`;
      if (dir === "left") s += put(b.x + 0.4, oy + 0.3, "start", `${a} ${name}, ${mark}`);
      else if (dir === "right") s += put(b.x + b.w - 0.4, oy + 0.3, "end", `${name}, ${mark} ${a}`);
      else {
        const y = dir === "up" ? b.y + 1.3 : b.y + b.h - 1.7;
        s += put(ox, y, "middle", `${a} ${name}`) + put(ox, y + 1.2, "middle", mark);
      }
    });
    return `<svg viewBox="${f(b.x)} ${f(b.y)} ${f(b.w)} ${f(b.h)}" role="img" ` +
      `aria-label="Close-up of ${h} around pin ${to.n}">${s}</svg>`;
  }

  return { full, closeup, input, pin };
}
