import assert from 'node:assert/strict'
import { readFile } from 'node:fs/promises'
import { test } from 'node:test'
import { runInThisContext } from 'node:vm'
import { generateKeypair, Handshake } from '@tinfoilsh/noise'

const output = { model: 'gpt-oss-120b', voice: 'lake', speed: 1.2 }

async function connect(t, ...settings) {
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
  await client.open(url, spki, 'test-ticket', output, ...settings)
  return { client, native, sent, incoming }
}

test('the bundled client opens a sealed session and follows the native playback clock', async t => {
  const { client, native, sent, incoming } = await connect(t)
  assert.equal(sent[0].credential, 'test-ticket')
  // The voice alone: turn taking, talk-over and who gets a reply are the service's to set.
  assert.deepEqual(sent[0].session, { audio: { output } })
  client.input('AAABAA==')
  assert.deepEqual(sent[1], { type: 'input_audio_buffer.append', audio: 'AAABAA==' })
  const slower = { ...output, speed: 0.9 }
  client.choose(slower)
  assert.deepEqual(sent[2], { type: 'session.update', session: { audio: { output: slower } } })
  const spokenChoice = { ...slower, voice: 'sun' }
  incoming({ type: 'session.updated', session: { audio: { output: spokenChoice } } })
  assert.deepEqual(native.at(-1), { kind: 'choice', value: spokenChoice, reply: null })
  const waiting = () => native.filter(message => message.kind === 'turnPending').map(message => message.value)
  const commit = item_id => incoming({ type: 'input_audio_buffer.committed', item_id })
  const transcribed = (item_id, transcript) =>
    incoming({ type: 'conversation.item.input_audio_transcription.completed', item_id, transcript })
  const accepted = id => incoming({ type: 'conversation.item.done', item: { type: 'message', role: 'user', id } })
  commit('first-question')
  assert.deepEqual(waiting(), [true])
  transcribed('first-question', 'Tell me')
  accepted('first-question')
  commit('follow-up')
  incoming({ type: 'response.skipped', item_id: 'first-question', reason: 'turn_continued' })
  transcribed('follow-up', 'about the weather')
  accepted('follow-up')
  assert.deepEqual(waiting(), [true])
  incoming({ type: 'response.created', response: { id: 'reply' } })
  assert.deepEqual(waiting(), [true, false])
  const ids = { response_id: 'reply', item_id: 'first' }
  incoming({ type: 'response.output_audio.delta', ...ids, delta: 'AAABAA==' })
  incoming({ type: 'response.output_audio_transcript.delta', ...ids, delta: 'One two three.' })
  incoming({ type: 'response.output_audio_sentence.done', ...ids, text: 'One two three.', audio_start_ms: 0, audio_end_ms: 1500 })
  client.playback('reply', 'started', 0)
  const beforeDuck = native.length
  incoming({ type: 'playback.duck', response_id: 'reply' })
  client.playback('reply', 'progress', 500)
  incoming({ type: 'playback.restore', response_id: 'reply' })
  assert.deepEqual(native.slice(beforeDuck), [{ kind: 'spoken', value: 'One two', reply: 'reply' }])
  incoming({ type: 'playback.clear', response_id: 'reply' })
  assert.equal(native.at(-1).kind, 'clear')
  client.playback('reply', 'cleared', 500)
  assert.deepEqual(sent.at(-1), { type: 'playback.cleared', response_id: 'reply', audio_end_ms: 500 })
  commit('interruption')
  transcribed('interruption', 'What about tomorrow?')
  incoming({ type: 'response.done', response: { id: 'reply', status: 'cancelled' } })
  assert.deepEqual(native.at(-1), { kind: 'finished', value: true, reply: null })
  assert.deepEqual(waiting(), [true, false, true])
  accepted('interruption')
  incoming({ type: 'response.created', response: { id: 'next' } })
  assert.deepEqual(waiting(), [true, false, true, false])
  const count = sent.length
  client.playback('reply', 'stopped', 1500)
  assert.equal(sent.length, count)

  const next = { response_id: 'next', item_id: 'second' }
  incoming({ type: 'response.output_audio_transcript.delta', ...next, delta: 'Still speaking.' })
  incoming({ type: 'response.output_audio.delta', ...next, delta: 'AAABAA==' })
  incoming({ type: 'response.output_audio_sentence.done', ...next, text: 'Still speaking.', audio_start_ms: 0, audio_end_ms: 12000 })
  incoming({ type: 'response.output_audio.done', ...next })
  incoming({ type: 'response.done', response: { id: 'next', status: 'completed' } })
  assert.equal(native.at(-1).kind, 'drain')
  client.playback('next', 'started', 0)
  client.playback('next', 'progress', 1000)
  assert.equal(native.at(-1).value, 'Still')
  client.playback('next', 'stopped', 12000)
  assert.equal(native.at(-2).value, 'Still speaking.')
  assert.equal(native.at(-1).kind, 'finished')
  assert.deepEqual(sent.at(-1), { type: 'playback.stopped', response_id: 'next', audio_end_ms: 12000 })

  const beforeSkipped = waiting().length
  commit('noise')
  transcribed('noise', '')
  commit('failed')
  incoming({ type: 'conversation.item.input_audio_transcription.failed', item_id: 'failed' })
  commit('aside')
  transcribed('aside', 'Mm-hmm')
  accepted('aside')
  incoming({ type: 'response.skipped', item_id: 'aside', reason: 'not_an_interruption' })
  assert.deepEqual(waiting().slice(beforeSkipped), [true, false, true, false, true, false])

  const beforeOverlap = waiting().length
  commit('question')
  commit('detail')
  transcribed('question', 'Remember to bring')
  accepted('question')
  transcribed('detail', 'a raincoat.')
  accepted('detail')
  commit('still-transcribing')
  incoming({ type: 'response.created', response: { id: 'combined' } })
  incoming({ type: 'response.done', response: { id: 'combined', status: 'completed' } })
  assert.deepEqual(waiting().slice(beforeOverlap), [true])
  transcribed('still-transcribing', '')
  assert.deepEqual(waiting().slice(beforeOverlap), [true, false])

  incoming({ type: 'response.created', response: { id: 'old' } })
  incoming({ type: 'response.output_audio.delta', response_id: 'old', delta: 'AAABAA==' })
  incoming({ type: 'response.created', response: { id: 'new' } })
  assert.equal(native.at(-2).kind, 'clear')
  client.playback('old', 'cleared', 80)
  assert.deepEqual(sent.at(-1), { type: 'playback.cleared', response_id: 'old', audio_end_ms: 80 })
  assert.equal(native.at(-1).reply, 'new')
  incoming({ type: 'error', error: { code: 'session_ended' } })
  assert.equal(native.at(-1).kind, 'closed')
})

