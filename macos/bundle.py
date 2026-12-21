"""Prepare the offline WebKit resources from the same page used by start.command."""
import hashlib
from pathlib import Path
import shutil
import subprocess
import sys
import tarfile

cache = Path('build/downloads')
cache.mkdir(parents=True, exist_ok=True)
dest = Path(sys.argv[1])
dest.mkdir(parents=True, exist_ok=True)
registry = 'https://registry.npmjs.org/'
npm = 'https://cdn.jsdelivr.net/npm/'
face = 'https://storage.googleapis.com/mediapipe-models/face_landmarker/face_landmarker/float16/1/face_landmarker.task'
html = Path('index.html').read_text(encoding='utf-8')


def download(name, url, digest):
    path = cache / name
    if not path.is_file() or hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        print('다운로드', name, flush=True)
        subprocess.run(['curl', '-fsSL', '--retry', '2', '--max-time', '180', '-o', str(path), url], check=True)
    if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        raise SystemExit(f'{name} 파일 무결성 확인 실패')
    return path


def package(name, module, version, digest, files):
    global html
    url = f'{registry}{module}/-/{module.split("/")[-1]}-{version}.tgz'
    path = download(f'{name}.tgz', url, digest)
    with tarfile.open(path) as archive:
        for filename in ['LICENSE', *files]:
            target = dest / name / filename
            target.parent.mkdir(parents=True, exist_ok=True)
            with archive.extractfile('package/' + filename) as src, target.open('wb') as out:
                shutil.copyfileobj(src, out)
    html = html.replace(f'{npm}{module}@{version}/', f'spatial://bundle/{name}/')


package('three', 'three', '0.187.0', 'ff540832ded0cfe919764d24a3d88f3e2a05f23303f876423e4f893841e90728', [
    'build/three.module.js', 'build/three.core.js', 'examples/jsm/loaders/GLTFLoader.js',
    'examples/jsm/utils/CameraUtils.js', 'examples/jsm/utils/BufferGeometryUtils.js',
    'examples/jsm/utils/SkeletonUtils.js', 'examples/jsm/geometries/RoundedBoxGeometry.js',
])
package('vrm', '@pixiv/three-vrm', '3.6.1', 'd0d05ac76ba315e5979697ac06129c249380f8959f2399cf990881ad26e8b31f',
        ['lib/three-vrm.module.min.js'])
package('vision', '@mediapipe/tasks-vision', '1.5.0', 'a7c5ae711487d0d68b30d8d725d8fd468f89b3573a80d37d22879cab57db1350',
        ['NOTICE', 'vision_bundle.mjs', 'wasm/vision_wasm_internal.js', 'wasm/vision_wasm_internal.wasm'])
shutil.copyfile(download('face_landmarker.task', face, '64184e229b263107bc2b804c6625db1341ff2bb731874b0bcc2fe6544e0bc9ff'),
                dest / 'face_landmarker.task')
html = html.replace(face, 'spatial://bundle/face_landmarker.task')
if 'https://' in html:
    raise SystemExit('앱에 포함되지 않은 외부 경로가 있습니다.')
# No external network requests, including links or textures embedded in a user model.
policy = ("default-src 'none'; script-src spatial: 'unsafe-inline' 'wasm-unsafe-eval' blob:; "
          "style-src spatial: 'unsafe-inline'; connect-src spatial: data: blob:; "
          "img-src spatial: data: blob:; media-src spatial: blob:; worker-src blob:")
html = html.replace('<head>', f'<head><meta http-equiv="Content-Security-Policy" content="{policy}">')
html = html.replace('href="spatial.css"', 'href="spatial://bundle/spatial.css"')
html = html.replace("'./studio.js'", "'spatial://bundle/studio.js'")
(dest / 'index.html').write_text(html, encoding='utf-8')
for filename in ['spatial.css', 'studio.js']:
    shutil.copyfile(filename, dest / filename)
