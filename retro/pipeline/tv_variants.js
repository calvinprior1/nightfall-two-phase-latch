/* ================= more television sets (original designs) =================
   Every set shows the stream at the same 0.675 x 0.38 m picture, so the headset scales them all the
   same way. The 4:3 tubes letterbox the 16:9 picture inside a taller dark tube face.
   Each builder returns {group, anchor (picture centre, local), W, H, D}. */
const VARIANT_TX = {};
// light walnut veneer, straight grain with gentle cathedral figure
{
  const W = 1024, H = 256, n = valueNoise(41);
  VARIANT_TX.walnut = toTex(pixelsFrom(W, H, (x, y) => {
    const warp = fbm(n, x / W * 2, y / H * 2, 3, 2, 2) * 7;
    const yy = y / H * 64 + warp + 1.2 * Math.sin(x / W * Math.PI * 2) * Math.exp(-Math.pow((y / H - 0.5) * 3, 2));
    const ring = Math.pow(0.5 + 0.5 * Math.sin(yy * Math.PI * 2), 4);
    const fine = fbm(n, x / W * 90, y / H * 3, 2, 90, 3);
    const k = 1 - ring * 0.28 - (fine - 0.5) * 0.18;
    return [118 * k, 78 * k, 46 * k];
  }), true, 1, 1);
}
// brown speaker cloth with a woven texture
{
  const S = 256, n = valueNoise(43), h = new Float32Array(S * S);
  const c = pixelsFrom(S, S, (x, y) => {
    const a = Math.sin(x / S * Math.PI * 2 * 48), b = Math.sin(y / S * Math.PI * 2 * 48);
    const w = (((x / 2.67) | 0) + ((y / 2.67) | 0)) % 2 ? a : b; h[y * S + x] = 0.5 + 0.4 * w;
    const k = 0.85 + w * 0.08 + (fbm(n, x / S * 8, y / S * 8, 2, 8, 8) - 0.5) * 0.12;
    return [64 * k, 46 * k, 33 * k];
  });
  VARIANT_TX.cloth = toTex(c, true, 2, 2); VARIANT_TX.clothN = toTex(normalCanvas(h, S, S, 1.0), false, 2, 2);
}
// brushed silver plastic
{
  const W = 512, H = 64, n = valueNoise(47), h = new Float32Array(W * H);
  for (let y = 0; y < H; y++) for (let x = 0; x < W; x++) h[y * W + x] = fbm(n, x / W * 2, y / H * 64, 2, 2, 64);
  VARIANT_TX.brushN = toTex(normalCanvas(h, W, H, 0.6), false, 2, 4);
}

function tubeFace(parent, PW, TH, py, z) {
  // dark glass face of the tube; the stream's picture layer sits just in front of it
  const tube = mesh(new T.PlaneGeometry(PW + 0.03, TH + 0.03), phys({color: 0x07080a, roughness: 0.12, clearcoat: 1, clearcoatRoughness: 0.08}), 0, py, -0.0102, parent, false);
  tube.name = 'tv_tube';
  return tube;
}

/* Silver, early 2000s: a 32-inch widescreen tube in a two-tone silver and graphite cabinet,
   speakers below the picture behind a perforated strip, a chunky curved base. */
