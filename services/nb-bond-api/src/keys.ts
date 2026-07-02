import { chmodSync, existsSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { dirname } from 'node:path';
import * as secp256k1 from '@noble/secp256k1';
import { generateKeypair } from './encryption';
import { logger } from './logger';

export interface SealingKeypair {
  privateKey: string;
  publicKey: string;
}

let cachedKeypair: SealingKeypair | null = null;

export function initSealingKeypair(envPrivateKey?: string, keyPath?: string): SealingKeypair {
  if (cachedKeypair) {
    return cachedKeypair;
  }

  if (envPrivateKey) {
    cachedKeypair = keypairFromPrivateKey(envPrivateKey);
    logger.debug(`Sealing with configured pubkey ${cachedKeypair.publicKey}`);
    return cachedKeypair;
  }

  cachedKeypair = keyPath ? loadOrCreateSealingKeypair(keyPath) : generateKeypair();
  logger.debug(`Sealing with pubkey ${cachedKeypair.publicKey}`);
  return cachedKeypair;
}

export function getSealingKeypair(): SealingKeypair {
  if (!cachedKeypair) {
    throw new Error('Sealing keypair not initialised');
  }
  return cachedKeypair;
}

function normalizeHex(value: string): string {
  const hex = value.startsWith('0x') ? value.slice(2) : value;
  if (!/^[0-9a-fA-F]{64}$/.test(hex)) {
    throw new Error('sealing private key must be 32 bytes hex');
  }
  return `0x${hex.toLowerCase()}`;
}

function keypairFromPrivateKey(privateKey: string): SealingKeypair {
  const priv = normalizeHex(privateKey);
  const privBytes = Buffer.from(priv.slice(2), 'hex');
  const pub = `0x${Buffer.from(secp256k1.getPublicKey(privBytes, true)).toString('hex')}`;
  return { privateKey: priv, publicKey: pub };
}

function loadOrCreateSealingKeypair(keyPath: string): SealingKeypair {
  if (existsSync(keyPath)) {
    const keypair = readSealingKeypair(keyPath);
    chmodSync(keyPath, 0o600);
    return keypair;
  }

  const keypair = generateKeypair();
  mkdirSync(dirname(keyPath), { recursive: true, mode: 0o700 });
  writeFileSync(keyPath, `${JSON.stringify(keypair, null, 2)}\n`, { mode: 0o600 });
  chmodSync(keyPath, 0o600);
  return keypair;
}

function readSealingKeypair(keyPath: string): SealingKeypair {
  const raw = JSON.parse(readFileSync(keyPath, 'utf8')) as { privateKey?: unknown };
  if (typeof raw.privateKey !== 'string') {
    throw new Error(`sealing key file ${keyPath} must contain a privateKey`);
  }
  return keypairFromPrivateKey(raw.privateKey);
}
