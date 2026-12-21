#!/usr/bin/env python3
"""공간 재현 디스플레이 1단계: 정적 파일 서버와 자원 측정(/stats).

맥 전용. 표준 라이브러리만 쓴다(Python 3.9 이상).
- 정적 파일: 이 파일이 있는 폴더를 그대로 보낸다. 127.0.0.1에만 연다.
- /stats: top(1초 간격)과 ioreg, ps로 잰 CPU, 메모리, GPU 값을 JSON으로 돌려준다.
  /stats 요청이 10초 동안 없으면 측정(top)을 멈춘다.
- POST /report: 페이지가 0.5초마다 보내는 상태를 모아 둔다. GET /report?n=개수로 읽는다(시험용).
- POST /shutdown: 페이지의 끝내기 버튼. 서버를 끝낸다.
"""
import argparse
import collections
import json
import os
import re
import signal
import subprocess
import threading
import time
from http.server import SimpleHTTPRequestHandler, ThreadingHTTPServer

ROOT = os.path.dirname(os.path.abspath(__file__))
IDLE_STOP_S = 10
TOP_ROWS = 40
UNIT = {'B': 1, 'K': 1024, 'M': 1024 ** 2, 'G': 1024 ** 3, 'T': 1024 ** 4}
WEBKIT_NAMES = {
    'com.apple.WebKit.WebContent', 'com.apple.WebKit.GPU', 'com.apple.WebKit.Networking', 'Safari',
}


def parse_size(tok):
    m = re.match(r'([\d.]+)([BKMGT])?', tok)
    if not m:
        return None
    return int(float(m.group(1)) * UNIT.get(m.group(2) or 'B', 1))


def sysctl_int(name):
    try:
        return int(subprocess.run(['sysctl', '-n', name], capture_output=True, text=True).stdout.strip())
    except (ValueError, OSError):
        return None


def read_gpu():
    """ioreg의 PerformanceStatistics에서 GPU 사용률을 읽는다(sudo 불필요)."""
    try:
        out = subprocess.run(['ioreg', '-r', '-d', '1', '-w', '0', '-c', 'IOAccelerator'],
                             capture_output=True, text=True, timeout=3).stdout
    except (OSError, subprocess.TimeoutExpired):
        return None
    for block in re.findall(r'"PerformanceStatistics" = \{([^}]*)\}', out):
        def num(key):
            m = re.search(r'"' + re.escape(key) + r'"=(\d+)', block)
            return int(m.group(1)) if m else None
        device = num('Device Utilization %')
        if device is not None:
            return {'device': device, 'renderer': num('Renderer Utilization %'),
                    'tiler': num('Tiler Utilization %'), 'mem': num('In use system memory')}
    return None


def read_ps():
    """모든 프로세스의 pid -> (전체 경로, rss 바이트)."""
    try:
        out = subprocess.run(['ps', '-A', '-o', 'pid=,rss=,comm='], capture_output=True, text=True, timeout=3).stdout
    except (OSError, subprocess.TimeoutExpired):
        return {}
    procs = {}
    for line in out.splitlines():
        parts = line.strip().split(None, 2)
        if len(parts) == 3 and parts[0].isdigit() and parts[1].isdigit():
            procs[int(parts[0])] = (parts[2], int(parts[1]) * 1024)
    return procs


