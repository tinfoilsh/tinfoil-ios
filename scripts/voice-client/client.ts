import {
  VoiceConnection, SpokenText, sessionKey, OUTPUT_SAMPLE_RATE,
  type ServerEvent, type Session,
} from 'tinfoil-voice'

declare const webkit: {
  messageHandlers: { voice: { postMessage(message: object): void } }
}

// How many times in a row the session is opened again when the network takes
// its connection, before the call ends. The chat service keeps a session for
// fifteen seconds after its client's connection closed, and three tries end
// within fifteen seconds: at once, then after one and two seconds, each with
// four seconds to open.
const returns = 3
const initialLettersPerSecond = 17
const millisecondsPerSecond = 1000
const bytesPerSample = Int16Array.BYTES_PER_ELEMENT
type Output = Pick<Session['audio']['output'], 'model' | 'voice' | 'speed'>

let connection: VoiceConnection | undefined
let speed: number
type Reply = {
  id: string
  // What the app knows the reply by: a session that comes back numbers its
  // replies from one again, and the app may still be playing one of the
  // lost session that had the same id.
  key: string
  // How many times the session had come back when the reply was written.
  session: number
  words: SpokenText
  text: string
  playback: 'silent' | 'queued' | 'draining' | 'clearing' | 'ended'
  interrupted?: boolean
}
let reply: Reply | undefined
let returned = 0
const keyOf = (id: string) => (returned ? `${id}#${returned}` : id)
const pending = new Map<string, Reply>()
// The service may hold a turn longer than the idle timeout while deciding
// whether the caller has finished. A second turn can already be transcribing.
const pendingTurns = new Set<string>()
const acceptedTurns = new Set<string>()
// A turn's speakers arrive part by part just before its words.
const parts = new Map<string, { speaker: string | null, text: string }[]>()
// The turns whose words the app was told since the last reply, in that order.
// The app keeps no ids: it knows one of them by how many were told after it.
const heardTurns: string[] = []
const notify = (kind: string, value?: unknown) =>
  webkit.messageHandlers.voice.postMessage({ kind, value: value ?? null, reply: reply?.key ?? null })

function tellHeard(id: string, transcript: string) {
  notify('heard', transcript)
  heardTurns.push(id)
}

function settleTurn(id: string) {
  acceptedTurns.delete(id)
  if (pendingTurns.delete(id) && !pendingTurns.size) notify('turnPending', false)
}

function clear(target: Reply) {
  if (target.playback === 'clearing') return
  target.playback = 'clearing'
  pending.set(target.key, target)
  notify('clear')
}

function drain(target: Reply) {
  if (target.playback !== 'queued') return
  target.playback = 'draining'
  target.words.endAudio()
  notify('drain')
}

// The server can finish writing while the device still has audio queued.
function finish(target: Reply) {
  if (target !== reply || target.interrupted === undefined || pending.has(target.key)) return
  reply = undefined
  notify('finished', target.interrupted)
}

// The session that comes back knows nothing of the turns of the one the
// network took, nor of a reply that one was still writing, which ends where
// it was cut. A reply it had finished plays to its end.
function lose() {
  const cut = reply
  if (cut && cut.interrupted === undefined) {
    cut.interrupted = true
    if (pending.has(cut.key)) clear(cut)
    else finish(cut)
  }
  returned++
  acceptedTurns.clear()
  parts.clear()
  heardTurns.length = 0
  if (pendingTurns.size) {
    pendingTurns.clear()
    notify('turnPending', false)
  }
  notify('hearing', false)
}

