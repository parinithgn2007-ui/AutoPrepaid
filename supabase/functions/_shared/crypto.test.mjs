import test from 'node:test'
import assert from 'node:assert/strict'
import {
  hashPickupOtp,
  randomOpaqueToken,
  secureSixDigitOtp,
  sha256Bytea,
  toPostgresBytea,
  verifyHmacSha256,
} from './crypto.ts'

test('opaque QR token is URL-safe and has 256 bits of random input', () => {
  const first = randomOpaqueToken()
  const second = randomOpaqueToken()
  assert.match(first, /^[A-Za-z0-9_-]{43}$/)
  assert.notEqual(first, second)
})

test('OTP generation returns six decimal digits', () => {
  for (let index = 0; index < 100; index += 1) assert.match(secureSixDigitOtp(), /^\d{6}$/)
})

test('PostgreSQL bytea encoding is stable', async () => {
  assert.equal(toPostgresBytea(new Uint8Array([0, 15, 255])), '\\x000fff')
  assert.match(await sha256Bytea('opaque-value'), /^\\x[0-9a-f]{64}$/)
})

test('OTP HMAC binds the booking id and candidate value', async () => {
  const secret = 'test-only-secret-that-is-not-a-project-credential'
  const hash = await hashPickupOtp('booking-a', '083192', secret)
  assert.match(hash, /^\\x[0-9a-f]{64}$/)
  assert.equal(hash, await hashPickupOtp('booking-a', '083192', secret))
  assert.notEqual(hash, await hashPickupOtp('booking-b', '083192', secret))
})

test('Razorpay webhook HMAC uses raw bytes and rejects a changed body', async () => {
  const secret = 'test-only-webhook-secret'
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, ['sign'])
  const bytes = new TextEncoder().encode('{"event":"payment.captured"}')
  const signature = Array.from(new Uint8Array(await crypto.subtle.sign('HMAC', key, bytes)), (byte) => byte.toString(16).padStart(2, '0')).join('')
  assert.equal(await verifyHmacSha256(secret, bytes, signature), true)
  assert.equal(await verifyHmacSha256(secret, new TextEncoder().encode('{"event":"payment.failed"}'), signature), false)
})