class Sampler:
    def __init__(self):
        self.lock = threading.Lock()
        self.latest = None
        self.last_request = 0.0
        self.thread = None
        self.proc = None
        self.ncpu = os.cpu_count() or 1
        self.memsize = sysctl_int('hw.memsize')
        self._self_prev = None

    def touch(self):
        with self.lock:
            self.last_request = time.time()
            if self.thread is None or not self.thread.is_alive():
                self.latest = None
                self.thread = threading.Thread(target=self._run, daemon=True)
                self.thread.start()

    def stop(self):
        p = self.proc
        if p and p.poll() is None:
            p.terminate()

    def _self_cpu(self):
        t = os.times()
        now = time.monotonic()
        busy = t.user + t.system
        prev, self._self_prev = self._self_prev, (now, busy)
        if not prev or now <= prev[0]:
            return 0.0
        return max(0.0, (busy - prev[1]) / (now - prev[0]) * 100)

    def _run(self):
        cmd = ['top', '-l', '0', '-s', '1', '-n', str(TOP_ROWS), '-o', 'cpu', '-stats', 'pid,cpu,mem']
        try:
            p = subprocess.Popen(cmd, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True, bufsize=1)
        except OSError:
            return
        self.proc = p
        # count: 끝난 표본 수. 첫 표본은 프로세스별 CPU가 0으로 나오므로 버린다.
        sample, count, published = None, 0, False
        try:
            for line in p.stdout:
                if line.startswith('Processes:'):
                    if sample is not None:
                        if count >= 1 and not published:
                            self._publish(sample, p.pid)
                        count += 1
                    sample, published = {'cpu': None, 'mem': None, 'procs': [], 'rows': False}, False
                    if time.time() - self.last_request > IDLE_STOP_S:
                        break
                    continue
                if sample is None:
                    continue
                if line.startswith('CPU usage:'):
                    sample['cpu'] = {k: float(v) for v, k in re.findall(r'([\d.]+)% (user|sys|idle)', line)}
                elif line.startswith('PhysMem:'):
                    used = re.search(r'([\d.]+[BKMGT]) used', line)
                    unused = re.search(r'([\d.]+[BKMGT]) unused', line)
                    sample['mem'] = {'used': parse_size(used.group(1)) if used else None,
                                     'unused': parse_size(unused.group(1)) if unused else None}
                elif line.lstrip().startswith('PID'):
                    sample['rows'] = True
                elif sample['rows']:
                    m = re.match(r'\s*(\d+)\s+([\d.]+)\s+([\d.]+[BKMGT])', line)
                    if m:
                        sample['procs'].append((int(m.group(1)), float(m.group(2)), parse_size(m.group(3))))
                        # 행이 다 오면 다음 표본을 기다리지 않고 바로 내보낸다.
                        if len(sample['procs']) >= TOP_ROWS and count >= 1 and not published:
                            self._publish(sample, p.pid)
                            published = True
        finally:
            if p.poll() is None:
                p.terminate()
                try:
                    p.wait(2)
                except subprocess.TimeoutExpired:
                    p.kill()
            self.proc = None

    def _publish(self, sample, top_pid):
        ps = read_ps()
        gpu = read_gpu()
        self_cpu = self._self_cpu()
        procs = []
        for pid, cpu, mem in sample['procs']:
            path = ps.get(pid, ('', 0))[0]
            name = os.path.basename(path) or ('kernel_task' if pid == 0 else str(pid))
            procs.append({'pid': pid, 'path': path, 'name': name, 'cpu': cpu, 'mem': mem})
        top_cpu = sum(p['cpu'] for p in procs if p['pid'] == top_pid)
        with self.lock:
            self.latest = {
                't': time.time(), 'cpu': sample['cpu'], 'mem': sample['mem'], 'gpu': gpu,
                'procs': procs, 'ps': ps, 'tool_cpu': top_cpu + self_cpu, 'tool_pids': {top_pid, os.getpid()},
            }

    def snapshot(self, ua):
        with self.lock:
            s = self.latest
        if not s:
            return {'ok': False, 'reason': '측정 준비 중', 'ncpu': self.ncpu}
        cpu = s['cpu'] or {}
        busy = round(cpu.get('user', 0) + cpu.get('sys', 0), 1) if cpu else None
        mem = dict(s['mem'] or {})
        mem['total'] = self.memsize
        top = [{'name': p['name'], 'cpu': p['cpu'], 'mem': p['mem']}
               for p in s['procs'] if p['pid'] not in s['tool_pids']][:5]
        return {
            'ok': True, 'age_s': round(time.time() - s['t'], 2), 'ncpu': self.ncpu,
            'cpu': {'busy': busy, 'user': cpu.get('user'), 'sys': cpu.get('sys'), 'idle': cpu.get('idle')},
            'mem': mem, 'gpu': s['gpu'], 'browser': browser_usage(ua, s), 'top': top,
            'tool': {'cpu': round(s['tool_cpu'], 1)},
        }


