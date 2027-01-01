// Optional adapter for a developer's own loopback server. The application
// keeps its original listener, TLS configuration and request handler.
'use strict'
const http = require('node:http')
const net = require('node:net')
const fs = require('node:fs')
const { randomUUID } = require('node:crypto')

// Mask common credentials before they cross the local socket. Swift also
// filters independently because an app can implement the protocol itself.
function sensitive(key) {
  try { key = decodeURIComponent(key) } catch { return true }
  const name = key.replace(/[^a-z]/gi, '')
  return /auth|cookie|token|secret|password|passwd|apikey|accesskey|privatekey|credential|session|csrf|xsrf|signature|^(key|code|sig|pwd)$/i.test(name)
}

function maskQuery(url) {
  const mark = url.indexOf('?')
  if (mark < 0) return url
  const pairs = url.slice(mark + 1).split('&').map(pair => {
    const key = pair.split('=', 1)[0]
    return sensitive(key) ? key + '=[redacted]' : pair
  })
  return url.slice(0, mark + 1) + pairs.join('&')
}

function maskHeaders(fields) {
  return fields.map((value, i) => {
    if (!(i % 2)) return value
    const name = fields[i - 1]
    if (sensitive(name)) return '[redacted]'
    return /^(location|referer|content-location)$/i.test(name) ? maskQuery(value) : value
  })
}

const limit = 1 << 20
class Body {
  bytes = Buffer.alloc(0)
  total = 0

  add(chunk, encoding) {
    if (chunk == null || typeof chunk === 'function') return
    const enc = typeof encoding === 'string' ? encoding : 'utf8'
    if (typeof chunk === 'string' && /^(hex|base64|base64url)$/i.test(enc)) chunk = Buffer.from(chunk, enc)
    const size = typeof chunk === 'string' ? Buffer.byteLength(chunk, enc) : chunk.byteLength
    const end = Math.min(limit, this.total + size)
    if (end > this.bytes.length) {
      const next = Buffer.alloc(Math.min(limit, Math.max(4096, end, this.bytes.length * 2)))
      this.bytes.copy(next)
      this.bytes = next
    }
    if (end > this.total) {
      const data = typeof chunk === 'string' ? Buffer.from(chunk, enc) : chunk
      this.bytes.set(data.subarray(0, end - this.total), this.total)
    }
    this.total += size
  }

  message(headers, complete) {
    const body = this.bytes.toString('base64', 0, Math.min(this.total, limit))
    return { headers: maskHeaders(headers), complete, total: this.total, body }
  }
}

function responseHeaders(response, args) {
  // Node also accepts headers directly in writeHead(), outside getHeaders().
  const fields = new Map(Object.entries(response.getHeaders()))
  const direct = typeof args[1] === 'string' ? args[2] : args[1]
  const pairs = []
  if (Array.isArray(direct)) {
    for (let i = 0; i < direct.length; i += 2) pairs.push([direct[i], direct[i + 1]])
  } else pairs.push(...Object.entries(direct || {}))
  const replaced = new Set()
  for (const [k, v] of pairs) {
    const name = k.toLowerCase()
    fields.set(name, replaced.has(name) ? [].concat(fields.get(name), v) : v)
    replaced.add(name)
  }
  return [...fields].flatMap(([k, values]) => [].concat(values).flatMap(v => [k, String(v)]))
}

function listen(server, state) {
  const { address, port } = server.address() || {}
  if (address !== '127.0.0.1' && address !== '::1') return
  const root = '/tmp/portpilot-dev-' + process.getuid()
  try {
    fs.mkdirSync(root, { mode: 0o700, recursive: true })
    const dir = fs.lstatSync(root)
    if (!dir.isDirectory() || dir.uid !== process.getuid() || (dir.mode & 0o777) !== 0o700) return
  } catch { return }
  const feed = net.createServer(peer => {
    peer.on('error', () => peer.destroy())
    if (state.peer) return peer.destroy()
    state.peer = peer
    peer.on('drain', () => {
      if (peer.writable && peer.missed) peer.write('\n')
      peer.missed = false
    })
    peer.on('close', () => { if (state.peer === peer) state.peer = null })
  })
  feed.on('error', () => state.peer?.destroy())
  feed.listen(root + '/' + process.pid + '-' + port + '.sock')
  feed.unref()
  server.once('close', () => {
    state.peer?.destroy()
    feed.close()
  })
}

module.exports = function devServer(transport, options, handler) {
  if (process.platform !== 'darwin' || process.env.NODE_ENV !== 'development') {
    return transport.createServer(options, handler)
  }
  const state = { peer: null, active: 0 }
  const connections = new WeakMap()
  const capture = Symbol('PortPilot')

  function ready(peer) {
    if (!peer || state.peer !== peer || !peer.writable) return false
    if (peer.writableNeedDrain) { peer.missed = true; return false }
    return true
  }

  class Request extends http.IncomingMessage {
    push(chunk, encoding) {
      this[capture]?.incoming.add(chunk, encoding)
      return super.push(chunk, encoding)
    }
  }

  class Response extends http.ServerResponse {
    constructor(req) {
      super(req)
      const peer = state.peer
      if (!ready(peer)) return
      if (state.active >= 8) { peer.write('\n'); return }
      const socket = req.socket
      if (!connections.has(socket)) connections.set(socket, randomUUID())
      const time = performance.now()
      const started = Date.now()
      const port = socket.localPort
      const tls = socket.encrypted ? {
        version: socket.getProtocol(), cipher: socket.getCipher().name, alpn: socket.alpnProtocol || null
      } : null
      const record = { incoming: new Body(), outgoing: new Body(), time }
      this[capture] = req[capture] = record
      state.active++
      this.once('close', () => {
        state.active--
        delete this[capture]
        delete req[capture]
        if (!ready(peer)) return
        if (!this.writableFinished || !record.headers) { peer.write('\n'); return }
        const empty = record.method === 'HEAD' || this.statusCode === 204 || this.statusCode === 304
        const event = {
          port, connection: connections.get(socket), started, headerMs: record.headerMs, tls,
          method: record.method, target: record.target, version: req.httpVersion, status: this.statusCode,
          request: record.incoming.message(req.rawHeaders, req.complete),
          response: (empty ? new Body() : record.outgoing).message(record.headers, true)
        }
        const line = JSON.stringify(event)
        peer.write(Buffer.byteLength(line) <= 3 * limit ? line + '\n' : '\n')
      })
    }

    writeHead(...args) {
      const record = this[capture]
      if (record) {
        record.headers = responseHeaders(this, args)
        record.headerMs = performance.now() - record.time
      }
      return super.writeHead(...args)
    }

    write(chunk, ...rest) {
      this[capture]?.outgoing.add(chunk, rest[0])
      return super.write(chunk, ...rest)
    }

    end(...args) {
      this[capture]?.outgoing.add(args[0], args[1])
      return super.end(...args)
    }
  }

  const server = transport.createServer({ ...options, IncomingMessage: Request, ServerResponse: Response }, (req, res) => {
    // Capture the route before framework middleware rewrites req.url.
    if (req[capture]) Object.assign(req[capture], { target: maskQuery(req.url), method: req.method })
    handler(req, res)
  })
  server.once('listening', () => listen(server, state))
  return server
}