function buildTVSilver() {
  const tv = new T.Group(), body = new T.Group(); tv.name = 'tv_set'; tv.add(body);
  const PW = 0.675, PH = 0.380, SIDE = 0.05, TOP = 0.05, BOT = 0.15;
  const W = PW + 2 * SIDE, H = PH + TOP + BOT, D = 0.52, BASE = 0.05;
  const py = -H / 2 + BOT + PH / 2;
  body.position.y = H / 2 + BASE;
  const silver = phys({color: 0xa8adb4, roughness: 0.3, metalness: 0.7, clearcoat: 0.4, clearcoatRoughness: 0.25, normalMap: VARIANT_TX.brushN, normalScale: V2(0.15)});
  const graphite = phys({color: 0x2c2f34, roughness: 0.4, metalness: 0.2, clearcoat: 0.3});
  const front = rrShape(W, H, 0.05); front.holes.push(rrShape(PW + 0.016, PH + 0.016, 0.02, 0, py, true));
  mesh(new T.ExtrudeGeometry(front, {depth: 0.05, bevelEnabled: true, bevelThickness: 0.012, bevelSize: 0.012, bevelSegments: 5, curveSegments: 12}), silver, 0, 0, -0.062, body);
  // graphite inner frame round the tube
  const ring = rrShape(PW + 0.05, PH + 0.05, 0.026, 0, py); ring.holes.push(rrShape(PW + 0.016, PH + 0.016, 0.02, 0, py, true));
  mesh(new T.ExtrudeGeometry(ring, {depth: 0.006, bevelEnabled: true, bevelThickness: 0.002, bevelSize: 0.002, bevelSegments: 2, curveSegments: 12}), graphite, 0, 0, 0.0, body, false);
  tubeFace(body, PW, PH, py, -0.0102);
  // speaker strip below the picture
  const yb = -H / 2 + BOT * 0.52;
  rbox(W - 0.16, 0.06, 0.006, 0.012, std(0xffffff, 0.55, 0.2, {map: TX.grille, normalMap: TX.grilleN, normalScale: V2(0.7)}), 0, yb + 0.012, 0.004, body, false);
  // centre badge (blank), standby and buttons on a graphite chin
  rbox(0.11, 0.016, 0.004, 0.006, graphite, 0, yb + 0.012, 0.0085, body, false);
  const led = mesh(new T.CircleGeometry(0.003, 20), new T.MeshStandardMaterial({color: 0x3a0a04, emissive: 0xff4a1c, emissiveIntensity: 1.6}), -W / 2 + 0.07, yb - 0.04, 0.0122, body, false); led.name = 'tv_led';
  for (let i = 0; i < 5; i++) rbox(0.018, 0.007, 0.004, 0.0025, graphite, W / 2 - 0.19 + i * 0.026, yb - 0.04, 0.012, body, false);
  // rear shell
  mesh(loft([
    {w: W - 0.01, h: H - 0.01, r: 0.05, z: -0.06, y: 0},
    {w: W - 0.05, h: H - 0.04, r: 0.06, z: -0.14, y: -0.01},
    {w: W - 0.2, h: H - 0.12, r: 0.08, z: -0.29, y: -0.05},
    {w: W - 0.36, h: H - 0.2, r: 0.09, z: -0.43, y: -0.085},
    {w: W - 0.42, h: H - 0.23, r: 0.08, z: -D, y: -0.1}
  ]), graphite, 0, 0, 0, body);
  // curved base
  const foot = new T.Shape(); foot.moveTo(-0.24, 0); foot.quadraticCurveTo(0, 0.06, 0.24, 0); foot.lineTo(0.2, 0.34); foot.quadraticCurveTo(0, 0.37, -0.2, 0.34); foot.lineTo(-0.24, 0);
  const fm = mesh(new T.ExtrudeGeometry(foot, {depth: BASE - 0.01, bevelEnabled: true, bevelThickness: 0.005, bevelSize: 0.005, bevelSegments: 3}), silver, 0, -H / 2 - BASE + 0.005, 0.02, body);
  fm.rotation.x = -Math.PI / 2; fm.position.z = -0.03;
  return {group: tv, anchor: new T.Vector3(0, H / 2 + BASE + py, -0.008), W, H: H + BASE, D, led};
}

/* Wood, 1980s floor console: a 4:3 tube in a walnut cabinet on four splayed legs, a cloth
   speaker panel to the right, a channel dial and two knobs above it, chrome trim. */
