import { CBC } from './vendor/aes-js/mode-cbc.js';
import { pkcs7Pad, pkcs7Strip } from './vendor/aes-js/padding.js';

// SHA-256 of the UTF-8 v2 protocol key, shared with ClientCrypto.
const key = Uint8Array.fromBase64('m27KvsF5/Tea2UHr3Q9/Yj37Wc84bumAiUQrEZgLSag=');
const urlBase64 = { alphabet: 'base64url', omitPadding: true };

function encodeUtf8(text) {
  const encoded = encodeURIComponent(text.toWellFormed()).replace(/%([0-9A-F]{2})/g,
    (_, hex) => String.fromCharCode(parseInt(hex, 16)));
  return Uint8Array.from(encoded, (c) => c.charCodeAt(0));
}

function decodeUtf8(bytes) {
  return decodeURIComponent(Array.from(bytes, (b) => '%' + b.toString(16).padStart(2, '0')).join(''));
}

export function encryptPayload(text, randomBytes) {
  const iv = new Uint8Array(randomBytes);
  if (iv.length !== 16) throw new RangeError('Expected a 16-byte IV');
  const ciphertext = new CBC(key, iv).encrypt(pkcs7Pad(encodeUtf8(text)));
  const packed = new Uint8Array(iv.length + ciphertext.length);
  packed.set(iv);
  packed.set(ciphertext, iv.length);
  return packed.toBase64(urlBase64);
}

export function decryptPayload(data) {
  try {
    if (!/^[A-Za-z0-9_+/\-]+={0,2}$/.test(data)) return '';
    if (data.endsWith('=') && data.length % 4 !== 0) return '';
    const padded = data.replace(/-/g, '+').replace(/_/g, '/').padEnd(Math.ceil(data.length / 4) * 4, '=');
    const packed = Uint8Array.fromBase64(padded, { lastChunkHandling: 'strict' });
    if (packed.length < 32 || packed.length % 16 !== 0) return '';
    const plaintext = new CBC(key, packed.subarray(0, 16)).decrypt(packed.subarray(16));
    if (plaintext[plaintext.length - 1] === 0) return '';
    return decodeUtf8(pkcs7Strip(plaintext));
  } catch {
    return '';
  }
}
