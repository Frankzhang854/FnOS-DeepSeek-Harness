#!/usr/bin/env node
// dsh-proxy.mjs —— DeepSeek Harness 飞牛应用内置 HTTP 反向代理
// 用法: node dsh-proxy.mjs <监听地址> <对外端口> <DSH地址> <DSH内部端口> [CIDR文件] [内部Host]
//
// 默认同时监听 IPv4 0.0.0.0 和 IPv6 [::]。
// 当请求的 Host 是一个 IP 且命中 CIDR 文件中的网段时，把 Host/Origin 重写为
// DSH 信任的内部地址后再转发；DSH 本身不支持 IP 段 trustedHosts。
import http from 'node:http';
import net from 'node:net';
import fs from 'node:fs';

const [
  bindHost = '0.0.0.0',
  bindPortArg = '3080',
  targetHost = '127.0.0.1',
  targetPortArg = '3081',
  cidrFile = '',
  internalAuthorityArg = '',
] = process.argv.slice(2);

const bindPort = Number(bindPortArg);
const targetPort = Number(targetPortArg);
const internalAuthority = internalAuthorityArg || `${targetHost}:${targetPort}`;
const internalOrigin = `http://${internalAuthority}`;

function validPort(n) {
  return Number.isInteger(n) && n >= 1 && n <= 65535;
}
if (!validPort(bindPort) || !validPort(targetPort)) {
  console.error(`dsh-proxy: invalid port bind=${bindPortArg} target=${targetPortArg}`);
  process.exit(2);
}

// ---------- CIDR（Host IP 段）匹配 ----------
let blockList = new net.BlockList();
let cidrMtime = -1;
let cidrSize = -1;

function refreshCidrs() {
  if (!cidrFile) return;
  let st;
  try {
    st = fs.statSync(cidrFile);
  } catch {
    if (cidrMtime !== -1) {
      blockList = new net.BlockList();
      cidrMtime = -1;
      cidrSize = -1;
    }
    return;
  }
  if (st.mtimeMs === cidrMtime && st.size === cidrSize) return;
  cidrMtime = st.mtimeMs;
  cidrSize = st.size;
  const next = new net.BlockList();
  let raw = '';
  try {
    raw = fs.readFileSync(cidrFile, 'utf8');
  } catch (err) {
    console.error(`dsh-proxy: read CIDR file failed: ${err.message}`);
    blockList = next;
    return;
  }
  for (const token of raw.split(/[\s,]+/)) {
    if (!token) continue;
    const slash = token.indexOf('/');
    const addr = (slash === -1 ? token : token.slice(0, slash)).replace(/^\[|\]$/g, '');
    const family = net.isIP(addr);
    if (family === 0) {
      console.error(`dsh-proxy: ignore invalid CIDR entry ${token}`);
      continue;
    }
    const max = family === 4 ? 32 : 128;
    const prefix = slash === -1 ? max : Number(token.slice(slash + 1));
    if (!Number.isInteger(prefix) || prefix < 0 || prefix > max) {
      console.error(`dsh-proxy: ignore invalid CIDR prefix ${token}`);
      continue;
    }
    try {
      next.addSubnet(addr, prefix, family === 4 ? 'ipv4' : 'ipv6');
    } catch (err) {
      console.error(`dsh-proxy: ignore CIDR ${token}: ${err.message}`);
    }
  }
  blockList = next;
}

function matchesTrustedCidr(hostHeader) {
  if (!hostHeader) return false;
  refreshCidrs();
  let host;
  try {
    host = new URL(`http://${hostHeader}`).hostname;
  } catch {
    return false;
  }
  if (host.startsWith('[') && host.endsWith(']')) host = host.slice(1, -1);
  const family = net.isIP(host);
  if (family === 0) return false;
  return blockList.check(host, family === 4 ? 'ipv4' : 'ipv6');
}

function rewriteHeaders(req, externalHost) {
  const headers = { ...req.headers };
  const rewrite = matchesTrustedCidr(externalHost);
  if (rewrite) {
    headers.host = internalAuthority;
    if (headers.origin !== undefined) headers.origin = internalOrigin;
  }
  return { headers, rewrite };
}

function rewriteLocation(location, externalHost) {
  if (!externalHost || !location) return location;
  if (location === internalOrigin) return `http://${externalHost}`;
  if (location.startsWith(`${internalOrigin}/`)) {
    return `http://${externalHost}${location.slice(internalOrigin.length)}`;
  }
  return location;
}