function buildTVWood() {
  const tv = new T.Group(), body = new T.Group(); tv.name = 'tv_set'; tv.add(body);
  const PW = 0.675, PH = 0.38, TH = PW * 3 / 4, SPK = 0.26, MARG = 0.06;
  const W = PW + SPK + 3 * MARG, H = TH + 2 * MARG + 0.05, D = 0.55, LEG = 0.2;
  const px = -W / 2 + MARG + PW / 2, ty = H / 2 - MARG - TH / 2 - 0.01;
  body.position.y = H / 2 + LEG;
  const wood = std(0xffffff, 0.48, 0, {map: VARIANT_TX.walnut});
  const darkWood = std(0x6f6f6f, 0.5, 0, {map: VARIANT_TX.walnut});
  const chrome = std(0xd8dce0, 0.18, 1.0);
  const front = rrShape(W, H, 0.012); front.holes.push(rrShape(PW + 0.02, TH + 0.02, 0.05, px, ty, true));
  mesh(new T.ExtrudeGeometry(front, {depth: 0.03, bevelEnabled: true, bevelThickness: 0.006, bevelSize: 0.006, bevelSegments: 3, curveSegments: 12}), wood, 0, 0, -0.036, body);
  // chrome ring round the tube, slightly rounded tube corners (period shape)
  const ring = rrShape(PW + 0.04, TH + 0.04, 0.06, px, ty); ring.holes.push(rrShape(PW + 0.02, TH + 0.02, 0.05, px, ty, true));
  mesh(new T.ExtrudeGeometry(ring, {depth: 0.004, bevelEnabled: true, bevelThickness: 0.0015, bevelSize: 0.0015, bevelSegments: 2, curveSegments: 12}), chrome, 0, 0, 0, body, false);
  const tube = tubeFace(body, PW, TH, ty, -0.0102); tube.position.x = px;
  // the 16:9 stream sits in the middle of the 4:3 tube (letterboxed)
  // speaker panel and controls
  const sx = W / 2 - MARG - SPK / 2;
  const cloth = mesh(new T.PlaneGeometry(SPK, TH * 0.62), std(0xffffff, 0.95, 0, {map: VARIANT_TX.cloth, normalMap: VARIANT_TX.clothN, normalScale: V2(0.6)}), sx, ty - TH * 0.19, 0.001, body, false);
  for (let i = 0; i < 6; i++) box(SPK, 0.006, 0.008, darkWood, sx, ty - TH * 0.19 - TH * 0.31 + (i + 0.5) * TH * 0.62 / 6, 0.004, body, false);
  const panelY = ty + TH * 0.31;
  mesh(new T.PlaneGeometry(SPK, TH * 0.34), std(0x24211e, 0.5, 0.3), sx, panelY, 0.001, body, false);
  const dial = cyl(0.042, 0.046, 0.03, std(0x1b1a19, 0.4), sx - 0.05, panelY, 0.015, body, 40); dial.rotation.x = Math.PI / 2;
  const dialCap = cyl(0.03, 0.03, 0.004, chrome, sx - 0.05, panelY, 0.032, body, 40); dialCap.rotation.x = Math.PI / 2;
  const marks = toTex(textCanvas(256, 256, (g, w, h) => {
    g.fillStyle = '#24211e'; g.fillRect(0, 0, w, h); g.fillStyle = '#d9cfb8'; g.font = '700 20px Arial'; g.textAlign = 'center'; g.textBaseline = 'middle';
    for (let i = 0; i < 12; i++) { const a = -Math.PI / 2 + i / 12 * Math.PI * 2; g.fillText(String(i + 2), w / 2 + Math.cos(a) * 108, h / 2 + Math.sin(a) * 108); }
  }), true);
  mesh(new T.CircleGeometry(0.06, 48), std(0xffffff, 0.6, 0, {map: marks}), sx - 0.05, panelY, 0.0015, body, false);
  for (const [dx, dy] of [[0.07, 0.03], [0.07, -0.03]]) { const k = cyl(0.016, 0.018, 0.024, std(0x1b1a19, 0.4), sx + dx, panelY + dy, 0.012, body, 28); k.rotation.x = Math.PI / 2; }
  const led = mesh(new T.CircleGeometry(0.0035, 20), new T.MeshStandardMaterial({color: 0x3a0a04, emissive: 0xff3a10, emissiveIntensity: 1.6}), sx + 0.11, panelY + 0.06, 0.0017, body, false); led.name = 'tv_led';
  // cabinet box behind the front, then the tube bulge out the back
  box(W, H, 0.3, wood, 0, 0, -0.036 - 0.15, body);
  mesh(loft([
    {w: W - 0.2, h: H - 0.08, r: 0.06, z: -0.336, y: 0},
    {w: W - 0.4, h: H - 0.18, r: 0.08, z: -0.46, y: -0.02},
    {w: W - 0.55, h: H - 0.26, r: 0.07, z: -D, y: -0.03}
  ]), std(0x2a2724, 0.7), 0, 0, 0, body);
  // chrome strip along the bottom and splayed legs with brass ferrules
  box(W + 0.004, 0.012, 0.012, chrome, 0, -H / 2 + 0.006, 0.0, body, false);
  for (const [lx, lz] of [[-1, 1], [1, 1], [-1, -1], [1, -1]]) {
    const leg = cyl(0.016, 0.01, LEG + 0.02, darkWood, lx * (W / 2 - 0.07), -H / 2 - LEG / 2, -0.04 + lz * 0.1 - 0.12, body, 16);
    leg.rotation.z = lx * 0.12; leg.rotation.x = -lz * 0.12;
    const fer = cyl(0.0105, 0.0105, 0.03, std(0xc9a45a, 0.25, 1.0), lx * (W / 2 - 0.07 + 0.012), -H / 2 - LEG + 0.012, -0.04 + lz * 0.112 - 0.12, body, 16);
    fer.rotation.z = lx * 0.12; fer.rotation.x = -lz * 0.12;
  }
  return {group: tv, anchor: new T.Vector3(px, H / 2 + LEG + ty, -0.008), W, H: H + LEG, D, led};
}

