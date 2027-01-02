"use strict";
// Draws a board as SVG from the data that Board.export() gives in board.py:
//
// width, height, pitch   in millimetres, like everything else
// view         x, y, width and height of what to show, with room for the jumper
// art          what to draw under the connectors, in order. Each is one of
//                part X Y WIDTH HEIGHT LABEL KIND    text X Y SIZE CLASS TEXT
//                hole X Y RADIUS                     rect X Y WIDTH HEIGHT CLASS ROUND
// connectors   name and kind, which can only be "header": a pin header seen from above
//                out     unit vector along which a socket on a pin is drawn lying
//                rim     where its free end may start, such as the board's edge: the x or y
//                        that is the same all along the connector
//                box     x, y, width, height      label   where the name goes
//                ends    for each end, its name, a landmark near it, and whether it lies
//                        towards smaller (-1) or larger (1) x or y
// pins         header, n, x, y, kind, short, long, channel
// source       header and number of the pin with the signal
// routes       for each other connector, points for the jumper to pass between the two:
//                the control points of cubic curves, a multiple of three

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

  // Each connector has coordinates of its own: u along it, in the direction of
  // the board's x or y, and v outwards from its rim.
  const conn = name => L.connectors.find(c => c.name === name);
  const at = (c, u, v) => (c.out[0] ? [c.rim + c.out[0] * v, u] : [u, c.rim + c.out[1] * v]);
  const U = p => (conn(p.header).out[0] ? p.y : p.x);
  const V = p => { const [x, y] = conn(p.header).out; return x ? (p.x - conn(p.header).rim) * x : (p.y - conn(p.header).rim) * y; };
  function area(r, c, u1, v1, u2, v2) {
    const [ax, ay] = at(c, u1, v1), [bx, by] = at(c, u2, v2);
    return box(r, Math.min(ax, bx), Math.min(ay, by), Math.abs(ax - bx), Math.abs(ay - by));
  }
  // Whether the connector runs up and down the drawing.
  const upright = (r, c) => (r + (c.out[0] ? 1 : 0)) % 2 === 1;

  // A socket pushed onto a pin, drawn lying outwards so that it hides no
  // other pin. It repeats the number of the pin it covers.
  const TIP = 5;
  function socket(r, p, detail, moving) {
    const c = conn(p.header), u = U(p), v = V(p);
    return `<g class="socket${moving ? " moving" : ""}">` + rect(area(r, c, u - 1.2, v - 1.2, u + 1.2, TIP), "body", 0.35) +
      rect(area(r, c, u - 0.45, v + 2.6, u + 0.45, v + 4.1), "slot", 0.1) +
      text(r, p.x, p.y, detail ? 1.15 : 1.25, "num", p.n) + "</g>";
  }
  // The jumper has slack, so it loops.
  function jumperPath(r, p) {
    const from = conn(SOURCE.header), to = conn(p.header), a = U(SOURCE), b = U(p);
    if (from === to) {
      const s = b < a ? -1 : 1;
      return curve(r, [[a, 0], [a, 3.5], [b + 4.5 * s, 2.2], [b + 3.5 * s, 6.5], [b + 2.8 * s, 10], [a - 3 * s, 10.5],
        [a - 3.5 * s, 6.5], [a - 4 * s, 2.8], [b, 4.5], [b, 0]].map(([u, v]) => at(from, u, TIP + v)));
    }
    return curve(r, [at(from, a, TIP), at(from, a, TIP + 6), ...(L.routes[to.name] ?? []),
      at(to, b, TIP + 6.5), at(to, b, TIP)]);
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
  function along(r, a, b) {               // from the side of one socket to a pin of the same connector
    const c = conn(b.header), s = Math.sign(U(b) - U(a)), u = U(a) + s * 1.35;
    return curve(r, [at(c, u, 3), at(c, u + s * 0.6, 5.2), at(c, U(b), 5.2), at(c, U(b), 0.4)]);
  }
  function across(r, a, b) {              // from one connector to another, by way of the middle
    const end = p => at(conn(p.header), U(p), V(p) - 6.5);
    const middle = p => (conn(p.header).out[0] ? [W / 2, p.y] : [p.x, H / 2]);
    return curve(r, [end(a), middle(a), middle(b), end(b)]);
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
    const draw = {
      part: (x, y, w, h, label, cls) => rect(box(r, x, y, w, h), "part " + cls, 0.6) +
        (label ? text(r, x + w / 2, y + h / 2, cls === "die" ? 2.4 : 2.6, "label on-" + cls, label) : ""),
      text: (x, y, size, cls, t) => text(r, x, y, size, cls, t),
      hole: (x, y, rad) => {
        const [cx, cy] = turn(r, x, y);
        return (rad > 2 ? `<circle class="ring" cx="${f(cx)}" cy="${f(cy)}" r="${rad}"/>` : "") +
          `<circle class="hole" cx="${f(cx)}" cy="${f(cy)}" r="1.75"/>`;
      },
      rect: (x, y, w, h, cls, round) => rect(box(r, x, y, w, h), cls, round),
    };
    for (const [what, ...rest] of L.art) s += draw[what](...rest);
    for (const c of L.connectors) {
      s += rect(box(r, ...c.box), c.kind, 0.4);
      s += text(r, ...c.label, 3.2, "silk name", c.name);
    }
    for (const p of PINS) s += drawPin(r, p, o, detail);
    return s;
  }

  // Whole board. o.at: the input the jumper is on. o.to: the next one.
  // o.chosen and o.busy: sets of channels.
  function full(r, o) {
    const b = box(r, ...L.view);
    let s = base(r, o, false);
    const now = o.at || o.to;
    if (now) s += jumper(r, now, false, o.at && o.to);
    if (o.to && o.at) s += arrow((o.at.header === o.to.header ? along : across)(r, o.at, o.to));
    if (o.to) s += frame(r, o.to) + (o.at ? "" : frame(r, SOURCE));
    return `<svg viewBox="${b.x} ${b.y} ${b.w} ${b.h}" role="img" aria-label="The board from above">${s}</svg>`;
  }

  // Part of one connector, enlarged, with the move drawn on it.
  function closeup(r, o) {
    const to = o.to || o.at, c = conn(to.header), u = U(to);
    const same = o.to && o.at && o.at.header === c.name, first = o.to && !o.at;
    const other = same ? U(o.at) : first && c.name === SOURCE.header ? U(SOURCE) : u;
    const span = Math.max(8, Math.abs(u - other) / PITCH + 5), mid = (u + other) / 2, half = span * PITCH / 2;
    // room on the board side for the labels, which are upright
    const b = area(r, c, mid - half, upright(r, c) ? -11.5 : -8, mid + half, 9.5);

    let s = base(r, o, true) + jumper(r, o.at || o.to, true, o.at && o.to);
    if (o.to) s += frame(r, to) + (first ? frame(r, SOURCE) : "");
    if (o.to && o.at) {
      const start = at(c, u, 7), end = at(c, u, 0.4), pin = [to.x, to.y];
      s += arrow(same ? along(r, o.at, to) : curve(r, [start, start, end, end]));
      const path = same ? curve(r, [[o.at.x, o.at.y], at(c, other, 5), at(c, u, 5), pin])
                        : curve(r, [start, start, pin, pin]);
      if (!matchMedia("(prefers-reduced-motion: reduce)").matches) {
        const g = area(r, { ...c, rim: 0 }, -1.2, -1.2, 1.2, TIP + 1.7);
        // area() turns about the board, so move the shape back to the origin
        const [ox, oy] = turn(r, 0, 0);
        s += `<g class="traveller">` + rect({ x: g.x - ox, y: g.y - oy, w: g.w, h: g.h }, "", 0.35) +
          `<animateMotion dur="2.6s" repeatCount="indefinite" calcMode="spline" keyTimes="0;.15;.65;1" ` +
          `keyPoints="0;0;1;1" keySplines="0 0 1 1;.4 0 .2 1;0 0 1 1" path="${path}"/></g>`;
      }
    }

    // Which way each end lies, by something visible on the board.
    const arrows = { left: "◀", right: "▶", up: "▲", down: "▼" };
    c.ends.forEach(([name, mark, way]) => {
      const dir = c.out[0] ? direction(r, 0, way) : direction(r, way, 0), a = arrows[dir];
      const [ox, oy] = turn(r, ...at(c, 0, upright(r, c) ? -8.5 : -6.8));
      const put = (x, y, anchor, t) => `<text class="hint" x="${f(x)}" y="${f(y)}" font-size=".95" style="text-anchor:${anchor}">${t}</text>`;
      if (dir === "left") s += put(b.x + 0.4, oy + 0.3, "start", `${a} ${name}, ${mark}`);
      else if (dir === "right") s += put(b.x + b.w - 0.4, oy + 0.3, "end", `${name}, ${mark} ${a}`);
      else {
        const y = dir === "up" ? b.y + 1.3 : b.y + b.h - 1.7;
        s += put(ox, y, "middle", `${a} ${name}`) + put(ox, y + 1.2, "middle", mark);
      }
    });
    return `<svg viewBox="${f(b.x)} ${f(b.y)} ${f(b.w)} ${f(b.h)}" role="img" ` +
      `aria-label="Close-up of ${c.name} around pin ${to.n}">${s}</svg>`;
  }

  return { full, closeup, input, pin };
}
