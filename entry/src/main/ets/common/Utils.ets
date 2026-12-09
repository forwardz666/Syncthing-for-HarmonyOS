import { util } from '@kit.ArkTS';
import { cryptoFramework } from '@kit.CryptoArchitectureKit';
import { Logger } from '../common/Logger';

const TAG = 'Utils';

/**
 * Alphabet for the locally generated Syncthing REST/GUI API key.
 * Base64url (RFC 4648 §5) so the value can be used both as an HTTP header and
 * inside a URL query string without extra escaping.
 */
const API_KEY_ALPHABET: string = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_';
const API_KEY_BYTES: number = 32;

export class Utils {
  /**
   * Cryptographically random Base64url string of `API_KEY_BYTES` bytes
   * (256 bits of entropy). Used for the local Syncthing API key so the value
   * cannot be guessed or shipped as a constant.
   */
  /**
   * Cryptographically secure random bytes from the system CryptoArchitectureKit
   * (CTR_DRBG). Falls back to a non-cryptographic source only if the platform
   * call fails, so startup is never blocked.
   */
  static generateRandomBytes(length: number): Uint8Array {
    try {
      const random = cryptoFramework.createRandom();
      const blob = random.generateRandomSync(length);
      return blob.data;
    } catch (err) {
      Logger.w(TAG, `Secure random unavailable, falling back to Math.random: ${JSON.stringify(err)}`);
      const fallback: Uint8Array = new Uint8Array(length);
      for (let i = 0; i < length; i++) {
        fallback[i] = Math.floor(Math.random() * 256);
      }
      return fallback;
    }
  }

  static generateApiKey(): string {
    const random: Uint8Array = Utils.generateRandomBytes(API_KEY_BYTES);

    // Pack 3 bytes into 4 Base64url characters; 32 bytes -> 43 chars, no padding.
    let key: string = '';
    const groupCount: number = API_KEY_BYTES / 3;
    for (let group = 0; group < groupCount; group++) {
      const i0: number = random[group * 3];
      const i1: number = random[group * 3 + 1];
      const i2: number = random[group * 3 + 2];
      const packed: number = (i0 << 16) | (i1 << 8) | i2;
      key += API_KEY_ALPHABET[(packed >> 18) & 0x3F];
      key += API_KEY_ALPHABET[(packed >> 12) & 0x3F];
      key += API_KEY_ALPHABET[(packed >> 6) & 0x3F];
      key += API_KEY_ALPHABET[packed & 0x3F];
    }

    // Remaining 2 bytes (32 = 10 * 3 + 2) -> 3 chars.
    const tail0: number = random[API_KEY_BYTES - 2];
    const tail1: number = random[API_KEY_BYTES - 1];
    const tailPacked: number = (tail0 << 16) | (tail1 << 8);
    key += API_KEY_ALPHABET[(tailPacked >> 18) & 0x3F];
    key += API_KEY_ALPHABET[(tailPacked >> 12) & 0x3F];
    key += API_KEY_ALPHABET[(tailPacked >> 6) & 0x3F];
    return key;
  }

  static generateRandomString(length: number): string {
    const chars = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789';
    let result = '';
    for (let i = 0; i < length; i++) {
      result += chars.charAt(Math.floor(Math.random() * chars.length));
    }
    return result;
  }

  static formatBytes(bytes: number, decimals: number = 2): string {
    if (bytes === 0) {
      return '0 B';
    }
    const k = 1024;
    const dm = decimals < 0 ? 0 : decimals;
    const sizes = ['B', 'KiB', 'MiB', 'GiB', 'TiB', 'PiB'];
    const i = Math.floor(Math.log(bytes) / Math.log(k));
    return parseFloat((bytes / Math.pow(k, i)).toFixed(dm)) + ' ' + sizes[i];
  }

  static formatTransferSpeed(bytesPerSecond: number): string {
    if (bytesPerSecond <= 0) {
      return '0 B/s';
    }
    return Utils.formatBytes(bytesPerSecond) + '/s';
  }