def browser_usage(ua, s):
    """요청한 브라우저의 프로세스를 모아 CPU·메모리를 더한다. 못 찾으면 None."""
    if 'Firefox/' in ua:
        label, match = 'Firefox', lambda path: 'Firefox.app' in path
    elif 'Electron/' in ua or 'Claude/' in ua:
        label, match = 'Claude 앱 전체', lambda path: 'Claude.app' in path
    elif 'Chrome/' in ua:
        label, match = 'Chrome', lambda path: 'Google Chrome' in path or 'Chromium' in path
    elif 'Safari/' in ua:
        label, match = 'Safari·WebKit 전체', lambda path: os.path.basename(path) in WEBKIT_NAMES
    else:
        return None
    top_by_pid = {p['pid']: p for p in s['procs']}
    cpu, mem, n = 0.0, 0, 0
    for pid, (path, rss) in s['ps'].items():
        if not match(path):
            continue
        n += 1
        row = top_by_pid.get(pid)
        if row:
            cpu += row['cpu']
            mem += row['mem'] or rss
        else:
            mem += rss
    if n == 0:
        return None
    return {'label': label, 'cpu': round(cpu, 1), 'mem': mem, 'count': n}


SAMPLER = Sampler()
# 페이지가 0.5초마다 보내는 상태(POST /report). 시험할 때 GET /report?n=개수로 읽는다.
REPORTS = collections.deque(maxlen=1200)
REPORTS_LOCK = threading.Lock()


class Handler(SimpleHTTPRequestHandler):
    def __init__(self, *args, **kwargs):
        super().__init__(*args, directory=ROOT, **kwargs)

    def end_headers(self):
        self.send_header('Cache-Control', 'no-store')
        super().end_headers()

    def send_json(self, data, status=200):
        body = json.dumps(data, ensure_ascii=False).encode()
        self.send_response(status)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path, _, query = self.path.partition('?')
        if path == '/stats':
            SAMPLER.touch()
            self.send_json(SAMPLER.snapshot(self.headers.get('User-Agent', '')))
            return
        if path == '/report':
            m = re.search(r'(?:^|&)n=(\d+)', query)
            n = min(int(m.group(1)), REPORTS.maxlen) if m else 1
            with REPORTS_LOCK:
                items = list(REPORTS)[-n:]
            self.send_json(items)
            return
        super().do_GET()

    def do_POST(self):
        path = self.path.split('?', 1)[0]
        if path not in ('/report', '/shutdown'):
            self.send_error(404)
            return
        # JSON만 받는다. 다른 사이트는 사전 확인(preflight) 없이 JSON을 보낼 수 없으므로 끄기·기록 요청을 막는다.
        if self.headers.get('Content-Type', '').split(';')[0].strip() != 'application/json':
            self.send_error(415)
            return
        length = int(self.headers.get('Content-Length') or 0)
        if length <= 0 or length > 65536:
            self.send_error(413)
            return
        try:
            data = json.loads(self.rfile.read(length))
        except ValueError:
            self.send_error(400)
            return
        if not isinstance(data, dict):
            self.send_error(400)
            return
        if path == '/shutdown':
            self.send_response(204)
            self.end_headers()
            print('페이지의 끝내기 버튼으로 서버를 끝냅니다.', flush=True)
            # serve_forever가 도는 스레드와 다른 스레드에서 멈춰야 한다.
            threading.Thread(target=self.server.shutdown, daemon=True).start()
            return
        data['server_t'] = round(time.time(), 3)
        with REPORTS_LOCK:
            REPORTS.append(data)
        self.send_response(204)
        self.end_headers()

    def log_message(self, fmt, *args):
        if getattr(self, 'path', '').startswith(('/stats', '/report')):
            return
        super().log_message(fmt, *args)


def main():
    ap = argparse.ArgumentParser(description='공간 재현 디스플레이 1단계 서버')
    ap.add_argument('--port', type=int, default=8766)
    args = ap.parse_args()
    srv = ThreadingHTTPServer(('127.0.0.1', args.port), Handler)

    def stop(*_):
        raise KeyboardInterrupt

    signal.signal(signal.SIGHUP, stop)
    signal.signal(signal.SIGTERM, stop)
    print(f'공간 재현 디스플레이: http://localhost:{args.port}/   (이 창을 닫거나 Ctrl+C로 끝냅니다)', flush=True)
    try:
        srv.serve_forever()
    except KeyboardInterrupt:
        pass
    finally:
        SAMPLER.stop()
        srv.server_close()


if __name__ == '__main__':
    main()
