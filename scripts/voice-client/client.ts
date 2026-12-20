import {
  VoiceConnection, SpokenText, sessionKey, OUTPUT_SAMPLE_RATE,
  type ServerEvent, type Session,
} from 'tinfoil-voice'

declare const webkit: {
  messageHandlers: { voice: { postMessage(message: object): void } }
}

const turnDetection = {
  type: 'semantic_vad',
  eagerness: 'low',
  max_hold_ms: 20_000,
  max_pause_ms: 8_000,
} as const
const initialLettersPerSecond = 17
const millisecondsPerSecond = 1000
const bytesPerSample = Int16Array.BYTES_PER_ELEMENT
type Output = Pick<Session['audio']['output'], 'model' | 'voice' | 'speed'>

let connection: VoiceConnection | undefined
let speed: number
let reply: { id: string; words: SpokenText; text: string } | undefined
const notify = (kind: string, value?: unknown) =>
  webkit.messageHandlers.voice.postMessage({ kind, value: value ?? null, reply: reply?.id ?? null })

function receive(event: ServerEvent) {
  switch (event.type) {
    case 'session.created':
    case 'session.updated':
      speed = event.session.audio.output.speed
      break
    case 'input_audio_buffer.speech_started':
    case 'input_audio_buffer.speech_stopped':
      notify('hearing', event.type === 'input_audio_buffer.speech_started')
      break
    case 'conversation.item.input_audio_transcription.delta':
      notify('partial', event.delta)
      break
    case 'conversation.item.input_audio_transcription.completed':
      notify('heard', event.transcript ?? '')
      break
    case 'conversation.item.input_audio_transcription.failed':
      notify('heard', '')
      break
    case 'response.created':
      reply = {
        id: event.response.id,
        words: new SpokenText(initialLettersPerSecond * speed / millisecondsPerSecond),
        text: '',
      }
      notify('reply')
      break
    case 'response.output_audio_transcript.delta':
      if (reply?.id === event.response_id) reply.words.addWords(event.item_id, event.delta)
      break
    case 'response.output_audio.delta':
      if (reply?.id !== event.response_id) break
      reply.words.addAudio(atob(event.delta).length * millisecondsPerSecond / (bytesPerSample * OUTPUT_SAMPLE_RATE))
      notify('audio', event.delta)
      break
    case 'response.output_audio_sentence.done':
      if (reply?.id === event.response_id)
        reply.words.addSegment(event.item_id, event.text, event.audio_start_ms, event.audio_end_ms)
      break
    case 'response.output_audio.done':
      if (reply?.id !== event.response_id) break
      reply.words.endAudio()
      notify('drain')
      break
    case 'playback.duck':
    case 'playback.restore':
      if (reply?.id === event.response_id) notify('duck', event.type === 'playback.duck')
      break
    case 'playback.clear':
      if (reply?.id === event.response_id) notify('clear')
      else connection?.send({ type: 'playback.cleared', response_id: event.response_id, audio_end_ms: 0 })
      break
    case 'response.done':
      if (reply?.id !== event.response.id) break
      reply = undefined
      if (event.response.status === 'failed') notify('failure')
      else notify('finished', event.response.status !== 'completed')
      break
    case 'error':
      notify('failure')
      break
  }
}

export async function open(url: string, key: string, ticket: string, output: Output) {
  connection = new VoiceConnection({
    url, serverKey: sessionKey(key), credential: () => ticket,
    session: { audio: { input: { turn_detection: turnDetection }, output } },
    onEvent: receive, onClose: () => { if (connection) notify('closed') },
  })
  await connection.open()
}

export function input(audio: string) {
  connection?.send({ type: 'input_audio_buffer.append', audio })
}

export function choose(output: Output) {
  connection?.send({ type: 'session.update', session: { audio: { output } } })
}

export function playback(id: string, action: 'started' | 'progress' | 'stopped' | 'cleared', ms: number) {
  if (!reply || reply.id !== id) return
  const response_id = reply.id
  if (action === 'started') connection?.send({ type: 'playback.started', response_id })
  const text = reply.words.at(ms).map(item => item.text).join(' ')
  if (text.length > reply.text.length) {
    reply.text = text
    notify('spoken', text)
  }
  if (action === 'stopped' || action === 'cleared')
    connection?.send({ type: `playback.${action}`, response_id, audio_end_ms: ms })
}

export function close() {
  const active = connection
  connection = undefined
  reply = undefined
  active?.close()
}
