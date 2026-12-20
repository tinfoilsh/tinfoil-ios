import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'
import { runInThisContext } from 'node:vm'
import { generateKeypair, Handshake } from '@tinfoilsh/noise'

test('the bundled client opens a sealed session and follows the native playback clock', async t => {
  const server = generateKeypair()
  const handshake = Handshake.responder({
    protocol: 'Noise_NK_25519_ChaChaPoly_BLAKE2s',
    prologue: new TextEncoder().encode('tinfoil realtime session v1'),
    staticPrivateKey: server.privateKey,
  })
  const native = []
  const sent = []
  let socket
  let transport
  const incoming = event => {
    const payload = new TextEncoder().encode(JSON.stringify(event))
    const data = transport.writeMessage(Uint8Array.of(1, ...payload))
    socket.onmessage({ data: data.slice().buffer })
  }
  const output = { model: 'gpt-oss-120b', voice: 'lake', speed: 1.2 }
  const url = 'wss://chat.example/v1/voice/realtime?session=conversation'
  const original = globalThis.WebSocket
  let client
  t.after(() => {
    client?.close()
    globalThis.WebSocket = original
    delete globalThis.webkit
  })
  globalThis.webkit = { messageHandlers: { voice: { postMessage: value => native.push(value) } } }
  globalThis.WebSocket = class {
    readyState = 1
    bufferedAmount = 0
    constructor(address, protocol) {
      assert.equal(address, url)
      assert.equal(protocol, 'tinfoil-noise-v1')
      socket = this
      queueMicrotask(() => this.onopen())
    }
    send(bytes) {
      if (!transport) {
        assert.equal(handshake.readMessage(bytes).length, 0)
        const data = handshake.writeMessage()
        transport = handshake.intoTransport()
        this.onmessage({ data: data.slice().buffer })
        return
      }
      const frame = transport.readMessage(bytes)
      assert.equal(frame[0], 1)
      sent.push(JSON.parse(new TextDecoder().decode(frame.slice(1))))
      if (sent.length === 1) incoming({ type: 'session.created', session: { audio: { output } } })
    }
    close() { this.readyState = 3 }
  }
  const source = await readFile('../../TinfoilChat/Resources/Voice/tinfoil-voice.js', 'utf8')
  client = runInThisContext(`(() => { ${source}\nreturn TinfoilVoice })()`)
  const spki = '302a300506032b656e032100' + Buffer.from(server.publicKey).toString('hex')
  await client.open(url, spki, 'test-ticket', output)
  assert.equal(sent[0].credential, 'test-ticket')
  assert.deepEqual(sent[0].session.audio.output, output)
  client.input('AAABAA==')
  assert.deepEqual(sent[1], { type: 'input_audio_buffer.append', audio: 'AAABAA==' })
  const slower = { ...output, speed: 0.9 }
  client.choose(slower)
  assert.deepEqual(sent[2], { type: 'session.update', session: { audio: { output: slower } } })
  incoming({ type: 'response.created', response: { id: 'reply' } })
  const ids = { response_id: 'reply', item_id: 'first' }
  incoming({ type: 'response.output_audio_transcript.delta', ...ids, delta: 'One two three.' })
  incoming({ type: 'response.output_audio_sentence.done', ...ids, text: 'One two three.', audio_start_ms: 0, audio_end_ms: 1500 })
  client.playback('reply', 'started', 0)
  client.playback('reply', 'progress', 500)
  assert.equal(native.at(-1).value, 'One two')
  incoming({ type: 'playback.clear', response_id: 'reply' })
  assert.equal(native.at(-1).kind, 'clear')
  client.playback('reply', 'cleared', 500)
  assert.deepEqual(sent.at(-1), { type: 'playback.cleared', response_id: 'reply', audio_end_ms: 500 })
  incoming({ type: 'response.done', response: { id: 'reply', status: 'cancelled' } })
  assert.deepEqual(native.at(-1), { kind: 'finished', value: true, reply: null })
  incoming({ type: 'response.created', response: { id: 'next' } })
  const count = sent.length
  client.playback('reply', 'stopped', 1500)
  assert.equal(sent.length, count)
})
