"""Serves a compiled harness page, runs it in the browser named, keeps the lines it reports,
and leaves nothing behind.

    run.py <chrome|firefox|safari> <page folder> <result file> [time limit in seconds]

Chrome and Firefox run headless on a profile of their own, removed afterwards, with what they
leave in the temporary folder. Safari is the person's own browser: the page closes its tab when
told to, and `createWritable` is made to fail there, because Safari leaves a copy of every file
written with it on disk."""
import functools, http.server, os, pathlib, re, shutil, signal, subprocess, sys, tempfile, threading, time, urllib.parse

browser, folder, out = sys.argv[1], sys.argv[2], sys.argv[3]
limit = int(sys.argv[4]) if len(sys.argv) > 4 else 420
finished, lines = threading.Event(), []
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


samples: list[tuple[float, int]] = []


def sample() -> None:
    """The resident memory of the renderers of our Chrome, in KiB."""
    listing = subprocess.run(['ps', '-axo', 'rss=,command='], capture_output=True, text=True).stdout
    total = sum(int(line.split(None, 1)[0]) for line in listing.splitlines() if profile in line and '--type=renderer' in line)
    samples.append((time.time(), total))


users_own = browser != 'safari' and running('Google Chrome' if browser == 'chrome' else 'firefox')
temp_before, clones_before = entries(TEMP), entries(CLONES)
streams_before = {n for n in temp_before if n.startswith('FileSystemWritableStream')}
free_before = shutil.disk_usage('/System/Volumes/Data').free

# A run that is stopped still cleans up.
for number in (signal.SIGTERM, signal.SIGHUP):
    signal.signal(number, lambda received, frame: sys.exit(128 + received))

server = http.server.ThreadingHTTPServer(('localhost', 0), functools.partial(Handler, directory=folder))
threading.Thread(target=server.serve_forever, daemon=True).start()
url = f'http://localhost:{server.server_port}/index.html'
profile = tempfile.mkdtemp(prefix='fs_harness_profile_')
process, state = None, 'NOT finished in time'
try:
    if browser == 'chrome':
        process = subprocess.Popen(['/Applications/Google Chrome.app/Contents/MacOS/Google Chrome', '--headless=new', '--no-first-run',
                                    '--disable-features=IntensiveWakeUpThrottling,MacAppCodeSignClone', f'--user-data-dir={profile}', url],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    elif browser == 'firefox':
        process = subprocess.Popen(['/Applications/Firefox.app/Contents/MacOS/firefox', '--headless', '--no-remote', '--profile', profile, url],
                                   stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    else:
        subprocess.run(['open', '-a', 'Safari', url], check=True)
    started = asked = time.monotonic()
    while time.monotonic() - started < limit:
        if browser == 'chrome' and not finished.is_set():
            sample()
        if finished.wait(0.05 if browser == 'chrome' else 1):
            state = 'finished'
            break
        if browser == 'safari' and time.monotonic() - asked > 60:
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
    if marks and samples:
        idle = max((kib for at, kib in samples if marks[0][0] - 1.5 <= at <= marks[0][0]), default=0)
        previous = marks[0][0] + 1.5
        for at, name in marks[1:]:
            peak = max((kib for t, kib in samples if previous <= t <= at), default=idle)
            print(f'  {name}: renderer peak {(peak - idle) / 1024:+.0f} MiB over idle')
            previous = at + 1.5
