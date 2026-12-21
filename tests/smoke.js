const el = id => document.getElementById(id);
const wait = ms => new Promise(resolve => setTimeout(resolve, ms));
async function until(condition, name, seconds = 6) {
  for (let i = 0; i < seconds*10; i++) {
    if (condition()) return;
    await wait(100);
  }
  throw Error(name + ' timed out');
}
const passed = [];
function check(value, name) {
  if (!value) throw Error(name);
  passed.push(name);
}
check(window.isSecureContext && navigator.mediaDevices?.getUserMedia, 'camera API');
check(window.__spatial?.renderFps > 0 && __spatial.input === 'mouse', '3D viewport');
check(el('displayInfo').textContent, 'native screen geometry');
if (hasModel) {
  await until(() => el('stModel').textContent === 'sample.vrm', 'VRM', 10);
  el('btnClear').click();
  check(el('stModel').textContent === '기본 장면', 'open + close VRM');
}
// An embedded binary triangle exercises the GLB file-drop path without external files.
const positions = new Float32Array([-.5, 0, 0, .5, 0, 0, 0, 1, 0]);
let json = JSON.stringify({
  asset: {version: '2.0'}, scene: 0, scenes: [{nodes: [0]}], nodes: [{mesh: 0}],
  meshes: [{primitives: [{attributes: {POSITION: 0}}]}],
  accessors: [{bufferView: 0, componentType: 5126, count: 3, type: 'VEC3', min: [-.5,0,0], max: [.5,1,0]}],
  bufferViews: [{buffer: 0, byteLength: positions.byteLength}], buffers: [{byteLength: positions.byteLength}],
});
json = json.padEnd(Math.ceil(json.length/4)*4, ' ');
const header = new Uint32Array([0x46546c67, 2, 28+json.length+positions.byteLength, json.length, 0x4e4f534a]);
const data = new DataTransfer();
data.items.add(new File([header, json, new Uint32Array([positions.byteLength,0x004e4942]), positions], 'triangle.glb'));
window.dispatchEvent(new DragEvent('drop', { dataTransfer: data }));
await until(() => el('stModel').textContent === 'triangle.glb', 'GLB');
el('btnClear').click();
check(el('stModel').textContent === '기본 장면', 'drop + close GLB');
el('view').dispatchEvent(new MouseEvent('pointermove', { clientX: 190, clientY: 240 }));
await until(() => __spatial.eye.x < 0, 'mouse');
el('btnCal').click();
await until(() => __spatial.eye.x === 0, 'centre');
el('stereoMode').click();
await until(() => __spatial.mode === 'anaglyph' && __spatial.renderFps > 0, 'anaglyph');
el('monoMode').click();
el('btnPanel').click();
check(el('view').clientWidth === innerWidth, 'immersive view');
el('restore').click();
el('statsTab').click();
await until(() => __spatial.sys?.ok, 'stats');
check(!el('stats').hidden && __spatial.sys.cpu.busy >= 0, 'system metrics');
el('settingsTab').click();
el('btnPause').click();
await until(() => __spatial.paused && __spatial.renderFps === 0, 'pause');
await until(() => /\([3-9]개\)/.test(el('mDelta').textContent), 'baseline', 10);
check(!el('resume').hidden, 'paused overlay');
el('resume').click();
await until(() => !__spatial.paused && __spatial.renderFps > 0, 'resume');
check(el('mDelta').textContent.includes('%p'), 'pause baseline');
if (portrait) {
  window.testPortrait();
  await until(() => __spatial.tracking && __spatial.trackFps > 0, 'MediaPipe', 14);
  const delegate = __spatial.delegate;
  check(!el('preview').hidden, 'preview');
  el('togglePreview').click();
  check(el('preview').hidden, 'hide preview');
  el('btnCal').click();
  await until(() => el('msg').textContent.includes('보정 완료'), 'calibration', 8);
  await until(() => Math.abs(__spatial.eye.z - 600) < 5, 'calibration update');
  check(Math.abs(__spatial.eye.z - 600) < 5, 'face detection + calibration (' + delegate + ')');
  // Feed a video track through the same path as a real camera without requesting access.
  const canvas = document.createElement('canvas'), img = el('preview').querySelector('img');
  canvas.width = img.naturalWidth; canvas.height = img.naturalHeight;
  const draw = () => canvas.getContext('2d').drawImage(img, 0, 0);
  draw();
  const timer = setInterval(draw, 45);
  const capture = canvas.captureStream(20);
  Object.defineProperty(navigator, 'mediaDevices', { value: {
    getUserMedia: async () => capture,
    enumerateDevices: async () => [{kind: 'videoinput', label: 'Test', deviceId: 'test'}],
  }});
  el('btnCamera').click();
  await until(() => __spatial.input === 'camera' && __spatial.tracking, 'video input', 10);
  clearInterval(timer);
  el('btnMouse').click();
  await until(() => __spatial.input === 'mouse' && !__spatial.tracking, 'mouse fallback');
  check(capture.getTracks()[0].readyState === 'ended', 'video input + stop');
  navigator.mediaDevices.getUserMedia = async () => { throw new DOMException('', 'NotAllowedError'); };
  el('btnCamera').click();
  await until(() => el('msg').textContent.includes('권한'), 'permission denial');
  check(el('btnMouse').getAttribute('aria-pressed') === 'true', 'permission fallback');
}
// MediaPipe attempts to log aggregate utilization after close. The offline CSP must block this.
const expected = ['INFO: Created TensorFlow Lite XNNPACK delegate for CPU.', 'CSP https://odml.pa.googleapis.com/v1/log connect-src'];
check(failures.every(message => expected.includes(message)), 'no unexpected console errors');
return JSON.stringify({passed, expectedMessages: failures, fps: __spatial.renderFps, cpu: __spatial.sys.cpu.busy, gpu: __spatial.sys.gpu?.device});
