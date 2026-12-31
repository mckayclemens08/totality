import assert from 'node:assert/strict'
import test from 'node:test'
import worker from './worker.mjs'

async function arrive(status) {
  const seen = { rejected: null, asked: null }
  const load = globalThis.fetch
  globalThis.fetch = async (url, options) => {
    seen.asked = { url, ...options }
    return new Response(null, { status })
  }
  try {
    await worker.email({ to: 'someone@example.invalid', raw: 'made-up message', setReject: (why) => { seen.rejected = why } },
      { MAIL_ARRIVAL_URL: 'https://example.invalid/mail/arrive', MAIL_ARRIVAL_SECRET: 'made-up' })
  } catch (error) {
    seen.retried = error.message
  } finally {
    globalThis.fetch = load
  }
  return seen
}

test('mail the server took is neither bounced nor retried', async () => {
  const seen = await arrive(204)
  assert.equal(seen.rejected, null)
  assert.equal(seen.retried, undefined)
  assert.equal(seen.asked.body, 'made-up message')
})

test('only what the server is sure about bounces for good', async () => {
  for (const status of [410, 413, 507]) assert.ok((await arrive(status)).rejected, String(status))
})

test('anything else is a temporary failure, so the sender tries again', async () => {
  for (const status of [401, 429, 500, 502, 503]) {
    const seen = await arrive(status)
    assert.equal(seen.rejected, null, String(status))
    assert.ok(seen.retried, String(status))
  }
})