/* 14-inch portable: a 4:3 tube in a cream-white box with a carry handle on top, a pull-out
   antenna, a small speaker grille to the side and a row of soft buttons. The picture is still
   built at full stream size so it scales the same; the headset makes it small. */
function buildPortable() {
  const tv = new T.Group(), body = new T.Group(); tv.name = 'tv_set'; tv.add(body);
  const PW = 0.675, TH = PW * 3 / 4, SIDE = 0.07, SPK = 0.13, TOP = 0.07, BOT = 0.09;
  const W = PW + 2 * SIDE + SPK, H = TH + TOP + BOT, D = 0.62;
  const px = -W / 2 + SIDE + PW / 2, ty = -H / 2 + BOT + TH / 2;
  body.position.y = H / 2 + 0.012;
  const cream = phys({color: 0xd9d4c6, roughness: 0.45, clearcoat: 0.25, clearcoatRoughness: 0.4, normalMap: TX.plasticN, normalScale: V2(0.1)});
  const grey = std(0x55585c, 0.5);
  const front = rrShape(W, H, 0.06); front.holes.push(rrShape(PW + 0.02, TH + 0.02, 0.07, px, ty, true));
  mesh(new T.ExtrudeGeometry(front, {depth: 0.06, bevelEnabled: true, bevelThickness: 0.014, bevelSize: 0.014, bevelSegments: 5, curveSegments: 12}), cream, 0, 0, -0.074, body);
  const tube = tubeFace(body, PW, TH, ty, -0.0102); tube.position.x = px;
  const sx = W / 2 - SIDE * 0.6 - SPK / 2;
  rbox(SPK, TH * 0.55, 0.006, 0.02, std(0xffffff, 0.55, 0.1, {map: TX.grille, normalMap: TX.grilleN, normalScale: V2(0.7)}), sx, ty + TH * 0.18, 0.004, body, false);
  for (let i = 0; i < 4; i++) rbox(0.05, 0.02, 0.01, 0.006, grey, sx, ty - TH * 0.18 - i * 0.034, 0.006, body, false);
  const led = mesh(new T.CircleGeometry(0.004, 20), new T.MeshStandardMaterial({color: 0x0b3d12, emissive: 0x29ff5a, emissiveIntensity: 1.6}), sx, ty - TH * 0.18 - 0.15, 0.0142, body, false); led.name = 'tv_led';
  mesh(loft([
    {w: W - 0.01, h: H - 0.01, r: 0.06, z: -0.07, y: 0},
    {w: W - 0.06, h: H - 0.05, r: 0.07, z: -0.2, y: -0.01},
    {w: W - 0.24, h: H - 0.16, r: 0.09, z: -0.42, y: -0.04},
    {w: W - 0.36, h: H - 0.25, r: 0.08, z: -D, y: -0.06}
  ]), cream, 0, 0, 0, body);
  // carry handle recessed in the top, and a telescopic antenna
  const handle = new T.CatmullRomCurve3([new T.Vector3(-0.16, H / 2 - 0.01, -0.16), new T.Vector3(-0.13, H / 2 + 0.035, -0.16), new T.Vector3(0.13, H / 2 + 0.035, -0.16), new T.Vector3(0.16, H / 2 - 0.01, -0.16)]);
  mesh(new T.TubeGeometry(handle, 40, 0.011, 12, false), grey, 0, 0, 0, body);
  const ant = cyl(0.003, 0.0045, 0.42, std(0xd8dce0, 0.2, 1.0), W / 2 - 0.12, H / 2 + 0.18, -0.3, body, 10);
  ant.rotation.z = -0.5;
  cyl(0.012, 0.012, 0.02, grey, W / 2 - 0.1, H / 2 - 0.005, -0.3, body, 16);
  return {group: tv, anchor: new T.Vector3(px, H / 2 + 0.012 + ty, -0.008), W, H, D, led};
}

