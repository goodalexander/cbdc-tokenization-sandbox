import { existsSync, mkdtempSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';

type KeysModule = typeof import('../src/keys');

const PRIVATE_KEY_ONE = '0x0000000000000000000000000000000000000000000000000000000000000001';
const PRIVATE_KEY_TWO = '0x0000000000000000000000000000000000000000000000000000000000000002';

function loadKeysModule(): KeysModule {
  jest.resetModules();
  // eslint-disable-next-line @typescript-eslint/no-require-imports
  return require('../src/keys') as KeysModule;
}

function fileMode(path: string): number {
  return statSync(path).mode & 0o777;
}

describe('initSealingKeypair persistence', () => {
  let tempDir: string;

  beforeEach(() => {
    tempDir = mkdtempSync(join(tmpdir(), 'nb-bond-api-keys-'));
  });

  afterEach(() => {
    rmSync(tempDir, { recursive: true, force: true });
  });

  it('creates a 0600 key file and reloads it after module restart', () => {
    const keyPath = join(tempDir, 'nested', 'auction-sealing-key.json');

    const first = loadKeysModule().initSealingKeypair(undefined, keyPath);

    expect(existsSync(keyPath)).toBe(true);
    expect(fileMode(keyPath)).toBe(0o600);
    expect(JSON.parse(readFileSync(keyPath, 'utf8'))).toEqual(first);

    const second = loadKeysModule().initSealingKeypair(undefined, keyPath);

    expect(second).toEqual(first);
  });

  it('loads an existing key file and tightens its permissions to 0600', () => {
    const keyPath = join(tempDir, 'auction-sealing-key.json');
    writeFileSync(keyPath, `${JSON.stringify({ privateKey: PRIVATE_KEY_ONE })}\n`, {
      mode: 0o644,
    });

    const keypair = loadKeysModule().initSealingKeypair(undefined, keyPath);

    expect(keypair.privateKey).toBe(PRIVATE_KEY_ONE);
    expect(keypair.publicKey).toMatch(/^0x[0-9a-f]{66}$/);
    expect(fileMode(keyPath)).toBe(0o600);
  });

  it('uses an explicit environment private key before the persisted file', () => {
    const keyPath = join(tempDir, 'auction-sealing-key.json');
    writeFileSync(keyPath, `${JSON.stringify({ privateKey: PRIVATE_KEY_ONE })}\n`, {
      mode: 0o600,
    });

    const keypair = loadKeysModule().initSealingKeypair(PRIVATE_KEY_TWO, keyPath);

    expect(keypair.privateKey).toBe(PRIVATE_KEY_TWO);
    expect(JSON.parse(readFileSync(keyPath, 'utf8')).privateKey).toBe(PRIVATE_KEY_ONE);
  });
});
