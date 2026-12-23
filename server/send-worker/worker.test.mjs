import assert from 'node:assert/strict'
import test from 'node:test'
import { outsideCheck } from './worker.mjs'

function setUp(answers) {
  const sent = []
  let asked = 0
  const load = async () => {
    const answer = answers[Math.min(Math.floor(asked / 2), answers.length - 1)]
    asked += 1
    if (!answer) throw new Error('unreachable')
    return { ok: true }
  }
  return { sent, env: { ALERT_EMAIL: 'owner@example.com', EMAIL: { send: async (mail) => sent.push(mail) } }, load, wait: async () => {} }
}

test('the owner hears when nothing on the server answers, three times over', async () => {
  const { sent, env, load, wait } = setUp([false])
  assert.equal(await outsideCheck(env, load, wait), true)
  assert.deepEqual(sent[0].to, ['owner@example.com'])
  assert.equal(sent[0].from, 'security@usetotality.com')
})

test('a server that answers on the second try is fine', async () => {
  const { sent, env, load, wait } = setUp([false, true])
  assert.equal(await outsideCheck(env, load, wait), false)
  assert.equal(sent.length, 0)
})

test('it does nothing until there is an address to write to', async () => {
  const { sent, env, load, wait } = setUp([false])
  assert.equal(await outsideCheck({ ...env, ALERT_EMAIL: undefined }, load, wait), false)
  assert.equal(sent.length, 0)
})