// ---------- HTTP 请求处理 ----------
function handleRequest(req, res) {
  const externalHost = req.headers.host;
  const { headers, rewrite } = rewriteHeaders(req, externalHost);

  const proxyReq = http.request({
    host: targetHost,
    port: targetPort,
    method: req.method,
    path: req.url,
    headers,
  });

  proxyReq.on('response', (proxyRes) => {
    const outHeaders = { ...proxyRes.headers };
    if (rewrite) {
      if (outHeaders.location) outHeaders.location = rewriteLocation(outHeaders.location, externalHost);
      if (outHeaders['set-cookie']) {
        outHeaders['set-cookie'] = outHeaders['set-cookie'].map((c) => c.replace(/;\s*Domain=[^;]+/i, ''));
      }
    }
    res.writeHead(proxyRes.statusCode || 502, outHeaders);
    proxyRes.pipe(res);
  });

  proxyReq.on('error', (err) => {
    console.error(`dsh-proxy: upstream error: ${err.message}`);
    if (!res.headersSent) {
      res.writeHead(502, { 'content-type': 'text/plain; charset=utf-8' });
      res.end('Bad Gateway');
    } else {
      res.destroy();
    }
  });

  req.on('error', () => proxyReq.destroy());
  res.on('close', () => {
    if (!res.writableEnded) proxyReq.destroy();
  });
  req.pipe(proxyReq);
}

// ---------- WebSocket / 升级请求 ----------
function handleUpgrade(req, socket, head) {
  const externalHost = req.headers.host;
  const rewrite = matchesTrustedCidr(externalHost);
  const upstream = net.connect({ host: targetHost, port: targetPort });
  socket.setNoDelay(true);
  upstream.setNoDelay(true);

  const destroyBoth = () => {
    socket.destroy();
    upstream.destroy();
  };
  socket.on('error', destroyBoth);
  upstream.on('error', destroyBoth);
  socket.on('close', () => upstream.destroy());
  upstream.on('close', () => socket.destroy());

  upstream.on('connect', () => {
    let lines = `${req.method} ${req.url} HTTP/${req.httpVersion}\r\n`;
    const raw = req.rawHeaders;
    for (let i = 0; i < raw.length; i += 2) {
      let name = raw[i];
      let value = raw[i + 1];
      if (rewrite && /^host$/i.test(name)) value = internalAuthority;
      if (rewrite && /^origin$/i.test(name)) value = internalOrigin;
      lines += `${name}: ${value}\r\n`;
    }
    lines += '\r\n';
    upstream.write(lines);
    if (head && head.length) upstream.write(head);
    socket.pipe(upstream);
    upstream.pipe(socket);
  });
}

function createServer() {
  const server = http.createServer(handleRequest);
  server.on('upgrade', handleUpgrade);
  return server;
}

// ---------- 监听 ----------
function normalizeBindHost(host) {
  return host.replace(/^\[|\]$/g, '');
}

const listenTargets = [];
if (bindHost === '0.0.0.0' || bindHost === '::') {
  listenTargets.push({ host: '0.0.0.0', ipv6Only: false });
  listenTargets.push({ host: '::', ipv6Only: true });
} else {
  listenTargets.push({ host: normalizeBindHost(bindHost), ipv6Only: false });
}

const listeners = [];
let pending = listenTargets.length;

for (const target of listenTargets) {
  const server = createServer();
  server.on('error', (err) => {
    console.error(`dsh-proxy: listen ${target.host}:${bindPort} failed: ${err.message}`);
    pending -= 1;
    if (pending === 0 && listeners.length === 0) process.exit(1);
  });
  server.listen({ host: target.host, port: bindPort, ipv6Only: target.ipv6Only }, () => {
    listeners.push(server);
    pending -= 1;
    console.log(`dsh-proxy: listening on ${target.host}:${bindPort} -> ${targetHost}:${targetPort} (internal Host ${internalAuthority})`);
  });
}

let closing = false;
function shutdown() {
  if (closing) return;
  closing = true;
  for (const server of listeners) {
    try { server.close(); } catch { /* ignore */ }
  }
  setTimeout(() => process.exit(0), 1500).unref();
  if (listeners.length === 0) process.exit(0);
}
process.on('SIGTERM', shutdown);
process.on('SIGINT', shutdown);
