"""Serves a compiled harness page, runs it in the browser named, keeps the lines it reports,
and leaves nothing behind.

    run.py <chrome|firefox|safari> <page folder> <result file> [time limit in seconds]

Chrome and Firefox run headless on a profile of their own, removed afterwards, with what they
leave in the temporary folder. Safari is the person's own browser: the page closes its tab when
told to, and `createWritable` is made to fail there, because Safari leaves a copy of every file
written with it on disk."""
import ctypes, functools, http.server, os, pathlib, re, shutil, signal, statistics, subprocess, sys, tempfile, threading, time, urllib.parse

browser, folder, out = sys.argv[1], sys.argv[2], sys.argv[3]
limit = int(sys.argv[4]) if len(sys.argv) > 4 else 420
finished, lines = threading.Event(), []
# Set by a page that wants its memory sampled: sampling costs enough to slow other pages.
sampling = threading.Event()
closing, asked, hidden = False, time.monotonic(), 0
marks: list[tuple[float, str]] = []

CLOSER = (
    b"<script>(()=>{const ask=async()=>{try{const r=await fetch('/__close?v='+document.visibilityState,"
    b"{cache:'no-store'});if(await r.text()==='yes'){window.close();}}catch{window.close();}"
    b"setTimeout(ask,1000)};setTimeout(ask,1000)})()</script>\n"
)
GUARD = (
    b"<script>FileSystemFileHandle.prototype.createWritable=function(){"
    b"fetch('/line?x=GUARD%20%7C%20createWritable%20was%20called');"
    b"return Promise.reject(new Error('createWritable is not used in Safari tests'))};</script>\n"
)

TEMP = pathlib.Path(os.confstr('CS_DARWIN_USER_TEMP_DIR') if 'CS_DARWIN_USER_TEMP_DIR' in os.confstr_names else tempfile.gettempdir())
CLONES = TEMP.parent / 'X' / 'com.google.Chrome.code_sign_clone'
LEFT_BY = {
    'chrome': [r'\.?com\.google\.Chrome\.\w+', r'com\.google\.Chrome\.chrome_chrome_url_fetcher_\..+'],
    'firefox': [r'[0-9a-f-]{36}\.zip', r'tmp-\w{3}\.xpi'],
    'safari': [],
}


def running(name: str) -> bool:
    return subprocess.run(['pgrep', '-x', name], capture_output=True).returncode == 0


def entries(path: pathlib.Path) -> set[str]:
    try:
        return set(os.listdir(path))
    except OSError:
        return set()


class Handler(http.server.SimpleHTTPRequestHandler):
    extensions_map = {**http.server.SimpleHTTPRequestHandler.extensions_map, '.mjs': 'text/javascript', '.wasm': 'application/wasm'}

    def log_message(self, *args: object) -> None:
        pass

    def end_headers(self) -> None:
        self.send_header('Cache-Control', 'no-store')
        super().end_headers()

    def answer(self, body: bytes, kind: str) -> None:
        self.send_response(200)
        self.send_header('Content-Type', kind)
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self) -> None:
        global asked, hidden
        if self.path.startswith('/line?'):
            asked = time.monotonic()
            line = urllib.parse.parse_qs(self.path.split('?', 1)[1])['x'][0]
            lines.append(line)
            if line == 'SAMPLE':
                sampling.set()
            if line.startswith('MARK | '):
                marks.append((time.time(), line[7:]))
            self.send_response(204)
            self.end_headers()
            if line.startswith('DONE'):
                finished.set()
            return
        if self.path.startswith('/__close'):
            asked = time.monotonic()
            hidden += self.path.endswith('hidden')
            self.answer(b'yes' if closing else b'no', 'text/plain')
            return
        if self.path.split('?')[0] == '/index.html':
            page = (pathlib.Path(folder) / 'index.html').read_bytes()
            if browser == 'safari':
                page = page.replace(b'<body>', b'<body>' + GUARD) + CLOSER
            self.answer(page, 'text/html; charset=utf-8')
            return
        super().do_GET()