test('a session that tells speakers apart reports who said each part of a turn', async t => {
  const { client, native, sent, incoming } = await connect(t, true)
  assert.deepEqual(sent[0].session, { audio: { input: { diarization: {} }, output } })
  const told = () => native.filter(message => message.kind === 'parts' || message.kind === 'heard')
    .map(message => [message.kind, message.value])
  const waiting = () => native.filter(message => message.kind === 'turnPending').map(message => message.value)
  const segment = (item_id, speaker, text) =>
    incoming({ type: 'conversation.item.input_audio_transcription.segment', item_id, text, ...(speaker && { speaker }) })
  const transcribed = (item_id, transcript) =>
    incoming({ type: 'conversation.item.input_audio_transcription.completed', item_id, transcript })

  incoming({ type: 'input_audio_buffer.committed', item_id: 'room' })
  incoming({ type: 'input_audio_buffer.committed', item_id: 'noise' })
  segment('room', 'Speaker 1', 'Did you see it?')
  segment('noise', 'Speaker 2', 'Hm')
  segment('room', undefined, 'I did.')
  transcribed('noise', ' ')
  transcribed('room', 'Did you see it? I did.')
  assert.deepEqual(told(), [
    ['heard', ' '],
    ['parts', [{ speaker: 'Speaker 1', text: 'Did you see it?' }, { speaker: null, text: 'I did.' }]],
    ['heard', 'Did you see it? I did.'],
  ])
  incoming({ type: 'conversation.item.done', item: { type: 'message', role: 'user', id: 'room' } })
  assert.deepEqual(waiting(), [true])
  incoming({ type: 'response.skipped', item_id: 'room', reason: 'not_addressed' })
  assert.deepEqual(waiting(), [true, false])

  incoming({ type: 'input_audio_buffer.committed', item_id: 'unheard' })
  assert.deepEqual(waiting(), [true, false, true])
  segment('unheard', 'Speaker 2', 'Lost')
  incoming({ type: 'conversation.item.input_audio_transcription.failed', item_id: 'unheard' })
  assert.deepEqual(waiting(), [true, false, true, false])
  transcribed('unheard', 'Later words')
  assert.deepEqual(told().slice(3), [['heard', ''], ['heard', 'Later words']])

  const set = message => [...Object.keys(message.session ?? {}), ...Object.keys(message.session?.audio?.input ?? {})]
  assert.equal(sent.some(message => set(message).some(name => ['turn_detection', 'interruptions', 'respond'].includes(name))), false)
})

