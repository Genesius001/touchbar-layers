#!/usr/bin/python3 -I
# Prints the text of the /usage screen of Cursor's command-line tool; ai-quota.mjs parses it.
# /usage is not a prompt to a model, so it costs nothing. Tokens are neither read nor stored: the tool keeps its own sign-in.
# Exit codes: 0 ok, 2 not signed in, 3 folder not trusted yet, 4 no answer.
# LANG is fixed so the reset date always reads "9 Jan" (en_US would print "Jan 9").
# Safety: Enter is pressed only when the slash menu has /usage as its highlighted entry; the trust and sign-in screens are never answered.
# Each run gets its own throw-away CURSOR_CONFIG_DIR, so no chat folder is left in ~/.cursor/chats (sign-in and trust still apply).
import fcntl, os, pty, re, select, shutil, signal, struct, sys, tempfile, termios, time

HOME = os.path.expanduser('~')
CLI = sys.argv[1]
TRUST = ['--trust'] if '--trust' in sys.argv else []  # only cursor-connect.sh passes it, after the user agreed
# The same empty folder as for Claude. The user agrees to trust it once; we never answer that question on the screen.
WORK = os.environ.get('TBL_PROBE_DIR', os.path.join(HOME, 'Library/Application Support/touchbar-layers/probe'))
os.makedirs(WORK, exist_ok=True)
# The slash menu does not work when keys arrive in the first second after the first screen (found by experiment): the tool shows
# no readiness signal, so we wait this long and, if the menu still does not show, start again with a fresh process.
SETTLE = 1.5
ATTEMPTS = 3
# The highlighted menu entry is drawn as "→ <bold>/name</bold>"; the other entries are dimmed and have no arrow.
HIGHLIGHT = re.compile(rb'\xe2\x86\x92 \x1b\[1m(/[^\x1b\s]+)\x1b\[22m')


# At startup the tool loads every AI skill it finds, and skills may be links into Documents. Without this, macOS asks the user
# whether TouchBar Layers and node may read those folders.
PROFILE = '(version 1)(allow default)(deny file-read* file-write* %s)' % ' '.join(
    '(subpath "%s/%s")' % (HOME, d) for d in ('Documents', 'Desktop', 'Downloads', 'Library/Mobile Documents', '.claude/skills', '.agents/skills'))


class Run:
    def __init__(self):
        self.cfg = tempfile.mkdtemp(prefix='tbl-cursor-')
        self.buf = b''
        pid, self.fd = pty.fork()
        self.pid = pid
        if pid == 0:
            os.chdir(WORK)
            fcntl.ioctl(0, termios.TIOCSWINSZ, struct.pack('HHHH', 60, 140, 0, 0))  # before the tool starts: no race
            env = {'HOME': HOME, 'USER': os.environ.get('USER', ''), 'LOGNAME': os.environ.get('USER', ''),
                   'PATH': '/usr/bin:/bin:/usr/sbin:/sbin', 'TERM': 'xterm-256color', 'LANG': 'en_GB.UTF-8',
                   'SHELL': '/bin/bash', 'CURSOR_CONFIG_DIR': self.cfg}
            os.execve('/usr/bin/sandbox-exec', ['sandbox-exec', '-p', PROFILE, CLI, *TRUST, '--mode', 'ask'], env)

    def text(self):
        t = re.sub(rb'\x1b\][^\x07\x1b]*(\x07|\x1b\\)', b'', self.buf)
        t = re.sub(rb'\x1b\[[0-9;?<>=]*[a-zA-Z]', b' ', t)
        return re.sub(r'\s+', ' ', t.decode('utf8', 'replace'))

    def wait(self, pattern, seconds):
        """Read until the pattern shows up. The trust and sign-in screens end the run: a typed key would answer them."""
        end = time.time() + seconds
        while time.time() < end:
            if select.select([self.fd], [], [], 0.2)[0]:
                try: self.buf += os.read(self.fd, 65536)
                except OSError: return 4
            t = self.text()
            if 'Workspace Trust' in t: return 3
            if re.search(r'not logged in|Press any key to (log|sign) in', t, re.I): return 2
            if re.search(pattern, t): return 0
        return 4

    def quiet(self, seconds):
        """Keep reading until nothing arrives for a moment, so the menu is fully drawn. Bounded: a spinner never goes quiet."""
        end = time.time() + 15
        while time.time() < end and select.select([self.fd], [], [], seconds)[0]:
            try: self.buf += os.read(self.fd, 65536)
            except OSError: return

    def usage_highlighted(self):
        found = HIGHLIGHT.findall(self.buf)
        return bool(found) and found[-1] == b'/usage'

    def close(self):
        for sig in (signal.SIGTERM, signal.SIGKILL):
            try: os.killpg(self.pid, sig); time.sleep(0.5)  # the tool starts a helper process in the same group
            except OSError: break
        try: os.waitpid(self.pid, os.WNOHANG)
        except OSError: pass
        try: os.close(self.fd)
        except OSError: pass
        shutil.rmtree(self.cfg, ignore_errors=True)  # only the folder this run made with mkdtemp


def attempt():
    r = Run()
    try:
        rc = r.wait(r'build anything', 40)
        if rc: return rc, r.text()
        r.buf = b''
        r.quiet(SETTLE)
        for ch in '/usage':
            os.write(r.fd, ch.encode()); time.sleep(0.05)
        rc = r.wait(r'/\s*usage\s+Show plan', 5)
        if rc: return rc, r.text()
        r.quiet(0.5)
        if not r.usage_highlighted(): return 4, r.text()  # not recognised as the command: never press Enter
        r.buf = b''
        os.write(r.fd, b'\r')
        rc = r.wait(r'Included\s+\d+% used', 30)
        return rc, r.text()
    finally:
        r.close()


for _ in range(ATTEMPTS):
    rc, out = attempt()
    if rc != 4: break  # trust and sign-in screens are final; only "no answer" gets another try (/usage is free to repeat)
if rc == 0: print(out)
elif '--debug' in sys.argv: print(out[-1500:], file=sys.stderr)
sys.exit(rc)