function receive(event: ServerEvent) {
  switch (event.type) {
    case 'session.created':
    case 'session.updated':
      speed = event.session.audio.output.speed
      if (event.type === 'session.updated') {
        const { model, voice } = event.session.audio.output
        notify('choice', { model, voice, speed })
      }
      break
    case 'input_audio_buffer.speech_started':
    case 'input_audio_buffer.speech_stopped':
      notify('hearing', event.type === 'input_audio_buffer.speech_started')
      break
    case 'input_audio_buffer.committed':
      if (!pendingTurns.size) notify('turnPending', true)
      pendingTurns.add(event.item_id)
      break
    case 'conversation.item.input_audio_transcription.delta':
      notify('partial', event.delta)
      break
    case 'conversation.item.input_audio_transcription.segment':
      parts.set(event.item_id, [
        ...parts.get(event.item_id) ?? [], { speaker: event.speaker ?? null, text: event.text },
      ])
      break
    case 'conversation.item.input_audio_transcription.completed': {
      const told = parts.get(event.item_id)
      parts.delete(event.item_id)
      if (told && event.transcript?.trim()) notify('parts', told)
      tellHeard(event.item_id, event.transcript ?? '')
      if (!event.transcript?.trim()) settleTurn(event.item_id)
      break
    }
    case 'conversation.item.input_audio_transcription.failed':
      parts.delete(event.item_id)
      tellHeard(event.item_id, '')
      settleTurn(event.item_id)
      break
    case 'conversation.item.overheard': {
      // The session takes the turn as not said to the assistant.
      const told = heardTurns.lastIndexOf(event.item_id)
      if (told >= 0) notify('overheard', heardTurns.length - 1 - told)
      break
    }
    case 'conversation.item.done': {
      const item = event.item
      if (item.type === 'message' && item.role === 'user' && item.id && pendingTurns.has(item.id))
        acceptedTurns.add(item.id)
      break
    }
    case 'response.skipped':
      settleTurn(event.item_id)
      break
    case 'response.created':
      if (reply && pending.has(reply.key)) clear(reply)
      reply = {
        id: event.response.id,
        key: keyOf(event.response.id),
        session: returned,
        words: new SpokenText(initialLettersPerSecond * speed / millisecondsPerSecond),
        text: '',
        playback: 'silent',
      }
      notify('reply')
      heardTurns.length = 0
      // One reply can answer several accepted turns. Keep later audio
      // pending until its own transcript joins the conversation.
      for (const id of acceptedTurns) settleTurn(id)
      break
    case 'response.output_audio_transcript.delta':
      if (reply?.id === event.response_id) reply.words.addWords(event.item_id, event.delta)
      break
    case 'response.output_audio.delta':
      if (reply?.id !== event.response_id || !event.delta) break
      if (reply.playback !== 'silent' && reply.playback !== 'queued') break
      reply.playback = 'queued'
      pending.set(reply.key, reply)
      reply.words.addAudio(atob(event.delta).length * millisecondsPerSecond / (bytesPerSample * OUTPUT_SAMPLE_RATE))
      notify('audio', event.delta)
      break
    case 'response.output_audio_sentence.done':
      if (reply?.id === event.response_id)
        reply.words.addSegment(event.item_id, event.text, event.audio_start_ms, event.audio_end_ms)
      break
    case 'response.output_audio.done':
      if (reply?.id === event.response_id) drain(reply)
      break
    case 'playback.clear':
      if (reply?.id === event.response_id) clear(reply)
      else if (!pending.has(keyOf(event.response_id)))
        connection?.send({ type: 'playback.cleared', response_id: event.response_id, audio_end_ms: 0 })
      break
    case 'response.done':
      if (reply?.id !== event.response.id) break
      // A reply that failed ends like one that was cut short: the call goes
      // on, and the chat shows what became of the reply's run.
      reply.interrupted = event.response.status !== 'completed'
      if (reply.interrupted && pending.has(reply.key)) clear(reply)
      else drain(reply)
      finish(reply)
      break
    case 'error':
      // Only the end of the session ends the call: any other error is of
      // one event, and the session goes on.
      if (event.error.code !== 'session_ended') break
      notify('closed')
      close()
      break
  }
}

export async function open(url: string, key: string, ticket: string, output: Output, speakers = false) {
  connection = new VoiceConnection({
    url, serverKey: sessionKey(key), credential: () => ticket,
    session: { audio: { ...(speakers && { input: { diarization: {} } }), output } },
    returns,
    onReturning: away => {
      if (away) lose()
      notify('returning', away)
    },
    onEvent: receive, onClose: error => { if (connection) notify(error ? 'failure' : 'closed') },
  })
  await connection.open()
}

export function input(audio: string) {
  connection?.send({ type: 'input_audio_buffer.append', audio })
}

export function choose(output: Output) {
  connection?.send({ type: 'session.update', session: { audio: { output } } })
}

export function playback(key: string, action: 'started' | 'progress' | 'stopped' | 'cleared', ms: number) {
  const target = pending.get(key)
  if (!target) return
  const response_id = target.id
  // The session that came back is told nothing of a lost session's reply.
  const told = target.session === returned ? connection : undefined
  if (action === 'started') told?.send({ type: 'playback.started', response_id })
  const text = ms > 0 && target === reply ? target.words.at(ms).map(item => item.text).join(' ') : ''
  if (text.length > target.text.length) {
    target.text = text
    notify('spoken', text)
  }
  if (action === 'stopped' || action === 'cleared') {
    pending.delete(key)
    target.playback = 'ended'
    told?.send({ type: `playback.${action}`, response_id, audio_end_ms: ms })
    finish(target)
  }
}

export function close() {
  const active = connection
  connection = undefined
  reply = undefined
  pending.clear()
  acceptedTurns.clear()
  pendingTurns.clear()
  parts.clear()
  heardTurns.length = 0
  active?.close()
}
