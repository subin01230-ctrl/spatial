import * as THREE from 'three';
import { RoundedBoxGeometry } from 'three/addons/geometries/RoundedBoxGeometry.js';

// The studio stays inside the physical screen plane. Only the small front marker crosses it.
export function makeStudio(scene, renderer) {
  const room = new THREE.Group(), grid = new THREE.Group(), demo = new THREE.Group();
  scene.add(room, grid, demo);
  const hemi = new THREE.HemisphereLight(0xe1edff, 0x8196cb, 1.15);
  const sun = new THREE.DirectionalLight(0xfff4e5, 2.25);
  sun.castShadow = true;
  sun.shadow.mapSize.set(1536, 1536);
  sun.shadow.bias = -0.0004;
  const rim = new THREE.DirectionalLight(0x83bcff, 2);
  rim.position.set(0.3, 0.6, -1);
  scene.add(hemi, sun, sun.target, rim);

  function texture(paint, width = 512, height = 512) {
    const canvas = document.createElement('canvas');
    canvas.width = width; canvas.height = height;
    paint(canvas.getContext('2d'), width, height);
    const map = new THREE.CanvasTexture(canvas);
    map.colorSpace = THREE.SRGBColorSpace;
    return map;
  }

  // Softboxes reflected in the sculpture, generated locally so no HDR file is needed.
  const lighting = texture((ctx, w, h) => {
    const gradient = ctx.createLinearGradient(0, 0, 0, h);
    ['#e1ffff', '#7698cb', '#263559', '#0a132b', '#7e90bb'].forEach((c, i) => gradient.addColorStop(i / 4, c));
    ctx.fillStyle = gradient; ctx.fillRect(0, 0, w, h);
    for (const [x, y, width, height, color] of [
      [0.06, 0.16, 0.2, 0.28, '#ffffff'], [0.35, 0.3, 0.05, 0.4, '#90fffe'],
      [0.5, 0.08, 0.37, 0.2, '#ffffff'], [0.88, 0.39, 0.04, 0.35, '#bcc8ff'],
      [0.56, 0.61, 0.22, 0.08, '#8d99ff'],
    ]) { ctx.fillStyle = color; ctx.fillRect(x*w, y*h, width*w, height*h); }
  }, 512, 256);
  lighting.mapping = THREE.EquirectangularReflectionMapping;
  const generator = new THREE.PMREMGenerator(renderer);
  const reflection = generator.fromEquirectangular(lighting).texture;
  generator.dispose(); lighting.dispose();
  const shade = texture((ctx, w, h) => {
    const g = ctx.createRadialGradient(w/2,h/2,0,w/2,h/2,w/2);
    g.addColorStop(0, '#000716ef'); g.addColorStop(0.48, '#030819aa'); g.addColorStop(1, '#00041000');
    ctx.fillStyle = g; ctx.fillRect(0,0,w,h);
  }, 128, 128);
  function wallTexture(colors) {
    return texture((ctx, w, h) => {
      const g = ctx.createRadialGradient(w*.5,h*.48,0,w*.5,h*.48,w*.72);
      colors.forEach((color,i) => g.addColorStop(i/(colors.length-1), color));
      ctx.fillStyle = g; ctx.fillRect(0,0,w,h);
    });
  }
  const back = wallTexture(['#46618d', '#273c5d', '#131e33']);
  const side = wallTexture(['#253858', '#192b46', '#101a2b']);
  const floor = wallTexture(['#496385', '#314766', '#15263c']);

  function wall(w, h, map, x, y, z, rx, ry) {
    const mesh = new THREE.Mesh(new THREE.PlaneGeometry(w, h), new THREE.MeshBasicMaterial({ map }));
    mesh.position.set(x, y, z); mesh.rotation.set(rx, ry, 0);
    room.add(mesh);
    const lines = [];
    const step = Math.min(50, Math.max(10, Math.round(Math.min(w, h) / 50) * 5));
    for (let i = -Math.floor(w / (2 * step)); i <= w / (2 * step); i++)
      lines.push(i*step, -h/2, 0, i*step, h/2, 0);
    for (let i = -Math.floor(h / (2 * step)); i <= h / (2 * step); i++)
      lines.push(-w/2, i*step, 0, w/2, i*step, 0);
    const geo = new THREE.BufferGeometry();
    geo.setAttribute('position', new THREE.Float32BufferAttribute(lines, 3));
    const lattice = new THREE.LineSegments(geo, new THREE.LineBasicMaterial({
      color: 0x91b6e3, transparent: true, opacity: map === floor ? .32 : .19, depthWrite: false,
    }));
    lattice.position.copy(mesh.position); lattice.rotation.copy(mesh.rotation); lattice.translateZ(.06);
    grid.add(lattice);
    if (map === floor) {
      const shadows = new THREE.Mesh(new THREE.PlaneGeometry(w,h), new THREE.ShadowMaterial({ opacity: .34, depthWrite: false }));
      shadows.receiveShadow = true;
      shadows.rotation.copy(mesh.rotation); shadows.position.copy(mesh.position); shadows.translateZ(.1);
      room.add(shadows);
    }
  }
  const mat = (color, metalness = .35, roughness = .28) => new THREE.MeshStandardMaterial({
    color, metalness, roughness, envMap: reflection, envMapIntensity: 1.4,
  });
  function add(geometry, material, x, y, z, cast = true) {
    const mesh = new THREE.Mesh(geometry, material);
    mesh.position.set(x, y, z); mesh.castShadow = cast; mesh.receiveShadow = cast;
    demo.add(mesh);
    return mesh;
  }
  let spinner;
  function build({ W, H }, D) {
    for (const group of [room, demo, grid]) {
      for (const obj of group.children) { obj.geometry.dispose(); obj.material.dispose(); }
      group.clear();
    }
    const ground = -H/2, r = Math.min(H, W * .87, 490);
    wall(W, D, floor, 0, ground, -D/2, -Math.PI/2, 0);
    wall(W, D, side, 0, H/2, -D/2, Math.PI/2, 0);
    wall(D, H, side, -W/2, 0, -D/2, 0, Math.PI/2);
    wall(D, H, side, W/2, 0, -D/2, 0, -Math.PI/2);
    wall(W, H, back, 0, 0, -D, 0, 0);
    const edges = new THREE.LineSegments(new THREE.EdgesGeometry(new THREE.BoxGeometry(W,H,D)),
      new THREE.LineBasicMaterial({ color: 0x85b2db, transparent: true, opacity: .61 }));
    edges.position.z = -D/2;
    grid.add(edges);

    const blob = (x, z, size, y = ground + .18) => {
      const m = add(new THREE.PlaneGeometry(size,size), new THREE.MeshBasicMaterial({
        map: shade, transparent: true, depthWrite: false,
      }), x, y, z, false);
      m.rotation.x = -Math.PI/2;
    };
    const z = -160;
    blob(0, z, .94*r);
    const disc = (radius, y, height, material) =>
      add(new THREE.CylinderGeometry(radius*r, radius*r, height*r, 112), material, 0, ground + y*r, z);
    disc(.314, .025, .05, mat(0x122037, .6));
    disc(.305, .057, .014, new THREE.MeshBasicMaterial({ color: 0x6fffea }));
    disc(.314, .081, .034, mat(0x475c78, .72));
    disc(.29, .102, .008, mat(0x1c2a43, .6));
    blob(0, z, .55*r, ground+.107*r);
    const ring = add(new THREE.TorusGeometry(.258*r, .0016*r, 8, 112), new THREE.MeshBasicMaterial({ color: 0x7fd7e8 }),
      0, ground+.107*r, z, false);
    ring.rotation.x = Math.PI/2;

    // A continuous trefoil with a colour gradient along its tube.
    const path = [];
    for (let i=0; i<180; i++) {
      const t = 2*Math.PI*i/180;
      path.push(new THREE.Vector3((Math.sin(t)+2*Math.sin(2*t))*.096*r,
        (2*Math.cos(2*t)-Math.cos(t))*.096*r, Math.sin(3*t)*.107*r));
    }
    const tube = new THREE.TubeGeometry(new THREE.CatmullRomCurve3(path, true), 240, .060*r, 32, true);
    const colors = [], pos = tube.attributes.position;
    const palette = [0x6872f7, 0x399dee, 0x32e4d0, 0xb4fff1].map(c => new THREE.Color(c));
    for (let i=0; i<pos.count; i++) {
      const q = THREE.MathUtils.clamp(1.45 + 3.9*(pos.getY(i)-pos.getX(i)*.63)/r, 0, 2.999);
      const k = Math.floor(q);
      colors.push(...palette[k].clone().lerp(palette[k+1], q-k).toArray());
    }
    tube.setAttribute('color', new THREE.Float32BufferAttribute(colors,3));
    const enamel = mat(0xffffff, .51, .19);
    enamel.vertexColors = true;
    spinner = add(tube, enamel, 0, .005*r, z);
    spinner.rotation.z = -.28;
    const sx = -.32*W, bx = .315*W;
    add(new THREE.SphereGeometry(.105*r,56,32), mat(0xff8852, .29), sx, ground+.105*r, -265);
    blob(sx, -265, .37*r);
    const box = add(new RoundedBoxGeometry(.17*r,.17*r,.17*r,4,.02*r), mat(0xb399ff,.43), bx, ground+.214*r, -223);
    box.rotation.set(.4, -.61, -.25);
    blob(bx, -223, .38*r);
    add(new THREE.SphereGeometry(.031*r,32,24), mat(0xf6c977,.45), -.22*r, .181*r, 38);
    sun.position.set(-W*.4, H*1.4, 280); sun.target.position.set(0, ground, -175);
    sun.shadow.normalBias = r*.002;
    Object.assign(sun.shadow.camera, { left: -W*.9, right: W*.9, top: H+200, bottom: -H-200, near: 10, far: 3000 });
    sun.shadow.camera.updateProjectionMatrix();
  }
  return { build, demo, grid, animate(t) { spinner.rotation.y = .48 * Math.sin(t*.5); } };
}
