import { gzipSync } from 'node:zlib';

export interface TarFileEntry {
  path: string;
  data: Buffer;
}

function writeString(buf: Buffer, offset: number, length: number, value: string): void {
  const bytes = Buffer.from(value, 'utf8');
  bytes.copy(buf, offset, 0, Math.min(bytes.length, length));
}

function writeOctal(buf: Buffer, offset: number, length: number, value: number): void {
  const str = value.toString(8).padStart(length - 1, '0');
  writeString(buf, offset, length - 1, str);
  buf[offset + length - 1] = 0;
}

function splitUstarPath(fullPath: string): { prefix: string; name: string } {
  if (Buffer.byteLength(fullPath, 'utf8') <= 100) {
    return { prefix: '', name: fullPath };
  }
  const slash = fullPath.lastIndexOf('/');
  if (slash > 0) {
    const prefix = fullPath.slice(0, slash);
    const name = fullPath.slice(slash + 1);
    if (Buffer.byteLength(prefix, 'utf8') <= 155 && Buffer.byteLength(name, 'utf8') <= 100) {
      return { prefix, name };
    }
  }
  throw new Error(`Tar path exceeds ustar limits: ${fullPath}`);
}

/**
 * Packs `entries` into a gzipped POSIX ustar tar archive under a single top-level
 * directory (`rootDir`), matching GitHub's `/repos/:owner/:repo/tarball/:ref` format.
 */
export function createTarGz(rootDir: string, entries: readonly TarFileEntry[]): Buffer {
  const chunks: Buffer[] = [];
  const mtime = Math.floor(Date.now() / 1000);

  for (const entry of entries) {
    const fullPath = `${rootDir}/${entry.path}`;
    const { prefix, name } = splitUstarPath(fullPath);

    const header = Buffer.alloc(512, 0);
    writeString(header, 0, 100, name);
    writeOctal(header, 100, 8, 0o644);
    writeOctal(header, 108, 8, 0);
    writeOctal(header, 116, 8, 0);
    writeOctal(header, 124, 12, entry.data.length);
    writeOctal(header, 136, 12, mtime);
    // Checksum placeholder: 8 ASCII spaces.
    header.fill(0x20, 148, 156);
    header[156] = '0'.charCodeAt(0);
    writeString(header, 257, 6, 'ustar\0');
    writeString(header, 263, 2, '00');
    writeString(header, 265, 32, 'root');
    writeString(header, 297, 32, 'root');
    if (prefix) writeString(header, 345, 155, prefix);

    let checksum = 0;
    for (let i = 0; i < 512; i++) checksum += header[i];
    const checksumStr = checksum.toString(8).padStart(6, '0');
    writeString(header, 148, 6, checksumStr);
    header[154] = 0;
    header[155] = 0x20;

    chunks.push(header);
    if (entry.data.length > 0) {
      chunks.push(entry.data);
      const remainder = entry.data.length % 512;
      if (remainder !== 0) {
        chunks.push(Buffer.alloc(512 - remainder, 0));
      }
    }
  }

  // Two 512-byte zero blocks terminate a tar archive.
  chunks.push(Buffer.alloc(1024, 0));
  return gzipSync(Buffer.concat(chunks));
}
