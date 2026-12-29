export function toHex(bytes: Uint8Array): string {
  return Array.from(bytes, (byte) => byte.toString(16).padStart(2, '0')).join('')
}

export function toPostgresBytea(bytes: Uint8Array): string {
  return `\\x${toHex(bytes)}`
}

export function randomOpaqueToken(): string {
  const bytes = crypto.getRandomValues(new Uint8Array(32))
  let binary = ''
  for (const byte of bytes) binary += String.fromCharCode(byte)
  return btoa(binary).replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '')
}

export async function sha256Bytea(value: string): Promise<string> {
  const digest = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(value))
  return toPostgresBytea(new Uint8Array(digest))
}

export function secureSixDigitOtp(): string {
  const ceiling = Math.floor(0x1_0000_0000 / 1_000_000) * 1_000_000
  const buffer = new Uint32Array(1)
  do crypto.getRandomValues(buffer)
  while (buffer[0] >= ceiling)
  return String(buffer[0] % 1_000_000).padStart(6, '0')
}

export async function hashPickupOtp(bookingId: string, otp: string, secret: string): Promise<string> {
  const key = await crypto.subtle.importKey(
    'raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign'],
  )
  const digest = await crypto.subtle.sign('HMAC', key, new TextEncoder().encode(`${bookingId}:${otp}`))
  return toPostgresBytea(new Uint8Array(digest))
}

export async function verifyHmacSha256(secret: string, rawBody: Uint8Array, providedHex: string): Promise<boolean> {
  if (!/^[0-9a-f]{64}$/i.test(providedHex)) return false
  const key = await crypto.subtle.importKey(
    'raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign'],
  )
  const expected = new Uint8Array(await crypto.subtle.sign('HMAC', key, rawBody))
  const provided = Uint8Array.from(providedHex.match(/.{2}/g) ?? [], (pair) => Number.parseInt(pair, 16))
  if (expected.length !== provided.length) return false
  let difference = 0
  for (let index = 0; index < expected.length; index += 1) difference |= expected[index] ^ provided[index]
  return difference === 0
}

export async function constantTimeSecretEqual(expected: string, candidate: string): Promise<boolean> {
  const encoder = new TextEncoder()
  const [left, right] = await Promise.all([
    crypto.subtle.digest('SHA-256', encoder.encode(expected)),
    crypto.subtle.digest('SHA-256', encoder.encode(candidate)),
  ])
  const a = new Uint8Array(left)
  const b = new Uint8Array(right)
  let difference = 0
  for (let index = 0; index < a.length; index += 1) difference |= a[index] ^ b[index]
  return difference === 0 && expected.length > 0 && candidate.length > 0
}