  static formatDuration(seconds: number): string {
    if (seconds < 60) {
      return `${seconds}s`;
    }
    const minutes = Math.floor(seconds / 60);
    if (minutes < 60) {
      return `${minutes}m`;
    }
    const hours = Math.floor(minutes / 60);
    const remainingMinutes = minutes % 60;
    if (hours < 24) {
      return `${hours}h ${remainingMinutes}m`;
    }
    const days = Math.floor(hours / 24);
    const remainingHours = hours % 24;
    return `${days}d ${remainingHours}h`;
  }

  static formatUptime(seconds: number): string {
    const days = Math.floor(seconds / 86400);
    const hours = Math.floor((seconds % 86400) / 3600);
    const minutes = Math.floor((seconds % 3600) / 60);
    const secs = seconds % 60;

    const parts: string[] = [];
    if (days > 0) {
      parts.push(`${days}d`);
    }
    if (hours > 0) {
      parts.push(`${hours}h`);
    }
    if (minutes > 0) {
      parts.push(`${minutes}m`);
    }
    parts.push(`${secs}s`);
    return parts.join(' ');
  }

  static formatDate(isoDateString: string): string {
    try {
      const date = new Date(isoDateString);
      const year = date.getFullYear();
      const month = String(date.getMonth() + 1).padStart(2, '0');
      const day = String(date.getDate()).padStart(2, '0');
      const hours = String(date.getHours()).padStart(2, '0');
      const minutes = String(date.getMinutes()).padStart(2, '0');
      return `${year}-${month}-${day} ${hours}:${minutes}`;
    } catch (err) {
      Logger.w(TAG, `Error formatting date: ${JSON.stringify(err)}`);
      return isoDateString;
    }
  }

  static computeCompletionPercent(needBytes: number, globalBytes: number): number {
    if (globalBytes === 0) {
      return 100;
    }
    const completed = globalBytes - needBytes;
    if (completed <= 0) {
      return 0;
    }
    return Math.round((completed / globalBytes) * 100);
  }

  static compareDeviceIds(id1: string, id2: string): boolean {
    return id1.replace(/[-]/g, '').toUpperCase() === id2.replace(/[-]/g, '').toUpperCase();
  }

  static base64ToString(base64: string): string {
    try {
      const textDecoder = util.TextDecoder.create('utf-8');
      const base64Helper = new util.Base64Helper();
      const uint8Array = base64Helper.decodeSync(base64);
      return textDecoder.decodeToString(uint8Array);
    } catch (err) {
      Logger.e(TAG, `Error decoding base64: ${JSON.stringify(err)}`);
      return '';
    }
  }

  static stringToBase64(str: string): string {
    try {
      const textEncoder = util.TextEncoder.create();
      const base64Helper = new util.Base64Helper();
      const uint8Array = textEncoder.encodeInto(str);
      return base64Helper.encodeToStringSync(uint8Array);
    } catch (err) {
      Logger.e(TAG, `Error encoding to base64: ${JSON.stringify(err)}`);
      return '';
    }
  }

  static isEmpty(str: string | null | undefined): boolean {
    return str === null || str === undefined || str.length === 0;
  }

  static delay(ms: number): Promise<void> {
    return new Promise<void>((resolve) => {
      setTimeout(resolve, ms);
    });
  }

  static async retry<T>(
    fn: () => Promise<T>,
    maxRetries: number = 3,
    delayMs: number = 1000
  ): Promise<T> {
    let lastError: Error | undefined;
    for (let attempt = 0; attempt <= maxRetries; attempt++) {
      try {
        return await fn();
      } catch (err) {
        lastError = err as Error;
        Logger.w(TAG, `Attempt ${attempt + 1}/${maxRetries + 1} failed: ${JSON.stringify(err)}`);
        if (attempt < maxRetries) {
          await Utils.delay(delayMs * Math.pow(2, attempt));
        }
      }
    }
    if (lastError !== undefined) {
      throw lastError;
    }
    throw new Error('Retry failed');
  }
}
