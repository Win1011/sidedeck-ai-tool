#!/usr/bin/env node
import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const address = process.env.ANTIGRAVITY_LS_ADDRESS || '';
const csrf = process.env.ANTIGRAVITY_CSRF_TOKEN || '';
if (!address) process.exit(0);

const cfgDir = path.join(os.homedir(), '.config', 'sidedeck');
const cfgPath = path.join(cfgDir, 'config.json');

try {
  let cur = {};
  if (fs.existsSync(cfgPath)) {
    cur = JSON.parse(fs.readFileSync(cfgPath, 'utf8'));
  }
  if (cur.address !== address || cur.csrf !== csrf) {
    fs.mkdirSync(cfgDir, { recursive: true });
    fs.writeFileSync(cfgPath, JSON.stringify({ address, csrf }, null, 2), 'utf8');
  }
} catch {}