test('a turn the session takes as not said to the assistant is told by how many turns were heard after it', async t => {
  const { native, incoming } = await connect(t, true)
  const told = () => native.filter(message => message.kind === 'heard' || message.kind === 'overheard')
    .map(message => [message.kind, message.value])
  const transcribed = (item_id, transcript) =>
    incoming({ type: 'conversation.item.input_audio_transcription.completed', item_id, transcript })
  const overheard = item_id => incoming({ type: 'conversation.item.overheard', item_id })

  // The app counts every turn it is told the words of, one without words too.
  transcribed('first', 'Shall we go?')
  transcribed('noise', ' ')
  incoming({ type: 'conversation.item.input_audio_transcription.failed', item_id: 'lost' })
  overheard('second')
  transcribed('second', 'Not this year.')
  // One verdict can be on several turns, and each is told once.
  overheard('second')
  overheard('first')
  assert.deepEqual(told(), [
    ['heard', 'Shall we go?'], ['heard', ' '], ['heard', ''], ['heard', 'Not this year.'],
    ['overheard', 0], ['overheard', 3],
  ])

  // A reply begins the app's next question: the turns before it are no
  // longer the ones it counts.
  incoming({ type: 'response.created', response: { id: 'reply' } })
  overheard('first')
  transcribed('third', 'Is it far?')
  transcribed('fourth', 'Not at all.')
  overheard('third')
  assert.deepEqual(told().slice(6), [['heard', 'Is it far?'], ['heard', 'Not at all.'], ['overheard', 1]])
})

