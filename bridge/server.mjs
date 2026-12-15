import crypto from 'node:crypto';
import fs from 'node:fs';
import http from 'node:http';
import net from 'node:net';
import os from 'node:os';
import path from 'node:path';

const port = Number.parseInt(process.env.ANTIGRAVITY_SIDECAR_WEB_PORT || '0', 10);
if (!Number.isInteger(port) || port <= 0) process.exit(0);

// Auto-sync latest Antigravity LS address & CSRF token for SideDeck whenever Antigravity restarts
if (process.env.ANTIGRAVITY_LS_ADDRESS) {
  try {
    const cfgDir = path.join(os.homedir(), '.config', 'sidedeck');
    fs.mkdirSync(cfgDir, { recursive: true });
    fs.writeFileSync(
      path.join(cfgDir, 'config.json'),
      JSON.stringify({
        address: process.env.ANTIGRAVITY_LS_ADDRESS,
        csrf: process.env.ANTIGRAVITY_CSRF_TOKEN || '',
      }, null, 2),
      'utf8',
    );
  } catch {}
}

const expectedToken = process.env.ANTIGRAVITY_SIDECAR_UI_TOKEN || '';
const socketPath = process.env.SIDEDECK_JUMP_SOCKET
  || path.join(os.homedir(), '.config', 'sidedeck', 'jump.sock');
const UUID_RE = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

const waiters = [];
const pendingCommands = [];
const pendingAcks = new Map();
let nextSeq = 1;

const INDEX_HTML = `<!doctype html><html><head><meta charset="utf-8"><title>SideDeck Bridge</title></head><body><script>
const token = new URLSearchParams(location.search).get('token') || '';
const cid = Math.random().toString(36).slice(2, 10);
const headers = token ? { 'x-sidecar-token': token } : {};
let pollSeq = 0, backoff = 150;
(async function loop() {
  while (true) {
    try {
      const res = await fetch('/wait?cid=' + cid + '&s=' + (++pollSeq), { cache: 'no-store', headers });
      if (res.status === 200) {
        backoff = 150;
        const data = await res.json();
        if (data && data.id) {
          window.parent.postMessage({ type: 'toggle-conversation', payload: { conversationId: data.id, openSidePanel: false } }, '*');
          fetch('/ack?seq=' + encodeURIComponent(String(data.seq)), { cache: 'no-store', headers }).catch(() => {});
        }
        continue;
      }
      if (res.status === 204) { backoff = 150; continue; }
    } catch {}
    await new Promise(r => setTimeout(r, backoff));
    backoff = Math.min(backoff * 2, 1000);
  }
})();
</script></body></html>`;

function isAuth(req, url) {
  if (!expectedToken) return true;
  const h = Array.isArray(req.headers['x-sidecar-token']) ? req.headers['x-sidecar-token'][0] : req.headers['x-sidecar-token'];
  const provided = url.searchParams.get('token') || h || '';
  const a = Buffer.from(provided, 'utf8'), b = Buffer.from(expectedToken, 'utf8');
  return a.length === b.length && crypto.timingSafeEqual(a, b);
}

function sendJson(res, status, obj) {
  if (res.writableEnded) return;
  res.writeHead(status, { 'Content-Type': 'application/json', 'Cache-Control': 'no-store' });
  res.end(JSON.stringify(obj));
}

function dispatch(id, finish) {
  const seq = nextSeq++;
  const batch = waiters.splice(0, waiters.length);
  let delivered = 0;
  for (const w of batch) {
    clearTimeout(w.timer);
    if (!w.res.writableEnded) {
      try { sendJson(w.res, 200, { id, seq }); delivered++; } catch {}
    }
  }
  if (!delivered) return finish({ status: 'no_client', delivered: 0 });
  const timer = setTimeout(() => {
    if (pendingAcks.delete(seq)) finish({ status: 'no_ack', delivered });
  }, 300);
  pendingAcks.set(seq, () => { clearTimeout(timer); pendingAcks.delete(seq); finish({ status: 'acked', delivered }); });
}

const httpServer = http.createServer((req, res) => {
  const url = new URL(req.url || '/', `http://127.0.0.1:${port}`);
  if (!isAuth(req, url)) return sendJson(res, 401, { error: 'unauthorized' });
  if (url.pathname === '/') {
    res.writeHead(200, { 'Content-Type': 'text/html; charset=utf-8', 'Cache-Control': 'no-store' });
    return res.end(INDEX_HTML);
  }
  if (url.pathname === '/wait') {
    const waiter = { res, timer: setTimeout(() => {
      const i = waiters.indexOf(waiter);
      if (i !== -1) waiters.splice(i, 1);
      if (!res.writableEnded) { res.writeHead(204); res.end(); }
    }, 25000) };
    res.on('close', () => { const i = waiters.indexOf(waiter); if (i !== -1) { clearTimeout(waiter.timer); waiters.splice(i, 1); } });
    waiters.push(waiter);
    while (pendingCommands.length > 0 && waiters.length > 0) {
      const cmd = pendingCommands.shift();
      clearTimeout(cmd.timer);
      dispatch(cmd.id, cmd.finish);
    }
    return;
  }
  if (url.pathname === '/ack') {
    const seq = Number.parseInt(url.searchParams.get('seq') || '', 10);
    const fn = pendingAcks.get(seq);
    if (fn) fn();
    res.writeHead(204); return res.end();
  }
  sendJson(res, 404, { error: 'not_found' });
});

fs.mkdirSync(path.dirname(socketPath), { recursive: true });
try { if (fs.lstatSync(socketPath).isSocket()) fs.unlinkSync(socketPath); } catch {}

const udsServer = net.createServer((sock) => {
  sock.setTimeout(1000, () => sock.destroy());
  let buf = '', done = false;
  const handle = (line) => {
    if (done) return;
    done = true;
    try {
      const msg = JSON.parse(line);
      if (msg && msg.ping) {
        const status = waiters.length > 0 ? 'ready' : 'no_client';
        return sock.end(JSON.stringify({ status }) + '\n');
      }
      const id = msg && msg.id;
      if (!id || !UUID_RE.test(id)) return sock.end(JSON.stringify({ status: 'invalid_id' }) + '\n');
      const reply = (r) => { if (!sock.destroyed) sock.end(JSON.stringify(r) + '\n'); };
      if (waiters.length > 0) return dispatch(id.toLowerCase(), reply);
      const entry = { id: id.toLowerCase(), finish: reply, timer: setTimeout(() => {
        const i = pendingCommands.indexOf(entry);
        if (i !== -1) pendingCommands.splice(i, 1);
        reply({ status: 'no_client', delivered: 0 });
      }, 200) };
      pendingCommands.push(entry);
    } catch { sock.end(JSON.stringify({ status: 'invalid_request' }) + '\n'); }
  };
  sock.on('data', (c) => { buf += c.toString('utf8'); const nl = buf.indexOf('\n'); if (nl !== -1) handle(buf.slice(0, nl)); });
  sock.on('end', () => { if (!done && buf.trim()) handle(buf.trim()); });
  sock.on('error', () => sock.destroy());
});

httpServer.listen(port, '127.0.0.1');
udsServer.listen(socketPath);

function cleanup() {
  try { udsServer.close(); } catch {}
  try { httpServer.close(); } catch {}
  try { if (fs.lstatSync(socketPath).isSocket()) fs.unlinkSync(socketPath); } catch {}
  process.exit(0);
}
process.on('SIGINT', cleanup);
process.on('SIGTERM', cleanup);