# (time, KiB of the page processes, KiB of all processes)
samples: list[tuple[float, int, int]] = []


class Usage(ctypes.Structure):
    _fields_ = [('uuid', ctypes.c_uint8 * 16)] + [(f'f{i}', ctypes.c_uint64) for i in range(18)]


LIBPROC = ctypes.CDLL('/usr/lib/libproc.dylib')


def footprint(pid: int) -> int:
    """The physical footprint of a process (what Activity Monitor shows), in KiB."""
    usage = Usage()
    return usage.f7 // 1024 if LIBPROC.proc_pid_rusage(pid, 2, ctypes.byref(usage)) == 0 else 0


def processes() -> list[tuple[int, int, str]]:
    listing = subprocess.run(['ps', '-axo', 'pid=,ppid=,command='], capture_output=True, text=True).stdout
    rows = []
    for line in listing.splitlines():
        pid, ppid, command = line.split(None, 2)
        rows.append((int(pid), int(ppid), command))
    return rows


watched: tuple[float, list[tuple[int, bool]]] = (0.0, [])
# For Safari: (time, KiB of each page process). It may give our tab a process it already
# had, so ours is taken to be the one that grows in a phase.
safari_samples: list[tuple[float, dict[int, int]]] = []


def watch() -> list[tuple[int, bool]]:
    """The processes of the browser we measure, each with whether it holds pages."""
    rows = processes()
    if browser == 'safari':
        return [(pid, 'WebContent' in command) for pid, _, command in rows
                if any(f'com.apple.WebKit.{kind}' in command for kind in ('WebContent', 'Networking', 'GPU'))]
    tree = {process.pid} if process else set()
    grown = True
    while grown:
        more = {pid for pid, ppid, _ in rows if ppid in tree} - tree
        grown = bool(more)
        tree |= more
    return [(pid, '--type=renderer' in command or command.endswith(' tab'))
            for pid, _, command in rows if pid in tree]


def sample() -> None:
    global watched
    if time.time() - watched[0] > 0.5:
        watched = (time.time(), watch())
    sizes = [(pid, footprint(pid), page) for pid, page in watched[1]]
    now = time.time()
    samples.append((now, sum(k for _, k, page in sizes if page), sum(k for _, k, _ in sizes)))
    if browser == 'safari':
        safari_samples.append((now, {pid: k for pid, k, page in sizes if page}))


users_own = browser != 'safari' and running('Google Chrome' if browser == 'chrome' else 'firefox')
temp_before, clones_before = entries(TEMP), entries(CLONES)
streams_before = {n for n in temp_before if n.startswith('FileSystemWritableStream')}
free_before = shutil.disk_usage('/System/Volumes/Data').free

# A run that is stopped still cleans up.
for number in (signal.SIGTERM, signal.SIGHUP):
    signal.signal(number, lambda received, frame: sys.exit(128 + received))

class Server(http.server.ThreadingHTTPServer):
    def handle_error(self, request: object, client_address: object) -> None:
        # A browser drops its connections as it closes.
        if not isinstance(sys.exc_info()[1], ConnectionError):
            super().handle_error(request, client_address)