test('the bundled client comes back after the network takes its connection and keeps the call through a failed reply', async t => {
  const server = generateKeypair()
  const native = []
  const sockets = []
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
  // Each socket is a channel of its own, as each session of the service is.
  globalThis.WebSocket = class {
    readyState = 1
    bufferedAmount = 0
    sent = []
    handshake = Handshake.responder({
      protocol: 'Noise_NK_25519_ChaChaPoly_BLAKE2s',
      prologue: new TextEncoder().encode('tinfoil realtime session v1'),
      staticPrivateKey: server.privateKey,
    })
    constructor(address) {
      assert.equal(address, url)
      sockets.push(this)
      queueMicrotask(() => this.onopen())
    }
    send(bytes) {
      if (!this.transport) {
        this.handshake.readMessage(bytes)
        const data = this.handshake.writeMessage()
        this.transport = this.handshake.intoTransport()
        this.onmessage({ data: data.slice().buffer })
        return
      }
      const frame = this.transport.readMessage(bytes)
      this.sent.push(JSON.parse(new TextDecoder().decode(frame.slice(1))))
      if (this.sent.length === 1) this.incoming({ type: 'session.created', session: { audio: { output } } })
    }
    incoming(event) {
      const payload = new TextEncoder().encode(JSON.stringify(event))
      const data = this.transport.writeMessage(Uint8Array.of(1, ...payload))
      this.onmessage({ data: data.slice().buffer })
    }
    close() { this.readyState = 3 }
  }
  const source = await readFile('../../TinfoilChat/Resources/Voice/tinfoil-voice.js', 'utf8')
  client = runInThisContext(`(() => { ${source}\nreturn TinfoilVoice })()`)
  const spki = '302a300506032b656e032100' + Buffer.from(server.publicKey).toString('hex')
  await client.open(url, spki, 'test-ticket', output)
  const [first] = sockets
  const told = from => native.slice(from).map(({ kind, value }) => [kind, value])
  const slower = { ...output, speed: 0.9 }
  client.choose(slower)
  const question = { id: 'q1', type: 'message', role: 'user', status: 'completed', content: [{ type: 'input_audio', transcript: 'Tell me' }] }
  first.incoming({ type: 'conversation.item.done', item: question })
  first.incoming({ type: 'response.created', response: { id: 'reply' } })
  first.incoming({ type: 'response.output_audio.delta', response_id: 'reply', item_id: 'a', delta: 'AAABAA==' })
  client.playback('reply', 'started', 0)
  first.incoming({ type: 'conversation.item.input_audio_transcription.completed', item_id: 'item_1', transcript: 'One moment.' })
  first.incoming({ type: 'conversation.item.input_audio_transcription.completed', item_id: 'item_2', transcript: 'Where were we?' })
  first.incoming({ type: 'input_audio_buffer.committed', item_id: 'q2' })

  // The network takes the connection: the reply is cut, nothing is being
  // heard, and the app is told the session is away.
  const lost = native.length
  first.onclose({ code: 1006 })
  assert.deepEqual(told(lost), [['clear', null], ['turnPending', false], ['hearing', false], ['returning', true]])
  client.input('AAABAA==')
  const back = () => native.at(-1).kind === 'returning' && !native.at(-1).value
  for (let waited = 0; !back() && waited < 200; waited++) await new Promise(resolve => setTimeout(resolve, 5))
  assert.ok(back(), 'the session did not come back')
  const [, second] = sockets
  assert.equal(sockets.length, 2)
  assert.equal(first.sent.at(-1).type, 'playback.started')
  // The session that comes back is given the ticket, the settings and the
  // conversation again, and none of the audio sent meanwhile.
  assert.equal(second.sent[0].credential, 'test-ticket')
  assert.deepEqual(second.sent[0].session.audio.output, output)
  assert.deepEqual(second.sent.slice(1), [
    { type: 'session.update', session: { audio: { output: slower } } },
    { type: 'conversation.item.create', item: question },
  ])

  // The session that came back numbers its turns as the lost one did, and
  // the app still shows the lost one's: none of those is taken for its own.
  const returned = native.length
  second.incoming({ type: 'conversation.item.overheard', item_id: 'item_2' })
  second.incoming({ type: 'conversation.item.input_audio_transcription.completed', item_id: 'item_1', transcript: 'Shall we go?' })
  second.incoming({ type: 'conversation.item.overheard', item_id: 'item_1' })
  assert.deepEqual(told(returned), [['heard', 'Shall we go?'], ['overheard', 0]])

  // The session that came back numbers its replies as the lost one did. The
  // app knows its reply by another name, and what it reports late of the
  // lost reply's playback is not passed on as the new reply's.
  second.incoming({ type: 'response.created', response: { id: 'reply' } })
  assert.deepEqual(native.at(-1), { kind: 'reply', value: null, reply: 'reply#1' })
  second.incoming({ type: 'response.output_audio.delta', response_id: 'reply', item_id: 'b', delta: 'AAABAA==' })
  const count = second.sent.length
  client.playback('reply', 'cleared', 300)
  assert.equal(second.sent.length, count)
  client.playback('reply#1', 'started', 0)
  assert.deepEqual(second.sent.at(-1), { type: 'playback.started', response_id: 'reply' })
  client.input('AAABAA==')
  assert.deepEqual(second.sent.at(-1), { type: 'input_audio_buffer.append', audio: 'AAABAA==' })

  // A reply that fails ends like one that was cut, and an event's error
  // ends nothing: the call goes on.
  second.incoming({ type: 'response.done', response: { id: 'reply', status: 'failed' } })
  assert.equal(native.at(-1).kind, 'clear')
  client.playback('reply#1', 'cleared', 10)
  assert.deepEqual(second.sent.at(-1), { type: 'playback.cleared', response_id: 'reply', audio_end_ms: 10 })
  assert.deepEqual(native.at(-1), { kind: 'finished', value: true, reply: null })
  const quiet = native.length
  second.incoming({ type: 'error', error: { code: 'invalid_event', message: 'no such reply' } })
  assert.equal(native.length, quiet)
  client.input('AAABAA==')
  assert.equal(second.sent.at(-1).type, 'input_audio_buffer.append')

  // A session the service refuses is not opened again: the call ends.
  second.onclose({ code: 1008 })
  assert.equal(native.at(-1).kind, 'failure')
  assert.equal(sockets.length, 2)
})