window.exportVariants = async () => {
  const out = {}, meta = {};
  studio.visible = false; room.visible = false; tv.visible = false;
  for (const [name, build] of [['silver', buildTVSilver], ['wood', buildTVWood], ['portable', buildPortable]]) {
    const v = build(); scene.add(v.group); v.group.updateMatrixWorld(true);
    hideForExport(v.group);
    out[name] = await glb([v.group]);
    meta[name] = {anchor: [v.anchor.x, v.anchor.y, v.anchor.z], picture_size: [0.675, 0.38], width: v.W, height: v.H, depth: v.D};
    scene.remove(v.group);
  }
  tv.visible = true;
  out.meta = JSON.stringify(meta, null, 1);
  return out;
};
window.previewVariant = (name) => {
  const b = {silver: buildTVSilver, wood: buildTVWood, portable: buildPortable}[name]();
  room.visible = false; tv.visible = false; studio.visible = true; scene.add(b.group);
  return b;
};
window.shotVariant = (name, yaw = 0.5) => {
  const b = window.previewVariant(name);
  const c = b.anchor.clone(); const r = Math.max(b.W, b.H) * 1.5;
  camera.position.set(c.x + Math.sin(yaw) * r, c.y + 0.15, c.z + Math.cos(yaw) * r); camera.lookAt(c.x, b.H * 0.45, 0);
  camera.aspect = 1; camera.updateProjectionMatrix(); renderer.setSize(900, 900, false);
  renderer.render(scene, camera); const url = renderer.domElement.toDataURL('image/jpeg', 0.9);
  scene.remove(b.group); return url;
};
window.padMatrix = () => { scene.updateMatrixWorld(true); return {pad: R.pad.matrixWorld.toArray(), seat: v3(seat.position)}; };