server = Server(('localhost', 0), functools.partial(Handler, directory=folder))
threading.Thread(target=server.serve_forever, daemon=True).start()
url = f'http://localhost:{server.server_port}/index.html'
profile = tempfile.mkdtemp(prefix='fs_harness_profile_')
process, state = None, 'NOT finished in time'
try:
    if browser == 'chrome':
        process = subprocess.Popen(['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '--headless=new', '--no-first-run', '--js-flags=--expose-gc',
                                    '--disable-features=IntensiveWakeUpThrottling,MacAppCodeSignClone', f'--user-data-dir={profile}', url],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    elif browser == 'firefox':
        process = subprocess.Popen(['/Applications/Firefox.app/Contents/MacOS/firefox', '--headless', '--no-remote', '--profile', profile, url],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        subprocess.run(['open', '-a', 'Safari', url], check=True)
    started = asked = time.monotonic()
    while time.monotonic() - started < limit:
        if sampling.is_set():
            sample()
        if finished.wait(0.01 if sampling.is_set() else 0.2):
            state = 'finished'
            break
        if browser == 'safari' and time.monotonic() - asked > int(os.environ.get('HARNESS_SILENCE', '60')):
            state = 'NOT finished: the page stopped answering (closed, or its thread is frozen)'
            break
finally:
    notes = []
    if process:
        process.terminate()
        try:
            process.wait(timeout=20)
        except subprocess.TimeoutExpired:
            process.kill()
        subprocess.run(['pkill', '-f', profile], check=False)
        time.sleep(1)
    else:
        closing = True
        deadline, asked = time.monotonic() + 15, time.monotonic()
        while time.monotonic() < deadline and time.monotonic() - asked < 4:
            time.sleep(0.2)
        notes.append('tab closed' if time.monotonic() - asked >= 4 else 'THE TAB DID NOT CLOSE')
        if hidden:
            notes.append(f'the tab was hidden at {hidden} checks')
    server.shutdown()
    shutil.rmtree(profile, ignore_errors=True)
    removed = 0
    if not users_own:
        for name in entries(TEMP) - temp_before:
            if any(re.fullmatch(p, name) for p in LEFT_BY[browser]):
                path = TEMP / name
                shutil.rmtree(path, ignore_errors=True) if path.is_dir() else path.unlink(missing_ok=True)
                removed += 1
    new_clones = entries(CLONES) - clones_before
    new_streams = {n for n in entries(TEMP) if n.startswith('FileSystemWritableStream')} - streams_before
    if removed:
        notes.append(f'{removed} temporary items removed')
    if new_clones:
        notes.append(f'{len(new_clones)} NEW CHROME CLONES')
    if new_streams:
        notes.append(f'{len(new_streams)} NEW FileSystemWritableStream FILES')
    if any(l.startswith('GUARD') for l in lines):
        notes.append('createWritable WAS CALLED')
    spent = (free_before - shutil.disk_usage('/System/Volumes/Data').free) / 1e9
    if spent > 1:
        notes.append(f'free disk down {spent:.1f} GB')
    open(out, 'w').write('\n'.join(lines) + '\n')
    print(f"{browser}: {len(lines)} lines, {state}" + ''.join(f'; {n}' for n in notes))
    before: dict[str, float] = {}
    for at, name in marks:
        if name.startswith('before '):
            before[name[7:]] = at
            continue
        begun = before[name]
        base = [statistics.median([s[i] for s in samples if begun - 0.6 <= s[0] <= begun] or [0]) for i in (1, 2)]
        peak = [max([s[i] for s in samples if begun <= s[0] <= at + 0.1] or [0]) for i in (1, 2)]
        if browser == 'safari':
            grew = []
            for pid in {pid for t, sizes in safari_samples if begun <= t <= at + 0.1 for pid in sizes}:
                was = statistics.median([sizes[pid] for t, sizes in safari_samples if begun - 0.6 <= t <= begun and pid in sizes] or [0])
                top = max(sizes[pid] for t, sizes in safari_samples if begun <= t <= at + 0.1 and pid in sizes)
                grew.append((top - was, top))
            ours, ours_peak = max(grew, default=(0, 0))
            print(f'  {name}: the page process that grew {ours / 1024:+.0f} MiB (peak {ours_peak / 1024:.0f}), '
                  f'all processes {(peak[1] - base[1]) / 1024:+.0f} MiB over before, {at - begun:.2f} s')
            continue
        print(f'  {name}: pages {(peak[0] - base[0]) / 1024:+.0f} MiB, all processes {(peak[1] - base[1]) / 1024:+.0f} MiB over before, '
              f'{at - begun:.2f} s; all processes {base[1] / 1024:.0f} MiB before, {peak[1] / 1024:.0f} at the peak')
